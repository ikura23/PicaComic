import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/utils/extensions.dart';

class FileDownloader{
  final String url;
  final String savePath;
  final String? proxy;
  final int maxConcurrent;

  FileDownloader(this.url, this.savePath, this.proxy,
      {this.maxConcurrent = 4});

  int _currentBytes = 0;

  int _lastBytes = 0;

  late int _fileSize;

  final _dio = Dio();

  RandomAccessFile? _file;

  Future<void> _writeLock = Future<void>.value();

  int _kChunkSize = 16 * 1024 * 1024;

  bool _canceled = false;

  late List<_DownloadBlock> _blocks;

  Future<void> _writeStatus() async{
    var file = File("$savePath.download");
    final temp = File("$savePath.download.tmp");
    try {
      await temp.writeAsString(
        _blocks.map((e) => e.toString()).join("\n"),
        flush: true,
      );
      try {
        await temp.rename(file.path);
      } on FileSystemException {
        if (await file.exists()) await file.delete();
        await temp.rename(file.path);
      }
    } catch (_) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _readStatus() async{
    var file = File("$savePath.download");
    if(!await file.exists()){
      return;
    }

    final lines = await file.readAsLines();
    final parsed = lines
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .map((e) => _DownloadBlock.fromString(e))
        .toList();
    if (!_validBlocks(parsed)) {
      throw const FormatException('invalid download status');
    }
    _blocks = parsed;
  }

  bool _validBlocks(List<_DownloadBlock> blocks) {
    if (_fileSize == 0) return blocks.isEmpty;
    if (blocks.isEmpty) return false;
    var cursor = 0;
    for (final block in blocks) {
      if (block.start != cursor || block.end <= block.start ||
          block.end > _fileSize) {
        return false;
      }
      final length = block.end - block.start;
      if (block.downloadedBytes < 0 || block.downloadedBytes > length) {
        return false;
      }
      cursor = block.end;
    }
    return cursor == _fileSize;
  }

  /// create file and write empty bytes
  Future<bool> _prepareFile(bool resume) async{
    if (_canceled) return false;
    var file = File(savePath);
    if(await file.exists()){
      if (_canceled) return false;
      if(resume && file.lengthSync() == _fileSize){
        if (_canceled) return false;
        _file = await file.open(mode: FileMode.append);
        if (_canceled) {
          await _closeFile(ignoreError: true);
          return false;
        }
        return true;
      } else {
        if (_canceled) return false;
        await file.delete();
      }
    }

    if (_canceled) return false;
    await file.create(recursive: true);
    if (_canceled) return false;
    _file = await file.open(mode: FileMode.append);
    if (_canceled) {
      await _closeFile(ignoreError: true);
      return false;
    }
    await _file!.truncate(_fileSize);
    if (_canceled) {
      await _closeFile(ignoreError: true);
      return false;
    }
    return false;
  }

  Future<void> _createTasks() async{
    if (_canceled) return;
    var res = await _dio.head(url);
    if (_canceled) return;
    var length = _responseHeader(res.headers, "content-length");
    final size = length == null ? null : int.tryParse(length.trim());
    if (size == null || size < 0) {
      throw Exception("无法获取文件大小，服务器未返回有效 Content-Length");
    }
    _fileSize = size;

    var resume = false;
    if (File("$savePath.download").existsSync()) {
      try {
        await _readStatus();
        if (_canceled) return;
        resume = true;
      } catch (_) {
        if (_canceled) return;
        // 损坏或与当前文件大小不匹配的断点记录必须丢弃，不能用于定位写入。
        _blocks = [];
        try {
          await File("$savePath.download").delete();
        } catch (_) {}
      }
    }

    if (_canceled) return;
    final resumed = await _prepareFile(resume);
    if (_canceled) return;
    if (!resumed) {
      resume = false;
      _blocks = [];
      _currentBytes = 0;
      await _deleteStatus();
    }

    if(resume){
      _currentBytes = _blocks.fold<int>(0,
              (previousValue, element) => previousValue + element.downloadedBytes);
    } else {
      if (_fileSize > 1024 * 1024 * 1024) {
        _kChunkSize = 64 * 1024 * 1024;
      } else if (_fileSize > 512 * 1024 * 1024) {
        _kChunkSize = 32 * 1024 * 1024;
      }

      _blocks = [];
      for(var i = 0; i < _fileSize; i += _kChunkSize) {
        var end = i + _kChunkSize;
        if (end > _fileSize) {
          _blocks.add(_DownloadBlock(i, _fileSize, 0, false));
        } else {
          _blocks.add(_DownloadBlock(i, i + _kChunkSize, 0, false));
        }
      }
    }
  }

  Stream<DownloadingStatus> start(){
    setProxy(proxy);
    var stream = StreamController<DownloadingStatus>();
    _download(stream);
    return stream.stream;
  }

  void _reportStatus(StreamController<DownloadingStatus> stream,
      {bool finished = false}) {
    stream.add(DownloadingStatus(_currentBytes, _fileSize, 0, finished));
  }

  void _download(StreamController<DownloadingStatus> resultStream) async{
    Timer? timer;
    try {
      // get file size
      await _createTasks();

      if (_canceled) return;

      // check if file is downloaded
      if (_currentBytes >= _fileSize) {
        final file = _file;
        if (file == null) {
          throw Exception("Download failed: file is not open");
        }
        await file.flush();
        final length = await file.length();
        await _closeFile();
        if (length != _fileSize) {
          throw Exception("Download failed: file size mismatch");
        }
        await _deleteStatus();
        _reportStatus(resultStream, finished: true);
        return;
      }

      _reportStatus(resultStream);

      timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if(_canceled || _currentBytes >= _fileSize){
          timer.cancel();
          return;
        }
        resultStream.add(DownloadingStatus(
            _currentBytes,
            _fileSize,
            _currentBytes - _lastBytes
        ));
        _lastBytes = _currentBytes;
      });

      // start downloading
      await _scheduleDownload();
      if (_canceled) return;
      final file = _file;
      if (file == null) {
        throw Exception("Download failed: file is not open");
      }
      await file.flush();
      final length = await file.length();
      await _closeFile();

      // check if download is finished before discarding resume state
      if(_currentBytes < _fileSize || length != _fileSize){
        throw Exception("Download failed: Expected $_fileSize bytes, "
            "but only $_currentBytes bytes downloaded.");
      }

      await _deleteStatus();
      resultStream.add(DownloadingStatus(_currentBytes, _fileSize, 0, true));
    }
    catch(e, s){
      if (!_canceled && !resultStream.isClosed) {
        resultStream.addError(e, s);
      }
    } finally {
      timer?.cancel();
      await _closeFile(ignoreError: true);
      if (!resultStream.isClosed) {
        await resultStream.close();
      }
    }
  }

  Future<void> _closeFile({bool ignoreError = false}) async {
    final file = _file;
    _file = null;
    if (file == null) {
      return;
    }
    if (ignoreError) {
      try {
        await file.close();
      } catch (_) {}
    } else {
      await file.close();
    }
  }

  Future<void> _deleteStatus() async {
    final file = File("$savePath.download");
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  Future<void> _scheduleDownload() async{
    final tasks = <Future<void>>{};
    Object? firstError;
    StackTrace? firstStack;
    while (!_canceled) {
      if (tasks.length >= maxConcurrent) {
        await Future.any(tasks);
        continue;
      }
      if (firstError != null) {
        break;
      }
      final block = _blocks.firstWhereOrNull((element) =>
      !element.downloading &&
          element.end - element.start > element.downloadedBytes
      );
      if(block == null){
        break;
      }
      block.downloading = true;
      late Future<void> task;
      task = _fetchBlock(block).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          firstError ??= error;
          firstStack ??= stack;
        },
      ).whenComplete(() {
        tasks.remove(task);
      });
      tasks.add(task);
    }
    // Wait for all in-flight tasks so no write continues after failure is
    // reported to the caller, then propagate the first error.
    await Future.wait(tasks.toList());
    if (firstError != null && !_canceled) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }

  Future<void> _writeChunk(_DownloadBlock block, List<int> bytes) {
    if (bytes.isEmpty) return Future<void>.value();
    final completer = Completer<void>();
    _writeLock = _writeLock.then((_) async {
      try {
        if (_canceled) {
          completer.complete();
          return;
        }
        final file = _file;
        if (file == null) {
          throw StateError('下载文件已关闭');
        }
        await file.setPosition(block.start + block.downloadedBytes);
        await file.writeFrom(bytes);
        block.downloadedBytes += bytes.length;
        _currentBytes += bytes.length;
        await _writeStatus();
        completer.complete();
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  Future<void> _fetchBlock(_DownloadBlock block) async{
    final start = block.start;
    final end = block.end;

    if(start >= _fileSize){
      return;
    }

    try {
      final offset = start + block.downloadedBytes;
      final requestedEnd = end - 1;
      var options = Options(
        responseType: ResponseType.stream,
        headers: {
          "Range": "bytes=$offset-$requestedEnd",
          "Accept": "*/*",
          "Accept-Encoding": "deflate, gzip",
        },
        preserveHeaderCase: true,
        validateStatus: (status) => status != null && status >= 200 && status < 300,
      );
      var res = await _dio.get<ResponseBody>(url, options: options);
      if(_canceled) return;
      final body = res.data;
      if(body == null){
        throw Exception("Failed to block $start-$end");
      }

      final status = res.statusCode;
      final int responseLimit;
      if (status == 200) {
        if (offset != 0) {
          throw Exception("服务器不支持断点续传（HTTP 200）");
        }
        if (end - start < _fileSize) {
          throw Exception("服务器不支持分块下载（HTTP 200）");
        }
        responseLimit = _fileSize;
      } else if (status == 206) {
        final range = _parseContentRange(
          _responseHeader(res.headers, "content-range"),
        );
        if (range == null ||
            range.start != offset ||
            range.end < range.start ||
            range.end > requestedEnd ||
            range.total != _fileSize) {
          throw Exception("服务器返回的 Content-Range 与请求不一致");
        }
        responseLimit = range.end - range.start + 1;
      } else {
        throw Exception("服务器返回异常状态（HTTP $status）");
      }

      final before = block.downloadedBytes;
      var received = 0;
      var buffer = <int>[];
      Future<void> flushBuffer() async {
        if (buffer.isEmpty) return;
        final bytes = buffer;
        buffer = <int>[];
        await _writeChunk(block, bytes);
      }

      await for (var data in body.stream) {
        if(_canceled) return;
        if (data.isEmpty) continue;
        final blockRemaining =
            end - start - block.downloadedBytes - buffer.length;
        final responseRemaining = responseLimit - received;
        if (data.length > blockRemaining || data.length > responseRemaining) {
          throw Exception("服务器返回的数据超出请求范围");
        }
        received += data.length;
        buffer.addAll(data);
        if(buffer.length >= 16 * 1024){
          await flushBuffer();
          if (_canceled) return;
        }
      }
      if (_canceled) return;
      await flushBuffer();
      if (_canceled) return;
      if (block.downloadedBytes == before) {
        throw Exception("服务器返回空数据（$start-$end）");
      }
    } finally {
      block.downloading = false;
    }
  }

  Future<void> stop() async{
    _canceled = true;
    try {
      await _writeLock;
    } catch (_) {}
    await _closeFile(ignoreError: true);
  }
}

String? _responseHeader(Headers headers, String name) {
  final target = name.toLowerCase();
  for (final entry in headers.map.entries) {
    if (entry.key.toLowerCase() == target) {
      return entry.value.isEmpty ? null : entry.value.first;
    }
  }
  return null;
}

_ContentRange? _parseContentRange(String? value) {
  if (value == null) return null;
  final match = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$', caseSensitive: false)
      .firstMatch(value.trim());
  if (match == null) return null;
  final start = int.tryParse(match.group(1)!);
  final end = int.tryParse(match.group(2)!);
  final total = int.tryParse(match.group(3)!);
  if (start == null || end == null || total == null) return null;
  return _ContentRange(start, end, total);
}

class _ContentRange {
  final int start;
  final int end;
  final int total;

  const _ContentRange(this.start, this.end, this.total);
}

class DownloadingStatus{
  /// The current downloaded bytes
  final int downloadedBytes;
  /// The total bytes of the file
  final int totalBytes;
  /// Whether the download is finished
  final bool isFinished;
  /// The download speed in bytes per second
  final int bytesPerSecond;

  const DownloadingStatus(this.downloadedBytes, this.totalBytes, this.bytesPerSecond,
      [this.isFinished = false]);

  @override
  String toString() {
    return "Downloaded: $downloadedBytes/$totalBytes ${isFinished ? "Finished" : ""}";
  }
}

class _DownloadBlock{
  final int start;
  final int end;
  int downloadedBytes;
  bool downloading;

  _DownloadBlock(this.start, this.end, this.downloadedBytes, this.downloading);

  @override
  String toString() {
    return "$start-$end-$downloadedBytes";
  }

  factory _DownloadBlock.fromString(String str) {
    final parts = str.split("-");
    if (parts.length != 3) {
      throw const FormatException('invalid download block');
    }
    final start = int.parse(parts[0]);
    final end = int.parse(parts[1]);
    final downloaded = int.parse(parts[2]);
    if (start < 0 || end < start || downloaded < 0) {
      throw const FormatException('invalid download block');
    }
    return _DownloadBlock(start, end, downloaded, false);
  }
}
