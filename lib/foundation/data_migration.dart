import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart' as archive;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _sqliteSidecarSuffixes = ['-wal', '-shm', '-journal'];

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

  /// 实际仍保留在磁盘上的快照目录；快照缺失或已清理时返回 null。
  String? get retainedPath {
    try {
      return snapshotDir.existsSync() ? snapshotDir.path : null;
    } catch (_) {
      return null;
    }
  }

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
        for (final suffix in _sqliteSidecarSuffixes) {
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

    Object? firstError;
    StackTrace? firstStack;
    void attempt(void Function() action) {
      try {
        action();
      } catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }

    for (final fileName in _trackedFiles) {
      attempt(() {
        final targetPath = p.join(dataDir.path, fileName);
        cleanupSqliteSidecars(targetPath);
        final snapFile = File(p.join(snapshotDir.path, fileName));
        if (snapFile.existsSync()) {
          snapFile.copySync(targetPath);
        } else if (File(targetPath).existsSync()) {
          File(targetPath).deleteSync();
        }
        for (final suffix in _sqliteSidecarSuffixes) {
          final snapSidecar = File(p.join(snapshotDir.path, '$fileName$suffix'));
          if (snapSidecar.existsSync()) {
            snapSidecar.copySync('$targetPath$suffix');
          }
        }
      });
    }

    for (final dirName in _trackedDirs) {
      attempt(() {
        final snapDir = Directory(p.join(snapshotDir.path, dirName));
        final targetDir = Directory(p.join(dataDir.path, dirName));
        if (targetDir.existsSync()) {
          targetDir.deleteSync(recursive: true);
        }
        if (snapDir.existsSync()) {
          targetDir.createSync(recursive: true);
          _copyDirectorySync(snapDir, targetDir);
        }
      });
    }

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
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
  for (final suffix in _sqliteSidecarSuffixes) {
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

  /// 回滚未完成且旧下载暂存目录仍存在时返回其真实路径，否则返回 null。
  String? get recoveryPath {
    final saved = _saved;
    if (saved == null) return null;
    try {
      if (!saved.existsSync()) return null;
      // 只有旧文件仍实际留在暂存目录时才提示恢复路径，空目录不算恢复材料。
      for (final (_, oldFile) in _changes) {
        if (oldFile != null && oldFile.existsSync()) {
          return saved.path;
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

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
          for (final suffix in _sqliteSidecarSuffixes) {
            await _setAside(File('$path$suffix'));
          }
        }
        if (_sqliteSidecarSuffixes.any(
          (suffix) => name == 'download.db$suffix',
        )) {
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

  Future<void> _restoreSaved(File target, File saved) async {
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
  }

  Future<void> rollback() async {
    Object? failed;
    for (final (target, saved) in _changes.reversed) {
      try {
        if (saved != null) {
          if (!await saved.exists()) {
            throw FileSystemException('旧文件暂存缺失', saved.path);
          }
          await _restoreSaved(target, saved);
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

/// 导入失败后的单个恢复步骤。
class RecoveryTask {
  const RecoveryTask(this.name, this.run);

  final String name;
  final FutureOr<void> Function() run;
}

/// 顺序执行恢复步骤并隔离每一步异常：某一步失败不会阻断后续步骤，
/// 也不会把异常外抛给导入调用方。
Future<bool> runRecoveryTasksIsolated(
  Iterable<RecoveryTask> tasks, {
  void Function(String name, Object error, StackTrace stack)? onError,
}) async {
  var allSucceeded = true;
  for (final task in tasks) {
    try {
      await task.run();
    } catch (error, stack) {
      allSucceeded = false;
      if (onError != null) {
        try {
          onError(task.name, error, stack);
        } catch (_) {}
      }
    }
  }
  return allSucceeded;
}

/// 生成回滚失败提示，仅列出真实仍存在的恢复材料路径；没有快照时不提快照。
String buildRollbackFailureMessage({
  String? snapshotPath,
  String? downloadRecoveryPath,
}) {
  final snapshot = snapshotPath?.trim();
  final download = downloadRecoveryPath?.trim();
  final hasSnapshot = snapshot != null && snapshot.isNotEmpty;
  final hasDownload = download != null && download.isNotEmpty;
  if (!hasSnapshot && !hasDownload) {
    return '导入失败，自动还原未完成。请暂停同步并检查应用数据目录。';
  }
  final message = StringBuffer('导入失败，自动还原未完成。请暂停同步，并保留以下恢复材料：');
  if (hasSnapshot) {
    message.write('\n回滚快照：$snapshot');
  }
  if (hasDownload) {
    message.write('\n下载恢复材料：$download');
  }
  return message.toString();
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

  const eocdSignature = 0x06054b50;
  const zip64EocdSignature = 0x06064b50;
  const zip64LocatorSignature = 0x07064b50;
  const eocdSize = 22;
  const zip64LocatorSize = 20;
  const zip64EocdFixedSize = 56;
  const maxEocdTail = eocdSize + 0xFFFF + zip64LocatorSize;

  int readUint16(List<int> bytes, int offset) =>
      bytes[offset] | (bytes[offset + 1] << 8);

  int readUint32(List<int> bytes, int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  int readUint64(List<int> bytes, int offset) {
    final low = readUint32(bytes, offset);
    final high = readUint32(bytes, offset + 4);
    if (high > 0x7FFFFFFF) return -1;
    return low + high * 0x100000000;
  }

  List<int> readExact(RandomAccessFile file, int offset, int length) {
    file.setPositionSync(offset);
    final result = <int>[];
    while (result.length < length) {
      final chunk = file.readSync(length - result.length);
      if (chunk.isEmpty) break;
      result.addAll(chunk);
    }
    return result;
  }

  bool hasValidEocd(RandomAccessFile file) {
    final tailSize = fileSize < maxEocdTail ? fileSize : maxEocdTail;
    final tailStart = fileSize - tailSize;
    final tail = readExact(file, tailStart, tailSize);
    if (tail.length != tailSize) return false;

    for (var i = tail.length - eocdSize; i >= 0; i--) {
      if (readUint32(tail, i) != eocdSignature) continue;
      final commentLength = readUint16(tail, i + 20);
      if (i + eocdSize + commentLength != tail.length) continue;

      final eocdOffset = tailStart + i;
      final diskNumber = readUint16(tail, i + 4);
      final centralDirectoryDisk = readUint16(tail, i + 6);
      final entriesOnDisk = readUint16(tail, i + 8);
      final totalEntries = readUint16(tail, i + 10);
      final centralDirectorySize = readUint32(tail, i + 12);
      final centralDirectoryOffset = readUint32(tail, i + 16);
      final needsZip64 =
          diskNumber == 0xFFFF ||
          centralDirectoryDisk == 0xFFFF ||
          entriesOnDisk == 0xFFFF ||
          totalEntries == 0xFFFF ||
          centralDirectorySize == 0xFFFFFFFF ||
          centralDirectoryOffset == 0xFFFFFFFF;

      if (!needsZip64) {
        if (diskNumber != 0 ||
            centralDirectoryDisk != 0 ||
            entriesOnDisk != totalEntries) {
          continue;
        }
        if (centralDirectoryOffset + centralDirectorySize > eocdOffset) {
          continue;
        }
        return true;
      }

      final locatorOffset = eocdOffset - zip64LocatorSize;
      if (locatorOffset < 0) continue;
      final locator = readExact(file, locatorOffset, zip64LocatorSize);
      if (locator.length != zip64LocatorSize ||
          readUint32(locator, 0) != zip64LocatorSignature) {
        continue;
      }
      final zip64Disk = readUint32(locator, 4);
      final zip64EocdOffset = readUint64(locator, 8);
      final totalDisks = readUint32(locator, 16);
      if (zip64Disk != 0 || totalDisks != 1) continue;
      if (zip64EocdOffset < 0 ||
          zip64EocdOffset + zip64EocdFixedSize > locatorOffset) {
        continue;
      }
      final zip64Eocd = readExact(
        file,
        zip64EocdOffset,
        zip64EocdFixedSize,
      );
      if (zip64Eocd.length != zip64EocdFixedSize ||
          readUint32(zip64Eocd, 0) != zip64EocdSignature) {
        continue;
      }
      final recordSize = readUint64(zip64Eocd, 4);
      if (recordSize < 44 ||
          zip64EocdOffset + 12 + recordSize > locatorOffset) {
        continue;
      }
      final zip64DiskNumber = readUint32(zip64Eocd, 16);
      final zip64CdDisk = readUint32(zip64Eocd, 20);
      final zip64EntriesOnDisk = readUint64(zip64Eocd, 24);
      final zip64TotalEntries = readUint64(zip64Eocd, 32);
      final zip64CdSize = readUint64(zip64Eocd, 40);
      final zip64CdOffset = readUint64(zip64Eocd, 48);
      if (zip64DiskNumber != 0 ||
          zip64CdDisk != 0 ||
          zip64EntriesOnDisk < 0 ||
          zip64TotalEntries < 0 ||
          zip64CdSize < 0 ||
          zip64CdOffset < 0 ||
          zip64EntriesOnDisk != zip64TotalEntries) {
        continue;
      }
      if (zip64CdOffset + zip64CdSize > zip64EocdOffset) {
        continue;
      }
      return true;
    }
    return false;
  }

  // 校验 ZIP 魔数与目录结束记录，避免损坏/截断包触发解码器全文件逐字节回扫。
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
    if (!hasValidEocd(raf)) {
      return BackupInspection.invalid(
        '备份压缩包已损坏或被截断（未找到有效的 ZIP 目录结束记录）。',
        fileSizeBytes: fileSize,
      );
    }
  } catch (e) {
    return BackupInspection.invalid(
      '无法读取备份文件，文件可能已损坏或被截断：$e',
      fileSizeBytes: fileSize,
    );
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

    // 一次扫描定位清单与 appdata，保持各自“首次出现”的条目选择。
    archive.ArchiveFile? manifestEntry;
    archive.ArchiveFile? appdataEntry;
    for (final entry in zipArchive) {
      if (!entry.isFile) continue;
      final norm = _normalizeEntryName(entry.name);
      if (manifestEntry == null &&
          (norm == 'picadata-manifest.json' ||
              norm.endsWith('/picadata-manifest.json'))) {
        manifestEntry = entry;
      }
      if (appdataEntry == null &&
          (norm == 'appdata' || norm.endsWith('/appdata'))) {
        appdataEntry = entry;
      }
      if (manifestEntry != null && appdataEntry != null) break;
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

    // 推导统一相对前缀（兼容额外包裹一层根目录的压缩包）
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

(int, int) _readSqliteStats(
  String dbPath,
  (int, int) Function(Database db) read,
) {
  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    return read(db);
  } catch (_) {
    return (0, 0);
  } finally {
    db?.dispose();
  }
}

(int, int) _readLocalFavoriteDbStats(String dbPath) {
  return _readSqliteStats(dbPath, (db) {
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
  });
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
  return _readSqliteStats(dbPath, (db) {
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
  });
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
