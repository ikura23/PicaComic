import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';

/// 生成可校验的合成页字节（每页内容互不相同）。
List<int> _syntheticPageBytes(int page, {int size = 512}) {
  final out = List<int>.filled(size, 0);
  for (var i = 0; i < size; i++) {
    out[i] = (page * 31 + i * 17 + (i >> 3)) & 0xFF;
  }
  // 页头写入页号，便于快速定位错页。
  out[0] = page & 0xFF;
  out[1] = (page >> 8) & 0xFF;
  return out;
}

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

List<File> _listPartFiles(Directory dir) {
  if (!dir.existsSync()) return const [];
  return dir
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.part'))
      .toList();
}

void main() {
  late Directory tempRoot;

  setUpAll(() {
    tempRoot = Directory.systemTemp.createTempSync('pica_batch3_archive_');
    // 只指向 build 内临时合成目录，避免触碰真实缓存。
    App.cachePath = tempRoot.path;
  });

  tearDownAll(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  group('#28 大量合成页真实 CBZ/ZIP 扫描与随机访问', () {
    late Directory workDir;

    setUp(() {
      workDir = Directory(
        '${tempRoot.path}${Platform.pathSeparator}case_${DateTime.now().microsecondsSinceEpoch}',
      )..createSync(recursive: true);
    });

    tearDown(() {
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    test('100 页 CBZ 免解压扫描：自然排序、封面优先、垃圾文件忽略', () {
      final files = <String, List<int>>{
        '__MACOSX/._page1.jpg': [1, 2, 3],
        '._page2.jpg': [1, 2, 3],
        'thumb.webp': [1, 2, 3],
        'ComicInfo.xml': utf8.encode(
          '<?xml version="1.0"?><ComicInfo><Title>大批量合成页</Title></ComicInfo>',
        ),
        'cover.jpg': _syntheticPageBytes(999, size: 64),
      };
      for (var i = 100; i >= 1; i--) {
        files['page$i.jpg'] = _syntheticPageBytes(i);
      }
      final cbz = _writeTestZip(workDir, '100pages.cbz', files);

      final probed = probeLocalComicArchiveSync(
        cbz.path,
        usePortableDecoder: true,
      );
      expect(probed, isNotNull);
      expect(probed!.displayTitle, '大批量合成页');
      expect(probed.totalPages, 101);
      expect(probed.chapters.length, 1);
      expect(probed.coverEntryName, 'cover.jpg');
      final names = probed.chapters.first.entryNames;
      expect(names.contains('thumb.webp'), isFalse);
      expect(names.any((n) => n.contains('__MACOSX') || n.startsWith('._')),
          isFalse);
      // 自然数字序：page2 在 page10 之前，page9 在 page10 之前。
      expect(names.indexOf('page2.jpg'), lessThan(names.indexOf('page10.jpg')));
      expect(names.indexOf('page9.jpg'), lessThan(names.indexOf('page10.jpg')));
      expect(names.indexOf('page99.jpg'), lessThan(names.indexOf('page100.jpg')));
    });

    test('60 页普通 ZIP 与 CBZ 随机访问提取内容逐字节一致且可重复请求', () async {
      final pageBytes = <int, List<int>>{};
      final files = <String, List<int>>{
        'ComicInfo.xml': utf8.encode(
          '<?xml version="1.0"?><ComicInfo><Title>随机访问</Title></ComicInfo>',
        ),
      };
      for (var i = 1; i <= 60; i++) {
        final bytes = _syntheticPageBytes(i);
        pageBytes[i] = bytes;
        files['pages/p$i.png'] = bytes;
      }
      final zip = _writeTestZip(workDir, 'random_access.zip', files);
      final cbz = _writeTestZip(workDir, 'random_access.cbz', files);

      for (final archiveFile in [zip, cbz]) {
        final probed = probeLocalComicArchiveSync(
          archiveFile.path,
          usePortableDecoder: true,
        );
        expect(probed, isNotNull, reason: archiveFile.path);
        expect(probed!.totalPages, 60);

        final cacheDir = Directory(
          '${workDir.path}${Platform.pathSeparator}cached_${archiveFile.uri.pathSegments.last}',
        );
        final rnd = Random(20261217);
        final order = List<int>.generate(60, (i) => i + 1)..shuffle(rnd);
        final sampled = order.take(14).toList();

        for (final page in sampled) {
          final destPath =
              '${cacheDir.path}${Platform.pathSeparator}page$page.png';
          final extracted = await extractSingleArchiveEntry(
            archivePath: archiveFile.path,
            entryName: 'pages/p$page.png',
            destinationFilePath: destPath,
            usePortableDecoder: true,
          );
          expect(extracted.path, destPath);
          expect(extracted.readAsBytesSync(), pageBytes[page],
              reason: '${archiveFile.path} page $page');
        }

        // 重复请求同一页：直接命中已有缓存，不产生 .part 残留。
        final again = await extractSingleArchiveEntry(
          archivePath: archiveFile.path,
          entryName: 'pages/p${sampled.first}.png',
          destinationFilePath:
              '${cacheDir.path}${Platform.pathSeparator}page${sampled.first}.png',
          usePortableDecoder: true,
        );
        expect(again.readAsBytesSync(), pageBytes[sampled.first]);
        expect(_listPartFiles(cacheDir), isEmpty);
      }
    });

    test('损坏或非漫画压缩包扫描返回 null，不抛异常', () {
      final broken = File('${workDir.path}${Platform.pathSeparator}broken.cbz')
        ..writeAsBytesSync([1, 2, 3, 4, 5, 6, 7, 8]);
      expect(
        probeLocalComicArchiveSync(broken.path, usePortableDecoder: true),
        isNull,
      );
      final notArchive = File('${workDir.path}${Platform.pathSeparator}x.zip')
        ..writeAsStringSync('not a zip at all');
      expect(
        probeLocalComicArchiveSync(notArchive.path, usePortableDecoder: true),
        isNull,
      );
    });
  });

  group('#28 重复并发请求与失败恢复', () {
    late Directory workDir;
    late File cbz;
    late Map<String, List<int>> sourcePages;

    setUp(() {
      workDir = Directory(
        '${tempRoot.path}${Platform.pathSeparator}recovery_${DateTime.now().microsecondsSinceEpoch}',
      )..createSync(recursive: true);
      sourcePages = {};
      final files = <String, List<int>>{};
      for (var i = 1; i <= 24; i++) {
        final bytes = _syntheticPageBytes(i);
        sourcePages['p$i.jpg'] = bytes;
        files['p$i.jpg'] = bytes;
      }
      cbz = _writeTestZip(workDir, 'dup.cbz', files);
    });

    tearDown(() {
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    test('同一页并发重复请求全部成功且无 .part 残留', () async {
      final destPath = '${workDir.path}${Platform.pathSeparator}out${Platform.pathSeparator}dup_p7.jpg';
      final results = await Future.wait(
        List.generate(8, (_) {
          return extractSingleArchiveEntry(
            archivePath: cbz.path,
            entryName: 'p7.jpg',
            destinationFilePath: destPath,
            usePortableDecoder: true,
          );
        }),
      );
      for (final file in results) {
        expect(file.path, destPath);
        expect(file.readAsBytesSync(), sourcePages['p7.jpg']);
      }
      expect(_listPartFiles(Directory('${workDir.path}${Platform.pathSeparator}out')),
          isEmpty);
    });

    test('多页并发随机提取互不串页', () async {
      final outDir = Directory('${workDir.path}${Platform.pathSeparator}multi');
      final pages = [24, 1, 17, 5, 12, 23, 2, 19];
      final results = await Future.wait(
        pages.map((page) => extractSingleArchiveEntry(
              archivePath: cbz.path,
              entryName: 'p$page.jpg',
              destinationFilePath:
                  '${outDir.path}${Platform.pathSeparator}p$page.jpg',
              usePortableDecoder: true,
            )),
      );
      for (var i = 0; i < pages.length; i++) {
        expect(results[i].readAsBytesSync(), sourcePages['p${pages[i]}.jpg']);
      }
      expect(_listPartFiles(outDir), isEmpty);
    });

    test('条目缺失、压缩包缺失、零字节残留文件均可安全恢复', () async {
      final outDir = Directory('${workDir.path}${Platform.pathSeparator}fail')
        ..createSync(recursive: true);

      // 缺失条目：抛错且不留下半成品或 .part。
      final missingDest = '${outDir.path}${Platform.pathSeparator}missing.jpg';
      await expectLater(
        extractSingleArchiveEntry(
          archivePath: cbz.path,
          entryName: 'not_exists.jpg',
          destinationFilePath: missingDest,
          usePortableDecoder: true,
        ),
        throwsA(anything),
      );
      expect(File(missingDest).existsSync(), isFalse);
      expect(_listPartFiles(outDir), isEmpty);

      // 缺失压缩包：抛错且无残留。
      final noArchiveDest = '${outDir.path}${Platform.pathSeparator}no_archive.jpg';
      await expectLater(
        extractSingleArchiveEntry(
          archivePath: '${workDir.path}${Platform.pathSeparator}absent.cbz',
          entryName: 'p1.jpg',
          destinationFilePath: noArchiveDest,
          usePortableDecoder: true,
        ),
        throwsA(anything),
      );
      expect(File(noArchiveDest).existsSync(), isFalse);
      expect(_listPartFiles(outDir), isEmpty);

      // 之前中断留下 0 字节目标文件：应重新提取并原子替换。
      final zeroDest = '${outDir.path}${Platform.pathSeparator}zero.jpg';
      File(zeroDest).writeAsBytesSync(const [], flush: true);
      final recovered = await extractSingleArchiveEntry(
        archivePath: cbz.path,
        entryName: 'p3.jpg',
        destinationFilePath: zeroDest,
        usePortableDecoder: true,
      );
      expect(recovered.readAsBytesSync(), sourcePages['p3.jpg']);
      expect(_listPartFiles(outDir), isEmpty);
    });

    test('规范路径别名合并、失败后可重试且不同页同名不串页', () async {
      final outDir = Directory('${workDir.path}${Platform.pathSeparator}norm')
        ..createSync(recursive: true);
      final sep = Platform.pathSeparator;
      final directPath = '${outDir.path}${sep}same_p9.jpg';
      final aliasPath = '${outDir.path}${sep}.${sep}same_p9.jpg';

      // 同一目标的不同规范路径写法应合并为一次提取，全部拿到同一页内容。
      final samePageResults = await Future.wait(
        List.generate(
          8,
          (i) => extractSingleArchiveEntry(
            archivePath: cbz.path,
            entryName: 'p9.jpg',
            destinationFilePath: i.isEven ? directPath : aliasPath,
            usePortableDecoder: true,
          ),
        ),
      );
      for (final file in samePageResults) {
        expect(file.readAsBytesSync(), sourcePages['p9.jpg']);
      }
      expect(_listPartFiles(outDir), isEmpty);

      // 失败请求清理在途状态后，同一目标可立即重试成功。
      final retryPath = '${outDir.path}${sep}retry_p11.jpg';
      await expectLater(
        extractSingleArchiveEntry(
          archivePath: cbz.path,
          entryName: 'not_exists.jpg',
          destinationFilePath: retryPath,
          usePortableDecoder: true,
        ),
        throwsA(anything),
      );
      expect(File(retryPath).existsSync(), isFalse);
      expect(_listPartFiles(outDir), isEmpty);

      final retried = await extractSingleArchiveEntry(
        archivePath: cbz.path,
        entryName: 'p11.jpg',
        destinationFilePath: retryPath,
        usePortableDecoder: true,
      );
      expect(retried.readAsBytesSync(), sourcePages['p11.jpg']);
      expect(_listPartFiles(outDir), isEmpty);

      // 不同目录下相同文件名并发提取不同页，互不串页。
      final dirA = Directory('${outDir.path}${sep}pageA')..createSync();
      final dirB = Directory('${outDir.path}${sep}pageB')..createSync();
      final distinct = await Future.wait([
        extractSingleArchiveEntry(
          archivePath: cbz.path,
          entryName: 'p12.jpg',
          destinationFilePath: '${dirA.path}${sep}page.jpg',
          usePortableDecoder: true,
        ),
        extractSingleArchiveEntry(
          archivePath: cbz.path,
          entryName: 'p13.jpg',
          destinationFilePath: '${dirB.path}${sep}page.jpg',
          usePortableDecoder: true,
        ),
      ]);
      expect(distinct[0].readAsBytesSync(), sourcePages['p12.jpg']);
      expect(distinct[1].readAsBytesSync(), sourcePages['p13.jpg']);
      expect(_listPartFiles(outDir), isEmpty);
    });
  });

  group('#29 ArchiveCacheManager 清理与失败恢复', () {
    late Directory cacheRoot;
    late Directory pagesDir;
    late Directory coversDir;

    File writeFile(Directory dir, String name, int size, DateTime mtime) {
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      file.writeAsBytesSync(List<int>.filled(size, 7), flush: true);
      file.setLastModifiedSync(mtime);
      return file;
    }

    setUp(() {
      cacheRoot = Directory(
        '${tempRoot.path}${Platform.pathSeparator}cache_${DateTime.now().microsecondsSinceEpoch}',
      )..createSync(recursive: true);
      pagesDir =
          Directory('${cacheRoot.path}${Platform.pathSeparator}pages')
            ..createSync(recursive: true);
      coversDir =
          Directory('${cacheRoot.path}${Platform.pathSeparator}covers')
            ..createSync(recursive: true);
    });

    tearDown(() {
      if (cacheRoot.existsSync()) cacheRoot.deleteSync(recursive: true);
    });

    test('按字节与文件数双上限淘汰最旧页面，touch 后保留热页', () async {
      final now = DateTime.now();
      final old = writeFile(
          pagesDir, 'old.jpg', 100, now.subtract(const Duration(hours: 5)));
      final mid = writeFile(
          pagesDir, 'mid.jpg', 100, now.subtract(const Duration(hours: 4)));
      final warm = writeFile(
          pagesDir, 'warm.jpg', 100, now.subtract(const Duration(hours: 3)));
      final fresh = writeFile(
          pagesDir, 'fresh.jpg', 100, now.subtract(const Duration(hours: 1)));

      final manager = ArchiveCacheManager(
        pagesDir: pagesDir.path,
        coversDir: coversDir.path,
        maxPagesBytes: 250,
        maxPagesFiles: 100,
        maxCoversBytes: 1024,
      );
      manager.touch(warm.path);
      await manager.cleanup();

      // 300 > 250：淘汰最旧的 old 与 mid，保留刚被 touch 的 warm 与 fresh。
      expect(old.existsSync(), isFalse);
      expect(mid.existsSync(), isFalse);
      expect(warm.existsSync(), isTrue);
      expect(fresh.existsSync(), isTrue);

      // 再写入两个新页，超过 maxPagesFiles=2 时按 mtime 淘汰。
      final manager2 = ArchiveCacheManager(
        pagesDir: pagesDir.path,
        coversDir: coversDir.path,
        maxPagesBytes: 1024 * 1024,
        maxPagesFiles: 2,
        maxCoversBytes: 1024,
      );
      final n1 = writeFile(
          pagesDir, 'n1.jpg', 10, now.subtract(const Duration(hours: 9)));
      final n2 = writeFile(
          pagesDir, 'n2.jpg', 10, now.subtract(const Duration(hours: 8)));
      await manager2.cleanup();
      expect(n1.existsSync(), isFalse);
      expect(n2.existsSync(), isFalse);
      expect(warm.existsSync(), isTrue);
      expect(fresh.existsSync(), isTrue);
    });

    test('清理 .part（含大写扩展名）与过期封面，目录型 .part 不误删', () async {
      final now = DateTime.now();
      final partLower = writeFile(pagesDir, 'a.jpg.part', 10, now);
      final partUpper = writeFile(coversDir, 'b.jpg.PART', 10, now);
      final partDir = Directory('${pagesDir.path}${Platform.pathSeparator}keep.part')
        ..createSync();
      final expired =
          writeFile(coversDir, 'old_cover.jpg', 40, now.subtract(const Duration(days: 45)));
      final fresh =
          writeFile(coversDir, 'new_cover.jpg', 40, now.subtract(const Duration(days: 2)));

      final manager = ArchiveCacheManager(
        pagesDir: pagesDir.path,
        coversDir: coversDir.path,
        maxPagesBytes: 1024 * 1024,
        maxPagesFiles: 100,
        maxCoversBytes: 1024 * 1024,
        coversMaxAge: const Duration(days: 30),
      );
      await manager.cleanup();

      expect(partLower.existsSync(), isFalse);
      expect(partUpper.existsSync(), isFalse);
      expect(partDir.existsSync(), isTrue);
      expect(expired.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue);
    });

    test('封面容量超限按 mtime 淘汰最旧，缺失目录与非法路径不抛错', () async {
      final now = DateTime.now();
      final c1 = writeFile(
          coversDir, 'c1.jpg', 100, now.subtract(const Duration(hours: 6)));
      final c2 = writeFile(
          coversDir, 'c2.jpg', 100, now.subtract(const Duration(hours: 4)));
      final c3 = writeFile(
          coversDir, 'c3.jpg', 100, now.subtract(const Duration(hours: 1)));
      final manager = ArchiveCacheManager(
        pagesDir: '${cacheRoot.path}${Platform.pathSeparator}missing_pages',
        coversDir: coversDir.path,
        maxPagesBytes: 1024,
        maxPagesFiles: 10,
        maxCoversBytes: 150,
        coversMaxAge: const Duration(days: 30),
      );
      await manager.cleanup();
      expect(c1.existsSync(), isFalse);
      expect(c2.existsSync(), isFalse);
      expect(c3.existsSync(), isTrue);

      // 路径实际是普通文件而非目录时安全跳过。
      final fakeDir = File('${cacheRoot.path}${Platform.pathSeparator}not_a_dir')
        ..writeAsStringSync('x');
      final weird = ArchiveCacheManager(
        pagesDir: fakeDir.path,
        coversDir: fakeDir.path,
      );
      await expectLater(weird.cleanup(), completes);
      weird.touch('${cacheRoot.path}${Platform.pathSeparator}nope.jpg');
    });

    test('节流窗口内跳过、窗口外或新实例可清理残留 .part', () async {
      final manager = ArchiveCacheManager(
        pagesDir: pagesDir.path,
        coversDir: coversDir.path,
        throttleInterval: const Duration(hours: 1),
      );
      await manager.cleanupThrottled();
      final part = writeFile(pagesDir, 'late.part', 8, DateTime.now());
      await manager.cleanupThrottled();
      expect(part.existsSync(), isTrue);

      final fresh = ArchiveCacheManager(
        pagesDir: pagesDir.path,
        coversDir: coversDir.path,
        throttleInterval: Duration.zero,
      );
      await fresh.cleanupThrottled();
      expect(part.existsSync(), isFalse);
    });

    test('buildArchiveCachePath 稳定、区分条目且随压缩包变更刷新', () {
      final files = <String, List<int>>{'p1.png': [1, 2, 3]};
      final cbz = _writeTestZip(cacheRoot, 'cache_key.cbz', files);

      final pathA = LocalComicMetadataStore.buildArchiveCachePath(
        bucket: 'local_archive_pages',
        archivePath: cbz.path,
        entryName: 'p1.png',
      );
      final pathA2 = LocalComicMetadataStore.buildArchiveCachePath(
        bucket: 'local_archive_pages',
        archivePath: cbz.path,
        entryName: 'p1.png',
      );
      final pathB = LocalComicMetadataStore.buildArchiveCachePath(
        bucket: 'local_archive_pages',
        archivePath: cbz.path,
        entryName: 'p2.png',
      );
      final weirdExt = LocalComicMetadataStore.buildArchiveCachePath(
        bucket: 'local_archive_pages',
        archivePath: cbz.path,
        entryName: 'p3.xyz',
      );
      expect(pathA, pathA2);
      expect(pathA, isNot(pathB));
      expect(pathA.startsWith(App.cachePath), isTrue);
      expect(pathA.endsWith('.png'), isTrue);
      expect(weirdExt.endsWith('.jpg'), isTrue);

      // 压缩包内容变化（size 改变）后缓存键变化，避免读到旧页。
      files['p1.png'] = [1, 2, 3, 4, 5, 6];
      final cbz2 = _writeTestZip(cacheRoot, 'cache_key.cbz', files);
      final pathChanged = LocalComicMetadataStore.buildArchiveCachePath(
        bucket: 'local_archive_pages',
        archivePath: cbz2.path,
        entryName: 'p1.png',
      );
      expect(pathChanged, isNot(pathA));
    });
  });
}
