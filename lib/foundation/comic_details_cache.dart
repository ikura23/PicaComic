import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';

/// Device-local cache of the latest comic details returned by a source.
/// Tags, chapter names and chapter groups can be restored synchronously without
/// another source request. The cache is included in local data backups.
class ComicDetailsCache {
  static ComicDetailsCache? _instance;

  factory ComicDetailsCache() =>
      _instance ??= ComicDetailsCache._open('${App.dataPath}/details_cache.db');

  @visibleForTesting
  static ComicDetailsCache openForTesting(String path) =>
      ComicDetailsCache._open(path);

  @visibleForTesting
  static int maxEntries = 2000;

  late final Database _db;

  /// 维护期（备份导入/替换数据库）是否已协同暂停连接。
  bool _maintenanceClosed = false;

  /// 维护期访问时是否已自动重连。
  bool get isClosed => _maintenanceClosed;

  ComicDetailsCache._open(String path) {
    _db = openSqliteDatabase(path);
    _db.execute('''
      CREATE TABLE IF NOT EXISTS details_cache (
        source_key TEXT NOT NULL,
        comic_id TEXT NOT NULL,
        data TEXT NOT NULL,
        time INTEGER NOT NULL,
        PRIMARY KEY (source_key, comic_id)
      );
    ''');
    _prune();
  }

  /// 备份导入/替换数据库前协同关闭连接，消除主线程长连接与子 Isolate checkpoint 的锁冲突。
  /// 后续首次访问会自动重开连接。
  void closeForMaintenance() {
    if (_maintenanceClosed) return;
    _maintenanceClosed = true;
    _disposeConnection();
  }

  /// 仅当缓存实例已存在时协同关闭连接，避免无谓创建新实例/文件。
  static void closeExistingForMaintenance() {
    final inst = _instance;
    if (inst != null) {
      inst.closeForMaintenance();
    }
  }

  void close() {
    _maintenanceClosed = false;
    _disposeConnection();
  }

  void _disposeConnection() {
    try {
      _db.dispose();
    } catch (_) {
      // 连接可能已关闭
    }
    if (identical(_instance, this)) _instance = null;
  }

  static bool isCacheable(String sourceKey) => sourceKey != 'local';

  ComicInfoData? find(String sourceKey, String comicId) {
    if (!isCacheable(sourceKey)) return null;
    try {
      final rows = _db.select(
        'SELECT data FROM details_cache WHERE source_key = ? AND comic_id = ?;',
        [sourceKey, comicId],
      );
      if (rows.isEmpty) return null;
      final details = ComicInfoData.fromJson(
        jsonDecode(rows.first[0] as String) as Map<String, dynamic>,
      );
      _db.execute(
        'UPDATE details_cache SET time = ? '
        'WHERE source_key = ? AND comic_id = ?;',
        [DateTime.now().millisecondsSinceEpoch, sourceKey, comicId],
      );
      return details;
    } catch (e) {
      try {
        _db.execute(
          'DELETE FROM details_cache WHERE source_key = ? AND comic_id = ?;',
          [sourceKey, comicId],
        );
      } catch (_) {}
      Log.warning('ComicDetailsCache', 'Dropped bad cache entry: $e');
      return null;
    }
  }

  void update(String sourceKey, String comicId, ComicInfoData details) {
    if (!isCacheable(sourceKey)) return;
    try {
      final encoded = jsonEncode(details.toJson());
      final rows = _db.select(
        'SELECT data FROM details_cache WHERE source_key = ? AND comic_id = ?;',
        [sourceKey, comicId],
      );
      if (rows.isNotEmpty && rows.first[0] == encoded) return;
      _db.execute(
        'INSERT OR REPLACE INTO details_cache '
        '(source_key, comic_id, data, time) VALUES (?, ?, ?, ?);',
        [sourceKey, comicId, encoded, DateTime.now().millisecondsSinceEpoch],
      );
    } catch (e) {
      Log.warning('ComicDetailsCache', 'Cache write failed: $e');
    }
  }

  /// 只读批量导出详情缓存中的作者与标签索引，供历史记录模糊搜索补齐老记录（不修改 LRU 时间戳）。
  Map<String, ({String author, List<String> tags})> readAllSearchIndex() {
    final result = <String, ({String author, List<String> tags})>{};
    try {
      final rows = _db.select('SELECT comic_id, data FROM details_cache;');
      for (final row in rows) {
        final comicId = row[0]?.toString() ?? '';
        final rawJson = row[1]?.toString() ?? '';
        if (comicId.isEmpty || rawJson.isEmpty) continue;
        try {
          final map = jsonDecode(rawJson) as Map<String, dynamic>;
          final author = (map['subTitle'] ?? '').toString().trim();
          final tags = <String>[];
          final rawTags = map['tags'];
          if (rawTags is Map) {
            for (final entry in rawTags.entries) {
              final ns = entry.key.toString().trim();
              final val = entry.value;
              if (val is List) {
                for (final item in val) {
                  final t = item.toString().trim();
                  if (t.isEmpty) continue;
                  tags.add(ns.isEmpty ? t : '$ns:$t');
                }
              }
            }
          }
          if (author.isNotEmpty || tags.isNotEmpty) {
            result[comicId] = (author: author, tags: tags);
          }
        } catch (_) {}
      }
    } catch (_) {}
    return result;
  }

  void _prune() {
    try {
      final count =
          _db.select('SELECT COUNT(*) FROM details_cache;').first[0] as int;
      final excess = count - maxEntries;
      if (excess <= 0) return;
      _db.execute(
        'DELETE FROM details_cache WHERE rowid IN ('
        'SELECT rowid FROM details_cache ORDER BY time ASC, rowid ASC LIMIT ?'
        ');',
        [excess],
      );
    } catch (_) {}
  }
}
