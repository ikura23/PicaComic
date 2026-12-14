import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download.dart';

void main() {
  test('空下载不覆盖旧页，成功写入后不残留临时文件', () async {
    final dir = await Directory.systemTemp.createTemp('pica-write-');
    addTearDown(() => dir.delete(recursive: true));
    final page = File('${dir.path}/1/23.jpg');
    final original = base64Decode(
      'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
    );
    await writeDownloadedImage(page, original);
    await expectLater(
      writeDownloadedImage(page, utf8.encode('<html>error</html>')),
      throwsFormatException,
    );
    await expectLater(writeDownloadedImage(page, []), throwsFormatException);
    expect(await page.readAsBytes(), original);
    final updated = [...original]..[13] = 127;
    await writeDownloadedImage(page, updated);
    expect(await page.readAsBytes(), updated);
    expect(await page.parent.list().length, 1);
    await File('${page.parent.path}/cover.jpg').writeAsBytes([1]);
    await File('${page.parent.path}/.page-1.part').writeAsBytes([2]);
    expect(await countDownloadedPages(page.parent), 1);
  });
}
