// 26121719 SLIM6 隔离数据库行为测试：连接 PRAGMA、串行队列、历史库与本地收藏库。
// 仅使用临时目录，不读取真实用户数据、不触发网络。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory suiteRoot;
  late Directory appDataDir;
  late Directory cacheDir;
  late Directory sqliteDir;
  late bool previousSuppressAutoUpload;

  setUpAll(() {
    suiteRoot = Directory.systemTemp.createTempSync('pica-slim6-db-');
    appDataDir = Directory('${suiteRoot.path}/appdata')..createSync();
    cacheDir = Directory('${suiteRoot.path}/cache')..createSync();
    sqliteDir = Directory('${suiteRoot.path}/sqlite')..createSync();
    App.dataPath = appDataDir.path;
    App.cachePath = cacheDir.path;
    previousSuppressAutoUpload = Webdav.suppressAutoUpload;
    Webdav.suppressAutoUpload = true;
  });

  tearDownAll(() async {
    Webdav.suppressAutoUpload = previousSuppressAutoUpload;
    try {
      if (await suiteRoot.exists()) {
        await suiteRoot.delete(recursive: true);
      }
    } catch (_) {}
  });

  setUp(() {
    for (final dir in [appDataDir, cacheDir, sqliteDir]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
    }
    HistoryManager.cache = HistoryManager.create();
    LocalFavoritesManager.cache = null;
  });

  tearDown(() async {
    try {
      await HistoryManager.cache?.flushPendingReadHistory();
    } catch (_) {}
    await Future<void>.delayed(Duration.zero);
  });

  group('sqlite_connection', () {
    test('读写连接保留 PRAGMA，只读模式与 withDatabase 释放连接', () async {
      final path = '${sqliteDir.path}/connection.db';
      final db = openSqliteDatabase(path);
      try {
        int pragmaInt(String name) =>
            (db.select('PRAGMA $name;').first.values.first as num).toInt();
        expect(pragmaInt('foreign_keys'), 1);
        expect(
          db.select('PRAGMA journal_mode;').first.values.first
              .toString()
              .toLowerCase(),
          'wal',
        );
        expect(pragmaInt('wal_autocheckpoint'), 200);
        expect(pragmaInt('synchronous'), 1);
        expect(pragmaInt('busy_timeout'), 5000);
        db.execute('CREATE TABLE probe (value TEXT);');
        db.execute("INSERT INTO probe VALUES ('first');");
      } finally {
        db.dispose();
      }

      final readOnly = openSqliteDatabase(path, mode: OpenMode.readOnly);
      try {
        expect(readOnly.select('SELECT value FROM probe;').first['value'], 'first');
        expect(
          () => readOnly.execute("INSERT INTO probe VALUES ('blocked');"),
          throwsA(isA<SqliteException>()),
        );
      } finally {
        readOnly.dispose();
      }

      final result = await withDatabase<int>(path, (db) {
        db.execute("INSERT INTO probe VALUES ('second');");
        return db.select('SELECT COUNT(*) AS c FROM probe;').first['c'] as int;
      });
      expect(result, 2);

      final check = sqlite3.open(path);
      try {
        expect(
          check
              .select('SELECT value FROM probe ORDER BY rowid;')
              .map((row) => row['value'])
              .toList(),
          ['first', 'second'],
        );
      } finally {
        check.dispose();
      }

      await expectLater(
        withDatabase<int>(path, (db) => throw StateError('op-failed')),
        throwsA(isA<StateError>()),
      );
    });

    test('DatabaseGateway 串行保序且单次失败不阻断后续操作', () async {
      final events = <String>[];
      final first = DatabaseGateway.instance.guardedRead(() async {
        events.add('g1-start');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        events.add('g1-end');
        return 1;
      });
      final second = DatabaseGateway.instance.runExclusive(() async {
        events.add('r2');
        return 2;
      });
      final third = DatabaseGateway.instance.guardedRead(() async {
        events.add('g3');
        throw StateError('queue-failure');
      });
      final fourth = DatabaseGateway.instance.runExclusive(() async {
        events.add('r4');
        return 4;
      });
      final results = await Future.wait([
        first.then((value) => 'ok:$value'),
        second.then((value) => 'ok:$value'),
        third.then(
          (value) => 'ok:$value',
          onError: (Object error) => 'err:${error is StateError}',
        ),
        fourth.then((value) => 'ok:$value'),
      ]);
      expect(results, ['ok:1', 'ok:2', 'err:true', 'ok:4']);
      expect(events, ['g1-start', 'g1-end', 'r2', 'g3', 'r4']);

      final path = '${sqliteDir.path}/queue.db';
      await DatabaseGateway.instance.isolateOp(path, (db) {
        db.execute('CREATE TABLE IF NOT EXISTS queued (value TEXT);');
      });
      await Future.wait([
        DatabaseGateway.instance.isolateOp<void>(path, (db) async {
          db.execute("INSERT INTO queued VALUES ('a1');");
          await Future<void>.delayed(const Duration(milliseconds: 20));
          db.execute("INSERT INTO queued VALUES ('a2');");
        }),
        DatabaseGateway.instance.isolateOp<void>(path, (db) {
          db.execute("INSERT INTO queued VALUES ('b');");
        }),
      ]);
      final check = sqlite3.open(path);
      try {
        expect(
          check
              .select('SELECT value FROM queued ORDER BY rowid;')
              .map((row) => row['value'])
              .toList(),
          ['a1', 'a2', 'b'],
        );
      } finally {
        check.dispose();
      }
    });

    test('runSqliteTransaction 提交并回滚失败事务', () {
      final db = sqlite3.openInMemory();
      try {
        db.execute('CREATE TABLE tx_probe (value TEXT);');
        runSqliteTransaction(db, () {
          db.execute("INSERT INTO tx_probe VALUES ('committed');");
        });
        expect(
          () => runSqliteTransaction(db, () {
            db.execute("INSERT INTO tx_probe VALUES ('rolled-back');");
            throw StateError('tx-failed');
          }),
          throwsA(isA<StateError>()),
        );
        expect(
          db
              .select('SELECT value FROM tx_probe ORDER BY rowid;')
              .map((row) => row['value'])
              .toList(),
          ['committed'],
        );
      } finally {
        db.dispose();
      }
    });
  });

  group('history', () {
    test('History.fromRow 与 fromMap 一致并兼容缺失新列', () {
      final db = sqlite3.openInMemory();
      try {
        db.execute('''
          CREATE TABLE h (
            target TEXT,
            title TEXT,
            subtitle TEXT,
            cover TEXT,
            time INT,
            type INT,
            ep INT,
            page INT,
            readEpisode TEXT,
            max_page INT,
            tags TEXT,
            scroll_offset REAL
          );
        ''');
        db.execute('INSERT INTO h VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);',
            [
              'from-row',
              '行记录',
              '作者',
              'cover.jpg',
              1712345678901,
              2,
              5,
              12,
              '1,2,3',
              24,
              '["纯爱","full_color"]',
              0.375,
            ]);
        final fullRow = db.select('SELECT * FROM h;').first;
        final fromRow = History.fromRow(fullRow);
        final fromMap = History.fromMap({
          'target': 'from-row',
          'title': '行记录',
          'subtitle': '作者',
          'cover': 'cover.jpg',
          'time': 1712345678901,
          'type': 2,
          'ep': 5,
          'page': 12,
          'readEpisode': '1,2,3',
          'max_page': 24,
          'tags': ['纯爱', 'full_color'],
          'scroll_offset': 0.375,
        });
        expect(fromRow.type, fromMap.type);
        expect(fromRow.time, fromMap.time);
        expect(fromRow.title, fromMap.title);
        expect(fromRow.subtitle, fromMap.subtitle);
        expect(fromRow.cover, fromMap.cover);
        expect(fromRow.ep, fromMap.ep);
        expect(fromRow.page, fromMap.page);
        expect(fromRow.target, fromMap.target);
        expect(fromRow.readEpisode, fromMap.readEpisode);
        expect(fromRow.maxPage, fromMap.maxPage);
        expect(fromRow.tags, fromMap.tags);
        expect(fromRow.scrollOffset, fromMap.scrollOffset);

        final oldRow = db.select(
          'SELECT target, title, subtitle, cover, time, type, ep, page, '
          'readEpisode, max_page FROM h;',
        ).first;
        final old = History.fromRow(oldRow);
        expect(old.title, '行记录');
        expect(old.readEpisode, {1, 2, 3});
        expect(old.tags, isEmpty);
        expect(old.scrollOffset, 0.0);
      } finally {
        db.dispose();
      }
    });

    test('旧历史表补列迁移并导入 history.json，损坏条目跳过', () async {
      final dbPath = '${App.dataPath}/history.db';
      final legacy = sqlite3.open(dbPath);
      try {
        legacy.execute('''
          CREATE TABLE history (
            target TEXT PRIMARY KEY,
            title TEXT,
            subtitle TEXT,
            cover TEXT,
            time INT,
            type INT,
            ep INT,
            page INT,
            readEpisode TEXT
          );
        ''');
        legacy.execute(
          'INSERT INTO history VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);',
          [
            'legacy-1',
            '旧标题',
            '旧作者',
            'legacy.jpg',
            1700000000000,
            2,
            3,
            4,
            '1,2',
          ],
        );
      } finally {
        legacy.dispose();
      }
      await File('${App.dataPath}/history.json').writeAsString(jsonEncode([
        {
          'target': 'json-1',
          'title': 'JSON 标题',
          'subtitle': 'JSON 作者',
          'cover': 'json.jpg',
          'time': 1700000001000,
          'type': 2,
          'ep': 5,
          'page': 6,
          'readEpisode': [1, '2'],
          'tags': ['标签A', ''],
          'scroll_offset': 2.0,
        },
        'bad-entry',
        {
          'target': 'json-2',
          'title': 123,
          'time': 'bad',
          'readEpisode': '3, x',
          'scroll_offset': '0.5',
        },
      ]));

      final manager = HistoryManager();
      await manager.init();

      final legacyItem = manager.findSync('legacy-1');
      expect(legacyItem, isNotNull);
      expect(legacyItem!.title, '旧标题');
      expect(legacyItem.subtitle, '旧作者');
      expect(legacyItem.ep, 3);
      expect(legacyItem.page, 4);
      expect(legacyItem.readEpisode, {1, 2});
      expect(legacyItem.tags, isEmpty);
      expect(legacyItem.scrollOffset, 0.0);

      final jsonItem = manager.findSync('json-1');
      expect(jsonItem, isNotNull);
      expect(jsonItem!.tags, ['标签A']);
      expect(jsonItem.readEpisode, {1, 2});
      expect(jsonItem.scrollOffset, 1.0);
      final secondJson = manager.findSync('json-2');
      expect(secondJson, isNotNull);
      expect(secondJson!.title, '123');
      expect(secondJson.time.millisecondsSinceEpoch, 0);
      expect(secondJson.readEpisode, {3});
      expect(secondJson.scrollOffset, 0.5);
      expect(File('${App.dataPath}/history.json').existsSync(), isFalse);

      final raw = sqlite3.open(dbPath);
      try {
        final columns = raw
            .select('PRAGMA table_info(history);')
            .map((row) => row['name'] as String)
            .toSet();
        expect(
          columns,
          containsAll(['max_page', 'tags', 'scroll_offset']),
        );
        final tables = raw
            .select("SELECT name FROM sqlite_master WHERE type='table';")
            .map((row) => row['name'] as String)
            .toSet();
        expect(tables, contains('history_tombstones'));
        expect(
          raw.select("SELECT COUNT(*) AS c FROM history;").first['c'],
          3,
        );
      } finally {
        raw.dispose();
      }
    });

    test('阅读进度落盘、墓碑清除与清空历史保留一致', () async {
      final manager = HistoryManager();
      await manager.init();
      final item = History(
        HistoryType.picacg,
        DateTime.fromMillisecondsSinceEpoch(1700000000000),
        '进度',
        '作者',
        'cover.jpg',
        2,
        5,
        'progress-1',
        {1},
        30,
        ['tag1'],
        0.4,
      );
      await manager.addHistory(item);

      final dbPath = '${App.dataPath}/history.db';
      var raw = sqlite3.open(dbPath);
      try {
        final row = raw.select(
          "SELECT * FROM history WHERE target = 'progress-1';",
        ).first;
        expect(row['title'], '进度');
        expect(row['ep'], 2);
        expect(row['page'], 5);
        expect(row['readEpisode'], '1');
        expect(row['max_page'], 30);
        expect(row['tags'], '["tag1"]');
        expect((row['scroll_offset'] as num).toDouble(), closeTo(0.4, 1e-9));
      } finally {
        raw.dispose();
      }

      item.ep = 3;
      item.page = 8;
      item.readEpisode = {1, 2, 3};
      item.maxPage = 40;
      item.scrollOffset = 0.5;
      await manager.saveReadHistory(item, false);
      await manager.flushPendingReadHistory();
      raw = sqlite3.open(dbPath);
      try {
        final row = raw.select(
          "SELECT * FROM history WHERE target = 'progress-1';",
        ).first;
        expect(row['ep'], 3);
        expect(row['page'], 8);
        expect(row['readEpisode'], '1,2,3');
        expect(row['max_page'], 40);
        expect((row['scroll_offset'] as num).toDouble(), closeTo(0.5, 1e-9));
        expect(row['time'] as int, greaterThan(1700000000000));
      } finally {
        raw.dispose();
      }

      await manager.remove('progress-1');
      expect(manager.findSync('progress-1'), isNull);
      expect(await manager.getTombstoneCount(), 1);

      final again = History(
        HistoryType.picacg,
        DateTime.fromMillisecondsSinceEpoch(1700000000001),
        '重新收藏',
        '',
        '',
        0,
        0,
        'progress-1',
      );
      await manager.addHistory(again);
      expect(manager.findSync('progress-1'), isNotNull);
      expect(await manager.getTombstoneCount(), 0);

      await manager.clearHistory();
      expect(manager.getAll(), isEmpty);
      expect(await manager.getTombstoneCount(), 1);
      raw = sqlite3.open(dbPath);
      try {
        expect(
          raw.select('SELECT COUNT(*) AS c FROM history;').first['c'],
          0,
        );
        expect(
          raw.select(
            "SELECT COUNT(*) AS c FROM history_tombstones "
            "WHERE target = 'progress-1';",
          ).first['c'],
          1,
        );
      } finally {
        raw.dispose();
      }
    });

    test('历史写入事务失败时回滚新增记录并保留既有墓碑', () async {
      final manager = HistoryManager();
      await manager.init();
      final dbPath = '${App.dataPath}/history.db';
      final raw = sqlite3.open(dbPath);
      try {
        raw.execute(
          "INSERT OR REPLACE INTO history_tombstones (target, deleted_at) "
          "VALUES ('rollback-target', 123);",
        );
        raw.execute('''
          CREATE TRIGGER fail_history_tombstone_delete
          BEFORE DELETE ON history_tombstones
          WHEN old.target = 'rollback-target'
          BEGIN
            SELECT RAISE(ABORT, 'tombstone-delete-failed');
          END;
        ''');
      } finally {
        raw.dispose();
      }
      final item = History(
        HistoryType.picacg,
        DateTime.now(),
        '回滚',
        '',
        '',
        0,
        0,
        'rollback-target',
      );
      await expectLater(manager.addHistory(item), throwsA(anything));
      expect(manager.findSync('rollback-target'), isNull);
      final check = sqlite3.open(dbPath);
      try {
        expect(
          check.select(
            "SELECT COUNT(*) AS c FROM history WHERE target = 'rollback-target';",
          ).first['c'],
          0,
        );
        expect(
          check.select(
            "SELECT COUNT(*) AS c FROM history_tombstones "
            "WHERE target = 'rollback-target';",
          ).first['c'],
          1,
        );
      } finally {
        check.dispose();
      }
    });

    test('历史搜索关键词过滤保留空白间距并跳过屏蔽词', () {
      final previous = List<String>.from(appdata.jmBlockingKeyword);
      try {
        appdata.jmBlockingKeyword = ['blocked', 'x'];
        expect(
          HistoryManager.getPlainSearchKeyword('  a  -blocked b  '),
          'a b',
        );
        expect(HistoryManager.getPlainSearchKeyword('x -x y'), 'x y');
        appdata.jmBlockingKeyword = ['-x'];
        expect(
          HistoryManager.getPlainSearchKeyword('x -x y'),
          'x -x y',
        );
        expect(HistoryManager.getPlainSearchKeyword('plain'), 'plain');
      } finally {
        appdata.jmBlockingKeyword = previous;
      }
    });
  });

  group('local_favorites', () {
    test('旧收藏表重建复合主键并补齐更新字段后加载数据', () async {
      final dbPath = '${App.dataPath}/local_favorite.db';
      final legacy = sqlite3.open(dbPath);
      try {
        legacy.execute('''
          CREATE TABLE "OldFav" (
            target TEXT,
            name TEXT,
            author TEXT,
            type INT,
            tags TEXT,
            cover_path TEXT,
            time TEXT,
            display_order INT
          );
        ''');
        legacy.execute(
          'INSERT INTO "OldFav" '
          '(target, name, author, type, tags, cover_path, time, display_order) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?);',
          [
            'old-1',
            '旧收藏',
            '作者A',
            0,
            't1,t2',
            'cover.jpg',
            '2024-01-01 00:00:00',
            0,
          ],
        );
      } finally {
        legacy.dispose();
      }

      final manager = LocalFavoritesManager();
      await manager.init();
      expect(manager.folderNames, ['OldFav']);
      final comics = manager.getAllComics('OldFav');
      expect(comics, hasLength(1));
      expect(comics.single.target, 'old-1');
      expect(comics.single.name, '旧收藏');
      expect(comics.single.tags, ['t1', 't2']);
      expect(await manager.getTombstoneCount(), 0);

      final raw = sqlite3.open(dbPath);
      try {
        final tables = raw
            .select("SELECT name FROM sqlite_master WHERE type='table';")
            .map((row) => row['name'] as String)
            .toSet();
        expect(
          tables,
          containsAll([
            'folder_sync',
            'folder_order',
            'favorite_tombstones',
            'folder_tombstones',
            'OldFav',
          ]),
        );
        final columns = raw.select('PRAGMA table_info("OldFav");');
        expect(
          columns.map((row) => row['name'] as String).toSet(),
          containsAll([
            'last_update_time',
            'has_new_update',
            'last_check_time',
          ]),
        );
        final primary = {
          for (final row in columns)
            if ((row['pk'] as int) > 0) row['name'] as String,
        };
        expect(primary, {'target', 'type'});
        expect(
          raw.select('SELECT COUNT(*) AS c FROM "OldFav";').first['c'],
          1,
        );
      } finally {
        raw.dispose();
      }
    });

    test('旧 local_favorite_temp.db 增量合并并删除临时文件', () async {
      final tempDbPath = '${App.dataPath}/local_favorite_temp.db';
      final remote = sqlite3.open(tempDbPath);
      try {
        remote.execute('''
          CREATE TABLE folder_order (
            folder_name TEXT PRIMARY KEY,
            order_value INT
          );
        ''');
        remote.execute('''
          CREATE TABLE "LegacyFolder" (
            target TEXT,
            name TEXT,
            author TEXT,
            type INT,
            tags TEXT,
            cover_path TEXT,
            time TEXT,
            display_order INT
          );
        ''');
        remote.execute(
          'INSERT INTO folder_order (folder_name, order_value) VALUES (?, ?);',
          ['LegacyFolder', 5],
        );
        remote.execute(
          'INSERT INTO "LegacyFolder" '
          '(target, name, author, type, tags, cover_path, time, display_order) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?);',
          [
            'legacy-1',
            '迁移收藏',
            '作者B',
            0,
            'comic',
            'cover.jpg',
            '2024-02-02 00:00:00',
            0,
          ],
        );
      } finally {
        remote.dispose();
      }

      final manager = LocalFavoritesManager();
      await manager.init();
      expect(File(tempDbPath).existsSync(), isFalse);
      expect(manager.folderNames, ['LegacyFolder']);
      final comics = manager.getAllComics('LegacyFolder');
      expect(comics, hasLength(1));
      expect(comics.single.target, 'legacy-1');
      expect(comics.single.name, '迁移收藏');
      expect(comics.single.tags, ['comic']);

      final raw = sqlite3.open('${App.dataPath}/local_favorite.db');
      try {
        final columns = raw
            .select('PRAGMA table_info("LegacyFolder");')
            .map((row) => row['name'] as String)
            .toSet();
        expect(
          columns,
          containsAll([
            'last_update_time',
            'has_new_update',
            'last_check_time',
          ]),
        );
        expect(
          raw.select('SELECT COUNT(*) AS c FROM "LegacyFolder";').first['c'],
          1,
        );
        expect(
          raw
              .select(
                'SELECT order_value FROM folder_order '
                'WHERE folder_name = ?;',
                ['LegacyFolder'],
              )
              .first['order_value'],
          5,
        );
      } finally {
        raw.dispose();
      }
    });

    test('收藏增删改落盘并在写入失败时回滚删除', () async {
      final manager = LocalFavoritesManager();
      await manager.init();
      expect(manager.createFolder('F1'), 'F1');
      await manager.flushPendingWrites();
      expect(manager.folderNames, ['F1']);

      final itemA = FavoriteItem(
        target: 'a',
        name: 'A',
        coverPath: 'coverA',
        author: 'authorA',
        type: FavoriteType.picacg,
        tags: ['t1'],
      );
      final itemB = FavoriteItem(
        target: 'b',
        name: 'B',
        coverPath: 'coverB',
        author: 'authorB',
        type: FavoriteType.picacg,
        tags: ['t2'],
      );
      manager.reorder([itemA, itemB], 'F1');
      await manager.flushPendingWrites();
      expect(
        manager.getAllComics('F1').map((item) => item.target).toList(),
        ['a', 'b'],
      );

      manager.editTags('a', 'F1', ['x', 'y']);
      manager.updateInfo(
        'F1',
        FavoriteItem(
          target: 'b',
          name: 'B2',
          coverPath: 'coverB2',
          author: 'authorB2',
          type: FavoriteType.picacg,
          tags: ['z'],
        ),
        false,
      );
      await manager.flushPendingWrites();
      expect(manager.getAllComics('F1').first.tags, ['x', 'y']);
      expect(manager.getAllComics('F1').last.name, 'B2');

      final dbPath = '${App.dataPath}/local_favorite.db';
      var raw = sqlite3.open(dbPath);
      try {
        final rowA = raw.select(
          'SELECT * FROM "F1" WHERE target = ?;',
          ['a'],
        ).first;
        expect(rowA['tags'], 'x,y');
        final rowB = raw.select(
          'SELECT * FROM "F1" WHERE target = ?;',
          ['b'],
        ).first;
        expect(rowB['name'], 'B2');
        expect(rowB['cover_path'], 'coverB2');
        expect(rowB['tags'], 'z');
        expect(rowA['display_order'], 0);
        expect(rowB['display_order'], 1);
      } finally {
        raw.dispose();
      }

      manager.deleteComicWithTarget('F1', 'a', FavoriteType.picacg);
      await manager.flushPendingWrites();
      expect(
        manager.getAllComics('F1').map((item) => item.target).toList(),
        ['b'],
      );
      expect(await manager.getTombstoneCount(), greaterThan(0));

      raw = sqlite3.open(dbPath);
      try {
        raw.execute('''
          CREATE TRIGGER fail_favorite_tombstone_insert
          BEFORE INSERT ON favorite_tombstones
          BEGIN
            SELECT RAISE(ABORT, 'favorite-tombstone-failed');
          END;
        ''');
      } finally {
        raw.dispose();
      }
      manager.deleteComicWithTarget('F1', 'b', FavoriteType.picacg);
      await manager.flushPendingWrites();
      raw = sqlite3.open(dbPath);
      try {
        expect(
          raw.select(
            'SELECT COUNT(*) AS c FROM "F1" WHERE target = ?;',
            ['b'],
          ).first['c'],
          1,
        );
        expect(
          raw.select(
            'SELECT COUNT(*) AS c FROM favorite_tombstones '
            "WHERE folder = 'F1' AND target = ?;",
            ['b'],
          ).first['c'],
          0,
        );
      } finally {
        raw.dispose();
      }
    });

    test('重命名迁移收藏表与同步绑定，清空后写入文件夹墓碑', () async {
      final manager = LocalFavoritesManager();
      await manager.init();
      manager.createFolder('RenameOld');
      manager.insertFolderSync(FolderSync('RenameOld', 'key', '{}'));
      await manager.flushPendingWrites();
      manager.rename('RenameOld', 'RenameNew');
      await manager.flushPendingWrites();
      expect(manager.folderNames, ['RenameNew']);
      expect(manager.folderSync.single.folderName, 'RenameNew');

      final dbPath = '${App.dataPath}/local_favorite.db';
      var raw = sqlite3.open(dbPath);
      try {
        final tables = raw
            .select("SELECT name FROM sqlite_master WHERE type='table';")
            .map((row) => row['name'] as String)
            .toSet();
        expect(tables, contains('RenameNew'));
        expect(tables, isNot(contains('RenameOld')));
        expect(
          raw
              .select(
                'SELECT COUNT(*) AS c FROM folder_sync '
                'WHERE folder_name = ?;',
                ['RenameNew'],
              )
              .first['c'],
          1,
        );
      } finally {
        raw.dispose();
      }

      await manager.clearAll();
      expect(manager.folderNames, isEmpty);
      expect(manager.folderSync, isEmpty);
      expect(await manager.getTombstoneCount(), 1);
      raw = sqlite3.open(dbPath);
      try {
        final tables = raw
            .select("SELECT name FROM sqlite_master WHERE type='table';")
            .map((row) => row['name'] as String)
            .toSet();
        expect(tables, isNot(contains('RenameNew')));
        expect(
          tables,
          containsAll([
            'folder_sync',
            'folder_order',
            'favorite_tombstones',
            'folder_tombstones',
          ]),
        );
        expect(
          raw
              .select('SELECT folder FROM folder_tombstones;')
              .map((row) => row['folder'])
              .toList(),
          ['RenameNew'],
        );
        expect(
          raw.select('SELECT COUNT(*) AS c FROM folder_sync;').first['c'],
          0,
        );
      } finally {
        raw.dispose();
      }
    });
  });
}
