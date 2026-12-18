import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/file_downloader.dart';

Future<Directory> _tempDir(String prefix) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  return dir;
}

Future<HttpServer> _bindServer(
  Future<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() async {
    await server.close(force: true);
  });
  server.listen((request) async {
    try {
      await handler(request);
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  });
  return server;
}

String _url(HttpServer server) =>
    'http://${server.address.address}:${server.port}/file';

String _savePath(Directory dir) =>
    '${dir.path}${Platform.pathSeparator}file.bin';

Future<HttpServer> _serveRanged(
  List<int> data,
  List<String?> ranges, {
  bool ignoreRange = false,
}) {
  return _bindServer((request) async {
    if (request.method == 'HEAD') {
      request.response.contentLength = data.length;
      await request.response.close();
      return;
    }
    final range = request.headers.value('range');
    ranges.add(range);
    if (ignoreRange || range == null) {
      request.response.statusCode = 200;
      request.response.contentLength = data.length;
      request.response.add(data);
      await request.response.close();
      return;
    }
    final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
    if (match == null) {
      request.response.statusCode = 416;
      await request.response.close();
      return;
    }
    final start = int.parse(match.group(1)!);
    final end = int.parse(match.group(2)!);
    final bytes = data.sublist(start, end + 1);
    request.response.statusCode = 206;
    request.response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$end/${data.length}',
    );
    request.response.contentLength = bytes.length;
    request.response.add(bytes);
    await request.response.close();
  });
}

void main() {
  HttpOverrides? savedOverrides;
  setUp(() {
    savedOverrides = HttpOverrides.current;
  });
  tearDown(() {
    HttpOverrides.global = savedOverrides;
  });

  test('损坏断点状态被丢弃并从零完整重下', () async {
    final dir = await _tempDir('pica-range-corrupt-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final ranges = <String?>[];
    final server = await _serveRanged(data, ranges);
    final savePath = _savePath(dir);
    await File(savePath).writeAsBytes([9, 8, 7]);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('broken-status\n0-10-20');

    final downloader = FileDownloader(_url(server), savePath, null);
    final statuses = await downloader.start().toList();

    expect(ranges, ['bytes=0-4095']);
    expect(statuses.last.isFinished, isTrue);
    expect(statuses.last.downloadedBytes, data.length);
    expect(await File(savePath).readAsBytes(), data);
    expect(await statusFile.exists(), isFalse);
  });

  test('完整断点状态已全部下载时不重复请求并标记完成', () async {
    final dir = await _tempDir('pica-range-complete-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final ranges = <String?>[];
    final server = await _serveRanged(data, ranges);
    final savePath = _savePath(dir);
    await File(savePath).writeAsBytes(data);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-${data.length}');

    final downloader = FileDownloader(_url(server), savePath, null);
    final statuses = await downloader.start().toList();

    expect(ranges, isEmpty);
    expect(statuses.last.isFinished, isTrue);
    expect(statuses.last.downloadedBytes, data.length);
    expect(statuses.last.totalBytes, data.length);
    expect(await File(savePath).readAsBytes(), data);
    expect(await statusFile.exists(), isFalse);
  });

  test('断点续传 206 按已下载偏移写入且不破坏前缀', () async {
    final dir = await _tempDir('pica-range-resume-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final ranges = <String?>[];
    final server = await _serveRanged(data, ranges);
    final savePath = _savePath(dir);
    await File(savePath).writeAsBytes([
      ...data.sublist(0, 100),
      ...List<int>.filled(data.length - 100, 0xEE),
    ]);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-100');

    final downloader = FileDownloader(_url(server), savePath, null);
    final statuses = await downloader.start().toList();

    expect(ranges, ['bytes=100-4095']);
    expect(statuses.last.isFinished, isTrue);
    expect(await File(savePath).readAsBytes(), data);
    expect(await statusFile.exists(), isFalse);
  });

  test('Content-Range 起始偏移错误时拒绝写入并保留断点', () async {
    final dir = await _tempDir('pica-range-bad-offset-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final ranges = <String?>[];
    final server = await _bindServer((request) async {
      if (request.method == 'HEAD') {
        request.response.contentLength = data.length;
        await request.response.close();
        return;
      }
      ranges.add(request.headers.value('range'));
      request.response.statusCode = 206;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes 0-4095/${data.length}',
      );
      request.response.contentLength = data.length;
      request.response.add(data);
      await request.response.close();
    });
    final savePath = _savePath(dir);
    final original = [
      ...data.sublist(0, 100),
      ...List<int>.filled(data.length - 100, 0xEE),
    ];
    await File(savePath).writeAsBytes(original);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-100');

    final downloader = FileDownloader(_url(server), savePath, null);
    await expectLater(downloader.start().toList(), throwsA(anything));

    expect(ranges, ['bytes=100-4095']);
    expect(await statusFile.readAsString(), '0-${data.length}-100');
    expect(await File(savePath).readAsBytes(), original);
  });

  test('Content-Range 总长度错误时拒绝写入并保留断点', () async {
    final dir = await _tempDir('pica-range-bad-total-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final server = await _bindServer((request) async {
      if (request.method == 'HEAD') {
        request.response.contentLength = data.length;
        await request.response.close();
        return;
      }
      request.response.statusCode = 206;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes 100-4095/9999',
      );
      request.response.contentLength = data.length - 100;
      request.response.add(data.sublist(100));
      await request.response.close();
    });
    final savePath = _savePath(dir);
    final original = [
      ...data.sublist(0, 100),
      ...List<int>.filled(data.length - 100, 0xEE),
    ];
    await File(savePath).writeAsBytes(original);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-100');

    final downloader = FileDownloader(_url(server), savePath, null);
    await expectLater(downloader.start().toList(), throwsA(anything));

    expect(await statusFile.readAsString(), '0-${data.length}-100');
    expect(await File(savePath).readAsBytes(), original);
  });

  test('服务器忽略 Range 返回 200 时拒绝错误偏移并保留断点', () async {
    final dir = await _tempDir('pica-range-ignore-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final ranges = <String?>[];
    final server = await _serveRanged(data, ranges, ignoreRange: true);
    final savePath = _savePath(dir);
    final original = [
      ...data.sublist(0, 100),
      ...List<int>.filled(data.length - 100, 0xEE),
    ];
    await File(savePath).writeAsBytes(original);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-100');

    final downloader = FileDownloader(_url(server), savePath, null);
    await expectLater(downloader.start().toList(), throwsA(anything));

    expect(ranges, ['bytes=100-4095']);
    expect(await statusFile.readAsString(), '0-${data.length}-100');
    expect(await File(savePath).readAsBytes(), original);
  });

  test('兼容正常 HTTP 单段完整返回', () async {
    final dir = await _tempDir('pica-range-http200-');
    final data = List<int>.generate(4096, (i) => i % 251);
    final ranges = <String?>[];
    final server = await _serveRanged(data, ranges, ignoreRange: true);
    final savePath = _savePath(dir);

    final downloader = FileDownloader(_url(server), savePath, null);
    final statuses = await downloader.start().toList();

    expect(ranges, ['bytes=0-4095']);
    expect(statuses.last.isFinished, isTrue);
    expect(await File(savePath).readAsBytes(), data);
    expect(await File('$savePath.download').exists(), isFalse);
  });

  test('并发分块中单块失败会等待在途任务收尾并保留断点', () async {
    final dir = await _tempDir('pica-range-concurrent-');
    const total = 16 * 1024 * 1024 + 2;
    final firstBlockBytes = List<int>.generate(64, (i) => i % 251);
    final releaseFirst = Completer<void>();
    final secondArrived = Completer<void>();
    addTearDown(() {
      if (!releaseFirst.isCompleted) {
        releaseFirst.complete();
      }
    });
    final server = await _bindServer((request) async {
      if (request.method == 'HEAD') {
        request.response.contentLength = total;
        await request.response.close();
        return;
      }
      final range = request.headers.value('range')!;
      final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
      final start = int.parse(match.group(1)!);
      if (start == 0) {
        await releaseFirst.future;
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-63/$total',
        );
        request.response.contentLength = firstBlockBytes.length;
        request.response.add(firstBlockBytes);
        await request.response.close();
      } else {
        if (!secondArrived.isCompleted) {
          secondArrived.complete();
        }
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${start + 1}-${start + 10}/$total',
        );
        request.response.contentLength = 10;
        request.response.add(List<int>.filled(10, 1));
        await request.response.close();
      }
    });
    final savePath = _savePath(dir);
    final downloader = FileDownloader(
      _url(server),
      savePath,
      null,
      maxConcurrent: 2,
    );
    final statuses = <DownloadingStatus>[];
    Object? error;
    final done = Completer<void>();
    downloader.start().listen(
      statuses.add,
      onError: (Object e, StackTrace s) {
        error ??= e;
        if (!done.isCompleted) {
          done.complete();
        }
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete();
        }
      },
    );

    await secondArrived.future;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(done.isCompleted, isFalse);
    releaseFirst.complete();
    await done.future;

    expect(error, isNotNull);
    expect(statuses.any((status) => status.isFinished), isFalse);
    final statusFile = File('$savePath.download');
    expect(await statusFile.exists(), isTrue);
    final lines = await statusFile.readAsLines();
    expect(lines.first, '0-16777216-64');
    expect(lines.last, '16777216-$total-0');
    final raf = await File(savePath).open();
    final prefix = await raf.read(firstBlockBytes.length);
    await raf.close();
    expect(prefix, firstBlockBytes);
  });

  test('取消下载时释放文件句柄并保留已写断点', () async {
    final dir = await _tempDir('pica-range-cancel-');
    final data = List<int>.generate(64 * 1024, (i) => i % 251);
    const firstChunk = 16 * 1024;
    final allowRest = Completer<void>();
    addTearDown(() {
      if (!allowRest.isCompleted) {
        allowRest.complete();
      }
    });
    final server = await _bindServer((request) async {
      if (request.method == 'HEAD') {
        request.response.contentLength = data.length;
        await request.response.close();
        return;
      }
      final range = request.headers.value('range')!;
      final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
      final start = int.parse(match.group(1)!);
      final end = int.parse(match.group(2)!);
      request.response.statusCode = 206;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${data.length}',
      );
      request.response.contentLength = end - start + 1;
      request.response.add(data.sublist(start, start + firstChunk));
      await request.response.flush();
      await allowRest.future;
      request.response.add(data.sublist(start + firstChunk, end + 1));
      await request.response.close();
    });
    final savePath = _savePath(dir);
    final downloader = FileDownloader(_url(server), savePath, null);
    final statuses = <DownloadingStatus>[];
    Object? error;
    final done = Completer<void>();
    downloader.start().listen(
      statuses.add,
      onError: (Object e, StackTrace s) {
        error ??= e;
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete();
        }
      },
    );
    final statusFile = File('$savePath.download');
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!await statusFile.exists()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('断点状态未生成');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    await downloader.stop();
    await File(savePath).delete();
    expect(await File(savePath).exists(), isFalse);
    allowRest.complete();
    await done.future;

    expect(error, isNull);
    expect(statuses.any((status) => status.isFinished), isFalse);
    expect(await statusFile.exists(), isTrue);
    expect(await statusFile.readAsString(), '0-${data.length}-$firstChunk');
  });

  test('取消发生在获取文件大小时也不会泄漏文件句柄', () async {
    final dir = await _tempDir('pica-range-cancel-head-');
    final headArrived = Completer<void>();
    final releaseHead = Completer<void>();
    addTearDown(() {
      if (!releaseHead.isCompleted) {
        releaseHead.complete();
      }
    });
    final server = await _bindServer((request) async {
      if (request.method == 'HEAD') {
        if (!headArrived.isCompleted) {
          headArrived.complete();
        }
        await releaseHead.future;
        request.response.contentLength = 4096;
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.contentLength = 0;
      await request.response.close();
    });
    final savePath = _savePath(dir);
    final downloader = FileDownloader(_url(server), savePath, null);
    final statuses = <DownloadingStatus>[];
    Object? error;
    final done = Completer<void>();
    downloader.start().listen(
      statuses.add,
      onError: (Object e, StackTrace s) {
        error ??= e;
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete();
        }
      },
    );

    await headArrived.future;
    await downloader.stop();
    releaseHead.complete();
    await done.future;

    expect(error, isNull);
    expect(statuses.any((status) => status.isFinished), isFalse);
    final file = File(savePath);
    if (await file.exists()) {
      await file.delete();
    }
    expect(await file.exists(), isFalse);
  });
}
