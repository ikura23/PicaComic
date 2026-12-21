import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/webdav_premerge.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

late Directory _root;

void _removeSqliteSidecars(String path) {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final file = File('$path$suffix');
    if (file.existsSync()) file.deleteSync();
  }
}

void _checkpoint(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readWrite);
  try {
    db.execute('PRAGMA wal_checkpoint(TRUNCATE);');
  } finally {
    db.dispose();
  }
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
  String path,
  List<({String target, String title, int time})> items,
) {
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
        max_page INT,
        tags TEXT,
        scroll_offset REAL DEFAULT 0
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
        title TEXT NOT NULL,
        cover TEXT NOT NULL,
        ep INTEGER NOT NULL,
        page INTEGER NOT NULL,
        other TEXT NOT NULL,
        added_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (id, ep, page)
      );
    ''');
    db.execute('''
      CREATE TABLE image_favorite_tombstones (
        id TEXT NOT NULL,
        ep INTEGER NOT NULL,
        page INTEGER NOT NULL,
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY (id, ep, page)
      );
    ''');
    for (final item in items) {
      db.execute('''
        INSERT OR REPLACE INTO history
          (target, title, subtitle, cover, time, type, ep, page,
           readEpisode, max_page, tags, scroll_offset)
        VALUES (?, ?, '', 'cover', ?, 0, 1, 1, '1', 10, '', 0);
      ''', [item.target, item.title, item.time]);
    }
  } finally {
    db.dispose();
  }
}

Set<String> _favoriteTargets(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readWrite);
  try {
    return db
        .select('SELECT target FROM "默认";')
        .map((row) => row['target'].toString())
        .toSet();
  } finally {
    db.dispose();
  }
}

Set<String> _historyTargets(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readWrite);
  try {
    return db
        .select('SELECT target FROM history;')
        .map((row) => row['target'].toString())
        .toSet();
  } finally {
    db.dispose();
  }
}

Future<void> _initLocalData({
  required List<({String target, String name, String time})> favorites,
  required List<({String target, String title, int time})> histories,
}) async {
  final favoritePath = p.join(_root.path, 'local_favorite.db');
  final historyPath = p.join(_root.path, 'history.db');
  _writeFavoriteDb(favoritePath, favorites);
  _writeHistoryDb(historyPath, histories);
  await HistoryManager().init();
  await LocalFavoritesManager().init();
  _checkpoint(favoritePath);
  _checkpoint(historyPath);
  _removeSqliteSidecars(favoritePath);
  _removeSqliteSidecars(historyPath);
}

Future<File> _buildBackup({
  required int version,
  required List<int> favoriteDbBytes,
  required List<int> historyDbBytes,
}) async {
  final stage = Directory(p.join(_root.path, 'backup_stage'));
  if (stage.existsSync()) stage.deleteSync(recursive: true);
  stage.createSync(recursive: true);
  final settings = List<String>.filled(120, '0');
  settings[1] = 'BACKUP_SETTING';
  settings[46] = '$version';
  final appdataFile = File(p.join(stage.path, 'appdata'))
    ..writeAsStringSync(jsonEncode({'backupFormat': 1, 'settings': settings}));
  final favoriteFile = File(p.join(stage.path, 'local_favorite.db'))
    ..writeAsBytesSync(favoriteDbBytes);
  final historyFile = File(p.join(stage.path, 'history.db'))
    ..writeAsBytesSync(historyDbBytes);
  final manifest = await buildBackupManifest({
    'appdata': appdataFile,
    'local_favorite.db': favoriteFile,
    'history.db': historyFile,
  });
  final manifestFile = File(p.join(stage.path, backupManifestName))
    ..writeAsStringSync(jsonEncode(manifest));
  final archiveFile = archive.Archive();
  for (final file in [
    appdataFile,
    favoriteFile,
    historyFile,
    manifestFile,
  ]) {
    final bytes = file.readAsBytesSync();
    archiveFile.addFile(
      archive.ArchiveFile(p.basename(file.path), bytes.length, bytes),
    );
  }
  final out = File(p.join(_root.path, '$version.picadata'));
  out.writeAsBytesSync(archive.ZipEncoder().encode(archiveFile)!, flush: true);
  return out;
}

Future<File> _buildValidBackup() async {
  final remoteFavoritePath = p.join(_root.path, 'backup_favorite.db');
  final remoteHistoryPath = p.join(_root.path, 'backup_history.db');
  _writeFavoriteDb(remoteFavoritePath, [
    (
      target: 'remote_b',
      name: 'Remote B',
      time: '2026-12-01 11:00:00',
    ),
  ]);
  _writeHistoryDb(remoteHistoryPath, [
    (target: 'remote_h', title: 'Remote H', time: 2000),
  ]);
  return _buildBackup(
    version: 90,
    favoriteDbBytes: File(remoteFavoritePath).readAsBytesSync(),
    historyDbBytes: File(remoteHistoryPath).readAsBytesSync(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    _root = Directory.systemTemp.createTempSync('pica_recovery9_');
    App.dataPath = _root.path;
    App.cachePath = _root.path;
  });

  tearDownAll(() {
    if (_root.existsSync()) {
      _root.deleteSync(recursive: true);
    }
  });

  setUp(() {
    for (final entity in _root.listSync()) {
      entity.deleteSync(recursive: true);
    }
    appdata.settings[46] = '100';
    appdata.settings[1] = 'LOCAL_SETTING';
  });

  test('第二库（本机 history.db）损坏时在写收藏前阻断，避免部分生效', () async {
    await _initLocalData(
      favorites: [
        (
          target: 'local_a',
          name: 'Local A',
          time: '2026-12-01 10:00:00',
        ),
      ],
      histories: [(target: 'local_h', title: 'Local H', time: 1000)],
    );
    final backup = await _buildValidBackup();

    final historyPath = p.join(_root.path, 'history.db');
    _checkpoint(historyPath);
    _removeSqliteSidecars(historyPath);
    File(historyPath).writeAsBytesSync(
      List<int>.filled(8192, 0x42),
      flush: true,
    );

    final merged = await mergeOlderWebDavBackup(
      backup.path,
      90,
      () => true,
    );
    expect(merged, isFalse);
    expect(
      _favoriteTargets(p.join(_root.path, 'local_favorite.db')),
      {'local_a'},
    );
  });

  test('第二库（本机 history.db）结构异常时在写收藏前阻断', () async {
    await _initLocalData(
      favorites: [
        (
          target: 'local_a',
          name: 'Local A',
          time: '2026-12-01 10:00:00',
        ),
      ],
      histories: [(target: 'local_h', title: 'Local H', time: 1000)],
    );
    final backup = await _buildValidBackup();

    final historyPath = p.join(_root.path, 'history.db');
    _checkpoint(historyPath);
    _removeSqliteSidecars(historyPath);
    File(historyPath).deleteSync();
    final malformed = sqlite3.open(historyPath);
    try {
      malformed.execute('CREATE TABLE history (target TEXT PRIMARY KEY);');
    } finally {
      malformed.dispose();
    }

    final merged = await mergeOlderWebDavBackup(
      backup.path,
      90,
      () => true,
    );
    expect(merged, isFalse);
    expect(
      _favoriteTargets(p.join(_root.path, 'local_favorite.db')),
      {'local_a'},
    );
    expect(_historyTargets(historyPath), isEmpty);
  });

  test('备份中的第二库（history.db）结构异常时在写收藏前阻断', () async {
    await _initLocalData(
      favorites: [
        (
          target: 'local_a',
          name: 'Local A',
          time: '2026-12-01 10:00:00',
        ),
      ],
      histories: [(target: 'local_h', title: 'Local H', time: 1000)],
    );
    final remoteFavoritePath = p.join(_root.path, 'backup_favorite.db');
    _writeFavoriteDb(remoteFavoritePath, [
      (
        target: 'remote_b',
        name: 'Remote B',
        time: '2026-12-01 11:00:00',
      ),
    ]);
    final malformedHistoryPath = p.join(_root.path, 'backup_bad_history.db');
    final malformed = sqlite3.open(malformedHistoryPath);
    try {
      malformed.execute('CREATE TABLE history (target TEXT PRIMARY KEY);');
    } finally {
      malformed.dispose();
    }
    final backup = await _buildBackup(
      version: 90,
      favoriteDbBytes: File(remoteFavoritePath).readAsBytesSync(),
      historyDbBytes: File(malformedHistoryPath).readAsBytesSync(),
    );

    final merged = await mergeOlderWebDavBackup(
      backup.path,
      90,
      () => true,
    );
    expect(merged, isFalse);
    expect(
      _favoriteTargets(p.join(_root.path, 'local_favorite.db')),
      {'local_a'},
    );
    expect(
      _historyTargets(p.join(_root.path, 'history.db')),
      {'local_h'},
    );
  });

  test('两库均正常时完成收藏与历史增量合并且不改本机设置', () async {
    await _initLocalData(
      favorites: [
        (
          target: 'local_a',
          name: 'Local A',
          time: '2026-12-01 10:00:00',
        ),
      ],
      histories: [(target: 'local_h', title: 'Local H', time: 1000)],
    );
    final backup = await _buildValidBackup();

    final merged = await mergeOlderWebDavBackup(
      backup.path,
      90,
      () => true,
    );
    expect(merged, isTrue);
    expect(
      _favoriteTargets(p.join(_root.path, 'local_favorite.db')),
      {'local_a', 'remote_b'},
    );
    expect(
      _historyTargets(p.join(_root.path, 'history.db')),
      {'local_h', 'remote_h'},
    );
    expect(appdata.settings[1], 'LOCAL_SETTING');
  });
}
