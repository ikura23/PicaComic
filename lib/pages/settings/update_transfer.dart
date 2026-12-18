import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/request/core/dio_factory.dart';

/// Thrown when a transfer attempt failed in a way that may succeed on retry.
class _RetryableTransferException implements Exception {
  _RetryableTransferException(this.message);

  final String message;

  @override
  String toString() => 'RetryableUpdateTransferException: $message';
}

/// Thrown when retrying cannot help (hash mismatch, wrong remote file, ...).
class _FatalTransferException implements Exception {
  _FatalTransferException(this.message);

  final String message;

  @override
  String toString() => 'UpdateTransferException: $message';
}

class _ContentRange {
  const _ContentRange(this.start, this.end, this.total);

  final int start;
  final int end;
  final int? total;
}

final RegExp _contentRangePattern =
    RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$', caseSensitive: false);
final RegExp _unsatisfiedRangePattern =
    RegExp(r'^bytes\s+\*/(\d+|\*)$', caseSensitive: false);

String _normalizeExpectedHash(String raw) {
  var value = raw.trim();
  if (value.toLowerCase().startsWith('sha256:')) {
    value = value.substring(7).trim();
  }
  if (value.isEmpty) {
    return '';
  }
  final hex = value.toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) {
    throw ArgumentError.value(
      raw,
      'expectedHash',
      'expected sha256 hex digest (optionally prefixed with "sha256:")',
    );
  }
  return hex;
}

DioException _cancelException(String url) => DioException(
      requestOptions: RequestOptions(path: url),
      type: DioExceptionType.cancel,
      error: 'update transfer cancelled',
    );

void _throwIfCancelled(CancelToken cancelToken, String url) {
  if (cancelToken.isCancelled) {
    throw _cancelException(url);
  }
}

bool _isCancellation(Object error, CancelToken cancelToken) {
  if (cancelToken.isCancelled) {
    return true;
  }
  if (error is DioException) {
    if (error.type == DioExceptionType.cancel) {
      return true;
    }
    try {
      if (CancelToken.isCancel(error)) {
        return true;
      }
    } catch (_) {
      // ignore
    }
  }
  return false;
}

bool _isRetryableDioException(DioException error) {
  switch (error.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.transformTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.connectionError:
    case DioExceptionType.unknown:
      return true;
    case DioExceptionType.badResponse:
      final code = error.response?.statusCode ?? 0;
      return code == 408 || code == 429 || code >= 500;
    case DioExceptionType.cancel:
    case DioExceptionType.badCertificate:
      return false;
  }
}

_ContentRange? _parseContentRange(String? raw) {
  if (raw == null) {
    return null;
  }
  final match = _contentRangePattern.firstMatch(raw.trim());
  if (match == null) {
    return null;
  }
  final start = int.tryParse(match.group(1)!);
  final end = int.tryParse(match.group(2)!);
  if (start == null || end == null || end < start) {
    return null;
  }
  final totalRaw = match.group(3)!;
  final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
  if (totalRaw != '*' && total == null) {
    return null;
  }
  return _ContentRange(start, end, total);
}

int? _parseUnsatisfiedTotal(String? raw) {
  if (raw == null) {
    return null;
  }
  final match = _unsatisfiedRangePattern.firstMatch(raw.trim());
  if (match == null) {
    return null;
  }
  final totalRaw = match.group(1)!;
  if (totalRaw == '*') {
    return null;
  }
  return int.tryParse(totalRaw);
}

int? _parseContentLength(Headers headers) {
  final value = headers.value('content-length');
  if (value == null) {
    return null;
  }
  final parsed = int.tryParse(value.trim());
  if (parsed == null || parsed < 0) {
    return null;
  }
  return parsed;
}

Future<void> _safeDelete(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // Best effort cleanup only; never hide the real transfer result.
  }
}

Future<bool> _matchesExpectedHash(File file, String expectedHash) async {
  if (expectedHash.isEmpty) {
    return false;
  }
  final actual = await _fileSha256(file);
  return actual.toLowerCase() == expectedHash;
}

class _DigestSink implements Sink<Digest> {
  Digest? digest;

  @override
  void add(Digest data) {
    digest = data;
  }

  @override
  void close() {}
}

/// Computes sha256 by streaming chunks instead of loading an entire APK.
Future<String> _fileSha256(File file) async {
  final output = _DigestSink();
  final hasher = sha256.startChunkedConversion(output);
  await for (final chunk in file.openRead()) {
    hasher.add(chunk);
  }
  hasher.close();
  final digest = output.digest;
  if (digest == null) {
    throw StateError('failed to compute sha256 digest');
  }
  return digest.toString();
}

Future<void> _discardBody(ResponseBody? body) async {
  if (body == null) {
    return;
  }
  final subscription = body.stream.listen(null, onError: (_) {});
  try {
    await subscription.cancel();
  } catch (_) {
    // ignore body cleanup failures
  }
}

/// Pumps response chunks while honoring cancellation even between chunks.
Future<void> _pumpStream({
  required Stream<List<int>> stream,
  required CancelToken cancelToken,
  required String url,
  required void Function(List<int> chunk) onChunk,
}) async {
  _throwIfCancelled(cancelToken, url);

  final done = Completer<void>();
  StreamSubscription<List<int>>? subscription;
  var finished = false;

  void complete([Object? error, StackTrace? stackTrace]) {
    if (finished) {
      return;
    }
    finished = true;
    if (error == null) {
      done.complete();
    } else {
      done.completeError(error, stackTrace);
    }
  }

  void cancelSubscription() {
    final current = subscription;
    if (current == null) {
      return;
    }
    current.cancel().then((_) {}, onError: (_) {});
  }

  void fail(Object error, StackTrace stackTrace) {
    if (finished) {
      return;
    }
    finished = true;
    cancelSubscription();
    done.completeError(error, stackTrace);
  }

  void finishCancelled() {
    if (finished) {
      return;
    }
    finished = true;
    cancelSubscription();
    done.completeError(_cancelException(url));
  }

  subscription = stream.listen(
    (chunk) {
      if (finished) {
        return;
      }
      try {
        _throwIfCancelled(cancelToken, url);
        onChunk(chunk);
      } catch (error, stackTrace) {
        fail(error, stackTrace);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      fail(error, stackTrace);
    },
    onDone: () {
      complete();
    },
    cancelOnError: true,
  );

  cancelToken.whenCancel.then((_) {
    finishCancelled();
  });

  await done.future;
}

/// A cached final file is only trusted when its full size and/or hash match.
Future<bool> _isValidFinalFile(
  File file,
  String expectedHash,
  int expectedSize,
) async {
  if (!await file.exists()) {
    return false;
  }
  final length = await file.length();
  if (expectedSize > 0 && length != expectedSize) {
    return false;
  }
  if (expectedHash.isNotEmpty) {
    return _matchesExpectedHash(file, expectedHash);
  }
  // Without a digest we require a reliable expected total length.
  return expectedSize > 0 && length == expectedSize;
}

Future<bool> _isValidCompletePart(
  File part,
  String expectedHash,
  int expectedSize,
) async {
  if (!await part.exists()) {
    return false;
  }
  final length = await part.length();
  if (length <= 0) {
    return false;
  }
  if (expectedHash.isEmpty) {
    return expectedSize > 0 && length == expectedSize;
  }
  if (expectedSize > 0 && length != expectedSize) {
    return false;
  }
  return _matchesExpectedHash(part, expectedHash);
}

Future<void> _finalizePart(File part, File target) async {
  if (await target.exists()) {
    await target.delete();
  }
  await part.rename(target.path);
}

Future<void> _waitBeforeRetry(
  Duration delay,
  CancelToken cancelToken,
  String url,
) async {
  _throwIfCancelled(cancelToken, url);
  if (delay <= Duration.zero) {
    return;
  }
  final completer = Completer<void>();
  late final Timer timer;
  timer = Timer(delay, () {
    if (!completer.isCompleted) {
      completer.complete();
    }
  });
  cancelToken.whenCancel.then((error) {
    timer.cancel();
    if (!completer.isCompleted) {
      completer.completeError(error);
    }
  });
  await completer.future;
}

Duration _backoffDelay(Duration base, int attempt) {
  if (base <= Duration.zero) {
    return Duration.zero;
  }
  final shift = (attempt - 1).clamp(0, 6).toInt();
  final multiplier = 1 << shift;
  final micros = base.inMicroseconds * multiplier;
  const maxMicros = 10 * 1000 * 1000;
  return Duration(microseconds: micros > maxMicros ? maxMicros : micros);
}

/// Downloads an update package into an isolated `.part` file, resumes safely
/// when possible, retries transient failures with capped backoff and verifies
/// the completed file before exposing it at [filePath].
///
/// Returns the absolute path of the verified complete file. Throws on failure;
/// user cancellation is never retried and keeps a valid `.part` checkpoint.
Future<String> transferUpdate({
  required String url,
  required String filePath,
  required String expectedHash,
  required int expectedSize,
  required CancelToken cancelToken,
  required void Function(int received, int total) onProgress,
  Dio? dio,
  int maxAttempts = 4,
  Duration retryBaseDelay = const Duration(milliseconds: 300),
}) async {
  if (url.trim().isEmpty) {
    throw ArgumentError.value(url, 'url', 'must not be empty');
  }
  if (filePath.trim().isEmpty) {
    throw ArgumentError.value(filePath, 'filePath', 'must not be empty');
  }
  if (expectedSize < 0) {
    throw ArgumentError.value(
      expectedSize,
      'expectedSize',
      'must be >= 0 (0 means unknown)',
    );
  }
  if (maxAttempts < 1) {
    throw ArgumentError.value(maxAttempts, 'maxAttempts', 'must be >= 1');
  }

  final normalizedHash = _normalizeExpectedHash(expectedHash);
  final target = File(filePath).absolute;
  final parent = target.parent;
  await parent.create(recursive: true);

  _throwIfCancelled(cancelToken, url);

  // Reuse a complete, verified cached file without touching the network.
  if (await target.exists()) {
    if (await _isValidFinalFile(target, normalizedHash, expectedSize)) {
      final size = await target.length();
      onProgress(size, expectedSize > 0 ? expectedSize : size);
      return target.path;
    }
    await _safeDelete(target);
  }

  final part = File('${target.path}.part');
  final client = dio ?? DioFactory.downloadDio;

  // A complete checkpoint can be verified and promoted without downloading.
  if (await part.exists()) {
    final partLength = await part.length();
    final partIsCompleteBySize = expectedSize > 0 && partLength == expectedSize;
    if (partLength > 0 &&
        (partIsCompleteBySize ||
            (expectedSize == 0 && normalizedHash.isNotEmpty))) {
      if (await _isValidCompletePart(part, normalizedHash, expectedSize)) {
        await _finalizePart(part, target);
        final size = await target.length();
        onProgress(size, expectedSize > 0 ? expectedSize : size);
        return target.path;
      }
      // Completed-length checkpoint failed verification: stale/corrupt bytes.
      if (partIsCompleteBySize) {
        await _safeDelete(part);
      }
    } else if (partLength > 0 &&
        expectedSize == 0 &&
        normalizedHash.isEmpty) {
      // Cannot verify a checkpoint without hash or reliable total length.
      await _safeDelete(part);
    }
  }

  Object? lastError;
  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    _throwIfCancelled(cancelToken, url);
    try {
      return await _transferAttempt(
        client: client,
        url: url,
        target: target,
        part: part,
        expectedHash: normalizedHash,
        expectedSize: expectedSize,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    } on _FatalTransferException {
      rethrow;
    } catch (error) {
      if (_isCancellation(error, cancelToken)) {
        rethrow;
      }
      lastError = error;

      final isRetryable = error is _RetryableTransferException ||
          (error is DioException && _isRetryableDioException(error));
      if (!isRetryable) {
        rethrow;
      }
      if (attempt >= maxAttempts) {
        rethrow;
      }
    }

    await _waitBeforeRetry(
      _backoffDelay(retryBaseDelay, attempt),
      cancelToken,
      url,
    );
  }

  throw lastError ?? _FatalTransferException('update transfer failed');
}

Future<String> _transferAttempt({
  required Dio client,
  required String url,
  required File target,
  required File part,
  required String expectedHash,
  required int expectedSize,
  required CancelToken cancelToken,
  required void Function(int received, int total) onProgress,
}) async {
  _throwIfCancelled(cancelToken, url);

  var offset = await part.exists() ? await part.length() : 0;
  if (expectedSize > 0 && offset > expectedSize) {
    await _safeDelete(part);
    offset = 0;
  }

  final requestHeaders = <String, dynamic>{
    'accept-encoding': 'identity',
  };
  if (offset > 0) {
    requestHeaders['Range'] = 'bytes=$offset-';
  }

  final response = await client.get<ResponseBody>(
    url,
    options: Options(
      responseType: ResponseType.stream,
      headers: requestHeaders,
      validateStatus: (status) =>
          status == 200 || status == 206 || status == 416,
      receiveTimeout: const Duration(seconds: 30),
    ),
    cancelToken: cancelToken,
  );

  _throwIfCancelled(cancelToken, url);
  final status = response.statusCode ?? 0;
  final body = response.data;

  if (status == 416) {
    await _discardBody(body);
    final unsatisfiedTotal =
        _parseUnsatisfiedTotal(response.headers.value('content-range'));
    if (offset > 0 && unsatisfiedTotal != null && unsatisfiedTotal == offset) {
      if (expectedSize > 0 && unsatisfiedTotal != expectedSize) {
        await _safeDelete(part);
        throw _FatalTransferException(
          '远端文件大小 $unsatisfiedTotal 与预期 $expectedSize 不一致',
        );
      }
      final expectedTotal =
          expectedSize > 0 ? expectedSize : unsatisfiedTotal;
      final actualLength = await part.length();
      if (actualLength != expectedTotal) {
        await _safeDelete(part);
        throw _FatalTransferException(
          '断点文件大小 $actualLength 与远端总长 $expectedTotal 不一致',
        );
      }
      if (expectedHash.isNotEmpty &&
          !await _matchesExpectedHash(part, expectedHash)) {
        await _safeDelete(part);
        throw _FatalTransferException('文件完整性验证失败: 期望 $expectedHash');
      }
      await _finalizePart(part, target);
      onProgress(actualLength, expectedTotal);
      return target.path;
    }
    // Unsatisfiable range without a matching complete checkpoint: discard and
    // let the bounded retry start from zero.
    await _safeDelete(part);
    throw _RetryableTransferException(
      '服务器拒绝断点范围 (416)，将从头重试',
    );
  }

  if (body == null) {
    throw _RetryableTransferException('下载响应缺少响应体');
  }

  int? responseTotal;
  var append = false;

  if (status == 206) {
    final range = _parseContentRange(response.headers.value('content-range'));
    if (range == null) {
      await _safeDelete(part);
      throw _RetryableTransferException('206 响应缺少有效的 Content-Range');
    }
    if (range.start != offset) {
      await _safeDelete(part);
      throw _RetryableTransferException(
        'Content-Range 起点 ${range.start} 与断点 $offset 不一致',
      );
    }
    responseTotal = range.total;
    append = offset > 0;
  } else if (status == 200) {
    // Server ignored Range (or this was a fresh request): restart from zero.
    responseTotal = _parseContentLength(response.headers);
    append = false;
    offset = 0;
  } else {
    await _discardBody(body);
    throw _FatalTransferException('意外的下载状态码: $status');
  }

  if (expectedSize > 0 &&
      responseTotal != null &&
      responseTotal != expectedSize) {
    await _discardBody(body);
    await _safeDelete(part);
    throw _FatalTransferException(
      '远端文件大小 $responseTotal 与预期 $expectedSize 不一致',
    );
  }

  final total = expectedSize > 0
      ? expectedSize
      : (responseTotal != null && responseTotal > 0 ? responseTotal : 0);

  // Without hash we must have a reliable total length from either caller or
  // response; otherwise completeness cannot be established.
  if (expectedHash.isEmpty && total <= 0) {
    await _discardBody(body);
    await _safeDelete(part);
    throw _FatalTransferException(
      '缺少哈希且无法确定可靠总长度，拒绝不完整下载',
    );
  }

  final mode = append ? FileMode.append : FileMode.write;
  final sink = part.openWrite(mode: mode);
  var received = append ? offset : 0;
  var sinkClosed = false;

  try {
    onProgress(received, total);
    await _pumpStream(
      stream: body.stream,
      cancelToken: cancelToken,
      url: url,
      onChunk: (chunk) {
        if (chunk.isEmpty) {
          return;
        }
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && received > total) {
          throw _FatalTransferException(
            '接收字节数 $received 超过总长度 $total',
          );
        }
        onProgress(received, total);
      },
    );
    _throwIfCancelled(cancelToken, url);
    await sink.flush();
    await sink.close();
    sinkClosed = true;
  } on _FatalTransferException {
    await _closeSinkQuietly(sink, sinkClosed);
    await _safeDelete(part);
    rethrow;
  } catch (error) {
    if (_isCancellation(error, cancelToken)) {
      // Keep the valid partial checkpoint so the next call can resume.
      await _closeSinkQuietly(sink, sinkClosed);
      rethrow;
    }
    if (error is _RetryableTransferException) {
      await _closeSinkQuietly(sink, sinkClosed);
      rethrow;
    }
    await _closeSinkQuietly(sink, sinkClosed);
    throw _RetryableTransferException('下载中断: $error');
  }

  final actualLength = await part.length();
  if (total > 0 && actualLength != total) {
    if (actualLength > total) {
      await _safeDelete(part);
      throw _FatalTransferException(
        '文件长度 $actualLength 超过总长度 $total',
      );
    }
    throw _RetryableTransferException(
      '文件不完整: 已接收 $actualLength / $total',
    );
  }

  if (expectedHash.isNotEmpty) {
    final actualHash = await _fileSha256(part);
    if (actualHash.toLowerCase() != expectedHash) {
      await _safeDelete(part);
      throw _FatalTransferException(
        '文件完整性验证失败: 期望 $expectedHash，实际 $actualHash',
      );
    }
  } else {
    if (total <= 0 || actualLength != total) {
      await _safeDelete(part);
      throw _FatalTransferException(
        '缺少哈希且无法验证完整长度 (收到 $actualLength, 预期 $total)',
      );
    }
  }

  if (expectedSize > 0 && actualLength != expectedSize) {
    await _safeDelete(part);
    throw _FatalTransferException(
      '文件长度 $actualLength 与预期 $expectedSize 不一致',
    );
  }

  await _finalizePart(part, target);
  onProgress(actualLength, total > 0 ? total : actualLength);
  return target.path;
}

Future<void> _closeSinkQuietly(IOSink sink, bool alreadyClosed) async {
  if (alreadyClosed) {
    return;
  }
  try {
    await sink.flush();
  } catch (_) {
    // ignore
  }
  try {
    await sink.close();
  } catch (_) {
    // ignore
  }
}
