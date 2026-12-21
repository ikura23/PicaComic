// 26121718 SLIM5 隔离行为测试：缓存扫描、清理、过期与详情缓存。
// 仅使用临时目录与公开/测试入口，不读取真实用户数据、不触发网络。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/comic_details_cache.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/utils/cache_auto_clear.dart';
import 'package:sqlite3/sqlite3.dart';

ComicInfoData _details(
  String sourceKey,
  String comicId, {
  String title = '标题',
  String author = '作者',
  Map<String, List<String>>? tags,
}) {
  return ComicInfoData(
    title,
    author,
    'cover',
    'desc',
    tags ?? const {
      '动作': ['热血'],
    },
    null,
    null,
    null,
    0,
    null,
    sourceKey,
    comicId,
  );
}

({int time, String data}) _storedDetailsRow(
  String dbPath,
  String sourceKey,
  String comicId,
) {
  final db = sqlite3.open(dbPath);
  try {
    final rows = db.select(
      'SELECT data, time FROM details_cache '
      'WHERE source_key = ? AND comic_id = ?;',
      [sourceKey, comicId],
    );
    expect(rows, isNotEmpty);
    return (
      time: rows.first[1] as int,
      data: rows.first[0] as String,
    );
  } finally {
    db.dispose();
  }
}

int _detailsCount(String dbPath) {
  final db = sqlite3.open(dbPath);
  try {
    return db
        .select('SELECT COUNT(*) FROM details_cache;')
        .first[0] as int;
  } finally {
    db.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory suiteRoot;
  var caseIndex = 0;

  Directory nextDir() {
    caseIndex++;
    return Directory('${suiteRoot.path}/case$caseIndex')
      ..createSync(recursive: true);
  }

  setUpAll(() async {
    suiteRoot = await Directory.systemTemp.createTemp('pica-slim5-cache-');
    Directory('${suiteRoot.path}/appdata').createSync(recursive: true);
    Directory('${suiteRoot.path}/appcache').createSync(recursive: true);
    App.dataPath = '${suiteRoot.path}/appdata';
    App.cachePath = '${suiteRoot.path}/appcache';
  });

  tearDownAll(() async {
    ComicDetailsCache.closeExistingForMaintenance();
    try {
      if (await suiteRoot.exists()) {
        await suiteRoot.delete(recursive: true);
      }
    } catch (_) {}
  });

  setUp(() {
    CacheManager.instance = null;
    ComicDetailsCache.maxEntries = 2000;
  });

  tearDown(() {
    CacheManager.instance = null;
    ComicDetailsCache.closeExistingForMaintenance();
    ComicDetailsCache.maxEntries = 2000;
  });

  group('scanCacheDirectory', () {
    test('递归统计保留文件大小，只删除过期的未登记文件并报告缺失项', () {
      final root = nextDir();
      final cacheDir = Directory('${root.path}/cache')..createSync();
      final old = DateTime.now().subtract(const Duration(hours: 2));
      final tracked = File('${cacheDir.path}/0/tracked.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(10, 1))
        ..setLastModifiedSync(old);
      final nested = File('${cacheDir.path}/sub/nested.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(4, 2))
        ..setLastModifiedSync(old);
      final oldOrphan = File('${cacheDir.path}/0/orphan-old.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(6, 3))
        ..setLastModifiedSync(old);
      final freshOrphan = File('${cacheDir.path}/0/orphan-fresh.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(3, 4));
      final emptyDir = Directory('${cacheDir.path}/0/empty-dir')
        ..createSync(recursive: true);
      final cutoffMs = DateTime.now()
          .subtract(const Duration(minutes: 10))
          .millisecondsSinceEpoch;

      final result = scanCacheDirectory(
        cacheDir.path,
        {'0/tracked.bin', 'sub/nested.bin', '1/missing.bin'},
        cutoffMs,
      );

      expect(result.size, 10 + 4 + 3);
      expect(result.removedFiles, 1);
      expect(result.removedBytes, 6);
      expect(result.missingEntries, ['1/missing.bin']);
      expect(oldOrphan.existsSync(), isFalse);
      expect(tracked.existsSync(), isTrue);
      expect(nested.existsSync(), isTrue);
      expect(freshOrphan.existsSync(), isTrue);
      expect(emptyDir.existsSync(), isTrue);
    });

    test('缓存目录不存在时返回空统计并保留缺失项', () {
      final root = nextDir();
      final result = scanCacheDirectory(
        '${root.path}/missing',
        {'a/b'},
        0,
      );
      expect(result.size, 0);
      expect(result.removedFiles, 0);
      expect(result.removedBytes, 0);
      expect(result.missingEntries, ['a/b']);
    });
  });

  group('CacheManager', () {
    test('扫描清理过期未登记文件，新文件计入大小并保留', () async {
      final root = nextDir();
      final cacheDir = Directory('${root.path}/cache')..createSync();
      final stale = File('${cacheDir.path}/0/orphan-old.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(5, 1))
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
      final fresh = File('${cacheDir.path}/0/orphan-fresh.bin')
        ..writeAsBytesSync([1, 2]);
      final manager =
          CacheManager.createForTest(cacheDir.path, '${root.path}/cache.db');
      await manager.checkCache();

      expect(manager.currentSize, 2);
      expect(stale.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue);
    });

    test('重启扫描删除缺失文件的缓存行并更新大小', () async {
      final root = nextDir();
      final cacheDir = Directory('${root.path}/cache')..createSync();
      final fresh = File('${cacheDir.path}/0/orphan-fresh.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2]);
      final dbPath = '${root.path}/cache.db';
      final manager = CacheManager.createForTest(cacheDir.path, dbPath);
      await manager.checkCache();
      const key = 'gone-key';
      await manager.writeCache(key, Uint8List.fromList([1, 2, 3, 4]));
      final path = await manager.findCache(key);
      expect(path, isNotNull);
      File(path!).deleteSync();

      final restarted = CacheManager.createForTest(cacheDir.path, dbPath);
      await restarted.checkCache();

      expect(await restarted.findCache(key), isNull);
      expect(restarted.currentSize, fresh.lengthSync());
      expect(fresh.existsSync(), isTrue);
    });

    test('写入、覆盖、类型与删除保持路径范围、大小统计和旧文件清理', () async {
      final root = nextDir();
      final cacheDir = '${root.path}/cache';
      final manager =
          CacheManager.createForTest(cacheDir, '${root.path}/cache.db');
      await manager.checkCache();
      expect(manager.currentSize, 0);

      const key = 'k1';
      await manager.writeCache(key, Uint8List.fromList([1, 2, 3, 4, 5]));
      expect(manager.currentSize, 5);
      final firstPath = await manager.findCache(key);
      expect(firstPath, isNotNull);
      expect(firstPath!.startsWith('$cacheDir/'), isTrue);
      expect(File(firstPath).readAsBytesSync(), [1, 2, 3, 4, 5]);

      manager.setType(key, 'jpg');
      await manager.findCache(key);
      expect(manager.getType(key), 'jpg');

      await manager.writeCache(key, Uint8List.fromList([9, 9, 9]));
      expect(manager.currentSize, 3);
      expect(File(firstPath).existsSync(), isFalse);
      final secondPath = await manager.findCache(key);
      expect(secondPath, isNotNull);
      expect(secondPath, isNot(firstPath));
      expect(File(secondPath!).readAsBytesSync(), [9, 9, 9]);
      expect(manager.getType(key), isNull);

      await manager.delete(key);
      expect(await manager.findCache(key), isNull);
      expect(File(secondPath).existsSync(), isFalse);
      expect(manager.currentSize, 0);
      await manager.delete('missing-key');

      await manager.writeCache('k2', Uint8List.fromList([7, 7]));
      await manager.clear();
      expect(await manager.findCache('k2'), isNull);
      expect(manager.currentSize, 0);
      expect(Directory(cacheDir).existsSync(), isTrue);
      expect(Directory(cacheDir).listSync().whereType<File>(), isEmpty);
    });

    test('checkCache 清理过期条目、文件与类型并刷新大小', () async {
      final root = nextDir();
      final manager = CacheManager.createForTest(
          '${root.path}/cache', '${root.path}/cache.db');
      await manager.checkCache();
      const key = 'expired-key';
      await manager.writeCache(
        key,
        Uint8List.fromList([1, 2, 3, 4]),
        -1000,
      );
      final path = await manager.findCache(key);
      expect(path, isNotNull);
      manager.setType(key, 'png');
      await manager.findCache(key);
      expect(manager.getType(key), 'png');

      await manager.checkCache();

      expect(File(path!).existsSync(), isFalse);
      expect(manager.getType(key), isNull);
      expect(manager.currentSize, 0);
      final db = sqlite3.open('${root.path}/cache.db');
      try {
        expect(db.select('SELECT COUNT(*) FROM cache;').first[0], 0);
      } finally {
        db.dispose();
      }
    });

    test('超过容量上限时触发清理并删除刚写入条目', () async {
      final root = nextDir();
      final manager = CacheManager.createForTest(
          '${root.path}/cache', '${root.path}/cache.db');
      await manager.checkCache();
      manager.setLimitSize(0);
      await manager.writeCache('evict-me', Uint8List.fromList([1, 2, 3, 4, 5]));

      expect(await manager.findCache('evict-me'), isNull);
      expect(manager.currentSize, 0);
      final files = Directory('${root.path}/cache')
          .listSync(recursive: true)
          .whereType<File>();
      expect(files, isEmpty);
    });

    test('按前缀（含通配符字面量）与关键词删除对应条目和文件', () async {
      final root = nextDir();
      final manager = CacheManager.createForTest(
          '${root.path}/cache', '${root.path}/cache.db');
      await manager.checkCache();
      await manager.writeCache('pageTranslation@1', Uint8List.fromList([1]));
      await manager.writeCache('pageTranslation@2', Uint8List.fromList([1]));
      await manager.writeCache('other', Uint8List.fromList([1]));
      final p1 = await manager.findCache('pageTranslation@1');
      final p2 = await manager.findCache('pageTranslation@2');
      expect(p1, isNotNull);
      expect(p2, isNotNull);

      expect(await manager.deleteByPrefix('pageTranslation@'), 2);
      expect(File(p1!).existsSync(), isFalse);
      expect(File(p2!).existsSync(), isFalse);
      expect(await manager.findCache('other'), isNotNull);

      await manager.writeCache('a%b', Uint8List.fromList([2]));
      await manager.writeCache('axb', Uint8List.fromList([2]));
      expect(await manager.deleteByPrefix('a%b'), 1);
      expect(await manager.findCache('a%b'), isNull);
      expect(await manager.findCache('axb'), isNotNull);

      await manager.writeCache('foo-keyword-bar', Uint8List.fromList([3]));
      await manager.writeCache('baz', Uint8List.fromList([3]));
      await manager.deleteKeyword('keyword');
      expect(await manager.findCache('foo-keyword-bar'), isNull);
      expect(await manager.findCache('baz'), isNotNull);
    });

    test('CachingFile 分块写入并提交，取消时删除未完成文件', () async {
      final root = nextDir();
      final manager = CacheManager.createForTest(
          '${root.path}/cache', '${root.path}/cache.db');
      await manager.checkCache();

      final sink = await manager.openWrite('chunks');
      final data = Uint8List(1024 * 1024 + 10);
      data.fillRange(0, data.length, 7);
      await sink.writeBytes(data.sublist(0, 600 * 1024));
      await sink.writeBytes(data.sublist(600 * 1024));
      await sink.writeBytes([1, 2, 3]);
      await sink.close();

      final path = await manager.findCache('chunks');
      expect(path, isNotNull);
      final bytes = File(path!).readAsBytesSync();
      expect(bytes.length, data.length + 3);
      expect(bytes.sublist(0, 8), List<int>.filled(8, 7));
      expect(bytes.sublist(bytes.length - 3), [1, 2, 3]);
      expect(manager.currentSize, data.length + 3);

      final partial = await manager.openWrite('cancelled');
      await partial.writeBytes([4, 5, 6]);
      await partial.cancel();
      expect(partial.file.existsSync(), isFalse);
      await partial.cancel();
      expect(await manager.findCache('cancelled'), isNull);
    });
  });

  group('ComicDetailsCache', () {
    test('写入、读取、同步搜索索引与本地源不缓存', () {
      final root = nextDir();
      final dbPath = '${root.path}/details.db';
      final cache = ComicDetailsCache.openForTesting(dbPath);
      addTearDown(cache.close);

      final details = _details(
        'picacg',
        'c1',
        tags: const {
          '动作': [' 热血 ', ' '],
          '': ['纯爱'],
        },
      );
      cache.update('picacg', 'c1', details);
      final found = cache.find('picacg', 'c1');
      expect(found, isNotNull);
      expect(found!.title, '标题');
      expect(found.subTitle, '作者');
      expect(found.tags['动作'], [' 热血 ', ' ']);
      expect(cache.find('picacg', 'missing'), isNull);

      cache.update('local', 'c2', _details('local', 'c2'));
      expect(cache.find('local', 'c2'), isNull);

      final index = cache.readAllSearchIndex();
      expect(index.keys.toList(), ['c1']);
      expect(index['c1']?.author, '作者');
      expect(
        index['c1']?.tags,
        unorderedEquals(['动作:热血', '纯爱']),
      );
    });

    test('相同内容重复写入不更新时间，内容变化才更新', () async {
      final root = nextDir();
      final dbPath = '${root.path}/details.db';
      final cache = ComicDetailsCache.openForTesting(dbPath);
      addTearDown(cache.close);

      cache.update('src', 'c1', _details('src', 'c1', title: 'A'));
      final first = _storedDetailsRow(dbPath, 'src', 'c1');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      cache.update('src', 'c1', _details('src', 'c1', title: 'A'));
      final same = _storedDetailsRow(dbPath, 'src', 'c1');
      expect(same.time, first.time);
      expect(same.data, first.data);

      await Future<void>.delayed(const Duration(milliseconds: 15));
      cache.update('src', 'c1', _details('src', 'c1', title: 'B'));
      final changed = _storedDetailsRow(dbPath, 'src', 'c1');
      expect(changed.time, greaterThan(first.time));
      expect(changed.data, isNot(first.data));
      expect(cache.find('src', 'c1')?.title, 'B');
    });

    test('损坏的 JSON 条目会被丢弃且不影响其他缓存', () {
      final root = nextDir();
      final dbPath = '${root.path}/details.db';
      final cache = ComicDetailsCache.openForTesting(dbPath);
      addTearDown(cache.close);

      cache.update('src', 'good', _details('src', 'good'));
      cache.update('src', 'bad', _details('src', 'bad'));
      final raw = sqlite3.open(dbPath);
      try {
        raw.execute(
          "UPDATE details_cache SET data = '{broken' "
          "WHERE source_key = 'src' AND comic_id = 'bad';",
        );
      } finally {
        raw.dispose();
      }

      expect(cache.find('src', 'bad'), isNull);
      expect(cache.find('src', 'good'), isNotNull);
      final check = sqlite3.open(dbPath);
      try {
        expect(
          check
              .select(
                "SELECT COUNT(*) FROM details_cache "
                "WHERE source_key = 'src' AND comic_id = 'bad';",
              )
              .first[0],
          0,
        );
      } finally {
        check.dispose();
      }
    });

    test('打开时按 maxEntries 淘汰最旧条目', () {
      final root = nextDir();
      final dbPath = '${root.path}/details.db';
      final seed = ComicDetailsCache.openForTesting(dbPath);
      addTearDown(seed.close);
      for (var i = 0; i < 3; i++) {
        seed.update('src', 'c$i', _details('src', 'c$i', title: 'T$i'));
      }
      seed.close();

      ComicDetailsCache.maxEntries = 2;
      final pruned = ComicDetailsCache.openForTesting(dbPath);
      addTearDown(pruned.close);
      expect(_detailsCount(dbPath), 2);
      expect(pruned.find('src', 'c0'), isNull);
      expect(pruned.find('src', 'c1'), isNotNull);
      expect(pruned.find('src', 'c2'), isNotNull);
    });

    test('维护关闭后访问安全返回且重开工厂实例恢复', () {
      final root = nextDir();
      final dbPath = '${root.path}/details.db';
      final cache = ComicDetailsCache.openForTesting(dbPath);
      addTearDown(cache.close);
      cache.update('src', 'c1', _details('src', 'c1'));
      expect(cache.isClosed, isFalse);

      cache.closeForMaintenance();
      expect(cache.isClosed, isTrue);
      cache.closeForMaintenance();
      expect(cache.isClosed, isTrue);
      expect(cache.find('src', 'c1'), isNull);
      expect(cache.readAllSearchIndex(), isEmpty);
      cache.update('src', 'c1', _details('src', 'c1'));
      cache.close();
      expect(cache.isClosed, isFalse);
      expect(cache.find('src', 'c1'), isNull);
    });

    test('closeExistingForMaintenance 仅关闭已存在单例，下次访问重连', () {
      final singleton = ComicDetailsCache();
      expect(identical(ComicDetailsCache(), singleton), isTrue);
      singleton.update('src', 'single', _details('src', 'single'));
      expect(singleton.find('src', 'single'), isNotNull);

      ComicDetailsCache.closeExistingForMaintenance();
      expect(singleton.isClosed, isTrue);
      final reopened = ComicDetailsCache();
      expect(identical(reopened, singleton), isFalse);
      expect(reopened.isClosed, isFalse);
      expect(reopened.find('src', 'single'), isNotNull);
      reopened.close();
    });
  });

  group('cache_auto_clear', () {
    test('按截止时间清理过期文件并保留嵌套目录与其他目录', () async {
      final root = nextDir();
      final imageDir = Directory('${root.path}/imageCache')..createSync();
      final old = File('${imageDir.path}/old.bin')..writeAsStringSync('old');
      old.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 10)),
      );
      final nestedDir = Directory('${imageDir.path}/nested')..createSync();
      final nested = File('${nestedDir.path}/keep.bin')
        ..writeAsStringSync('nested');
      final otherDir = Directory('${root.path}/other')..createSync();
      final other = File('${otherDir.path}/keep.bin')
        ..writeAsStringSync('other');

      await autoClearCacheForTesting(
        root.path,
        DateTime.now().add(const Duration(days: 1)),
      );

      expect(old.existsSync(), isFalse);
      expect(nested.existsSync(), isTrue);
      expect(other.existsSync(), isTrue);
    });

    test('近期文件保留，残留 .part 与过期封面由归档缓存清理', () async {
      final root = nextDir();
      final imageDir = Directory('${root.path}/imageCache')..createSync();
      final recentImage = File('${imageDir.path}/recent.img')
        ..writeAsStringSync('recent');
      final pagesDir = Directory('${root.path}/local_archive_pages')
        ..createSync();
      final part = File('${pagesDir.path}/leftover.part')
        ..writeAsStringSync('part');
      final page = File('${pagesDir.path}/page.jpg')
        ..writeAsStringSync('page');
      final coversDir = Directory('${root.path}/local_archive_covers')
        ..createSync();
      final oldCover = File('${coversDir.path}/old-cover.jpg')
        ..writeAsStringSync('old');
      oldCover.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 40)),
      );
      final newCover = File('${coversDir.path}/new-cover.jpg')
        ..writeAsStringSync('new');

      await autoClearCacheForTesting(
        root.path,
        DateTime.now().subtract(const Duration(days: 7)),
      );

      expect(recentImage.existsSync(), isTrue);
      expect(part.existsSync(), isFalse);
      expect(page.existsSync(), isTrue);
      expect(oldCover.existsSync(), isFalse);
      expect(newCover.existsSync(), isTrue);
    });

    test('缓存根目录不存在时不抛异常', () async {
      final root = nextDir();
      await autoClearCacheForTesting(
        '${root.path}/missing',
        DateTime.now(),
      );
    });
  });
}
