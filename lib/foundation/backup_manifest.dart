import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const backupManifestName = 'picadata-manifest.json';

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

Future<void> verifyBackupDirectory(Directory root) async {
  final manifest = File(p.join(root.path, backupManifestName));
  final config = jsonDecode(
    await File(p.join(root.path, 'appdata')).readAsString(),
  );
  if (!await manifest.exists()) {
    if (config is Map && config.containsKey('backupFormat')) {
      throw const FormatException('缺少备份清单');
    }
    return;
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
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is Directory) continue;
    if (entity is! File) throw const FormatException('备份含有无效条目');
    final name = p.relative(entity.path, from: root.path).replaceAll('\\', '/');
    if (name == backupManifestName) continue;
    final expected = remaining.remove(name);
    if (expected is! Map ||
        expected['size'] != await entity.length() ||
        expected['sha256'] !=
            (await sha256.bind(entity.openRead()).single).toString()) {
      throw const FormatException('备份文件校验失败');
    }
  }
  if (remaining.isNotEmpty) throw const FormatException('备份文件缺失');
}
