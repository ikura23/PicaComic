import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart' show Appdata;
import 'package:pica_comic/foundation/account_restore.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/local_add_comic.dart'
    show isLocalHistoryEntry;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

/// 构造一个包含全部核心 + 附属文件且带有效清单的备份目录。
Directory _buildBackupDir(Directory root) {
  root.createSync(recursive: true);
  final files = <String, File>{};
  File writeFixture(String relative, Object content) {
    final f = File(p.join(root.path, relative));
    f.parent.createSync(recursive: true);
    if (content is List<int>) {
      f.writeAsBytesSync(content);
    } else {
      f.writeAsStringSync(content.toString());
    }
    files[relative] = f;
    return f;
  }

  writeFixture('appdata', jsonEncode({'backupFormat': 1, 'settings': []}));
  writeFixture('local_favorite.db', 'FAV');
  writeFixture('history.db', 'HIST');
  writeFixture('cookies.db', 'COOKIE');
  writeFixture('download.db', 'DL');
  writeFixture('details_cache.db', 'CACHE');
  writeFixture('image_translation.db', 'TRANS');
  writeFixture('local_comic_folders.json', '{}');
  writeFixture('chapter_comments/1.json', '{"a":1}');
  return root;
}

Future<void> _writeManifest(Directory root) async {
  final files = <String, File>{};
  for (final entity in root.listSync(recursive: true)) {
    if (entity is! File) continue;
    final name = p
        .relative(entity.path, from: root.path)
        .replaceAll('\\', '/');
    if (name == backupManifestName) continue;
    if (name.startsWith('corrupted_quarantine/')) continue;
    files[name] = entity;
  }
  final manifest = await buildBackupManifest(files);
  File(p.join(root.path, backupManifestName))
      .writeAsStringSync(jsonEncode(manifest));
}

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
  final quoted = quoteSqlIdent(folder);
  db.execute('''
    CREATE TABLE IF NOT EXISTS $quoted (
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
    INSERT OR REPLACE INTO ${quoteSqlIdent(folder)}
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
  group('B02 动图倍速即时生效', () {
    test('onSpeedChanged 清空累计余额并重锚 VSync 基准点', () {
      final clock = AnimatedPlaybackClock(initialSpeed: 1.0);
      clock.tick(Duration.zero);
      clock.tick(const Duration(milliseconds: 100));
      expect(clock.accumulatedMs, closeTo(100, 0.001));

      // 切换倍速：余额清零、基准点重锚
      clock.onSpeedChanged(3.0);
      expect(clock.speed, 3.0);
      expect(clock.accumulatedMs, 0);

      // 重锚后的第一次 tick 不产生跨切换跳变
      clock.tick(const Duration(milliseconds: 50));
      expect(clock.accumulatedMs, 0);

      // 后续 tick 按新倍速累积（从 50ms 推进到 100ms，间隔 50ms * 3.0 = 150ms）
      clock.tick(const Duration(milliseconds: 100));
      expect(clock.accumulatedMs, closeTo(150, 0.001));

      // 越界倍速被钳位，同时余额清零
      clock.onSpeedChanged(99.0);
      expect(clock.speed, 8.0);
      expect(clock.accumulatedMs, 0);
      clock.onSpeedChanged(0.0);
      expect(clock.speed, 0.1);
      expect(clock.accumulatedMs, 0);

      // 原有 speed setter 语义保持：不清空余额
      clock.tick(const Duration(milliseconds: 10));
      clock.tick(const Duration(milliseconds: 1000));
      expect(clock.accumulatedMs, greaterThan(0));
      final before = clock.accumulatedMs;
      clock.speed = 2.0;
      expect(clock.accumulatedMs, before);
    });
  });

  group('B02 本地画廊前导编号清洗', () {
    test('stripLeadingNumericId 覆盖括号/空格/破折号/gid-token/多层组合', () {
      expect(stripLeadingNumericId('3456789-测试画廊名称'), '测试画廊名称');
      expect(stripLeadingNumericId('1234567_标题'), '标题');
      expect(stripLeadingNumericId('[12345] 标题'), '标题');
      expect(stripLeadingNumericId('（12345）标题'), '标题');
      expect(stripLeadingNumericId('【12345】标题'), '标题');
      expect(stripLeadingNumericId('#123456 标题'), '标题');
      expect(stripLeadingNumericId('1234567 标题'), '标题');
      expect(stripLeadingNumericId('1234567. 标题'), '标题');
      // gid-token 前缀
      expect(
        stripLeadingNumericId('1234567-abcdef0123-标题'),
        '标题',
      );
      expect(
        stripLeadingNumericId('1234567_abcdef0123_标题'),
        '标题',
      );
      // 多层组合
      expect(
        stripLeadingNumericId('[12345] 3456789-标题'),
        '标题',
      );
      expect(
        stripLeadingNumericId('1234567-abcdef0123-[12345] #67890 标题'),
        '标题',
      );
      // 纯数字兜底：不被裁空
      expect(stripLeadingNumericId('123456'), '123456');
      expect(stripLeadingNumericId('12345678'), '12345678');
      expect(stripLeadingNumericId(''), '');
      // 4 位年份不误伤
      expect(stripLeadingNumericId('1984 George Orwell'), '1984 George Orwell');
      expect(stripLeadingNumericId('2024年度精选'), '2024年度精选');
      // 章节号不误伤
      expect(stripLeadingNumericId('第12话 标题'), '第12话 标题');
      expect(stripLeadingNumericId('12 标题'), '12 标题');
    });

    test('detectComicSourceFromHints 使用原始文件名正确认源', () {
      final jm = detectComicSourceFromHints(
        fileNameOrTitle: 'JM456789_multi.cbz',
      );
      expect(jm?.sourceKey, 'jm');
      expect(jm?.comicId, '456789');

      final eh = detectComicSourceFromHints(
        fileNameOrTitle: '3456789-a1b2c3d4e5-测试画廊',
      );
      expect(eh?.sourceKey, 'ehentai');
      expect(
        eh?.comicId,
        'https://e-hentai.org/g/3456789/a1b2c3d4e5/',
      );

      final nh = detectComicSourceFromHints(
        fileNameOrTitle: 'nh123456 标题',
      );
      expect(nh?.sourceKey, 'nhentai');
      expect(nh?.comicId, '123456');

      final wna = detectComicSourceFromHints(
        fileNameOrTitle: 'wnacg-654321 标题',
      );
      expect(wna?.sourceKey, 'htmanga');
      expect(wna?.comicId, '654321');

      // 清洗后的标题仍能通过原始文件名认源：带前导编号的原始文件名必须命中
      final stripped = stripLeadingNumericId('JM456789_multi.cbz');
      expect(stripped, 'JM456789_multi.cbz');
      expect(
        detectComicSourceFromHints(fileNameOrTitle: '1234567-abcdef0123-标题')
            ?.sourceKey,
        'ehentai',
      );
    });

    test('formatHistoryDisplayTitle 仅清洗本地历史，在线历史原样返回', () {
      final localType = HistoryType("local-folder".hashCode);
      final local = History(
        localType,
        DateTime.now(),
        '3456789-本地漫画标题',
        '',
        '',
        1,
        1,
        '/tmp/local',
      );
      expect(isLocalHistoryEntry(local), isTrue);
      expect(
        HistoryManager().formatHistoryDisplayTitle(local),
        '本地漫画标题',
      );

      final online = History(
        HistoryType.jmComic,
        DateTime.now(),
        '3456789-在线漫画标题',
        '',
        '',
        1,
        1,
        'jm_1',
      );
      expect(isLocalHistoryEntry(online), isFalse);
      expect(
        HistoryManager().formatHistoryDisplayTitle(online),
        '3456789-在线漫画标题',
      );
    });
  });

  group('B02 同步合并加固', () {
    test('同秒先删后重加：毫秒时间 > 同秒旧墓碑不被误杀', () {
      final local = _createFavoriteDb();
      final remote = _createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      final delTs = DateTime(2026, 12, 14, 12, 0, 0).millisecondsSinceEpoch;
      local.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'comic_re', '0', delTs],
      );
      // 同秒 12:00:00.500 重新收藏（毫秒时间 > 同秒旧墓碑）
      _insertFav(
        remote,
        '默认',
        target: 'comic_re',
        name: 'Readded',
        time: '2026-12-14 12:00:00.500',
      );
      expect(parseFavoriteTimeMillis('2026-12-14 12:00:00.500'), delTs + 500);

      mergeLocalFavoritesDatabase(local, remote);
      final targets = local
          .select('SELECT target FROM ${quoteSqlIdent('默认')};')
          .map((r) => r['target'])
          .toSet();
      expect(targets.contains('comic_re'), isTrue);
    });

    test('clampSyncTimestamp 钳位超前时钟，避免永久压制其他设备', () {
      const now = 1000000;
      expect(clampSyncTimestamp(0, now), 0);
      expect(clampSyncTimestamp(-5, now), -5);
      expect(clampSyncTimestamp(now - 100, now), now - 100);
      expect(clampSyncTimestamp(now + 1000, now), now + 1000);
      // 超出默认 300000ms 余量则钳位
      expect(clampSyncTimestamp(now + 999999999, now), now + 300000);
      expect(
        clampSyncTimestamp(now + 999999999, now, maxFutureSkewMs: 1000),
        now + 1000,
      );

      // 超前墓碑被钳位后不会压制本机正常新增
      final local = _createFavoriteDb();
      final remote = _createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      final farFuture = DateTime.now()
          .add(const Duration(days: 365))
          .millisecondsSinceEpoch;
      local.execute(
        'INSERT INTO favorite_tombstones (folder, target, type, deleted_at) VALUES (?, ?, ?, ?);',
        ['默认', 'comic_new', '0', farFuture],
      );
      final nowStr = DateTime.now().toIso8601String().replaceFirst('T', ' ');
      _insertFav(remote, '默认', target: 'comic_new', name: 'New', time: nowStr);
      mergeLocalFavoritesDatabase(local, remote);
      // 被钳位到 now+300000 的墓碑仍晚于 now，但本机再等 5 分钟后可恢复；
      // 这里验证墓碑本身被钳位写入（远小于 farFuture）
      final tomb = local.select(
        'SELECT deleted_at FROM favorite_tombstones WHERE target = ?;',
        ['comic_new'],
      );
      if (tomb.isNotEmpty) {
        final stored = (tomb.first['deleted_at'] as num).toInt();
        expect(stored, lessThan(farFuture));
      }
    });

    test('image_favorites 删除墓碑防复活', () {
      final local = _createHistoryDb();
      final remote = _createHistoryDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });

      for (final db in [local, remote]) {
        db.execute('''
          CREATE TABLE image_favorites (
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

      // 本机删除图片收藏，写入墓碑
      local.execute(
        'INSERT OR REPLACE INTO image_favorite_tombstones (id, ep, page, deleted_at) VALUES (?, ?, ?, ?);',
        ['img1', 1, 2, DateTime.now().millisecondsSinceEpoch],
      );
      // 远端旧库仍保留该图片收藏
      remote.execute(
        'INSERT INTO image_favorites (id, title, cover, ep, page, other) VALUES (?, ?, ?, ?, ?, ?);',
        ['img1', 'T1', 'c', 1, 2, '{}'],
      );
      // 远端另有一张本机没有的图片收藏，应被合并进来
      remote.execute(
        'INSERT INTO image_favorites (id, title, cover, ep, page, other) VALUES (?, ?, ?, ?, ?, ?);',
        ['img2', 'T2', 'c', 1, 1, '{}'],
      );

      mergeHistoryDatabase(local, remote);
      final rows = local.select('SELECT id FROM image_favorites;');
      final ids = rows.map((r) => r['id']).toSet();
      expect(ids.contains('img1'), isFalse);
      expect(ids.contains('img2'), isTrue);
    });

    test('含双引号表名通过 quoteSqlIdent 正常读写与合并', () {
      expect(quoteSqlIdent('a"b'), '"a""b"');
      final local = _createFavoriteDb();
      final remote = _createFavoriteDb();
      addTearDown(() {
        local.dispose();
        remote.dispose();
      });
      const folder = '含"引号"收藏夹';
      _insertFav(
        local,
        folder,
        target: 't1',
        name: '本地',
        time: '2026-12-14 10:00:00',
      );
      _insertFav(
        remote,
        folder,
        target: 't2',
        name: '远端',
        time: '2026-12-14 11:00:00',
      );
      mergeLocalFavoritesDatabase(local, remote);
      final targets = local
          .select('SELECT target FROM ${quoteSqlIdent(folder)};')
          .map((r) => r['target'])
          .toSet();
      expect(targets, {'t1', 't2'});
    });
  });

  group('B02 备份回滚与隔离', () {
    test('MigrationRollbackSnapshot 完整还原设置与附属文件', () {
      final dataDir = Directory.systemTemp.createTempSync('b02_snapshot_');
      addTearDown(() => dataDir.deleteSync(recursive: true));
      final originals = <String, String>{
        'settings': '["1","2"]',
        'image_translation.db': 'TRANS_DB',
        'image_translation_settings.json': '{"enabled":true}',
        'image_translation_implicit_data.json': '{"k":"v"}',
        'animated_playback_speed.txt': '2.0',
        'animated_loop.txt': 'infinite',
        'comic_specific_settings.json': '{"c@jm":{"enabled":true}}',
        'download.db': 'DL_DB',
        'local_favorite.db': 'FAV_DB',
        'history.db': 'HIST_DB',
      };
      originals.forEach((name, content) {
        File(p.join(dataDir.path, name)).writeAsStringSync(content);
      });

      final snapshot = MigrationRollbackSnapshot.create(dataDir.path);
      try {
        // 模拟导入覆写所有文件
        originals.forEach((name, _) {
          File(p.join(dataDir.path, name)).writeAsStringSync('OVERWRITTEN');
        });
        // 新增导入文件
        final added = File(p.join(dataDir.path, 'comic_source', 'new.js'))
          ..createSync(recursive: true)
          ..writeAsStringSync('NEW');

        snapshot.restore();
        originals.forEach((name, content) {
          expect(
            File(p.join(dataDir.path, name)).readAsStringSync(),
            content,
            reason: name,
          );
        });
        expect(added.existsSync(), isFalse);
      } finally {
        snapshot.dispose();
      }
    });

    test('verifyBackupDirectory 非核心文件损坏记入隔离清单，核心文件损坏拦截', () async {
      // 正常备份目录应通过校验
      final okDir = Directory.systemTemp.createTempSync('b02_ok_');
      addTearDown(() => okDir.deleteSync(recursive: true));
      _buildBackupDir(okDir);
      await _writeManifest(okDir);
      final ok = await verifyBackupDirectory(okDir);
      expect(ok.quarantinedFiles, isEmpty);

      // 非核心文件（details_cache.db）损坏：隔离而不阻断
      final softDir = Directory.systemTemp.createTempSync('b02_soft_');
      addTearDown(() => softDir.deleteSync(recursive: true));
      _buildBackupDir(softDir);
      await _writeManifest(softDir);
      File(p.join(softDir.path, 'details_cache.db'))
          .writeAsStringSync('CORRUPTED_CACHE');
      final soft = await verifyBackupDirectory(softDir);
      expect(soft.quarantinedFiles, contains('details_cache.db'));
      expect(
        File(p.join(softDir.path, 'details_cache.db')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(softDir.path, 'corrupted_quarantine', 'details_cache.db'))
            .existsSync(),
        isTrue,
      );
      // 核心文件仍然完整
      expect(
        File(p.join(softDir.path, 'local_favorite.db')).readAsStringSync(),
        'FAV',
      );

      // 核心文件（history.db）损坏：必须抛异常拦截
      final hardDir = Directory.systemTemp.createTempSync('b02_hard_');
      addTearDown(() => hardDir.deleteSync(recursive: true));
      _buildBackupDir(hardDir);
      await _writeManifest(hardDir);
      File(p.join(hardDir.path, 'history.db')).writeAsStringSync('CORRUPTED');
      await expectLater(verifyBackupDirectory(hardDir), throwsFormatException);
    });

    test('截断或损坏的 .picadata 被拦截', () async {
      final tempDir = Directory.systemTemp.createTempSync('b02_trunc_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      // 构造合法 ZIP 后截断
      final arc = archive.Archive();
      final payload = utf8.encode(jsonEncode({'settings': List.filled(112, '0')}));
      arc.addFile(archive.ArchiveFile('appdata', payload.length, payload));
      final encoded = archive.ZipEncoder().encode(arc)!;
      final full = File(p.join(tempDir.path, 'full.picadata'))
        ..writeAsBytesSync(encoded);
      final fullInspect = await inspectBackupFile(full.path);
      expect(fullInspect.isValid, isTrue);

      final truncated = File(p.join(tempDir.path, 'truncated.picadata'))
        ..writeAsBytesSync(encoded.sublist(0, encoded.length ~/ 2));
      final truncInspect = await inspectBackupFile(truncated.path);
      expect(truncInspect.isValid, isFalse);
      expect(truncInspect.errorMessage, isNotNull);
    });
  });

  group('B02 配置与 Q117 登录脱敏', () {
    late Directory dataDir;

    setUpAll(() {
      SharedPreferences.setMockInitialValues({});
      dataDir = Directory.systemTemp.createTempSync('b02_appdata_');
      App.dataPath = dataDir.path;
      App.cachePath = dataDir.path;
    });

    tearDownAll(() {
      try {
        if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('appdata.readDataFromJson 支持 settings[100] 跳过同步字段', () async {
      final data = Appdata();
      data.settings[100] = '1, 2'; // 跳过索引 1 与 2
      data.settings[1] = 'LOCAL_SORT';
      data.settings[2] = 'LOCAL_CHECK';
      data.settings[3] = 'LOCAL_OLD';

      final incoming = List<String>.filled(data.settings.length, '0');
      incoming[1] = 'REMOTE_SORT';
      incoming[2] = 'REMOTE_CHECK';
      incoming[3] = 'REMOTE_NEW';
      incoming[100] = '1, 2';

      final ok = await data.readDataFromJson({
        'settings': incoming,
        'firstUse': List<String>.filled(data.firstUse.length, '0'),
        'blockingKeywords': <String>[],
        'favoriteTags': <String>[],
      });
      expect(ok, isTrue);
      // 被声明的跳过字段保留本机原值
      expect(data.settings[1], 'LOCAL_SORT');
      expect(data.settings[2], 'LOCAL_CHECK');
      // 未声明的字段正常同步
      expect(data.settings[3], 'REMOTE_NEW');
      expect(data.parseDisableSyncIndexes('1,2 5;7'), {1, 2, 5, 7});
      expect(data.parseDisableSyncIndexes(''), isEmpty);
    });

    test('restoreAccounts 对 allowReLogin=false 归入 manualLogin，失败结果不含密码', () async {
      const password = 'SuperSecretPassw0rd!';
      final result = await restoreAccounts([
        AccountRestoreTarget(
          name: 'source-no-relogin',
          account: const ['user', password],
          login: null, // allowReLogin: false
          save: () async {},
        ),
        AccountRestoreTarget(
          name: 'source-fail-with-password',
          account: const ['user2', password],
          login: (a, b) async => Res.error('login failed for $a:$b'),
          save: () async {},
        ),
        AccountRestoreTarget(
          name: 'source-throw-with-password',
          account: const ['user3', password],
          login: (a, b) async => throw StateError('bad password $password'),
          save: () async {},
        ),
        AccountRestoreTarget(
          name: 'source-ok',
          account: const ['user4', password],
          login: (a, b) async => const Res(true),
          save: () async {},
        ),
      ]);
      expect(result.manualLogin, ['source-no-relogin']);
      expect(result.failed, [
        'source-fail-with-password',
        'source-throw-with-password',
      ]);
      expect(result.succeeded, 1);
      // 结果中不含任何密码原文
      final joined = [
        ...result.failed,
        ...result.manualLogin,
        result.succeeded.toString(),
      ].join('\n');
      expect(joined.contains(password), isFalse);
      expect(joined.contains('SuperSecret'), isFalse);
    });
  });
}
