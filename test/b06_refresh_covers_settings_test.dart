// B06：高刷策略、纯封面 ComicTile、具名设置与阅读器三层回退、废文件清理的离线单测。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show ReaderSettingKeys, appdata;
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/display_refresh.dart';

/// 最小 ComicTile 子类：封面为带 Key 的纯 SizedBox，不含任何叠加层。
class _PureCoverComicTile extends ComicTile {
  const _PureCoverComicTile({super.key, this.comicID});

  @override
  final String? comicID;

  @override
  Widget get image =>
      const SizedBox(key: Key('pure-cover'), width: 60, height: 80);

  @override
  String get title => '纯封面标题';

  @override
  String get subTitle => '测试作者';

  @override
  String get description => '测试简介';

  @override
  void onTap_() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<String> originalSettings;

  setUpAll(() {
    // 用临时目录初始化 App.dataPath，避免读写真实应用数据目录。
    tempDir = Directory.systemTemp.createTempSync('b06_refresh_covers_');
    try {
      App.dataPath = tempDir.path;
    } catch (_) {
      // 若已被其他流程初始化则保持原值。
    }
    originalSettings = List<String>.from(appdata.settings);
  });

  tearDown(() {
    // 还原全局设置，避免用例间互相污染。
    appdata.settings = List<String>.from(originalSettings);
  });

  tearDownAll(() async {
    // 等待未 await 的设置落盘写入结束后再清理临时目录。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结果。
    }
  });

  group('通用高刷策略', () {
    const channel = MethodChannel(displayRefreshChannelName);
    final calls = <MethodCall>[];

    void installHandler(Future<Object?> Function(MethodCall call)? handler) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, handler);
    }

    tearDown(() {
      installHandler(null);
      calls.clear();
    });

    test('normalizeRefreshRateMode 与 serializeRefreshRateMode 映射正确', () {
      expect(normalizeRefreshRateMode(''), DisplayRefreshMode.auto);
      expect(normalizeRefreshRateMode(null), DisplayRefreshMode.auto);
      expect(normalizeRefreshRateMode('0'), DisplayRefreshMode.auto);
      expect(normalizeRefreshRateMode('1'), DisplayRefreshMode.auto);
      expect(normalizeRefreshRateMode('auto'), DisplayRefreshMode.auto);
      expect(normalizeRefreshRateMode('60'), DisplayRefreshMode.lock60);
      expect(normalizeRefreshRateMode(' 60Hz '), DisplayRefreshMode.lock60);
      expect(normalizeRefreshRateMode('lock60'), DisplayRefreshMode.lock60);
      // 非法值与未知档位统一按 auto 降级
      expect(normalizeRefreshRateMode('invalid'), DisplayRefreshMode.auto);
      expect(normalizeRefreshRateMode('120'), DisplayRefreshMode.auto);
      expect(serializeRefreshRateMode(DisplayRefreshMode.auto), 'auto');
      expect(serializeRefreshRateMode(DisplayRefreshMode.lock60), '60');
    });

    test('DisplayRefreshController 下发 auto/60 参数且通道缺失时优雅降级', () async {
      installHandler((call) async {
        calls.add(call);
        if (call.method == 'getRefreshRateInfo') {
          return <String, dynamic>{'currentRefreshRate': 120.0};
        }
        return null;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      await controller.applyMode(DisplayRefreshMode.auto);
      await controller.applyMode(DisplayRefreshMode.lock60);
      await controller.applyConfiguredMode('60');
      await controller.applyConfiguredMode('auto');
      expect(calls.map((c) => c.method).toList(), [
        'setRefreshRateMode',
        'setRefreshRateMode',
        'setRefreshRateMode',
        'setRefreshRateMode',
      ]);
      expect(calls.map((c) => (c.arguments as Map)['mode']).toList(),
          ['auto', '60', '60', 'auto']);
      expect((await controller.getRefreshRateInfo())?['currentRefreshRate'],
          120.0);

      // 非 Android 平台不发起原生调用
      calls.clear();
      final nonAndroid = DisplayRefreshController(isAndroidOverride: false);
      await nonAndroid.applyMode(DisplayRefreshMode.lock60);
      expect(calls, isEmpty);

      // 移除通道处理器后调用会抛出 MissingPluginException，应静默降级不崩溃
      installHandler(null);
      final degraded = DisplayRefreshController(isAndroidOverride: true);
      await expectLater(degraded.applyMode(DisplayRefreshMode.auto), completes);
      await expectLater(degraded.applyConfiguredMode('60'), completes);
      expect(await degraded.getRefreshRateInfo(), isNull);
      // 显式抛 MissingPluginException 的处理器同样不向外抛出
      installHandler((call) async => throw MissingPluginException('无原生实现'));
      await expectLater(degraded.applyMode(DisplayRefreshMode.lock60),
          completes);
      expect(await degraded.getRefreshRateInfo(), isNull);
    });
  });

  group('纯封面 ComicTile', () {
    Future<void> pumpTile(WidgetTester tester, String displayType) async {
      appdata.settings[44] = displayType;
      appdata.settings[72] = '1'; // 开启收藏标记
      appdata.settings[73] = '1'; // 开启历史标记
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 180,
              child: const _PureCoverComicTile(
                key: Key('tile-root'),
                comicID: 'b06-comic',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    void expectPureCover(WidgetTester tester) {
      final cover = find.byKey(const Key('pure-cover'));
      final title = find.text('纯封面标题');
      expect(cover, findsOneWidget);
      expect(title, findsOneWidget);
      // 封面内无收藏图标与叠加 Stack 遮罩，整个条目也不含任何 Stack 叠加层
      expect(
        find.descendant(
            of: cover, matching: find.byIcon(Icons.bookmark_rounded)),
        findsNothing,
      );
      expect(
        find.descendant(of: cover, matching: find.byType(Stack)),
        findsNothing,
      );
      expect(
        find.descendant(
            of: find.byKey(const Key('tile-root')),
            matching: find.byType(Stack)),
        findsNothing,
      );
      expect(find.byIcon(Icons.bookmark_rounded), findsNothing);
      // 标题渲染在封面之外
      expect(find.ancestor(of: title, matching: cover), findsNothing);
    }

    testWidgets('详细模式（settings[44] = 0）封面无叠加层且标题在封面外',
        (tester) async {
      await pumpTile(tester, '0');
      expectPureCover(tester);
    });

    testWidgets('简略模式（settings[44] = 1）封面无叠加层且标题在封面外',
        (tester) async {
      await pumpTile(tester, '1');
      expectPureCover(tester);
    });
  });

  group('具名强类型设置与阅读器三层回退', () {
    test('appSettings 具名读写与 settings[index] 保持一致', () {
      appdata.appSettings.refreshRateMode = '60';
      expect(appdata.settings[38], '60');
      expect(appdata.appSettings.refreshRateMode, '60');

      appdata.appSettings.liquidGlassEnabled = true;
      expect(appdata.settings[103], '1');
      appdata.appSettings.liquidGlassEnabled = false;
      expect(appdata.settings[103], '0');

      appdata.appSettings.downloadPath = r'D:\downloads';
      expect(appdata.settings[22], r'D:\downloads');

      appdata.appSettings.proxy = 'http://127.0.0.1:7890';
      expect(appdata.settings[8], 'http://127.0.0.1:7890');

      appdata.appSettings.downloadSort = '21';
      expect(appdata.settings[26], '21');
      expect(appdata.appSettings.downloadSort, '21');
      // 非法排序号归零，仅保留升序位
      appdata.appSettings.downloadSort = '91';
      expect(appdata.settings[26], '01');
    });

    test('getEffectiveReaderSetting 按单本 → 漫画源 → 全局回退，且单本写入不污染全局',
        () async {
      const comicId = 'b06-comic-1';
      const otherComicId = 'b06-comic-2';
      const sourceKey = 'b06-source';
      const otherSourceKey = 'b06-source-other';
      const index = ReaderSettingKeys.readingMethod;
      appdata.settings[index] = '4';

      // 无单本 / 源覆盖时回退全局
      expect(appdata.getEffectiveReaderSetting(comicId, sourceKey, index), '4');

      // 写入漫画源级覆盖后，未开启单本设置的漫画命中源级
      appdata.setEffectiveReaderSetting(
          sourceKey: sourceKey, index: index, value: '3');
      expect(appdata.getEffectiveReaderSetting(comicId, sourceKey, index), '3');
      expect(appdata.settings[index], '4');

      // 写入单本覆盖后，单本优先于漫画源，且全局 settings[9] 不被污染
      appdata.setEffectiveReaderSetting(
          comicId: comicId, sourceKey: sourceKey, index: index, value: '2');
      expect(appdata.getEffectiveReaderSetting(comicId, sourceKey, index), '2');
      expect(appdata.getEffectiveReaderSetting(otherComicId, sourceKey, index),
          '3');
      expect(appdata.getEffectiveReaderSetting(comicId, otherSourceKey, index),
          '4');
      expect(appdata.settings[index], '4');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  });

  group('废文件清理', () {
    test('settings_search.dart.bak 不存在', () {
      expect(
        File('lib/pages/settings/settings_search.dart.bak').existsSync(),
        isFalse,
      );
    });
  });
}
