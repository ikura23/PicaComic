// 屏幕刷新率策略离线回归：60/90/120/144Hz 模式读取、auto/锁 60 切换、
// 重复下发抑制与前后台恢复的原生实现核查。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/display_refresh.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(displayRefreshChannelName);
  final calls = <MethodCall>[];

  void installHandler(Future<Object?> Function(MethodCall call)? handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  List<String> setModeCalls() => calls
      .where((call) => call.method == 'setRefreshRateMode')
      .map((call) => (call.arguments as Map)['mode'] as String)
      .toList();

  tearDown(() {
    installHandler(null);
    calls.clear();
  });

  group('DisplayRefreshController 刷新率切换', () {
    test('60/90/120/144Hz 模式信息可读取，auto 与锁 60 序列化正确', () async {
      const allRates = <double>[60.0, 90.0, 120.0, 144.0];
      var currentRate = 144.0;
      installHandler((call) async {
        calls.add(call);
        if (call.method == 'getRefreshRateInfo') {
          return <String, dynamic>{
            'supported': true,
            'currentRefreshRate': currentRate,
            'refreshRates': allRates,
            'sameResolutionRefreshRates': allRates,
          };
        }
        return null;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      for (final hz in allRates) {
        currentRate = hz;
        final info = await controller.getRefreshRateInfo();
        expect(info?['currentRefreshRate'], hz);
        expect(
          List<dynamic>.from(info?['sameResolutionRefreshRates'] as List),
          allRates,
        );
      }

      await controller.applyMode(DisplayRefreshMode.auto);
      await controller.applyMode(DisplayRefreshMode.lock60);
      await controller.applyConfiguredMode('60Hz');
      expect(setModeCalls(), ['auto', '60', '60']);
    });

    test('applyConfiguredMode 对连续重复配置去重，显式切换后重新下发', () async {
      installHandler((call) async {
        calls.add(call);
        return null;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      await controller.applyConfiguredMode('auto');
      await controller.applyConfiguredMode('auto');
      await controller.applyConfiguredMode('');
      expect(setModeCalls(), ['auto']);

      await controller.applyConfiguredMode('60Hz');
      await controller.applyConfiguredMode('lock60');
      await controller.applyConfiguredMode('60');
      expect(setModeCalls(), ['auto', '60']);

      // 显式设置切换会清空配置去重缓存，下一次生命周期同步重新确认一次
      await controller.applyMode(DisplayRefreshMode.lock60);
      await controller.applyConfiguredMode('60');
      await controller.applyConfiguredMode('60');
      expect(setModeCalls(), ['auto', '60', '60', '60']);
    });

    test('原生返回 false 或通道异常不缓存，后续可重试成功', () async {
      var succeed = false;
      installHandler((call) async {
        calls.add(call);
        return succeed ? null : false;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      await controller.applyConfiguredMode('auto');
      await controller.applyConfiguredMode('auto');
      expect(setModeCalls(), ['auto', 'auto']);

      succeed = true;
      await controller.applyConfiguredMode('auto');
      await controller.applyConfiguredMode('auto');
      expect(setModeCalls(), ['auto', 'auto', 'auto']);

      calls.clear();
      installHandler((call) async {
        calls.add(call);
        throw MissingPluginException('原生通道未注册');
      });
      final degraded = DisplayRefreshController(isAndroidOverride: true);
      await expectLater(degraded.applyConfiguredMode('60'), completes);
      expect(setModeCalls(), ['60']);

      installHandler((call) async {
        calls.add(call);
        return null;
      });
      await degraded.applyConfiguredMode('60');
      await degraded.applyConfiguredMode('60');
      expect(setModeCalls(), ['60', '60']);
    });

    test('非 Android 平台不发起调用且查询返回 null', () async {
      installHandler((call) async {
        calls.add(call);
        return null;
      });

      final controller = DisplayRefreshController(isAndroidOverride: false);
      await controller.applyMode(DisplayRefreshMode.auto);
      await controller.applyConfiguredMode('60');
      expect(await controller.getRefreshRateInfo(), isNull);
      expect(calls, isEmpty);
    });
  });

  group('MainActivity 高刷原生实现离线核查', () {
    late String source;

    setUpAll(() {
      source = File(
        'android/app/src/main/kotlin/com/github/pacalini/pica_comic/MainActivity.kt',
      ).readAsStringSync();
    });

    test('同分辨率下 auto 取最高、锁 60 优先 58~62Hz 档位', () {
      expect(
        source,
        contains('it.physicalWidth == width && it.physicalHeight == height'),
      );
      expect(source, contains('sameResolution.maxByOrNull { it.refreshRate }'));
      expect(source, contains('.filter { it.refreshRate in 58f..62f }'));
      expect(
        source,
        contains('.minByOrNull { abs(it.refreshRate - 60f) }'),
      );
      expect(source, contains('preferredDisplayModeId = target.modeId'));
      expect(source, contains('preferredRefreshRate = targetRate'));
    });

    test('60Hz 设备 auto 不强改窗口属性', () {
      expect(source, contains('!locking60 && target.refreshRate <= 60.01f'));
    });

    test('避免无效重复写入，并在前后台切换后重新同步', () {
      expect(
        source,
        contains('val changed = mode != refreshRatePolicy'),
      );
      expect(source, contains('applyRefreshRatePolicy(force = changed)'));
      expect(source, contains('refreshRateApplied'));
      expect(source, contains('samePreference'));
      expect(source, matches(RegExp(r'if\s*\(\s*!force\s*&&')));
      expect(
        RegExp(r'override fun onPause\(\)\s*\{[^}]*refreshRateApplied = false')
            .hasMatch(source),
        isTrue,
      );
      expect(
        RegExp(r'override fun onResume\(\)\s*\{[^}]*applyRefreshRatePolicy\(\)')
            .hasMatch(source),
        isTrue,
      );
      expect(
        RegExp(r'onWindowFocusChanged\(hasFocus: Boolean\)[\s\S]*?if \(hasFocus\)')
            .hasMatch(source),
        isTrue,
      );
    });
  });
}
