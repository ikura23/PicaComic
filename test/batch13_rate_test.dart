// 第13批高刷新率全链路离线回归：90/120/144Hz 模式读取与切换、通道不支持/
// 异常回退、启动/前后台恢复、触控重采样生命周期与原生选档实现核查。
// 全部使用合成模式数据与 mock MethodChannel，不依赖真机、网络或应用数据。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/display_refresh.dart';
import 'package:pica_comic/main.dart' as app_main;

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

  group('刷新率模式归一化与回退', () {
    test('已知档位/别名兼容，90/120/144 等未知档位按 auto 降级', () {
      for (final raw in <String?>[null, '', '0', '1', 'auto', 'AUTO']) {
        expect(normalizeRefreshRateMode(raw), DisplayRefreshMode.auto);
      }
      for (final raw in <String>['60', '60Hz', ' 60hz ', 'lock60', 'LOCK_60']) {
        expect(normalizeRefreshRateMode(raw), DisplayRefreshMode.lock60);
      }
      for (final raw in <String>['90', '120', '144', 'invalid', '59.94']) {
        expect(normalizeRefreshRateMode(raw), DisplayRefreshMode.auto);
      }
      expect(serializeRefreshRateMode(DisplayRefreshMode.auto), 'auto');
      expect(serializeRefreshRateMode(DisplayRefreshMode.lock60), '60');
    });
  });

  group('90/120/144Hz 模式读取与切换', () {
    test('合成模式列表可读取，auto 与锁 60 下发序列稳定', () async {
      const allRates = <double>[60.0, 90.0, 120.0, 144.0];
      var currentRate = 120.0;
      installHandler((call) async {
        calls.add(call);
        if (call.method == 'getRefreshRateInfo') {
          return <String, dynamic>{
            'supported': true,
            'policy': 'auto',
            'width': 1440,
            'height': 3200,
            'refreshRate': currentRate,
            'refreshRates': allRates,
            'sameResolutionRefreshRates': allRates,
          };
        }
        return true;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      for (final hz in allRates) {
        currentRate = hz;
        final info = await controller.getRefreshRateInfo();
        expect(info, isNotNull);
        final data = info!;
        expect(data['refreshRate'], hz);
        expect(data['supported'], isTrue);
        expect(
          List<dynamic>.from(data['sameResolutionRefreshRates'] as List),
          allRates,
        );
      }

      await controller.applyMode(DisplayRefreshMode.auto);
      await controller.applyMode(DisplayRefreshMode.lock60);
      await controller.applyConfiguredMode('60Hz');
      await controller.applyConfiguredMode('auto');
      expect(setModeCalls(), ['auto', '60', '60', 'auto']);
    });

    test('连续重复配置去重，显式切换与前后台恢复重新下发', () async {
      installHandler((call) async {
        calls.add(call);
        return true;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      for (var i = 0; i < 20; i++) {
        await controller.applyConfiguredMode('auto');
      }
      expect(setModeCalls(), ['auto']);

      await controller.applyConfiguredMode('60');
      for (var i = 0; i < 20; i++) {
        await controller.applyConfiguredMode('lock60');
      }
      expect(setModeCalls(), ['auto', '60']);

      await controller.applyMode(DisplayRefreshMode.auto);
      await controller.applyMode(DisplayRefreshMode.lock60);
      await controller.applyConfiguredMode('60');
      await controller.applyConfiguredMode('60');
      expect(setModeCalls(), ['auto', '60', 'auto', '60', '60']);
    });

    test('高频启停切换压力下所有调用完成且模式合法', () async {
      installHandler((call) async {
        calls.add(call);
        if (call.method == 'setRefreshRateMode') {
          final mode = (call.arguments as Map)['mode'];
          expect(mode == 'auto' || mode == '60', isTrue);
        }
        return true;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      for (var i = 0; i < 60; i++) {
        await controller.applyMode(
          i.isEven ? DisplayRefreshMode.lock60 : DisplayRefreshMode.auto,
        );
      }
      expect(setModeCalls().length, 60);
      expect(setModeCalls().where((mode) => mode == '60').length, 30);

      calls.clear();
      await Future.wait([
        for (var i = 0; i < 32; i++)
          controller.applyMode(
            i.isEven ? DisplayRefreshMode.auto : DisplayRefreshMode.lock60,
          ),
      ]);
      expect(calls.length, 32);
      expect(
        setModeCalls().every((mode) => mode == 'auto' || mode == '60'),
        isTrue,
      );
    });
  });

  group('不支持与异常回退', () {
    test('原生返回 false 不缓存并可重试，成功后缓存去重', () async {
      var succeed = false;
      installHandler((call) async {
        calls.add(call);
        return succeed ? true : false;
      });

      final controller = DisplayRefreshController(isAndroidOverride: true);
      await controller.applyConfiguredMode('auto');
      await controller.applyConfiguredMode('auto');
      expect(setModeCalls(), ['auto', 'auto']);

      succeed = true;
      await controller.applyConfiguredMode('auto');
      await controller.applyConfiguredMode('auto');
      expect(setModeCalls(), ['auto', 'auto', 'auto']);
    });

    test('通道缺失、PlatformException 与非法返回均安全降级', () async {
      final missing = DisplayRefreshController(isAndroidOverride: true);
      await expectLater(missing.applyConfiguredMode('60'), completes);
      await expectLater(missing.applyMode(DisplayRefreshMode.auto), completes);
      expect(await missing.getRefreshRateInfo(), isNull);

      installHandler((call) async {
        calls.add(call);
        throw PlatformException(code: 'unsupported', message: '不支持高刷');
      });
      await expectLater(missing.applyConfiguredMode('60'), completes);
      expect(await missing.getRefreshRateInfo(), isNull);

      installHandler((call) async {
        calls.add(call);
        if (call.method == 'getRefreshRateInfo') return 'invalid';
        return true;
      });
      expect(await missing.getRefreshRateInfo(), isNull);
      await expectLater(missing.applyConfiguredMode('60'), completes);
      expect(setModeCalls(), ['60', '60']);
    });

    test('非 Android 平台不发起任何原生调用', () async {
      installHandler((call) async {
        calls.add(call);
        return true;
      });

      final controller = DisplayRefreshController(isAndroidOverride: false);
      await controller.applyMode(DisplayRefreshMode.lock60);
      await controller.applyConfiguredMode('auto');
      expect(await controller.getRefreshRateInfo(), isNull);
      expect(calls, isEmpty);
    });
  });

  group('高刷触控与系统生命周期', () {
    test('触控重采样仅在 resumed/inactive 开启', () {
      expect(
        app_main.shouldEnableTouchResampling(AppLifecycleState.resumed),
        isTrue,
      );
      expect(
        app_main.shouldEnableTouchResampling(AppLifecycleState.inactive),
        isTrue,
      );
      for (final state in <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        expect(app_main.shouldEnableTouchResampling(state), isFalse);
      }
    });

    test('启动开启重采样，生命周期同步开关，恢复前台重下发刷新率', () {
      final source = File(
        'lib/main.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final ensureIndex = source.indexOf(
        'WidgetsFlutterBinding.ensureInitialized()',
      );
      final resamplingIndex = source.indexOf(
        'GestureBinding.instance.resamplingEnabled = true;',
      );
      final initIndex = source.indexOf('await init();');
      expect(ensureIndex, greaterThanOrEqualTo(0));
      expect(resamplingIndex, greaterThan(ensureIndex));
      expect(initIndex, greaterThan(resamplingIndex));

      expect(
        source,
        contains(
          'GestureBinding.instance.resamplingEnabled =\n'
          '        shouldEnableTouchResampling(state);',
        ),
      );
      final lifecycleBody = RegExp(
        r'void didChangeAppLifecycleState\(AppLifecycleState state\)\s*\{([\s\S]*?)\n  \}',
      ).firstMatch(source)?.group(1);
      expect(lifecycleBody, isNotNull);
      expect(lifecycleBody, contains('_syncTouchResampling(state);'));
      expect(
        RegExp(
          r'if \(App\.isAndroid && state == AppLifecycleState\.resumed\)\s*\{[^}]*'
          r'DisplayRefreshController\.instance\.applyConfiguredMode\(rawRefresh\)',
        ).hasMatch(lifecycleBody!),
        isTrue,
      );
      expect(
        source,
        contains(
          "appdata.settings.length > 38 ? appdata.settings[38] : 'auto'",
        ),
      );
    });
  });

  group('MainActivity 高刷原生实现离线核查', () {
    late String source;

    setUpAll(() {
      source = File(
        'android/app/src/main/kotlin/com/github/pacalini/pica_comic/MainActivity.kt',
      ).readAsStringSync().replaceAll('\r\n', '\n');
    });

    test('通道与标准 API 约束，不支持的旧系统安全返回 false', () {
      expect(source, contains('DISPLAY_CHANNEL'));
      expect(source, contains('com.ikura.picacomic/display'));
      expect(source, contains('"setRefreshRateMode"'));
      expect(source, contains('"getRefreshRateInfo"'));
      expect(source, contains('Build.VERSION.SDK_INT < Build.VERSION_CODES.M'));
      expect(source, contains('display.supportedModes'));
      expect(source, contains('display.mode'));
      expect(source, contains('window.attributes'));
      expect(source, contains('preferredDisplayModeId = target.modeId'));
      expect(source, contains('preferredRefreshRate = targetRate'));
      expect(
        RegExp(
          r'catch \(error: Throwable\)[\s\S]*?Log\.w\(TAG',
        ).hasMatch(source),
        isTrue,
      );
    });

    test('同分辨率选档：auto 取最高、锁 60 优先 58~62Hz 并回退最近档', () {
      expect(
        source,
        contains('it.physicalWidth == width && it.physicalHeight == height'),
      );
      expect(source, contains('sameResolution.maxByOrNull { it.refreshRate }'));
      expect(source, contains('.filter { it.refreshRate in 58f..62f }'));
      expect(source, contains('.minByOrNull { abs(it.refreshRate - 60f) }'));
      expect(
        source,
        contains('sameResolution.minByOrNull { abs(it.refreshRate - 60f) }'),
      );
      expect(
        source,
        contains('if (!locking60 && target.refreshRate <= 60.01f)'),
      );
      final auto60Index = source.indexOf(
        'if (!locking60 && target.refreshRate <= 60.01f)',
      );
      final attrsWriteIndex = source.indexOf('val attrs = window.attributes');
      expect(auto60Index, greaterThanOrEqualTo(0));
      expect(attrsWriteIndex, greaterThan(auto60Index));
      expect(source, contains('normalizeRefreshPolicy'));
      expect(source, contains('REFRESH_POLICY_60'));
      expect(source, contains('REFRESH_POLICY_AUTO'));
    });

    test('切换强制生效、同值去重，前后台/焦点恢复重新核对', () {
      final setModeBody = RegExp(
        r'"setRefreshRateMode" -> \{([\s\S]*?)\n                    \}',
      ).firstMatch(source)?.group(1);
      expect(setModeBody, isNotNull);
      expect(setModeBody, contains('val changed = mode != refreshRatePolicy'));
      expect(setModeBody, contains('refreshRatePolicy = mode'));
      expect(setModeBody, contains('applyRefreshRatePolicy(force = changed)'));
      expect(setModeBody, contains('result.success(applied)'));

      expect(source, contains('refreshRateApplied'));
      expect(source, contains('samePreference'));
      expect(
        RegExp(
          r'if\s*\(\s*!force\s*&&[\s\S]*?samePreference[\s\S]*?'
          r'appliedDisplayModeId == target\.modeId[\s\S]*?'
          r'abs\(appliedRefreshRate - targetRate\) < 0\.01f',
        ).hasMatch(source),
        isTrue,
      );

      final onResumeBody = RegExp(
        r'override fun onResume\(\)\s*\{([\s\S]*?)\n    \}',
      ).firstMatch(source)?.group(1);
      expect(onResumeBody, contains('applyRefreshRatePolicy()'));
      final onPauseBody = RegExp(
        r'override fun onPause\(\)\s*\{([\s\S]*?)\n    \}',
      ).firstMatch(source)?.group(1);
      expect(onPauseBody, contains('refreshRateApplied = false'));
      expect(
        RegExp(
          r'onWindowFocusChanged\(hasFocus: Boolean\)\s*\{[\s\S]*?'
          r'if \(hasFocus\)\s*\{[^}]*applyRefreshRatePolicy\(\)',
        ).hasMatch(source),
        isTrue,
      );
    });

    test('信息查询与失败兜底覆盖空模式/异常场景', () {
      expect(
        source,
        contains('if (modes == null || modes.isEmpty()) return false'),
      );
      expect(source, contains('if (sameResolution.isEmpty()) return false'));
      expect(
        source,
        contains('val display = currentDisplay() ?: return false'),
      );
      expect(
        source,
        contains('val currentMode = display.mode ?: return false'),
      );
      expect(source, contains('"supported" to false'));
      expect(source, contains('sameResolutionRefreshRates'));
      expect(source, contains('Math.round(it.refreshRate * 100.0) / 100.0'));
      expect(source, contains('preferredRefreshRate'));
      expect(source, contains('preferredDisplayModeId'));
      expect(
        RegExp(
          r'catch \(error: Throwable\)\s*\{\s*Log\.w\(TAG, "collectRefreshRateInfo failed"',
        ).hasMatch(source),
        isTrue,
      );
    });
  });
}
