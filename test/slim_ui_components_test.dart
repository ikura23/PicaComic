// 5.2.1 公共组件精简回归：保留现役标签栏、分类弹窗、侧边栏与 Flyout 入口。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/category_selector.dart';
import 'package:pica_comic/components/components.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    appdata.settings[50] = 'cn';
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
  });

  testWidgets('AppTabBar 指示器沿用共享标签栏高度并跟随选中项', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: const DefaultTabController(
          length: 3,
          child: Scaffold(
            body: AppTabBar(
              tabs: [
                Tab(text: '甲'),
                Tab(text: '乙'),
                Tab(text: '丙'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final customPaint = tester.widget<CustomPaint>(
      find
          .descendant(
            of: find.byType(AppTabBar),
            matching: find.byWidgetPredicate(
              (widget) => widget is CustomPaint && widget.painter != null,
            ),
          )
          .first,
    );
    final dynamic painter = customPaint.painter;
    expect(painter, isNotNull);
    final Rect indicator = painter.indicatorRect(const Size(360, 48), 0) as Rect;
    expect(indicator.top, closeTo(48.0 - 3.6, 1e-6));
    expect(indicator.height, 3.0);
    expect(indicator.width, greaterThan(0));

    TabController controller = DefaultTabController.of(
      tester.element(find.byType(AppTabBar)),
    );
    expect(controller.index, 0);

    await tester.tap(find.text('乙'));
    await tester.pumpAndSettle();
    controller = DefaultTabController.of(tester.element(find.byType(AppTabBar)));
    expect(controller.index, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppTabBar 选中项写入 PageStorage 并在重建后恢复', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);

    final bucket = PageStorageBucket();
    Widget buildTabs() {
      return MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: PageStorage(
          bucket: bucket,
          child: const DefaultTabController(
            length: 3,
            child: Scaffold(
              body: AppTabBar(
                key: PageStorageKey('component-tabs'),
                tabs: [
                  Tab(text: '一'),
                  Tab(text: '二'),
                  Tab(text: '三'),
                ],
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildTabs());
    await tester.pump();
    await tester.tap(find.text('三'));
    await tester.pumpAndSettle();
    expect(
      bucket.readState(
        tester.element(find.byType(AppTabBar)),
        identifier: 'app_tab_bar_selected_index',
      ),
      2,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(buildTabs());
    await tester.pump();
    expect(
      DefaultTabController.of(tester.element(find.byType(AppTabBar))).index,
      2,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppTabBar 窄屏切换远端标签时滚动指示项居中', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(240, 640);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: const DefaultTabController(
          length: 6,
          child: Scaffold(
            body: AppTabBar(
              tabs: [
                Tab(text: '第一个标签'),
                Tab(text: '第二个标签'),
                Tab(text: '第三个标签'),
                Tab(text: '第四个标签'),
                Tab(text: '第五个标签'),
                Tab(text: '第六个标签'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final controller = DefaultTabController.of(
      tester.element(find.byType(AppTabBar)),
    );
    controller.animateTo(5);
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(AppTabBar),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scrollable.position.axis, Axis.horizontal);
    expect(scrollable.position.pixels, greaterThan(0));
    expect(controller.index, 5);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('TabActionButton 保留独立高度与点击行为', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: TabActionButton(
              icon: const Icon(Icons.add),
              text: '操作',
              onPressed: () => tapped = true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.getSize(find.byType(TabActionButton)).height, 46.0);
    await tester.tap(find.text('操作'));
    expect(tapped, isTrue);
  });

  testWidgets('CategorySelectorDialog 全选、切换并确定返回分类', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    List<String>? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (context) => CategorySelectorDialog(
                      categories: const ['动作', '恋爱', '科幻'],
                      initialSelectedCategories: const ['动作'],
                      onCategoriesSelected: (value) {
                        selected = List<String>.from(value);
                      },
                    ),
                  );
                },
                child: const Text('打开分类'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开分类'));
    await tester.pumpAndSettle();
    expect(find.text('选择分类 (1/3)'), findsOneWidget);

    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(find.text('选择分类 (3/3)'), findsOneWidget);

    await tester.tap(find.text('恋爱'));
    await tester.pumpAndSettle();
    expect(find.text('选择分类 (2/3)'), findsOneWidget);

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(selected, ['动作', '科幻']);
    expect(find.byType(CategorySelectorDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CategorySelectorDialog 取消不提交选择结果', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (context) => CategorySelectorDialog(
                      categories: const ['动作', '恋爱'],
                      initialSelectedCategories: const [],
                      onCategoriesSelected: (_) => calls++,
                    ),
                  );
                },
                child: const Text('打开分类'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开分类'));
    await tester.pumpAndSettle();
    expect(find.text('选择分类 (0/2)'), findsOneWidget);

    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(find.text('选择分类 (2/2)'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.byType(CategorySelectorDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('FlyoutIconButton 保留弹出、关闭与 FlyoutContent 展示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: FlyoutIconButton(
              icon: const Icon(Icons.more_vert),
              flyoutBuilder: (context) => FlyoutContent(
                title: '组件菜单',
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.byType(FlyoutContent), findsOneWidget);
    expect(find.text('组件菜单'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(FlyoutContent), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showSideBar 仍可打开并返回侧边栏内容', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showSideBar(
                    context,
                    const Text('侧栏内容'),
                    title: '侧栏标题',
                  );
                },
                child: const Text('打开侧栏'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开侧栏'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('侧栏标题'), findsOneWidget);
    expect(find.text('侧栏内容'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('侧栏内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('GlassIconActionButton 保留点击回调', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: GlassIconActionButton(
              icon: Icons.settings,
              tooltip: '设置',
              onTap: () => tapped = true,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.settings));
    expect(tapped, isTrue);
  });
}
