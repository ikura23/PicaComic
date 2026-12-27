// #71 回归测试：EH、NH 搜索语言预设（不限/中文/日语/英语）清晰高亮、再次点击取消、
// 覆盖全局不改偏好、不污染输入框、保留手输高级语法、清空/切源/再搜无残留。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import 'package:pica_comic/pages/search/search_language_preset.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _configureView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

OptionChip _chipByKey(WidgetTester tester, String suffix) {
  return tester.widget<OptionChip>(
    find.byKey(ValueKey('search_lang_chip_$suffix')),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    final previousLang = appdata.settings[50];
    appdata.settings[50] = 'cn';
    await TagsTranslation.readData();
    await AppTranslation.init();
    appdata.settings[50] = previousLang;
  });

  setUp(() {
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

  group('搜索语言预设纯逻辑校验', () {
    test('未手动选择跟随全局；再次点击已选语言可取消为不限且不修改全局设置', () {
      appdata.settings[69] = '1'; // 全局中文
      expect(
        effectiveSearchLanguagePresetValue(
          enableLanguageFilter: true,
          manualLanguage: null,
        ),
        equals('chinese'),
      );
      expect(
        composeSearchKeywordWithLanguage(
          rawInput: 'touhou',
          enableLanguageFilter: true,
          manualLanguage: null,
        ),
        equals('touhou language:chinese'),
      );

      // 再次点击“中文”取消 -> 变为显式不限 ''
      final cancelled = nextManualSearchLanguage(
        currentEffectiveValue: 'chinese',
        tappedValue: 'chinese',
      );
      expect(cancelled, equals(kSearchLanguageUnlimited));
      expect(
        effectiveSearchLanguagePresetValue(
          enableLanguageFilter: true,
          manualLanguage: cancelled,
        ),
        equals(kSearchLanguageUnlimited),
      );
      expect(
        composeSearchKeywordWithLanguage(
          rawInput: 'touhou',
          enableLanguageFilter: true,
          manualLanguage: cancelled,
        ),
        equals('touhou'),
      );
      // 绝不修改全局设置
      expect(appdata.settings[69], equals('1'));
    });

    test('完整保留手输高级语法（含引号/\$与取反），不覆写也不重复追加', () {
      appdata.settings[69] = '1';
      expect(
        composeSearchKeywordWithLanguage(
          rawInput: 'artist:foo language:"japanese"\$',
          enableLanguageFilter: true,
          manualLanguage: 'chinese',
        ),
        equals('artist:foo language:"japanese"\$'),
      );
      expect(
        composeSearchKeywordWithLanguage(
          rawInput: 'parody:bar -language:english',
          enableLanguageFilter: true,
          manualLanguage: 'chinese',
        ),
        equals('parody:bar -language:english'),
      );
    });
  });

  group('EH 与 NH 搜索页/结果页 Widget 回归', () {
    late List<({String source, String keyword})> requests;

    void installSources() {
      requests = <({String source, String keyword})>[];
      ComicSource.sources = [
        ComicSource.named(
          name: 'E-Hentai',
          key: 'ehentai',
          filePath: '',
          searchPageData: SearchPageData.named(
            enableLanguageFilter: true,
            loadPage: (keyword, page, options) async {
              requests.add((source: 'ehentai', keyword: keyword));
              return const Res<List<BaseComic>>([]);
            },
          ),
        ),
        ComicSource.named(
          name: 'nhentai',
          key: 'nhentai',
          filePath: '',
          searchPageData: SearchPageData.named(
            enableLanguageFilter: true,
            loadPage: (keyword, page, options) async {
              requests.add((source: 'nhentai', keyword: keyword));
              return const Res<List<BaseComic>>([]);
            },
          ),
        ),
        ComicSource.named(
          name: '其他源',
          key: 'other_src',
          filePath: '',
          searchPageData: SearchPageData.named(
            enableLanguageFilter: false,
            loadPage: (keyword, page, options) async {
              requests.add((source: 'other_src', keyword: keyword));
              return const Res<List<BaseComic>>([]);
            },
          ),
        ),
      ];
    }

    for (final sourceKey in const ['ehentai', 'nhentai']) {
      testWidgets(
        '$sourceKey：全局开启自动筛选时高亮生效项，点击取消/不限后覆盖本次且不改全局、输入框无污染',
        (tester) async {
          installSources();
          appdata.settings[69] = '1'; // 全局自动中文
          appdata.settings[63] = sourceKey;
          _configureView(tester, const Size(420, 820));
          final navKey = GlobalKey<NavigatorState>();
          App.mainNavigatorKey = navKey;

          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navKey,
              theme: ThemeData(useMaterial3: true),
              home: const PreSearchPage(),
            ),
          );
          await tester.pumpAndSettle();

          // 搜索页显示四个中文预设标签，且一进来就高亮全局生效项“中文”
          expect(find.text('不限'), findsOneWidget);
          expect(find.text('中文'), findsOneWidget);
          expect(find.text('日语'), findsOneWidget);
          expect(find.text('英语'), findsOneWidget);
          expect(_chipByKey(tester, 'chinese').isSelected, isTrue);
          expect(_chipByKey(tester, 'any').isSelected, isFalse);

          // 再次点击已选中的“中文” -> 取消为“不限”，全局设置仍保持 '1'
          await tester.tap(find.byKey(const ValueKey('search_lang_chip_chinese')));
          await tester.pumpAndSettle();
          expect(_chipByKey(tester, 'any').isSelected, isTrue);
          expect(_chipByKey(tester, 'chinese').isSelected, isFalse);
          expect(appdata.settings[69], equals('1'));

          // 输入关键词并提交进入结果页
          await tester.enterText(find.byType(TextField).first, 'magic');
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();

          // 结果页请求不含 language:chinese，且输入框保持纯关键词 'magic'
          expect(requests, isNotEmpty);
          expect(requests.last.source, equals(sourceKey));
          expect(requests.last.keyword, equals('magic'));
          final resultInput =
              tester.widget<TextField>(find.byType(TextField).first);
          expect(resultInput.controller?.text, equals('magic'));
          expect(_chipByKey(tester, 'any').isSelected, isTrue);

          // 在结果页点“日语” -> 发出含 language:japanese 请求，但输入框仍保持纯文本 'magic'
          await tester.tap(find.byKey(const ValueKey('search_lang_chip_japanese')));
          await tester.pumpAndSettle();
          expect(requests.last.keyword, equals('magic language:japanese'));
          expect(resultInput.controller?.text, equals('magic'));
          expect(_chipByKey(tester, 'japanese').isSelected, isTrue);

          // 再次点击“日语”取消 -> 恢复不限，请求变回纯 'magic'，无隐藏/重复条件
          await tester.tap(find.byKey(const ValueKey('search_lang_chip_japanese')));
          await tester.pumpAndSettle();
          expect(requests.last.keyword, equals('magic'));
          expect(_chipByKey(tester, 'any').isSelected, isTrue);
          expect(appdata.settings[69], equals('1'));
        },
      );

      testWidgets(
        '$sourceKey：全局关闭时默认不限，清空输入、手输高级语法、再次搜索均无重复或隐藏语言条件',
        (tester) async {
          installSources();
          appdata.settings[69] = '0'; // 全局关闭
          _configureView(tester, const Size(420, 820));

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: SearchResultPage(
                keyword: 'hero',
                sourceKey: sourceKey,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(_chipByKey(tester, 'any').isSelected, isTrue);
          expect(requests.last.keyword, equals('hero'));

          // 选择英语预设
          await tester.tap(find.byKey(const ValueKey('search_lang_chip_english')));
          await tester.pumpAndSettle();
          expect(requests.last.keyword, equals('hero language:english'));

          // 输入高级搜索语法再搜：必须原样保留，不追加第二个 language:english，
          // 且界面不显示与手输冲突的预设高亮、点击其他预设也不产生假高亮。
          await tester.enterText(
            find.byType(TextField).first,
            'hero language:"chinese"\$',
          );
          await tester.pumpAndSettle();
          expect(_chipByKey(tester, 'any').isSelected, isFalse);
          expect(_chipByKey(tester, 'chinese').isSelected, isFalse);
          expect(_chipByKey(tester, 'japanese').isSelected, isFalse);
          expect(_chipByKey(tester, 'english').isSelected, isFalse);

          // 手输语法期间点击“日语”不应产生假高亮
          await tester.tap(find.byKey(const ValueKey('search_lang_chip_japanese')));
          await tester.pumpAndSettle();
          expect(_chipByKey(tester, 'japanese').isSelected, isFalse);

          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(requests.last.keyword, equals('hero language:"chinese"\$'));

          // 清空输入后，预设芯片恢复可交互与高亮；再点“不限”并搜索，请求为空串无隐藏残留
          await tester.enterText(find.byType(TextField).first, '');
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('search_lang_chip_any')));
          await tester.pumpAndSettle();
          expect(_chipByKey(tester, 'any').isSelected, isTrue);
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(requests.last.keyword, equals(''));
        },
      );
    }

    testWidgets('窄屏 EH 加载和失败时语言按钮不覆盖搜索框', (tester) async {
      _configureView(tester, const Size(360, 800));
      ComicSource.sources = [
        ComicSource.named(
          name: 'E-Hentai',
          key: 'ehentai',
          filePath: '',
          searchPageData: SearchPageData.named(
            enableLanguageFilter: true,
            loadPage: (keyword, page, options) async {
              await Future<void>.delayed(const Duration(milliseconds: 500));
              return const Res<List<BaseComic>>.error('EH 已封禁当前 IP，剩余 1 小时 12 分钟。');
            },
          ),
        ),
      ];
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: const SearchResultPage(keyword: 'sample', sourceKey: 'ehentai'),
      ));
      void checkHeader() {
        final input = tester.getRect(find.byType(TextField).first);
        final chip = tester.getRect(find.byKey(const ValueKey('search_lang_chip_any')));
        expect(input.bottom, lessThanOrEqualTo(chip.top));
        expect(input.height, greaterThanOrEqualTo(36));
      }
      await tester.pump(const Duration(milliseconds: 50));
      checkHeader();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 小时 12 分钟'), findsOneWidget);
      checkHeader();
    });

    testWidgets('结果页切换来源到不支持语言过滤的源时，不携带旧源 language 条件', (tester) async {
      installSources();
      appdata.settings[69] = '1'; // 全局中文
      _configureView(tester, const Size(480, 820));

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: const SearchResultPage(
            keyword: 'cat',
            sourceKey: 'ehentai',
            languageOverride: 'japanese',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(requests.last.source, equals('ehentai'));
      expect(requests.last.keyword, equals('cat language:japanese'));

      // 点切换源按钮并切到 other_src（不支持语言筛选）
      await tester.tap(find.byIcon(Icons.dataset_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('其他源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();

      expect(requests.last.source, equals('other_src'));
      expect(requests.last.keyword, equals('cat'));
      expect(find.byKey(const ValueKey('search_lang_chip_any')), findsNothing);
    });
  });
}
