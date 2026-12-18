// 26121713 第四批：下载页面索引、筛选、批量选择与退出离线回归。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/pages/download_library_view.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/local_add_comic.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDownloadedItem extends DownloadedItem {
  _FakeDownloadedItem({
    required this.id,
    required this.name,
    this.subTitle = '',
    this.tags = const [],
    this.type = DownloadType.other,
    double? comicSize,
    DateTime? time,
  }) {
    this.comicSize = comicSize;
    this.time = time;
  }

  @override
  final String id;

  @override
  final String name;

  @override
  final String subTitle;

  @override
  final List<String> tags;

  @override
  final DownloadType type;

  @override
  double? comicSize;

  @override
  List<String> get eps => const ['EP 1'];

  @override
  List<int> get downloadedEps => const [1];

  @override
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class _RecordingDownloadPageLogic extends DownloadPageLogic {
  int deleteCalls = 0;
  List<UnifiedLibraryEntry>? deletedEntries;

  @override
  Future<String?> deleteEntries(List<UnifiedLibraryEntry> entries) async {
    deleteCalls++;
    deletedEntries = List<UnifiedLibraryEntry>.of(entries);
    return null;
  }
}

List<DownloadedItem> _sampleDownloaded() {
  return [
    _FakeDownloadedItem(
      id: 'd1',
      name: 'Alpha',
      subTitle: 'Author B',
      tags: const ['Action', 'Big'],
      comicSize: 30,
      time: DateTime(2024, 1, 2),
      type: DownloadType.picacg,
    ),
    _FakeDownloadedItem(
      id: 'd2',
      name: 'Beta',
      subTitle: 'Author A',
      tags: const ['Romance'],
      comicSize: 10,
      time: DateTime(2024, 1, 4),
      type: DownloadType.jm,
    ),
    _FakeDownloadedItem(
      id: 'd3',
      name: 'Delta',
      subTitle: 'Writer C',
      tags: const ['Action'],
      comicSize: 20,
      time: DateTime(2024, 1, 3),
      type: DownloadType.ehentai,
    ),
    CustomDownloadedItem(
      12.5,
      const [1],
      null,
      'c1',
      'Gamma',
      'Writer C',
      const ['SciFi'],
      'picacg',
      'PicACG',
      '',
      'comic-1',
      null,
      const ['科幻', 'Action'],
    ),
    CustomDownloadedItem(
      5,
      const [1],
      null,
      'c2',
      'Epsilon',
      'Writer D',
      const ['SciFi'],
      'unknown-script',
      '未知源',
      '',
      'comic-2',
      null,
      const ['Mystery'],
    ),
  ];
}

List<UnifiedLocalComicRef> _sampleLocal() {
  return [
    UnifiedLocalComicRef(
      id: 'l1',
      path: '/local/one',
      title: 'Local One',
      subtitle: 'Local Author',
      tags: const ['LocalTag'],
      modifiedAt: DateTime(2024, 1, 5),
    ),
    UnifiedLocalComicRef(
      id: 'l2',
      path: '/local/two',
      title: 'Local Two',
      subtitle: 'Writer A',
      tags: const ['Action'],
      modifiedAt: DateTime(2024, 1, 1),
    ),
  ];
}

List<String> _titles(List<UnifiedLibraryEntry> entries) =>
    entries.map((entry) => entry.displayTitle).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('pica-b4-downloads-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    appdata.settings[22] = '${temp.path}/downloads';
    appdata.settings[25] = '0';
    appdata.settings[26] = '00';
    appdata.settings[50] = 'cn';
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
    await DownloadManager().init();
    await LocalLibraryController.instance.initialize();
    await LocalComicMetadataStore.instance.ensureLoaded();
  });

  setUp(() {
    appdata.settings[25] = '0';
    appdata.settings[26] = '00';
  });

  tearDownAll(() async {
    DownloadManager().dispose();
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('B04 下载页索引与组合查询', () {
    test('列表索引覆盖已下载/本地/脚本记录类型与分类', () {
      final downloaded = _sampleDownloaded();
      final local = _sampleLocal();
      final index = DownloadLibraryIndex.build(
        downloaded: downloaded,
        local: local,
      );
      expect(index.length, 7);
      expect(
        _titles(index.query().entries),
        ['Local One', 'Beta', 'Delta', 'Alpha', 'Local Two', 'Gamma', 'Epsilon'],
      );

      final customPicacg = downloaded[3] as CustomDownloadedItem;
      final customUnknown = downloaded[4] as CustomDownloadedItem;
      expect(downloadDisplayType(customPicacg), DownloadType.picacg);
      expect(downloadDisplayType(customUnknown), DownloadType.other);
      expect(downloadDisplayCategories(customPicacg), ['科幻', 'Action']);
      expect(downloadDisplayCategories(downloaded[0]), isEmpty);
      final categories = downloadDisplayCategories(customPicacg);
      categories.add('外部修改');
      expect(downloadDisplayCategories(customPicacg), ['科幻', 'Action']);
    });

    test('组合查询同时应用来源、类型、关键词、标签、分类与分页', () {
      final index = DownloadLibraryIndex.build(
        downloaded: _sampleDownloaded(),
        local: _sampleLocal(),
      );

      expect(
        _titles(index
            .query(sourceFilter: UnifiedLibrarySource.downloaded)
            .entries),
        ['Beta', 'Delta', 'Alpha', 'Gamma', 'Epsilon'],
      );
      expect(
        _titles(
            index.query(sourceFilter: UnifiedLibrarySource.local).entries),
        ['Local One', 'Local Two'],
      );
      expect(
        _titles(
          index
              .query(
                sourceFilter: UnifiedLibrarySource.downloaded,
                downloadTypeFilter: DownloadType.picacg,
              )
              .entries,
        ),
        ['Alpha', 'Gamma'],
      );
      expect(
        _titles(
          index
              .query(
                sourceFilter: UnifiedLibrarySource.downloaded,
                downloadTypeFilter: DownloadType.other,
              )
              .entries,
        ),
        ['Epsilon'],
      );
      expect(
        _titles(
          index
              .query(
                sourceFilter: UnifiedLibrarySource.downloaded,
                downloadTypeFilter: DownloadType.jm,
                searchMode: true,
                keyword: '  BE ',
              )
              .entries,
        ),
        ['Beta'],
      );
      expect(
        index
            .query(
              sourceFilter: UnifiedLibrarySource.downloaded,
              downloadTypeFilter: DownloadType.jm,
              searchMode: true,
              keyword: 'alpha',
            )
            .entries,
        isEmpty,
      );

      expect(
        _titles(index.query(searchMode: true, keyword: 'writer').entries),
        ['Delta', 'Local Two', 'Gamma', 'Epsilon'],
      );
      expect(
        _titles(index.query(tagSearchMode: true, tagKeyword: ' action ').entries),
        ['Delta', 'Alpha', 'Local Two'],
      );
      expect(
        _titles(
            index.query(tagSearchMode: true, tagKeyword: 'localtag').entries),
        ['Local One'],
      );
      expect(
        _titles(
          index
              .query(categorySearchMode: true, categoryKeyword: 'action')
              .entries,
        ),
        ['Gamma'],
      );
      expect(
        _titles(
          index
              .query(
                categorySearchMode: true,
                categoryKeyword: '科幻',
                sourceFilter: UnifiedLibrarySource.downloaded,
              )
              .entries,
        ),
        ['Gamma'],
      );

      final firstPage = index.query(
        pagination: true,
        pageSize: 2,
        currentPage: 1,
      );
      expect(_titles(firstPage.entries), ['Local One', 'Beta']);
      expect(firstPage.total, 7);
      expect(firstPage.maxPage, 4);
      expect(firstPage.currentPage, 1);

      final lastPage = index.query(
        pagination: true,
        pageSize: 2,
        currentPage: 99,
      );
      expect(lastPage.currentPage, 4);
      expect(lastPage.maxPage, 4);
      expect(_titles(lastPage.entries), ['Epsilon']);

      final clampedLow = index.query(
        pagination: true,
        pageSize: 0,
        currentPage: 0,
      );
      expect(clampedLow.currentPage, 1);
      expect(clampedLow.maxPage, 7);
      expect(clampedLow.total, 7);
      expect(_titles(clampedLow.entries), ['Local One']);
    });

    test('空列表和非分页查询不越界，分页空结果仍返回有效首页', () {
      final empty = DownloadLibraryIndex.build(
        downloaded: const [],
        local: const [],
      );
      expect(empty.length, 0);
      final plain = empty.query();
      expect(plain.entries, isEmpty);
      expect(plain.total, 0);
      expect(plain.currentPage, 1);
      expect(plain.maxPage, 1);
      final paged = empty.query(
        pagination: true,
        pageSize: 20,
        currentPage: 8,
      );
      expect(paged.entries, isEmpty);
      expect(paged.total, 0);
      expect(paged.currentPage, 1);
      expect(paged.maxPage, 1);

      final index = DownloadLibraryIndex.build(
        downloaded: _sampleDownloaded(),
        local: _sampleLocal(),
      );
      final noMatch = index.query(
        pagination: true,
        pageSize: 3,
        currentPage: 5,
        searchMode: true,
        keyword: '不存在的关键词',
      );
      expect(noMatch.entries, isEmpty);
      expect(noMatch.total, 0);
      expect(noMatch.currentPage, 1);
      expect(noMatch.maxPage, 1);
    });

    test('排序设置解析、索引排序与查询参数一致', () {
      expect(DownloadLibrarySort.parse('').order, 0);
      expect(DownloadLibrarySort.parse('15').order, 1);
      expect(DownloadLibrarySort.parse('15').ascending, isFalse);
      expect(DownloadLibrarySort.parse('11').ascending, isTrue);
      expect(DownloadLibrarySort.parse('9x').order, 0);
      expect(DownloadLibrarySort.parse('20').settingValue, '20');
      expect(
        downloadSortQuery('11'),
        (order: 'title', direction: 'asc'),
      );
      expect(
        downloadSortQuery('02'),
        (order: 'time', direction: 'desc'),
      );
      expect(
        downloadSortQuery('21'),
        (order: 'subtitle', direction: 'asc'),
      );
      expect(
        downloadSortQuery('31'),
        (order: 'size', direction: 'asc'),
      );

      List<String> sortedTitles(String setting) => _titles(
            DownloadLibraryIndex.build(
              downloaded: _sampleDownloaded(),
              local: _sampleLocal(),
              sortSetting: setting,
            ).query().entries,
          );

      expect(
        sortedTitles('01'),
        ['Gamma', 'Epsilon', 'Local Two', 'Alpha', 'Delta', 'Beta', 'Local One'],
      );
      expect(
        sortedTitles('11'),
        ['Alpha', 'Beta', 'Delta', 'Epsilon', 'Gamma', 'Local One', 'Local Two'],
      );
      expect(
        sortedTitles('10'),
        ['Local Two', 'Local One', 'Gamma', 'Epsilon', 'Delta', 'Beta', 'Alpha'],
      );
      expect(
        sortedTitles('21'),
        ['Beta', 'Alpha', 'Local One', 'Local Two', 'Delta', 'Gamma', 'Epsilon'],
      );
      expect(
        sortedTitles('31'),
        ['Local One', 'Local Two', 'Epsilon', 'Beta', 'Gamma', 'Delta', 'Alpha'],
      );
      expect(
        sortedTitles('30'),
        ['Alpha', 'Delta', 'Gamma', 'Beta', 'Epsilon', 'Local One', 'Local Two'],
      );
    });
  });

  group('B04 下载页逻辑筛选与刷新安全', () {
    test('索引只在数据或排序变化时重建，筛选切换复用缓存', () {
      final logic = DownloadPageLogic();
      addTearDown(logic.dispose);
      logic.baseComics = _sampleDownloaded();
      logic.localRefs = _sampleLocal();
      logic.applyFilters();
      expect(logic.comics, hasLength(7));
      expect(logic.libraryIndexBuilds, 1);

      logic.searchMode = true;
      logic.keyword = 'alpha';
      logic.applyFilters();
      expect(_titles(logic.comics), ['Alpha']);
      expect(logic.libraryIndexBuilds, 1);

      logic.searchMode = false;
      logic.keyword = '';
      logic.updateSourceFilter(UnifiedLibrarySource.local);
      expect(_titles(logic.comics), ['Local One', 'Local Two']);
      expect(logic.libraryIndexBuilds, 1);

      logic.updateSourceFilter(UnifiedLibrarySource.downloaded);
      logic.updateDownloadTypeFilter(DownloadType.jm);
      expect(_titles(logic.comics), ['Beta']);
      expect(logic.libraryIndexBuilds, 1);

      logic.clearFilters();
      expect(logic.sourceFilter, UnifiedLibrarySource.all);
      expect(logic.downloadTypeFilter, isNull);
      expect(logic.searchMode, isFalse);
      expect(logic.comics, hasLength(7));
      expect(logic.libraryIndexBuilds, 1);

      appdata.settings[26] = '11';
      logic.applySortChange();
      expect(_titles(logic.comics).first, 'Alpha');
      expect(logic.libraryIndexBuilds, 2);
      logic.applyFilters();
      expect(logic.libraryIndexBuilds, 2);

      logic.baseComics = List<DownloadedItem>.of(logic.baseComics);
      logic.applyFilters();
      expect(logic.libraryIndexBuilds, 3);
    });

    test('过滤与刷新会清理批量选择，越界操作不抛异常', () {
      final logic = DownloadPageLogic();
      addTearDown(logic.dispose);
      logic.baseComics = _sampleDownloaded();
      logic.localRefs = _sampleLocal();
      logic.applyFilters();

      logic.startSelectionAt(0);
      logic.toggleSelected(1);
      expect(logic.selecting, isTrue);
      expect(logic.selectedNum, 2);
      expect(logic.selectedEntries, hasLength(2));

      logic.updateSourceFilter(UnifiedLibrarySource.local);
      expect(logic.comics, hasLength(2));
      expect(logic.selected, hasLength(2));
      expect(logic.selected.every((e) => !e), isTrue);
      expect(logic.selectedNum, 0);
      expect(logic.selecting, isFalse);
      expect(logic.selectedEntries, isEmpty);

      logic.selectAll();
      expect(logic.selectedNum, 2);
      expect(logic.selecting, isTrue);
      logic.clearSelection();
      expect(logic.selectedNum, 0);
      expect(logic.selecting, isFalse);

      logic.refresh();
      expect(logic.loading, isTrue);
      expect(logic.comics, isEmpty);
      expect(logic.selected, isEmpty);
      expect(logic.selectedEntries, isEmpty);

      logic.resetSelected(-1);
      expect(logic.selected, isEmpty);
      logic.selectAll();
      expect(logic.selecting, isFalse);
      logic.toggleSelected(-1);
      logic.toggleSelected(5);
      logic.startSelectionAt(3);
      expect(logic.selectedNum, 0);
    });

    test('批量导出/收藏只收集已下载去重条目，跳过本地条目', () {
      final logic = DownloadPageLogic();
      addTearDown(logic.dispose);
      logic.baseComics = _sampleDownloaded();
      logic.localRefs = _sampleLocal();
      logic.applyFilters();
      final localEntry =
          logic.comics.firstWhere((e) => e.sourceKind == UnifiedLibrarySource.local);
      final downloadedEntry = logic.comics
          .firstWhere((e) => e.downloadedItem?.id == 'd1');
      logic.comics = [
        localEntry,
        downloadedEntry,
        downloadedEntry,
      ];
      logic.selected = [true, true, true];
      logic.selectedNum = 3;
      final items = logic.selectedDownloadedItems;
      expect(items.map((item) => item.id).toList(), ['d1']);
    });

    test('异步确认框期间索引/选择变化时安全中止，不误删新选中项', () async {
      final logic = _RecordingDownloadPageLogic();
      addTearDown(logic.dispose);
      logic.baseComics = _sampleDownloaded();
      logic.localRefs = _sampleLocal();
      logic.applyFilters();

      logic.startSelectionAt(0);
      logic.toggleSelected(1);
      final snapshot = logic.captureSelectionSnapshot();
      expect(snapshot, hasLength(2));
      expect(logic.selectionMatchesSnapshot(snapshot), isTrue);

      // 确认框打开期间列表刷新并选中了另一个条目。
      logic.applyFilters();
      logic.startSelectionAt(2);
      expect(logic.selectionMatchesSnapshot(snapshot), isFalse);
      final aborted = await logic.deleteSelectionSnapshot(snapshot);
      expect(aborted.aborted, isTrue);
      expect(aborted.error, isNull);
      expect(logic.deleteCalls, 0);
      expect(logic.selectedEntries, isEmpty);
      expect(logic.selecting, isFalse);

      // 刷新导致列表清空、选择数组重建，同样必须中止。
      logic.applyFilters();
      logic.selectAll();
      final staleSnapshot = logic.captureSelectionSnapshot();
      logic.refresh();
      expect(logic.selectedEntries, isEmpty);
      expect(logic.selectionMatchesSnapshot(staleSnapshot), isFalse);
      final abortedAfterRefresh =
          await logic.deleteSelectionSnapshot(staleSnapshot);
      expect(abortedAfterRefresh.aborted, isTrue);
      expect(logic.deleteCalls, 0);

      // 选择未变化时只删除确认时的固定目标。
      logic.refresh();
      logic.loading = false;
      logic.applyFilters();
      logic.startSelectionAt(0);
      logic.toggleSelected(2);
      final confirmed = logic.captureSelectionSnapshot();
      final confirmedIds = confirmed.map((e) => e.id).toList();
      final result = await logic.deleteSelectionSnapshot(confirmed);
      expect(result.aborted, isFalse);
      expect(result.error, isNull);
      expect(logic.deleteCalls, 1);
      expect(
        logic.deletedEntries!.map((e) => e.id).toList(),
        confirmedIds,
      );
      expect(logic.selectedEntries, isEmpty);
    });

    test('退出页面后调用异步入口与控制器方法不抛异常', () async {
      final logic = DownloadPageLogic();
      logic.initSearchController();
      logic.baseComics = _sampleDownloaded();
      logic.localRefs = _sampleLocal();
      logic.applyFilters();
      logic.startSelectionAt(0);
      final snapshot = logic.captureSelectionSnapshot();
      logic.dispose();
      expect(logic.isDisposed, isTrue);

      expect(() {
        logic.refresh();
        logic.find();
        logic.applyFilters();
        logic.clearFilters();
        logic.searchByTag();
        logic.searchByCategory();
        logic.update();
        logic.toggleSelected(0);
        logic.selectAll();
        logic.clearSelection();
        logic.applySortChange();
      }, returnsNormally);

      final result = await logic.deleteSelectionSnapshot(snapshot);
      expect(result.aborted, isTrue);
      await logic.loadLibrary(() async => throw StateError('should not run'));
      expect(logic.loadFailed, isFalse);
    });
  });

  group('B04 下载页空列表与退出界面', () {
    testWidgets('空书库显示空态而不是白屏，退出不抛异常', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      App.mainNavigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.navigatorKey,
          theme: ThemeData(useMaterial3: true),
          home: const MediaQuery(
            data: MediaQueryData(size: Size(390, 844)),
            child: DownloadPage(),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.text('还没有已下载或本地漫画').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(find.text('还没有已下载或本地漫画'), findsOneWidget);
      expect(find.text('刷新'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  });
}
