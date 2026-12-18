import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/appdata_rollback_state.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/zip_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

Directory _createBuildTemp(String prefix) {
  final build = Directory('build');
  if (!build.existsSync()) build.createSync(recursive: true);
  return build.createTempSync(prefix);
}

String _buildZip(String path, Map<String, List<int>> files) {
  final arc = archive.Archive();
  files.forEach((name, bytes) {
    arc.addFile(archive.ArchiveFile(name, bytes.length, bytes));
  });
  final encoded = archive.ZipEncoder().encode(arc)!;
  File(path).writeAsBytesSync(encoded);
  return path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory appDataDir;

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    appDataDir = _createBuildTemp('safety_backup_appdata_');
    App.dataPath = appDataDir.path;
    App.cachePath = appDataDir.path;
  });

  tearDownAll(() {
    if (appDataDir.existsSync()) appDataDir.deleteSync(recursive: true);
  });

  setUp(() {
    root = _createBuildTemp('safety_backup_case_');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('回滚快照完整保留并清理 SQLite -journal/-wal/-shm 副文件', () {
    final dataDir = Directory(p.join(root.path, 'data'))..createSync();
    final db = File(p.join(dataDir.path, 'history.db'))
      ..writeAsStringSync('ORIGINAL_DB');
    final wal = File('${db.path}-wal')..writeAsStringSync('ORIGINAL_WAL');
    final shm = File('${db.path}-shm')..writeAsStringSync('ORIGINAL_SHM');
    final journal = File('${db.path}-journal')
      ..writeAsStringSync('ORIGINAL_JOURNAL');

    final snapshot = MigrationRollbackSnapshot.create(dataDir.path);
    try {
      // 模拟导入替换数据库并写入新的副文件
      db.writeAsStringSync('IMPORTED_DB');
      wal.writeAsStringSync('IMPORTED_WAL');
      shm.writeAsStringSync('IMPORTED_SHM');
      journal.writeAsStringSync('IMPORTED_HOT_JOURNAL');

      snapshot.restore();

      expect(db.readAsStringSync(), 'ORIGINAL_DB');
      expect(wal.readAsStringSync(), 'ORIGINAL_WAL');
      expect(shm.readAsStringSync(), 'ORIGINAL_SHM');
      expect(journal.readAsStringSync(), 'ORIGINAL_JOURNAL');

      // 快照中原本没有副文件时，恢复必须删除导入期间产生的残留热日志
      final freshDir = Directory(p.join(root.path, 'fresh'))..createSync();
      final freshDb = File(p.join(freshDir.path, 'local_favorite.db'))
        ..writeAsStringSync('FRESH_DB');
      final fresh = MigrationRollbackSnapshot.create(freshDir.path);
      try {
        freshDb.writeAsStringSync('IMPORTED_DB');
        final staleJournal = File('${freshDb.path}-journal')
          ..writeAsStringSync('STALE_HOT_JOURNAL');
        final staleWal = File('${freshDb.path}-wal')
          ..writeAsStringSync('STALE_WAL');
        fresh.restore();
        expect(freshDb.readAsStringSync(), 'FRESH_DB');
        expect(staleJournal.existsSync(), isFalse);
        expect(staleWal.existsSync(), isFalse);
      } finally {
        fresh.dispose();
      }
    } finally {
      snapshot.dispose();
    }
  });

  test('导入失败回滚恢复被就地改写的 appdata 列表与本地持久化', () async {
    appdata.searchHistory = ['旧搜索词'];
    appdata.favoriteTags = {'旧标签'};
    appdata.blockingKeyword = ['旧屏蔽词'];
    appdata.jmBlockingKeyword = ['旧禁漫屏蔽词'];
    appdata.blockedCommentWords = ['旧评论屏蔽词'];
    appdata.firstUse = ['1', '0', '1', '1', '0'];
    appdata.implicitData = ['old-implicit'];
    await appdata.writeSearchHistory();
    await appdata.writeFavoriteTags();
    await appdata.writeBlockingKeyword();
    await appdata.writeJmBlockingKeyword();
    await appdata.writeBlockedCommentWords();
    await appdata.writeFirstUse();
    await appdata.writeImplicitData();

    final guard = AppdataRollbackState.capture(appdata);

    // 模拟 readDataFromJson 已写入新内容后导入在后续步骤失败
    appdata.searchHistory = ['新搜索词'];
    appdata.favoriteTags = {'新标签'};
    appdata.blockingKeyword = ['新屏蔽词'];
    appdata.jmBlockingKeyword = ['新禁漫屏蔽词'];
    appdata.blockedCommentWords = ['新评论屏蔽词'];
    appdata.firstUse = ['0', '0', '0', '0', '0'];
    appdata.implicitData = ['new-implicit'];
    await appdata.writeSearchHistory();
    await appdata.writeFavoriteTags();
    await appdata.writeBlockingKeyword();
    await appdata.writeJmBlockingKeyword();
    await appdata.writeBlockedCommentWords();
    await appdata.writeFirstUse();
    await appdata.writeImplicitData();

    await guard.restore(appdata);

    expect(appdata.searchHistory, ['旧搜索词']);
    expect(appdata.favoriteTags, {'旧标签'});
    expect(appdata.blockingKeyword, ['旧屏蔽词']);
    expect(appdata.jmBlockingKeyword, ['旧禁漫屏蔽词']);
    expect(appdata.blockedCommentWords, ['旧评论屏蔽词']);
    expect(appdata.firstUse, ['1', '0', '1', '1', '0']);
    expect(appdata.implicitData, ['old-implicit']);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('search'), ['旧搜索词']);
    expect(prefs.getStringList('favoriteTags'), ['旧标签']);
    expect(prefs.getStringList('blockingKeyword'), ['旧屏蔽词']);
    expect(prefs.getStringList('jmBlockingKeyword'), ['旧禁漫屏蔽词']);
    expect(prefs.getStringList('blockedCommentWords'), ['旧评论屏蔽词']);
    expect(prefs.getStringList('firstUse'), ['1', '0', '1', '1', '0']);
    expect(prefs.getStringList('implicitData'), ['old-implicit']);
    expect(
      jsonDecode(
        File(p.join(appDataDir.path, 'image_translation_implicit_data.json'))
            .readAsStringSync(),
      ),
      isA<Map>(),
    );
  });

  test('书库导入中途类型冲突失败后回滚原页并清理 .restore 临时目录', () async {
    final library = Directory(p.join(root.path, 'library'))..createSync();
    final originalPage = File(p.join(library.path, 'a.txt'))
      ..writeAsStringSync('old');
    final conflictFile = File(p.join(library.path, 'z'))
      ..writeAsStringSync('must-survive');

    final input = Directory(p.join(root.path, 'input'))..createSync();
    File(p.join(input.path, 'a.txt')).writeAsStringSync('new');
    File(p.join(input.path, 'new-file.txt')).writeAsStringSync('added');
    File(p.join(input.path, 'z', '1.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('conflict-child');

    final importer = DownloadImport(library);
    Object? error;
    try {
      await importer.apply(input);
    } catch (e) {
      error = e;
    }
    expect(error, isA<FileSystemException>());
    await importer.rollback();
    await importer.dispose();

    expect(originalPage.readAsStringSync(), 'old');
    expect(conflictFile.readAsStringSync(), 'must-survive');
    expect(File(p.join(library.path, 'z', '1.jpg')).existsSync(), isFalse);
    expect(File(p.join(library.path, 'new-file.txt')).existsSync(), isFalse);
    expect(
      library
          .listSync(followLinks: false)
          .whereType<Directory>()
          .where((d) => p.basename(d.path).startsWith('.restore-')),
      isEmpty,
    );
  });

  test('safeMoveDirectory 拒绝目录自包含并保留原件', () async {
    final source = Directory(p.join(root.path, 'src'))..createSync();
    final original = File(p.join(source.path, 'page.jpg'))
      ..writeAsStringSync('ORIGINAL_PAGE');
    final nestedTarget = Directory(p.join(source.path, 'nested', 'deep'));

    await expectLater(
      safeMoveDirectory(source, nestedTarget),
      throwsA(isA<FileSystemException>()),
    );
    expect(original.readAsStringSync(), 'ORIGINAL_PAGE');
    expect(nestedTarget.existsSync(), isFalse);
  });

  test('备份导出原子覆盖旧包、失败保留旧包并清理临时文件', () async {
    final dataDir = Directory(p.join(root.path, 'data'))..createSync();
    final downloadDir = Directory(p.join(root.path, 'download'))..createSync();
    File(p.join(downloadDir.path, 'page.jpg')).writeAsStringSync('PAGE');
    final out = File(p.join(root.path, 'out.picadata'))
      ..writeAsStringSync('OLD_BACKUP');

    final first = await writeBackupArchive(
      dataDir.path,
      jsonEncode({'backupFormat': 1, 'settings': List<String>.filled(5, '0')}),
      downloadDir.path,
      out.path,
      portable: true,
    );
    expect(first, isNull);
    final goodBytes = out.readAsBytesSync();
    expect(utf8.decode(goodBytes, allowMalformed: true), isNot('OLD_BACKUP'));
    expect(
      root
          .listSync(followLinks: false)
          .whereType<File>()
          .where((f) => f.path.contains('.part-')),
      isEmpty,
    );

    final restored = Directory(p.join(root.path, 'restored'));
    await extractPortableZipFile(out.path, restored.path);
    await verifyBackupDirectory(restored);
    expect(
      File(p.join(restored.path, 'download', 'page.jpg')).readAsStringSync(),
      'PAGE',
    );

    final failed = await writeBackupArchive(
      dataDir.path,
      jsonEncode({'backupFormat': 1, 'settings': <String>[]}),
      p.join(root.path, 'missing-download-dir'),
      out.path,
      portable: true,
    );
    expect(failed, isNotNull);
    expect(out.readAsBytesSync(), goodBytes);
    expect(
      root
          .listSync(followLinks: false)
          .whereType<File>()
          .where((f) => f.path.contains('.part-')),
      isEmpty,
    );
    expect(
      dataDir
          .listSync(followLinks: false)
          .where((e) => p.basename(e.path).startsWith('backup_export_')),
      isEmpty,
    );
  });

  test('便携解压拒绝越界条目且不写出目标目录', () async {
    final zipPath = _buildZip(p.join(root.path, 'evil.picadata'), {
      'appdata': utf8.encode('{"backupFormat":1}'),
      '../escape.txt': utf8.encode('escaped'),
      'nested/../../escape2.txt': utf8.encode('escaped2'),
    });
    final dest = Directory(p.join(root.path, 'dest'));
    await expectLater(
      extractPortableZipFile(zipPath, dest.path),
      throwsFormatException,
    );
    expect(File(p.join(root.path, 'escape.txt')).existsSync(), isFalse);
    expect(File(p.join(root.path, 'escape2.txt')).existsSync(), isFalse);
  });

  test('备份导出失败只清理自己的临时文件，不误删同前缀兄弟、含 .part- 目录内文件与旧备份',
      () async {
    final dataDir = Directory(p.join(root.path, 'data'))..createSync();
    final outDir = Directory(p.join(root.path, 'docs.part-keep'))..createSync();
    final out = File(p.join(outDir.path, 'backup.picadata'))
      ..writeAsStringSync('OLD_BACKUP');
    final samePrefixSibling = File('${out.path}.part-sibling')
      ..writeAsStringSync('SIBLING_BACKUP');
    final concurrentTemp = File('${out.path}.part-other-writer')
      ..writeAsStringSync('OTHER_TEMP');
    final unrelated = File(p.join(outDir.path, 'keep.picadata'))
      ..writeAsStringSync('UNRELATED');
    final expectedFiles = <String>{
      'backup.picadata',
      'backup.picadata.part-sibling',
      'backup.picadata.part-other-writer',
      'keep.picadata',
    };

    // 失败导出（下载目录不存在）不得删除旧备份、同前缀兄弟文件或他人临时包
    final failed = await writeBackupArchive(
      dataDir.path,
      jsonEncode({'backupFormat': 1, 'settings': <String>[]}),
      p.join(root.path, 'missing-download-dir'),
      out.path,
      portable: true,
    );
    expect(failed, isNotNull);
    expect(out.readAsStringSync(), 'OLD_BACKUP');
    expect(samePrefixSibling.readAsStringSync(), 'SIBLING_BACKUP');
    expect(concurrentTemp.readAsStringSync(), 'OTHER_TEMP');
    expect(unrelated.readAsStringSync(), 'UNRELATED');
    expect(
      outDir
          .listSync(followLinks: false)
          .whereType<File>()
          .map((f) => p.basename(f.path))
          .toSet(),
      expectedFiles,
    );
    expect(
      dataDir
          .listSync(followLinks: false)
          .where((e) => p.basename(e.path).startsWith('backup_export_')),
      isEmpty,
    );

    // 含 .part- 的目录内成功导出仍能原子覆盖旧包，且不触碰其它文件
    final ok = await writeBackupArchive(
      dataDir.path,
      jsonEncode({
        'backupFormat': 1,
        'settings': List<String>.filled(5, '0'),
      }),
      null,
      out.path,
      portable: true,
    );
    expect(ok, isNull);
    expect(utf8.decode(out.readAsBytesSync(), allowMalformed: true),
        isNot('OLD_BACKUP'));
    expect(samePrefixSibling.readAsStringSync(), 'SIBLING_BACKUP');
    expect(concurrentTemp.readAsStringSync(), 'OTHER_TEMP');
    expect(unrelated.readAsStringSync(), 'UNRELATED');
    expect(
      outDir
          .listSync(followLinks: false)
          .whereType<File>()
          .map((f) => p.basename(f.path))
          .toSet(),
      expectedFiles,
    );
  });
}
