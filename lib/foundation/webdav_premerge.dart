import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/utils/zip_utils.dart';
import 'package:sqlite3/sqlite3.dart';

const _logTag = 'Sync';

bool _reject(String message) {
  LogManager.addLog(LogLevel.warning, _logTag, message);
  return false;
}

/// 将备份 ZIP 中额外包裹的一层根目录内容平铺到 [rootPath]，与正式导入保持一致。
void _flattenExtractedRoot(String rootPath) {
  final root = Directory(rootPath);
  if (!root.existsSync()) return;
  if (File(p.join(rootPath, 'appdata')).existsSync()) return;
  File? nestedAppdata;
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is File && p.basename(entity.path) == 'appdata') {
      nestedAppdata = entity;
      break;
    }
  }
  if (nestedAppdata == null) return;
  final nestedDir = nestedAppdata.parent;
  if (p.equals(nestedDir.path, root.path)) return;
  for (final entity in nestedDir.listSync(followLinks: false)) {
    final target = p.join(rootPath, p.basename(entity.path));
    final targetType = FileSystemEntity.typeSync(target, followLinks: false);
    if (targetType == FileSystemEntityType.directory) {
      Directory(target).deleteSync(recursive: true);
    } else if (targetType != FileSystemEntityType.notFound) {
      File(target).deleteSync();
    }
    entity.renameSync(target);
  }
  if (nestedDir.existsSync()) {
    nestedDir.deleteSync(recursive: true);
  }
}

bool _isReadableSqlite(String dbPath, {String? requiredTable}) {
  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    final check = db.select('PRAGMA integrity_check;');
    if (check.isEmpty) return false;
    final result = check.first.values.first?.toString().toLowerCase();
    if (result != 'ok') return false;
    if (requiredTable != null) {
      final exists = db.select(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?;",
        [requiredTable],
      );
      if (exists.isEmpty) return false;
    }
    return true;
  } catch (_) {
    return false;
  } finally {
    db?.dispose();
  }
}

Set<String> _sqliteTables(Database db) => db
    .select("SELECT name FROM sqlite_master WHERE type='table';")
    .map((row) => row['name'].toString())
    .toSet();

Set<String> _sqliteColumns(Database db, String table) => db
    .select('PRAGMA table_info(${quoteSqlIdent(table)});')
    .map((row) => row['name'].toString())
    .toSet();

String? _checkRequiredColumns(
  Database db,
  String table,
  Set<String> required,
  String label,
) {
  final columns = _sqliteColumns(db, table);
  final missing = required.where((name) => !columns.contains(name)).toList();
  if (missing.isEmpty) return null;
  return '$label 数据表 "$table" 缺少必要字段: ${missing.join(', ')}';
}

String? _validateFavoriteDatabaseSchema(
  Database db, {
  required String label,
  required bool local,
}) {
  final folderColumns = local
      ? const {
          'target',
          'name',
          'author',
          'type',
          'tags',
          'cover_path',
          'time',
          'display_order',
        }
      : const {
          'target',
          'name',
          'author',
          'type',
          'tags',
          'cover_path',
          'time',
        };
  for (final table in _sqliteTables(db)) {
    if (table.startsWith('sqlite_')) continue;
    String? error;
    if (table == 'folder_sync') {
      error = _checkRequiredColumns(
        db,
        table,
        const {'folder_name', 'time', 'key', 'sync_data'},
        label,
      );
    } else if (table == 'folder_order') {
      error = _checkRequiredColumns(
        db,
        table,
        const {'folder_name', 'order_value'},
        label,
      );
    } else if (table == 'favorite_tombstones') {
      error = _checkRequiredColumns(
        db,
        table,
        const {'folder', 'target', 'type', 'deleted_at'},
        label,
      );
    } else if (table == 'folder_tombstones') {
      error = _checkRequiredColumns(
        db,
        table,
        const {'folder', 'deleted_at'},
        label,
      );
    } else {
      error = _checkRequiredColumns(db, table, folderColumns, label);
    }
    if (error != null) return error;
  }
  return null;
}

String? _validateHistoryDatabaseSchema(
  Database db, {
  required String label,
  required bool requireHistoryTable,
  required bool requireMaxPage,
}) {
  final tables = _sqliteTables(db);
  if (requireHistoryTable && !tables.contains('history')) {
    return '$label 缺少 history 表';
  }
  if (tables.contains('history')) {
    final error = _checkRequiredColumns(
      db,
      'history',
      {
        'target',
        'title',
        'subtitle',
        'cover',
        'time',
        'type',
        'ep',
        'page',
        'readEpisode',
        if (requireMaxPage) 'max_page',
      },
      label,
    );
    if (error != null) return error;
  }
  if (tables.contains('history_tombstones')) {
    final error = _checkRequiredColumns(
      db,
      'history_tombstones',
      const {'target', 'deleted_at'},
      label,
    );
    if (error != null) return error;
  }
  if (tables.contains('image_favorites')) {
    final error = _checkRequiredColumns(
      db,
      'image_favorites',
      const {'id', 'title', 'cover', 'ep', 'page', 'other'},
      label,
    );
    if (error != null) return error;
  }
  if (tables.contains('image_favorite_tombstones')) {
    final error = _checkRequiredColumns(
      db,
      'image_favorite_tombstones',
      const {'id', 'ep', 'page', 'deleted_at'},
      label,
    );
    if (error != null) return error;
  }
  return null;
}

/// 在隔离副本上快照并预演两库合并，避免第二个库损坏/结构异常时先写坏第一个库。
///
/// 这里只读取当前已提交数据生成独立副本；真实写入仍由后续合并在实时库上完成，
/// 绝不用预演副本覆盖并发写入，也不改变任何数据库格式。
bool _snapshotSqliteForPreflight(String sourcePath, String destinationPath) {
  Database? db;
  try {
    final source = File(sourcePath);
    if (!source.existsSync() || source.lengthSync() == 0) return false;
    db = sqlite3.open(sourcePath, mode: OpenMode.readWrite);
    db.execute('PRAGMA busy_timeout = 5000;');
    final check = db.select('PRAGMA integrity_check;');
    if (check.isEmpty ||
        check.first.values.first?.toString().toLowerCase() != 'ok') {
      return false;
    }
    final escaped = destinationPath.replaceAll("'", "''");
    db.execute("VACUUM INTO '$escaped';");
    final copy = File(destinationPath);
    return copy.existsSync() && copy.lengthSync() > 0;
  } catch (_) {
    return false;
  } finally {
    db?.dispose();
  }
}

/// 先同目录复制并校验字节数，再原子替换目标 SQLite 文件，避免磁盘满时先删后拷导致丢库。
void _restoreSqliteFromSnapshot(String snapshotPath, String targetPath) {
  final snapshot = File(snapshotPath);
  if (!snapshot.existsSync() || snapshot.lengthSync() == 0) {
    throw StateError('回滚快照不存在或为空: $snapshotPath');
  }
  final expectedSize = snapshot.lengthSync();
  final stagedPath = '$targetPath.restore.tmp';
  final backupPath = '$targetPath.pre_restore';
  final staged = File(stagedPath);
  final backup = File(backupPath);
  final target = File(targetPath);

  if (staged.existsSync()) {
    staged.deleteSync();
  }
  snapshot.copySync(stagedPath);
  if (!staged.existsSync() || staged.lengthSync() != expectedSize) {
    try {
      if (staged.existsSync()) staged.deleteSync();
    } catch (_) {}
    throw StateError('回滚临时文件校验失败: $stagedPath');
  }

  // 先将原主库移至临时备份，再将校验完的快照原子落位；落位失败时尽力恢复原主库。
  var movedOriginal = false;
  try {
    if (backup.existsSync()) {
      backup.deleteSync();
    }
    if (target.existsSync()) {
      target.renameSync(backupPath);
      movedOriginal = true;
    }
    for (final suffix in const ['-wal', '-shm', '-journal']) {
      final sidecar = File('$targetPath$suffix');
      if (sidecar.existsSync()) {
        sidecar.deleteSync();
      }
    }
    staged.renameSync(targetPath);
    if (backup.existsSync()) {
      backup.deleteSync();
    }
  } catch (_) {
    if (movedOriginal && !target.existsSync() && backup.existsSync()) {
      try {
        backup.renameSync(targetPath);
      } catch (_) {}
    }
    if (staged.existsSync()) {
      try {
        staged.deleteSync();
      } catch (_) {}
    }
    rethrow;
  }
}

String? _preflightMergeDatabases({
  required String localFavoritePath,
  required String localHistoryPath,
  required String remoteFavoritePath,
  required String remoteHistoryPath,
  required String workDir,
  String? favoriteRollbackPath,
  String? historyRollbackPath,
}) {
  Directory? preflightDir;
  Database? localFavorite;
  Database? localHistory;
  Database? remoteFavorite;
  Database? remoteHistory;
  try {
    preflightDir = Directory(p.join(workDir, 'preflight'))
      ..createSync(recursive: true);
    final favoriteCopyPath = p.join(preflightDir.path, 'local_favorite.db');
    final historyCopyPath = p.join(preflightDir.path, 'history.db');
    if (!_snapshotSqliteForPreflight(localFavoritePath, favoriteCopyPath)) {
      return '本机收藏数据库已损坏或无法读取';
    }
    if (!_snapshotSqliteForPreflight(localHistoryPath, historyCopyPath)) {
      return '本机历史数据库已损坏或无法读取';
    }
    // 在预演修改隔离副本前，先留存未修改的回滚快照，供后续跨库合并失败或配置切换时恢复。
    if (favoriteRollbackPath != null) {
      File(favoriteCopyPath).copySync(favoriteRollbackPath);
    }
    if (historyRollbackPath != null) {
      File(historyCopyPath).copySync(historyRollbackPath);
    }
    localFavorite = sqlite3.open(favoriteCopyPath);
    localHistory = sqlite3.open(historyCopyPath);
    remoteFavorite = sqlite3.open(remoteFavoritePath, mode: OpenMode.readOnly);
    remoteHistory = sqlite3.open(remoteHistoryPath, mode: OpenMode.readOnly);

    String? error = _validateFavoriteDatabaseSchema(
      localFavorite,
      label: '本机收藏数据库',
      local: true,
    );
    if (error != null) return error;
    error = _validateHistoryDatabaseSchema(
      localHistory,
      label: '本机历史数据库',
      requireHistoryTable: true,
      requireMaxPage: true,
    );
    if (error != null) return error;
    error = _validateFavoriteDatabaseSchema(
      remoteFavorite,
      label: '备份收藏数据库',
      local: false,
    );
    if (error != null) return error;
    error = _validateHistoryDatabaseSchema(
      remoteHistory,
      label: '备份历史数据库',
      requireHistoryTable: true,
      requireMaxPage: false,
    );
    if (error != null) return error;

    mergeLocalFavoritesDatabase(localFavorite, remoteFavorite);
    mergeHistoryDatabase(localHistory, remoteHistory);
    return null;
  } catch (e) {
    return '隔离副本预演失败 ($e)';
  } finally {
    remoteFavorite?.dispose();
    remoteHistory?.dispose();
    localFavorite?.dispose();
    localHistory?.dispose();
    if (preflightDir != null && preflightDir.existsSync()) {
      try {
        preflightDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

Future<void> _refreshLocalFavoritesCache() async {
  await LocalFavoritesManager().init();
  LocalFavoritesManager().updateUI();
}

Future<void> _refreshHistoryCache() async {
  await HistoryManager().updateCache();
  await ImageFavoriteManager.init();
  Future.microtask(
      () => StateController.findOrNull(tag: 'me_page')?.update());
}

/// 当正式导入因时间戳保护返回 `skippedByTimestamp` 时，用同一份 WebDAV 备份
/// 做一次只增量的安全预合并：
///
/// - 重新解压到独立临时目录，校验清单/核心文件完整性、格式与版本；
/// - 仅调用现有合并函数合并 `history.db`（含图片收藏）与 `local_favorite.db`；
/// - 绝不读取或写回备份中的设置，绝不覆盖本机设置、下载目录、漫画源等其它数据；
/// - 每个异步边界检查 [stillCurrent]，配置切换后丢弃后续合并；
/// - 无论成功失败都清理临时目录。
Future<bool> mergeOlderWebDavBackup(
  String path,
  int expectedVersion,
  bool Function() stillCurrent, {
  @visibleForTesting Future<void> Function()? beforeHistoryMergeForTest,
  @visibleForTesting void Function(String targetPath)? onRestoreDatabaseForTest,
}) async {
  Directory? tempDir;
  String? localFavoritePath;
  String? localHistoryPath;
  String? favoriteRollbackPath;
  String? historyRollbackPath;
  bool favoriteMutated = false;
  bool historyMutated = false;
  bool keepTempDirForRecovery = false;

  Future<void> rollbackMutatedDatabases() async {
    if (!favoriteMutated && !historyMutated) return;
    if (favoriteMutated &&
        localFavoritePath != null &&
        favoriteRollbackPath != null) {
      try {
        final snap = favoriteRollbackPath;
        final target = localFavoritePath;
        await DatabaseGateway.instance.runExclusive(() async {
          if (onRestoreDatabaseForTest != null) {
            onRestoreDatabaseForTest(target);
          } else {
            _restoreSqliteFromSnapshot(snap, target);
          }
        });
        await _refreshLocalFavoritesCache();
      } catch (e, s) {
        keepTempDirForRecovery = true;
        LogManager.addLog(
          LogLevel.error,
          _logTag,
          'WebDAV 预合并回滚收藏数据库失败（已保留恢复快照 $favoriteRollbackPath）：$e\n$s',
        );
      }
    }
    if (historyMutated &&
        localHistoryPath != null &&
        historyRollbackPath != null) {
      try {
        final snap = historyRollbackPath;
        final target = localHistoryPath;
        await DatabaseGateway.instance.runExclusive(() async {
          if (onRestoreDatabaseForTest != null) {
            onRestoreDatabaseForTest(target);
          } else {
            _restoreSqliteFromSnapshot(snap, target);
          }
        });
        await _refreshHistoryCache();
      } catch (e, s) {
        keepTempDirForRecovery = true;
        LogManager.addLog(
          LogLevel.error,
          _logTag,
          'WebDAV 预合并回滚历史数据库失败（已保留恢复快照 $historyRollbackPath）：$e\n$s',
        );
      }
    }
  }
  try {
    if (expectedVersion <= 0) {
      return _reject('WebDAV 预合并拒绝：备份版本号无效 ($expectedVersion)');
    }
    if (!stillCurrent()) {
      return _reject('WebDAV 配置已切换，已丢弃旧备份预合并任务');
    }
    if (path.isEmpty || !File(path).existsSync()) {
      return _reject('WebDAV 预合并拒绝：备份文件不存在 ($path)');
    }

    final inspection = await inspectBackupFile(path);
    if (!inspection.isValid) {
      return _reject(
        'WebDAV 预合并拒绝：备份文件无效或已损坏 '
        '(${inspection.errorMessage ?? '未知错误'})',
      );
    }
    if (inspection.isLegacyFavoriteFormat) {
      return _reject('WebDAV 预合并拒绝：不支持旧版 JSON 收藏格式备份');
    }
    final backupVersion = inspection.backupTimestamp;
    if (backupVersion == null || backupVersion != expectedVersion) {
      return _reject(
        'WebDAV 预合并拒绝：备份版本校验失败 '
        '(expected: $expectedVersion, actual: $backupVersion)',
      );
    }
    final currentVersion = appdata.settings.length > 46
        ? (int.tryParse(appdata.settings[46]) ?? 0)
        : 0;
    if (expectedVersion > currentVersion) {
      return _reject(
        'WebDAV 预合并拒绝：备份版本 $expectedVersion 高于本机版本 '
        '$currentVersion，仅允许增量合并旧备份',
      );
    }
    if (!stillCurrent()) {
      return _reject('WebDAV 配置已切换，已丢弃旧备份预合并任务');
    }

    tempDir = Directory.systemTemp.createTempSync('pica_webdav_premerge_');
    await extractZipFile(path, tempDir.path);
    _flattenExtractedRoot(tempDir.path);

    final appdataFile = File(p.join(tempDir.path, 'appdata'));
    final manifestFile = File(p.join(tempDir.path, backupManifestName));
    if (!manifestFile.existsSync()) {
      return _reject('WebDAV 预合并拒绝：不支持的旧版备份格式（缺少备份清单）');
    }
    if (!appdataFile.existsSync()) {
      return _reject('WebDAV 预合并拒绝：备份缺少核心配置文件');
    }

    Map<String, dynamic> backupConfig;
    try {
      final decoded = jsonDecode(await appdataFile.readAsString());
      if (decoded is! Map) {
        return _reject('WebDAV 预合并拒绝：备份配置结构异常');
      }
      backupConfig = Map<String, dynamic>.from(decoded);
    } catch (e) {
      return _reject('WebDAV 预合并拒绝：备份配置已损坏 ($e)');
    }
    if (backupConfig['backupFormat'] != 1) {
      return _reject('WebDAV 预合并拒绝：不支持的旧版备份格式');
    }
    final rawSettings = backupConfig['settings'];
    if (rawSettings is! List) {
      return _reject('WebDAV 预合并拒绝：备份配置缺少设置列表');
    }
    final backupSettings = rawSettings.map((e) => e.toString()).toList();
    final embeddedVersion = backupSettings.length > 46
        ? int.tryParse(backupSettings[46])
        : null;
    if (embeddedVersion != expectedVersion) {
      return _reject(
        'WebDAV 预合并拒绝：备份内版本与预期不一致 '
        '(expected: $expectedVersion, embedded: $embeddedVersion)',
      );
    }

    if (!stillCurrent()) {
      return _reject('WebDAV 配置已切换，已丢弃旧备份预合并任务');
    }

    try {
      await verifyBackupDirectory(Directory(tempDir.path));
    } catch (e) {
      return _reject('WebDAV 预合并拒绝：备份完整性校验失败 ($e)');
    }

    if (File(p.join(tempDir.path, 'localFavorite')).existsSync()) {
      return _reject('WebDAV 预合并拒绝：不支持旧版收藏格式备份');
    }
    final favoriteFile = File(p.join(tempDir.path, 'local_favorite.db'));
    final historyFile = File(p.join(tempDir.path, 'history.db'));
    if (!favoriteFile.existsSync() ||
        favoriteFile.lengthSync() == 0 ||
        !historyFile.existsSync() ||
        historyFile.lengthSync() == 0) {
      return _reject('WebDAV 预合并拒绝：备份缺少可合并的收藏或历史数据库');
    }
    if (!_isReadableSqlite(favoriteFile.path)) {
      return _reject('WebDAV 预合并拒绝：备份收藏数据库已损坏');
    }
    if (!_isReadableSqlite(historyFile.path, requiredTable: 'history')) {
      return _reject('WebDAV 预合并拒绝：备份历史数据库已损坏或格式不受支持');
    }

    if (!stillCurrent()) {
      return _reject('WebDAV 配置已切换，已丢弃旧备份预合并任务');
    }

    await LocalFavoritesManager().flushPendingWrites();
    await HistoryManager().flushPendingReadHistory();
    if (!stillCurrent()) {
      return _reject('WebDAV 配置已切换，已丢弃旧备份预合并任务');
    }

    // 写前在隔离副本上同时预检/预演收藏库与历史库，并留存未修改热快照；
    // 若后续任一步配置切换或第二库合并抛错，均回滚已修改的数据库文件并刷新缓存，
    // 防止出现“收藏已写入、历史未合并”的半截子脏状态。
    final dataPath = App.dataPath;
    final favPath = p.join(dataPath, 'local_favorite.db');
    final histPath = p.join(dataPath, 'history.db');
    localFavoritePath = favPath;
    localHistoryPath = histPath;
    final rollbackDir = Directory(p.join(tempDir.path, 'rollback'))
      ..createSync(recursive: true);
    final favRollback = p.join(rollbackDir.path, 'local_favorite.db');
    final histRollback = p.join(rollbackDir.path, 'history.db');
    favoriteRollbackPath = favRollback;
    historyRollbackPath = histRollback;
    final remoteFavoritePath = favoriteFile.path;
    final remoteHistoryPath = historyFile.path;
    final preflightWorkDir = tempDir.path;
    final preflightError = await DatabaseGateway.instance.runExclusive(
      () => Isolate.run(
        () => _preflightMergeDatabases(
          localFavoritePath: favPath,
          localHistoryPath: histPath,
          remoteFavoritePath: remoteFavoritePath,
          remoteHistoryPath: remoteHistoryPath,
          workDir: preflightWorkDir,
          favoriteRollbackPath: favRollback,
          historyRollbackPath: histRollback,
        ),
      ),
    );
    if (preflightError != null) {
      return _reject(
        'WebDAV 预合并拒绝：$preflightError，已阻止写入以避免部分生效',
      );
    }
    if (!stillCurrent()) {
      return _reject('WebDAV 配置已切换，已丢弃旧备份预合并任务');
    }

    // 写前即标记可能已修改：即使数据库内多段事务部分提交后抛错，也能完整回滚到写前快照。
    favoriteMutated = true;
    final favoriteStats = await DatabaseGateway.instance.isolateOp<SyncMergeStats>(
      favPath,
      (localDb) {
        final remoteDb =
            sqlite3.open(favoriteFile.path, mode: OpenMode.readOnly);
        try {
          return mergeLocalFavoritesDatabase(localDb, remoteDb);
        } finally {
          remoteDb.dispose();
        }
      },
    );

    if (!stillCurrent()) {
      await rollbackMutatedDatabases();
      return _reject('WebDAV 配置已切换，已回滚并丢弃旧备份预合并任务');
    }

    if (beforeHistoryMergeForTest != null) {
      await beforeHistoryMergeForTest();
    }

    historyMutated = true;
    final historyStats = await DatabaseGateway.instance.isolateOp<SyncMergeStats>(
      histPath,
      (localDb) {
        final remoteDb =
            sqlite3.open(historyFile.path, mode: OpenMode.readOnly);
        try {
          return mergeHistoryDatabase(localDb, remoteDb);
        } finally {
          remoteDb.dispose();
        }
      },
    );

    if (!stillCurrent()) {
      await rollbackMutatedDatabases();
      return _reject('WebDAV 配置已切换，已回滚并丢弃旧备份预合并任务');
    }

    await _refreshLocalFavoritesCache();
    await _refreshHistoryCache();

    LogManager.addLog(
      LogLevel.info,
      _logTag,
      'Merged older WebDAV backup version $expectedVersion incrementally '
      '(favorites: $favoriteStats, history: $historyStats).',
    );
    return true;
  } catch (e, s) {
    await rollbackMutatedDatabases();
    LogManager.addLog(
      LogLevel.warning,
      _logTag,
      'WebDAV 旧备份预合并失败（已尝试回滚）：$e\n$s',
    );
    return false;
  } finally {
    if (!keepTempDirForRecovery && tempDir != null && tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (e) {
        LogManager.addLog(
          LogLevel.warning,
          _logTag,
          'WebDAV 预合并临时目录清理失败：$e',
        );
      }
    }
  }
}
