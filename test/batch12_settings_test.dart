// 第十二批设置页回归：合成数据验证双端共享回调、窄屏选择项外部更新同步、
// 弹窗重建状态保留与控制器生命周期释放。不联网、不读取用户数据。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/components.dart' show AdaptiveSwitch;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/download.dart' show DownloadManager;
import 'package:pica_comic/pages/settings/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('pica-batch12-settings-');
    App.dataPath = tempDir.path;
    App.cachePath = tempDir.path;
  });

  tearDownAll(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    appdata.settings[50] = 'cn';
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
  });

  testWidgets('窄屏 SelectSetting 在外部设置值变化后同步显示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);

    Widget build(int initialValue) => MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(
        body: SizedBox(
          width: 360,
          child: SelectSetting(
            leading: const Icon(Icons.tune),
            title: '合成选项',
            values: const ['甲', '乙', '丙'],
            onChanged: (_) {},
            initialValue: initialValue,
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(0));
    expect(find.text('甲'), findsOneWidget);

    await tester.pumpWidget(build(2));
    expect(find.text('丙'), findsOneWidget);
    expect(find.text('甲'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('SwitchSetting 共享写回逻辑并即时刷新显示值', (tester) async {
    final oldValue = appdata.settings[7];
    addTearDown(() async {
      appdata.settings[7] = oldValue;
      await appdata.flushPendingSettingsWrite();
    });
    appdata.settings[7] = '0';

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(
          body: SwitchSetting(
            title: '合成开关',
            icon: Icon(Icons.tune),
            settingsIndex: 7,
          ),
        ),
      ),
    );
    expect(
      tester.widget<AdaptiveSwitch>(find.byType(AdaptiveSwitch)).value,
      isFalse,
    );

    await tester.tap(find.byType(AdaptiveSwitch));
    await tester.pump();
    expect(appdata.settings[7], '1');
    expect(
      tester.widget<AdaptiveSwitch>(find.byType(AdaptiveSwitch)).value,
      isTrue,
    );

    await tester.runAsync(appdata.flushPendingSettingsWrite);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('代理弹窗重建保留输入，切换只更新弹窗状态', (tester) async {
    final oldProxy = appdata.settings[8];
    addTearDown(() => appdata.settings[8] = oldProxy);
    appdata.settings[8] = '127.0.0.1:7890';

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => setProxy(context),
                child: const Text('open-proxy'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-proxy'));
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    expect(fieldFinder, findsOneWidget);
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    expect(controller.text, '127.0.0.1:7890');
    expect(tester.widget<TextField>(fieldFinder).readOnly, isFalse);

    final route = ModalRoute.of(tester.element(fieldFinder))!;
    for (var i = 0; i < 8; i++) {
      route.changedExternalState();
      await tester.pump();
    }
    expect(
      identical(tester.widget<TextField>(fieldFinder).controller, controller),
      isTrue,
    );
    expect(controller.text, '127.0.0.1:7890');

    final switchFinder = find.byType(AdaptiveSwitch);
    await tester.tap(switchFinder);
    await tester.pump();
    expect(tester.widget<TextField>(fieldFinder).readOnly, isTrue);
    expect(controller.text, '');
    expect(appdata.settings[8], '127.0.0.1:7890');

    await tester.tap(switchFinder);
    await tester.pump();
    expect(tester.widget<TextField>(fieldFinder).readOnly, isFalse);
    expect(appdata.settings[8], '127.0.0.1:7890');

    Navigator.of(tester.element(fieldFinder)).pop();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('下载目录弹窗跨重建保留输入，关闭后释放输入控制器', (tester) async {
    final oldPath = appdata.settings[22];
    addTearDown(() => appdata.settings[22] = oldPath);
    final syntheticPath = '${tempDir.path}${Platform.pathSeparator}downloads';
    final nextPath = '$syntheticPath-2';
    appdata.settings[22] = syntheticPath;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showDialog(
                  context: context,
                  builder: (_) => SetDownloadFolderDialog(
                    paths: ['$syntheticPath-alt'],
                    haveManageFilesPermission: true,
                  ),
                ),
                child: const Text('open-download-dir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-download-dir'));
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    expect(fieldFinder, findsOneWidget);
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    await tester.enterText(fieldFinder, nextPath);
    await tester.pump();

    final route = ModalRoute.of(tester.element(fieldFinder))!;
    for (var i = 0; i < 8; i++) {
      route.changedExternalState();
      await tester.pump();
    }
    expect(
      identical(tester.widget<TextField>(fieldFinder).controller, controller),
      isTrue,
      reason: '弹窗路由重建不应丢失用户已输入的路径',
    );
    expect(controller.text, nextPath);
    expect(appdata.settings[22], syntheticPath);

    Navigator.of(tester.element(fieldFinder)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      () => controller.addListener(() {}),
      returnsNormally,
      reason: '退场动画尚未结束时不应提前释放输入控制器',
    );
    await tester.pumpAndSettle();
    expect(
      () => controller.addListener(() {}),
      throwsFlutterError,
      reason: '弹窗路由卸载后应释放输入控制器',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('下载目录弹窗快速连点确认只关闭弹窗，不误退下层页面', (tester) async {
    final oldPath = appdata.settings[22];
    final manager = DownloadManager();
    final oldManagerPath = manager.path;
    addTearDown(() async {
      appdata.settings[22] = oldPath;
      manager.path = oldManagerPath;
      await appdata.flushPendingSettingsWrite();
    });

    // 目标目录使用已存在的合成临时目录；下载管理器当前路径与之相同，
    // 使 updatePath 走同目录快速返回分支，不创建目录、不写下载库。
    final targetPath = tempDir.path;
    final syntheticOldPath =
        '${tempDir.path}${Platform.pathSeparator}old-library';
    appdata.settings[22] = syntheticOldPath;
    manager.path = targetPath;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('root-page'),
                  ElevatedButton(
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) => SetDownloadFolderDialog(
                        paths: [targetPath],
                        haveManageFilesPermission: true,
                      ),
                    ),
                    child: const Text('open-download-dir-rapid'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-download-dir-rapid'));
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    await tester.enterText(fieldFinder, targetPath);
    await tester.pump();
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    final confirmFinder = find.byType(FilledButton);
    expect(confirmFinder, findsOneWidget);

    // 延时提交期间快速连点两次，第二次点击应被在途锁忽略。
    await tester.tap(confirmFinder);
    await tester.tap(confirmFinder, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 250));
    // 在模拟时钟触发下一次防抖前，用真实事件循环等待文件写入。
    await tester.runAsync(appdata.flushPendingSettingsWrite);
    await tester.pumpAndSettle();

    expect(find.byType(SetDownloadFolderDialog), findsNothing);
    expect(find.text('root-page'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(() => controller.addListener(() {}), throwsFlutterError);
    expect(
      File('$targetPath${Platform.pathSeparator}download.db').existsSync(),
      isFalse,
    );

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('下载目录弹窗延时提交前退出，不误退下层也不读已销毁控制器', (tester) async {
    final oldPath = appdata.settings[22];
    final manager = DownloadManager();
    final oldManagerPath = manager.path;
    addTearDown(() async {
      appdata.settings[22] = oldPath;
      manager.path = oldManagerPath;
      await appdata.flushPendingSettingsWrite();
    });

    final targetPath = tempDir.path;
    final syntheticPath =
        '${tempDir.path}${Platform.pathSeparator}synthetic-downloads';
    appdata.settings[22] = syntheticPath;
    manager.path = targetPath;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('root-page'),
                  ElevatedButton(
                    onPressed: () => showDialog(
                      context: context,
                      builder: (_) => SetDownloadFolderDialog(
                        paths: [syntheticPath],
                        haveManageFilesPermission: true,
                      ),
                    ),
                    child: const Text('open-download-dir-exit'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-download-dir-exit'));
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    await tester.enterText(fieldFinder, targetPath);
    await tester.pump();
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    final confirmFinder = find.byType(FilledButton);
    expect(confirmFinder, findsOneWidget);

    // 连点确认后在 200ms 延时内立即退出弹窗。
    await tester.tap(confirmFinder);
    await tester.tap(confirmFinder, warnIfMissed: false);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('root-page'), findsOneWidget);
    expect(find.byType(SetDownloadFolderDialog), findsNothing);
    expect(tester.takeException(), isNull);
    expect(
      () => controller.addListener(() {}),
      throwsFlutterError,
      reason: '弹窗退出后控制器应已释放，延时任务不得再访问它',
    );
    expect(appdata.settings[22], syntheticPath);
    expect(Directory(syntheticPath).existsSync(), isFalse);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
