import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/file_downloader.dart';

List<int> _sampleData(int length) =>
    List<int>.generate(length, (index) => (index * 37 + 11) % 251);

Directory _createBuildTemp(String prefix) {
  final build = Directory('build');
  if (!build.existsSync()) build.createSync(recursive: true);
  return build.createTempSync(prefix);
}

void main() {
  test('取消发生在 HEAD 阶段时不删除已有文件也不发起数据请求', () async {
    final dir = _createBuildTemp('pica-safety-cancel-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final savePath = '${dir.path}${Platform.pathSeparator}existing.bin';
    final sentinel = utf8.encode('existing-complete-download');
    await File(savePath).writeAsBytes(sentinel);
    final headSeen = Completer<void>();
    final releaseHead = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var dataRequests = 0;
    server.listen((request) async {
      if (request.method == 'HEAD') {
        if (!headSeen.isCompleted) headSeen.complete();
        await releaseHead.future;
        request.response.contentLength = 4096;
        await request.response.close();
        return;
      }
      dataRequests++;
      request.response.statusCode = 200;
      request.response.contentLength = 4096;
      request.response.add(List<int>.filled(4096, 7));
      await request.response.close();
    });

    final downloader = FileDownloader(
      'http://${server.address.address}:${server.port}/file',
      savePath,
      null,
    );
    final streamDone = Completer<void>();
    final errors = <Object>[];
    downloader.start().listen(
      (_) {},
      onError: errors.add,
      onDone: () {
        if (!streamDone.isCompleted) streamDone.complete();
      },
    );
    await headSeen.future.timeout(const Duration(seconds: 5));
    await downloader.stop();
    releaseHead.complete();
    await streamDone.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(dataRequests, 0);
    expect(errors, isEmpty);
    expect(await File(savePath).readAsBytes(), sentinel);
    expect(await File('$savePath.download').exists(), isFalse);
  });

  test('有效断点记录从已下载偏移续传并保持最终字节完整', () async {
    final dir = _createBuildTemp('pica-safety-resume-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final data = _sampleData(4096);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requestedStarts = <int>[];
    server.listen((request) async {
      if (request.method == 'HEAD') {
        request.response.contentLength = data.length;
        await request.response.close();
        return;
      }
      final range = request.headers.value('range');
      if (range == null) {
        request.response.statusCode = 200;
        request.response.contentLength = data.length;
        request.response.add(data);
      } else {
        final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
        final start = int.parse(match.group(1)!);
        final end = int.parse(match.group(2)!);
        requestedStarts.add(start);
        final bytes = data.sublist(start, end + 1);
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${data.length}',
        );
        request.response.contentLength = bytes.length;
        request.response.add(bytes);
      }
      await request.response.close();
    });

    final savePath = '${dir.path}${Platform.pathSeparator}file.bin';
    final partial = [
      ...data.sublist(0, 2048),
      ...List<int>.filled(data.length - 2048, 0),
    ];
    await File(savePath).writeAsBytes(partial);
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-2048');

    final downloader = FileDownloader(
      'http://${server.address.address}:${server.port}/file',
      savePath,
      null,
    );
    final statuses = await downloader.start().toList();

    expect(statuses.last.isFinished, isTrue);
    expect(requestedStarts, [2048]);
    expect(await File(savePath).readAsBytes(), data);
    expect(await statusFile.exists(), isFalse);
    final leftovers = await dir
        .list()
        .where((entity) => entity.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });
}
