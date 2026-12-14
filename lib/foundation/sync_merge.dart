import 'dart:convert';
import 'dart:math';

import 'package:pica_comic/foundation/log.dart';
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

/// 解析收藏条目 `time` 字段为毫秒时间戳。
/// 兼容 `yyyy-MM-dd HH:mm:ss`、`yyyy-MM-dd HH:mm:ss.SSS`、纯整数秒/毫秒与小数秒时间戳。
int parseFavoriteTimeMillis(Object? rawTime) {
  if (rawTime == null) return 0;
  if (rawTime is int) {
    return rawTime < 100000000000 ? rawTime * 1000 : rawTime;
  }
  if (rawTime is double) {
    return rawTime < 100000000000
        ? (rawTime * 1000).round()
        : rawTime.round();
  }
  final text = rawTime.toString().trim();
  if (text.isEmpty) return 0;
  final asInt = int.tryParse(text);
  if (asInt != null) {
    return asInt < 100000000000 ? asInt * 1000 : asInt;
  }
  // 兼容秒级小数时间戳（如 1700000000.123）
  final asDouble = double.tryParse(text);
  if (asDouble != null && asDouble > 0) {
    return asDouble < 100000000000
        ? (asDouble * 1000).round()
        : asDouble.round();
  }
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
  final itemTombstones = <String, int>{};
  String itemKey(String folder, String target, String type) =>
      '$folder\u0000$target\u0000$type';

  for (final row in localDb.select('SELECT * FROM favorite_tombstones;')) {
    final k = itemKey(
      row['folder'].toString(),
      row['target'].toString(),
      row['type'].toString(),
    );
    final ts = clampSyncTimestamp(
      (row['deleted_at'] as num?)?.toInt() ?? 0,
      nowMs,
    );
    itemTombstones[k] = max(itemTombstones[k] ?? 0, ts);
  }
  if (remoteTables.contains('favorite_tombstones')) {
    for (final row in remoteDb.select('SELECT * FROM favorite_tombstones;')) {
      final k = itemKey(
        row['folder'].toString(),
        row['target'].toString(),
        row['type'].toString(),
      );
      final ts = clampSyncTimestamp(
        (row['deleted_at'] as num?)?.toInt() ?? 0,
        nowMs,
      );
      itemTombstones[k] = max(itemTombstones[k] ?? 0, ts);
    }
  }

  // 2. 合并文件夹墓碑
  final folderTombstones = <String, int>{};
  for (final row in localDb.select('SELECT * FROM folder_tombstones;')) {
    final folder = row['folder'].toString();
    final ts = clampSyncTimestamp(
      (row['deleted_at'] as num?)?.toInt() ?? 0,
      nowMs,
    );
    folderTombstones[folder] = max(folderTombstones[folder] ?? 0, ts);
  }
  if (remoteTables.contains('folder_tombstones')) {
    for (final row in remoteDb.select('SELECT * FROM folder_tombstones;')) {
      final folder = row['folder'].toString();
      final ts = clampSyncTimestamp(
        (row['deleted_at'] as num?)?.toInt() ?? 0,
        nowMs,
      );
      folderTombstones[folder] = max(folderTombstones[folder] ?? 0, ts);
    }
  }

  // 3. 收集两端所有文件夹及其条目
  final localFolders = _listFavoriteFolders(localDb).toSet();
  final remoteFolders = _listFavoriteFolders(remoteDb).toSet();
  final allFolders = <String>{...localFolders, ...remoteFolders};

  int added = 0;
  int updated = 0;
  int deleted = 0;
  int skipped = 0;

  localDb.execute('BEGIN TRANSACTION;');
  try {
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

    localDb.execute('COMMIT;');
  } catch (_) {
    localDb.execute('ROLLBACK;');
    rethrow;
  }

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
  final tombstones = <String, int>{};
  for (final row in localDb.select('SELECT * FROM history_tombstones;')) {
    final target = row['target'].toString();
    final ts = clampSyncTimestamp(
      (row['deleted_at'] as num?)?.toInt() ?? 0,
      nowMs,
    );
    tombstones[target] = max(tombstones[target] ?? 0, ts);
  }
  if (remoteTables.contains('history_tombstones')) {
    for (final row in remoteDb.select('SELECT * FROM history_tombstones;')) {
      final target = row['target'].toString();
      final ts = clampSyncTimestamp(
        (row['deleted_at'] as num?)?.toInt() ?? 0,
        nowMs,
      );
      tombstones[target] = max(tombstones[target] ?? 0, ts);
    }
  }

  final localCols = localDb
      .select('PRAGMA table_info(history);')
      .map((r) => r['name'].toString())
      .toSet();
  final localHasTags = localCols.contains('tags');
  final remoteHasTags = remoteTables.contains('history') &&
      remoteDb
          .select('PRAGMA table_info(history);')
          .map((r) => r['name'].toString())
          .contains('tags');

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

  localDb.execute('BEGIN TRANSACTION;');
  try {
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
        if (localHasTags) {
          localDb.execute('''
            INSERT OR REPLACE INTO history
              (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page, tags)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
          ''', [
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
            remoteHasTags ? (remoteRow['tags'] ?? '') : '',
          ]);
        } else {
          localDb.execute('''
            INSERT OR REPLACE INTO history
              (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
          ''', [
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
          ]);
        }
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
          if (localHasTags) {
            localDb.execute('''
              UPDATE history
              SET title = ?, subtitle = ?, cover = ?, time = ?, type = ?, ep = ?, page = ?, readEpisode = ?, max_page = ?, tags = ?
              WHERE target = ?;
            ''', [
              winner['title'],
              winner['subtitle'],
              winner['cover'],
              latestTime,
              winner['type'],
              winner['ep'],
              winner['page'],
              mergedEpStr,
              winner['max_page'],
              mergedTags,
              target,
            ]);
          } else {
            localDb.execute('''
              UPDATE history
              SET title = ?, subtitle = ?, cover = ?, time = ?, type = ?, ep = ?, page = ?, readEpisode = ?, max_page = ?
              WHERE target = ?;
            ''', [
              winner['title'],
              winner['subtitle'],
              winner['cover'],
              latestTime,
              winner['type'],
              winner['ep'],
              winner['page'],
              mergedEpStr,
              winner['max_page'],
              target,
            ]);
          }
          updated++;
        } else {
          skipped++;
        }
      } else {
        skipped++;
      }
    }

    localDb.execute('COMMIT;');
  } catch (_) {
    localDb.execute('ROLLBACK;');
    rethrow;
  }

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

/// 合并 `image_favorites` 表及其删除墓碑 `image_favorite_tombstones`。
/// 本地表不存在时创建；远端无该表时仅应用本地墓碑删除。
SyncMergeStats _mergeImageFavorites(
  Database localDb,
  Database remoteDb,
  Set<String> remoteTables,
  int nowMs,
) {
  localDb.execute('''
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
  ensureImageFavoriteTombstoneTable(localDb);

  final hasRemoteFav = remoteTables.contains('image_favorites');
  final hasRemoteTomb = remoteTables.contains('image_favorite_tombstones');
  if (!hasRemoteFav && !hasRemoteTomb) {
    return const SyncMergeStats();
  }

  String keyOf(Object? id, Object? ep, Object? page) =>
      '${id?.toString()}\u0000${ep?.toString()}\u0000${page?.toString()}';

  final tombstones = <String, int>{};
  for (final row in localDb.select('SELECT * FROM image_favorite_tombstones;')) {
    final k = keyOf(row['id'], row['ep'], row['page']);
    final ts = clampSyncTimestamp(
      (row['deleted_at'] as num?)?.toInt() ?? 0,
      nowMs,
    );
    tombstones[k] = max(tombstones[k] ?? 0, ts);
  }
  if (hasRemoteTomb) {
    for (final row
        in remoteDb.select('SELECT * FROM image_favorite_tombstones;')) {
      final k = keyOf(row['id'], row['ep'], row['page']);
      final ts = clampSyncTimestamp(
        (row['deleted_at'] as num?)?.toInt() ?? 0,
        nowMs,
      );
      tombstones[k] = max(tombstones[k] ?? 0, ts);
    }
  }

  final localRows = <String, Map<String, Object?>>{};
  for (final row in localDb.select('SELECT * FROM image_favorites;')) {
    localRows[keyOf(row['id'], row['ep'], row['page'])] =
        Map<String, Object?>.from(row);
  }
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

  localDb.execute('BEGIN TRANSACTION;');
  try {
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

    final allKeys = <String>{...localRows.keys, ...remoteRows.keys};
    for (final k in allKeys) {
      final localRow = localRows[k];
      final remoteRow = remoteRows[k];
      final delTs = tombstones[k] ?? 0;
      if (delTs > 0) {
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
      if (localRow == null && remoteRow != null) {
        localDb.execute('''
          INSERT OR REPLACE INTO image_favorites (id, title, cover, ep, page, other)
          VALUES (?, ?, ?, ?, ?, ?);
        ''', [
          remoteRow['id'],
          remoteRow['title'],
          remoteRow['cover'],
          remoteRow['ep'],
          remoteRow['page'],
          remoteRow['other'] ?? '{}',
        ]);
        added++;
      } else {
        skipped++;
      }
    }

    localDb.execute('COMMIT;');
  } catch (_) {
    localDb.execute('ROLLBACK;');
    rethrow;
  }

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
  bool isManualForce = false,
}) {
  if (isManualForce) return false;
  final currentEmpty = localFavoriteCount == 0 && localHistoryCount == 0;
  if (!currentEmpty) return false;
  // 若本地全空且没有任何主动删除墓碑记录，判定为异常空库或新装机未拉取，禁止静默覆盖远端
  if (tombstoneCount == 0) {
    return true;
  }
  return false;
}

int? backupVersion(String name) {
  final match = RegExp(r'^(0|[1-9][0-9]*)\.picadata$').firstMatch(name);
  return match == null ? null : int.tryParse(match[1]!);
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
      msg.contains('rate limit');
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
