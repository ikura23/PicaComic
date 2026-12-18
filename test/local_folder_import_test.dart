import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_gallery_scanner.dart';
import 'package:pica_comic/pages/local_add_comic.dart';

File _writeZip(
  Directory dir,
  String relativePath,
  Map<String, List<int>> files,
) {
  final arch = archive.Archive();
  for (final entry in files.entries) {
    arch.addFile(
      archive.ArchiveFile(entry.key, entry.value.length, entry.value),
    );
  }
  final encoded = archive.ZipEncoder().encode(arch)!;
  final out = File(p.join(dir.path, relativePath));
  out.parent.createSync(recursive: true);
  out.writeAsBytesSync(encoded, flush: true);
  return out;
}

File _writeImage(String path, List<int> bytes) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  return file;
}

void main() {
  group('本地画廊文件夹导入扫描', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pica_local_gallery_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('父目录内多个画廊、套一层、压缩包与损坏文件混合时识别为独立可读画廊', () async {
      final root = Directory(p.join(tempDir.path, 'archives'))
        ..createSync(recursive: true);

      // 多章节画廊（直接子目录）
      _writeImage(p.join(root.path, 'Gallery 2', '第1话', '10.jpg'), [10]);
      _writeImage(p.join(root.path, 'Gallery 2', '第1话', '2.jpg'), [2]);
      _writeImage(p.join(root.path, 'Gallery 2', '第1话', '1.jpg'), [1]);
      _writeImage(p.join(root.path, 'Gallery 2', '第2话', '1.jpg'), [3]);

      // 单章画廊（自然序页码）
      final gallery10First = _writeImage(
        p.join(root.path, 'Gallery 10', '1.jpg'),
        [11],
      );
      _writeImage(p.join(root.path, 'Gallery 10', '2.jpg'), [12]);
      _writeImage(p.join(root.path, 'Gallery 10', '10.jpg'), [13]);
      final gallery10OriginalBytes = gallery10First.readAsBytesSync();

      // 套一层的父目录：内部是多个独立画廊 + 压缩包 + 损坏压缩包
      _writeImage(p.join(root.path, 'Wrapper', 'Nested Gallery A', '1.jpg'), [
        1,
      ]);
      _writeImage(p.join(root.path, 'Wrapper', 'Nested Gallery A', '2.jpg'), [
        2,
      ]);
      _writeImage(p.join(root.path, 'Wrapper', 'Nested Gallery B', '01.png'), [
        3,
      ]);
      _writeZip(Directory(p.join(root.path, 'Wrapper')), 'wrapped.cbz', {
        '第2话/2.jpg': [22],
        '第2话/1.jpg': [21],
        '第1话/1.jpg': [11],
      });
      File(
        p.join(root.path, 'Wrapper', 'broken.zip'),
      ).writeAsBytesSync([1, 2, 3, 4], flush: true);

      // 根目录混入有效压缩包、损坏压缩包和无关文件
      _writeZip(root, 'root_archive.cbz', {
        'RootWrap/Ch2/1.jpg': [2],
        'RootWrap/Ch1/1.jpg': [1],
      });
      File(
        p.join(root.path, 'broken.cbz'),
      ).writeAsBytesSync([0, 1, 2, 3], flush: true);
      File(p.join(root.path, 'readme.txt')).writeAsStringSync('ignore');

      final scanned = await scanLocalGalleryFolder(
        root.path,
        usePortableDecoder: true,
      );
      final byTitle = {for (final comic in scanned) comic.title: comic};

      expect(scanned.length, 6);
      expect(
        byTitle.keys,
        containsAll([
          'Gallery 2',
          'Gallery 10',
          'Nested Gallery A',
          'Nested Gallery B',
          'wrapped',
          'root_archive',
        ]),
      );
      expect(byTitle.containsKey('Wrapper'), isFalse);

      final gallery2 = byTitle['Gallery 2']!;
      expect(gallery2.isArchive, isFalse);
      expect(gallery2.chapters.map((e) => e.title).toList(), ['第1话', '第2话']);
      expect(
        listLocalGalleryImages(
          Directory(gallery2.chapters.first.path),
        ).map((file) => p.basename(file.path)).toList(),
        ['1.jpg', '2.jpg', '10.jpg'],
      );

      final gallery10 = byTitle['Gallery 10']!;
      expect(gallery10.chapters.length, 1);
      expect(
        listLocalGalleryImages(
          Directory(gallery10.chapters.first.path),
        ).map((file) => p.basename(file.path)).toList(),
        ['1.jpg', '2.jpg', '10.jpg'],
      );

      final nestedA = byTitle['Nested Gallery A']!;
      expect(nestedA.chapters.single.pageCount, 2);
      expect(byTitle['Nested Gallery B']!.chapters.single.pageCount, 1);

      final wrappedArchive = byTitle['wrapped']!;
      expect(wrappedArchive.isArchive, isTrue);
      expect(wrappedArchive.chapters.map((e) => e.title).toList(), [
        '第1话',
        '第2话',
      ]);
      expect(wrappedArchive.chapters.first.archiveEntryNames, ['第1话/1.jpg']);

      final rootArchive = byTitle['root_archive']!;
      expect(rootArchive.isArchive, isTrue);
      expect(rootArchive.chapters.map((e) => e.title).toList(), ['Ch1', 'Ch2']);

      // 根目录画廊按自然数字序排列：Gallery 2 在 Gallery 10 前。
      expect(
        scanned.indexWhere((comic) => comic.title == 'Gallery 2'),
        lessThan(scanned.indexWhere((comic) => comic.title == 'Gallery 10')),
      );

      // 本地原件保持原样，不被移动或改写。
      expect(gallery10First.existsSync(), isTrue);
      expect(gallery10First.readAsBytesSync(), gallery10OriginalBytes);
      expect(
        File(p.join(root.path, 'Wrapper', 'broken.zip')).existsSync(),
        isTrue,
      );
      expect(File(p.join(root.path, 'broken.cbz')).existsSync(), isTrue);
    });

    test('书库挂有不可跨线程的监听器时，导入与重复刷新仍能打开多本画廊', () async {
      App.dataPath = App.cachePath = tempDir.path;
      final shelf = LocalLibraryController.instance;
      final listenerState = Completer<void>();
      void listener() {
        if (!listenerState.isCompleted) listenerState.complete();
      }

      shelf.addListener(listener);
      addTearDown(() => shelf.removeListener(listener));

      final root = Directory(p.join(tempDir.path, 'archives'));
      _writeImage(p.join(root.path, '01 - Spring', '2.webp'), [2]);
      _writeImage(p.join(root.path, '01 - Spring', '10.webp'), [10]);
      _writeImage(p.join(root.path, '01 - Spring', '._1.webp'), [0]);
      _writeImage(p.join(root.path, '02 - Autumn', '1.png'), [1]);
      _writeImage(p.join(root.path, '.cache', '1.jpg'), [1]);
      _writeImage(p.join(root.path, 'broken.cbz'), [0]);
      final entry = await shelf.addFolder(root.path);
      expect(listenerState.isCompleted, isTrue);
      expect(shelf.errorFor(entry.id), isNull);
      final first = shelf.comicsFor(entry.id);
      expect(first, hasLength(2));
      final book = first.singleWhere((c) => c.path.endsWith('Spring'));
      expect(book.totalPages, 2);
      final open = await LocalFolderReadingData(book).loadEpNetwork(1);
      expect(open.data.map((path) => p.basename(path)), ['2.webp', '10.webp']);
      expect((await shelf.loadComicByPath(book.path))?.totalPages, 2);
      expect((await shelf.addFolder(root.path)).id, entry.id);
      expect(shelf.comicsFor(entry.id), hasLength(2));
      expect(shelf.folders, hasLength(1));
      final moved = await root.rename(p.join(tempDir.path, 'moved'));
      await shelf.refreshFolder(entry.id);
      expect(shelf.errorFor(entry.id), '所选文件夹不存在或已被移动。');
      await moved.rename(root.path);
      await shelf.refreshFolder(entry.id);
      expect(shelf.errorFor(entry.id), isNull);
      expect(shelf.comicsFor(entry.id), hasLength(2));
    });

    test('直接选择单个多章节画廊目录时保留多章节与自然排序', () async {
      final gallery = Directory(p.join(tempDir.path, 'My Gallery'))
        ..createSync(recursive: true);
      _writeImage(p.join(gallery.path, 'Ch1', '10.png'), [10]);
      _writeImage(p.join(gallery.path, 'Ch1', '2.png'), [2]);
      _writeImage(p.join(gallery.path, 'Ch1', '1.png'), [1]);
      _writeImage(p.join(gallery.path, 'Ch2', '1.png'), [3]);

      final scanned = await scanLocalGalleryFolder(
        gallery.path,
        usePortableDecoder: true,
      );

      expect(scanned.length, 1);
      final comic = scanned.single;
      expect(comic.title, 'My Gallery');
      expect(comic.chapters.map((e) => e.title).toList(), ['Ch1', 'Ch2']);
      expect(
        listLocalGalleryImages(
          Directory(comic.chapters.first.path),
        ).map((file) => p.basename(file.path)).toList(),
        ['1.png', '2.png', '10.png'],
      );
      expect(
        Directory(
          gallery.path,
        ).listSync(recursive: true).whereType<File>().length,
        4,
      );
    });
  });
}
