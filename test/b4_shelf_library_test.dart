import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/local_library_runtime.dart';
import 'package:pica_comic/foundation/local_library_search.dart';
import 'package:pica_comic/pages/local_add_comic.dart';

LocalLibraryComic _makeComic({
  required String folderId,
  required String title,
  String? path,
  LocalComicMetadata? meta,
  String chapterTitle = '第1话',
}) {
  final comicPath = path ?? '/synthetic/$title';
  return LocalLibraryComic(
    folderId: folderId,
    title: title,
    path: comicPath,
    coverPath: '$comicPath/1.jpg',
    modifiedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    metadata: meta,
    chapters: [
      LocalLibraryChapter(
        id: '$comicPath/ch1',
        title: chapterTitle,
        path: '$comicPath/$chapterTitle',
        pageCount: 1,
      ),
    ],
  );
}

Future<void> _waitFor(
  bool Function() condition, {
  int tries = 400,
}) async {
  for (var i = 0; i < tries; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('timeout waiting for condition');
}

bool _samePath(String a, String b) {
  return p.normalize(p.absolute(a)).toLowerCase() ==
      p.normalize(p.absolute(b)).toLowerCase();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory tempAppData;

  setUpAll(() {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    tempRoot = Directory(
      p.join(Directory.current.path, 'build', 'b4_shelf_lib_$stamp'),
    )..createSync(recursive: true);
    tempAppData = Directory(p.join(tempRoot.path, 'appdata'))
      ..createSync(recursive: true);
    App.dataPath = tempAppData.path;
    App.cachePath = p.join(tempAppData.path, 'cache');
    Directory(App.cachePath).createSync(recursive: true);
  });

  tearDown(() async {
    final shelf = LocalLibraryController.instance;
    shelf.debugScanFolderOverride = null;
    for (final folder in List<LocalComicFolderEntry>.of(shelf.folders)) {
      await shelf.removeFolder(folder.id);
    }
  });

  tearDownAll(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('B04 书库搜索索引与刷新协调', () {
    test('搜索文本涵盖标题/作者/标签/来源/章节且多关键词 AND 命中', () {
      final meta = const LocalComicMetadata(
        title: '源标题',
        author: '作者甲',
        tags: ['全彩', '汉化'],
        sourceKey: 'jm',
      );
      final comic = _makeComic(
        folderId: 'f1',
        title: '作品 10',
        path: '/synthetic/作品 10',
        meta: meta,
        chapterTitle: '第2话',
      );
      final haystack = buildLocalComicSearchHaystack(comic, meta);
      expect(haystack, contains('作品 10'));
      expect(haystack, contains('源标题'));
      expect(haystack, contains('作者甲'));
      expect(haystack, contains('全彩'));
      expect(haystack, contains('jm'));
      expect(haystack, contains('第2话'));
      expect(haystack, contains('/synthetic/作品 10'));

      final index = LocalShelfSearchIndex<LocalLibraryComic>();
      String builder(LocalLibraryComic c) =>
          buildLocalComicSearchHaystack(c, c.metadata);
      expect(index.filter([comic], '作者甲 全彩', builder), [comic]);
      expect(index.filter([comic], '第2话', builder), [comic]);
      expect(index.filter([comic], '不存在的词', builder), isEmpty);
      final list = [comic];
      expect(identical(index.filter(list, '   ', builder), list), isTrue);

      final before = index.buildCount;
      index.filter([comic], '源标题', builder);
      expect(index.buildCount, before, reason: '同一对象检索文本应命中缓存');
      index.clear();
      expect(index.buildCount, 0);
    });

    test('大库 3000 条合成书库搜索缓存只构建一次且结果准确', () {
      final items = <LocalLibraryComic>[];
      for (var i = 1; i <= 3000; i++) {
        final meta = i % 100 == 0
            ? LocalComicMetadata(
                title: '作品 $i',
                author: '作者$i',
                tags: const ['精选'],
                sourceKey: 'synthetic',
              )
            : null;
        items.add(
          _makeComic(
            folderId: 'big',
            title: 'Book $i',
            path: '/synthetic/Book $i',
            meta: meta,
          ),
        );
      }
      final index = LocalShelfSearchIndex<LocalLibraryComic>();
      String builder(LocalLibraryComic c) =>
          buildLocalComicSearchHaystack(c, c.metadata);

      final curated = index.filter(items, '精选', builder);
      expect(curated, hasLength(30));
      final byAuthor = index.filter(items, '作者2500', builder);
      expect(byAuthor, hasLength(1));
      expect(byAuthor.single.title, 'Book 2500');
      expect(byAuthor.single.metadata?.title, '作品 2500');
      final byMultiToken = index.filter(items, 'book 2999', builder);
      expect(byMultiToken.map((e) => e.title).toList(), ['Book 2999']);
      expect(index.buildCount, items.length,
          reason: '每个对象的检索文本只应构建一次');
    });

    test('刷新协调器丢弃过期令牌与失效文件夹', () {
      final coordinator = LocalRefreshCoordinator();
      final first = coordinator.begin('folder');
      expect(coordinator.isCurrent('folder', first), isTrue);
      final second = coordinator.begin('folder');
      expect(coordinator.isCurrent('folder', first), isFalse);
      expect(coordinator.isCurrent('folder', second), isTrue);
      coordinator.invalidate('folder');
      expect(coordinator.isCurrent('folder', second), isFalse);
      final third = coordinator.begin('folder');
      coordinator.forget('folder');
      expect(coordinator.isCurrent('folder', third), isFalse);
    });
  });

  group('B04 本地书库控制器', () {
    test('真实目录扫描、刷新、搜索命中且原件保持不变', () async {
      final root = Directory(p.join(tempRoot.path, 'real_shelf'))
        ..createSync(recursive: true);
      final bookA = Directory(p.join(root.path, 'Book A'))..createSync();
      final imageA = File(p.join(bookA.path, '1.jpg'))
        ..writeAsBytesSync([1, 2, 3], flush: true);
      final bookB = Directory(p.join(root.path, 'Book B'))..createSync();
      File(p.join(bookB.path, '1.jpg')).writeAsBytesSync([4], flush: true);

      final shelf = LocalLibraryController.instance;
      final entry = await shelf.addFolder(root.path);
      expect(shelf.errorFor(entry.id), isNull);
      expect(shelf.comicsFor(entry.id), hasLength(2));

      await LocalComicMetadataStore.instance.save(
        bookA.path,
        const LocalComicMetadata(
          title: '作品A',
          author: '作者甲',
          tags: ['全彩'],
          sourceKey: 'jm',
        ),
      );
      await shelf.refreshFolder(entry.id);

      final refreshed = shelf.comicsFor(entry.id).firstWhere(
        (c) => _samePath(c.path, bookA.path),
      );
      expect(refreshed.metadata?.author, '作者甲');
      expect(
        buildLocalComicSearchHaystack(refreshed, refreshed.metadata),
        contains('作者甲'),
      );

      final index = LocalShelfSearchIndex<LocalLibraryComic>();
      final hits = index.filter(
        shelf.comicsFor(entry.id),
        '作者甲 全彩',
        (c) => buildLocalComicSearchHaystack(c, c.metadata),
      );
      expect(hits.map((e) => e.path).toList(), [refreshed.path]);
      expect(imageA.existsSync(), isTrue);
      expect(imageA.readAsBytesSync(), [1, 2, 3]);
      expect(File(p.join(bookB.path, '1.jpg')).existsSync(), isTrue);
    });

    test('刷新期间移除文件夹后过期扫描结果不回填且不残留加载态', () async {
      final root = Directory(p.join(tempRoot.path, 'stale_shelf'))
        ..createSync(recursive: true);
      final book = Directory(p.join(root.path, 'Book A'))..createSync();
      File(p.join(book.path, '1.jpg')).writeAsBytesSync([1], flush: true);

      final shelf = LocalLibraryController.instance;
      final entry = await shelf.addFolder(root.path);
      final completer = Completer<List<LocalLibraryComic>>();
      var calls = 0;
      shelf.debugScanFolderOverride = (folder) {
        calls++;
        return completer.future;
      };

      final refresh = shelf.refreshFolder(entry.id);
      await _waitFor(() => calls >= 1);
      expect(shelf.isLoading(entry.id), isTrue);

      await shelf.removeFolder(entry.id);
      expect(shelf.folderById(entry.id), isNull);
      expect(shelf.isLoading(entry.id), isFalse);

      completer.complete([
        _makeComic(folderId: entry.id, title: '过期结果'),
      ]);
      await refresh;
      expect(shelf.comicsFor(entry.id), isEmpty);
      expect(shelf.errorFor(entry.id), isNull);
      expect(shelf.isLoading(entry.id), isFalse);
    });

    test('同一文件夹连续刷新时后发起的结果优先，旧结果不会覆盖', () async {
      final root = Directory(p.join(tempRoot.path, 'order_shelf'))
        ..createSync(recursive: true);
      final book = Directory(p.join(root.path, 'Book A'))..createSync();
      File(p.join(book.path, '1.jpg')).writeAsBytesSync([1], flush: true);

      final shelf = LocalLibraryController.instance;
      final entry = await shelf.addFolder(root.path);
      final firstCompleter = Completer<List<LocalLibraryComic>>();
      var calls = 0;
      shelf.debugScanFolderOverride = (folder) {
        calls++;
        if (calls == 1) return firstCompleter.future;
        return Future.value([
          _makeComic(folderId: entry.id, title: '新结果'),
        ]);
      };

      final firstRefresh = shelf.refreshFolder(entry.id);
      await _waitFor(() => calls >= 1);
      final secondRefresh = shelf.refreshFolder(entry.id);
      await secondRefresh;
      expect(shelf.comicsFor(entry.id).single.title, '新结果');
      expect(shelf.isLoading(entry.id), isFalse);

      firstCompleter.complete([
        _makeComic(folderId: entry.id, title: '旧结果'),
      ]);
      await firstRefresh;
      expect(shelf.comicsFor(entry.id).single.title, '新结果');
      expect(shelf.isLoading(entry.id), isFalse);
    });
  });

  group('B04 本地详情页退出', () {
    testWidgets('异步页面退出后组件销毁不产生异常', (tester) async {
      final comic = _makeComic(
        folderId: 'f1',
        title: '测试漫画',
        meta: const LocalComicMetadata(
          title: '测试漫画',
          author: '作者甲',
          tags: ['全彩'],
          sourceKey: 'jm',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LocalComicInfoView(comic)),
        ),
      );
      expect(find.text('测试漫画'), findsWidgets);
      expect(find.text('手动选择其他匹配'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
