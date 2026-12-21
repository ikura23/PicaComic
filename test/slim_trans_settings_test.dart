import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_enhance_shader.dart';
import 'package:pica_comic/foundation/image_translation/llm_translator.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/utils/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<String> originalSettings;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('slim_trans_settings_');
    try {
      App.dataPath = tempDir.path;
    } catch (_) {
      // 若已被其他流程初始化则保持原值。
    }
    originalSettings = List<String>.from(appdata.settings);
  });

  setUp(() {
    appdata.settings = List<String>.from(originalSettings);
    while (appdata.settings.length <=
        ImageEnhanceShader.vibranceSettingIndex) {
      appdata.settings.add('0');
    }
  });

  tearDownAll(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结果。
    }
  });

  LlmProvider provider({
    String name = '',
    String url = '',
    LlmProviderKind kind = LlmProviderKind.openai,
  }) {
    return LlmProvider(
      id: 'test-provider',
      name: name,
      url: url,
      key: '',
      model: '',
      kind: kind,
    );
  }

  String chineseSubtitle(LlmProvider? active, int count) {
    return activeLlmProviderSubtitle(
      active: active,
      providerCount: count,
      notConfiguredLabel: '未配置'.tl,
      publicFreeLabel: '谷歌翻译（免 Key）'.tl,
      unnamedLabel: '未命名服务商'.tl,
      countSuffix: (count) =>
          ' (${'共 @count 个'.tlParams({'count': count.toString()})})',
    );
  }

  String englishSubtitle(LlmProvider? active, int count) {
    return activeLlmProviderSubtitle(
      active: active,
      providerCount: count,
      notConfiguredLabel: 'Not configured'.tl,
      publicFreeLabel: 'Google Translate (no key)'.tl,
      unnamedLabel: 'Unnamed provider'.tl,
      countSuffix: (count) =>
          ' (${'@count configured'.tlParams({'count': count.toString()})})',
    );
  }

  group('翻译服务商副标题纯逻辑', () {
    test('未配置时不追加数量后缀', () {
      expect(chineseSubtitle(null, 1), '未配置');
      expect(chineseSubtitle(null, 5), '未配置');
      expect(englishSubtitle(null, 2), 'Not configured');
    });

    test('有名称时优先使用名称，仅多服务商时追加计数', () {
      final named = provider(
        name: '我的端点',
        url: 'https://example.invalid/v1',
        kind: LlmProviderKind.publicFree,
      );
      expect(chineseSubtitle(named, 1), '我的端点');
      expect(chineseSubtitle(named, 2), '我的端点 (共 2 个)');
      expect(englishSubtitle(named, 5), '我的端点 (5 configured)');
    });

    test('免费、URL、未命名回退顺序与边界保持不变', () {
      final freeWithUrl = provider(
        url: 'https://ignored.invalid',
        kind: LlmProviderKind.publicFree,
      );
      expect(chineseSubtitle(freeWithUrl, 1), '谷歌翻译（免 Key）');
      expect(chineseSubtitle(freeWithUrl, 2), '谷歌翻译（免 Key） (共 2 个)');

      final urlOnly = provider(url: 'https://example.invalid/v1');
      expect(chineseSubtitle(urlOnly, 1), 'https://example.invalid/v1');
      expect(chineseSubtitle(urlOnly, 5),
          'https://example.invalid/v1 (共 5 个)');

      final unnamed = provider();
      expect(chineseSubtitle(unnamed, 1), '未命名服务商');
      expect(chineseSubtitle(unnamed, 2), '未命名服务商 (共 2 个)');
    });

    test('切换语言时文案与占位符保持各自本地化结果', () {
      final free = provider(kind: LlmProviderKind.publicFree);
      expect(chineseSubtitle(free, 2), '谷歌翻译（免 Key） (共 2 个)');
      expect(englishSubtitle(free, 2),
          'Google Translate (no key) (2 configured)');
      expect(chineseSubtitle(provider(), 5), '未命名服务商 (共 5 个)');
      expect(englishSubtitle(provider(), 5),
          'Unnamed provider (5 configured)');
    });
  });

  group('图像增强共享配置', () {
    test('四个滑块的索引、上限与默认值保持一致', () {
      expect(imageEnhanceSliderSpecs.length, 4);
      expect(
        imageEnhanceSliderSpecs
            .map((e) => (
                  e.titleKey,
                  e.settingsIndex,
                  e.max,
                  e.fallback,
                ))
            .toList(),
        [
          ('锐化强度', 108, 10.0, 0.5),
          ('清晰度', 109, 1.0, 0.0),
          ('对比度', 110, 1.0, 0.0),
          ('色彩鲜艳度', 111, 1.0, 0.0),
        ],
      );
    });

    test('读取设置时保留默认值与 clamp 行为', () {
      expect(imageEnhanceSliderValue('0.5', 10.0, 0.5), 0.5);
      expect(imageEnhanceSliderValue('', 10.0, 0.5), 0.5);
      expect(imageEnhanceSliderValue(null, 10.0, 0.5), 0.5);
      expect(imageEnhanceSliderValue('not-a-number', 1.0, 0.0), 0.0);
      expect(imageEnhanceSliderValue('-2.5', 1.0, 0.0), 0.0);
      expect(imageEnhanceSliderValue('99', 10.0, 0.5), 10.0);
      expect(imageEnhanceSliderValue('0.4', 1.0, 0.0), 0.4);
    });

    test('预览 hash 只由四项增强设置组成', () {
      final settings = List<String>.filled(112, '0');
      settings[108] = '0.5';
      settings[109] = '0.2';
      settings[110] = '0.3';
      settings[111] = '0.4';
      expect(
        imageEnhancePreviewVersion(settings),
        Object.hash('0.5', '0.2', '0.3', '0.4'),
      );
      settings[109] = '0.9';
      expect(
        imageEnhancePreviewVersion(settings),
        Object.hash('0.5', '0.9', '0.3', '0.4'),
      );
      // 非增强设置的变动不改变预览版本。
      settings[107] = '1';
      settings[112 % settings.length] = 'changed';
      expect(
        imageEnhancePreviewVersion(settings),
        Object.hash('0.5', '0.9', '0.3', '0.4'),
      );
    });

    testWidgets('共用滑块拖动只改内存，结束回调负责落盘时机', (tester) async {
      appdata.settings[108] = '0.5';
      final changed = <double>[];
      final ended = <double>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ImageEnhanceSliderTile(
              title: '锐化强度',
              settingsIndex: 108,
              max: 10.0,
              fallback: 0.5,
              onChanged: changed.add,
              onChangeEnd: ended.add,
            ),
          ),
        ),
      );
      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.min, 0.0);
      expect(slider.max, 10.0);
      expect(slider.divisions, 100);
      expect(slider.value, 0.5);

      slider.onChanged!(0.8);
      expect(appdata.settings[108], '0.8');
      expect(changed, [0.8]);
      expect(ended, isEmpty);

      slider.onChangeEnd!(0.9);
      expect(appdata.settings[108], '0.9');
      expect(changed, [0.8]);
      expect(ended, [0.9]);
    });

    testWidgets('全局设置每次改动立即保存，且没有延迟落盘回调', (tester) async {
      appdata.settings[ImageEnhanceShader.enabledSettingIndex] = '1';
      appdata.settings[108] = '99';
      appdata.settings[109] = '-1';
      appdata.settings[110] = '0.4';
      appdata.settings[111] = 'invalid';

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImageEnhanceSettings(),
            ),
          ),
        ),
      );

      expect(find.byType(ImageEnhanceSliderTile), findsNWidgets(4));
      final sliders = tester
          .widgetList<Slider>(find.byType(Slider))
          .toList(growable: false);
      expect(sliders.length, 4);
      expect(sliders.map((s) => s.max).toList(), [10.0, 1.0, 1.0, 1.0]);
      expect(sliders.map((s) => s.divisions).toList(), [100, 10, 10, 10]);
      expect(sliders.map((s) => s.value).toList(), [10.0, 0.0, 0.4, 0.0]);
      expect(sliders.every((s) => s.onChanged != null), isTrue);
      expect(sliders.every((s) => s.onChangeEnd == null), isTrue);

      sliders.first.onChanged!(0.6);
      await tester.pump();
      expect(appdata.settings[108], '0.6');
      // 真实文件写入的发起与等待必须在同一个 runAsync 中完成；
      // 若先由 FakeAsync 的 debounce Timer 发起写盘，再在外部 runAsync
      // 等待，写盘续体会落在 FakeAsync 的微任务队列中而互相等待挂起。
      await tester.runAsync(() async {
        await appdata.flushPendingSettingsWrite();
      });

      final settingsFile = File('${App.dataPath}/settings');
      expect(settingsFile.existsSync(), isTrue);
      final persisted = jsonDecode(settingsFile.readAsStringSync()) as List;
      expect(persisted[108], '0.6');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
