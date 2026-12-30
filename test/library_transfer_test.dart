import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/library_transfer.dart';

void main() {
  late Directory root, src, dst;
  late File journal;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-transfer-test-');
    src = await Directory('${root.path}/src').create();
    dst = await Directory('${root.path}/dst').create();
    journal = File('${root.path}/journal');
    for (final name in ['a', 'b']) {
      final dir = await Directory(
        '${src.path}/$name/1',
      ).create(recursive: true);
      await File('${dir.path}/page').writeAsString(name);
    }
    await File('${src.path}/download.db').writeAsString('metadata');
  });
  tearDown(() => root.delete(recursive: true));

  for (final copy in [false, true]) {
    test('resume after first complete book, forceCopy=$copy', () async {
      final transfer = LibraryTransfer(src, dst, journal, forceCopy: copy);
      await expectLater(
        transfer.run(
          progress: (done, total) {
            expect(total, 3);
            if (done == 1) throw StateError('interrupt');
          },
        ),
        throwsStateError,
      );
      expect(
        await dst
            .list()
            .where((e) => !e.path.contains('.pica-transfer-'))
            .length,
        1,
      );
      expect(await File('${src.path}/download.db').exists(), isTrue);
      final stage = jsonDecode(await journal.readAsString())['stage'];
      await File('${dst.path}/$stage/pending').writeAsString('partial');
      final retry = LibraryTransfer(src, dst, journal, forceCopy: copy);
      await retry.run();
      await retry.finish();
      for (final name in ['a', 'b']) {
        expect(await File('${dst.path}/$name/1/page').readAsString(), name);
      }
      expect(await File('${dst.path}/download.db').readAsString(), 'metadata');
      expect(await src.list().isEmpty, isTrue);
      expect(await journal.exists(), isFalse);
    });
  }

  test('interrupt mid-book, retain source and continue verified pages', () async {
    for (final name in ['a', 'b']) {
      await File('${src.path}/$name/1/extra').writeAsString('second');
    }
    var callbacks = 0;
    final first = LibraryTransfer(src, dst, journal, forceCopy: true);
    await expectLater(
      first.run(progress: (done, total) {
        if (++callbacks == 2) throw StateError('interrupted');
      }),
      throwsStateError,
    );
    for (final name in ['a', 'b']) {
      expect(await File('${src.path}/$name/1/page').readAsString(), name);
      expect(await File('${src.path}/$name/1/extra').readAsString(), 'second');
    }
    final other = await Directory('${root.path}/other').create();
    await expectLater(
      LibraryTransfer(src, other, journal).run(),
      throwsA(isA<FileSystemException>()),
    );
    expect(await other.list().isEmpty, isTrue);
    final second = LibraryTransfer(src, dst, journal, forceCopy: true);
    await second.run();
    await second.finish();
    for (final name in ['a', 'b']) {
      expect(await File('${dst.path}/$name/1/page').readAsString(), name);
      expect(await File('${dst.path}/$name/1/extra').readAsString(), 'second');
    }
  });

  test('resume rejects corrupted staged page and keeps original', () async {
    final transfer = LibraryTransfer(src, dst, journal, forceCopy: true);
    await expectLater(
      transfer.run(progress: (done, total) => throw StateError('interrupt')),
      throwsStateError,
    );
    final stage = jsonDecode(await journal.readAsString())['stage'];
    final page = File('${dst.path}/$stage/books/a/1/page');
    await page.parent.create(recursive: true);
    await page.writeAsString('x');
    await expectLater(
      LibraryTransfer(src, dst, journal, forceCopy: true).run(),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File('${src.path}/a/1/page').readAsString(), 'a');
    expect(await page.readAsString(), 'x');
  });

  test('preflight checks all conflicts before moving any book', () async {
    await File('${dst.path}/download.db').writeAsString('existing');
    await expectLater(
      LibraryTransfer(src, dst, journal).run(),
      throwsA(isA<FileSystemException>()),
    );
    expect(await src.list().length, 3);
    expect(await journal.exists(), isFalse);
    expect(await File('${dst.path}/download.db').readAsString(), 'existing');
  });
}
