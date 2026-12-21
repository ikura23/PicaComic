import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/slim_fixtures_sync_db.dart' as sync_fixture;

void _createLegacyImageTables(Database db) {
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

void _insertLegacyImageFavorite(Database db, String id) {
  db.execute('''
    INSERT OR REPLACE INTO image_favorites (id, title, cover, ep, page, other)
    VALUES (?, ?, 'cover', 1, 1, '{}');
  ''', [id, 'title-$id']);
}

void _insertTimedImageFavorite(
  Database db,
  String id,
  int addedAt, {
  int ep = 1,
  int page = 1,
}) {
  db.execute('''
    INSERT OR REPLACE INTO image_favorites
      (id, title, cover, ep, page, other, added_at)
    VALUES (?, ?, 'cover', ?, ?, '{}', ?);
  ''', [id, 'title-$id', ep, page, addedAt]);
}

void _insertImageTombstone(
  Database db,
  String id,
  int deletedAt, {
  int ep = 1,
  int page = 1,
}) {
  db.execute('''
    INSERT OR REPLACE INTO image_favorite_tombstones
      (id, ep, page, deleted_at)
    VALUES (?, ?, ?, ?);
  ''', [id, ep, page, deletedAt]);
}

Set<String> _imageIds(Database db) {
  return db
      .select('SELECT id FROM image_favorites;')
      .map((row) => row['id'].toString())
      .toSet();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('图片收藏重收藏与旧墓碑', () {
    test('旧库无 added_at 列可无损迁移，远端旧墓碑仍正常删除旧数据', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      _insertLegacyImageFavorite(local, 'old_deleted');
      _insertLegacyImageFavorite(local, 'old_keep');
      _insertLegacyImageFavorite(remote, 'remote_new');
      _insertImageTombstone(remote, 'old_deleted', now - 60000);

      final stats = mergeHistoryDatabase(local, remote);
      expect(stats.deleted, 1);
      expect(stats.added, 1);
      expect(_imageIds(local), {'old_keep', 'remote_new'});
      final columns = local
          .select('PRAGMA table_info(image_favorites);')
          .map((row) => row['name'].toString())
          .toSet();
      expect(columns.contains('added_at'), isTrue);
      expect(
        local
            .select("SELECT added_at FROM image_favorites WHERE id='old_keep';")
            .single['added_at'],
        0,
      );
    });

    test('正常删除保留合法远端删除，旧条目反复同步不复活', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      _insertLegacyImageFavorite(remote, 'normal_delete');
      _insertImageTombstone(local, 'normal_delete', now);

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local).contains('normal_delete'), isFalse);
      expect(
        local
            .select(
                "SELECT * FROM image_favorite_tombstones WHERE id='normal_delete';")
            .length,
        1,
      );

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local).contains('normal_delete'), isFalse);
    });

    test('删除后重收藏再次同步不被远端旧墓碑删除，且反复同步保持', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      final oldDeleteAt = now - 120000;
      _insertImageTombstone(local, 'readd', oldDeleteAt);
      _insertImageTombstone(remote, 'readd', oldDeleteAt);

      final addedAt = prepareImageFavoriteReaddTimestamp(
        local,
        'readd',
        1,
        1,
        now,
      );
      expect(addedAt, greaterThanOrEqualTo(now));
      expect(
        local.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='readd';",
        ),
        isEmpty,
      );
      ensureImageFavoriteTable(local);
      _insertTimedImageFavorite(local, 'readd', addedAt);

      for (var i = 0; i < 3; i++) {
        mergeHistoryDatabase(local, remote);
        expect(_imageIds(local), contains('readd'));
        expect(
          local.select(
            "SELECT * FROM image_favorite_tombstones WHERE id='readd';",
          ),
          isEmpty,
        );
      }
    });

    test('旧无时间重收藏残留本机墓碑时保留并按远端旧墓碑收敛', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      final oldDeleteAt = now - 90000;

      // 模拟旧版本：本机先删除再直接插入重收藏，未清理墓碑也未记录时间。
      _insertImageTombstone(local, 'legacy_readd', oldDeleteAt);
      _insertLegacyImageFavorite(local, 'legacy_readd');
      // 远端仍留着上一次同步过去的同一旧墓碑。
      _insertImageTombstone(remote, 'legacy_readd', oldDeleteAt);

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local), contains('legacy_readd'));
      expect(
        local.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='legacy_readd';",
        ),
        isEmpty,
      );
      final addedAt = local
          .select(
            "SELECT added_at FROM image_favorites WHERE id='legacy_readd';",
          )
          .single['added_at'] as int;
      expect(addedAt, greaterThan(0));

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local), contains('legacy_readd'));
    });

    test('远端重收藏时间晚于本机墓碑时恢复收藏并清除本机墓碑', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      _insertImageTombstone(local, 'remote_readd', now - 60000);
      ensureImageFavoriteTable(remote);
      _insertTimedImageFavorite(remote, 'remote_readd', now);

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local), contains('remote_readd'));
      expect(
        local.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='remote_readd';",
        ),
        isEmpty,
      );
      final stored = local
          .select("SELECT added_at FROM image_favorites WHERE id='remote_readd';")
          .single['added_at'] as int;
      expect(stored, now);

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local), contains('remote_readd'));
    });

    test('超前墙钟墓碑钳位后仍可直接删除旧数据，不永久保留远未来值', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      final farFuture = now + const Duration(days: 30).inMilliseconds;
      _insertLegacyImageFavorite(local, 'future_tomb');
      _insertImageTombstone(remote, 'future_tomb', farFuture);

      final stats = mergeHistoryDatabase(local, remote);
      expect(stats.deleted, 1);
      expect(_imageIds(local), isEmpty);
      final stored = local
          .select(
            "SELECT deleted_at FROM image_favorite_tombstones "
            "WHERE id='future_tomb';",
          )
          .single['deleted_at'] as int;
      expect(stored, lessThan(farFuture));
      expect(
        stored,
        lessThanOrEqualTo(
          DateTime.now().millisecondsSinceEpoch + 300000 + 1000,
        ),
      );
    });

    test('同毫秒与时钟回拨下重收藏时间严格晚于墓碑且不保留无限未来值', () {
      final local = sync_fixture.createHistoryDb();
      addTearDown(local.dispose);
      _createLegacyImageTables(local);
      final now = DateTime.now().millisecondsSinceEpoch;
      const maxSkew = 300000;

      _insertImageTombstone(local, 'same_ms', now);
      final sameMs = prepareImageFavoriteReaddTimestamp(
        local,
        'same_ms',
        1,
        1,
        now,
      );
      expect(sameMs, greaterThan(now));
      expect(sameMs, lessThanOrEqualTo(now + maxSkew + 1));
      expect(
        local.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='same_ms';",
        ),
        isEmpty,
      );

      final rollbackTombstone = now + 60000;
      _insertImageTombstone(local, 'rollback', rollbackTombstone);
      final rollback = prepareImageFavoriteReaddTimestamp(
        local,
        'rollback',
        1,
        1,
        now,
      );
      expect(rollback, greaterThan(rollbackTombstone));
      expect(rollback, lessThanOrEqualTo(now + maxSkew + 1));

      final farFuture = now + const Duration(days: 30).inMilliseconds;
      _insertImageTombstone(local, 'far_future', farFuture);
      final bounded = prepareImageFavoriteReaddTimestamp(
        local,
        'far_future',
        1,
        1,
        now,
      );
      expect(bounded, greaterThan(now));
      expect(bounded, lessThanOrEqualTo(now + maxSkew + 1));
      expect(bounded, lessThan(farFuture));
    });

    test('旧库同键收藏加墓碑双向传递，合法更新删除优先', () {
      final local = sync_fixture.createHistoryDb();
      final remote = sync_fixture.createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      _createLegacyImageTables(local);
      _createLegacyImageTables(remote);
      final now = DateTime.now().millisecondsSinceEpoch;
      final oldDeleteAt = now - 60000;

      _insertImageTombstone(local, 'local_legacy', oldDeleteAt);
      _insertLegacyImageFavorite(local, 'local_legacy');
      _insertImageTombstone(remote, 'local_legacy', oldDeleteAt);

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local), contains('local_legacy'));
      expect(
        local.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='local_legacy';",
        ),
        isEmpty,
      );
      final localAdded = local
          .select(
            "SELECT added_at FROM image_favorites WHERE id='local_legacy';",
          )
          .single['added_at'] as int;
      expect(localAdded, greaterThan(oldDeleteAt));
      expect(localAdded, lessThanOrEqualTo(now + 300000 + 1000));

      mergeHistoryDatabase(remote, local);
      expect(_imageIds(remote), contains('local_legacy'));
      expect(
        remote.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='local_legacy';",
        ),
        isEmpty,
      );

      _insertImageTombstone(local, 'remote_legacy', oldDeleteAt);
      _insertImageTombstone(remote, 'remote_legacy', oldDeleteAt);
      _insertLegacyImageFavorite(remote, 'remote_legacy');

      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local), contains('remote_legacy'));
      expect(
        local.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='remote_legacy';",
        ),
        isEmpty,
      );
      final remoteLegacyAdded = local
          .select(
            "SELECT added_at FROM image_favorites WHERE id='remote_legacy';",
          )
          .single['added_at'] as int;
      expect(remoteLegacyAdded, greaterThan(oldDeleteAt));

      mergeHistoryDatabase(remote, local);
      expect(
        remote.select(
          "SELECT * FROM image_favorite_tombstones WHERE id='remote_legacy';",
        ),
        isEmpty,
      );
      expect(
        remote
            .select(
              "SELECT added_at FROM image_favorites WHERE id='remote_legacy';",
            )
            .single['added_at'] as int,
        remoteLegacyAdded,
      );

      // 已有明确收藏时间早于更新墓碑时，合法删除优先且不按旧重收藏处理。
      _insertTimedImageFavorite(local, 'newer_delete', 1000);
      _insertImageTombstone(local, 'newer_delete', 5000);
      _insertImageTombstone(remote, 'newer_delete', 9000);
      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local).contains('newer_delete'), isFalse);

      // 旧收藏无时间戳，但对端存在更新的合法删除时仍以删除为准。
      _insertImageTombstone(local, 'newer_remote_delete', 5000);
      _insertLegacyImageFavorite(local, 'newer_remote_delete');
      _insertImageTombstone(remote, 'newer_remote_delete', 9000);
      mergeHistoryDatabase(local, remote);
      expect(_imageIds(local).contains('newer_remote_delete'), isFalse);
    });
  });

  group('图片收藏管理器与 history_temp 导入', () {
    late Directory tempDir;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('pica-safety8-image-');
      App.dataPath = tempDir.path;
      App.cachePath = tempDir.path;
      Webdav.suppressAutoUpload = true;
      await HistoryManager().init();
      await ImageFavoriteManager.init();
    });

    test('add 替换不产生重复缓存，删除晚于已有 added_at，重收藏晚于删除', () async {
      const first = ImageFavorite('add_replace', 'c1', 't1', 3, 4, {'v': 1});
      const replaced =
          ImageFavorite('add_replace', 'c2', 't2', 3, 4, {'v': 2});
      await ImageFavoriteManager.add(first);
      await ImageFavoriteManager.add(replaced);
      final cached = ImageFavoriteManager.getAll()
          .where((item) =>
              item.id == 'add_replace' && item.ep == 3 && item.page == 4)
          .toList();
      expect(cached, hasLength(1));
      expect(cached.single.imagePath, 'c2');

      var db = sqlite3.open('${tempDir.path}/history.db');
      expect(
        db
            .select(
              "SELECT * FROM image_favorites "
              "WHERE id='add_replace' AND ep=3 AND page=4;",
            )
            .length,
        1,
      );
      db.dispose();

      // 模拟系统时间回拨：已有 added_at 晚于当前墙钟。
      final rollbackAdded = DateTime.now().millisecondsSinceEpoch + 60000;
      db = sqlite3.open('${tempDir.path}/history.db');
      db.execute(
        "UPDATE image_favorites SET added_at = ? "
        "WHERE id='add_replace' AND ep=3 AND page=4;",
        [rollbackAdded],
      );
      db.dispose();

      await ImageFavoriteManager.delete(replaced);
      expect(ImageFavoriteManager.exist('add_replace', 3, 4), isFalse);
      db = sqlite3.open('${tempDir.path}/history.db');
      final deletedAt = db
          .select(
            "SELECT deleted_at FROM image_favorite_tombstones "
            "WHERE id='add_replace' AND ep=3 AND page=4;",
          )
          .single['deleted_at'] as int;
      expect(deletedAt, greaterThan(rollbackAdded));
      expect(
        deletedAt,
        lessThanOrEqualTo(
          DateTime.now().millisecondsSinceEpoch + 300000 + 1000,
        ),
      );
      db.dispose();

      await ImageFavoriteManager.add(replaced);
      expect(ImageFavoriteManager.exist('add_replace', 3, 4), isTrue);
      expect(
        ImageFavoriteManager.getAll()
            .where((item) =>
                item.id == 'add_replace' && item.ep == 3 && item.page == 4)
            .length,
        1,
      );
      db = sqlite3.open('${tempDir.path}/history.db');
      final readdedAt = db
          .select(
            "SELECT added_at FROM image_favorites "
            "WHERE id='add_replace' AND ep=3 AND page=4;",
          )
          .single['added_at'] as int;
      expect(readdedAt, greaterThan(deletedAt));
      expect(
        readdedAt,
        lessThanOrEqualTo(
          DateTime.now().millisecondsSinceEpoch + 300000 + 1000,
        ),
      );
      expect(
        db.select(
          "SELECT * FROM image_favorite_tombstones "
          "WHERE id='add_replace' AND ep=3 AND page=4;",
        ),
        isEmpty,
      );
      db.dispose();
    });

    test('真实 history_temp 导入按墓碑删除不复活并保留合法新增', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      const localDeleted =
          ImageFavorite('local_deleted', 'cover', 'title', 2, 3, {});
      await ImageFavoriteManager.add(localDeleted);
      await ImageFavoriteManager.delete(localDeleted);

      final tempPath = '${tempDir.path}/history_temp.db';
      final remoteDb = sqlite3.open(tempPath);
      try {
        ensureImageFavoriteTable(remoteDb);
        _insertTimedImageFavorite(remoteDb, 'remote_deleted', now - 120000);
        _insertTimedImageFavorite(
          remoteDb,
          'local_deleted',
          now - 120000,
          ep: 2,
          page: 3,
        );
        _insertTimedImageFavorite(remoteDb, 'remote_keep', now - 30000);
        _insertImageTombstone(remoteDb, 'remote_deleted', now - 60000);
      } finally {
        remoteDb.dispose();
      }

      await HistoryManager().tryUpdateDb();

      expect(ImageFavoriteManager.exist('remote_deleted', 1, 1), isFalse);
      expect(ImageFavoriteManager.exist('local_deleted', 2, 3), isFalse);
      expect(ImageFavoriteManager.exist('remote_keep', 1, 1), isTrue);
      expect(File(tempPath).existsSync(), isFalse);

      final localDb = sqlite3.open('${tempDir.path}/history.db');
      try {
        final ids = _imageIds(localDb);
        expect(ids.contains('remote_deleted'), isFalse);
        expect(ids.contains('local_deleted'), isFalse);
        expect(ids, contains('remote_keep'));
        final tombIds = localDb
            .select('SELECT id FROM image_favorite_tombstones;')
            .map((row) => row['id'].toString())
            .toSet();
        expect(tombIds, containsAll(['remote_deleted', 'local_deleted']));
        expect(tombIds.contains('remote_keep'), isFalse);
      } finally {
        localDb.dispose();
      }
    });
  });
}
