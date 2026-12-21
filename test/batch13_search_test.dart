// Batch 13：搜索输入、联想列表与结果页的真实 Widget 行为回归。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/search_result_scroll.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import 'package:pica_comic/pages/search/search_suggestion_tile.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _longTag =
    'puella magi madoka magica side story magia record';
const _longTranslation = '魔法纪录 魔法少女小圆外传';
const _pageTestTag =
    'yuusha party o tsuihou sareta beast tamer saikyoushu no nekomimi shoujo to deau';
const _pageTestTranslation = '被开除出勇者队伍的驯兽使，邂逅了最强种猫耳少女';
const _fakeSourceKey = 'batch13_fake';

class _CountingNavigatorObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
    super.didPush(route, previousRoute);
  }
}

void _configureView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

void _installFakeSource({bool enableTagsSuggestions = true}) {
  ComicSource.sources = [
    ComicSource.named(
      name: 'Batch13 合成源',
      key: _fakeSourceKey,
      filePath: '',
      searchPageData: SearchPageData.named(
        enableTagsSuggestions: enableTagsSuggestions,
        loadPage: (keyword, page, options) async {
          return const Res<List<BaseComic>>([]);
        },
      ),
    ),
  ];
}

Future<void> _pumpSearchResultPage(
  WidgetTester tester, {
  required Size size,
  double textScale = 1.0,
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
  Brightness brightness = Brightness.light,
}) async {
  _configureView(tester, size);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true, brightness: brightness),
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(context);
        return MediaQuery(
          data: mediaQuery.copyWith(
            size: size,
            textScaler: TextScaler.linear(textScale),
            padding: padding,
            viewInsets: viewInsets,
          ),
          child: child!,
        );
      },
      home: const SearchResultPage(
        keyword: 'seed',
        sourceKey: _fakeSourceKey,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;
  late String originalSearchTarget;
  late String originalFluent;
  late String originalGlass;
  late String originalDisplayType;
  late List<ComicSource> originalSources;
  late List<String> originalSearchHistory;
  late GlobalKey<NavigatorState>? originalMainNavigatorKey;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final previousLanguage = appdata.settings[50];
    appdata.settings[50] = 'cn';
    await TagsTranslation.readData();
    await AppTranslation.init();
    appdata.settings[50] = previousLanguage;
  });

  setUp(() {
    originalLanguage = appdata.settings[50];
    originalSearchTarget = appdata.settings[63];
    originalFluent = appdata.settings[91];
    originalGlass = appdata.settings[103];
    originalDisplayType = appdata.settings[25];
    originalSources = List<ComicSource>.from(ComicSource.sources);
    originalSearchHistory = List<String>.from(appdata.searchHistory);
    originalMainNavigatorKey = App.mainNavigatorKey;
    appdata.settings[50] = 'cn';
    appdata.settings[63] = _fakeSourceKey;
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
    appdata.settings[25] = '0';
  });

  tearDown(() {
    appdata.settings[50] = originalLanguage;
    appdata.settings[63] = originalSearchTarget;
    appdata.settings[91] = originalFluent;
    appdata.settings[103] = originalGlass;
    appdata.settings[25] = originalDisplayType;
    appdata.searchHistory
      ..clear()
      ..addAll(originalSearchHistory);
    ComicSource.sources = originalSources;
    App.mainNavigatorKey = originalMainNavigatorKey;
  });

  testWidgets('窄屏 2 倍大字：长标签与分类胶囊不重叠且不溢出', (tester) async {
    _configureView(tester, const Size(260, 520));
    var tapCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(260, 520),
            textScaler: TextScaler.linear(2.0),
          ),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 260,
                child: SearchSuggestionTile(
                  tag: _longTag,
                  type: TranslationType.parody,
                  onTap: () => tapCount++,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    final tile = find.byType(SearchSuggestionTile);
    final title = find.descendant(of: tile, matching: find.text(_longTag));
    final translation = find.descendant(
      of: tile,
      matching: find.text(_longTranslation),
    );
    final pill = find.descendant(of: tile, matching: find.text('原作'));
    expect(title, findsOneWidget);
    expect(translation, findsOneWidget);
    expect(pill, findsOneWidget);
    expect(tester.widget<Text>(title).maxLines, 2);
    expect(tester.widget<Text>(translation).maxLines, 2);
    expect(tester.widget<Text>(pill).maxLines, 1);
    final tileRect = tester.getRect(tile);
    final titleRect = tester.getRect(title);
    final pillRect = tester.getRect(pill);
    expect(tileRect.right, lessThanOrEqualTo(260.5));
    expect(titleRect.right, lessThanOrEqualTo(pillRect.left + 0.5));
    expect(pillRect.right, lessThanOrEqualTo(tileRect.right + 0.5));

    await tester.tap(tile);
    await tester.pump();
    expect(tapCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 PreSearchPage：窄屏大字下清除输入会同步收起联想', (tester) async {
    _installFakeSource();
    _configureView(tester, const Size(280, 600));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(280, 600),
            textScaler: TextScaler.linear(1.6),
            padding: EdgeInsets.only(top: 20, bottom: 12),
          ),
          child: PreSearchPage(),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final field = find.byType(TextField);
    await tester.enterText(field, _pageTestTag);
    await tester.pump();
    expect(find.byType(SearchSuggestionTile), findsOneWidget);
    expect(find.byIcon(Icons.clear_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.clear_rounded));
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.byType(SearchSuggestionTile), findsNothing);
    expect(find.byIcon(Icons.clear_rounded), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 PreSearchPage：点选建议后补全文本、光标置尾并保持焦点',
      (tester) async {
    _installFakeSource();
    _configureView(tester, const Size(320, 640));
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(320, 640)),
          child: PreSearchPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), _pageTestTag);
    await tester.pump();

    final tile = find.byType(SearchSuggestionTile);
    expect(tile, findsOneWidget);
    await tester.tap(
      find.descendant(of: tile, matching: find.text(_pageTestTag)),
    );
    await tester.pump();

    final expectedText =
        '${_pageTestTag.substring(0, _pageTestTag.length - 4)}'
        '"$_pageTestTag" ';
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, expectedText);
    expect(field.controller!.selection.baseOffset, expectedText.length);
    expect(field.controller!.selection.extentOffset, expectedText.length);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(find.byType(SearchSuggestionTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 PreSearchPage：连续提交只打开一个结果页，返回后可再次提交',
      (tester) async {
    _installFakeSource(enableTagsSuggestions: false);
    _configureView(tester, const Size(360, 720));
    final observer = _CountingNavigatorObserver();
    final innerNavigatorKey = GlobalKey<NavigatorState>();
    App.mainNavigatorKey = innerNavigatorKey;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(useMaterial3: true),
        home: Navigator(
          key: innerNavigatorKey,
          observers: [observer],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => const MediaQuery(
              data: MediaQueryData(size: Size(360, 720)),
              child: PreSearchPage(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final initialPushes = observer.pushes;

    await tester.enterText(find.byType(TextField), 'batch13 duplicate');
    await tester.pump();
    final historyBefore =
        appdata.searchHistory.where((e) => e == 'batch13 duplicate').length;
    final fab =
        tester.widget<FloatingActionButton>(find.byType(FloatingActionButton));
    fab.onPressed!();
    fab.onPressed!();
    await tester.pumpAndSettle();

    expect(observer.pushes, initialPushes + 1);
    expect(find.byType(SearchResultPage), findsOneWidget);
    expect(
      appdata.searchHistory
          .where((e) => e == 'batch13 duplicate')
          .length,
      historyBefore + 1,
    );
    expect(tester.takeException(), isNull);

    innerNavigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    final fabAgain =
        tester.widget<FloatingActionButton>(find.byType(FloatingActionButton));
    fabAgain.onPressed!();
    await tester.pumpAndSettle();
    expect(observer.pushes, initialPushes + 2);
    expect(find.byType(SearchResultPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 SearchResultPage：宽屏联想浮层位于搜索栏下方而不遮挡输入框',
      (tester) async {
    _installFakeSource();
    await _pumpSearchResultPage(
      tester,
      size: const Size(900, 700),
    );
    expect(find.byType(SearchResultPage), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField), _pageTestTag);
    await tester.pump();
    expect(find.byType(SearchSuggestionTile), findsOneWidget);
    final fieldRect = tester.getRect(find.byType(TextField));
    final listRect = tester.getRect(find.byType(SearchSuggestionList));
    expect(listRect.top, greaterThanOrEqualTo(fieldRect.bottom + 8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 SearchResultPage：窄屏大字键盘弹出时建议列表避让并能补全',
      (tester) async {
    _installFakeSource();
    await _pumpSearchResultPage(
      tester,
      size: const Size(320, 640),
      textScale: 1.45,
      padding: const EdgeInsets.only(top: 24, bottom: 16),
      viewInsets: const EdgeInsets.only(bottom: 220),
      brightness: Brightness.dark,
    );
    await tester.enterText(find.byType(TextField), _pageTestTag);
    await tester.pump();
    expect(tester.takeException(), isNull);

    final tile = find.byType(SearchSuggestionTile);
    expect(tile, findsOneWidget);
    final title = find.descendant(of: tile, matching: find.text(_pageTestTag));
    final translation = find.descendant(
      of: tile,
      matching: find.text(_pageTestTranslation),
    );
    final pill = find.descendant(of: tile, matching: find.text('原作'));
    expect(title, findsOneWidget);
    expect(translation, findsOneWidget);
    expect(pill, findsOneWidget);
    expect(tester.widget<Text>(title).maxLines, 2);
    expect(tester.widget<Text>(translation).maxLines, 2);
    final titleRect = tester.getRect(title);
    final pillRect = tester.getRect(pill);
    expect(titleRect.right, lessThanOrEqualTo(pillRect.left + 0.5));
    expect(pillRect.right, lessThanOrEqualTo(320.5));

    final listView = find.descendant(
      of: find.byType(SearchSuggestionList),
      matching: find.byType(ListView),
    );
    final padding = tester.widget<ListView>(listView).padding! as EdgeInsets;
    expect(padding.bottom, greaterThanOrEqualTo(220 + 16 + 12 - 0.01));
    final listRect = tester.getRect(find.byType(SearchSuggestionList));
    final fieldRect = tester.getRect(find.byType(TextField));
    expect(listRect.top, greaterThanOrEqualTo(fieldRect.bottom - 0.5));

    final expectedText =
        '${_pageTestTag.substring(0, _pageTestTag.length - 4)}'
        'parody:$_pageTestTag ';
    await tester.tap(title);
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, expectedText);
    expect(field.controller!.selection.baseOffset, expectedText.length);
    expect(find.byType(SearchSuggestionList), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 SearchResultPage：滚动触发布局重建时输入文本与焦点保持',
      (tester) async {
    _installFakeSource(enableTagsSuggestions: false);
    await _pumpSearchResultPage(
      tester,
      size: const Size(390, 844),
    );
    expect(find.byType(SearchResultPage), findsOneWidget);
    final scrollFinder = find.byType(CustomScrollView);
    expect(scrollFinder, findsOneWidget);

    // 空态没有可滚动范围，用真实的 ScrollUpdateNotification 触发布局。
    const typedText = 'zzzz_no_such_tag_13';
    await tester.enterText(find.byType(TextField), typedText);
    await tester.pump();
    expect(find.byType(SearchSuggestionList), findsNothing);
    expect(find.byType(FloatingActionButton), findsOneWidget);

    final editable = tester.widget<EditableText>(find.byType(EditableText));
    editable.focusNode.requestFocus();
    await tester.pump();
    expect(editable.focusNode.hasFocus, isTrue);

    final scrollableFinder = find.descendant(
      of: scrollFinder,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    expect(scrollableFinder, findsOneWidget);
    final scrollState = tester.state<ScrollableState>(scrollableFinder);
    final scrollContext = tester.element(scrollFinder);
    ScrollUpdateNotification(
      metrics: scrollState.position,
      context: scrollContext,
      scrollDelta: 240,
    ).dispatch(scrollContext);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byType(FloatingActionButton), findsNothing);
    final editableAfter =
        tester.widget<EditableText>(find.byType(EditableText));
    expect(editableAfter.controller.text, typedText);
    expect(editableAfter.focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('结果页头部子组件变化时刷新内容并保持原高度', (tester) async {
    _configureView(tester, const Size(320, 400));
    var label = 'A';
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return CustomScrollView(
                slivers: [
                  SearchResultHeaderSliver(
                    width: 320,
                    showFab: true,
                    useMouseScroll: false,
                    child: Text(label),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('A'), findsOneWidget);

    rebuild(() {
      label = 'B';
    });
    await tester.pump();
    expect(find.text('B'), findsOneWidget);
    expect(find.text('A'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
