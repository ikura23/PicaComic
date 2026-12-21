// 5.2.1 精简回归：搜索结果滚动视图与搜索头共用组件行为。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/search_result_scroll.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('搜索头宽窄阈值与滚动方向判定保持原规则', () {
    expect(searchResultHeaderHeight(601), 96.0);
    expect(searchResultHeaderHeight(900), 96.0);
    expect(searchResultHeaderHeight(600), 60.0);
    expect(searchResultHeaderHeight(320), 60.0);

    expect(searchFabVisibleForScrollDelta(-1), isTrue);
    expect(searchFabVisibleForScrollDelta(1), isFalse);
    expect(searchFabVisibleForScrollDelta(null), isFalse);
    expect(searchFabVisibleForScrollDelta(0), isFalse);
  });

  testWidgets('搜索头在宽屏与窄屏保持原高度、置顶与浮动条件', (tester) async {
    Future<SliverPersistentHeader> pumpHeader({
      required double width,
      required bool showFab,
      required bool useMouseScroll,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                SearchResultHeaderSliver(
                  width: width,
                  showFab: showFab,
                  useMouseScroll: useMouseScroll,
                  child: const SizedBox(height: 60),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.widget<SliverPersistentHeader>(
        find.byType(SliverPersistentHeader),
      );
    }

    var header = await pumpHeader(
      width: 601,
      showFab: true,
      useMouseScroll: true,
    );
    expect(header.pinned, isTrue);
    expect(header.floating, isFalse);
    expect(header.delegate.maxExtent, 96.0);
    expect(header.delegate.minExtent, 96.0);

    header = await pumpHeader(
      width: 600,
      showFab: true,
      useMouseScroll: false,
    );
    expect(header.pinned, isFalse);
    expect(header.floating, isTrue);
    expect(header.delegate.maxExtent, 60.0);
    expect(header.delegate.minExtent, 60.0);

    header = await pumpHeader(
      width: 900,
      showFab: false,
      useMouseScroll: true,
    );
    expect(header.pinned, isFalse);
    expect(header.floating, isFalse);
    expect(header.delegate.maxExtent, 96.0);
    expect(header.delegate.minExtent, 96.0);
  });

  testWidgets('滚动通知移除建议浮层、切换 FAB 显隐并保持冒泡返回值',
      (tester) async {
    var showFab = true;
    var dismissCount = 0;
    var outerNotifications = 0;
    final changes = <bool>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotificationListener<ScrollUpdateNotification>(
            onNotification: (notification) {
              outerNotifications++;
              return false;
            },
            child: StatefulBuilder(
              builder: (context, setState) {
                return SearchResultScrollView(
                  showFab: showFab,
                  onDismissSuggestions: () => dismissCount++,
                  onShowFabChanged: (value) {
                    changes.add(value);
                    setState(() {
                      showFab = value;
                    });
                  },
                  child: ListView.builder(
                    itemCount: 100,
                    itemBuilder: (_, index) => SizedBox(
                      height: 48,
                      child: Text('item $index'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final listFinder = find.byType(ListView);
    expect(showFab, isTrue);

    outerNotifications = 0;
    await tester.drag(listFinder, const Offset(0, -240));
    await tester.pump();
    expect(showFab, isFalse);
    expect(changes, [false]);
    expect(dismissCount, greaterThan(0));
    expect(outerNotifications, greaterThan(0));

    outerNotifications = 0;
    await tester.drag(listFinder, const Offset(0, -200));
    await tester.pump();
    expect(showFab, isFalse);
    expect(changes, [false]);
    expect(outerNotifications, 0);

    outerNotifications = 0;
    await tester.drag(listFinder, const Offset(0, 240));
    await tester.pump();
    expect(showFab, isTrue);
    expect(changes, [false, true]);
    expect(outerNotifications, greaterThan(0));
  });

  testWidgets('滚动导致重建时搜索输入焦点与文本保持不变', (tester) async {
    final focusNode = FocusNode();
    final controller = TextEditingController(text: 'keyword');
    addTearDown(() {
      focusNode.dispose();
      controller.dispose();
    });
    var showFab = true;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return SearchResultScrollView(
                showFab: showFab,
                onDismissSuggestions: () {},
                onShowFabChanged: (value) {
                  setState(() {
                    showFab = value;
                  });
                },
                child: Column(
                  children: [
                    SizedBox(
                      height: 60,
                      child: TextField(
                        focusNode: focusNode,
                        controller: controller,
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: 50,
                        itemBuilder: (_, index) => SizedBox(
                          height: 48,
                          child: Text('row $index'),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pump();
    expect(showFab, isFalse);
    expect(focusNode.hasFocus, isTrue);
    expect(controller.text, 'keyword');
  });
}
