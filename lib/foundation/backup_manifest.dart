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

/// 校验备份目录后的结果，记录被隔离的非核心损坏文件。
class BackupVerifyResult {
  const BackupVerifyResult({this.quarantinedFiles = const []});

  /// 已从备份目录移入 `corrupted_quarantine` 隔离目录的非核心损坏文件名。
  final List<String> quarantinedFiles;
}

/// File digests detect accidental corruption. They do not authenticate a sender.
Future<Map<String, dynamic>> buildBackupManifest(
  Map<String, File> files, {
  void Function(int bytes)? onChunk,
}) async {
  final entries = <String, dynamic>{};
  for (final entry in files.entries) {
    // Read size and digest from the same stream so a file changing between
    // two separate reads cannot produce a self-inconsistent manifest entry.
    final result = await _digestFile(entry.value, onChunk);
    entries[entry.key] = {
      'size': result.size,
      'sha256': result.sha256,
    };
  }
  return {'version': 1, 'files': entries};
}

Future<({int size, String sha256})> _digestFile(File file, [void Function(int)? onChunk]) async {
  final digest = _DigestSink();
  final input = sha256.startChunkedConversion(digest);
  var size = 0;
  await for (final chunk in file.openRead()) {
    onChunk?.call(chunk.length);
    size += chunk.length;
    input.add(chunk);
  }
  input.close();
  return (size: size, sha256: digest.value.toString());
}

Future<Object?> _decodeJsonFile(
  File file, {
  required String missingMessage,
  required String invalidMessage,
}) async {
  try {
    return jsonDecode(await file.readAsString());
  } on FileSystemException {
    throw FormatException(missingMessage);
  } on FormatException {
    throw FormatException(invalidMessage);
  }
}

Future<bool> _matchesExpectedDigest(
  File file,
  Map<dynamic, dynamic> expected,
) async {
  final ({int size, String sha256}) actual;
  try {
    actual = await _digestFile(file);
  } on FileSystemException {
    throw const FormatException('备份文件校验失败');
  }
  return expected['size'] == actual.size &&
      expected['sha256'] == actual.sha256;
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;

  Digest get value => _value!;

  @override
  void add(Digest data) {
    _value = data;
  }

  @override
  void close() {}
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
  final config = await _decodeJsonFile(
    File(p.join(root.path, 'appdata')),
    missingMessage: '备份文件缺失',
    invalidMessage: '备份格式不受支持',
  );
  if (!await manifest.exists()) {
    if (config is Map && config.containsKey('backupFormat')) {
      throw const FormatException('缺少备份清单');
    }
    return const BackupVerifyResult();
  }
  final parsed = await _decodeJsonFile(
    manifest,
    missingMessage: '备份清单缺失',
    invalidMessage: '备份清单已损坏',
  );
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
    if (await _matchesExpectedDigest(entity, expected)) continue;
    if (isOptionalBackupFile(name)) {
      // 非核心附属文件损坏：隔离，不阻断核心数据恢复
      quarantine(entity, name);
      continue;
    }
    throw const FormatException('备份文件校验失败');
  }
  if (remaining.isNotEmpty) {
    for (final name in remaining.keys) {
      if (isOptionalBackupFile(name)) continue;
      throw const FormatException('备份文件缺失');
    }
  }
  return BackupVerifyResult(quarantinedFiles: quarantined);
}
