import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/settings/update_transfer.dart';

List<int> _makeData(int length, int seed) {
  return List<int>.generate(length, (i) => (i * 31 + seed * 17 + 7) & 0xff);
}

String _sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

Dio _testDio() => Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 10),
      ),
    );

Future<void> _serveRange(
  HttpRequest request,
  List<int> data, {
  bool ignoreRange = false,
}) async {
  final response = request.response;
  final range = request.headers.value('range');
  if (!ignoreRange && range != null && range.startsWith('bytes=')) {
    final spec = range.substring('bytes='.length);
    final start = int.tryParse(spec.split('-').first) ?? 0;
    if (start >= data.length) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('content-range', 'bytes */${data.length}');
      response.contentLength = 0;
      await response.close();
      return;
    }
    final remaining = data.sublist(start);
    response.statusCode = HttpStatus.partialContent;
    response.headers
        .set('content-range', 'bytes $start-${data.length - 1}/${data.length}');
    response.contentLength = remaining.length;
    response.add(remaining);
    await response.close();
    return;
  }
  response.statusCode = HttpStatus.ok;
  response.contentLength = data.length;
  response.add(data);
  await response.close();
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('release521_transfer_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('全新下载：校验哈希与大小，返回绝对路径且不残留 .part', () async {
    final data = _makeData(4096, 1);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}update.apk';
    final progress = <List<int>>[];
    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/update.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (received, total) => progress.add([received, total]),
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(result, File(target).absolute.path);
    expect(await File(result).readAsBytes(), data);
    expect(await File('$result.part').exists(), isFalse);
    expect(requests, hasLength(1));
    expect(requests.single, isNull);
    expect(progress, isNotEmpty);
    expect(progress.last[0], data.length);
    expect(progress.last[1], data.length);
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i][0], greaterThanOrEqualTo(progress[i - 1][0]));
    }
    await server.close(force: true);
  });

  test('缓存命中：已存在校验通过的完整文件直接复用，不发起请求', () async {
    final data = _makeData(2048, 2);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}cached.apk';
    await File(target).writeAsBytes(data);
    final progress = <List<int>>[];
    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/cached.apk',
      filePath: target,
      expectedHash: 'sha256:${_sha256Of(data)}',
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (received, total) => progress.add([received, total]),
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(result, File(target).absolute.path);
    expect(requests, isEmpty);
    expect(await File(result).readAsBytes(), data);
    expect(progress.last, [data.length, data.length]);
    await server.close(force: true);
  });

  test('断点续传：发送 Range 并校验 206 Content-Range，只追加剩余字节', () async {
    final data = _makeData(3000, 3);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}resume.apk';
    final part = File('$target.part');
    await part.writeAsBytes(data.sublist(0, 1200));

    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/resume.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (_, __) {},
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(requests, ['bytes=1200-']);
    expect(await File(result).readAsBytes(), data);
    expect(await part.exists(), isFalse);
    await server.close(force: true);
  });

  test('服务器忽略 Range 返回 200：截断旧断点后从头写入，不混文件', () async {
    final data = _makeData(2600, 4);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data, ignoreRange: true);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}restart.apk';
    await File('$target.part').writeAsBytes(data.sublist(0, 1200));

    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/restart.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (_, __) {},
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(requests, ['bytes=1200-']);
    expect(await File(result).readAsBytes(), data);
    await server.close(force: true);
  });

  test('陈旧的完整长度 .part 哈希不符：丢弃后从零重新下载', () async {
    final data = _makeData(2400, 5);
    final stale = _makeData(2400, 99);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}stale.apk';
    await File('$target.part').writeAsBytes(stale);

    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/stale.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (_, __) {},
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(requests, [null]);
    expect(await File(result).readAsBytes(), data);
    await server.close(force: true);
  });

  test('哈希不匹配：抛错、不生成目标文件、清理无效 .part 且不重试', () async {
    final data = _makeData(1500, 6);
    final wrong = _makeData(1500, 77);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, wrong);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}bad.apk';
    await expectLater(
      transferUpdate(
        url: 'http://127.0.0.1:${server.port}/bad.apk',
        filePath: target,
        expectedHash: _sha256Of(data),
        expectedSize: data.length,
        cancelToken: CancelToken(),
        onProgress: (_, __) {},
        dio: _testDio(),
        retryBaseDelay: Duration.zero,
      ),
      throwsA(isA<Exception>()),
    );

    expect(requests, hasLength(1));
    expect(await File(target).exists(), isFalse);
    expect(await File('$target.part').exists(), isFalse);
    await server.close(force: true);
  });

  test('缺少哈希且无法确定总长度：拒绝不完整下载', () async {
    final data = _makeData(1024, 7);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      request.response.statusCode = HttpStatus.ok;
      // No contentLength -> chunked, no reliable total length.
      request.response.add(data);
      await request.response.close();
    });

    final target = '${tempDir.path}${Platform.pathSeparator}unknown.apk';
    await expectLater(
      transferUpdate(
        url: 'http://127.0.0.1:${server.port}/unknown.apk',
        filePath: target,
        expectedHash: '',
        expectedSize: 0,
        cancelToken: CancelToken(),
        onProgress: (_, __) {},
        dio: _testDio(),
        retryBaseDelay: Duration.zero,
      ),
      throwsA(isA<Exception>()),
    );

    expect(requests, hasLength(1));
    expect(await File(target).exists(), isFalse);
    expect(await File('$target.part').exists(), isFalse);
    await server.close(force: true);
  });

  test('缺少哈希但给定可靠总长：按长度校验后成功', () async {
    final data = _makeData(1800, 8);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}sizeonly.apk';
    var lastTotal = 0;
    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/sizeonly.apk',
      filePath: target,
      expectedHash: '',
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (received, total) => lastTotal = total,
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(await File(result).readAsBytes(), data);
    expect(lastTotal, data.length);
    await server.close(force: true);
  });

  test('用户取消：不重试、保留有效断点，随后续传完成', () async {
    final data = _makeData(262144, 9);
    final requests = <String?>[];
    final cancelled = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      if (!cancelled.isCompleted) {
        cancelled.complete();
      }
      await server.close(force: true);
    });
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      if (requests.length > 1) {
        await _serveRange(request, data);
        return;
      }
      final response = request.response;
      try {
        response.statusCode = HttpStatus.ok;
        response.contentLength = data.length;
        response.bufferOutput = false;
        response.add(data.sublist(0, 65536));
        await response.flush();
        await cancelled.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () {},
        );
        await response.close();
      } catch (_) {
        // Client disconnected after cancellation.
      }
    });

    final target = '${tempDir.path}${Platform.pathSeparator}cancel.apk';
    final cancelToken = CancelToken();
    cancelToken.whenCancel.then((_) {
      if (!cancelled.isCompleted) {
        cancelled.complete();
      }
    });
    await expectLater(
      transferUpdate(
        url: 'http://127.0.0.1:${server.port}/cancel.apk',
        filePath: target,
        expectedHash: _sha256Of(data),
        expectedSize: data.length,
        cancelToken: cancelToken,
        onProgress: (received, total) {
          if (received > 0) {
            cancelToken.cancel('user cancelled');
          }
        },
        dio: _testDio(),
        retryBaseDelay: Duration.zero,
      ),
      throwsA(
        anyOf(
          isA<DioException>(),
          isA<Exception>(),
        ),
      ),
    );

    expect(cancelToken.isCancelled, isTrue);
    expect(requests, hasLength(1));
    final part = File('$target.part');
    expect(await part.exists(), isTrue);
    final checkpoint = await part.length();
    expect(checkpoint, greaterThan(0));
    expect(checkpoint, lessThan(data.length));
    expect(await File(target).exists(), isFalse);

    final resumed = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/cancel.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (_, __) {},
      dio: _testDio(),
      retryBaseDelay: Duration.zero,
    );

    expect(requests, hasLength(2));
    expect(requests.last, 'bytes=$checkpoint-');
    expect(await File(resumed).readAsBytes(), data);
  });

  test('传输中断：有限退避重试并从保留断点续传', () async {
    final data = _makeData(3500, 10);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
    });
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      if (requests.length == 1) {
        try {
          final socket =
              await request.response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Length: ${data.length}\r\n'
            'Content-Type: application/octet-stream\r\n'
            'Connection: close\r\n'
            '\r\n',
          );
          socket.add(data.sublist(0, 900));
          await socket.flush();
          await socket.close();
        } catch (_) {
          // The client may close early after detecting the truncation.
        }
        return;
      }
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}retry.apk';
    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/retry.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: data.length,
      cancelToken: CancelToken(),
      onProgress: (_, __) {},
      dio: _testDio(),
      maxAttempts: 3,
      retryBaseDelay: Duration.zero,
    );

    expect(requests, hasLength(2));
    expect(requests.last, isNotNull);
    expect(await File(result).readAsBytes(), data);
  });

  test('416 且断点与远端总长不符：丢弃坏断点后从头重试成功', () async {
    final data = _makeData(2000, 11);
    final oversized = _makeData(3000, 88);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}range416.apk';
    await File('$target.part').writeAsBytes(oversized);

    final result = await transferUpdate(
      url: 'http://127.0.0.1:${server.port}/range416.apk',
      filePath: target,
      expectedHash: _sha256Of(data),
      expectedSize: 0,
      cancelToken: CancelToken(),
      onProgress: (_, __) {},
      dio: _testDio(),
      maxAttempts: 3,
      retryBaseDelay: Duration.zero,
    );

    expect(requests, hasLength(2));
    expect(requests.first, 'bytes=3000-');
    expect(requests.last, isNull);
    expect(await File(result).readAsBytes(), data);
    await server.close(force: true);
  });

  test('远端大小与 expectedSize 不符：非重试失败', () async {
    final data = _makeData(1600, 12);
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      await _serveRange(request, data);
    });

    final target = '${tempDir.path}${Platform.pathSeparator}mismatch.apk';
    await expectLater(
      transferUpdate(
        url: 'http://127.0.0.1:${server.port}/mismatch.apk',
        filePath: target,
        expectedHash: _sha256Of(data),
        expectedSize: data.length - 1,
        cancelToken: CancelToken(),
        onProgress: (_, __) {},
        dio: _testDio(),
        retryBaseDelay: Duration.zero,
      ),
      throwsA(isA<Exception>()),
    );

    expect(requests, hasLength(1));
    expect(await File(target).exists(), isFalse);
    expect(await File('$target.part').exists(), isFalse);
    await server.close(force: true);
  });

  test('404 不重试', () async {
    final requests = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.headers.value('range'));
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('not found');
      await request.response.close();
    });

    final target = '${tempDir.path}${Platform.pathSeparator}notfound.apk';
    await expectLater(
      transferUpdate(
        url: 'http://127.0.0.1:${server.port}/notfound.apk',
        filePath: target,
        expectedHash: '',
        expectedSize: 100,
        cancelToken: CancelToken(),
        onProgress: (_, __) {},
        dio: _testDio(),
        retryBaseDelay: Duration.zero,
      ),
      throwsA(isA<DioException>()),
    );

    expect(requests, hasLength(1));
    expect(await File(target).exists(), isFalse);
    await server.close(force: true);
  });
}
