// 5.2.1 精简回归：普通/分组章节网格共用组件行为。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/episode_grid.dart';

Future<void> _pumpSliver(WidgetTester tester, Widget sliver) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(
        body: CustomScrollView(slivers: [sliver]),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;

  setUp(() {
    originalLanguage = appdata.settings[50];
    appdata.settings[50] = 'cn';
  });

  tearDown(() {
    appdata.settings[50] = originalLanguage;
  });

  test('倒序索引、全局话号、展开阈值与分组偏移保持原规则', () {
    expect(episodeIndexForDisplay(0, 5, reverseOrder: false), 0);
    expect(episodeIndexForDisplay(4, 5, reverseOrder: false), 4);
    expect(episodeIndexForDisplay(0, 5, reverseOrder: true), 4);
    expect(episodeIndexForDisplay(4, 5, reverseOrder: true), 0);

    expect(episodeNumberForIndex(0), 1);
    expect(episodeNumberForIndex(2, baseOffset: 5), 8);

    expect(visibleEpisodeCount(12, showFull: false), 12);
    expect(visibleEpisodeCount(25, showFull: false), 20);
    expect(visibleEpisodeCount(25, showFull: true), 25);

    expect(shouldShowFullEpisodeButton(20, false), isFalse);
    expect(shouldShowFullEpisodeButton(21, false), isTrue);
    expect(shouldShowFullEpisodeButton(21, true), isFalse);

    final grouped = <String, List<String>>{
      '上': ['1', '2', '3'],
      '中': ['4', '5'],
      '下': ['6'],
    };
    final names = grouped.keys.toList();
    expect(groupedEpisodeOffset(grouped, names, 0), 0);
    expect(groupedEpisodeOffset(grouped, names, 1), 3);
    expect(groupedEpisodeOffset(grouped, names, 2), 5);
  });

  testWidgets('普通章节倒序显示并按真实下标回调，已读标记仍对应全局话号',
      (tester) async {
    final taps = <(int, int)>[];
    await _pumpSliver(
      tester,
      EpisodeGridSliver(
        titles: const ['第一话', '第二话', '第三话'],
        reverseOrder: true,
        readEpisodes: const {2},
        selectingReadEps: false,
        selectedReadEps: const <int>{},
        showFull: true,
        onSelectionChanged: () {},
        onEpisodeTap: (episodeIndex, episodeNumber) {
          taps.add((episodeIndex, episodeNumber));
        },
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('第一话'), findsOneWidget);
    expect(find.text('第二话'), findsOneWidget);
    expect(find.text('第三话'), findsOneWidget);

    final thirdX = tester.getTopLeft(find.text('第三话')).dx;
    final secondX = tester.getTopLeft(find.text('第二话')).dx;
    final firstX = tester.getTopLeft(find.text('第一话')).dx;
    expect(thirdX, lessThan(secondX));
    expect(secondX, lessThan(firstX));

    final readText = tester.widget<Text>(find.text('第二话'));
    final readContext = tester.element(find.text('第二话'));
    expect(
      readText.style?.color,
      Theme.of(readContext).colorScheme.outline,
    );

    await tester.tap(find.text('第三话'));
    await tester.pump();
    expect(taps.last, (2, 3));
    await tester.tap(find.text('第一话'));
    await tester.pump();
    expect(taps.last, (0, 1));
  });

  testWidgets('分组章节按跨组全局话号批量选择与取消并触发刷新', (tester) async {
    final selected = <int>{};
    var refreshCount = 0;
    var tapCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: StatefulBuilder(
          builder: (context, setState) {
            return Scaffold(
              body: CustomScrollView(
                slivers: [
                  EpisodeGridSliver(
                    titles: const ['A1', 'A2'],
                    baseOffset: 4,
                    reverseOrder: true,
                    readEpisodes: const {6},
                    selectingReadEps: true,
                    selectedReadEps: selected,
                    showFull: true,
                    onSelectionChanged: () {
                      refreshCount++;
                      setState(() {});
                    },
                    onEpisodeTap: (_, __) {
                      tapCount++;
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('A2'));
    await tester.pump();
    expect(selected, {6});
    expect(refreshCount, 1);
    final selectedText = tester.widget<Text>(find.text('A2'));
    final selectedContext = tester.element(find.text('A2'));
    expect(
      selectedText.style?.color,
      Theme.of(selectedContext).colorScheme.onPrimaryContainer,
    );

    await tester.tap(find.text('A1'));
    await tester.pump();
    expect(selected, {6, 5});

    await tester.tap(find.text('A2'));
    await tester.pump();
    expect(selected, {5});
    expect(refreshCount, 3);
    expect(tapCount, 0);
  });

  testWidgets('分组章节非选择模式按组内下标回调并带跨组全局话号', (tester) async {
    final taps = <(int, int)>[];
    await _pumpSliver(
      tester,
      EpisodeGridSliver(
        titles: const ['A1', 'A2'],
        baseOffset: 4,
        reverseOrder: true,
        readEpisodes: const {6},
        selectingReadEps: false,
        selectedReadEps: const <int>{},
        showFull: true,
        onSelectionChanged: () {},
        onEpisodeTap: (episodeIndex, episodeNumber) {
          taps.add((episodeIndex, episodeNumber));
        },
      ),
    );

    expect(tester.takeException(), isNull);
    final groupReadText = tester.widget<Text>(find.text('A2'));
    final groupReadContext = tester.element(find.text('A2'));
    expect(
      groupReadText.style?.color,
      Theme.of(groupReadContext).colorScheme.outline,
    );

    await tester.tap(find.text('A2'));
    await tester.pump();
    expect(taps.last, (1, 6));
    await tester.tap(find.text('A1'));
    await tester.pump();
    expect(taps.last, (0, 5));
  });

  testWidgets('章节超过折叠阈值时仅在展开后构建全部条目', (tester) async {
    final titles = List<String>.generate(25, (i) => 'E${i + 1}');

    await _pumpSliver(
      tester,
      EpisodeGridSliver(
        titles: titles,
        reverseOrder: false,
        readEpisodes: const <int>{},
        selectingReadEps: false,
        selectedReadEps: const <int>{},
        showFull: false,
        onSelectionChanged: () {},
        onEpisodeTap: (_, __) {},
      ),
    );
    expect(find.text('E20'), findsOneWidget);
    expect(find.text('E21'), findsNothing);
    expect(find.text('E25'), findsNothing);

    await _pumpSliver(
      tester,
      EpisodeGridSliver(
        titles: titles,
        reverseOrder: false,
        readEpisodes: const <int>{},
        selectingReadEps: false,
        selectedReadEps: const <int>{},
        showFull: true,
        onSelectionChanged: () {},
        onEpisodeTap: (_, __) {},
      ),
    );
    expect(find.text('E21'), findsOneWidget);
    expect(find.text('E25'), findsOneWidget);
  });

  testWidgets('显示全部按钮保留总数文案并执行展开回调', (tester) async {
    var pressed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: EpisodeShowAllButton(
              total: 25,
              onPressed: () => pressed++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('(25)'), findsOneWidget);
    await tester.tap(find.textContaining('(25)'));
    await tester.pump();
    expect(pressed, 1);
  });
}
