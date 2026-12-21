import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

import 'support/slim_fixtures_reader.dart';

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxTries = 150,
}) async {
  await pumpUntilCondition(
    tester,
    condition,
    maxTries: maxTries,
    stepMilliseconds: 20,
    reason: '等待图片解码/多帧切换超时',
  );
}

void main() {
  testWidgets('连续居中模式动图按真实比例 240x120 contain，换回静态图恢复新比例布局',
      (tester) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final staticImage =
        (await tester.runAsync(() => staticPngMemoryImage(160, 240)))!;
    final animatedImage = MemoryImage(twoFrameGif());

    Widget build(ImageProvider provider) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: ComicImage(
                image: provider,
                width: 240,
                fit: BoxFit.contain,
                alignment: Alignment.center,
              ),
            ),
          ),
        );

    await tester.pumpWidget(build(animatedImage));
    final rawFinder = find.descendant(
      of: find.byType(ComicImage),
      matching: find.byType(RawImage),
    );
    // 等待第二帧到达，确认被识别为多帧动图并按真实 2:1 比例布局。
    await _pumpUntil(tester, () {
      if (rawFinder.evaluate().isEmpty) return false;
      final rect = tester.getRect(rawFinder);
      return (rect.height - 120).abs() < 0.01;
    });

    var raw = tester.widget<RawImage>(rawFinder);
    var rect = tester.getRect(rawFinder);
    expect(rect.left, closeTo(0, 0.01));
    expect(rect.top, closeTo(0, 0.01));
    expect(rect.width, closeTo(240, 0.01));
    expect(rect.height, closeTo(120, 0.01));
    expect(raw.fit, BoxFit.contain);
    expect(raw.alignment, Alignment.center);

    // 换成 160x240 静态图：标志不得残留，改按新图真实比例 240x360 contain 布局。
    await tester.pumpWidget(build(staticImage));
    await _pumpUntil(tester, () {
      if (rawFinder.evaluate().isEmpty) return false;
      final current = tester.getRect(rawFinder);
      return (current.height - 360).abs() < 0.01;
    });

    raw = tester.widget<RawImage>(rawFinder);
    rect = tester.getRect(rawFinder);
    expect(rect.left, closeTo(0, 0.01));
    expect(rect.top, closeTo(0, 0.01));
    expect(rect.width, closeTo(240, 0.01));
    expect(rect.height, closeTo(360, 0.01));
    expect(raw.fit, BoxFit.contain);
    expect(raw.alignment, Alignment.center);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续居中模式模拟原生纹理：handle 真实比例铺满宽度且不复用旧静图比例',
      (tester) async {
    final saved = List<String>.of(appdata.settings);
    final tempDir = Directory.systemTemp.createTempSync('pica_native_layout_');
    final gifFile = File('${tempDir.path}/animated.gif')
      ..writeAsBytesSync(twoFrameGif());
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      messenger.setMockMethodCallHandler(
        NativeAnimatedTextureBridge.channel,
        null,
      );
      NativeAnimatedTextureBridge.resetForTest();
      appdata.settings = saved;
      ComicImage.clear();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    NativeAnimatedTextureBridge.debugOverrideSupported = true;
    messenger.setMockMethodCallHandler(
      NativeAnimatedTextureBridge.channel,
      (call) async {
        if (call.method == 'create') {
          return <String, dynamic>{
            'textureId': 73,
            'width': 80,
            'height': 160,
            'decodeWidth': 160,
            'decodeHeight': 320,
          };
        }
        return null;
      },
    );

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final staticImage =
        (await tester.runAsync(() => staticPngMemoryImage(160, 80)))!;

    Widget build(ImageProvider provider) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: ComicImage(
                image: provider,
                width: 240,
                fit: BoxFit.contain,
                alignment: Alignment.center,
              ),
            ),
          ),
        );

    // 先加载 2:1 静图，形成 240x120 的旧静图比例环境。
    await tester.pumpWidget(build(staticImage));
    final rawFinder = find.descendant(
      of: find.byType(ComicImage),
      matching: find.byType(RawImage),
    );
    await _pumpUntil(tester, () {
      if (rawFinder.evaluate().isEmpty) return false;
      return (tester.getRect(rawFinder).height - 120).abs() < 0.01;
    });

    // 切换到模拟原生纹理动图：handle 为 80x160（1:2），240 宽应得到 480 高。
    await tester.pumpWidget(build(FileImage(gifFile)));
    final nativeFinder = find.byType(NativeAnimatedImageWidget);
    final fittedFinder = find.descendant(
      of: nativeFinder,
      matching: find.byType(FittedBox),
    );
    await _pumpUntil(tester, () {
      if (fittedFinder.evaluate().isEmpty) return false;
      final size = tester.getSize(fittedFinder);
      return (size.width - 240).abs() < 0.01 &&
          (size.height - 480).abs() < 0.01;
    });

    final nativeRect = tester.getRect(nativeFinder);
    expect(nativeRect.width, closeTo(240, 0.01));
    expect(nativeRect.height, closeTo(480, 0.01));
    // 小尺寸 handle 也必须被拉满给定宽度，而不是被 Align 的松约束留在 80 宽。
    final fittedSize = tester.getSize(fittedFinder);
    expect(fittedSize.width, closeTo(240, 0.01));
    expect(fittedSize.height, closeTo(480, 0.01));
    expect(tester.widget<FittedBox>(fittedFinder).fit, BoxFit.contain);
    expect(find.byType(Texture), findsOneWidget);
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 73);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
