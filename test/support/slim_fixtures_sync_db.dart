import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:sqlite3/sqlite3.dart';

/// 收藏同步测试用内存库，schema 与生产旧版收藏表及墓碑表一致。
Database createFavoriteDb() {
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

void addFavoriteFolder(Database db, String folder, [int order = 0]) {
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

void insertFav(
  Database db,
  String folder, {
  required String target,
  required String name,
  int type = 0,
  required String time,
}) {
  addFavoriteFolder(db, folder);
  db.execute('''
    INSERT OR REPLACE INTO ${quoteSqlIdent(folder)}
      (target, name, author, type, tags, cover_path, time, display_order)
    VALUES (?, ?, 'author', ?, 'tag1', 'https://example.com/c.jpg', ?, 0);
  ''', [target, name, type, time]);
}

/// 历史同步测试用内存库，schema 与生产旧版历史表及墓碑表一致。
Database createHistoryDb() {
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
