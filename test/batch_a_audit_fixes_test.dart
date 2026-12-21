// Batch A 全仓审计高危修复 + 5 项顺手小修专项回归测试：
// A1: settings[95] 与 fontFamily(117) 解耦迁移 + 全具名设置下标防撞车守卫；
// A2: #72 EH/NH/Hitomi 无论全局语言开关开闭，仅保留唯一一套统一语言预设栏；
// A4: local_favorite_temp.db 合并失败时保留临时文件不静默删除；
// A8: settings_search 移除幽灵设置条目；
// A9 + 滑动 Tab: FavoriteComicWidget 平台收藏夹防重入、退出不抛 setState after dispose、左右滑切 Tab 同步。
import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _configureView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sharedRoot;
  late Directory sharedDataDir;
  late Directory sharedCacheDir;

  late String originalLang;
  late String originalGlobalLangFilter;
  late String originalSearchTarget;
  late String originalFluent;
  late String originalGlass;
  late String originalDisplayType;
  late List<ComicSource> originalSources;
  late List<String> originalSearchHistory;
  late GlobalKey<NavigatorState>? originalMainNavigatorKey;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sharedRoot = Directory.systemTemp.createTempSync('batch_a_audit_');
    sharedDataDir = Directory(p.join(sharedRoot.path, 'data'))
      ..createSync(recursive: true);
    sharedCacheDir = Directory(p.join(sharedRoot.path, 'cache'))
      ..createSync(recursive: true);
    App.dataPath = sharedDataDir.path;
    App.cachePath = sharedCacheDir.path;

    final previousLang = appdata.settings[50];
    appdata.settings[50] = 'cn';
    await TagsTranslation.readData();
    await AppTranslation.init();
    appdata.settings[50] = previousLang;
  });

  tearDownAll(() {
    try {
      if (sharedRoot.existsSync()) sharedRoot.deleteSync(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    originalLang = appdata.settings[50];
    originalGlobalLangFilter = appdata.settings[69];
    originalSearchTarget = appdata.settings[63];
    originalFluent = appdata.settings[91];
    originalGlass = appdata.settings[103];
    originalDisplayType = appdata.settings[25];
    originalSources = List<ComicSource>.from(ComicSource.sources);
    originalSearchHistory = List<String>.from(appdata.searchHistory);
    originalMainNavigatorKey = App.mainNavigatorKey;

    appdata.settings[50] = 'cn';
    appdata.settings[69] = '0';
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
    appdata.settings[25] = '0';
    appdata.searchHistory = <String>[];
  });

  tearDown(() {
    appdata.settings[50] = originalLang;
    appdata.settings[69] = originalGlobalLangFilter;
    appdata.settings[63] = originalSearchTarget;
    appdata.settings[91] = originalFluent;
    appdata.settings[103] = originalGlass;
    appdata.settings[25] = originalDisplayType;
    ComicSource.sources = originalSources;
    appdata.searchHistory = originalSearchHistory;
    App.mainNavigatorKey = originalMainNavigatorKey;
  });

  group('A1：设置下标防撞车与旧版 settings[95] 字体迁移', () {
    test('所有具名全局设置访问器与阅读器设置常量下标互不重复', () {
      const readerKeys = <int>[
        ReaderSettingKeys.flipPageWithClick,
        ReaderSettingKeys.showButtonsInReader,
        ReaderSettingKeys.useVolumeKeyChangePage,
        ReaderSettingKeys.readingMethod,
        ReaderSettingKeys.keepScreenOn,
        ReaderSettingKeys.reduceBrightnessInDarkMode,
        ReaderSettingKeys.preloadPageCount,
        ReaderSettingKeys.autoPageTurnInterval,
        ReaderSettingKeys.tapPageTurnRange,
        ReaderSettingKeys.imageBoxFit,
        ReaderSettingKeys.limitImageWidth,
        ReaderSettingKeys.doubleTapZoom,
        ReaderSettingKeys.reverseTapPageTurn,
        ReaderSettingKeys.fixedScreenOrientation,
        ReaderSettingKeys.showChapterComments,
        ReaderSettingKeys.alwaysShowStatusBar,
        ReaderSettingKeys.showClockAndBattery,
        ReaderSettingKeys.showChapterCommentsAtEnd,
        ReaderSettingKeys.verticalAlignMode,
        ReaderSettingKeys.tapBothSidesNextPage,
        ReaderSettingKeys.tapPageTurnAnimation,
      ];
      final globalKeys = GlobalSettingAccessors.all.map((e) => e.index).toList();
      final combined = <int>[...readerKeys, ...globalKeys];
      expect(
        combined.toSet().length,
        equals(combined.length),
        reason: '存在重复占用的 settings 索引，可能导致两项设置互相覆盖',
      );
      expect(
        GlobalSettingAccessors.fontFamily.index,
        isNot(equals(ReaderSettingKeys.alwaysShowStatusBar)),
      );
    });

    test('旧版 settings[95] 存自定义字体时自动迁移到 117 且不再与状态栏开关冲突', () {
      final legacy = List<String>.filled(100, '0', growable: true);
      legacy[ReaderSettingKeys.alwaysShowStatusBar] = 'LXGW_WenKai';

      final migrated = Appdata.migrateLegacyFontSetting(legacy);
      expect(migrated, isTrue);
      expect(
        GlobalSettingAccessors.fontFamily.read(legacy),
        equals('LXGW_WenKai'),
      );
      expect(legacy[ReaderSettingKeys.alwaysShowStatusBar], equals('0'));

      // 之后切换状态栏开关，不再冲掉已选字体
      legacy[ReaderSettingKeys.alwaysShowStatusBar] = '1';
      expect(
        GlobalSettingAccessors.fontFamily.read(legacy),
        equals('LXGW_WenKai'),
      );
      expect(Appdata.migrateLegacyFontSetting(legacy), isFalse);
    });

    test('本机 117 已有字体 A，导入旧版备份（95 含字体 B 且无 117 槽位）时正确保留旧备份字体 B',
        () async {
      final data = Appdata();
      GlobalSettingAccessors.fontFamily.write(data.settings, 'FontA');
      final legacyBackup = List<String>.filled(100, '0');
      legacyBackup[ReaderSettingKeys.alwaysShowStatusBar] = 'FontB';

      final ok = await data.readDataFromJson({'settings': legacyBackup});
      expect(ok, isTrue);
      expect(GlobalSettingAccessors.fontFamily.read(data.settings), equals('FontB'));
      expect(data.settings[ReaderSettingKeys.alwaysShowStatusBar], equals('0'));
    });
  });

  group('A2：#72 全局开关关闭时隐藏源自带重复语言选项', () {
    for (final globalSetting in const ['0', '1']) {
      testWidgets('global settings[69]=$globalSetting 时搜索页与结果页弹窗均只显示一套语言标签',
          (tester) async {
        appdata.settings[69] = globalSetting;
        appdata.settings[63] = 'nhentai';
        ComicSource.sources = [
          ComicSource.named(
            name: 'nhentai',
            key: 'nhentai',
            filePath: '',
            searchPageData: SearchPageData.named(
              enableLanguageFilter: true,
              searchOptions: [
                SearchOptions(
                  LinkedHashMap<String, String>.from(const {'recent': '最近'}),
                  '排序',
                ),
                SearchOptions(
                  LinkedHashMap<String, String>.from(const {
                    'all': 'All',
                    'chinese': '中文',
                    'japanese': '日本語',
                    'english': 'English',
                  }),
                  '语言',
                ),
              ],
              loadPage: (keyword, page, options) async =>
                  const Res<List<BaseComic>>([]),
            ),
          ),
        ];

        _configureView(tester, const Size(420, 820));
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: const PreSearchPage(),
          ),
        );
        await tester.pumpAndSettle();

        // 搜索页仅有一套统一语言预设，源自带的 'All' / '日本語' 已被隐藏
        expect(find.text('不限'), findsOneWidget);
        expect(find.text('All'), findsNothing);
        expect(find.text('日本語'), findsNothing);

        // 打开结果页及其搜索选项弹窗，同样只出现一套统一语言预设
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: const SearchResultPage(
              keyword: 'test',
              sourceKey: 'nhentai',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.tune));
        await tester.pumpAndSettle();

        expect(find.text('All'), findsNothing);
        expect(find.text('日本語'), findsNothing);
      });
    }
  });

  group('A4：local_favorite_temp.db 合并失败保留临时库', () {
    test('损坏的 local_favorite_temp.db 触发异常且文件仍保留在磁盘上', () async {
      await LocalFavoritesManager().init();
      final tempFile = File(p.join(App.dataPath, 'local_favorite_temp.db'))
        ..writeAsBytesSync([0, 1, 2, 3, 4, 5, 6, 7]);
      addTearDown(() {
        if (tempFile.existsSync()) tempFile.deleteSync();
      });

      await expectLater(LocalFavoritesManager().readData(), throwsA(anything));
      expect(tempFile.existsSync(), isTrue);
    });
  });

  group('A8：设置搜索已清理失效幽灵项', () {
    test('不再包含不存在于设置页的幽灵搜索条目', () {
      final source = File('lib/pages/settings/settings_search.dart')
          .readAsStringSync();
      for (final ghost in const [
        "'排序方式',\n    3,",
        "'按最新收藏更新页数'",
        "'筛选与排序',\n    3,",
        "'设置缓存限制'",
        "'从文件补导历史搜索'",
      ]) {
        expect(
          source.replaceAll('\r\n', '\n').contains(ghost),
          isFalse,
          reason: '失效条目 $ghost 应已从设置搜索索引中移除',
        );
      }
    });
  });

  group('A9 + 顺手小修：FavoriteComicWidget 防重入、退页安全与滑动切 Tab', () {
    testWidgets('平台收藏夹拉取仅触发一次，退出后返回不崩，左右滑切 Tab 同步底部动作',
        (tester) async {
      await tester.runAsync(() => LocalFavoritesManager().init());
      await tester.runAsync(() async {
        if (!LocalFavoritesManager().folderNames.contains('本地默认')) {
          LocalFavoritesManager().createFolder('本地默认');
          await LocalFavoritesManager().flushPendingWrites();
        }
      });
      var loaderCalls = 0;
      int? lastCallbackType;
      final completer = Completer<Res<Map<String, String>>>();
      final item = FavoriteItem.custom(
        const CustomComic(
          '测试漫画',
          '',
          '',
          'c1',
          [],
          '',
          'picacg',
        ),
      );

      final navKey = GlobalKey<NavigatorState>();
      App.mainNavigatorKey = navKey;
      _configureView(tester, const Size(420, 720));
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: FavoriteComicWidget(
              havePlatformFavorite: true,
              needLoadFolderData: true,
              folders: const {},
              foldersLoader: () {
                loaderCalls++;
                return completer.future;
              },
              selectFolderCallback: (_, type) async {
                lastCallbackType = type;
                return const Res.error('test_done');
              },
              localFavoriteItem: item,
              setFavorite: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 多次重建不得重复发起 foldersLoader 请求
      expect(loaderCalls, equals(1));

      // 左右滑动切换到「本地」Tab，点选本地收藏夹并点击收藏，验证实际走 type==1 本地分支且不重入拉取
      await tester.fling(find.byType(TabBarView), const Offset(-350, 0), 1000);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(loaderCalls, equals(1));
      await tester.tap(find.text('本地默认'));
      await tester.pump();
      await tester.tap(find.text('收藏'));
      await tester.pump();
      expect(lastCallbackType, equals(1));

      // 销毁弹窗后再让异步请求完成，不得抛 setState after dispose
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      completer.complete(const Res({'f1': '平台默认'}));
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    });
  });
}
