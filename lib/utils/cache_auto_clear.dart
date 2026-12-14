import 'package:pica_comic/foundation/app.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 清除长期未使用的缓存
Future<void> _autoClearCache(String cachePath) async {
  final cutoff = DateTime.now().subtract(const Duration(days: 7));
  for (final bucket in ['imageCache', 'cachedNetwork', 'local_archive_pages']) {
    final dir = Directory('$cachePath${Platform.pathSeparator}$bucket');
    try {
      if (!await dir.exists()) continue;
      await for (final file in dir.list(followLinks: false)) {
        if (file is! File) continue;
        try {
          final stat = await file.stat();
          if (stat.modified.isBefore(cutoff) &&
              stat.accessed.isBefore(cutoff)) {
            await file.delete();
          }
        } on FileSystemException {
          // 文件可能正在使用或已被系统清除。
        }
      }
    } on FileSystemException {
      continue;
    }
  }
}

Future<void> startClearCache() async {
  final temp = await getTemporaryDirectory();
  await compute(_autoClearCache, temp.path);
  if (temp.path != App.cachePath) await compute(_autoClearCache, App.cachePath);
}
