import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart' show DioException;
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:sqlite3/sqlite3.dart';

/// 本地收藏库中的内部元数据表（不是用户收藏夹名称）。
const Set<String> kLocalFavoriteMetaTables = {
  'folder_sync',
  'folder_order',
  'favorite_tombstones',
  'folder_tombstones',
};

/// 确保本地收藏库包含墓碑元数据表。
void ensureFavoriteTombstoneTables(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS favorite_tombstones (
      folder TEXT NOT NULL,
      target TEXT NOT NULL,
      type TEXT NOT NULL,
      deleted_at INTEGER NOT NULL,
      PRIMARY KEY (folder, target, type)
    );
  ''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS folder_tombstones (
      folder TEXT PRIMARY KEY,
      deleted_at INTEGER NOT NULL
    );
  ''');
}

/// 确保历史库包含删除墓碑表。
void ensureHistoryTombstoneTable(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS history_tombstones (
      target TEXT PRIMARY KEY,
      deleted_at INTEGER NOT NULL
    );
  ''');
}

/// 确保历史库包含图片收藏删除墓碑表（与 `history.db` 同库）。
void ensureImageFavoriteTombstoneTable(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS image_favorite_tombstones (
      id TEXT NOT NULL,
      ep INTEGER NOT NULL,
      page INTEGER NOT NULL,
      deleted_at INTEGER NOT NULL,
      PRIMARY KEY (id, ep, page)
    );
  ''');
}

/// 确保历史库包含图片收藏表及其重收藏时间列。
///
/// `added_at` 为兼容旧库而增量补充的非破坏性列：旧记录默认值为 0，
/// 无法区分记录产生时间时仍按远端墓碑优先处理，避免破坏合法删除。
void ensureImageFavoriteTable(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS image_favorites (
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
  final columns = db
      .select('PRAGMA table_info(image_favorites);')
      .map((row) => row['name'].toString())
      .toSet();
  if (!columns.contains('added_at')) {
    db.execute(
      'ALTER TABLE image_favorites '
      'ADD COLUMN added_at INTEGER NOT NULL DEFAULT 0;',
    );
  }
  ensureImageFavoriteTombstoneTable(db);
}

/// 在本地重收藏图片前清除同键旧墓碑，并返回用于写入 `added_at` 的时间戳。
///
/// 同一数据库内同时存在旧墓碑和重收藏记录时，说明本地删除后已经再次收藏，
/// 旧墓碑（含因时钟偏差被钳位的墓碑）不应继续覆盖本次重收藏。
int prepareImageFavoriteReaddTimestamp(
  Database db,
  String id,
  int ep,
  int page,
  int nowMs,
) {
  ensureImageFavoriteTable(db);
  var stamp = nowMs;
  for (final row in db.select(
    'SELECT deleted_at FROM image_favorite_tombstones '
    'WHERE id = ? AND ep = ? AND page = ?;',
    [id, ep, page],
  )) {
    final ts = (row['deleted_at'] as num?)?.toInt() ?? 0;
    if (ts > 0) {
      final candidate = _imageFavoriteTimestampAfter(ts, nowMs);
      if (candidate > stamp) {
        stamp = candidate;
      }
    }
  }
  for (final row in db.select(
    'SELECT added_at FROM image_favorites '
    'WHERE id = ? AND ep = ? AND page = ?;',
    [id, ep, page],
  )) {
    final ts = (row['added_at'] as num?)?.toInt() ?? 0;
    if (ts > 0) {
      final sanitized = _sanitizeImageFavoriteAddedAt(ts, nowMs);
      if (sanitized > stamp) {
        stamp = sanitized;
      }
    }
  }
  db.execute(
    'DELETE FROM image_favorite_tombstones '
    'WHERE id = ? AND ep = ? AND page = ?;',
    [id, ep, page],
  );
  return stamp;
}

/// 本地删除图片收藏时使用的删除时间戳。
///
/// 同毫秒或系统时间回拨时也必须严格大于已有收藏时间/旧墓碑时间，
/// 同时将生成的未来偏差限制在同步时钟偏差上限内，避免保留无限未来值。
int nextImageFavoriteDeleteTimestamp(
  Database db,
  String id,
  int ep,
  int page,
  int nowMs,
) {
  ensureImageFavoriteTable(db);
  var stamp = nowMs;
  void bump(int raw) {
    if (raw <= 0) return;
    final candidate = _imageFavoriteTimestampAfter(raw, nowMs);
    if (candidate > stamp) {
      stamp = candidate;
    }
  }

  for (final row in db.select(
    'SELECT added_at FROM image_favorites '
    'WHERE id = ? AND ep = ? AND page = ?;',
    [id, ep, page],
  )) {
    bump((row['added_at'] as num?)?.toInt() ?? 0);
  }
  for (final row in db.select(
    'SELECT deleted_at FROM image_favorite_tombstones '
    'WHERE id = ? AND ep = ? AND page = ?;',
    [id, ep, page],
  )) {
    bump((row['deleted_at'] as num?)?.toInt() ?? 0);
  }
  return stamp;
}

const int _imageFavoriteMaxFutureSkewMs = 300000;

int _sanitizeImageFavoriteAddedAt(int raw, int nowMs) {
  if (raw <= 0) return 0;
  return clampSyncTimestamp(
    raw,
    nowMs,
    maxFutureSkewMs: _imageFavoriteMaxFutureSkewMs,
  );
}

/// 严格晚于 [ts] 且不超过允许未来偏差的有界时间戳（[ts] <= 0 时返回 0）。
int _imageFavoriteTimestampAfter(int ts, int nowMs) {
  if (ts <= 0) return 0;
  final clamped = clampSyncTimestamp(
    ts,
    nowMs,
    maxFutureSkewMs: _imageFavoriteMaxFutureSkewMs,
  );
  final limit = nowMs + _imageFavoriteMaxFutureSkewMs + 1;
  return clamped >= limit ? limit : clamped + 1;
}

int _scaleTimestamp(num value) => value < 100000000000
    ? (value * 1000).round()
    : value.round();

/// 解析收藏条目 `time` 字段为毫秒时间戳。
/// 兼容 `yyyy-MM-dd HH:mm:ss`、`yyyy-MM-dd HH:mm:ss.SSS`、纯整数秒/毫秒与小数秒时间戳。
int parseFavoriteTimeMillis(Object? rawTime) {
  if (rawTime == null) return 0;
  if (rawTime is num) return _scaleTimestamp(rawTime);
  final text = rawTime.toString().trim();
  if (text.isEmpty) return 0;
  final asInt = int.tryParse(text);
  if (asInt != null) return _scaleTimestamp(asInt);
  // 兼容秒级小数时间戳（如 1700000000.123）
  final asDouble = double.tryParse(text);
  if (asDouble != null && asDouble > 0) return _scaleTimestamp(asDouble);
  final normalized = text.contains(' ') ? text.replaceFirst(' ', 'T') : text;
  final parsed = DateTime.tryParse(normalized);
  if (parsed != null) {
    return parsed.millisecondsSinceEpoch;
  }
  // 兜底解析 `yyyy-MM-dd HH:mm:ss.SSS` 等带毫秒格式
  final match = RegExp(
    r'^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?$',
  ).firstMatch(text);
  if (match != null) {
    final ms = match.group(7) == null
        ? 0
        : int.parse(match.group(7)!.padRight(3, '0').substring(0, 3));
    return DateTime(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
      ms,
    ).millisecondsSinceEpoch;
  }
  return 0;
}

/// 多设备时钟偏差保护：将异常超前本机墙钟的同步时间戳钳位至 `nowMs + maxFutureSkewMs`，
/// 避免某台设备时钟拨快后永久压制其他设备的正常修改。
int clampSyncTimestamp(int ts, int nowMs, {int maxFutureSkewMs = 300000}) {
  if (ts <= 0) return ts;
  final limit = nowMs + maxFutureSkewMs;
  return ts > limit ? limit : ts;
}

Map<String, int> _collectTombstones(
  Database localDb,
  Database? remoteDb,
  String table,
  int nowMs,
  String Function(Row row) keyOf,
) {
  final result = <String, int>{};
  void collect(Database db) {
    for (final row in db.select('SELECT * FROM $table;')) {
      final key = keyOf(row);
      final ts = clampSyncTimestamp(
        (row['deleted_at'] as num?)?.toInt() ?? 0,
        nowMs,
      );
      result[key] = max(result[key] ?? 0, ts);
    }
  }

  collect(localDb);
  if (remoteDb != null) collect(remoteDb);
  return result;
}

/// 合并结果统计。
class SyncMergeStats {
  const SyncMergeStats({
    this.added = 0,
    this.updated = 0,
    this.deleted = 0,
    this.skipped = 0,
  });

  final int added;
  final int updated;
  final int deleted;
  final int skipped;

  @override
  String toString() =>
      'SyncMergeStats(added: $added, updated: $updated, deleted: $deleted, skipped: $skipped)';
}

List<String> _listFavoriteFolders(Database db) {
  final rows = db.select("SELECT name FROM sqlite_master WHERE type='table';");
  return [
    for (final row in rows)
      if (!kLocalFavoriteMetaTables.contains(row['name'] as String) &&
          !(row['name'] as String).startsWith('sqlite_'))
        row['name'] as String,
  ];
}

/// 对 SQLite 标识符（表名/收藏夹名）进行安全双引号转义，防止名称含 `"` 导致 SQL 语法错误。
String quoteSqlIdent(String name) => '"${name.replaceAll('"', '""')}"';

void _ensureFolderTable(Database db, String folder) {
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
      last_update_time INTEGER DEFAULT NULL,
      has_new_update INTEGER DEFAULT 0,
      last_check_time INTEGER DEFAULT NULL,
      PRIMARY KEY (target, type)
    );
  ''');
}

/// 将远端收藏库 [remoteDb] 按 LWW + 墓碑并集规则增量合并进本地收藏库 [localDb]。
///
/// 合并规则：
/// 1. 合并双端 `favorite_tombstones` 与 `folder_tombstones`（同主键取较大 `deleted_at`）；
/// 2. 文件夹若存在晚于其所有条目的文件夹墓碑，则删除且不复活；
/// 3. 单条收藏若存在 `deleted_at > itemTime` 的墓碑，则删除且不复活；
/// 4. 否则取两端并集（同一 `(folder, target, type)` 取时间更新者）。
SyncMergeStats mergeLocalFavoritesDatabase(Database localDb, Database remoteDb) {
  ensureFavoriteTombstoneTables(localDb);

  final remoteTables = remoteDb
      .select("SELECT name FROM sqlite_master WHERE type='table';")
      .map((r) => r['name'] as String)
      .toSet();

  // 1. 合并条目墓碑（应用时钟偏差钳位，避免超前墙钟墓碑永久压制其他设备）
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  String itemKey(String folder, String target, String type) =>
      '$folder\u0000$target\u0000$type';
  final itemTombstones = _collectTombstones(
    localDb,
    remoteTables.contains('favorite_tombstones') ? remoteDb : null,
    'favorite_tombstones',
    nowMs,
    (row) => itemKey(
      row['folder'].toString(),
      row['target'].toString(),
      row['type'].toString(),
    ),
  );

  // 2. 合并文件夹墓碑
  final folderTombstones = _collectTombstones(
    localDb,
    remoteTables.contains('folder_tombstones') ? remoteDb : null,
    'folder_tombstones',
    nowMs,
    (row) => row['folder'].toString(),
  );

  // 3. 收集两端所有文件夹及其条目
  final localFolders = _listFavoriteFolders(localDb).toSet();
  final remoteFolders = _listFavoriteFolders(remoteDb).toSet();
  final allFolders = <String>{...localFolders, ...remoteFolders};

  int added = 0;
  int updated = 0;
  int deleted = 0;
  int skipped = 0;

  runSqliteTransaction(localDb, () {
    // 写回合并后的墓碑表
    final itemTombStmt = localDb.prepare('''
      INSERT OR REPLACE INTO favorite_tombstones (folder, target, type, deleted_at)
      VALUES (?, ?, ?, ?);
    ''');
    try {
      for (final entry in itemTombstones.entries) {
        final parts = entry.key.split('\u0000');
        if (parts.length == 3) {
          itemTombStmt.execute([parts[0], parts[1], parts[2], entry.value]);
        }
      }
    } finally {
      itemTombStmt.dispose();
    }

    final folderTombStmt = localDb.prepare('''
      INSERT OR REPLACE INTO folder_tombstones (folder, deleted_at)
      VALUES (?, ?);
    ''');
    try {
      for (final entry in folderTombstones.entries) {
        folderTombStmt.execute([entry.key, entry.value]);
      }
    } finally {
      folderTombStmt.dispose();
    }

    // 读取远端 folder_order 作为新文件夹默认排序参考
    final remoteOrder = <String, int>{};
    if (remoteTables.contains('folder_order')) {
      for (final row in remoteDb.select('SELECT * FROM folder_order;')) {
        remoteOrder[row['folder_name'].toString()] =
            (row['order_value'] as num?)?.toInt() ?? 0;
      }
    }

    for (final folder in allFolders) {
      final quotedFolder = quoteSqlIdent(folder);
      final localRows = <String, Map<String, Object?>>{};
      if (localFolders.contains(folder)) {
        for (final row in localDb.select('SELECT * FROM $quotedFolder;')) {
          final key = '${row['target']}\u0000${row['type']}';
          localRows[key] = Map<String, Object?>.from(row);
        }
      }
      final remoteRows = <String, Map<String, Object?>>{};
      if (remoteFolders.contains(folder)) {
        for (final row in remoteDb.select('SELECT * FROM $quotedFolder;')) {
          final key = '${row['target']}\u0000${row['type']}';
          remoteRows[key] = Map<String, Object?>.from(row);
        }
      }

      final folderDelTs = folderTombstones[folder] ?? 0;
      final mergedKeys = <String>{...localRows.keys, ...remoteRows.keys};
      int maxSurvivingItemTs = 0;
      final surviving = <String, Map<String, Object?>>{};

      for (final k in mergedKeys) {
        final localRow = localRows[k];
        final remoteRow = remoteRows[k];
        final target = (localRow ?? remoteRow)!['target'].toString();
        final typeStr = (localRow ?? remoteRow)!['type'].toString();
        final localTs = localRow == null
            ? -1
            : clampSyncTimestamp(
                parseFavoriteTimeMillis(localRow['time']),
                nowMs,
              );
        final remoteTs = remoteRow == null
            ? -1
            : clampSyncTimestamp(
                parseFavoriteTimeMillis(remoteRow['time']),
                nowMs,
              );
        final winnerRow =
            (remoteRow != null && remoteTs > localTs) ? remoteRow : (localRow ?? remoteRow)!;
        final winnerTs = max(localTs, remoteTs);

        final effectiveDelTs =
            max(itemTombstones[itemKey(folder, target, typeStr)] ?? 0, folderDelTs);
        if (effectiveDelTs > 0 && effectiveDelTs > winnerTs) {
          if (localRow != null) {
            deleted++;
          } else {
            skipped++;
          }
          continue;
        }
        surviving[k] = winnerRow;
        if (winnerTs > maxSurvivingItemTs) {
          maxSurvivingItemTs = winnerTs;
        }
      }

      // 若文件夹被删除且没有任何晚于删除时间的新增条目，则连同文件夹一起清理，避免空壳复活
      if (folderDelTs > 0 && surviving.isEmpty) {
        if (localFolders.contains(folder)) {
          localDb.execute('DROP TABLE IF EXISTS $quotedFolder;');
          localDb.execute(
            'DELETE FROM folder_order WHERE folder_name = ?;',
            [folder],
          );
          localDb.execute(
            'DELETE FROM folder_sync WHERE folder_name = ?;',
            [folder],
          );
        }
        continue;
      }

      if (!localFolders.contains(folder)) {
        _ensureFolderTable(localDb, folder);
        localDb.execute(
          'INSERT OR IGNORE INTO folder_order (folder_name, order_value) VALUES (?, ?);',
          [folder, remoteOrder[folder] ?? 0],
        );
      }

      // 删除本地已被墓碑淘汰的条目
      for (final localKey in localRows.keys) {
        if (!surviving.containsKey(localKey)) {
          final row = localRows[localKey]!;
          localDb.execute(
            'DELETE FROM $quotedFolder WHERE target = ? AND type = ?;',
            [row['target'], row['type']],
          );
        }
      }

      // 插入或更新存活条目
      for (final entry in surviving.entries) {
        final localRow = localRows[entry.key];
        final winner = entry.value;
        if (localRow == null) {
          localDb.execute('''
            INSERT OR REPLACE INTO $quotedFolder
              (target, name, author, type, tags, cover_path, time, display_order)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
          ''', [
            winner['target'],
            winner['name'],
            winner['author'],
            winner['type'],
            winner['tags'],
            winner['cover_path'],
            winner['time'],
            winner['display_order'] ?? 0,
          ]);
          added++;
        } else if (!identical(winner, localRow)) {
          localDb.execute('''
            UPDATE $quotedFolder
            SET name = ?, author = ?, tags = ?, cover_path = ?, time = ?
            WHERE target = ? AND type = ?;
          ''', [
            winner['name'],
            winner['author'],
            winner['tags'],
            winner['cover_path'],
            winner['time'],
            winner['target'],
            winner['type'],
          ]);
          updated++;
        } else {
          skipped++;
        }
      }
    }
  });

  return SyncMergeStats(
    added: added,
    updated: updated,
    deleted: deleted,
    skipped: skipped,
  );
}

Set<int> _parseReadEpisodes(Object? raw) {
  final text = raw?.toString() ?? '';
  if (text.isEmpty) return <int>{};
  final result = <int>{};
  for (final part in text.split(',')) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final parsed = int.tryParse(trimmed);
    if (parsed != null) {
      result.add(parsed);
    }
  }
  return result;
}

/// 将远端历史库 [remoteDb] 按增量并集 + 删除墓碑规则合并进本地历史库 [localDb]。
///
/// 合并规则：
/// 1. 合并两端 `history_tombstones`（同 target 取较大 `deleted_at`）；
/// 2. 若 `deleted_at > max(local.time, remote.time)`，执行删除且不复活；
/// 3. 双端均有同本漫画时，`readEpisode` 做集合并集，阅读进度 `(ep, page, max_page)` 取较新时间。
SyncMergeStats mergeHistoryDatabase(Database localDb, Database remoteDb) {
  ensureHistoryTombstoneTable(localDb);
  ensureImageFavoriteTombstoneTable(localDb);

  final remoteTables = remoteDb
      .select("SELECT name FROM sqlite_master WHERE type='table';")
      .map((r) => r['name'] as String)
      .toSet();

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final tombstones = _collectTombstones(
    localDb,
    remoteTables.contains('history_tombstones') ? remoteDb : null,
    'history_tombstones',
    nowMs,
    (row) => row['target'].toString(),
  );

  final localCols = localDb
      .select('PRAGMA table_info(history);')
      .map((r) => r['name'].toString())
      .toSet();
  final localHasTags = localCols.contains('tags');
  final localHasScrollOffset = localCols.contains('scroll_offset');
  final remoteCols = remoteTables.contains('history')
      ? remoteDb
          .select('PRAGMA table_info(history);')
          .map((r) => r['name'].toString())
          .toSet()
      : <String>{};
  final remoteHasTags = remoteCols.contains('tags');
  final remoteHasScrollOffset = remoteCols.contains('scroll_offset');

  String mergeTagsJson(Object? rawLocal, Object? rawRemote) {
    List<String> decode(Object? raw) {
      final s = raw?.toString().trim() ?? '';
      if (s.isEmpty) return const [];
      if (s.startsWith('[')) {
        try {
          final parsed = jsonDecode(s);
          if (parsed is List) {
            return parsed.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
          }
        } catch (_) {}
      }
      return s.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    }

    final merged = <String>{...decode(rawLocal), ...decode(rawRemote)};
    return merged.isEmpty ? '' : jsonEncode(merged.toList());
  }

  final localRows = <String, Map<String, Object?>>{};
  for (final row in localDb.select('SELECT * FROM history;')) {
    localRows[row['target'].toString()] = Map<String, Object?>.from(row);
  }
  final remoteRows = <String, Map<String, Object?>>{};
  if (remoteTables.contains('history')) {
    for (final row in remoteDb.select('SELECT * FROM history;')) {
      remoteRows[row['target'].toString()] = Map<String, Object?>.from(row);
    }
  }

  final allTargets = <String>{...localRows.keys, ...remoteRows.keys};
  int added = 0;
  int updated = 0;
  int deleted = 0;
  int skipped = 0;

  runSqliteTransaction(localDb, () {
    final tombStmt = localDb.prepare('''
      INSERT OR REPLACE INTO history_tombstones (target, deleted_at)
      VALUES (?, ?);
    ''');
    try {
      for (final entry in tombstones.entries) {
        tombStmt.execute([entry.key, entry.value]);
      }
    } finally {
      tombStmt.dispose();
    }

    for (final target in allTargets) {
      final localRow = localRows[target];
      final remoteRow = remoteRows[target];
      final localTime = (localRow?['time'] as num?)?.toInt() ?? -1;
      final remoteTime = (remoteRow?['time'] as num?)?.toInt() ?? -1;
      final clampedLocalTime = localTime < 0
          ? localTime
          : clampSyncTimestamp(localTime, nowMs);
      final clampedRemoteTime = remoteTime < 0
          ? remoteTime
          : clampSyncTimestamp(remoteTime, nowMs);
      final latestTime = max(clampedLocalTime, clampedRemoteTime);
      final delTs = tombstones[target] ?? 0;

      if (delTs > 0 && delTs > latestTime) {
        if (localRow != null) {
          localDb.execute('DELETE FROM history WHERE target = ?;', [target]);
          deleted++;
        } else {
          skipped++;
        }
        continue;
      }

      if (localRow == null && remoteRow != null) {
        final insertColumns = <String>[
          'target',
          'title',
          'subtitle',
          'cover',
          'time',
          'type',
          'ep',
          'page',
          'readEpisode',
          'max_page',
          if (localHasTags) 'tags',
          if (localHasScrollOffset) 'scroll_offset',
        ];
        final insertValues = <Object?>[
          remoteRow['target'],
          remoteRow['title'],
          remoteRow['subtitle'],
          remoteRow['cover'],
          remoteRow['time'],
          remoteRow['type'],
          remoteRow['ep'],
          remoteRow['page'],
          remoteRow['readEpisode'] ?? '',
          remoteRow['max_page'],
          if (localHasTags) remoteHasTags ? (remoteRow['tags'] ?? '') : '',
          if (localHasScrollOffset)
            remoteHasScrollOffset ? (remoteRow['scroll_offset'] ?? 0) : 0,
        ];
        localDb.execute('''
          INSERT OR REPLACE INTO history
            (${insertColumns.join(', ')})
          VALUES (${List.filled(insertColumns.length, '?').join(', ')});
        ''', insertValues);
        added++;
      } else if (localRow != null && remoteRow != null) {
        final localEps = _parseReadEpisodes(localRow['readEpisode']);
        final remoteEps = _parseReadEpisodes(remoteRow['readEpisode']);
        final mergedEps = <int>{...localEps, ...remoteEps}.toList()..sort();
        final mergedEpStr = mergedEps.join(',');
        final remoteNewer = clampedRemoteTime > clampedLocalTime;
        final epsExpanded = mergedEps.length > localEps.length;
        final mergedTags = localHasTags
            ? mergeTagsJson(
                localRow['tags'],
                remoteHasTags ? remoteRow['tags'] : null,
              )
            : '';
        final tagsChanged = localHasTags &&
            mergedTags.isNotEmpty &&
            mergedTags != (localRow['tags']?.toString() ?? '');

        if (remoteNewer || epsExpanded || tagsChanged) {
          final winner = remoteNewer ? remoteRow : localRow;
          final updateAssignments = <String>[
            'title = ?',
            'subtitle = ?',
            'cover = ?',
            'time = ?',
            'type = ?',
            'ep = ?',
            'page = ?',
            'readEpisode = ?',
            'max_page = ?',
            if (localHasTags) 'tags = ?',
            if (localHasScrollOffset) 'scroll_offset = ?',
          ];
          final updateValues = <Object?>[
            winner['title'],
            winner['subtitle'],
            winner['cover'],
            latestTime,
            winner['type'],
            winner['ep'],
            winner['page'],
            mergedEpStr,
            winner['max_page'],
            if (localHasTags) mergedTags,
            if (localHasScrollOffset)
              remoteNewer && remoteHasScrollOffset
                  ? (remoteRow['scroll_offset'] ?? 0)
                  : (localRow['scroll_offset'] ?? 0),
            target,
          ];
          localDb.execute('''
            UPDATE history
            SET ${updateAssignments.join(', ')}
            WHERE target = ?;
          ''', updateValues);
          updated++;
        } else {
          skipped++;
        }
      } else {
        skipped++;
      }
    }
  });

  // 4. 合并 image_favorites（含删除墓碑，避免已删图片收藏在双端合并后复活）
  final imageStats = _mergeImageFavorites(localDb, remoteDb, remoteTables, nowMs);
  added += imageStats.added;
  updated += imageStats.updated;
  deleted += imageStats.deleted;
  skipped += imageStats.skipped;

  return SyncMergeStats(
    added: added,
    updated: updated,
    deleted: deleted,
    skipped: skipped,
  );
}

/// 清洗图片收藏的 `other` 字段，确保写入数据库的值始终为合法 JSON 对象字符串。
String sanitizeImageFavoriteOtherJson(Object? raw) {
  if (raw is Map) {
    try {
      return jsonEncode(raw);
    } catch (_) {
      return '{}';
    }
  }
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return raw;
      }
    } catch (_) {}
  }
  return '{}';
}

/// 合并 `image_favorites` 表及其删除墓碑 `image_favorite_tombstones`。
/// 本地表不存在时创建并兼容旧库无 `added_at` 列；远端无该表时仅应用本地墓碑删除。
/// 若重收藏时间晚于（或等于）墓碑时间，则保留收藏并清除旧墓碑；
/// 旧数据无重收藏时间时仍由墓碑决定，保留合法远端删除。
SyncMergeStats _mergeImageFavorites(
  Database localDb,
  Database remoteDb,
  Set<String> remoteTables,
  int nowMs,
) {
  ensureImageFavoriteTable(localDb);

  final hasRemoteFav = remoteTables.contains('image_favorites');
  final hasRemoteTomb = remoteTables.contains('image_favorite_tombstones');
  if (!hasRemoteFav && !hasRemoteTomb) {
    return const SyncMergeStats();
  }

  String keyOf(Object? id, Object? ep, Object? page) =>
      '${id?.toString()}\u0000${ep?.toString()}\u0000${page?.toString()}';

  Map<String, int> readRawTombstones(Database db, String table) {
    final result = <String, int>{};
    for (final row in db.select('SELECT * FROM $table;')) {
      final key = keyOf(row['id'], row['ep'], row['page']);
      final ts = (row['deleted_at'] as num?)?.toInt() ?? 0;
      if (ts > (result[key] ?? 0)) {
        result[key] = ts;
      }
    }
    return result;
  }

  Map<String, int> clampTombstones(Map<String, int> raw) {
    return {
      for (final entry in raw.entries)
        entry.key: clampSyncTimestamp(entry.value, nowMs),
    };
  }

  final localTombstonesRaw =
      readRawTombstones(localDb, 'image_favorite_tombstones');
  final remoteTombstonesRaw = hasRemoteTomb
      ? readRawTombstones(remoteDb, 'image_favorite_tombstones')
      : const <String, int>{};
  final localTombstones = clampTombstones(localTombstonesRaw);
  final remoteTombstones = clampTombstones(remoteTombstonesRaw);
  final tombstones = <String, int>{...localTombstones};
  for (final entry in remoteTombstones.entries) {
    tombstones[entry.key] =
        max(tombstones[entry.key] ?? 0, entry.value);
  }

  final localRows = <String, Map<String, Object?>>{};
  for (final row in localDb.select('SELECT * FROM image_favorites;')) {
    localRows[keyOf(row['id'], row['ep'], row['page'])] =
        Map<String, Object?>.from(row);
  }
  final remoteHasAddedAt = hasRemoteFav &&
      remoteDb
          .select('PRAGMA table_info(image_favorites);')
          .any((row) => row['name'].toString() == 'added_at');
  final remoteRows = <String, Map<String, Object?>>{};
  if (hasRemoteFav) {
    for (final row in remoteDb.select('SELECT * FROM image_favorites;')) {
      remoteRows[keyOf(row['id'], row['ep'], row['page'])] =
          Map<String, Object?>.from(row);
    }
  }

  int added = 0;
  int updated = 0;
  int deleted = 0;
  int skipped = 0;

  int addedAtOf(Map<String, Object?>? row, {required bool hasColumn}) {
    if (row == null || !hasColumn) return 0;
    return (row['added_at'] as num?)?.toInt() ?? 0;
  }

  runSqliteTransaction(localDb, () {
    final tombStmt = localDb.prepare('''
      INSERT OR REPLACE INTO image_favorite_tombstones (id, ep, page, deleted_at)
      VALUES (?, ?, ?, ?);
    ''');
    try {
      for (final entry in tombstones.entries) {
        final parts = entry.key.split('\u0000');
        if (parts.length != 3) continue;
        final ep = int.tryParse(parts[1]) ?? 0;
        final page = int.tryParse(parts[2]) ?? 0;
        tombStmt.execute([parts[0], ep, page, entry.value]);
      }
    } finally {
      tombStmt.dispose();
    }

    void deleteTombstone(String key) {
      final parts = key.split('\u0000');
      if (parts.length != 3) return;
      final ep = int.tryParse(parts[1]) ?? 0;
      final page = int.tryParse(parts[2]) ?? 0;
      localDb.execute(
        'DELETE FROM image_favorite_tombstones '
        'WHERE id = ? AND ep = ? AND page = ?;',
        [parts[0], ep, page],
      );
    }

    final allKeys = <String>{...localRows.keys, ...remoteRows.keys};
    for (final k in allKeys) {
      final localRow = localRows[k];
      final remoteRow = remoteRows[k];
      final delTs = tombstones[k] ?? 0;
      final localTombTs = localTombstones[k] ?? 0;
      final remoteTombTs = remoteTombstones[k] ?? 0;
      final rawDelTs = max(
        localTombstonesRaw[k] ?? 0,
        remoteTombstonesRaw[k] ?? 0,
      );
      final localAddedRaw = addedAtOf(localRow, hasColumn: true);
      final remoteAddedRaw =
          addedAtOf(remoteRow, hasColumn: remoteHasAddedAt);
      final localAdded = clampSyncTimestamp(localAddedRaw, nowMs);
      final remoteAdded = clampSyncTimestamp(remoteAddedRaw, nowMs);

      // 旧版本同一库内既有收藏记录又有墓碑且收藏无时间戳（未清除墓碑的重收藏），
      // 且对端没有更新的墓碑时，以重收藏为准并清理旧墓碑；
      // 若收藏已有明确时间且早于墓碑，仍以更新的合法删除为准。
      final localLegacyReadd = localRow != null &&
          localAddedRaw == 0 &&
          localTombTs > 0 &&
          remoteTombTs <= localTombTs;
      final remoteLegacyReadd = remoteRow != null &&
          remoteAddedRaw == 0 &&
          remoteTombTs > 0 &&
          localTombTs <= remoteTombTs;
      final effectiveDelTs =
          (localLegacyReadd || remoteLegacyReadd) ? 0 : delTs;
      final latestAdded = max(
        localRow != null ? localAdded : 0,
        remoteRow != null ? remoteAdded : 0,
      );

      if (effectiveDelTs > 0 && effectiveDelTs > latestAdded) {
        if (localRow != null) {
          localDb.execute(
            'DELETE FROM image_favorites WHERE id = ? AND ep = ? AND page = ?;',
            [localRow['id'], localRow['ep'], localRow['page']],
          );
          deleted++;
        } else {
          skipped++;
        }
        continue;
      }

      // 重收藏时间不早于墓碑：收藏胜出，清除旧墓碑，避免下次同步再次误删。
      if (delTs > 0) {
        deleteTombstone(k);
      }

      if (localRow == null && remoteRow != null) {
        var stamp = _sanitizeImageFavoriteAddedAt(remoteAddedRaw, nowMs);
        if (stamp == 0 && delTs > 0) {
          stamp = _imageFavoriteTimestampAfter(
            rawDelTs > 0 ? rawDelTs : delTs,
            nowMs,
          );
        }
        localDb.execute('''
          INSERT OR REPLACE INTO image_favorites
            (id, title, cover, ep, page, other, added_at)
          VALUES (?, ?, ?, ?, ?, ?, ?);
        ''', [
          remoteRow['id'],
          remoteRow['title'],
          remoteRow['cover'],
          remoteRow['ep'],
          remoteRow['page'],
          sanitizeImageFavoriteOtherJson(remoteRow['other']),
          stamp,
        ]);
        added++;
      } else if (localRow != null && remoteRow != null) {
        var stamp = max(
          _sanitizeImageFavoriteAddedAt(localAddedRaw, nowMs),
          _sanitizeImageFavoriteAddedAt(remoteAddedRaw, nowMs),
        );
        if (stamp == 0 && delTs > 0) {
          stamp = _imageFavoriteTimestampAfter(
            rawDelTs > 0 ? rawDelTs : delTs,
            nowMs,
          );
        }
        if (stamp != localAddedRaw) {
          localDb.execute('''
            UPDATE image_favorites
            SET added_at = ?
            WHERE id = ? AND ep = ? AND page = ?;
          ''', [
            stamp,
            localRow['id'],
            localRow['ep'],
            localRow['page'],
          ]);
          updated++;
        } else {
          skipped++;
        }
      } else if (localRow != null && remoteRow == null) {
        var stamp = _sanitizeImageFavoriteAddedAt(localAddedRaw, nowMs);
        if (localAddedRaw == 0 && delTs > 0) {
          stamp = _imageFavoriteTimestampAfter(
            rawDelTs > 0 ? rawDelTs : delTs,
            nowMs,
          );
        }
        if (stamp != localAddedRaw) {
          localDb.execute('''
            UPDATE image_favorites
            SET added_at = ?
            WHERE id = ? AND ep = ? AND page = ?;
          ''', [
            stamp,
            localRow['id'],
            localRow['ep'],
            localRow['page'],
          ]);
          updated++;
        } else {
          skipped++;
        }
      } else {
        skipped++;
      }
    }
  });

  return SyncMergeStats(
    added: added,
    updated: updated,
    deleted: deleted,
    skipped: skipped,
  );
}

/// 空库防误覆盖判断：当本机数据曾有内容（或非首次空库），当前收藏与历史突然归零且无对应删除墓碑时，
/// 阻止静默自动上传以免把云端有效备份覆盖清空。
bool shouldBlockEmptyUpload({
  required int localFavoriteCount,
  required int localHistoryCount,
  required int lastSyncedFavoriteCount,
  required int lastSyncedHistoryCount,
  required int tombstoneCount,
  int? favoriteTombstoneCount,
  int? historyTombstoneCount,
  bool isManualForce = false,
}) {
  if (isManualForce) return false;
  final favoriteTombstones = favoriteTombstoneCount ?? tombstoneCount;
  final historyTombstones = historyTombstoneCount ?? tombstoneCount;
  // 任一集合曾有数据却突然归零，且没有对应主动删除墓碑：判定为异常空库/加载失败，
  // 防止半个数据库损坏时把云端另一类数据也一起覆盖清空。
  if (localFavoriteCount == 0 &&
      lastSyncedFavoriteCount > 0 &&
      favoriteTombstones == 0) {
    return true;
  }
  if (localHistoryCount == 0 &&
      lastSyncedHistoryCount > 0 &&
      historyTombstones == 0) {
    return true;
  }
  // 若本地两类数据全空且没有任何主动删除墓碑记录，判定为异常空库或新装机未拉取，
  // 禁止静默覆盖远端。旧调用方未区分墓碑类型时仍按总数安全兜底。
  if (tombstoneCount == 0) {
    return localFavoriteCount == 0 && localHistoryCount == 0;
  }
  return false;
}

int? backupVersion(String name) {
  final match = RegExp(r'^(0|[1-9][0-9]*)\.picadata$').firstMatch(name);
  return match == null ? null : int.tryParse(match[1]!);
}

/// 远端目录中的合法备份候选。合法编号备份按版本降序，旧版无编号 `picadata`
/// 仅作为最后兜底；中断残留的 `.part/.tmp` 等临时名不会参与版本判断。
class WebDavBackupCandidate {
  const WebDavBackupCandidate({required this.name, required this.version});

  final String name;
  final int? version;
}

List<WebDavBackupCandidate> webDavBackupCandidates(Iterable<String> fileNames) {
  final byName = <String, WebDavBackupCandidate>{};
  var hasLegacy = false;
  for (final raw in fileNames) {
    final name = raw.trim();
    final version = backupVersion(name);
    if (version != null) {
      byName[name] = WebDavBackupCandidate(name: name, version: version);
    } else if (name == 'picadata') {
      hasLegacy = true;
    }
  }
  final result = byName.values.toList()
    ..sort((a, b) => b.version!.compareTo(a.version!));
  if (hasLegacy) {
    result.add(const WebDavBackupCandidate(name: 'picadata', version: null));
  }
  return result;
}

/// 本地版本与远端最新版本不一致（包括本机版本因时钟/恢复而高于远端）时，
/// 上传前都应先拉取远端增量合并，避免仅凭版本号较大覆盖另一台设备的数据。
bool webDavNeedsPreUploadMerge({
  required int localVersion,
  required int? maxRemoteVersion,
}) {
  return maxRemoteVersion != null && maxRemoteVersion != localVersion;
}

/// 导出期间是否有其他设备写入了更高版本备份。
bool hasNewerRemoteBackup(
  Iterable<String> remoteFileNames,
  int? previousMaxVersion,
) {
  final previous = previousMaxVersion ?? -1;
  for (final name in remoteFileNames) {
    final version = backupVersion(name);
    if (version != null && version > previous) return true;
  }
  return false;
}

/// 兼容秒级版本，避免同秒更新和时钟回拨覆盖已有文件。
///
/// 当远端版本号为异常未来时间戳（超前本机 1 天以上）时，仍以
/// `max(local, remote) + 1` 可控递增并记录告警，绝不回退或覆写已有备份。
int nextBackupVersion(int now, int local, int? remote) {
  final previous = max(local, remote ?? 0);
  if (previous == 0x7fffffffffffffff) throw StateError('备份版本超出范围');
  if (remote != null && remote > now + 86400) {
    LogManager.addLog(
      LogLevel.warning,
      'Sync',
      'Remote backup version ($remote) is far in the future compared to local '
      'clock ($now); incrementing monotonically to avoid overwrite.',
    );
  }
  return max(now, previous + 1);
}

/// 挑选需要清理的过期 WebDAV 备份文件名（按版本号时间降序，仅保留最近 [keepCount] 份）。
List<String> selectExpiredBackupsToRemove(
  Iterable<String> fileNames, {
  int keepCount = 5,
}) {
  final versioned = <({String name, int version})>[];
  for (final name in fileNames) {
    final parsed = backupVersion(name);
    if (parsed != null) {
      versioned.add((name: name, version: parsed));
    }
  }
  versioned.sort((a, b) => b.version.compareTo(a.version));
  if (versioned.length <= keepCount) {
    return const [];
  }
  return [
    for (int i = keepCount; i < versioned.length; i++) versioned[i].name,
  ];
}

/// 判断异常是否为 WebDAV 429 限流错误。
bool isRateLimitError(Object error) {
  final msg = error.toString().toLowerCase();
  return msg.contains('429') ||
      msg.contains('too many requests') ||
      msg.contains('rate limit') ||
      (error is DioException && error.response?.statusCode == 429);
}

/// 429 退避冷却控制器（纯逻辑，便于单元测试）。
class SyncRateLimitBackoff {
  SyncRateLimitBackoff({
    this.baseCooldownSeconds = 30,
    this.maxCooldownSeconds = 300,
  });

  final int baseCooldownSeconds;
  final int maxCooldownSeconds;

  int _consecutive429 = 0;
  DateTime? _cooldownUntil;

  DateTime? get cooldownUntil => _cooldownUntil;

  bool isCoolingDown(DateTime now) {
    final until = _cooldownUntil;
    return until != null && now.isBefore(until);
  }

  /// Keep changes made during a server cooldown queued until it ends.
  Duration nextUploadDelay(DateTime now, Duration debounce) {
    final remaining = _cooldownUntil?.difference(now);
    return remaining != null && remaining > debounce ? remaining : debounce;
  }

  Duration recordRateLimit(DateTime now) {
    _consecutive429++;
    final seconds = min(
      maxCooldownSeconds,
      baseCooldownSeconds * (1 << min(20, _consecutive429 - 1)),
    );
    final duration = Duration(seconds: seconds);
    _cooldownUntil = now.add(duration);
    return duration;
  }

  void recordSuccess() {
    _consecutive429 = 0;
    _cooldownUntil = null;
  }
}

/// 单次 WebDAV 操作启动时捕获的配置守卫快照。
///
/// 每个操作独立保存 `savedConfigAtStart`，绝不与其他操作共享全生命周期快照，
/// 避免 A→B→A 切换时旧 B 任务因为当前配置等于某个历史全局快照而被误放行。
class WebDavTaskConfigSnapshot {
  const WebDavTaskConfigSnapshot({
    required this.epoch,
    required this.taskConfig,
    required this.savedConfigAtStart,
    required this.isManualExplicit,
  });

  final int epoch;
  final String taskConfig;
  final String savedConfigAtStart;
  final bool isManualExplicit;

  /// 显式手动传入且启动时与已保存配置不同的未落盘配置。
  bool get isExplicitUnsavedAtStart =>
      isManualExplicit && taskConfig != savedConfigAtStart;
}

/// 账户/服务器配置切换守卫：任何异步任务开始前独立捕获本地快照，
/// 在每个会改动本地或远端数据的异步边界核对；配置变更后的旧任务必须丢弃。
///
/// 自动任务必须与当前配置严格等值；只有显式手动任务且启动时配置尚未保存时，
/// 才允许在内存仍停留在启动时已保存配置期间继续（设置页测试新配置场景）。
class WebDavConfigGuard {
  String? _lastConfig;
  int _epoch = 0;

  String? get lastConfig => _lastConfig;

  WebDavTaskConfigSnapshot captureTask({
    required String taskConfig,
    required String savedConfigAtStart,
    required bool isManualExplicit,
  }) {
    if (_lastConfig != null && _lastConfig != taskConfig) {
      _epoch++;
    }
    _lastConfig = taskConfig;
    return WebDavTaskConfigSnapshot(
      epoch: _epoch,
      taskConfig: taskConfig,
      savedConfigAtStart: savedConfigAtStart,
      isManualExplicit: isManualExplicit,
    );
  }

  bool isStillCurrent(
    WebDavTaskConfigSnapshot task, {
    required String currentConfig,
  }) {
    if (task.epoch != _epoch) return false;
    if (task.taskConfig == currentConfig) return true;
    if (!task.isManualExplicit) return false;
    // 仅显式手动且启动时该配置尚未保存时例外：
    // 设置页测试未落盘配置期间，当前内存/持久化配置仍等于启动时快照。
    return task.isExplicitUnsavedAtStart &&
        currentConfig == task.savedConfigAtStart;
  }
}

/// 上传前策略：仅依据远端最新一份合法备份做预合并；
/// 手动上传遇到版本不一致时绝不隐式导入，交给用户先手动下载。
enum WebDavUploadAction { upload, mergeLatest, manualConflict }

class WebDavUploadPlan {
  const WebDavUploadPlan({
    required this.action,
    this.candidate,
    this.message,
  });

  final WebDavUploadAction action;
  final WebDavBackupCandidate? candidate;
  final String? message;
}

WebDavUploadPlan planWebDavUpload({
  required int localVersion,
  required Iterable<String> remoteFileNames,
  required bool isManual,
}) {
  final candidates = webDavBackupCandidates(remoteFileNames);
  if (candidates.isEmpty) {
    return const WebDavUploadPlan(action: WebDavUploadAction.upload);
  }
  final latest = candidates.first;
  final remoteVersion = latest.version;
  final needsMerge = remoteVersion == null
      ? true
      : webDavNeedsPreUploadMerge(
          localVersion: localVersion,
          maxRemoteVersion: remoteVersion,
        );
  if (!needsMerge) {
    return const WebDavUploadPlan(action: WebDavUploadAction.upload);
  }
  if (isManual) {
    return const WebDavUploadPlan(
      action: WebDavUploadAction.manualConflict,
      message: '云端存在不同版本备份，请先手动下载合并，再上传',
    );
  }
  return WebDavUploadPlan(
    action: WebDavUploadAction.mergeLatest,
    candidate: latest,
  );
}

class WebDavPreUploadMergeResult {
  const WebDavPreUploadMergeResult({
    required this.success,
    this.importedName,
    this.rateLimited = false,
    this.discarded = false,
    this.error,
  });

  final bool success;
  final String? importedName;
  final bool rateLimited;
  final bool discarded;
  final String? error;
}

/// 执行上传前合并：只尝试远端最新候选一份。
/// 自动预合并一律以 `checkTimestamp: true` 导入，绝不覆盖本机较新配置；
/// 请求/下载/校验、版本保护跳过或 429 都立即终止，绝不回退到旧备份，
/// 也绝不在配置切换后继续导入或上传。
Future<WebDavPreUploadMergeResult> executeWebDavPreUploadMerge({
  required Iterable<String> remoteFileNames,
  required Future<String> Function(WebDavBackupCandidate candidate)
      allocateTempPath,
  required Future<void> Function(
    WebDavBackupCandidate candidate,
    String tempPath,
  ) downloadCandidate,
  required Future<bool> Function(
    String tempPath,
    WebDavBackupCandidate candidate,
    bool checkTimestamp,
  ) importCandidate,
  required Future<void> Function(String tempPath) cleanupTemp,
  bool Function()? isStillCurrent,
}) async {
  final candidates = webDavBackupCandidates(remoteFileNames);
  if (candidates.isEmpty) {
    return const WebDavPreUploadMergeResult(
      success: false,
      error: '远端没有可用于预合并的备份',
    );
  }
  final latest = candidates.first;
  String? tempPath;
  try {
    if (isStillCurrent != null && !isStillCurrent()) {
      return const WebDavPreUploadMergeResult(
        success: false,
        discarded: true,
        error: 'WebDAV 配置已切换，已丢弃旧的上传前合并任务',
      );
    }
    tempPath = await allocateTempPath(latest);
    await downloadCandidate(latest, tempPath);
    if (isStillCurrent != null && !isStillCurrent()) {
      return const WebDavPreUploadMergeResult(
        success: false,
        discarded: true,
        error: 'WebDAV 配置已切换，已丢弃旧的上传前合并任务',
      );
    }
    final applied = await importCandidate(tempPath, latest, true);
    if (!applied) {
      return WebDavPreUploadMergeResult(
        success: false,
        error: '最新备份 ${latest.name} 校验或导入失败，终止上传',
      );
    }
    return WebDavPreUploadMergeResult(
      success: true,
      importedName: latest.name,
    );
  } catch (e) {
    return WebDavPreUploadMergeResult(
      success: false,
      rateLimited: isRateLimitError(e),
      error: e.toString(),
    );
  } finally {
    if (tempPath != null) {
      try {
        await cleanupTemp(tempPath);
      } catch (_) {
        // 仅清理本次任务自己的临时文件；清理失败不覆盖原始结果。
      }
    }
  }
}

enum WebDavDownloadPlanAction { noUpdate, failure, download }

class WebDavDownloadPlan {
  const WebDavDownloadPlan({
    required this.action,
    this.candidate,
    this.checkTimestamp = false,
    this.explicitSelection = false,
    this.message,
  });

  final WebDavDownloadPlanAction action;
  final WebDavBackupCandidate? candidate;
  final bool checkTimestamp;
  final bool explicitSelection;
  final String? message;
}

/// 下载策略：自动下载/未指定旧备份的手动恢复只允许尝试最新一份候选，
/// 不会在失败、损坏或版本更旧时静默降级到旧备份。
/// 只有显式选中某个旧候选文件名时才允许定向恢复该旧备份。
WebDavDownloadPlan planWebDavDownload({
  required Iterable<String> remoteFileNames,
  required int localVersion,
  required bool isManual,
  String? selectedBackupName,
}) {
  final candidates = webDavBackupCandidates(remoteFileNames);
  if (selectedBackupName != null) {
    for (final candidate in candidates) {
      if (candidate.name == selectedBackupName) {
        return WebDavDownloadPlan(
          action: WebDavDownloadPlanAction.download,
          candidate: candidate,
          checkTimestamp: false,
          explicitSelection: true,
        );
      }
    }
    return WebDavDownloadPlan(
      action: WebDavDownloadPlanAction.failure,
      message: '指定的远端备份不存在：$selectedBackupName',
    );
  }
  if (candidates.isEmpty) {
    return const WebDavDownloadPlan(
      action: WebDavDownloadPlanAction.failure,
      message: '远端未找到可用备份文件',
    );
  }
  final latest = candidates.first;
  if (!isManual) {
    final remoteVersion = latest.version;
    if (remoteVersion == null) {
      if (localVersion > 0) {
        return const WebDavDownloadPlan(
          action: WebDavDownloadPlanAction.noUpdate,
        );
      }
    } else if (remoteVersion <= localVersion) {
      return const WebDavDownloadPlan(
        action: WebDavDownloadPlanAction.noUpdate,
      );
    }
  }
  return WebDavDownloadPlan(
    action: WebDavDownloadPlanAction.download,
    candidate: latest,
    checkTimestamp: !isManual,
    explicitSelection: false,
  );
}

class WebDavImportOutcome {
  const WebDavImportOutcome({
    required this.success,
    this.skippedByTimestamp = false,
  });

  final bool success;
  final bool skippedByTimestamp;
}

class WebDavDownloadAttemptResult {
  const WebDavDownloadAttemptResult({
    required this.success,
    this.imported = false,
    this.noUpdate = false,
    this.skippedByTimestamp = false,
    this.rateLimited = false,
    this.discarded = false,
    this.candidateName,
    this.error,
  });

  final bool success;
  final bool imported;
  final bool noUpdate;
  final bool skippedByTimestamp;
  final bool rateLimited;
  final bool discarded;
  final String? candidateName;
  final String? error;
}

/// 执行单候选下载：只下载计划选中的那一份，失败/损坏/导入失败/429
/// 直接返回失败，不会尝试任何旧候选；配置切换时在导入前中止。
Future<WebDavDownloadAttemptResult> executeWebDavDownloadAttempt({
  required WebDavDownloadPlan plan,
  required Future<String> Function(WebDavBackupCandidate candidate)
      allocateTempPath,
  required Future<void> Function(
    WebDavBackupCandidate candidate,
    String tempPath,
  ) downloadCandidate,
  required Future<WebDavImportOutcome> Function(
    String tempPath,
    WebDavBackupCandidate candidate,
    bool checkTimestamp,
  ) importCandidate,
  required Future<void> Function(String tempPath) cleanupTemp,
  bool Function()? isStillCurrent,
}) async {
  if (plan.action == WebDavDownloadPlanAction.noUpdate) {
    return const WebDavDownloadAttemptResult(
      success: true,
      noUpdate: true,
    );
  }
  if (plan.action == WebDavDownloadPlanAction.failure) {
    return WebDavDownloadAttemptResult(
      success: false,
      error: plan.message ?? '没有可下载的备份',
    );
  }
  final candidate = plan.candidate!;
  String? tempPath;
  try {
    if (isStillCurrent != null && !isStillCurrent()) {
      return WebDavDownloadAttemptResult(
        success: false,
        discarded: true,
        candidateName: candidate.name,
        error: 'WebDAV 配置已切换，已丢弃旧的下载任务',
      );
    }
    tempPath = await allocateTempPath(candidate);
    await downloadCandidate(candidate, tempPath);
    if (isStillCurrent != null && !isStillCurrent()) {
      return WebDavDownloadAttemptResult(
        success: false,
        discarded: true,
        candidateName: candidate.name,
        error: 'WebDAV 配置已切换，已丢弃旧的下载任务',
      );
    }
    final outcome = await importCandidate(
      tempPath,
      candidate,
      plan.checkTimestamp,
    );
    if (!outcome.success) {
      return WebDavDownloadAttemptResult(
        success: false,
        candidateName: candidate.name,
        error: '备份 ${candidate.name} 校验或导入失败',
      );
    }
    if (outcome.skippedByTimestamp) {
      // 本地版本更新，导入按版本保护跳过；不视为实际导入更新，调用方不得重置保护基线。
      return WebDavDownloadAttemptResult(
        success: true,
        skippedByTimestamp: true,
        candidateName: candidate.name,
      );
    }
    return WebDavDownloadAttemptResult(
      success: true,
      imported: true,
      candidateName: candidate.name,
    );
  } catch (e) {
    return WebDavDownloadAttemptResult(
      success: false,
      rateLimited: isRateLimitError(e),
      candidateName: candidate.name,
      error: e.toString(),
    );
  } finally {
    if (tempPath != null) {
      try {
        await cleanupTemp(tempPath);
      } catch (_) {
        // 仅清理本次任务自己的临时文件。
      }
    }
  }
}
