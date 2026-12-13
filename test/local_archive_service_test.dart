import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';

File _writeTestZip(Directory dir, String name, Map<String, List<int>> files) {
  final arch = archive.Archive();
  for (final entry in files.entries) {
    arch.addFile(
      archive.ArchiveFile(entry.key, entry.value.length, entry.value),
    );
  }
  final encoded = archive.ZipEncoder().encode(arch)!;
  final out = File('${dir.path}${Platform.pathSeparator}$name');
  out.writeAsBytesSync(encoded, flush: true);
  return out;
}

void main() {
  group('本地压缩包免解压扫描与自动认源测试', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pica_archive_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('扫描 CBZ 自动跳过垃圾文件、自然序排列页码并解析 ComicInfo.xml', () {
      const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<ComicInfo>
  <Title>测试压缩包漫画</Title>
  <Writer>测试作者</Writer>
  <Tags>全彩, 汉化</Tags>
  <Web>https://e-hentai.org/g/2345678/abcdef0123/</Web>
</ComicInfo>
''';
      final cbz = _writeTestZip(tempDir, 'sample.cbz', {
        '__MACOSX/._1.jpg': [1, 2, 3],
        '._hidden.jpg': [1, 2, 3],
        'ComicInfo.xml': utf8.encode(xml),
        '10.jpg': [10, 10, 10],
        '2.jpg': [2, 2, 2],
        '1.jpg': [1, 1, 1],
      });

      final probed = probeLocalComicArchiveSync(
        cbz.path,
        usePortableDecoder: true,
      );
      expect(probed, isNotNull);
      expect(probed!.displayTitle, '测试压缩包漫画');
      expect(probed.totalPages, 3);
      expect(probed.chapters.length, 1);
      expect(probed.chapters.first.entryNames, ['1.jpg', '2.jpg', '10.jpg']);
      expect(probed.comicInfo?.author, '测试作者');
      expect(probed.comicInfo?.tags, containsAll(['全彩', '汉化']));

      final ref = detectComicSourceFromHints(
        fileNameOrTitle: 'sample.cbz',
        comicInfo: probed.comicInfo,
      );
      expect(ref, isNotNull);
      expect(ref!.sourceKey, 'ehentai');
      expect(ref.comicId, 'https://e-hentai.org/g/2345678/abcdef0123/');
    });

    test('支持包内多章节目录分组与按需提取单页', () async {
      final cbz = _writeTestZip(tempDir, 'JM456789_multi.cbz', {
        'RootWrap/第2话/2.png': [22],
        'RootWrap/第2话/1.png': [21],
        'RootWrap/第1话/1.png': [11],
        'RootWrap/第1话/10.png': [19],
      });

      final probed = probeLocalComicArchiveSync(
        cbz.path,
        usePortableDecoder: true,
      );
      expect(probed, isNotNull);
      expect(probed!.chapters.length, 2);
      expect(probed.chapters[0].title, '第1话');
      expect(probed.chapters[0].entryNames, [
        'RootWrap/第1话/1.png',
        'RootWrap/第1话/10.png',
      ]);

      final extracted = await extractSingleArchiveEntry(
        archivePath: cbz.path,
        entryName: 'RootWrap/第2话/2.png',
        destinationFilePath: '${tempDir.path}/out_page.png',
        usePortableDecoder: true,
      );
      expect(extracted.existsSync(), isTrue);
      expect(extracted.readAsBytesSync(), [22]);

      final jmRef = detectComicSourceFromHints(
        fileNameOrTitle: 'JM456789_multi.cbz',
      );
      expect(jmRef?.sourceKey, 'jm');
      expect(jmRef?.comicId, '456789');
    });

    test('清洗文件名去除前导编号与汉化组括号', () {
      expect(
        cleanLocalComicTitleForSearch('[某某汉化组] 123456-测试漫画 (C103).cbz'),
        '测试漫画',
      );
      expect(
        cleanLocalComicTitleForSearch('JM987654 我的漫画名【全彩】.zip'),
        '我的漫画名',
      );
    });
  });
}
