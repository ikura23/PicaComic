// 26121723 第十三批：历史页与下载页全局交互一致性（合成数据离线回归）。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart' show SliverAppbar;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/history_page.dart';
import 'package:pica_comic/pages/local_add_comic.dart'
    show LocalLibraryController;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slim_fixtures_download.dart';

List<DownloadedItem> _sampleDownloaded() {
  return [
    for (var i = 0; i < 12; i++)
      FakeDownloadedItem(
        id: 'b13-$i',
        name: switch (i) {
          0 => 'Alpha',
          1 => 'Beta',
          _ => 'Item ${i.toString().padLeft(2, '0')}',
        },
        subTitle: 'Author $i',
        tags: [i.isEven ? 'Action' : 'SciFi'],
        eps: const ['EP 1'],
        downloadedEps: const [1],
        includeIdNameJson: true,
        comicSize: (i + 1) * 10.0,
        time: DateTime(2024, 1, i + 2),
        type: DownloadType.picacg,
      ),
  ];
}

List<String> _titles(List<UnifiedLibraryEntry> entries) =>
    entries.map((entry) => entry.displayTitle).toList();

Widget _narrowApp(Widget child) {
  return MaterialApp(
    navigatorKey: App.navigatorKey,
    theme: ThemeData(useMaterial3: true),
    home: MediaQuery(
      data: const MediaQueryData(
        size: Size(320, 480),
        textScaler: TextScaler.linear(2.0),
      ),
      child: child,
    ),
  );
}

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int tries = 60,
}) async {
  for (var i = 0; i < tries; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('pica-b13-lists-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    appdata.implicitData[15] = '0';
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
    appdata.settings[91] = '0';
  });

  tearDownAll(() async {
    DownloadManager().dispose();
    await appdata.flushPendingSettingsWrite();
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('B13 下载页搜索清空', () {
    test('清空当前关键词会取消待触发防抖、保留搜索模式并刷新全部结果', () {
      appdata.settings[25] = '1';
      final logic = DownloadPageLogic();
      addTearDown(logic.dispose);
      logic.initSearchController();
      logic.baseComics = _sampleDownloaded();
      logic.pageSize = 2;
      logic.applyFilters();
      expect(logic.maxPage, 6);

      logic.toggleNormalSearch();
      logic.searchController!.value = const TextEditingValue(
        text: 'Alpha',
        selection: TextSelection.collapsed(offset: 5),
      );
      logic.handleSearchSubmitted('Alpha');
      expect(logic.keyword, 'Alpha');
      expect(_titles(logic.comics), ['Alpha']);
      logic.clearActiveSearch();
      expect(logic.keyword, '');
      expect(logic.searchMode, isTrue);
      expect(logic.searchController!.text, '');
      expect(logic.currentPage, 1);
      expect(logic.comics, hasLength(2));

      logic.toggleTagSearch();
      logic.searchController!.value = const TextEditingValue(
        text: 'Action',
        selection: TextSelection.collapsed(offset: 6),
      );
      logic.handleSearchSubmitted('Action');
      expect(logic.tagKeyword, 'Action');
      expect(logic.comics, hasLength(2));
      logic.clearActiveSearch();
      expect(logic.tagKeyword, '');
      expect(logic.tagSearchMode, isTrue);
      expect(logic.searchController!.text, '');
      expect(logic.comics, isNotEmpty);

      logic.toggleCategorySearch();
      logic.searchController!.value = const TextEditingValue(
        text: '不存在的分类',
        selection: TextSelection.collapsed(offset: 6),
      );
      logic.handleSearchSubmitted('不存在的分类');
      expect(logic.comics, isEmpty);
      logic.clearActiveSearch();
      expect(logic.categoryKeyword, '');
      expect(logic.categorySearchMode, isTrue);
      expect(logic.searchController!.text, '');
      expect(logic.comics, isNotEmpty);
    });
  });

  group('B13 列表页窄屏大字体与交互一致性', () {
    testWidgets('下载页窄屏大字体空态、菜单、多选标题与搜索清空不溢出', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 480);
      addTearDown(tester.view.reset);
      App.mainNavigatorKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(_narrowApp(const DownloadPage()));
      await _pumpUntilFound(tester, find.text('还没有已下载或本地漫画'));
      expect(find.text('还没有已下载或本地漫画'), findsOneWidget);
      expect(find.text('刷新'), findsOneWidget);
      expect(tester.takeException(), isNull);

      for (final tip in ['排序', '下载管理器', '漫画源筛选', '标签搜索', '分类搜索', '搜索']) {
        expect(find.byTooltip(tip), findsOneWidget, reason: '菜单 $tip 不应丢失');
      }

      // 加载完成后 Scaffold 会为首次出现的 FAB 播放入场缩放动画；
      // 动画未结束前缩放为 0，点击会穿透到空态内容，需等真实动画结束再交互。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pump();
      expect(find.textContaining('已选择'), findsOneWidget);
      expect(find.byTooltip('更多'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(SliverAppbar),
          matching: find.text('已下载'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.byTooltip('搜索'));
      await tester.pump();
      await tester.tap(find.byTooltip('搜索'));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Alpha');
      await tester.pump();
      expect(find.byTooltip('清空'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('清空'));
      await tester.pump();
      expect(find.byTooltip('清空'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('清除筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除筛选'));
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      expect(
        find.descendant(
          of: find.byType(SliverAppbar),
          matching: find.text('已下载'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('历史页窄屏大字体空态、搜索提示与清空回到正常空态', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 480);
      addTearDown(tester.view.reset);
      App.mainNavigatorKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(_narrowApp(const HistoryPage()));
      await _pumpUntilFound(tester, find.text('暂无历史记录'));
      expect(find.text('暂无历史记录'), findsOneWidget);
      expect(find.byTooltip('清除'), findsOneWidget);
      expect(find.byTooltip('搜索'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('搜索'));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.textContaining('宽泛模糊搜索'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '不存在的关键词');
      await tester.pump();
      expect(find.text('没有找到匹配的历史记录'), findsOneWidget);
      expect(find.byTooltip('清空'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('清空'));
      await tester.pump();
      expect(find.byTooltip('清空'), findsNothing);
      expect(find.text('暂无历史记录'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('取消搜索'));
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('暂无历史记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
