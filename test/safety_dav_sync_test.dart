import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:sqlite3/sqlite3.dart';

Database _favoriteDb() {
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

void _addFolder(Database db, String folder, [int order = 0]) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS ${quoteSqlIdent(folder)} (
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

void _putFavorite(
  Database db,
  String folder, {
  required String target,
  required String name,
  String time = '2026-12-16 10:00:00',
}) {
  _addFolder(db, folder);
  db.execute('''
    INSERT OR REPLACE INTO ${quoteSqlIdent(folder)}
      (target, name, author, type, tags, cover_path, time, display_order)
    VALUES (?, ?, 'author', 0, 'tag', 'https://example.invalid/c.jpg', ?, 0);
  ''', [target, name, time]);
}

Set<String> _favoriteTargets(Database db, String folder) {
  final tables = db
      .select("SELECT name FROM sqlite_master WHERE type='table';")
      .map((row) => row['name'] as String)
      .toSet();
  if (!tables.contains(folder)) return <String>{};
  return db
      .select('SELECT target FROM ${quoteSqlIdent(folder)};')
      .map((row) => row['target'] as String)
      .toSet();
}

Database _historyDb({bool withScrollOffset = true}) {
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
      max_page INT,
      tags TEXT${withScrollOffset ? ', scroll_offset REAL DEFAULT 0' : ''}
    );
  ''');
  ensureHistoryTombstoneTable(db);
  ensureImageFavoriteTombstoneTable(db);
  return db;
}

void _putHistory(
  Database db, {
  required String target,
  required int time,
  required String episodes,
  int ep = 1,
  int page = 1,
  String tags = '',
  double scrollOffset = 0,
  bool hasScrollOffset = true,
}) {
  final columns = hasScrollOffset
      ? '(target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page, tags, scroll_offset)'
      : '(target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page, tags)';
  final placeholders = hasScrollOffset
      ? '(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)'
      : '(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';
  final values = <Object?>[
    target,
    'title-$target',
    '',
    'cover',
    time,
    1,
    ep,
    page,
    episodes,
    100,
    tags,
    if (hasScrollOffset) scrollOffset,
  ];
  db.execute('INSERT OR REPLACE INTO history $columns VALUES $placeholders;',
      values);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebDAV 双设备合并一致性与失败回滚', () {
    test('双端离线增删合并双向收敛，删除墓碑不复活且新收藏不丢', () {
      final a = _favoriteDb();
      final b = _favoriteDb();
      addTearDown(() {
        a.dispose();
        b.dispose();
      });

      _putFavorite(a, '默认', target: 'shared', name: 'old');
      _putFavorite(b, '默认', target: 'shared', name: 'old');
      // A 删除 shared 并新增 a_only；B 新增 b_only 并保留旧 shared。
      final deletedAt =
          DateTime.parse('2026-12-16T11:00:00').millisecondsSinceEpoch;
      a.execute('DELETE FROM "默认" WHERE target = ?;', ['shared']);
      a.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'shared', '0', deletedAt],
      );
      _putFavorite(a, '默认',
          target: 'a_only', name: 'A', time: '2026-12-16 11:10:00');

      _putFavorite(b, '默认',
          target: 'b_only', name: 'B', time: '2026-12-16 11:20:00');

      mergeLocalFavoritesDatabase(a, b);
      mergeLocalFavoritesDatabase(b, a);
      // 重复合并应幂等，不能因为写入墓碑而误删新条目。
      mergeLocalFavoritesDatabase(a, b);
      mergeLocalFavoritesDatabase(b, a);

      for (final db in [a, b]) {
        expect(_favoriteTargets(db, '默认'), {'a_only', 'b_only'});
        final tomb = db.select(
          "SELECT deleted_at FROM favorite_tombstones WHERE folder='默认' AND target='shared';",
        );
        expect(tomb, hasLength(1));
      }
    });

    test('合并事务中途失败会整体回滚，不留下半合并收藏与墓碑', () {
      final local = _favoriteDb();
      final remote = _favoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _putFavorite(local, '默认', target: 'keep', name: 'keep');
      _addFolder(local, '默认');
      local.execute('''
        CREATE TRIGGER abort_remote_insert BEFORE INSERT ON "默认"
        WHEN NEW.target = 'boom'
        BEGIN
          SELECT RAISE(ABORT, 'simulated merge failure');
        END;
      ''');
      _putFavorite(remote, '默认', target: 'ok', name: 'ok');
      _putFavorite(remote, '默认', target: 'boom', name: 'boom');
      remote.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'old', '0', DateTime.now().millisecondsSinceEpoch],
      );

      expect(() => mergeLocalFavoritesDatabase(local, remote), throwsA(anything));
      expect(_favoriteTargets(local, '默认'), {'keep'});
      expect(
        local.select("SELECT * FROM favorite_tombstones WHERE target='old';"),
        isEmpty,
      );
    });

    test('历史合并保留双端已读章节并集，较新阅读位置含滚动偏移一起同步', () {
      final local = _historyDb();
      final remote = _historyDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _putHistory(local,
          target: 'book',
          time: 1000,
          episodes: '1,2',
          ep: 2,
          page: 5,
          tags: 'a',
          scrollOffset: 12.5);
      _putHistory(remote,
          target: 'book',
          time: 2000,
          episodes: '2,3',
          ep: 4,
          page: 7,
          tags: 'b',
          scrollOffset: 88.25);

      mergeHistoryDatabase(local, remote);
      final row = local.select("SELECT * FROM history WHERE target='book';").single;
      expect(row['readEpisode'], '1,2,3');
      expect(row['ep'], 4);
      expect(row['page'], 7);
      expect(row['time'], 2000);
      expect(row['scroll_offset'], closeTo(88.25, 0.0001));
      expect(row['tags'].toString(), contains('a'));
      expect(row['tags'].toString(), contains('b'));
    });

    test('旧历史库无 tags/scroll_offset 列时合并保持兼容', () {
      final local = sqlite3.openInMemory();
      final remote = _historyDb(withScrollOffset: false);
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      local.execute('''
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
      ensureHistoryTombstoneTable(local);
      _putHistory(remote,
          target: 'legacy',
          time: 1000,
          episodes: '1',
          hasScrollOffset: false);
      // 给远端 history 临时移除 tags 列，模拟更老备份结构。
      remote.execute('ALTER TABLE history DROP COLUMN tags;');

      mergeHistoryDatabase(local, remote);
      final row =
          local.select("SELECT * FROM history WHERE target='legacy';").single;
      expect(row['ep'], 1);
      expect(row['readEpisode'], '1');
    });
  });

  group('WebDAV 版本、时钟偏差与空库防误覆盖', () {
    test('远端未来版本不会覆盖已有备份，新版本严格大于双方', () {
      const now = 1800000000;
      const futureRemote = 999999999999;
      final next = nextBackupVersion(now, 1700000000, futureRemote);
      expect(next, futureRemote + 1);
      expect(next, greaterThan(futureRemote));
      expect(nextBackupVersion(now, now, now), now + 1);
      expect(nextBackupVersion(now, now + 1000, null), now + 1001);
    });

    test('时钟偏差钳位保留正常新增，同时不会永久压制未来设备', () {
      const now = 2000000;
      expect(clampSyncTimestamp(now + 600000, now), now + 300000);
      expect(clampSyncTimestamp(now - 5000, now), now - 5000);
      expect(clampSyncTimestamp(0, now), 0);
    });

    test('本地版本高于远端时仍需先合并，避免时钟/恢复偏差覆盖远端数据', () {
      expect(
        webDavNeedsPreUploadMerge(localVersion: 100, maxRemoteVersion: 90),
        isTrue,
      );
      expect(
        webDavNeedsPreUploadMerge(localVersion: 100, maxRemoteVersion: 110),
        isTrue,
      );
      expect(
        webDavNeedsPreUploadMerge(localVersion: 100, maxRemoteVersion: 100),
        isFalse,
      );
      expect(
        webDavNeedsPreUploadMerge(localVersion: 0, maxRemoteVersion: null),
        isFalse,
      );
    });

    test('部分数据突然清空且无对应墓碑时阻止自动覆盖远端', () {
      // 仅收藏异常归零、历史仍在，且收藏无删除墓碑：必须拦截。
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 0,
          localHistoryCount: 12,
          lastSyncedFavoriteCount: 30,
          lastSyncedHistoryCount: 12,
          tombstoneCount: 0,
          favoriteTombstoneCount: 0,
          historyTombstoneCount: 0,
        ),
        isTrue,
      );
      // 用户确实主动删光收藏（有墓碑）时允许同步删除。
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 0,
          localHistoryCount: 12,
          lastSyncedFavoriteCount: 30,
          lastSyncedHistoryCount: 12,
          tombstoneCount: 30,
          favoriteTombstoneCount: 30,
          historyTombstoneCount: 0,
        ),
        isFalse,
      );
      // 仅历史异常归零且无历史墓碑：同样拦截。
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 8,
          localHistoryCount: 0,
          lastSyncedFavoriteCount: 8,
          lastSyncedHistoryCount: 20,
          tombstoneCount: 0,
          favoriteTombstoneCount: 0,
          historyTombstoneCount: 0,
        ),
        isTrue,
      );
      // 手动强制上传仍允许，正常非空不拦截。
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 0,
          localHistoryCount: 0,
          lastSyncedFavoriteCount: 0,
          lastSyncedHistoryCount: 0,
          tombstoneCount: 0,
          isManualForce: true,
        ),
        isFalse,
      );
      expect(
        shouldBlockEmptyUpload(
          localFavoriteCount: 1,
          localHistoryCount: 0,
          lastSyncedFavoriteCount: 1,
          lastSyncedHistoryCount: 20,
          tombstoneCount: 0,
          favoriteTombstoneCount: 0,
          historyTombstoneCount: 0,
        ),
        isTrue,
      );
    });
  });

  group('WebDAV 备份选择、冲突与中断恢复', () {
    test('仅选择合法版本备份并降序，忽略中断临时文件，保留旧 picadata 兜底', () {
      final candidates = webDavBackupCandidates([
        '10.picadata',
        '12.picadata',
        '../99.picadata',
        '12.picadata.part',
        '11.picadata.tmp',
        'picadata',
        '3.picadata',
        '10.picadata',
      ]);
      expect(candidates.map((c) => c.name).toList(),
          ['12.picadata', '10.picadata', '3.picadata', 'picadata']);
      expect(candidates.map((c) => c.version).toList(), [12, 10, 3, null]);
    });

    test('备份候选仅按版本降序且最新版失败不自动回退旧备份，仅显式选择可恢复旧版', () {
      final remoteNames = [
        '4.picadata',
        '3.picadata',
        '2.picadata',
        '1.picadata',
        '5.picadata',
      ];
      final candidates = webDavBackupCandidates(remoteNames);
      expect(candidates.first.name, '5.picadata');
      expect(candidates.map((c) => c.name).toList(), [
        '5.picadata',
        '4.picadata',
        '3.picadata',
        '2.picadata',
        '1.picadata',
      ]);
      // 5.picadata 即使损坏也只尝试最新一份，不自动跳过 5 去导入 4。
      final autoPlan = planWebDavDownload(
        remoteFileNames: remoteNames,
        localVersion: 4,
        isManual: false,
      );
      expect(autoPlan.action, WebDavDownloadPlanAction.download);
      expect(autoPlan.candidate!.name, '5.picadata');
      expect(autoPlan.checkTimestamp, isTrue);

      // 只有用户显式选中旧文件名时才定向恢复旧备份，且不做时间戳拦截。
      final explicitOld = planWebDavDownload(
        remoteFileNames: remoteNames,
        localVersion: 5,
        isManual: true,
        selectedBackupName: '4.picadata',
      );
      expect(explicitOld.action, WebDavDownloadPlanAction.download);
      expect(explicitOld.candidate!.version, 4);
      expect(explicitOld.explicitSelection, isTrue);
      expect(explicitOld.checkTimestamp, isFalse);

      // 清理只删超出保留数的最旧合法备份，不碰临时/无关文件。
      final expired = selectExpiredBackupsToRemove(
        [...remoteNames, '5.picadata.part', 'readme.txt'],
        keepCount: 5,
      );
      expect(expired, isEmpty);
      final expiredSix = selectExpiredBackupsToRemove(
        [...remoteNames, '6.picadata', '6.picadata.part'],
        keepCount: 5,
      );
      expect(expiredSix, ['1.picadata']);
    });

    test('导出期间远端出现更高版本时识别冲突，不覆盖新备份', () {
      expect(hasNewerRemoteBackup(['10.picadata', '11.picadata'], 10), isTrue);
      expect(hasNewerRemoteBackup(['10.picadata', '10.picadata'], 10), isFalse);
      expect(hasNewerRemoteBackup(['10.picadata', 'tmp.part'], 10), isFalse);
      expect(hasNewerRemoteBackup(['0.picadata'], null), isTrue);
      expect(hasNewerRemoteBackup(['picadata'], null), isFalse);
    });
  });
}
