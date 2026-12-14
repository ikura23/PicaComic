import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory workDir;

  setUp(() {
    workDir = Directory.systemTemp.createTempSync('pica_migration_test_');
  });

  tearDown(() {
    if (workDir.existsSync()) {
      workDir.deleteSync(recursive: true);
    }
  });

  /// 辅助方法：用纯 Dart archive 生成真实的 .picadata 备份包
  String buildZip(String fileName, Map<String, List<int>> files) {
    final zipPath = p.join(workDir.path, fileName);
    final arc = archive.Archive();
    files.forEach((name, bytes) {
      arc.addFile(archive.ArchiveFile(name, bytes.length, bytes));
    });
    final encoded = archive.ZipEncoder().encode(arc)!;
    File(zipPath).writeAsBytesSync(encoded);
    return zipPath;
  }

  List<int> buildLocalFavoriteDbBytes() {
    final dbPath = p.join(workDir.path, 'tmp_fav.db');
    final db = sqlite3.open(dbPath);
    try {
      db.execute('CREATE TABLE folder_order (folder_name TEXT, order_value INT);');
      db.execute('CREATE TABLE "默认收藏" (target TEXT PRIMARY KEY, name TEXT);');
      db.execute('CREATE TABLE "精品" (target TEXT PRIMARY KEY, name TEXT);');
      db.execute('INSERT INTO "默认收藏" VALUES ("1", "Comic A"), ("2", "Comic B");');
      db.execute('INSERT INTO "精品" VALUES ("3", "Comic C");');
    } finally {
      db.dispose();
    }
    return File(dbPath).readAsBytesSync();
  }

  List<int> buildHistoryDbBytes({required bool includeImageFavorites}) {
    final dbPath = p.join(
      workDir.path,
      'tmp_hist_${includeImageFavorites ? "v5" : "v4"}.db',
    );
    final db = sqlite3.open(dbPath);
    try {
      db.execute(
        'CREATE TABLE history (target TEXT PRIMARY KEY, title TEXT, time INT);',
      );
      db.execute('INSERT INTO history VALUES ("h1", "History 1", 1700000000);');
      db.execute('INSERT INTO history VALUES ("h2", "History 2", 1700000100);');
      if (includeImageFavorites) {
        db.execute(
          'CREATE TABLE image_favorites (id TEXT, cover TEXT, title TEXT, ep INT, page INT, other TEXT);',
        );
        db.execute(
          'INSERT INTO image_favorites VALUES ("img1", "", "T1", 1, 2, "{}");',
        );
      }
    } finally {
      db.dispose();
    }
    return File(dbPath).readAsBytesSync();
  }

  test('精准体检 5.x 备份（含收藏、历史、图片收藏、漫画源、Cookie、AI翻译、外置下载检测）', () async {
    final extDownloadDir = Directory(p.join(workDir.path, 'shared_downloads'))
      ..createSync(recursive: true);
    File(p.join(extDownloadDir.path, 'download.db')).writeAsBytesSync([1, 2, 3]);

    final settings = List<String>.filled(112, '0');
    settings[22] = extDownloadDir.path;
    settings[46] = '1763834396';

    final appdataBytes = utf8.encode(jsonEncode({
      'settings': settings,
      'firstUse': ['1', '0', '1', '1', '0'],
      'translationSettings': {'enabled': true},
    }));

    final backupPath = buildZip('v5.picadata', {
      'appdata': appdataBytes,
      'local_favorite.db': buildLocalFavoriteDbBytes(),
      'history.db': buildHistoryDbBytes(includeImageFavorites: true),
      'cookies.db': [1, 2, 3, 4],
      'image_translation.db': [5, 6, 7, 8],
      'comic_source/jm.data': utf8.encode('{}'),
      'comic_source/jm.js.bak': utf8.encode('backup'),
      'comic_source/jm.js': utf8.encode('class JM {}'),
      'comic_source/eh.js': utf8.encode('class EH {}'),
      'download/1001/1.jpg': List<int>.filled(2048, 0xFF),
    });

    final info = await inspectBackupFile(backupPath);
    expect(info.isValid, isTrue);
    expect(info.sourceLabel, contains('5.x'));
    expect(info.backupTimestamp, 1763834396);
    expect(info.favoriteFolderCount, 2);
    expect(info.favoriteComicCount, 3);
    expect(info.historyCount, 2);
    expect(info.imageFavoriteCount, 1);
    expect(info.comicSourceCount, 2);
    expect(info.sourceDataKeys, {'jm'});
    expect(info.hasCookies, isTrue);
    expect(info.hasTranslationStore, isTrue);
    expect(info.hasDownloadData, isTrue);
    expect(info.downloadFileCount, 1);
    expect(info.downloadBytes, 2048);
    expect(info.detectedExternalDownloadPath, extDownloadDir.path);
    expect(info.externalDownloadPathUsable, isTrue);
    expect(info.externalDownloadHasDb, isTrue);
    expect(info.needsOnlineSourceHint, isFalse);
  });

  test('兼容旧版 Pacalini 4.x 备份（无 image_favorites 表、空在线源、嵌套目录）', () async {
    final settings = List<String>.filled(88, '0');
    settings[22] = '/storage/emulated/0/Android/data/com.github.pacalini.pica_comic/files/download';
    settings[46] = '1';

    final backupPath = buildZip('legacy_nested.picadata', {
      'nested_root/appdata': utf8.encode(jsonEncode({'settings': settings})),
      'nested_root/localFavorite': utf8.encode(jsonEncode({
        '旧收藏夹': [
          {'name': 'Old Comic 1'},
          {'name': 'Old Comic 2'},
        ],
      })),
      'nested_root/history.db': buildHistoryDbBytes(includeImageFavorites: false),
    });

    final info = await inspectBackupFile(backupPath);
    expect(info.isValid, isTrue);
    expect(info.sourceLabel, contains('4.x'));
    expect(info.isLegacyFavoriteFormat, isTrue);
    expect(info.favoriteFolderCount, 1);
    expect(info.favoriteComicCount, 2);
    expect(info.historyCount, 2);
    expect(info.imageFavoriteCount, 0);
    // 旧包名私有沙盒目录不可跨包直读，应被过滤
    expect(info.detectedExternalDownloadPath, isNull);
    expect(info.externalDownloadPathUsable, isFalse);
    // 无在线源脚本但有收藏/历史，触发补装提示
    expect(info.needsOnlineSourceHint, isTrue);
  });

  test('损坏或非 ZIP 文件优雅返回错误而不抛异常', () async {
    final badFile = File(p.join(workDir.path, 'broken.picadata'))
      ..writeAsStringSync('this is definitely not a zip archive');
    final info = await inspectBackupFile(badFile.path);
    expect(info.isValid, isFalse);
    expect(info.errorMessage, isNotNull);

    final missing = await inspectBackupFile(p.join(workDir.path, 'missing.picadata'));
    expect(missing.isValid, isFalse);
  });

  test('回滚快照与 SQLite WAL 副文件清理机制可靠还原', () async {
    final dataDir = Directory(p.join(workDir.path, 'app_data'))
      ..createSync(recursive: true);
    final favDb = File(p.join(dataDir.path, 'local_favorite.db'))
      ..writeAsStringSync('ORIGINAL_FAV_DB');
    final favWal = File('${favDb.path}-wal')..writeAsStringSync('ORIGINAL_WAL');
    final sourceDir = Directory(p.join(dataDir.path, 'comic_source'))
      ..createSync(recursive: true);
    File(p.join(sourceDir.path, 'jm.js')).writeAsStringSync('OLD_JM');

    final snapshot = MigrationRollbackSnapshot.create(dataDir.path);
    try {
      // 模拟导入中途改坏目标文件并残留新 WAL
      favDb.writeAsStringSync('CORRUPTED_DATA');
      favWal.writeAsStringSync('DIRTY_WAL');
      sourceDir.deleteSync(recursive: true);

      // 触发失败回滚
      snapshot.restore();

      expect(favDb.readAsStringSync(), 'ORIGINAL_FAV_DB');
      expect(favWal.readAsStringSync(), 'ORIGINAL_WAL');
      expect(
        File(p.join(dataDir.path, 'comic_source', 'jm.js')).readAsStringSync(),
        'OLD_JM',
      );

      cleanupSqliteSidecars(favDb.path);
      expect(favWal.existsSync(), isFalse);
    } finally {
      snapshot.dispose();
    }
    expect(snapshot.snapshotDir.existsSync(), isFalse);
  });

  test('回滚删除导入新增的文件和暂存库，保留无关原件', () {
    final root = Directory(p.join(workDir.path, 'rollback'))..createSync();
    final original = File(p.join(root.path, 'original.cbz'))..writeAsStringSync('original');
    final snapshot = MigrationRollbackSnapshot.create(root.path);
    addTearDown(snapshot.dispose);
    final added = File(p.join(root.path, 'comic_source', 'test.data'))..createSync(recursive:true);
    final staging = File(p.join(root.path, 'history_temp.db'))..writeAsStringSync('pending');
    snapshot.restore();
    snapshot.restore();
    expect(added.existsSync(),isFalse);
    expect(staging.existsSync(),isFalse);
    expect(original.readAsStringSync(),'original');
    snapshot.dispose();
    expect(snapshot.restore, throwsStateError);
  });

  test('safeMoveDirectory 完整迁移嵌套目录并清理源目录', () async {
    final src = Directory(p.join(workDir.path, 'move_src'))
      ..createSync(recursive: true);
    final sub = Directory(p.join(src.path, 'comic_1', 'ep_1'))
      ..createSync(recursive: true);
    File(p.join(sub.path, '01.jpg')).writeAsStringSync('IMG_DATA');

    final dst = Directory(p.join(workDir.path, 'move_dst'));
    await safeMoveDirectory(src, dst);

    expect(src.existsSync(), isFalse);
    expect(
      File(p.join(dst.path, 'comic_1', 'ep_1', '01.jpg')).readAsStringSync(),
      'IMG_DATA',
    );
  });

  test('isPrivateAppSandboxPath 正确区分私有沙盒与可复用公共目录', () {
    expect(
      isPrivateAppSandboxPath(
          '/storage/emulated/0/Android/data/com.github.pacalini.pica_comic/files'),
      isTrue,
    );
    expect(
      isPrivateAppSandboxPath('/data/user/0/com.github.pacalini.pica_comic/files'),
      isTrue,
    );
    expect(
      isPrivateAppSandboxPath('/storage/emulated/0/Download/PicaComic'),
      isFalse,
    );
    expect(
      isPrivateAppSandboxPath('D:\\Comics\\PicaComic'),
      isFalse,
    );
  });

  test('scanRecentBackupFiles 按修改时间倒序扫出最新 .picadata 并跳过无关文件', () async {
    final scanDir = Directory(p.join(workDir.path, 'downloads'))
      ..createSync(recursive: true);
    final oldFile = File(p.join(scanDir.path, 'old.picadata'))
      ..writeAsBytesSync(List<int>.filled(64, 0x50));
    final newFile = File(p.join(scanDir.path, 'new.picadata'))
      ..writeAsBytesSync(List<int>.filled(64, 0x50));
    File(p.join(scanDir.path, 'ignore.txt')).writeAsStringSync('not backup');

    final now = DateTime.now();
    oldFile.setLastModifiedSync(now.subtract(const Duration(minutes: 30)));
    newFile.setLastModifiedSync(now.subtract(const Duration(minutes: 1)));

    final results = await scanRecentBackupFiles(
      searchDirs: [scanDir.path, p.join(workDir.path, 'non_existent')],
      maxAge: const Duration(hours: 2),
    );
    expect(results.length, 2);
    expect(p.basename(results.first.path), 'new.picadata');
    expect(p.basename(results.last.path), 'old.picadata');
  });
}
