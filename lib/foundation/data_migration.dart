import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart' as archive;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// 备份文件体检摘要，用于在正式导入前向用户展示清晰的数据清单与兼容提示。
class BackupInspection {
  const BackupInspection({
    required this.isValid,
    this.errorMessage,
    this.fileSizeBytes = 0,
    this.sourceLabel = '未知版本',
    this.backupTimestamp,
    this.favoriteFolderCount = 0,
    this.favoriteComicCount = 0,
    this.historyCount = 0,
    this.searchHistoryCount = 0,
    this.imageFavoriteCount = 0,
    this.comicSourceCount = 0,
    this.comicSourceNames = const [],
    this.sourceDataKeys = const {},
    this.hasCookies = false,
    this.hasTranslationStore = false,
    this.hasDownloadData = false,
    this.downloadFileCount = 0,
    this.downloadBytes = 0,
    this.hasLocalAddComic = false,
    this.hasComments = false,
    this.isLegacyFavoriteFormat = false,
    this.detectedExternalDownloadPath,
    this.externalDownloadPathUsable = false,
    this.externalDownloadHasDb = false,
    this.needsOnlineSourceHint = false,
  });

  final bool isValid;
  final String? errorMessage;
  final int fileSizeBytes;
  final String sourceLabel;
  final int? backupTimestamp;
  final int favoriteFolderCount;
  final int favoriteComicCount;
  final int historyCount;
  final int searchHistoryCount;
  final int imageFavoriteCount;
  final int comicSourceCount;
  final List<String> comicSourceNames;
  final Set<String> sourceDataKeys;
  final bool hasCookies;
  final bool hasTranslationStore;
  final bool hasDownloadData;
  final int downloadFileCount;
  final int downloadBytes;
  final bool hasLocalAddComic;
  final bool hasComments;
  final bool isLegacyFavoriteFormat;
  final String? detectedExternalDownloadPath;
  final bool externalDownloadPathUsable;
  final bool externalDownloadHasDb;
  final bool needsOnlineSourceHint;

  factory BackupInspection.invalid(String message, {int fileSizeBytes = 0}) {
    return BackupInspection(
      isValid: false,
      errorMessage: message,
      fileSizeBytes: fileSizeBytes,
    );
  }
}

/// 迁移导入执行结果，提供明确的成功状态、可读错误信息与后续引导标记。
class MigrationImportResult {
  const MigrationImportResult({
    required this.success,
    this.errorMessage,
    this.skippedByTimestamp = false,
    this.inspection,
    this.linkedExternalDownloadPath,
    this.needsOnlineSourceHint = false,
    this.quarantinedFiles = const [],
  });

  final bool success;
  final String? errorMessage;
  final bool skippedByTimestamp;
  final BackupInspection? inspection;
  final String? linkedExternalDownloadPath;
  final bool needsOnlineSourceHint;

  /// 非核心损坏文件被隔离的清单（核心数据仍成功恢复）。
  final List<String> quarantinedFiles;
}

/// 导入前本机数据快照，用于在导入中途异常时自动回滚，确保绝不损毁用户原有数据。
class MigrationRollbackSnapshot {
  MigrationRollbackSnapshot._(this.snapshotDir, this.dataDir)
    : _entries = snapshotDir
          .listSync(recursive: true)
          .map((entry) => entry.path)
          .toList();

  final List<String> _entries;

  final Directory snapshotDir;
  final Directory dataDir;

  static const _trackedFiles = [
    'local_favorite.db',
    'local_favorite_temp.db',
    'history_temp.db',
    'history.db',
    'details_cache.db',
    'cookies.db',
    'settings',
    'image_translation.db',
    'image_translation_settings.json',
    'image_translation_implicit_data.json',
    'animated_playback_speed.txt',
    'animated_loop.txt',
    'comic_specific_settings.json',
    'download.db',
    'searchHistory.txt',
    'local_comic_folders.json',
    'local_add_comic_ui.json',
    'localFavorite',
  ];

  static const _trackedDirs = [
    'comic_source',
    'local_add_comic',
    'chapter_comments',
    'comic_comments',
  ];

  /// 在覆写正式数据前创建回滚快照。
  static MigrationRollbackSnapshot create(String dataPath) {
    final dataDir = Directory(dataPath);
    final snapshotDir = dataDir.createTempSync('migration_rollback_');
    try {
      for (final fileName in _trackedFiles) {
        final src = File(p.join(dataPath, fileName));
        if (src.existsSync()) {
          src.copySync(p.join(snapshotDir.path, fileName));
        }
        for (final suffix in const ['-wal', '-shm', '-journal']) {
          final sidecar = File(p.join(dataPath, '$fileName$suffix'));
          if (sidecar.existsSync()) {
            sidecar.copySync(p.join(snapshotDir.path, '$fileName$suffix'));
          }
        }
      }

      for (final dirName in _trackedDirs) {
        final srcDir = Directory(p.join(dataPath, dirName));
        if (srcDir.existsSync()) {
          _copyDirectorySync(
            srcDir,
            Directory(p.join(snapshotDir.path, dirName)),
          );
        }
      }

      return MigrationRollbackSnapshot._(snapshotDir, dataDir);
    } catch (_) {
      // A partially created snapshot must not be left behind or reported as
      // a usable rollback point.
      try {
        snapshotDir.deleteSync(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }
  /// 将快照中的所有文件和目录恢复回正式数据目录。
  void restore() {
    if (!snapshotDir.existsSync() ||
        _entries.any(
          (path) =>
              FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound,
        )) {
      throw StateError('回滚快照缺失');
    }

    for (final fileName in _trackedFiles) {
      final targetPath = p.join(dataDir.path, fileName);
      cleanupSqliteSidecars(targetPath);
      final snapFile = File(p.join(snapshotDir.path, fileName));
      if (snapFile.existsSync()) {
        snapFile.copySync(targetPath);
      } else if (File(targetPath).existsSync()) {
        File(targetPath).deleteSync();
      }
      for (final suffix in const ['-wal', '-shm', '-journal']) {
        final snapSidecar = File(p.join(snapshotDir.path, '$fileName$suffix'));
        if (snapSidecar.existsSync()) {
          snapSidecar.copySync('$targetPath$suffix');
        }
      }
    }

    for (final dirName in _trackedDirs) {
      final snapDir = Directory(p.join(snapshotDir.path, dirName));
      final targetDir = Directory(p.join(dataDir.path, dirName));
      if (targetDir.existsSync()) {
        targetDir.deleteSync(recursive: true);
      }
      if (snapDir.existsSync()) {
        targetDir.createSync(recursive: true);
        _copyDirectorySync(snapDir, targetDir);
      }
    }

  }

  /// 清理本次快照。
  void dispose() {
    if (snapshotDir.existsSync()) {
      try {
        snapshotDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

/// 清理指定 SQLite 数据库旁边的 `-wal`、`-shm` 与 `-journal` 副文件，
/// 避免替换 `.db` 后旧 WAL 或热回滚日志作用于新库导致损坏。
void cleanupSqliteSidecars(String dbPath) {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('$dbPath$suffix');
    if (sidecar.existsSync()) {
      try {
        sidecar.deleteSync();
      } catch (_) {}
    }
  }
}

/// 对指定 SQLite 数据库安全执行 `PRAGMA wal_checkpoint(TRUNCATE)`，确保导出 `.db` 包含全部最新写入。
void checkpointSqliteFileSync(String dbPath) {
  final file = File(dbPath);
  if (!file.existsSync() || file.lengthSync() == 0) return;
  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readWrite);
    db.execute('PRAGMA busy_timeout = 3000;');
    db.execute('PRAGMA wal_checkpoint(TRUNCATE);');
  } catch (_) {
    // 非 WAL 模式或被临时占用时保持静默，由上层继续导出流程。
  } finally {
    db?.dispose();
  }
}

/// Keep overwritten pages on the same volume until the whole import succeeds.
/// Record individual files, including those in existing chapters. Directory
/// differences alone cannot distinguish newly downloaded pages from imports.
class DownloadImport {
  DownloadImport(this.library);

  final Directory library;
  Directory? _saved;
  final _changes = <(File, File?)>[];
  final _created = <Directory>[];

  Future<void> apply(Directory extracted) async {
    if (!await extracted.exists()) return;
    await library.create(recursive: true);
    _saved = await library.createTemp('.restore-');
    await _merge(extracted, library);
  }

  Future<void> _setAside(File target) async {
    final type = await FileSystemEntity.type(target.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      _changes.add((target, null));
      return;
    }
    if (type != FileSystemEntityType.file) {
      throw const FileSystemException('书库中的同名项目不是文件');
    }
    final relative = p.relative(target.path, from: library.path);
    final saved = File(p.join(_saved!.path, relative));
    await saved.parent.create(recursive: true);
    await target.rename(saved.path);
    _changes.add((target, saved));
  }

  Future<void> _merge(Directory input, Directory output) async {
    await for (final entry in input.list(followLinks: false)) {
      final name = p.basename(entry.path);
      final path = p.join(output.path, name);
      if (entry is Directory) {
        final next = Directory(path);
        final existingType = await FileSystemEntity.type(
          path,
          followLinks: false,
        );
        if (existingType == FileSystemEntityType.link) {
          throw FileSystemException('书库中的同名项目是链接，已停止导入', path);
        }
        if (existingType == FileSystemEntityType.file) {
          throw FileSystemException('书库中的同名项目不是文件夹', path);
        }
        if (existingType == FileSystemEntityType.notFound) {
          await next.create();
          _created.add(next);
        }
        await _merge(entry, next);
      } else if (entry is File) {
        if (name == 'download.db' && output.path == library.path) {
          for (final suffix in ['-wal', '-shm', '-journal']) {
            await _setAside(File('$path$suffix'));
          }
        }
        if (name == 'download.db-wal' ||
            name == 'download.db-shm' ||
            name == 'download.db-journal') {
          continue;
        }
        await _setAside(File(path));
        try {
          await entry.rename(path);
        } on FileSystemException {
          await entry.copy(path);
        }
      }
    }
  }

  Future<void> rollback() async {
    Object? failed;
    for (final (target, saved) in _changes.reversed) {
      try {
        if (saved != null) {
          if (!await saved.exists()) {
            throw FileSystemException('旧文件暂存缺失', saved.path);
          }
          try {
            await saved.rename(target.path);
          } on FileSystemException {
            // On Windows a rename over an existing replacement file can fail;
            // remove the imported file only then and keep the saved copy until
            // the original is safely restored.
            if (await target.exists()) {
              await target.delete();
            }
            try {
              await saved.rename(target.path);
            } on FileSystemException {
              await saved.copy(target.path);
              await saved.delete();
            }
          }
        } else if (await target.exists()) {
          await target.delete();
        }
      } on FileSystemException catch (error) {
        failed ??= error;
      }
    }
    for (final dir in _created.reversed) {
      try {
        await dir.delete();
      } on FileSystemException {
        // Leave folders with newly created, unrelated files alone.
      }
    }
    if (failed != null) throw failed;
    _changes.clear();
    _created.clear();
  }

  Future<void> dispose() async {
    final saved = _saved;
    if (saved != null && await saved.exists()) {
      await saved.delete(recursive: true);
    }
    _saved = null;
  }
}

/// 跨分区安全移动目录内容：优先 `rename`，遇到跨挂载点（EXDEV）等错误自动降级为 `copy + delete`。
Future<void> safeMoveDirectory(Directory source, Directory destination) async {
  final absSource = source.absolute;
  final absDest = destination.absolute;
  final from = p.normalize(absSource.path);
  final to = p.normalize(absDest.path);
  if (p.equals(from, to) || p.isWithin(from, to) || p.isWithin(to, from)) {
    throw const FileSystemException('新旧目录不能相同或互相包含');
  }
  if (!absDest.existsSync()) {
    absDest.createSync(recursive: true);
  }

  for (final entity in absSource.listSync(followLinks: false)) {
    if (entity is Link) {
      throw FileSystemException('目录包含无法搬移的链接，已保留原文件', entity.path);
    }
    final baseName = p.basename(entity.path);
    final targetPath = p.join(absDest.path, baseName);
    if (entity is File) {
      final targetFile = File(targetPath);
      if (targetFile.existsSync()) {
        targetFile.deleteSync();
      }
      try {
        await entity.rename(targetPath);
      } on FileSystemException {
        await entity.copy(targetPath);
        await entity.delete();
      }
    } else if (entity is Directory) {
      final nextDest = Directory(targetPath);
      if (!nextDest.existsSync()) {
        nextDest.createSync(recursive: true);
      }
      await safeMoveDirectory(entity, nextDest);
    }
  }

  if (absSource.existsSync()) {
    try {
      await absSource.delete(recursive: true);
    } catch (_) {}
  }
}

/// 判断路径是否属于其他旧包名或系统受限的应用私有沙盒目录（换包名后不可直接访问）。
bool isPrivateAppSandboxPath(String rawPath) {
  final normalized = rawPath.replaceAll('\\', '/').toLowerCase();
  if (normalized.isEmpty) return true;
  if (normalized.contains('/android/data/') &&
      !normalized.contains('/android/data/com.ikura.picacomic')) {
    return true;
  }
  if (normalized.contains('/data/user/') || normalized.contains('/data/data/')) {
    if (!normalized.contains('com.ikura.picacomic')) {
      return true;
    }
  }
  return false;
}

/// 轻量体检 `.picadata` / `.zip` 备份文件。
/// 仅读取 ZIP 目录项并按需提取极少数核心元数据文件，不会把数 GB 下载目录解压到磁盘。
Future<BackupInspection> inspectBackupFile(String filePath) async {
  final file = File(filePath);
  if (!file.existsSync()) {
    return BackupInspection.invalid('未找到选中的备份文件，请重新选择。');
  }
  final fileSize = file.lengthSync();
  if (fileSize < 22) {
    return BackupInspection.invalid(
      '备份文件为空或已截断（大小不足 22 字节）。',
      fileSizeBytes: fileSize,
    );
  }

  // 校验 ZIP 魔数 (PK)
  RandomAccessFile? raf;
  try {
    raf = file.openSync();
    final magic = raf.readSync(2);
    if (magic.length < 2 || magic[0] != 0x50 || magic[1] != 0x4B) {
      return BackupInspection.invalid(
        '该文件不是有效的 .picadata / ZIP 备份包（文件头不匹配）。',
        fileSizeBytes: fileSize,
      );
    }
  } catch (e) {
    return BackupInspection.invalid('无法读取备份文件：$e', fileSizeBytes: fileSize);
  } finally {
    raf?.closeSync();
  }

  archive.InputFileStream? input;
  Directory? tempDir;
  try {
    input = archive.InputFileStream(filePath);
    archive.Archive? zipArchive;
    try {
      zipArchive = archive.ZipDecoder().decodeBuffer(input);
    } catch (e) {
      // 非 OHOS 平台解压损坏/截断 ZIP 时给出明确错误
      return BackupInspection.invalid(
        '备份压缩包已损坏或被截断，无法解压：$e',
        fileSizeBytes: fileSize,
      );
    }
    if (zipArchive.isEmpty) {
      return BackupInspection.invalid('备份压缩包为空，未包含任何数据。',
          fileSizeBytes: fileSize);
    }

    // 若存在 picadata-manifest.json，先做快速完整性预检（条目数量与核心文件存在性）
    archive.ArchiveFile? manifestEntry;
    for (final entry in zipArchive) {
      if (!entry.isFile) continue;
      final norm = _normalizeEntryName(entry.name);
      if (norm == 'picadata-manifest.json' ||
          norm.endsWith('/picadata-manifest.json')) {
        manifestEntry = entry;
        break;
      }
    }
    if (manifestEntry != null) {
      try {
        final raw = utf8.decode(
          manifestEntry.content as List<int>,
          allowMalformed: true,
        );
        final parsed = jsonDecode(raw);
        if (parsed is! Map ||
            parsed['version'] != 1 ||
            parsed['files'] is! Map) {
          return BackupInspection.invalid('备份清单格式不受支持或已损坏。',
              fileSizeBytes: fileSize);
        }
      } catch (e) {
        return BackupInspection.invalid('备份清单损坏，无法解析：$e',
            fileSizeBytes: fileSize);
      }
    }

    // 定位 appdata 条目并推导统一相对前缀（兼容额外包裹一层根目录的压缩包）
    archive.ArchiveFile? appdataEntry;
    for (final entry in zipArchive) {
      if (!entry.isFile) continue;
      final norm = _normalizeEntryName(entry.name);
      if (norm == 'appdata' || norm.endsWith('/appdata')) {
        appdataEntry = entry;
        break;
      }
    }
    if (appdataEntry == null) {
      return BackupInspection.invalid(
        '备份包内缺少核心配置文件 (appdata)，可能不是 PicaComic 备份文件。',
        fileSizeBytes: fileSize,
      );
    }

    final normalizedAppdata = _normalizeEntryName(appdataEntry.name);
    final rootPrefix = normalizedAppdata == 'appdata'
        ? ''
        : normalizedAppdata.substring(
            0, normalizedAppdata.length - 'appdata'.length);

    // 解析 appdata JSON
    Map<String, dynamic> appdataJson;
    try {
      final rawBytes = appdataEntry.content as List<int>;
      final decoded = jsonDecode(utf8.decode(rawBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) {
        return BackupInspection.invalid('appdata 配置结构异常，无法解析。',
            fileSizeBytes: fileSize);
      }
      appdataJson = decoded;
    } catch (e) {
      return BackupInspection.invalid('appdata JSON 解析失败：$e',
          fileSizeBytes: fileSize);
    }

    final settingsList = (appdataJson['settings'] is List)
        ? (appdataJson['settings'] as List).map((e) => e.toString()).toList()
        : <String>[];

    final tsRaw = settingsList.length > 46 ? settingsList[46] : null;
    final backupTimestamp = tsRaw != null ? int.tryParse(tsRaw) : null;

    // 扫描压缩包结构（不解压下载漫画等大文件）
    final comicSourceNames = <String>[];
    final sourceDataKeys = <String>{};
    bool hasCookies = false;
    bool hasTranslationStore = false;
    bool hasDownloadData = false;
    int downloadFileCount = 0;
    int downloadBytes = 0;
    bool hasLocalAddComic = false;
    bool hasComments = false;
    bool isLegacyFavoriteFormat = false;

    archive.ArchiveFile? localFavoriteDbEntry;
    archive.ArchiveFile? legacyFavoriteEntry;
    archive.ArchiveFile? historyDbEntry;
    archive.ArchiveFile? searchHistoryTxtEntry;

    for (final entry in zipArchive) {
      if (!entry.isFile) continue;
      var rel = _normalizeEntryName(entry.name);
      if (rootPrefix.isNotEmpty) {
        if (!rel.startsWith(rootPrefix)) continue;
        rel = rel.substring(rootPrefix.length);
      }
      if (rel.isEmpty) continue;

      if (rel == 'local_favorite.db') {
        localFavoriteDbEntry = entry;
      } else if (rel == 'localFavorite') {
        legacyFavoriteEntry = entry;
        isLegacyFavoriteFormat = true;
      } else if (rel == 'history.db') {
        historyDbEntry = entry;
      } else if (rel == 'searchHistory.txt') {
        searchHistoryTxtEntry = entry;
      } else if (rel == 'cookies.db') {
        hasCookies = entry.size > 0;
      } else if (rel == 'image_translation.db') {
        hasTranslationStore = entry.size > 0;
      } else if (rel.startsWith('comic_source/')) {
        final name = rel.substring('comic_source/'.length);
        if (name.isNotEmpty && !name.contains('/')) {
          if (name.endsWith('.js')) comicSourceNames.add(name);
          if (name.endsWith('.data') && entry.size > 0) {
            sourceDataKeys.add(name.substring(0, name.length - 5));
          }
        }
      } else if (rel.startsWith('local_add_comic/')) {
        hasLocalAddComic = true;
      } else if (rel.startsWith('chapter_comments/') ||
          rel.startsWith('comic_comments/')) {
        hasComments = true;
      } else if (rel.startsWith('download/')) {
        hasDownloadData = true;
        downloadFileCount++;
        downloadBytes += entry.size;
      } else if (rel.contains('/')) {
        // 兼容旧版备份将自定义下载目录名直接放在根目录的情形
        final top = rel.split('/').first;
        const nonDownloadDirs = {
          'comic_source',
          'local_add_comic',
          'chapter_comments',
          'comic_comments',
        };
        if (!nonDownloadDirs.contains(top)) {
          hasDownloadData = true;
          downloadFileCount++;
          downloadBytes += entry.size;
        }
      }
    }

    // 推断来源版本
    final hasTranslationSettings = appdataJson['translationSettings'] is Map;
    final String sourceLabel;
    if (hasTranslationStore || hasTranslationSettings || settingsList.length >= 105) {
      sourceLabel = 'PicaComic 5.x (ccbkv / ikura)';
    } else if (settingsList.length >= 80) {
      sourceLabel = 'PicaComic 4.x (Pacalini / 衍生版)';
    } else {
      sourceLabel = '早期 PicaComic 备份';
    }

    // 仅把极小的 DB 文件解到临时目录统计条数
    tempDir = Directory.systemTemp.createTempSync('pica_inspect_');
    int favFolders = 0;
    int favComics = 0;
    if (localFavoriteDbEntry != null && localFavoriteDbEntry.size > 0) {
      final dbPath = p.join(tempDir.path, 'local_favorite.db');
      File(dbPath).writeAsBytesSync(localFavoriteDbEntry.content as List<int>);
      final stats = _readLocalFavoriteDbStats(dbPath);
      favFolders = stats.$1;
      favComics = stats.$2;
    } else if (legacyFavoriteEntry != null && legacyFavoriteEntry.size > 0) {
      final stats = _readLegacyFavoriteStats(
        legacyFavoriteEntry.content as List<int>,
      );
      favFolders = stats.$1;
      favComics = stats.$2;
    }

    int historyCount = 0;
    int imageFavCount = 0;
    if (historyDbEntry != null && historyDbEntry.size > 0) {
      final dbPath = p.join(tempDir.path, 'history.db');
      File(dbPath).writeAsBytesSync(historyDbEntry.content as List<int>);
      final stats = _readHistoryDbStats(dbPath);
      historyCount = stats.$1;
      imageFavCount = stats.$2;
    }

    // 统计备份中的历史搜索记录数：优先 appdata JSON 的 searchHistory / search，
    // 若为 0 则回退统计包内 searchHistory.txt 的有效行数。
    int searchHistoryCount = 0;
    for (final key in const ['searchHistory', 'search']) {
      final value = appdataJson[key];
      if (value is List) {
        searchHistoryCount = value
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .length;
      }
      if (searchHistoryCount > 0) break;
    }
    if (searchHistoryCount == 0 &&
        searchHistoryTxtEntry != null &&
        searchHistoryTxtEntry.size > 0) {
      try {
        final rawText = utf8.decode(
          searchHistoryTxtEntry.content as List<int>,
          allowMalformed: true,
        );
        searchHistoryCount = rawText
            .split(RegExp(r'\r?\n'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .length;
      } catch (_) {
        searchHistoryCount = 0;
      }
    }

    // 检测原备份中的外部自定义下载目录是否可零拷贝复用
    String? detectedExtPath;
    bool extUsable = false;
    bool extHasDb = false;
    if (settingsList.length > 22 && settingsList[22].trim().isNotEmpty) {
      final candidate = settingsList[22].trim();
      if (!isPrivateAppSandboxPath(candidate)) {
        detectedExtPath = candidate;
        try {
          final dir = Directory(candidate);
          if (dir.existsSync()) {
            // 测试是否具备实际列目录权限
            dir.listSync(followLinks: false);
            extUsable = true;
            extHasDb = File(p.join(candidate, 'download.db')).existsSync();
          }
        } catch (_) {
          extUsable = false;
        }
      }
    }

    final needsOnlineSourceHint =
        comicSourceNames.isEmpty && (favComics > 0 || historyCount > 0);

    return BackupInspection(
      isValid: true,
      fileSizeBytes: fileSize,
      sourceLabel: sourceLabel,
      backupTimestamp: backupTimestamp,
      favoriteFolderCount: favFolders,
      favoriteComicCount: favComics,
      historyCount: historyCount,
      searchHistoryCount: searchHistoryCount,
      imageFavoriteCount: imageFavCount,
      comicSourceCount: comicSourceNames.length,
      comicSourceNames: comicSourceNames,
      sourceDataKeys: sourceDataKeys,
      hasCookies: hasCookies,
      hasTranslationStore: hasTranslationStore,
      hasDownloadData: hasDownloadData,
      downloadFileCount: downloadFileCount,
      downloadBytes: downloadBytes,
      hasLocalAddComic: hasLocalAddComic,
      hasComments: hasComments,
      isLegacyFavoriteFormat: isLegacyFavoriteFormat,
      detectedExternalDownloadPath: detectedExtPath,
      externalDownloadPathUsable: extUsable,
      externalDownloadHasDb: extHasDb,
      needsOnlineSourceHint: needsOnlineSourceHint,
    );
  } catch (e) {
    return BackupInspection.invalid(
      '解析备份包失败，文件可能已损坏：$e',
      fileSizeBytes: fileSize,
    );
  } finally {
    try {
      await input?.close();
    } catch (_) {}
    if (tempDir != null && tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

String _normalizeEntryName(String name) {
  var s = name.replaceAll('\\', '/');
  while (s.startsWith('./')) {
    s = s.substring(2);
  }
  while (s.startsWith('/')) {
    s = s.substring(1);
  }
  return s;
}

(int, int) _readLocalFavoriteDbStats(String dbPath) {
  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    final tables = db
        .select("SELECT name FROM sqlite_master WHERE type='table';")
        .map((row) => row['name'] as String)
        .where((name) =>
            !name.startsWith('sqlite_') &&
            name != 'folder_sync' &&
            name != 'folder_order' &&
            name != 'favorite_tombstones' &&
            name != 'folder_tombstones' &&
            name != 'deleted_items')
        .toList();
    int totalComics = 0;
    for (final table in tables) {
      final escaped = table.replaceAll('"', '""');
      final countRes = db.select('SELECT COUNT(*) AS cnt FROM "$escaped";');
      if (countRes.isNotEmpty) {
        totalComics += (countRes.first['cnt'] as int? ?? 0);
      }
    }
    return (tables.length, totalComics);
  } catch (_) {
    return (0, 0);
  } finally {
    db?.dispose();
  }
}

(int, int) _readLegacyFavoriteStats(List<int> bytes) {
  try {
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    if (decoded is Map) {
      int total = 0;
      for (final value in decoded.values) {
        if (value is List) total += value.length;
      }
      return (decoded.length, total);
    }
  } catch (_) {}
  return (0, 0);
}

(int, int) _readHistoryDbStats(String dbPath) {
  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    final tableNames = db
        .select("SELECT name FROM sqlite_master WHERE type='table';")
        .map((row) => row['name'] as String)
        .toSet();
    int historyCount = 0;
    int imageFavCount = 0;
    if (tableNames.contains('history')) {
      final res = db.select('SELECT COUNT(*) AS cnt FROM history;');
      if (res.isNotEmpty) historyCount = res.first['cnt'] as int? ?? 0;
    }
    if (tableNames.contains('image_favorites')) {
      final res = db.select('SELECT COUNT(*) AS cnt FROM image_favorites;');
      if (res.isNotEmpty) imageFavCount = res.first['cnt'] as int? ?? 0;
    }
    return (historyCount, imageFavCount);
  } catch (_) {
    return (0, 0);
  } finally {
    db?.dispose();
  }
}

void _copyDirectorySync(Directory source, Directory destination) {
  if (!destination.existsSync()) {
    destination.createSync(recursive: true);
  }
  for (final entity in source.listSync()) {
    final targetPath = p.join(destination.path, p.basename(entity.path));
    if (entity is File) {
      entity.copySync(targetPath);
    } else if (entity is Directory) {
      _copyDirectorySync(entity, Directory(targetPath));
    }
  }
}

/// 扫描常见下载/文档目录中最近生成的 `.picadata` 备份文件（按修改时间倒序返回）。
/// 遇到无权限或不存在的目录会自动静默跳过，绝不抛出异常。
Future<List<File>> scanRecentBackupFiles({
  List<String>? searchDirs,
  Duration maxAge = const Duration(hours: 24),
  DateTime? modifiedAfter,
}) async {
  final dirs = searchDirs ?? _defaultBackupSearchDirs();
  final cutoff = modifiedAfter ?? DateTime.now().subtract(maxAge);
  final found = <File>[];
  final seenPaths = <String>{};

  for (final dirPath in dirs) {
    final dir = Directory(dirPath);
    try {
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final lower = p.basename(entity.path).toLowerCase();
        if (!lower.endsWith('.picadata')) continue;
        if (!seenPaths.add(entity.path)) continue;
        final stat = entity.statSync();
        if (stat.size >= 22 && !stat.modified.isBefore(cutoff)) {
          found.add(entity);
        }
      }
    } catch (_) {
      // Android 11+ 未授存储权限或系统受限目录时静默跳过
    }
  }

  found.sort((a, b) {
    try {
      return b.lastModifiedSync().compareTo(a.lastModifiedSync());
    } catch (_) {
      return 0;
    }
  });
  return found;
}

List<String> _defaultBackupSearchDirs() {
  if (Platform.isAndroid) {
    return const [
      '/storage/emulated/0/Download',
      '/storage/emulated/0/Documents',
      '/storage/emulated/0/Download/PicaComic',
      '/storage/emulated/0/PicaComic',
    ];
  }
  if (Platform.isWindows) {
    final userProfile = Platform.environment['USERPROFILE'];
    if (userProfile != null && userProfile.isNotEmpty) {
      return [
        p.join(userProfile, 'Downloads'),
        p.join(userProfile, 'Documents'),
        p.join(userProfile, 'Desktop'),
      ];
    }
  }
  final home = Platform.environment['HOME'];
  if (home != null && home.isNotEmpty) {
    return [
      p.join(home, 'Downloads'),
      p.join(home, 'Documents'),
    ];
  }
  return const [];
}
