// B06：ComicTile 纯封面与全平台零振动行为回归测试。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';

class _ProbeComicTile extends ComicTile {
  const _ProbeComicTile({
    super.key,
    required this.onTap,
    required this.onLongTap,
  });

  final void Function() onTap;
  final void Function() onLongTap;

  @override
  Widget get image =>
      const SizedBox(key: Key('probe-cover'), width: 60, height: 80);

  @override
  String get title => '探测标题';

  @override
  String get subTitle => '';

  @override
  String get description => '';

  @override
  void onTap_() => onTap();

  @override
  void onLongTap_() => onLongTap();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<String> originalSettings;
  late List<String> hapticCalls;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('b06_zero_vibration_');
    try {
      App.dataPath = tempDir.path;
    } catch (_) {
      // 若已被其他流程初始化则保持原值。
    }
    originalSettings = List<String>.from(appdata.settings);
  });

  setUp(() {
    hapticCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method.startsWith('HapticFeedback')) {
            hapticCalls.add(call.method);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    debugDefaultTargetPlatformOverride = null;
    appdata.settings = List<String>.from(originalSettings);
  });

  tearDownAll(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结果。
    }
  });

  Future<void> pumpTile(
    WidgetTester tester,
    String displayType, {
    required void Function() onTap,
    required void Function() onLongTap,
  }) async {
    while (appdata.settings.length <= 73) {
      appdata.settings.add('');
    }
    appdata.settings[44] = displayType;
    appdata.settings[72] = '0';
    appdata.settings[73] = '0';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 180,
            child: _ProbeComicTile(
              key: const Key('probe-tile'),
              onTap: onTap,
              onLongTap: onLongTap,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'Android 下各显示模式点击与长按均不触发系统振动',
    (tester) async {
      expect(defaultTargetPlatform, TargetPlatform.android);

      for (final mode in ['0', '1', '2', '3']) {
        hapticCalls.clear();
        var tapCount = 0;
        var longPressCount = 0;
        await pumpTile(
          tester,
          mode,
          onTap: () => tapCount++,
          onLongTap: () => longPressCount++,
        );

        final tile = find.byKey(const Key('probe-tile'));
        await tester.tap(tile);
        await tester.pump();
        expect(tapCount, 1, reason: 'mode=$mode 点击应触发 onTap');

        await tester.longPress(tile);
        await tester.pump();
        expect(longPressCount, 1, reason: 'mode=$mode 长按应触发 onLongTap');
        expect(hapticCalls, isEmpty, reason: 'mode=$mode 不应调用 HapticFeedback');
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('纯封面：各显示模式封面内部无叠加层且标题位于封面之外', (tester) async {
    for (final mode in ['0', '1', '2', '3']) {
      await pumpTile(tester, mode, onTap: () {}, onLongTap: () {});
      final cover = find.byKey(const Key('probe-cover'));
      final title = find.text('探测标题');
      expect(cover, findsOneWidget, reason: 'mode=$mode');
      expect(title, findsOneWidget, reason: 'mode=$mode');
      expect(
        find.descendant(of: cover, matching: find.byType(Stack)),
        findsNothing,
        reason: 'mode=$mode 封面内部不应出现叠加 Stack',
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('probe-tile')),
          matching: find.byType(Stack),
        ),
        findsNothing,
        reason: 'mode=$mode 条目不应出现叠加 Stack',
      );
      expect(
        find.descendant(
          of: cover,
          matching: find.byIcon(Icons.bookmark_rounded),
        ),
        findsNothing,
        reason: 'mode=$mode 封面内不应有收藏图标',
      );
      expect(
        find.ancestor(of: title, matching: cover),
        findsNothing,
        reason: 'mode=$mode 标题不应位于封面内部',
      );
    }
  });
}
