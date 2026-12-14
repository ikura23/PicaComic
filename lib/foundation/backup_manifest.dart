import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const backupManifestName = 'picadata-manifest.json';

/// 核心必需备份文件：缺失或校验失败必须中止导入并触发完整回滚。
const Set<String> kBackupCoreFiles = {
  'appdata',
  'local_favorite.db',
  'history.db',
  'cookies.db',
  'download.db',
};

/// 非核心附属条目前缀：单条评论、本地添加缓存等。损坏时隔离而不阻断核心恢复。
const List<String> kBackupOptionalPrefixes = [
  'chapter_comments/',
  'comic_comments/',
  'local_add_comic/',
];

/// 非核心附属文件：缓存数据库、单条评论 JSON、本地添加缓存等。
const Set<String> kBackupOptionalFiles = {
  'details_cache.db',
  'image_translation.db',
  'image_translation_settings.json',
  'image_translation_implicit_data.json',
  'local_comic_folders.json',
  'local_add_comic_ui.json',
  'local_add_comic.marker',
  'chapter_comments.marker',
  'comic_comments.marker',
};

/// 判断备份条目是否为非核心附属文件（损坏可隔离、跳过不阻断核心恢复）。
bool isOptionalBackupFile(String relativeName) {
  final normalized = relativeName.replaceAll('\\', '/');
  if (kBackupCoreFiles.contains(normalized) ||
      kBackupCoreFiles.contains(p.basename(normalized))) {
    return false;
  }
  if (kBackupOptionalFiles.contains(normalized)) return true;
  for (final prefix in kBackupOptionalPrefixes) {
    if (normalized.startsWith(prefix)) return true;
  }
  return false;
}

/// 判断备份条目是否为核心必需文件。
bool isCoreBackupFile(String relativeName) {
  final normalized = relativeName.replaceAll('\\', '/');
  return kBackupCoreFiles.contains(normalized) ||
      kBackupCoreFiles.contains(p.basename(normalized));
}

/// 校验备份目录后的结果，记录被隔离的非核心损坏文件。
class BackupVerifyResult {
  const BackupVerifyResult({this.quarantinedFiles = const []});

  /// 已从备份目录移入 `corrupted_quarantine` 隔离目录的非核心损坏文件名。
  final List<String> quarantinedFiles;
}

/// File digests detect accidental corruption. They do not authenticate a sender.
Future<Map<String, dynamic>> buildBackupManifest(
  Map<String, File> files,
) async {
  final entries = <String, dynamic>{};
  for (final entry in files.entries) {
    final file = entry.value;
    entries[entry.key] = {
      'size': await file.length(),
      'sha256': (await sha256.bind(file.openRead()).single).toString(),
    };
  }
  return {'version': 1, 'files': entries};
}

/// 校验备份目录完整性。
///
/// - 核心必需文件与下载文件缺失或摘要不匹配：抛出 [FormatException] 中止导入；
/// - 非核心附属文件（评论 JSON、缓存 DB、本地添加缓存等）损坏：移入
///   `corrupted_quarantine` 隔离目录并记入 [BackupVerifyResult.quarantinedFiles]，
///   让核心数据继续安全恢复；
/// - 未登记的额外条目：抛出 [FormatException]（防夹带污染）。
Future<BackupVerifyResult> verifyBackupDirectory(Directory root) async {
  final manifest = File(p.join(root.path, backupManifestName));
  final config = jsonDecode(
    await File(p.join(root.path, 'appdata')).readAsString(),
  );
  if (!await manifest.exists()) {
    if (config is Map && config.containsKey('backupFormat')) {
      throw const FormatException('缺少备份清单');
    }
    return const BackupVerifyResult();
  }
  final parsed = jsonDecode(await manifest.readAsString());
  if (parsed is! Map ||
      parsed['version'] != 1 ||
      parsed['files'] is! Map ||
      config is! Map ||
      config['backupFormat'] != 1) {
    throw const FormatException('不支持的备份格式');
  }
  final remaining = Map<String, dynamic>.from(parsed['files'] as Map);
  final quarantineDir = Directory(p.join(root.path, 'corrupted_quarantine'));
  final quarantined = <String>[];

  void quarantine(File file, String name) {
    try {
      if (!quarantineDir.existsSync()) {
        quarantineDir.createSync(recursive: true);
      }
      final target = File(
        p.join(quarantineDir.path, name.replaceAll('/', '__')),
      );
      if (target.existsSync()) {
        target.deleteSync();
      }
      file.renameSync(target.path);
    } catch (_) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
    }
    quarantined.add(name);
  }

  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is Directory) continue;
    if (entity is! File) throw const FormatException('备份含有无效条目');
    final name = p.relative(entity.path, from: root.path).replaceAll('\\', '/');
    if (name == backupManifestName) continue;
    if (name.startsWith('corrupted_quarantine/')) continue;
    final expected = remaining.remove(name);
    if (expected is! Map) {
      throw const FormatException('备份文件校验失败');
    }
    final valid = expected['size'] == await entity.length() &&
        expected['sha256'] ==
            (await sha256.bind(entity.openRead()).single).toString();
    if (valid) continue;
    if (isOptionalBackupFile(name)) {
      // 非核心附属文件损坏：隔离，不阻断核心数据恢复
      quarantine(entity, name);
      continue;
    }
    throw const FormatException('备份文件校验失败');
  }
  if (remaining.isNotEmpty) {
    final missingOptional = <String>[];
    for (final name in remaining.keys) {
      if (isOptionalBackupFile(name)) {
        missingOptional.add(name);
        continue;
      }
      throw const FormatException('备份文件缺失');
    }
    quarantined.addAll(missingOptional);
  }
  return BackupVerifyResult(quarantinedFiles: quarantined);
}
