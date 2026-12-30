import 'package:pica_comic/components/scrollable_list/src/item_positions_listener.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/request/config/api_endpoints.dart';
import 'package:pica_comic/utils/version.dart';

class _Gallery extends Fake implements ReadingData {
  _Gallery(this.pages);
  final List<ImageProvider> pages;

  @override
  ComicType get type => ComicType.other;
  @override
  String get id => 'test';
  @override
  String get sourceKey => 'local-folder';
  @override
  bool get hasEp => false;
  @override
  ImageProvider createImageProvider(int ep, int page, String url) =>
      pages[page];
}

Future<MemoryImage> _page(int width, int height) async {
  final image = await createTestImage(width: width, height: height);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return MemoryImage(bytes!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

void main() {
  test('应用内更新使用打包版本，不重复提示 5.2，后续版本仍可更新', () {
    final line = File(
      'pubspec.yaml',
    ).readAsLinesSync().singleWhere((line) => line.startsWith('version:'));
    final published = line.split(':').last.trim().split('+').first;
    expect(appVersion, published);
    expect(ApiEndpoints.version, published);
    expect(needUpdate(appVersion, 'v$published'), isFalse);
    expect(needUpdate('5.2', 'v5.2.0'), isFalse);
    expect(needUpdate('5.2.0+50000', 'V5.2.0'), isFalse);
    expect(needUpdate('5.2.0-test.26121706', 'v5.2.0'), isFalse);
    expect(needUpdate('5.2.0', 'v5.2.1'), isTrue);
    expect(needUpdate('5.2.0', 'v5.1.3'), isFalse);
  });

  test('默认黑色背景，手动关闭后跟随主题', () {
    final old = appdata.settings[81];
    addTearDown(() => appdata.settings[81] = old);
    expect(appdata.appSettings.useDarkBackground, isTrue);
    appdata.appSettings.useDarkBackground = false;
    expect(appdata.appSettings.useDarkBackground, isFalse);
  });

  test('中间页用于页码与偏移，短图按实高居中，逆翻长图从底部接续', () {
    const pages = [
      ItemPosition(index: 2, itemLeadingEdge: .54, itemTrailingEdge: 2),
      ItemPosition(index: 0, itemLeadingEdge: -.3, itemTrailingEdge: .46),
      ItemPosition(index: 1, itemLeadingEdge: .46, itemTrailingEdge: .54),
    ];
    expect(focusedReaderPage(pages, 3)?.index, 1);
    expect(readerPageAnchor(.08, 0), .46);
    expect(readerPageAnchor(.08, 1), 0);
    expect(readerPageAnchor(.08, 2), .92);
    expect(readerPageAnchor(3, 0), 0);
    expect(readerPageAnchor(3, 0, backward: true), -2);
  });

  testWidgets('默认连续模式单张横图上下等距', (tester) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    appdata.settings[9] = '4';
    appdata.settings[28] = '0';
    appdata.settings[43] = '0';
    appdata.settings[113] = '0';
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final data = (await tester.runAsync(
      () async => _Gallery([
        await _page(160, 80),
      ]),
    ))!;
    final reader = ComicReadingPage(data, 1, 1);
    final logic = StateController.find<ComicReadingPageLogic>()
      ..urls = ['wide'];
    addTearDown(logic.dispose);
    addTearDown(logic.disposeResources);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) =>
              Stack(children: [reader.buildComicView(logic, context, 'test')]),
        ),
      ),
    );
    final images = find.descendant(
      of: find.byType(ComicImage),
      matching: find.byType(RawImage),
    );
    for (int n = 0; n < 100 && images.evaluate().isEmpty; n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(images, findsOneWidget);
    expect(tester.getCenter(images).dy, closeTo(600, .01));
    expect(tester.getSize(images), const Size(240, 120));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('跳页到两张长图之间的短图时居中，逆向回看保留长图底部', (tester) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    appdata.settings[9] = '4';
    appdata.settings[28] = '0';
    appdata.settings[43] = '0';
    appdata.settings[113] = '0';
    appdata.settings[115] = '0';
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final data = (await tester.runAsync(
      () async => _Gallery([
        await _page(80, 240),
        await _page(160, 40),
        await _page(80, 248),
      ]),
    ))!;
    final reader = ComicReadingPage(data, 1, 1);
    final logic = StateController.find<ComicReadingPageLogic>()
      ..urls = ['tall', 'short', 'last'];
    addTearDown(logic.dispose);
    addTearDown(logic.disposeResources);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) =>
              Stack(children: [reader.buildComicView(logic, context, 'test')]),
        ),
      ),
    );
    final images = find.descendant(
      of: find.byType(ComicImage),
      matching: find.byType(RawImage),
    );
    logic.jumpToPage(2);
    for (int n = 0; n < 100 && images.evaluate().length < 3; n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(images, findsNWidgets(3));
    await tester.pumpAndSettle();
    final short = find.byWidgetPredicate((w) => w is RawImage && w.image?.width == 160);
    expect(tester.getCenter(short).dy, closeTo(200, .01));
    expect(logic.index, 2);
    expect(logic.scrollAlignment, closeTo(.425, .001));
    logic.jumpToLastPage();
    await tester.pumpAndSettle();
    final previous = logic.itemScrollListener.itemPositions.value.firstWhere(
      (page) => page.index == 0,
    );
    expect(previous.itemTrailingEdge, closeTo(1, .001));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续居中阅读保持横图、竖图、方图等宽、完整和紧密排列', (tester) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    appdata.settings[9] = '4';
    appdata.settings[28] = '0';
    appdata.settings[43] = '0';
    appdata.settings[113] = '0';
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 2400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final data = (await tester.runAsync(
      () async => _Gallery([
        await _page(160, 80),
        await _page(80, 240),
        await _page(48, 48),
      ]),
    ))!;
    final reader = ComicReadingPage(data, 1, 1);
    final logic = StateController.find<ComicReadingPageLogic>()
      ..urls = ['wide', 'tall', 'square'];
    addTearDown(logic.dispose);
    addTearDown(logic.disposeResources);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) =>
              Stack(children: [reader.buildComicView(logic, context, 'test')]),
        ),
      ),
    );
    final images = find.descendant(
      of: find.byType(ComicImage),
      matching: find.byType(RawImage),
    );
    for (int n = 0; n < 100 && images.evaluate().length < 3; n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(images, findsNWidgets(3));
    expect(tester.getCenter(images.first).dy, closeTo(1200, .01));
    const heights = [120.0, 720.0, 240.0];
    double? bottom;
    for (var i = 0; i < heights.length; i++) {
      final page = images.at(i);
      final rect = tester.getRect(page);
      expect(rect.left, closeTo(0, 0.01));
      expect(rect.width, closeTo(240, 0.01));
      expect(rect.height, closeTo(heights[i], 0.01));
      if (bottom != null) expect(rect.top, closeTo(bottom, 0.01));
      final raw = tester.widget<RawImage>(page);
      expect(raw.fit, BoxFit.contain);
      bottom = rect.bottom;
    }
    logic.jumpToPage(3);
    await tester.pumpAndSettle();
    expect(tester.getCenter(images.last).dy, closeTo(1200, .01));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
