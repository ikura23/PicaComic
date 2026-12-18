import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_gallery_scanner.dart';
import 'package:pica_comic/pages/local_add_comic.dart';

File _writeImage(String path, List<int> bytes) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  return file;
}

void main() {
  group('第三批 #27 本地画廊扫描压力与回归', () {
    late Directory tempDir;

    setUp(() {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      tempDir = Directory(
        p.join(Directory.current.path, 'build', 'batch3_scan_$stamp'),
      )..createSync(recursive: true);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('真实扫描 1000+ 合成画廊与多级父目录混排时不遗漏、不重复且自然排序', () async {
      final root = Directory(p.join(tempDir.path, 'library'))
        ..createSync(recursive: true);

      const directCount = 1000;
      for (var i = 1; i <= directCount; i++) {
        final dir = Directory(p.join(root.path, 'Book $i'))
          ..createSync(recursive: true);
        File(p.join(dir.path, '1.jpg')).writeAsBytesSync([1], flush: true);
        File(p.join(dir.path, '2.JPG')).writeAsBytesSync([2], flush: true);
        if (i % 100 == 0) {
          File(
            p.join(dir.path, '10.png'),
          ).writeAsBytesSync([10], flush: true);
          File(
            p.join(dir.path, '._1.jpg'),
          ).writeAsBytesSync([0], flush: true);
          _writeImage(p.join(dir.path, '.cache', '1.jpg'), [0]);
        }
      }

      // 多章节系列嵌在普通父目录内。
      _writeImage(p.join(root.path, 'Collection', 'Series', 'Ch1', '10.jpg'), [
        10,
      ]);
      _writeImage(p.join(root.path, 'Collection', 'Series', 'Ch1', '2.jpg'), [
        2,
      ]);
      _writeImage(p.join(root.path, 'Collection', 'Series', 'Ch1', '1.jpg'), [
        1,
      ]);
      _writeImage(p.join(root.path, 'Collection', 'Series', 'Ch2', '1.jpg'), [
        3,
      ]);
      _writeImage(
        p.join(root.path, 'Collection', 'Nested Gallery A', '1.png'),
        [1],
      );

      // 多级空父目录包裹单本画廊。
      _writeImage(
        p.join(root.path, 'Wrapper', 'Deep', 'Deeper', 'Nested Gallery B', '1.webp'),
        [1],
      );

      // 带元数据的父目录把子目录合并为章节，即使子目录名不是章节格式。
      Directory(p.join(root.path, 'Meta')).createSync(recursive: true);
      File(
        p.join(root.path, 'Meta', 'ComicInfo.xml'),
      ).writeAsStringSync('<ComicInfo><Title>Meta</Title></ComicInfo>');
      _writeImage(p.join(root.path, 'Meta', 'Part Alpha', '1.jpg'), [1]);
      _writeImage(p.join(root.path, 'Meta', 'Part Beta', '1.jpg'), [2]);

      // 混排子目录（章节名 + 非章节名）不能被合并为章节，必须各自识别为独立画廊。
      _writeImage(p.join(root.path, 'Mixed', 'Chapter 1', '1.jpg'), [1]);
      _writeImage(p.join(root.path, 'Mixed', 'Spring Art', '1.jpg'), [2]);

      // 隐藏目录、无关文件不应产生画廊。
      _writeImage(p.join(root.path, '.hidden', '1.jpg'), [0]);
      File(p.join(root.path, 'readme.txt')).writeAsStringSync('ignore');

      final scanned = await scanLocalGalleryFolder(
        root.path,
        usePortableDecoder: true,
      );
      final byPath = {for (final comic in scanned) comic.path: comic};

      expect(scanned.length, directCount + 6);
      expect(byPath.length, scanned.length, reason: '同一路径不能被重复识别');
      expect(
        scanned.map((c) => c.path.toLowerCase()).toSet().length,
        scanned.length,
      );

      for (var i = 1; i <= directCount; i++) {
        final path = p.join(root.path, 'Book $i');
        final comic = byPath[path];
        expect(comic, isNotNull, reason: '缺少 Book $i');
        expect(comic!.title, 'Book $i');
        expect(comic.isArchive, isFalse);
        expect(comic.chapters.single.pageCount, i % 100 == 0 ? 3 : 2);
      }

      expect(byPath.containsKey(p.join(root.path, 'Collection')), isFalse);
      expect(byPath.containsKey(p.join(root.path, 'Wrapper')), isFalse);
      expect(byPath.containsKey(p.join(root.path, 'Mixed')), isFalse);
      expect(byPath.containsKey(root.path), isFalse);

      final series = byPath[p.join(root.path, 'Collection', 'Series')]!;
      expect(series.chapters.map((e) => e.title).toList(), ['Ch1', 'Ch2']);
      expect(
        listLocalGalleryImages(
          Directory(series.chapters.first.path),
        ).map((e) => p.basename(e.path)).toList(),
        ['1.jpg', '2.jpg', '10.jpg'],
      );

      final nestedA = byPath[p.join(root.path, 'Collection', 'Nested Gallery A')]!;
      expect(nestedA.chapters.single.pageCount, 1);
      final nestedB = byPath[
        p.join(root.path, 'Wrapper', 'Deep', 'Deeper', 'Nested Gallery B')
      ]!;
      expect(nestedB.chapters.single.pageCount, 1);

      final meta = byPath[p.join(root.path, 'Meta')]!;
      expect(meta.chapters.map((e) => e.title).toList(), [
        'Part Alpha',
        'Part Beta',
      ]);

      final mixedChapter = byPath[p.join(root.path, 'Mixed', 'Chapter 1')]!;
      final mixedBonus = byPath[p.join(root.path, 'Mixed', 'Spring Art')]!;
      expect(mixedChapter.chapters.single.pageCount, 1);
      expect(mixedBonus.chapters.single.pageCount, 1);

      // 直接画廊按自然数字序排列。
      final book2Index = scanned.indexWhere((c) => c.title == 'Book 2');
      final book10Index = scanned.indexWhere((c) => c.title == 'Book 10');
      final book100Index = scanned.indexWhere((c) => c.title == 'Book 100');
      final book1000Index = scanned.indexWhere((c) => c.title == 'Book 1000');
      expect(book2Index, lessThan(book10Index));
      expect(book10Index, lessThan(book100Index));
      expect(book100Index, lessThan(book1000Index));

      final book100 = byPath[p.join(root.path, 'Book 100')]!;
      expect(
        listLocalGalleryImages(
          Directory(book100.chapters.single.path),
        ).map((e) => p.basename(e.path)).toList(),
        ['1.jpg', '2.JPG', '10.png'],
      );
    });

    test('自然排序覆盖大小写、前导零、章节名与路径分隔符', () {
      final names = [
        '10.jpg',
        '2.jpg',
        '1.jpg',
        '01.jpg',
        'Chapter 10',
        'chapter 2',
        '第10话',
        '第2话',
        'Bonus',
      ];
      final sorted = [...names]..sort(naturalComparePaths);
      expect(sorted.indexOf('1.jpg'), lessThan(sorted.indexOf('2.jpg')));
      expect(sorted.indexOf('2.jpg'), lessThan(sorted.indexOf('10.jpg')));
      expect(sorted.indexOf('01.jpg'), greaterThan(sorted.indexOf('1.jpg')));
      expect(
        sorted.indexOf('chapter 2'),
        lessThan(sorted.indexOf('Chapter 10')),
      );
      expect(sorted.indexOf('第2话'), lessThan(sorted.indexOf('第10话')));
    });

    test('书库重复导入同一路径不新增条目，按修改时间倒序与自然标题排序且不改原件', () async {
      final appData = Directory(p.join(tempDir.path, 'appdata'))
        ..createSync(recursive: true);
      App.dataPath = appData.path;
      App.cachePath = p.join(appData.path, 'cache');
      Directory(App.cachePath).createSync(recursive: true);

      final root = Directory(p.join(tempDir.path, 'shelf'))
        ..createSync(recursive: true);

      final title2 = _writeImage(
        p.join(root.path, 'Title 2', '1.jpg'),
        [2, 2, 2],
      );
      final title10 = _writeImage(
        p.join(root.path, 'Title 10', '1.jpg'),
        [10, 10],
      );
      final title1 = _writeImage(
        p.join(root.path, 'Title 1', '1.jpg'),
        [1],
      );

      final shelf = LocalLibraryController.instance;
      final entry = await shelf.addFolder(root.path);
      addTearDown(() async {
        await shelf.removeFolder(entry.id);
      });

      final first = shelf.comicsFor(entry.id);
      expect(first, hasLength(3));
      expect(
        first.map((c) => c.title).toSet(),
        {'Title 1', 'Title 2', 'Title 10'},
      );
      expect(first.map((c) => c.path).toSet().length, first.length);
      expect(shelf.errorFor(entry.id), isNull);

      // 排序契约（确定性校验，不依赖系统时钟或目录修改时间的具体取值）：
      // 修改时间倒序；修改时间相同时按自然标题升序。
      for (var i = 1; i < first.length; i++) {
        final prev = first[i - 1];
        final curr = first[i];
        final byDate = prev.modifiedAt.compareTo(curr.modifiedAt);
        expect(byDate, greaterThanOrEqualTo(0), reason: '修改时间必须倒序');
        if (byDate == 0) {
          expect(
            naturalComparePaths(prev.title, curr.title),
            lessThanOrEqualTo(0),
            reason: '同一修改时间下必须按自然标题升序',
          );
        }
      }

      // 自然标题序本身：Title 1 < Title 2 < Title 10。
      expect(
        ['Title 10', 'Title 2', 'Title 1']..sort(naturalComparePaths),
        ['Title 1', 'Title 2', 'Title 10'],
      );

      // 每本书的时间键来自真实目录状态，且页面数正确。
      for (final comic in first) {
        expect(
          comic.modifiedAt.millisecondsSinceEpoch,
          greaterThan(0),
          reason: '${comic.title} 应带有目录修改时间',
        );
        expect(comic.chapters.single.pageCount, 1);
      }

      final again = await shelf.addFolder(root.path);
      expect(again.id, entry.id);
      expect(shelf.folders, hasLength(1));
      final refreshed = shelf.comicsFor(entry.id);
      expect(refreshed, hasLength(3));
      expect(
        refreshed.map((c) => c.path).toList(),
        first.map((c) => c.path).toList(),
        reason: '重复刷新后排序必须保持稳定',
      );

      if (Platform.isWindows) {
        final upper = await shelf.addFolder(root.path.toUpperCase());
        expect(upper.id, entry.id);
        expect(shelf.folders, hasLength(1));
        expect(shelf.comicsFor(entry.id), hasLength(3));
      }

      expect(title2.existsSync(), isTrue);
      expect(title2.readAsBytesSync(), [2, 2, 2]);
      expect(title10.existsSync(), isTrue);
      expect(title10.readAsBytesSync(), [10, 10]);
      expect(title1.existsSync(), isTrue);
      expect(title1.readAsBytesSync(), [1]);
    });
  });
}
