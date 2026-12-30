import 'dart:io';
import 'package:pica_comic/pages/local_add_comic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/download_recovery.dart';

void main() {
  late Directory app;
  late String root;
  late RecoveryIndex index;

  File put(String relative, [String data = 'image']) {
    final file = File(p.join(root, relative));
    file.parent.createSync(recursive: true);
    return file..writeAsStringSync(data);
  }

  setUp(() {
    app = Directory.systemTemp.createTempSync('pica-recovery-');
    root = p.join(app.path, 'downloads');
    Directory(root).createSync();
    index = RecoveryIndex(app.path, root);
  });
  tearDown(() => app.deleteSync(recursive: true));

  test(
    'recovered reader matches the preview and ignores cover and partial pages',
    () async {
      put('book/cover.jpg');
      put('book/2.png');
      put('book/10.jpg');
      put('book/3.jpg', '');
      final scan = (await scanLostDownloads(root, exclude: {})).single;
      final reader = LocalFolderReadingData(
        LocalLibraryComic.fromRecovery(scan),
      );
      final pages = (await reader.loadEpNetwork(1)).data;
      expect(pages.map(p.basename), ['2.png', '10.jpg']);
      expect(pages.length, scan.totalPages);
    },
  );

  test(
    'preview excludes registered, temporary, empty and cover-only books',
    () async {
      final db = put('download.db', 'corrupt');
      put('known/0.jpg');
      put('cover/cover.jpg');
      put('empty/1.jpg', '');
      put('partial/1.jpg.part');
      put('.pica-transfer-x/1.png');
      put('flat/10.png');
      put('flat/2.jpg');
      put('flat/cover.jpg');
      put('series/10/0.webp');
      put('series/2/0.gif');
      final books = await scanLostDownloads(root, exclude: {'known'});
      expect(books.map((e) => e.title), ['flat', 'series']);
      expect(books.first.totalPages, 2);
      expect(books.last.chapters.map((e) => e.id), ['2', '10']);
      expect(
        recoveredPages(
          Directory(books.first.path),
        ).map((e) => p.basename(e.path)),
        ['2.jpg', '10.png'],
      );
      expect(index.file.existsSync(), isFalse);
      expect(db.readAsStringSync(), 'corrupt');
    },
  );

  test(
    'only confirmed records survive restart, removing never deletes images',
    () async {
      final original = put('A/1.jpg');
      put('B/0.png');
      await index.update(add: {'A'});
      final saved = await RecoveryIndex(app.path, root).read();
      expect(
        (await scanLostDownloads(root, exclude: {}, only: saved)).single.title,
        'A',
      );
      expect(
        await scanLostDownloads(root, exclude: {'A'}, only: saved),
        isEmpty,
      );
      expect(
        await RecoveryIndex(app.path, p.join(app.path, 'other')).read(),
        isEmpty,
      );
      await index.update(remove: {'A'});
      expect(await index.read(), isEmpty);
      expect(original.readAsStringSync(), 'image');
    },
  );

  test(
    'corrupt index preserved and no path traversal from edited names',
    () async {
      put('book/0.jpg');
      expect(
        await scanLostDownloads(root, exclude: {}, only: {'../book', '..'}),
        isEmpty,
      );
      index.file.writeAsStringSync('corrupt');
      await expectLater(index.update(add: {'book'}), throwsFormatException);
      expect(index.file.readAsStringSync(), 'corrupt');
    },
  );
}
