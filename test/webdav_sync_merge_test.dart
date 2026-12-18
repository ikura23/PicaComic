import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show Appdata;
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:sqlite3/sqlite3.dart';

Database _createFavoriteDb() {
  final db = sqlite3.openInMemory();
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
  ensureFavoriteTombstoneTables(db);
  return db;
}

void _addFavoriteFolder(Database db, String folder, [int order = 0]) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS "$folder" (
      target TEXT,
      name TEXT,
      author TEXT,
      type INT,
      tags TEXT,
      cover_path TEXT,
      time TEXT,
      display_order INT,
      PRIMARY KEY (target, type)
    );
  ''');
  db.execute(
    'INSERT OR REPLACE INTO folder_order (folder_name, order_value) VALUES (?, ?);',
    [folder, order],
  );
}

void _insertFav(
  Database db,
  String folder, {
  required String target,
  required String name,
  int type = 0,
  required String time,
}) {
  _addFavoriteFolder(db, folder);
  db.execute('''
    INSERT OR REPLACE INTO "$folder"
      (target, name, author, type, tags, cover_path, time, display_order)
    VALUES (?, ?, 'author', ?, 'tag1', 'https://example.com/c.jpg', ?, 0);
  ''', [target, name, type, time]);
}

Database _createHistoryDb() {
  final db = sqlite3.openInMemory();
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
  ensureHistoryTombstoneTable(db);
  return db;
}

void main() {
  test('限流期间保存的进度保留到等待结束，正常时合并连续修改', () {
    final now = DateTime.utc(2026, 12, 16);
    final limit = SyncRateLimitBackoff();
    const debounce = Duration(seconds: 6);
    expect(limit.nextUploadDelay(now, debounce), debounce);
    limit.recordRateLimit(now);
    expect(limit.nextUploadDelay(now.add(const Duration(seconds: 7)), debounce),
        const Duration(seconds: 23));
    expect(limit.nextUploadDelay(now.add(const Duration(seconds: 29)), debounce),
        debounce);
    limit.recordSuccess();
    expect(limit.nextUploadDelay(now, debounce), debounce);
  });
  test('下载排序兼容缺失或异常的旧版设置', () {
    expect(Appdata.normalizeDownloadSort(''), '00');
    expect(Appdata.normalizeDownloadSort('2'), '20');
    expect(Appdata.normalizeDownloadSort('99'), '00');
    expect(Appdata.normalizeDownloadSort('x1'), '01');
    expect(Appdata.normalizeDownloadSort('31'), '31');
  });
  test('旧收藏更新页数与自动同步开关独立保存', () {
    final data = Appdata();
    data.implicitData[15] = '50';
    expect(data.favoriteUpdatePages, 50);
    data.setAutoSync(true);
    expect(data.favoriteUpdatePages, 50);
    data.implicitData[16] = '10';
    expect(data.autoSyncEnabled, isTrue);
    data.setAutoSync(false);
    expect(data.autoSyncEnabled, isFalse);
    expect(data.favoriteUpdatePages, 10);
  });
  test('同步版本排除无关文件，同秒上传和时钟回拨均递增', () {
    expect(backupVersion('42.picadata'), 42);
    for (final name in ['42.txt', '42.picadata.part', '01.picadata', '-1.picadata', 'picadata']) {
      expect(backupVersion(name), isNull);
    }
    expect(nextBackupVersion(42, 42, 42), 43);
    expect(nextBackupVersion(40, 42, 48), 49);
    expect(nextBackupVersion(99, 42, null), 99);
  });
  group('WebDAV 增量合并同步测试', () {
    test('双端离线各新增收藏，合并后双方均保留且不覆盖', () {
      final local = _createFavoriteDb();
      final remote = _createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      _insertFav(local, '默认',
          target: 'comic_a', name: 'A', time: '2026-12-01 10:00:00');
      _insertFav(remote, '默认',
          target: 'comic_b', name: 'B', time: '2026-12-01 11:00:00');
      _insertFav(remote, '韩漫',
          target: 'comic_c', name: 'C', time: '2026-12-01 12:00:00');

      final stats = mergeLocalFavoritesDatabase(local, remote);
      expect(stats.added, 2);

      final defaultTargets = local
          .select('SELECT target FROM "默认";')
          .map((r) => r['target'])
          .toSet();
      final krTargets = local
          .select('SELECT target FROM "韩漫";')
          .map((r) => r['target'])
          .toSet();
      expect(defaultTargets, {'comic_a', 'comic_b'});
      expect(krTargets, {'comic_c'});
    });

    test('A 端删除收藏写入墓碑后，B 端旧备份同步不会让已删收藏复活', () {
      final local = _createFavoriteDb();
      final remote = _createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      // 本地已于 12:00 删除 comic_old
      _addFavoriteFolder(local, '默认');
      final delTs = DateTime.parse('2026-12-01T12:00:00').millisecondsSinceEpoch;
      local.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'comic_old', '0', delTs],
      );

      // 远端旧备份里仍有 10:00 收藏的 comic_old，以及 13:00 重新收藏的 comic_readded
      _insertFav(remote, '默认',
          target: 'comic_old', name: 'Old', time: '2026-12-01 10:00:00');
      _insertFav(remote, '默认',
          target: 'comic_readded', name: 'Readded', time: '2026-12-01 13:00:00');
      local.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'comic_readded', '0', delTs],
      );

      mergeLocalFavoritesDatabase(local, remote);
      final targets = local
          .select('SELECT target FROM "默认";')
          .map((r) => r['target'])
          .toSet();
      expect(targets.contains('comic_old'), isFalse);
      expect(targets.contains('comic_readded'), isTrue);
    });

    test('已删文件夹墓碑生效，不复活旧端已删除的空壳文件夹', () {
      final local = _createFavoriteDb();
      final remote = _createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      final delTs = DateTime.parse('2026-12-02T10:00:00').millisecondsSinceEpoch;
      local.execute(
        'INSERT INTO folder_tombstones (folder, deleted_at) VALUES (?, ?);',
        ['废弃夹', delTs],
      );
      _insertFav(remote, '废弃夹',
          target: 'c1', name: 'C1', time: '2026-12-01 10:00:00');

      mergeLocalFavoritesDatabase(local, remote);
      final tables = local
          .select("SELECT name FROM sqlite_master WHERE type='table';")
          .map((r) => r['name'])
          .toSet();
      expect(tables.contains('废弃夹'), isFalse);
    });

    test('双端阅读同本漫画不同章节时，合并 readEpisode 为并集且取较新进度', () {
      final local = _createHistoryDb();
      final remote = _createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      local.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('jm_100', '测试漫', '', 'c', 1000, 1, 2, 10, '1,2', 20);
      ''');
      remote.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('jm_100', '测试漫', '', 'c', 2000, 1, 5, 18, '3,5', 25);
      ''');

      final stats = mergeHistoryDatabase(local, remote);
      expect(stats.updated, 1);

      final row =
          local.select("SELECT * FROM history WHERE target = 'jm_100';").first;
      expect(row['readEpisode'], '1,2,3,5');
      expect(row['ep'], 5);
      expect(row['page'], 18);
      expect(row['time'], 2000);
    });

    test('历史记录删除墓碑生效，远端旧记录不会复活已删历史', () {
      final local = _createHistoryDb();
      final remote = _createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      local.execute(
        "INSERT INTO history_tombstones (target, deleted_at) VALUES ('jm_del', 5000);",
      );
      remote.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('jm_del', '已删漫', '', 'c', 3000, 1, 1, 5, '1', 10);
      ''');

      mergeHistoryDatabase(local, remote);
      final rows = local.select("SELECT * FROM history WHERE target = 'jm_del';");
      expect(rows, isEmpty);
    });

    test('空库防误覆盖保护、旧备份清理与 429 指数退避策略', () {
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 0,
          localHistoryCount: 0,
          lastSyncedFavoriteCount: 50,
          lastSyncedHistoryCount: 30,
          tombstoneCount: 0,
        ),
        isTrue,
      );
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 0,
          localHistoryCount: 0,
          lastSyncedFavoriteCount: 50,
          lastSyncedHistoryCount: 30,
          tombstoneCount: 10,
        ),
        isFalse,
      );

      final expired = selectExpiredBackupsToRemove([
        '1700000100.picadata',
        '1700000200.picadata',
        '1700000300.picadata',
        '1700000400.picadata',
        '1700000500.picadata',
        '1700000600.picadata',
        '1700000700.picadata',
        'readme.txt',
      ], keepCount: 5);
      expect(expired, ['1700000200.picadata', '1700000100.picadata']);

      final backoff = SyncRateLimitBackoff(
        baseCooldownSeconds: 30,
        maxCooldownSeconds: 300,
      );
      final t0 = DateTime(2026, 12, 13, 20, 0, 0);
      expect(backoff.isCoolingDown(t0), isFalse);
      expect(backoff.recordRateLimit(t0), const Duration(seconds: 30));
      expect(backoff.isCoolingDown(t0.add(const Duration(seconds: 15))), isTrue);
      expect(backoff.recordRateLimit(t0), const Duration(seconds: 60));
      backoff.recordSuccess();
      expect(backoff.isCoolingDown(t0), isFalse);
    });
  });
}
