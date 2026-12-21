// 26121724 数据安全复审 4 项风险专项隔离测试：
// 1. WebDAV 跨库预合并失败或中途切换配置时，已写收藏库必须回滚；
// 2. 图片收藏 other 字段损坏时，合并自动清洗且缓存初始化单行容错不崩；
// 3. 本地历史库不可用时，tryUpdateDb 自动尝试恢复，仍不可用时抛错并保留 history_temp.db；
// 4. 下载入库时取消若回滚失败，必须向用户告警且不误删磁盘目录。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_manager.dart'
    show DownloadProgress;
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/foundation/webdav_premerge.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

Directory _createTempDir(String prefix) =>
    Directory.systemTemp.createTempSync(prefix);

void _deleteDirSafe(Directory dir) {
  try {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  } catch (_) {}
}

void _writeFavoriteDb(
  String path,
  List<({String target, String name, String time})> items,
) {
  final file = File(path);
  if (file.existsSync()) file.deleteSync();
  final db = sqlite3.open(path);
  try {
    db.execute('''
      CREATE TABLE folder_sync (
        folder_name TEXT PRIMARY KEY,
        time TEXT,
        key TEXT,
        sync_data TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE folder_order (
        folder_name TEXT PRIMARY KEY,
        order_value INT
      );
    ''');
    db.execute('''
      CREATE TABLE favorite_tombstones (
        folder TEXT NOT NULL,
        target TEXT NOT NULL,
        type TEXT NOT NULL,
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY (folder, target, type)
      );
    ''');
    db.execute('''
      CREATE TABLE folder_tombstones (
        folder TEXT PRIMARY KEY,
        deleted_at INTEGER NOT NULL
      );
    ''');
    db.execute('''
      CREATE TABLE "默认" (
        target TEXT,
        name TEXT,
        author TEXT,
        type INT,
        tags TEXT,
        cover_path TEXT,
        time TEXT,
        display_order INT,
        last_update_time INTEGER DEFAULT NULL,
        has_new_update INTEGER DEFAULT 0,
        last_check_time INTEGER DEFAULT NULL,
        PRIMARY KEY (target, type)
      );
    ''');
    db.execute(
      "INSERT OR REPLACE INTO folder_order (folder_name, order_value) "
      "VALUES ('默认', 0);",
    );
    for (final item in items) {
      db.execute('''
        INSERT OR REPLACE INTO "默认"
          (target, name, author, type, tags, cover_path, time, display_order)
        VALUES (?, ?, 'author', 0, 'tag', 'https://example.com/c.jpg', ?, 0);
      ''', [item.target, item.name, item.time]);
    }
  } finally {
    db.dispose();
  }
}

void _writeHistoryDb(
  String path, {
  List<({String target, String title, int time})> histories = const [],
  List<({String id, String title, int ep, int page, Object? other})>
      imageFavorites = const [],
}) {
  final file = File(path);
  if (file.existsSync()) file.deleteSync();
  final db = sqlite3.open(path);
  try {
    db.execute('''
      CREATE TABLE history (
        target TEXT PRIMARY KEY,
        title TEXT,
        subtitle TEXT,
        cover TEXT,
        time INT,
        type INT,
        ep INT,
        page INT,
        readEpisode TEXT,
        max_page INT
      );
    ''');
    db.execute('''
      CREATE TABLE history_tombstones (
        target TEXT PRIMARY KEY,
        deleted_at INTEGER NOT NULL
      );
    ''');
    db.execute('''
      CREATE TABLE image_favorites (
        id TEXT,
        title TEXT,
        cover TEXT,
        ep INT,
        page INT,
        other TEXT,
        added_at INTEGER DEFAULT 0,
        PRIMARY KEY (id, ep, page)
      );
    ''');
    db.execute('''
      CREATE TABLE image_favorite_tombstones (
        id TEXT NOT NULL,
        ep INT NOT NULL,
        page INT NOT NULL,
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY (id, ep, page)
      );
    ''');
    for (final item in histories) {
      db.execute('''
        INSERT OR REPLACE INTO history
          (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES (?, ?, 'sub', '', ?, 0, 1, 1, '[]', 10);
      ''', [item.target, item.title, item.time]);
    }
    for (final img in imageFavorites) {
      db.execute('''
        INSERT OR REPLACE INTO image_favorites
          (id, title, cover, ep, page, other, added_at)
        VALUES (?, ?, 'cover.jpg', ?, ?, ?, ?);
      ''', [
        img.id,
        img.title,
        img.ep,
        img.page,
        img.other,
        DateTime.now().millisecondsSinceEpoch,
      ]);
    }
  } finally {
    db.dispose();
  }
}

Future<File> _createBackupZip({
  required Directory root,
  required String name,
  required int version,
  required String favDbPath,
  required String histDbPath,
}) async {
  final stage = Directory(p.join(root.path, 'stage_$name'))
    ..createSync(recursive: true);
  final settings = List<String>.from(appdata.settings);
  while (settings.length <= 46) {
    settings.add('0');
  }
  settings[46] = version.toString();
  final appdataJson = jsonEncode({
    'backupFormat': 1,
    'settings': settings,
  });
  final appdataFile = File(p.join(stage.path, 'appdata'))
    ..writeAsStringSync(appdataJson);
  final favCopy = File(favDbPath).copySync(p.join(stage.path, 'local_favorite.db'));
  final histCopy = File(histDbPath).copySync(p.join(stage.path, 'history.db'));
  final manifest = await buildBackupManifest({
    'appdata': appdataFile,
    'local_favorite.db': favCopy,
    'history.db': histCopy,
  });
  File(p.join(stage.path, backupManifestName))
      .writeAsStringSync(jsonEncode(manifest));

  final zipArchive = archive.Archive();
  for (final fileName in const [
    'appdata',
    'local_favorite.db',
    'history.db',
    backupManifestName,
  ]) {
    final bytes = File(p.join(stage.path, fileName)).readAsBytesSync();
    zipArchive.addFile(archive.ArchiveFile(fileName, bytes.length, bytes));
  }
  final zipBytes = archive.ZipEncoder().encode(zipArchive)!;
  final zipFile = File(p.join(root.path, '$name.picadata'))
    ..writeAsBytesSync(zipBytes);
  return zipFile;
}

Set<String> _readFavoriteTargets(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    return db
        .select('SELECT target FROM "默认";')
        .map((r) => r['target'].toString())
        .toSet();
  } finally {
    db.dispose();
  }
}

class _RollbackFailTask extends DownloadingItem {
  _RollbackFailTask(
    String id, {
    required String directoryName,
    required this.item,
  }) : super(null, null, null, id, type: DownloadType.picacg) {
    directory = directoryName;
  }

  final DownloadedItem item;
  int pauses = 0;
  int stops = 0;

  @override
  void start() {}

  @override
  void pause() {
    pauses++;
    super.pause();
  }

  @override
  void stop() {
    stops++;
    super.stop();
  }

  @override
  Future<DownloadedItem> toDownloadedItem() async => item;

  @override
  String get title => id;

  @override
  String get cover => '';

  @override
  Map<String, dynamic> toMap() => toBaseMap();

  @override
  Future<Map<int, List<String>>> getLinks() async => const {};

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async =>
      const Stream.empty();
}

void _resetDir(Directory dir) {
  if (dir.existsSync()) {
    for (final entity in dir.listSync(followLinks: false)) {
      entity.deleteSync(recursive: true);
    }
  } else {
    dir.createSync(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sharedRoot;
  late Directory sharedDataDir;
  late Directory sharedCacheDir;

  setUpAll(() {
    sharedRoot = _createTempDir('safety15_shared_');
    sharedDataDir = Directory(p.join(sharedRoot.path, 'data'))
      ..createSync(recursive: true);
    sharedCacheDir = Directory(p.join(sharedRoot.path, 'cache'))
      ..createSync(recursive: true);
    App.dataPath = sharedDataDir.path;
    App.cachePath = sharedCacheDir.path;
  });

  tearDownAll(() {
    _deleteDirSafe(sharedRoot);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _resetDir(sharedDataDir);
    _resetDir(sharedCacheDir);
  });

  group('数据安全复审 #1：WebDAV 跨库预合并原子回滚', () {
    late Directory root;

    setUp(() async {
      root = _createTempDir('safety15_dav_');
      while (appdata.settings.length <= 46) {
        appdata.settings.add('0');
      }
      appdata.settings[46] = '2000';
      await LocalFavoritesManager().init();
      await HistoryManager().init();
    });

    tearDown(() async {
      _deleteDirSafe(root);
    });

    test('收藏合并完成后配置切换(stillCurrent==false)，必须回滚已写收藏', () async {
      final localFavPath = p.join(App.dataPath, 'local_favorite.db');
      final localHistPath = p.join(App.dataPath, 'history.db');
      _writeFavoriteDb(localFavPath, [
        (target: 'local_only', name: '本地漫画', time: '2026-12-19 10:00:00'),
      ]);
      _writeHistoryDb(localHistPath, histories: [
        (target: 'hist_local', title: '本地历史', time: 1700000000000),
      ]);

      final remoteFavPath = p.join(root.path, 'remote_fav.db');
      final remoteHistPath = p.join(root.path, 'remote_hist.db');
      _writeFavoriteDb(remoteFavPath, [
        (target: 'remote_new', name: '远端新增', time: '2026-12-19 09:00:00'),
      ]);
      _writeHistoryDb(remoteHistPath, histories: [
        (target: 'hist_remote', title: '远端历史', time: 1700000001000),
      ]);

      final backupZip = await _createBackupZip(
        root: root,
        name: 'older_switch',
        version: 1500,
        favDbPath: remoteFavPath,
        histDbPath: remoteHistPath,
      );

      // mergeOlderWebDavBackup 中仍有效的检查点共 6 次，第 7 次（收藏合并完、历史合并前）切换配置返回 false。
      var calls = 0;
      final merged = await mergeOlderWebDavBackup(
        backupZip.path,
        1500,
        () {
          calls++;
          return calls <= 6;
        },
      );

      expect(merged, isFalse);
      expect(_readFavoriteTargets(localFavPath), equals({'local_only'}));
    });

    test('收藏合并完成后历史合并前抛错，必须回滚本机收藏库不留脏数据', () async {
      final localFavPath = p.join(App.dataPath, 'local_favorite.db');
      final localHistPath = p.join(App.dataPath, 'history.db');
      _writeFavoriteDb(localFavPath, [
        (target: 'local_keep', name: '本地保留', time: '2026-12-19 10:00:00'),
      ]);
      _writeHistoryDb(localHistPath, histories: [
        (target: 'hist_local', title: '本地历史', time: 1700000000000),
      ]);

      final remoteFavPath = p.join(root.path, 'remote_fav2.db');
      final remoteHistPath = p.join(root.path, 'remote_hist2.db');
      _writeFavoriteDb(remoteFavPath, [
        (target: 'remote_dirty', name: '远端脏数据', time: '2026-12-19 09:00:00'),
      ]);
      _writeHistoryDb(remoteHistPath, histories: [
        (target: 'hist_remote', title: '远端历史', time: 1700000001000),
      ]);

      final backupZip = await _createBackupZip(
        root: root,
        name: 'older_throw',
        version: 1500,
        favDbPath: remoteFavPath,
        histDbPath: remoteHistPath,
      );

      final merged = await mergeOlderWebDavBackup(
        backupZip.path,
        1500,
        () => true,
        beforeHistoryMergeForTest: () async {
          throw StateError('模拟历史库合并异常');
        },
      );

      expect(merged, isFalse);
      expect(_readFavoriteTargets(localFavPath), equals({'local_keep'}));
    });

    test('两库都写入后最后一次配置切换(stillCurrent==false)，必须同时回滚收藏库与历史库', () async {
      final localFavPath = p.join(App.dataPath, 'local_favorite.db');
      final localHistPath = p.join(App.dataPath, 'history.db');
      _writeFavoriteDb(localFavPath, [
        (target: 'local_fav_a', name: '本地收藏A', time: '2026-12-19 10:00:00'),
      ]);
      _writeHistoryDb(localHistPath, histories: [
        (target: 'local_hist_a', title: '本地历史A', time: 1700000000000),
      ]);

      final remoteFavPath = p.join(root.path, 'remote_fav3.db');
      final remoteHistPath = p.join(root.path, 'remote_hist3.db');
      _writeFavoriteDb(remoteFavPath, [
        (target: 'remote_fav_b', name: '远端收藏B', time: '2026-12-19 09:00:00'),
      ]);
      _writeHistoryDb(remoteHistPath, histories: [
        (target: 'remote_hist_b', title: '远端历史B', time: 1700000001000),
      ]);

      final backupZip = await _createBackupZip(
        root: root,
        name: 'older_late_switch',
        version: 1500,
        favDbPath: remoteFavPath,
        histDbPath: remoteHistPath,
      );

      // 前 7 次返回 true，第 8 次（两库合并完成后最终检查）返回 false，触发双库回滚。
      var calls = 0;
      final merged = await mergeOlderWebDavBackup(
        backupZip.path,
        1500,
        () {
          calls++;
          return calls <= 7;
        },
      );

      expect(merged, isFalse);
      expect(_readFavoriteTargets(localFavPath), equals({'local_fav_a'}));
      final histDb = sqlite3.open(localHistPath, mode: OpenMode.readOnly);
      try {
        final targets = histDb
            .select('SELECT target FROM history;')
            .map((r) => r['target'].toString())
            .toSet();
        expect(targets, equals({'local_hist_a'}));
      } finally {
        histDb.dispose();
      }
    });
  });

  group('数据安全复审 #2：图片收藏 other 损坏容错', () {
    late Directory root;

    setUp(() async {
      root = _createTempDir('safety15_imgfav_');
      await HistoryManager().init();
    });

    tearDown(() {
      _deleteDirSafe(root);
    });

    test('合并清洗远端非法 other 且 ImageFavoriteManager.init 单行降级不崩', () async {
      final localPath = p.join(App.dataPath, 'history.db');
      final remotePath = p.join(root.path, 'remote_history.db');
      _writeHistoryDb(localPath, imageFavorites: [
        (
          id: 'good_local',
          title: '正常本地图',
          ep: 1,
          page: 1,
          other: '{"source":"jm"}',
        ),
        (
          id: 'broken_local',
          title: '损坏本地图',
          ep: 1,
          page: 2,
          other: '{not-valid-json',
        ),
        (
          id: 'array_local',
          title: '数组非对象',
          ep: 1,
          page: 3,
          other: '[1,2,3]',
        ),
      ]);
      _writeHistoryDb(remotePath, imageFavorites: [
        (
          id: 'broken_remote',
          title: '远端坏字段',
          ep: 2,
          page: 5,
          other: '<<<corrupt>>>',
        ),
      ]);

      await DatabaseGateway.instance.isolateOp(localPath, (localDb) {
        final remoteDb = sqlite3.open(remotePath, mode: OpenMode.readOnly);
        try {
          mergeHistoryDatabase(localDb, remoteDb);
        } finally {
          remoteDb.dispose();
        }
      });

      // 验证远端损坏字段在合并写入时已被清洗为合法 '{}'
      final db = sqlite3.open(localPath, mode: OpenMode.readOnly);
      try {
        final rows = db.select(
          "SELECT other FROM image_favorites WHERE id = 'broken_remote';",
        );
        expect(rows, hasLength(1));
        expect(rows.first['other'], equals('{}'));
      } finally {
        db.dispose();
      }

      // 验证缓存初始化遇到本地遗留坏 JSON/非 Map 时不会崩溃
      await expectLater(ImageFavoriteManager.init(), completes);
      final all = ImageFavoriteManager.getAll();
      expect(all.map((e) => e.id).toSet(),
          containsAll({'good_local', 'broken_local', 'array_local', 'broken_remote'}));
      final good = all.firstWhere((e) => e.id == 'good_local');
      final broken = all.firstWhere((e) => e.id == 'broken_local');
      final arrayItem = all.firstWhere((e) => e.id == 'array_local');
      expect(good.otherInfo['source'], equals('jm'));
      expect(broken.otherInfo, isEmpty);
      expect(arrayItem.otherInfo, isEmpty);
    });
  });

  group('数据安全复审 #3：本地历史库不可用时不静默删除 history_temp.db', () {
    setUp(() {});

    tearDown(() async {});

    test('本地历史库路径被目录占用无法初始化时，tryUpdateDb 抛错且保留 history_temp.db', () async {
      // 用同名目录占用 history.db 路径，模拟本地历史库不可打开/初始化失败。
      final blockerDir = Directory(p.join(App.dataPath, 'history.db'))
        ..createSync(recursive: true);
      expect(blockerDir.existsSync(), isTrue);

      await HistoryManager().init(); // 将 _dbAvailable 置为 false

      final tempDbPath = p.join(App.dataPath, 'history_temp.db');
      _writeHistoryDb(tempDbPath, histories: [
        (target: 'backup_item', title: '备份历史', time: 1700000005000),
      ]);

      await expectLater(
        HistoryManager().tryUpdateDb(),
        throwsA(isA<StateError>()),
      );
      expect(File(tempDbPath).existsSync(), isTrue);
    });
  });

  group('数据安全复审 #4：下载取消回滚失败告警且不误删目录', () {
    late DownloadManager manager;

    setUp(() async {
      manager = DownloadManager();
      manager.restoreDownloadRecordForTest = null;
      manager.onCancelRollbackFailureForTest = null;
      await manager.init();
    });

    tearDown(() async {
      manager.restoreDownloadRecordForTest = null;
      manager.onCancelRollbackFailureForTest = null;
      manager.downloading.clear();
      manager.isDownloading = false;
    });

    test('入库后取消且回滚数据库抛错时：触发明确告警并保留磁盘目录避免幽灵记录', () async {
      const comicId = 'rollback_fail_1';
      final comicDir = Directory(p.join(manager.path!, 'comic_rf_1'))
        ..createSync(recursive: true);
      final pageFile = File(p.join(comicDir.path, '1.jpg'))
        ..writeAsBytesSync([1, 2, 3, 4]);

      final item = CustomDownloadedItem(
        1.0,
        const [0],
        null,
        comicId,
        '回滚失败测试漫画',
        'Author',
        const ['Tag'],
        'picacg',
        'PicACG',
        '',
        'comic-$comicId',
        null,
        const [],
      );
      final task = _RollbackFailTask(
        comicId,
        directoryName: 'comic_rf_1',
        item: item,
      );
      manager.downloading.clear();
      manager.downloading.add(task);

      final alerted = <String>[];
      manager.onCancelRollbackFailureForTest = (id, error) {
        alerted.add('$id:$error');
      };
      manager.restoreDownloadRecordForTest = (id, prev) async {
        throw StateError('模拟回滚写库失败');
      };

      // 用 DatabaseGateway 阻塞 _addToDb 的入库写操作，趁此时调用 cancel 触发提交边界取消。
      final blocker = Completer<void>();
      unawaited(DatabaseGateway.instance.runExclusive(() => blocker.future));

      final finishing = manager.finishHeadForTest();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      manager.cancel(comicId);
      blocker.complete();
      await finishing;

      expect(alerted, hasLength(1));
      expect(alerted.first, contains(comicId));
      expect(task.stops, equals(0), reason: '回滚失败时不应调用 stop() 删除磁盘目录');
      expect(task.pauses, greaterThanOrEqualTo(1));
      expect(pageFile.existsSync(), isTrue, reason: '磁盘文件必须保留以避免幽灵记录');
    });
  });
}
