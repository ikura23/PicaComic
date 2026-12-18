// Release 521：搜索联想建议界面组件与真实搜索页回归。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import 'package:pica_comic/pages/search/search_suggestion_tile.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';

const _longTag =
    'puella magi madoka magica side story magia record';
const _longTranslation = '魔法纪录 魔法少女小圆外传';
const _pageTestTag =
    'yuusha party o tsuihou sareta beast tamer saikyoushu no nekomimi shoujo to deau';
const _pageTestTranslation = '被开除出勇者队伍的驯兽使，邂逅了最强种猫耳少女';

void _configureView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<void> _pumpTile(
  WidgetTester tester, {
  required String tag,
  required TranslationType type,
  required VoidCallback onTap,
  Brightness brightness = Brightness.light,
  Size size = const Size(320, 640),
  double textScale = 1.0,
  bool showTranslation = true,
}) async {
  _configureView(tester, size);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true, brightness: brightness),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: size.width,
              child: SearchSuggestionTile(
                key: const ValueKey('suggestion-tile'),
                tag: tag,
                type: type,
                showTranslation: showTranslation,
                onTap: onTap,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;
  late String originalSearchTarget;
  late String originalFluent;
  late String originalGlass;
  late List<ComicSource> originalSources;

  setUpAll(() async {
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
    originalSources = List<ComicSource>.from(ComicSource.sources);
    appdata.settings[50] = 'cn';
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
  });

  tearDown(() {
    appdata.settings[50] = originalLanguage;
    appdata.settings[63] = originalSearchTarget;
    appdata.settings[91] = originalFluent;
    appdata.settings[103] = originalGlass;
    ComicSource.sources = originalSources;
  });

  test('分类胶囊标签按简体、繁体与英文界面本地化', () {
    expect(
      localizedSearchSuggestionCategory(
        TranslationType.parody,
        locale: const Locale('zh', 'CN'),
      ),
      '原作',
    );
    expect(
      localizedSearchSuggestionCategory(
        TranslationType.other,
        locale: const Locale('zh', 'CN'),
      ),
      '其它',
    );
    expect(
      localizedSearchSuggestionCategory(
        TranslationType.other,
        locale: const Locale('zh', 'TW'),
      ),
      '其他',
    );
    expect(
      localizedSearchSuggestionCategory(
        TranslationType.parody,
        locale: const Locale('en', 'US'),
      ),
      'Parody',
    );
    expect(
      localizedSearchSuggestionCategory(
        TranslationType.character,
        locale: const Locale('en', 'US'),
      ),
      'Character',
    );
  });

  testWidgets('日间 320 宽度：长英文原文换行省略，中文译文下一行，分类胶囊不重叠',
      (tester) async {
    var tapCount = 0;
    await _pumpTile(
      tester,
      tag: _longTag,
      type: TranslationType.parody,
      onTap: () => tapCount++,
    );

    expect(tester.takeException(), isNull);
    final tile = find.byKey(const ValueKey('suggestion-tile'));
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
    expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
    expect(tester.widget<Text>(translation).maxLines, 2);
    expect(tester.widget<Text>(translation).overflow, TextOverflow.ellipsis);
    expect(tester.widget<Text>(pill).maxLines, 1);
    expect(tester.widget<Text>(pill).overflow, TextOverflow.ellipsis);

    final tileRect = tester.getRect(tile);
    final titleRect = tester.getRect(title);
    final translationRect = tester.getRect(translation);
    final pillRect = tester.getRect(pill);
    expect(tileRect.right, lessThanOrEqualTo(320.5));
    expect(titleRect.right, lessThanOrEqualTo(pillRect.left + 0.5));
    expect(pillRect.right, lessThanOrEqualTo(tileRect.right + 0.5));
    expect(
      translationRect.top,
      greaterThanOrEqualTo(titleRect.bottom - 0.5),
    );

    await tester.tap(tile);
    await tester.pump();
    expect(tapCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('夜间 280 宽度大字：字号层级协调且内容不溢出', (tester) async {
    await _pumpTile(
      tester,
      tag: _longTag,
      type: TranslationType.parody,
      brightness: Brightness.dark,
      size: const Size(280, 600),
      textScale: 1.6,
      onTap: () {},
    );

    expect(tester.takeException(), isNull);
    final tile = find.byKey(const ValueKey('suggestion-tile'));
    final title = find.descendant(of: tile, matching: find.text(_longTag));
    final translation = find.descendant(
      of: tile,
      matching: find.text(_longTranslation),
    );
    final pill = find.descendant(of: tile, matching: find.text('原作'));
    expect(title, findsOneWidget);
    expect(translation, findsOneWidget);
    expect(pill, findsOneWidget);
    expect(Theme.of(tester.element(tile)).brightness, Brightness.dark);

    final titleStyle = tester.widget<Text>(title).style!;
    final subtitleStyle = tester.widget<Text>(translation).style!;
    final pillStyle = tester.widget<Text>(pill).style!;
    expect(titleStyle.fontSize!, greaterThan(subtitleStyle.fontSize!));
    expect(subtitleStyle.fontSize!, greaterThanOrEqualTo(pillStyle.fontSize!));

    final tileRect = tester.getRect(tile);
    final pillRect = tester.getRect(pill);
    expect(tileRect.right, lessThanOrEqualTo(280.5));
    expect(pillRect.right, lessThanOrEqualTo(tileRect.right + 0.5));
    expect(tester.widget<Text>(title).maxLines, 2);
    expect(tester.widget<Text>(translation).maxLines, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无译文或不显示译文时不重复堆叠副标题', (tester) async {
    var tapCount = 0;
    await _pumpTile(
      tester,
      tag: 'zzzz long untranslated release521 tag',
      type: TranslationType.other,
      onTap: () => tapCount++,
    );
    final tile = find.byKey(const ValueKey('suggestion-tile'));
    expect(
      find.descendant(of: tile, matching: find.byType(Text)),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: tile, matching: find.text('其它')),
      findsOneWidget,
    );

    await _pumpTile(
      tester,
      tag: _longTag,
      type: TranslationType.parody,
      showTranslation: false,
      onTap: () => tapCount++,
    );
    final tile2 = find.byKey(const ValueKey('suggestion-tile'));
    expect(
      find.descendant(of: tile2, matching: find.text(_longTranslation)),
      findsNothing,
    );
    expect(
      find.descendant(of: tile2, matching: find.byType(Text)),
      findsNWidgets(2),
    );
    await tester.tap(tile2);
    await tester.pump();
    expect(tapCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('建议列表为浮动搜索按钮预留底部空间，最后一项滚动后不被遮挡',
      (tester) async {
    _configureView(tester, const Size(320, 420));
    final items = List.generate(8, (i) => 'release521 tag $i');
    var tappedIndex = -1;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 420),
            padding: EdgeInsets.only(bottom: 20),
          ),
          child: Scaffold(
            floatingActionButton: FloatingActionButton(
              onPressed: () {},
              child: const Icon(Icons.search),
            ),
            body: SearchSuggestionList(
              headerLabel: '建议',
              reserveBottomForFab: true,
              onClose: () {},
              itemCount: items.length,
              itemBuilder: (context, index) => SearchSuggestionTile(
                key: ValueKey('suggestion-$index'),
                tag: items[index],
                type: TranslationType.other,
                showTranslation: false,
                onTap: () => tappedIndex = index,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final listView = tester.widget<ListView>(find.byType(ListView));
    final padding = listView.padding! as EdgeInsets;
    expect(padding.bottom, greaterThanOrEqualTo(20 + 12 + 88 - 0.01));

    await tester.drag(find.byType(ListView), const Offset(0, -800));
    await tester.pumpAndSettle();
    final last = find.byKey(const ValueKey('suggestion-7'));
    final fab = find.byType(FloatingActionButton);
    final lastRect = tester.getRect(last);
    final fabRect = tester.getRect(fab);
    expect(lastRect.bottom, lessThanOrEqualTo(fabRect.top + 0.5));
    await tester.tapAt(Offset(lastRect.right - 12, lastRect.center.dy));
    await tester.pump();
    expect(tappedIndex, 7);
    expect(tester.takeException(), isNull);
  });

  testWidgets('覆盖层建议列表在键盘弹出时预留底部空间', (tester) async {
    _configureView(tester, const Size(320, 640));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              padding: EdgeInsets.only(bottom: 16),
              viewInsets: EdgeInsets.only(bottom: 240),
            ),
            child: SearchSuggestionList(
              headerLabel: '建议',
              reserveKeyboardInset: true,
              itemCount: 1,
              itemBuilder: (context, index) => const SizedBox(height: 48),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final listView = tester.widget<ListView>(find.byType(ListView));
    final padding = listView.padding! as EdgeInsets;
    expect(padding.bottom, greaterThanOrEqualTo(240 + 16 + 12 - 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('英文界面：标题、关闭提示与分类胶囊均本地化', (tester) async {
    appdata.settings[50] = 'en';
    _configureView(tester, const Size(320, 420));
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchSuggestionList(
            headerLabel: '建议'.tl,
            onClose: () => closed++,
            itemCount: 1,
            itemBuilder: (context, index) => SearchSuggestionTile(
              tag: _longTag,
              type: TranslationType.parody,
              showTranslation: false,
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Suggestions'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.text('Parody'), findsOneWidget);
    expect(find.text('原作'), findsNothing);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 PreSearchPage：窄屏大字暗色键盘弹出时建议列表正确避让并可补全',
      (tester) async {
    appdata.settings[63] = 'release521_fake';
    ComicSource.sources = [
      ComicSource.named(
        name: 'Release521 测试源',
        key: 'release521_fake',
        filePath: '',
        searchPageData: const SearchPageData.named(
          enableTagsSuggestions: true,
        ),
      ),
    ];
    _configureView(tester, const Size(320, 640));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.45),
            padding: EdgeInsets.only(top: 24, bottom: 16),
            viewInsets: EdgeInsets.only(bottom: 260),
          ),
          child: PreSearchPage(),
        ),
      ),
    );
    await tester.pump();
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
    expect(find.byType(SearchSuggestionList), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.text('建议'.tl), findsOneWidget);

    final listView = tester.widget<ListView>(find.byType(ListView));
    final padding = listView.padding! as EdgeInsets;
    expect(padding.bottom, greaterThanOrEqualTo(16 + 12 + 88 - 0.01));
    expect(
      tester.getRect(find.byType(ListView)).bottom,
      lessThanOrEqualTo(640 - 260 + 0.5),
    );
    final titleRect = tester.getRect(title);
    final pillRect = tester.getRect(pill);
    expect(titleRect.right, lessThanOrEqualTo(pillRect.left + 0.5));
    expect(pillRect.right, lessThanOrEqualTo(320.5));
    expect(tester.widget<Text>(title).maxLines, 2);
    expect(tester.widget<Text>(translation).maxLines, 2);
    expect(tester.takeException(), isNull);

    final expectedText = '${_pageTestTag.substring(0, _pageTestTag.length - 4)}'
        '"$_pageTestTag" ';
    await tester.tap(title);
    await tester.pump();
    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.controller!.text, expectedText);
    expect(find.byType(SearchSuggestionTile), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
