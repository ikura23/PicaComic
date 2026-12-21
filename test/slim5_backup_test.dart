import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/data_migration.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-slim5-backup-');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> expectFormatMessage(
    Future<Object?> Function() action,
    String message,
  ) async {
    try {
      await action();
    } on FormatException catch (error) {
      expect(error.message, message);
      return;
    }
    fail('应抛出 FormatException：$message');
  }

  Future<void> writeManifest(
    Directory backup,
    Iterable<String> names,
  ) async {
    final files = <String, File>{
      for (final name in names) name: File(p.join(backup.path, name)),
    };
    await File(p.join(backup.path, backupManifestName)).writeAsString(
      jsonEncode(await buildBackupManifest(files)),
    );
  }

  void writeZip(String path, Map<String, List<int>> files) {
    final arc = archive.Archive();
    files.forEach((name, bytes) {
      arc.addFile(archive.ArchiveFile(name, bytes.length, bytes));
    });
    File(path).writeAsBytesSync(archive.ZipEncoder().encode(arc)!);
  }

  test('校验异常文案区分缺失、损坏与旧版无清单', () async {
    final backup = Directory(p.join(root.path, 'verify'))..createSync();
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '备份文件缺失',
    );

    final appdata = File(p.join(backup.path, 'appdata'))
      ..writeAsStringSync('{oops');
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '备份格式不受支持',
    );

    appdata.writeAsStringSync('{"backupFormat":1}');
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '缺少备份清单',
    );

    final manifest = File(p.join(backup.path, backupManifestName))
      ..writeAsStringSync('{oops');
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '备份清单已损坏',
    );

    manifest.writeAsStringSync(jsonEncode({'version': 2, 'files': {}}));
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '不支持的备份格式',
    );

    manifest.deleteSync();
    appdata.writeAsStringSync('{}');
    final legacy = await verifyBackupDirectory(backup);
    expect(legacy.quarantinedFiles, isEmpty);
  });

  test('可选条目损坏隔离、缺失忽略，核心条目损坏或缺失中止', () async {
    final backup = Directory(p.join(root.path, 'optional'))..createSync();
    final appdata = File(p.join(backup.path, 'appdata'))
      ..writeAsStringSync('{"backupFormat":1}');
    final core = File(p.join(backup.path, 'history.db'))
      ..writeAsStringSync('GOOD');
    final comment = File(p.join(backup.path, 'chapter_comments', 'c1.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"ok":1}');
    final cache = File(p.join(backup.path, 'details_cache.db'))
      ..writeAsStringSync('CACHE');
    final missingOptional = File(
      p.join(backup.path, 'local_add_comic_ui.json'),
    )..writeAsStringSync('{}');
    await writeManifest(backup, [
      'appdata',
      'history.db',
      'chapter_comments/c1.json',
      'details_cache.db',
      'local_add_comic_ui.json',
    ]);

    comment.writeAsStringSync('{"ok":2}');
    cache.writeAsStringSync('BROKEN');
    missingOptional.deleteSync();
    final existingQuarantine = File(
      p.join(backup.path, 'corrupted_quarantine', 'keep.txt'),
    )..createSync(recursive: true)
      ..writeAsStringSync('KEEP');

    final result = await verifyBackupDirectory(backup);
    expect(
      result.quarantinedFiles,
      unorderedEquals(['chapter_comments/c1.json', 'details_cache.db']),
    );
    expect(comment.existsSync(), isFalse);
    expect(cache.existsSync(), isFalse);
    expect(
      File(
        p.join(
          backup.path,
          'corrupted_quarantine',
          'chapter_comments__c1.json',
        ),
      ).readAsStringSync(),
      '{"ok":2}',
    );
    expect(existingQuarantine.readAsStringSync(), 'KEEP');
    expect(core.readAsStringSync(), 'GOOD');
    expect(appdata.readAsStringSync(), '{"backupFormat":1}');

    core.writeAsStringSync('BAD!');
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '备份文件校验失败',
    );
    core.deleteSync();
    await expectFormatMessage(
      () => verifyBackupDirectory(backup),
      '备份文件缺失',
    );
  });

  test('体检兼容包裹根目录并读取清单与 appdata，损坏清单拒绝', () async {
    final zipPath = p.join(root.path, 'nested.picadata');
    writeZip(zipPath, {
      'wrapper/picadata-manifest.json': utf8.encode(
        jsonEncode({'version': 1, 'files': <String, dynamic>{}}),
      ),
      'wrapper/appdata': utf8.encode('{"settings":["a"]}'),
      'wrapper/download/1.jpg': List<int>.filled(32, 7),
    });
    final info = await inspectBackupFile(zipPath);
    expect(info.isValid, isTrue, reason: info.errorMessage);
    expect(info.downloadFileCount, 1);
    expect(info.downloadBytes, 32);
    expect(info.hasDownloadData, isTrue);

    final badPath = p.join(root.path, 'bad-manifest.picadata');
    writeZip(badPath, {
      'wrapper/picadata-manifest.json': utf8.encode('{bad'),
      'wrapper/appdata': utf8.encode('{"settings":[]}'),
    });
    final bad = await inspectBackupFile(badPath);
    expect(bad.isValid, isFalse);
    expect(bad.errorMessage, contains('备份清单损坏'));

    final corruptDbPath = p.join(root.path, 'corrupt-db.picadata');
    writeZip(corruptDbPath, {
      'appdata': utf8.encode('{"settings":[]}'),
      'local_favorite.db': utf8.encode('not sqlite'),
      'history.db': utf8.encode('not sqlite'),
    });
    final corruptDb = await inspectBackupFile(corruptDbPath);
    expect(corruptDb.isValid, isTrue, reason: corruptDb.errorMessage);
    expect(corruptDb.favoriteFolderCount, 0);
    expect(corruptDb.favoriteComicCount, 0);
    expect(corruptDb.historyCount, 0);
    expect(corruptDb.imageFavoriteCount, 0);
  });

  test('回滚快照恢复副文件并清理导入新增项，快照缺失时先拒绝', () async {
    final data = Directory(p.join(root.path, 'data'))..createSync();
    final history = File(p.join(data.path, 'history.db'))
      ..writeAsStringSync('OLD_DB');
    final wal = File('${history.path}-wal')..writeAsStringSync('OLD_WAL');
    final sourceDir = Directory(p.join(data.path, 'comic_source'))
      ..createSync(recursive: true);
    File(p.join(sourceDir.path, 'jm.js')).writeAsStringSync('OLD_JS');

    final snapshot = MigrationRollbackSnapshot.create(data.path);
    try {
      history.writeAsStringSync('NEW_DB');
      wal.writeAsStringSync('NEW_WAL');
      final staleJournal = File('${history.path}-journal')
        ..writeAsStringSync('STALE_JOURNAL');
      File(p.join(sourceDir.path, 'jm.js')).writeAsStringSync('NEW_JS');
      File(p.join(sourceDir.path, 'extra.js')).writeAsStringSync('EXTRA');
      final addedDir = Directory(p.join(data.path, 'chapter_comments'))
        ..createSync();
      File(p.join(addedDir.path, 'new.json')).writeAsStringSync('{}');

      snapshot.restore();

      expect(history.readAsStringSync(), 'OLD_DB');
      expect(wal.readAsStringSync(), 'OLD_WAL');
      expect(staleJournal.existsSync(), isFalse);
      expect(
        File(p.join(data.path, 'comic_source', 'jm.js')).readAsStringSync(),
        'OLD_JS',
      );
      expect(
        File(p.join(data.path, 'comic_source', 'extra.js')).existsSync(),
        isFalse,
      );
      expect(addedDir.existsSync(), isFalse);
    } finally {
      snapshot.dispose();
    }
    expect(snapshot.snapshotDir.existsSync(), isFalse);

    final data2 = Directory(p.join(root.path, 'data2'))..createSync();
    final cookie = File(p.join(data2.path, 'cookies.db'))
      ..writeAsStringSync('ORIGINAL');
    final brokenSnapshot = MigrationRollbackSnapshot.create(data2.path);
    try {
      File(
        p.join(brokenSnapshot.snapshotDir.path, 'cookies.db'),
      ).deleteSync();
      cookie.writeAsStringSync('IMPORTED');
      expect(
        brokenSnapshot.restore,
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', '回滚快照缺失'),
        ),
      );
      expect(cookie.readAsStringSync(), 'IMPORTED');
    } finally {
      brokenSnapshot.dispose();
    }
  });

  test('书库导入回滚恢复旧库及三种 SQLite 副文件并跳过导入副文件', () async {
    final library = Directory(p.join(root.path, 'library'))..createSync();
    File(p.join(library.path, 'download.db')).writeAsStringSync('OLD_DB');
    File(p.join(library.path, 'download.db-wal')).writeAsStringSync('OLD_WAL');
    File(p.join(library.path, 'download.db-shm')).writeAsStringSync('OLD_SHM');
    File(
      p.join(library.path, 'download.db-journal'),
    ).writeAsStringSync('OLD_JOURNAL');
    File(p.join(library.path, 'book', '0.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old');

    final input = Directory(p.join(root.path, 'input'))..createSync();
    File(p.join(input.path, 'download.db')).writeAsStringSync('NEW_DB');
    File(p.join(input.path, 'download.db-wal')).writeAsStringSync('NEW_WAL');
    File(p.join(input.path, 'download.db-shm')).writeAsStringSync('NEW_SHM');
    File(
      p.join(input.path, 'download.db-journal'),
    ).writeAsStringSync('NEW_JOURNAL');
    File(p.join(input.path, 'book', '0.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('new');
    File(p.join(input.path, 'book', '1.jpg')).writeAsStringSync('added');

    final importer = DownloadImport(library);
    try {
      await importer.apply(input);
      expect(
        File(p.join(library.path, 'download.db')).readAsStringSync(),
        'NEW_DB',
      );
      for (final suffix in const ['-wal', '-shm', '-journal']) {
        expect(
          File(p.join(library.path, 'download.db$suffix')).existsSync(),
          isFalse,
        );
      }
      expect(
        File(p.join(library.path, 'book', '0.jpg')).readAsStringSync(),
        'new',
      );

      await importer.rollback();
      expect(
        File(p.join(library.path, 'download.db')).readAsStringSync(),
        'OLD_DB',
      );
      expect(
        File(p.join(library.path, 'download.db-wal')).readAsStringSync(),
        'OLD_WAL',
      );
      expect(
        File(p.join(library.path, 'download.db-shm')).readAsStringSync(),
        'OLD_SHM',
      );
      expect(
        File(p.join(library.path, 'download.db-journal')).readAsStringSync(),
        'OLD_JOURNAL',
      );
      expect(
        File(p.join(library.path, 'book', '0.jpg')).readAsStringSync(),
        'old',
      );
      expect(
        File(p.join(library.path, 'book', '1.jpg')).existsSync(),
        isFalse,
      );
    } finally {
      await importer.dispose();
    }
    expect(
      library
          .listSync(followLinks: false)
          .whereType<Directory>()
          .where((dir) => p.basename(dir.path).startsWith('.restore-')),
      isEmpty,
    );
  });
}
