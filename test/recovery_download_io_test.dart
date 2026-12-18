import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/file_downloader.dart';

void main() {
  test('损坏断点状态被丢弃并完整重下，完成后不残留状态文件', () async {
    final dir = await Directory.systemTemp.createTemp('pica-recovery-resume-');
    addTearDown(() => dir.delete(recursive: true));
    final data = List<int>.generate(4096, (i) => i % 251);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      final range = req.headers.value('range');
      if (req.method == 'HEAD') {
        req.response.contentLength = data.length;
        await req.response.close();
        return;
      }
      if (range == null) {
        req.response.statusCode = 200;
        req.response.contentLength = data.length;
        req.response.add(data);
      } else {
        final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
        final start = int.parse(match.group(1)!);
        final end = int.parse(match.group(2)!);
        final bytes = data.sublist(start, end + 1);
        req.response.statusCode = 206;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${data.length}',
        );
        req.response.contentLength = bytes.length;
        req.response.add(bytes);
      }
      await req.response.close();
    });

    final savePath = '${dir.path}${Platform.pathSeparator}file.bin';
    await File(savePath).writeAsBytes([1, 2, 3]);
    await File('$savePath.download').writeAsString('broken-status');
    final downloader = FileDownloader(
      'http://${server.address.address}:${server.port}/file',
      savePath,
      null,
    );
    final statuses = await downloader.start().toList();
    expect(statuses.last.isFinished, isTrue);
    expect(await File(savePath).readAsBytes(), data);
    expect(await File('$savePath.download').exists(), isFalse);
  });

  test('服务器忽略 Range 返回 200 时拒绝写入错误偏移并保留断点', () async {
    final dir = await Directory.systemTemp.createTemp('pica-recovery-range-');
    addTearDown(() => dir.delete(recursive: true));
    final data = List<int>.generate(4096, (i) => i % 251);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (req.method == 'HEAD') {
        req.response.contentLength = data.length;
        await req.response.close();
        return;
      }
      // 忽略 Range，总是返回 200 与完整内容。
      req.response.statusCode = 200;
      req.response.contentLength = data.length;
      req.response.add(data);
      await req.response.close();
    });

    final savePath = '${dir.path}${Platform.pathSeparator}file.bin';
    await File(savePath).writeAsBytes(List<int>.filled(data.length, 0));
    final statusFile = File('$savePath.download');
    await statusFile.writeAsString('0-${data.length}-100');
    final downloader = FileDownloader(
      'http://${server.address.address}:${server.port}/file',
      savePath,
      null,
    );
    await expectLater(downloader.start().toList(), throwsA(anything));
    expect(await statusFile.exists(), isTrue);
    expect(await statusFile.readAsString(), '0-${data.length}-100');
  });

  test('并发写入同一页不产生临时文件残留或内容损坏', () async {
    final dir = await Directory.systemTemp.createTemp('pica-recovery-write-');
    addTearDown(() => dir.delete(recursive: true));
    final gif = base64Decode(
      'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
    );
    final updated = Uint8List.fromList(gif)..[13] = 127;
    final page = File(
      '${dir.path}${Platform.pathSeparator}1${Platform.pathSeparator}0.jpg',
    );
    await Future.wait([
      for (var i = 0; i < 12; i++)
        writeDownloadedImage(page, i.isEven ? gif : updated),
    ]);
    final finalBytes = await page.readAsBytes();
    expect(finalBytes, anyOf(equals(gif), equals(updated)));
    final leftovers = await page.parent
        .list()
        .where((e) => e.path.endsWith('.part') || e.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('写入失败不损坏旧文件并释放同页写锁', () async {
    final dir = await Directory.systemTemp.createTemp(
      'pica-recovery-write-fail-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final gif = base64Decode(
      'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
    );
    final page = File(
      '${dir.path}${Platform.pathSeparator}1${Platform.pathSeparator}0.jpg',
    );
    await writeDownloadedImage(page, gif);

    await expectLater(
      writeDownloadedImage(page, [1, 2, 3]),
      throwsA(isA<FormatException>()),
    );
    expect(await page.readAsBytes(), gif);

    // 目标路径暂时被目录占用导致落盘失败，旧文件保留且锁释放后仍可成功写入。
    await page.delete();
    await Directory(page.path).create(recursive: true);
    await expectLater(writeDownloadedImage(page, gif), throwsA(anything));
    await Directory(page.path).delete();
    await writeDownloadedImage(page, gif);
    expect(await page.readAsBytes(), gif);
    final leftovers = await page.parent
        .list()
        .where((e) => e.path.endsWith('.part') || e.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });
}
