import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/slim_fixtures_sync_db.dart' as sync_fixture;

void _createImageTables(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS image_favorites (
      id TEXT,
      title TEXT NOT NULL,
      cover TEXT NOT NULL,
      ep INTEGER NOT NULL,
      page INTEGER NOT NULL,
      other TEXT NOT NULL,
      PRIMARY KEY (id, ep, page)
    );
  ''');
  ensureImageFavoriteTombstoneTable(db);
}

void _insertImageFavorite(Database db, String id) {
  db.execute('''
    INSERT OR REPLACE INTO image_favorites (id, title, cover, ep, page, other)
    VALUES (?, ?, 'cover', 1, 1, '{}');
  ''', [id, 'title-$id']);
}

void main() {
  group('时间戳解析归一化', () {
    test('parseFavoriteTimeMillis 兼容秒/毫秒整数、小数与日期字符串', () {
      expect(parseFavoriteTimeMillis(null), 0);
      expect(parseFavoriteTimeMillis(''), 0);
      expect(parseFavoriteTimeMillis('   '), 0);
      expect(parseFavoriteTimeMillis('not-a-time'), 0);
      expect(parseFavoriteTimeMillis(0), 0);
      expect(parseFavoriteTimeMillis('0'), 0);
      expect(parseFavoriteTimeMillis('-0.5'), 0);

      expect(parseFavoriteTimeMillis(1700000000), 1700000000000);
      expect(parseFavoriteTimeMillis(100000000000), 100000000000);
      expect(parseFavoriteTimeMillis(1700000000123), 1700000000123);
      expect(parseFavoriteTimeMillis(1700000000.5), 1700000000500);
      expect(parseFavoriteTimeMillis(1700000000123.4), 1700000000123);
      expect(parseFavoriteTimeMillis('-1'), -1000);
      expect(parseFavoriteTimeMillis('0.5'), 500);

      expect(parseFavoriteTimeMillis('1700000000'), 1700000000000);
      expect(parseFavoriteTimeMillis('1700000000123'), 1700000000123);
      expect(parseFavoriteTimeMillis('1700000000.5'), 1700000000500);
      expect(parseFavoriteTimeMillis('1700000000123.4'), 1700000000123);

      final expected = DateTime(2026, 12, 14, 12, 0, 0, 500)
          .millisecondsSinceEpoch;
      expect(parseFavoriteTimeMillis('2026-12-14 12:00:00.500'), expected);
      expect(parseFavoriteTimeMillis('2026-12-14T12:00:00.500'), expected);
      expect(parseFavoriteTimeMillis('2026-12-14 12:00:00.5'), expected);
    });
  });

  group('墓碑合并复用与事务边界', () {
    test('远端条目与文件夹墓碑生效并写回本地，较新删除优先', () {
      final local = sync_fixture.createFavoriteDb();
      final remote = sync_fixture.createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      final delTs = DateTime(2026, 12, 1, 12).millisecondsSinceEpoch;
      sync_fixture.insertFav(local, '默认',
          target: 'from_remote_tomb',
          name: 'Old',
          time: '2026-12-01 10:00:00');
      sync_fixture.insertFav(local, '删夹',
          target: 'folder_item',
          name: 'Item',
          time: '2026-12-01 10:00:00');
      remote.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'from_remote_tomb', '0', delTs],
      );
      remote.execute(
        'INSERT INTO folder_tombstones (folder, deleted_at) VALUES (?, ?);',
        ['删夹', delTs],
      );

      final stats = mergeLocalFavoritesDatabase(local, remote);
      expect(stats.deleted, 2);
      expect(local.select('SELECT target FROM "默认";'), isEmpty);
      final tables = local
          .select("SELECT name FROM sqlite_master WHERE type='table';")
          .map((row) => row['name'])
          .toSet();
      expect(tables.contains('删夹'), isFalse);
      expect(
        local.select(
          "SELECT deleted_at FROM favorite_tombstones WHERE target='from_remote_tomb';",
        ).single['deleted_at'],
        delTs,
      );
      expect(
        local.select(
          "SELECT deleted_at FROM folder_tombstones WHERE folder='删夹';",
        ).single['deleted_at'],
        delTs,
      );
    });

    test('远端超前墙钟墓碑钳位后写回，避免永久压制本机', () {
      final local = sync_fixture.createFavoriteDb();
      final remote = sync_fixture.createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      final farFuture = DateTime.now()
          .add(const Duration(days: 30))
          .millisecondsSinceEpoch;
      sync_fixture.insertFav(local, '默认',
          target: 'future_del',
          name: 'Future',
          time: '2000-01-01 00:00:00');
      local.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'future_del', '0', 1000],
      );
      remote.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'future_del', '0', farFuture],
      );

      mergeLocalFavoritesDatabase(local, remote);
      expect(local.select('SELECT target FROM "默认";'), isEmpty);
      final stored = local.select(
        "SELECT deleted_at FROM favorite_tombstones WHERE target='future_del';",
      ).single['deleted_at'] as int;
      final nowLimit = DateTime.now().millisecondsSinceEpoch + 300000;
      expect(stored, greaterThan(1000));
      expect(stored, lessThan(farFuture));
      expect(stored, lessThanOrEqualTo(nowLimit + 1000));
    });

    test('历史墓碑双端取较新值并删除旧记录', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      local.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('book', '书', '', 'c', 1000, 1, 1, 1, '1', 10);
      ''');
      local.execute(
        'INSERT INTO history_tombstones (target, deleted_at) VALUES (?, ?);',
        ['book', 3000],
      );
      remote.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('book', '书', '', 'c', 2000, 1, 2, 2, '2', 10);
      ''');
      remote.execute(
        'INSERT INTO history_tombstones (target, deleted_at) VALUES (?, ?);',
        ['book', 5000],
      );

      final stats = mergeHistoryDatabase(local, remote);
      expect(stats.deleted, 1);
      expect(local.select('SELECT target FROM history;'), isEmpty);
      expect(
        local.select(
          "SELECT deleted_at FROM history_tombstones WHERE target='book';",
        ).single['deleted_at'],
        5000,
      );
    });

    test('历史合并中途异常整体回滚，不残留新记录与远端墓碑', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      local.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('keep', '保留', '', 'c', 100, 1, 1, 1, '1', 10);
      ''');
      remote.execute('''
        INSERT INTO history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        VALUES ('ok', '正常', '', 'c', 200, 1, 1, 1, '1', 10),
               ('boom', '失败', '', 'c', 200, 1, 1, 1, '1', 10);
      ''');
      remote.execute(
        'INSERT INTO history_tombstones (target, deleted_at) VALUES (?, ?);',
        ['rollback_tomb', 5000],
      );
      local.execute('''
        CREATE TRIGGER abort_history_insert BEFORE INSERT ON history
        WHEN NEW.target = 'boom'
        BEGIN
          SELECT RAISE(ABORT, 'simulated history merge failure');
        END;
      ''');

      expect(() => mergeHistoryDatabase(local, remote), throwsA(anything));
      expect(
        local
            .select('SELECT target FROM history;')
            .map((row) => row['target'])
            .toSet(),
        {'keep'},
      );
      expect(
        local.select(
          "SELECT * FROM history_tombstones WHERE target='rollback_tomb';",
        ),
        isEmpty,
      );
    });

    test('图片收藏远端墓碑防复活并保留新增，事务失败整体回滚', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createImageTables(local);
      _createImageTables(remote);

      _insertImageFavorite(local, 'img_del');
      _insertImageFavorite(local, 'img_keep');
      _insertImageFavorite(remote, 'img_new');
      remote.execute(
        'INSERT INTO image_favorite_tombstones (id, ep, page, deleted_at) VALUES (?, ?, ?, ?);',
        ['img_del', 1, 1, 5000],
      );

      final stats = mergeHistoryDatabase(local, remote);
      expect(stats.added, 1);
      expect(stats.deleted, 1);
      expect(
        local
            .select('SELECT id FROM image_favorites;')
            .map((row) => row['id'])
            .toSet(),
        {'img_keep', 'img_new'},
      );
      expect(
        local.select(
          "SELECT deleted_at FROM image_favorite_tombstones WHERE id='img_del';",
        ).single['deleted_at'],
        5000,
      );

      // 第二阶段单独验证 image_favorites 自身事务：新表/墓碑写入随失败整体回滚。
      final local2 = sync_fixture.createHistoryDb();
      final remote2 = sync_fixture.createHistoryDb();
      addTearDown(() {
        local2.dispose();
        remote2.dispose();
      });
      _createImageTables(local2);
      _createImageTables(remote2);
      _insertImageFavorite(local2, 'local_row');
      _insertImageFavorite(remote2, 'ok_row');
      _insertImageFavorite(remote2, 'boom_row');
      remote2.execute(
        'INSERT INTO image_favorite_tombstones (id, ep, page, deleted_at) VALUES (?, ?, ?, ?);',
        ['rollback_img', 2, 3, 6000],
      );
      local2.execute('''
        CREATE TRIGGER abort_image_insert BEFORE INSERT ON image_favorites
        WHEN NEW.id = 'boom_row'
        BEGIN
          SELECT RAISE(ABORT, 'simulated image merge failure');
        END;
      ''');

      expect(
        () => mergeHistoryDatabase(local2, remote2),
        throwsA(anything),
      );
      expect(
        local2
            .select('SELECT id FROM image_favorites;')
            .map((row) => row['id'])
            .toSet(),
        {'local_row'},
      );
      expect(
        local2.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='rollback_img';",
        ),
        isEmpty,
      );
    });
  });

  group('限流识别与下载执行边界', () {
    test('isRateLimitError 覆盖文本与 Dio 429 响应', () {
      expect(isRateLimitError(Exception('HTTP 429 too many requests')), isTrue);
      expect(isRateLimitError(Exception('Too Many Requests')), isTrue);
      expect(isRateLimitError(Exception('rate limit exceeded')), isTrue);
      expect(isRateLimitError(Exception('connection reset')), isFalse);

      final options = RequestOptions(path: '/dav');
      final dio429 = DioException(
        requestOptions: options,
        response: Response(requestOptions: options, statusCode: 429),
      );
      final dio500 = DioException(
        requestOptions: options,
        response: Response(requestOptions: options, statusCode: 500),
      );
      expect(isRateLimitError(dio429), isTrue);
      expect(isRateLimitError(dio500), isFalse);
    });

    test('预合并导入失败时清理异常不覆盖失败，且不降级旧备份', () async {
      final cleanup = <String>[];
      final attempted = <String>[];
      final result = await executeWebDavPreUploadMerge(
        remoteFileNames: ['9.picadata', '8.picadata'],
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          attempted.add(candidate.name);
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          expect(candidate.name, '9.picadata');
          expect(checkTimestamp, isTrue);
          return false;
        },
        cleanupTemp: (path) async {
          cleanup.add(path);
          throw Exception('cleanup failed');
        },
      );

      expect(attempted, ['9.picadata']);
      expect(cleanup, ['temp/9.picadata']);
      expect(result.success, isFalse);
      expect(result.importedName, isNull);
      expect(result.error, contains('9.picadata'));
    });

    test('预合并在配置切换后、分配临时文件前直接丢弃', () async {
      var allocated = false;
      var cleaned = false;
      final result = await executeWebDavPreUploadMerge(
        remoteFileNames: ['9.picadata'],
        allocateTempPath: (candidate) async {
          allocated = true;
          return 'temp/${candidate.name}';
        },
        downloadCandidate: (candidate, path) async {},
        importCandidate: (path, candidate, checkTimestamp) async => true,
        cleanupTemp: (path) async => cleaned = true,
        isStillCurrent: () => false,
      );

      expect(allocated, isFalse);
      expect(cleaned, isFalse);
      expect(result.success, isFalse);
      expect(result.discarded, isTrue);
    });

    test('下载导入成功但清理异常仍保留成功结果', () async {
      final plan = planWebDavDownload(
        remoteFileNames: ['5.picadata'],
        localVersion: 4,
        isManual: false,
      );
      final cleanup = <String>[];
      final result = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {},
        importCandidate: (path, candidate, checkTimestamp) async {
          expect(candidate.name, '5.picadata');
          expect(checkTimestamp, isTrue);
          return const WebDavImportOutcome(success: true);
        },
        cleanupTemp: (path) async {
          cleanup.add(path);
          throw Exception('cleanup failed');
        },
      );

      expect(cleanup, ['temp/5.picadata']);
      expect(result.success, isTrue);
      expect(result.imported, isTrue);
      expect(result.candidateName, '5.picadata');
    });

    test('下载在配置切换后、分配临时文件前直接丢弃', () async {
      final plan = planWebDavDownload(
        remoteFileNames: ['5.picadata'],
        localVersion: 4,
        isManual: false,
      );
      var allocated = false;
      var cleaned = false;
      final result = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async {
          allocated = true;
          return 'temp/${candidate.name}';
        },
        downloadCandidate: (candidate, path) async {},
        importCandidate: (path, candidate, checkTimestamp) async =>
            const WebDavImportOutcome(success: true),
        cleanupTemp: (path) async => cleaned = true,
        isStillCurrent: () => false,
      );

      expect(allocated, isFalse);
      expect(cleaned, isFalse);
      expect(result.success, isFalse);
      expect(result.discarded, isTrue);
      expect(result.candidateName, '5.picadata');
    });
  });
}
