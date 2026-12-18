import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/pages/me_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/pages/welcome_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final directory = Directory.systemTemp.createTempSync('pica-home');
  setUpAll(() async {
    App.dataPath = directory.path;
    App.cachePath = directory.path;
    appdata.settings[22] = '${directory.path}/downloads';
    await DownloadManager().init();
    await HistoryManager().init();
    appdata.settings[50] = 'cn';
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
    SharedPreferences.setMockInitialValues({
      'lastComicSourceCheck': DateTime.now().millisecondsSinceEpoch,
    });
  });
  tearDownAll(() => directory.deleteSync(recursive: true));

  for (final (size, brightness, scale) in [
    (const Size(320, 680), Brightness.light, 1.45),
    (const Size(390, 844), Brightness.dark, 1.0),
    (const Size(1150, 780), Brightness.light, 1.0),
  ]) {
    testWidgets('首页布局和页面切换 $size $brightness', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      App.mainNavigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.navigatorKey,
          theme: ThemeData(useMaterial3: true, brightness: brightness),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
            ),
            child: NaviPane(
              navigatorKey: App.mainNavigatorKey!,
              observer: NaviObserver(),
              paneItems: [
                PaneItemEntry(
                  label: '主页',
                  icon: Icons.home_outlined,
                  activeIcon: Icons.home,
                ),
                PaneItemEntry(
                  label: '收藏夹',
                  icon: Icons.local_activity_outlined,
                  activeIcon: Icons.local_activity,
                ),
                PaneItemEntry(
                  label: '发现',
                  icon: Icons.explore_outlined,
                  activeIcon: Icons.explore,
                ),
                PaneItemEntry(
                  label: '分类',
                  icon: Icons.category_outlined,
                  activeIcon: Icons.category,
                ),
              ],
              paneActions: [
                PaneActionEntry(
                  label: '工具',
                  icon: Icons.handyman_outlined,
                  onTap: () {},
                ),
                PaneActionEntry(
                  label: '设置',
                  icon: Icons.settings,
                  onTap: () {},
                ),
              ],
              pageBuilder: (i) => i == 0 ? const MePage() : const Text('第二页'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(find.text('继续阅读'), findsOneWidget);
      expect(find.text('账号管理'), findsOneWidget);
      expect(find.text('漫画源'), findsOneWidget);
      expect(find.text('我的书库'), findsNothing);
      expect(
        tester.getTopLeft(find.text('追更')).dy,
        lessThan(tester.getTopLeft(find.text('账号管理')).dy),
      );
      expect(
        tester.getTopLeft(find.text('账号管理')).dy,
        lessThan(tester.getTopLeft(find.text('漫画源')).dy),
      );
      await tester.tap(
        find.byIcon(Icons.local_activity_outlined).hitTestable().last,
      );
      await tester.pumpAndSettle();
      expect(find.text('第二页'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.home_outlined).hitTestable().last);
      await tester.pumpAndSettle();
      expect(find.text('继续阅读'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('原版首页保留搜索、追更和历史入口，不依赖动效', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: MePage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('全部历史'), findsOneWidget);
    expect(find.text('追更'), findsOneWidget);
    expect(find.text('本地漫画库'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 700));
  });

  testWidgets('点选手动设置只展开表单，未确认不修改原来的网络设置', (tester) async {
    final old = appdata.settings[8];
    addTearDown(() => appdata.settings[8] = old);
    appdata.settings[8] = '';
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(
          body: SingleChildScrollView(child: NetworkSettings()),
        ),
      ),
    );
    await tester.tap(find.text('代理设置'));
    await tester.pumpAndSettle();
    expect(find.text('主机'), findsNothing);
    await tester.tap(find.text('手动'));
    await tester.pumpAndSettle();
    expect(find.text('主机'), findsOneWidget);
    expect(appdata.settings[8], '');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('新手引导可以在连续模式和分页模式之间切换', (tester) async {
    final pref = appdata.appSettings;
    final old = pref.comicsListDisplayType;
    addTearDown(() => pref.comicsListDisplayType = old);
    pref.comicsListDisplayType = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(body: WelcomePage()),
      ),
    );
    tester
        .widget<PageView>(find.byType(PageView).first)
        .controller!
        .jumpToPage(4);
    await tester.pumpAndSettle();
    await tester.tap(find.text('分页模式'));
    await tester.pump();
    expect(pref.comicsListDisplayType, 1);
    await tester.tap(find.text('连续模式'));
    await tester.runAsync(appdata.flushPendingSettingsWrite);
    await tester.pump(const Duration(milliseconds: 300));
    expect(pref.comicsListDisplayType, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 700));
  });

  test('下载目录与阅读进度可从临时书库重新打开', () async {
    expect(
      File('${directory.path}/downloads/download.db').existsSync(),
      isTrue,
    );
    expect(DownloadManager().total, 0);
    final item = History(
      HistoryType.picacg,
      DateTime.now(),
      '示例',
      '',
      '',
      2,
      5,
      'sample',
      {1, 2},
      12,
      ['标签'],
      .25,
    );
    await HistoryManager().addHistory(item);
    final reopened = HistoryManager.create();
    await reopened.init();
    final saved = reopened.findSync('sample');
    expect(saved?.ep, 2);
    expect(saved?.page, 5);
    expect(saved?.maxPage, 12);
    expect(saved?.readEpisode, {1, 2});
    expect(saved?.scrollOffset, .25);
    expect(saved?.tags, ['标签']);
  });

  testWidgets('文字续读模式显示原有进度，窄屏大字仍能使用', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.reset);
    appdata.appSettings.homePageHistoryDisplayType = 1;
    await tester.runAsync(
      () => HistoryManager().addHistory(
        History(
          HistoryType.picacg,
          DateTime.now(),
          '示例漫画标题很长很长很长很长很长',
          '',
          '',
          3,
          21,
          'large-text',
          {1, 2, 3},
          42,
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(320, 680),
            textScaler: TextScaler.linear(1.6),
          ),
          child: Scaffold(body: MePage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('21/42'), findsOneWidget);
    final card = find
        .ancestor(
          of: find.textContaining('21/42'),
          matching: find.byType(InkWell),
        )
        .first;
    expect(tester.widget<InkWell>(card).onTap, isNotNull);
    expect(tester.widget<InkWell>(card).onLongPress, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 700));
  });
}
