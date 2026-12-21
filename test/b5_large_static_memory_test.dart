import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/image_loader/file_image_loader.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/image_translation/translation_config.dart';
import 'package:pica_comic/foundation/image_translation/translation_types.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

import 'support/slim_fixtures_reader.dart';
import 'support/slim_fixtures_static_image.dart';

class _FakeReadingData extends Fake implements ReadingData {}

class _CountingPngProvider extends ImageProvider<_CountingPngProvider> {
  _CountingPngProvider(this.id, this.bytes);

  final String id;
  final Uint8List bytes;
  int loadCount = 0;
  final List<int> decodedWidths = <int>[];

  @override
  Future<_CountingPngProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_CountingPngProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _CountingPngProvider key,
    ImageDecoderCallback decode,
  ) {
    loadCount++;
    return OneFrameImageStreamCompleter(_decode(key, decode));
  }

  Future<ImageInfo> _decode(
    _CountingPngProvider key,
    ImageDecoderCallback decode,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await decode(buffer);
    final frame = await codec.getNextFrame();
    final image = frame.image.clone();
    decodedWidths.add(image.width);
    frame.image.dispose();
    codec.dispose();
    return ImageInfo(image: image, scale: 1.0);
  }

  @override
  bool operator ==(Object other) =>
      other is _CountingPngProvider && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxTries = 200,
}) async {
  await pumpUntilCondition(
    tester,
    condition,
    maxTries: maxTries,
    stepMilliseconds: 16,
    reason: '等待真实图片解码/预取完成超时',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    StreamImageProvider.clearResolvedFilePaths();
    ComicImage.clear();
  });

  group('真实超长/超大静图解码预算与分段', () {
    testWidgets('真实长条 PNG 经 decodeReaderFile 保持原尺寸并命中分段计划', (tester) async {
      final tempDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('pica-b5-long-'),
      ))!;
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final result = await tester.runAsync(() async {
        final file = File('${tempDir.path}/long.png');
        await file.writeAsBytes(solidPng(300, 14000), flush: true);
        return decodeStaticFile(file);
      });
      expect(result, isNotNull);
      final long = result!;
      expect(long.frameCount, 1);
      // 4.2MP 未超 16MP 上限、宽 300 未超 2400：不得降采样，画质保持原尺寸。
      expect(long.width, 300);
      expect(long.height, 14000);
      final plan = computeLongImageStripPlan(
        width: long.width,
        height: long.height,
      );
      expect(plan.isLongImage, isTrue);
      expect(plan.segmentCount, (14000 / kLongImageDefaultSegmentHeight).ceil());
      expect(plan.segments.first.top, 0);
      expect(plan.segments.last.bottom, 14000);
    });

    testWidgets('真实超大长条 PNG 解码受 16MP 上限约束且保持比例与分段', (tester) async {
      final tempDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('pica-b5-huge-'),
      ))!;
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final result = await tester.runAsync(() async {
        final file = File('${tempDir.path}/huge.png');
        await file.writeAsBytes(solidPng(1000, 18000), flush: true);
        return decodeStaticFile(file);
      });
      expect(result, isNotNull);
      final huge = result!;
      expect(huge.width, lessThanOrEqualTo(kStaticDecodeMaxWidth));
      expect(huge.width, lessThan(1000));
      expect(huge.height, lessThan(18000));
      expect(huge.width * huge.height, lessThanOrEqualTo(kStaticDecodeMaxPixels));
      expect(huge.width / huge.height, closeTo(1000 / 18000, 0.002));
      final plan = computeLongImageStripPlan(
        width: huge.width,
        height: huge.height,
      );
      expect(plan.isLongImage, isTrue);
      expect(plan.segments.last.bottom, huge.height);
    });
  });

  group('阅读器静图预取与限宽缓存键', () {
    testWidgets('连续阅读预取与实际绘制共用同一 ResizeImage 缓存键，不再重复硬解大图', (tester) async {
      final saved = List<String>.of(appdata.settings);
      addTearDown(() => appdata.settings = saved);
      appdata.settings[9] = '4';
      appdata.settings[28] = '1';
      appdata.settings[43] = '0';
      appdata.settings[113] = '0';
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(355, 2400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final png = solidPng(1200, 600);
      final providers = [
        _CountingPngProvider('p0', png),
        _CountingPngProvider('p1', png),
        _CountingPngProvider('p2', png),
      ];
      final reader = ComicReadingPage(ReaderGalleryFixture(providers), 1, 1);
      final logic = StateController.find<ComicReadingPageLogic>()
        ..urls = ['p0', 'p1', 'p2'];
      addTearDown(logic.disposeResources);
      addTearDown(logic.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Stack(
              children: [reader.buildComicView(logic, context, 'b5-prefetch')],
            ),
          ),
        ),
      );

      final rawFinder = find.byType(RawImage);
      await _pumpUntil(
        tester,
        () =>
            rawFinder.evaluate().length == 3 &&
            providers.every((p) => p.loadCount >= 1),
      );
      // 再等待所有预取/解码收尾，确认不会二次解码。
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }

      final expectedWidth = computeStaticDecodeWidth(
        logicalWidth: 355,
        devicePixelRatio: 1.0,
      );
      expect(expectedWidth, kStaticDecodeWidthMin);
      for (var i = 0; i < providers.length; i++) {
        expect(
          providers[i].loadCount,
          1,
          reason: '第 $i 页预取与绘制必须共享缓存键，只允许解码一次',
        );
        expect(providers[i].decodedWidths, [expectedWidth]);
      }
      for (var i = 0; i < 3; i++) {
        final raw = tester.widget<RawImage>(rawFinder.at(i));
        expect(raw.image, isNotNull);
        expect(raw.image!.width, expectedWidth);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('已落盘路径的 StreamImageProvider 与译文 Provider 同样受静态限宽约束', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('pica-b5-resolved-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final file = File('${tempDir.path}/cached.png')
        ..writeAsBytesSync(solidPng(16, 16));
      StreamImageProvider.recordResolvedFilePath('b5-key', file.path);

      final reader = ComicReadingPage(ReaderGalleryFixture(const []), 1, 1);
      final logic = StateController.find<ComicReadingPageLogic>();
      addTearDown(logic.disposeResources);
      addTearDown(logic.dispose);

      final streamProvider =
          StreamImageProvider(() => const Stream.empty(), 'b5-key');
      final limitedStream = reader.applyStaticDecodeWidthLimit(
        streamProvider,
        logicalWidth: 360,
        devicePixelRatio: 2.0,
      );
      expect(limitedStream, isA<ResizeImage>());
      expect((limitedStream as ResizeImage).width, 900);
      expect(limitedStream.imageProvider, same(streamProvider));

      const config = TranslationConfig(
        sourceLang: 'ja',
        targetLang: 'zh',
        mode: InpaintMode.patch,
      );
      final translated = TranslatedImageProvider(
        () => const Stream.empty(),
        'img',
        'src',
        'cid',
        'eid',
        1,
        'tr',
        'legacy',
        config,
        false,
      );
      final limitedTranslated = reader.applyStaticDecodeWidthLimit(
        translated,
        logicalWidth: 360,
        devicePixelRatio: 2.0,
      );
      expect(limitedTranslated, isA<ResizeImage>());
      expect((limitedTranslated as ResizeImage).width, 900);
      expect(translated.recordedCacheWidths, contains(900));
      // 译文完成时按记录的宽度重建的 ResizeImage 键与原绘制键完全一致，可被驱逐。
      final keyA = await ResizeImage(translated, width: 900)
          .obtainKey(ImageConfiguration.empty);
      final keyB = await ResizeImage(translated, width: 900)
          .obtainKey(ImageConfiguration.empty);
      expect(keyA, keyB);
      // 不抛异常；具体驱逐由微任务完成。
      evictTranslatedProvider(translated);
      await tester.pump();

      // 本地已解码文件保持原路径，不额外套 ResizeImage。
      final local = AcceleratedFileImage(file);
      expect(
        reader.applyStaticDecodeWidthLimit(
          local,
          logicalWidth: 360,
          devicePixelRatio: 2.0,
        ),
        same(local),
      );
      const downloaded = FileImageProvider('id', 0, 0);
      expect(
        reader.applyStaticDecodeWidthLimit(
          downloaded,
          logicalWidth: 360,
          devicePixelRatio: 2.0,
        ),
        same(downloaded),
      );
    });
  });

  group('低内存压力与缓存释放', () {
    testWidgets('内存压力清空非存活静图缓存、收紧预取标记并进入短期压力窗口', (tester) async {
      final saved = List<String>.of(appdata.settings);
      addTearDown(() => appdata.settings = saved);

      final logic = ComicReadingPageLogic(1, _FakeReadingData(), 1, () {});
      logic.urls = ['a', 'b', 'c', 'd'];
      logic.requestedLoadingItems = [true, true, true, true];
      addTearDown(() {
        logic.disposeResources();
        logic.dispose();
      });

      final png = solidPng(64, 64);
      await tester.pumpWidget(
        MaterialApp(home: Image(image: MemoryImage(png))),
      );
      final cache = PaintingBinding.instance.imageCache;
      await _pumpUntil(tester, () => cache.currentSizeBytes > 0);

      expect(logic.memoryPressureActive, isFalse);
      ReaderMemoryPressureBus.instance.notifyMemoryPressure();
      expect(logic.memoryPressureActive, isTrue);
      expect(logic.requestedLoadingItems, [true, false, false, false]);
      expect(cache.currentSizeBytes, 0, reason: '压力时释放已解码静图缓存');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
