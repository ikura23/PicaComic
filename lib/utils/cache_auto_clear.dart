import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';

const _autoClearBuckets = [
  'imageCache',
  'cachedNetwork',
  'local_archive_pages',
  'local_archive_covers',
];

Future<void> _autoClearCache(String cachePath, [DateTime? cutoff]) async {
  cutoff ??= DateTime.now().subtract(const Duration(days: 7));
  for (final bucket in _autoClearBuckets) {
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
      // 目录不可访问时跳过当前分组。
    }
  }

  // 接入 ArchiveCacheManager：清理残留 .part 临时文件并按容量上限做 LRU 淘汰。
  try {
    final manager = ArchiveCacheManager(
      pagesDir: '$cachePath${Platform.pathSeparator}local_archive_pages',
      coversDir: '$cachePath${Platform.pathSeparator}local_archive_covers',
    );
    await manager.cleanup();
  } catch (_) {
    // 缓存目录不可访问时不影响启动流程。
  }
}

@visibleForTesting
Future<void> autoClearCacheForTesting(String cachePath, DateTime cutoff) =>
    _autoClearCache(cachePath, cutoff);

Future<void> startClearCache() async {
  final temp = await getTemporaryDirectory();
  await compute(_autoClearCache, temp.path);
  if (temp.path != App.cachePath) {
    await compute(_autoClearCache, App.cachePath);
  }
}
