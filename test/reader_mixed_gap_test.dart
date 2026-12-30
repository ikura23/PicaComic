import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

import 'support/slim_fixtures_reader.dart';

class _RenderedContent {
  const _RenderedContent({
    required this.kind,
    required this.rect,
    required this.imageSize,
  });

  final String kind;
  final Rect rect;
  final Size imageSize;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxTries = 150,
}) async {
  await pumpUntilCondition(
    tester,
    condition,
    maxTries: maxTries,
    stepMilliseconds: 16,
    reason: '等待混排连续阅读图片解码/原生纹理创建超时',
  );
}

void main() {
  for (final reportedWidth in [355.0, 320.0, 390.0]) {
    testWidgets(
      'MediaQuery $reportedWidth / viewport 355 连续阅读混排非整数高度：Flutter 静图/动图与原生纹理等宽紧贴无黑缝',
      (tester) async {
        final saved = List<String>.of(appdata.settings);
        final tempDir = Directory.systemTemp.createTempSync('pica_mixed_gap_');
        final nativeWideFile = File('${tempDir.path}/native_wide.gif')
          ..writeAsBytesSync(twoFrameGif());
        final nativeTallFile = File('${tempDir.path}/native_tall.gif')
          ..writeAsBytesSync(twoFrameGif());
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const handleSizes = <int, Size>{
          201: Size(1333, 1000),
          202: Size(800, 1200),
        };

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
            if (call.method != 'create') return null;
            final args = (call.arguments as Map).cast<String, dynamic>();
            final path = args['filePath'] as String? ?? '';
            if (path.endsWith('native_wide.gif')) {
              return <String, dynamic>{
                'textureId': 201,
                'width': 1333,
                'height': 1000,
                'decodeWidth': 1333,
                'decodeHeight': 1000,
              };
            }
            if (path.endsWith('native_tall.gif')) {
              return <String, dynamic>{
                'textureId': 202,
                'width': 800,
                'height': 1200,
                'decodeWidth': 800,
                'decodeHeight': 1200,
              };
            }
            return null;
          },
        );

        appdata.settings[9] = '4';
        appdata.settings[28] = '0';
        appdata.settings[43] = '0';
        appdata.settings[113] = '0';
        tester.view.devicePixelRatio = 1.0;
        // 首图垂直居中后，视口下半部也须足够展示后续四张混排图。
        tester.view.physicalSize = const Size(355, 3600);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final gallery = (await tester.runAsync(
          () async => ReaderGalleryFixture([
            // 竖图静图（Flutter 路径）
            await staticPngMemoryImage(1000, 1333),
            // 横图动图（原生纹理路径，1333x1000）
            FileImage(nativeWideFile),
            // 2:1 多帧动图（Flutter 解码路径）
            MemoryImage(twoFrameGif()),
            // 竖图动图（原生纹理路径，800x1200）
            FileImage(nativeTallFile),
            // 横图静图（Flutter 路径）
            await staticPngMemoryImage(790, 777),
          ]),
        ))!;
        final reader = ComicReadingPage(gallery, 1, 1);
        final logic = StateController.find<ComicReadingPageLogic>()
          ..urls = [
            'wide-static',
            'wide-native',
            'gif-flutter',
            'tall-native',
            'tall-static',
          ];
        addTearDown(logic.dispose);
        addTearDown(logic.disposeResources);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(size: Size(reportedWidth, 3600)),
              child: Builder(
                builder: (context) => Stack(
                  children: [
                    reader.buildComicView(logic, context, 'mixed-gap-test'),
                  ],
                ),
              ),
            ),
          ),
        );

        final rawType = find.byType(RawImage);
        final textureType = find.byType(Texture);
        await _pumpUntil(
          tester,
          () =>
              rawType.evaluate().length == 3 &&
              textureType.evaluate().length == 2,
        );
        expect(rawType, findsNWidgets(3));
        expect(textureType, findsNWidgets(2));

        final contents = <_RenderedContent>[];
        for (var i = 0; i < rawType.evaluate().length; i++) {
          final finder = rawType.at(i);
          final raw = tester.widget<RawImage>(finder);
          final decoded = raw.image;
          expect(decoded, isNotNull);
          final image = decoded!;
          final imageSize = Size(
            image.width.toDouble(),
            image.height.toDouble(),
          );
          final box = tester.getRect(finder);
          final expectedHeight = 355 * imageSize.height / imageSize.width;
          expect(
            box.height,
            closeTo(expectedHeight, 0.01),
            reason: 'Flutter 路径连续阅读必须按精确比例高度布局，不得向上取整',
          );
          expect(raw.fit, BoxFit.contain);
          expect(raw.alignment, Alignment.center);
          // 按 BoxFit.contain + center 计算实际绘制区域，而非仅看布局盒。
          final scale = math.min(
            box.width / imageSize.width,
            box.height / imageSize.height,
          );
          final paintedSize = Size(
            imageSize.width * scale,
            imageSize.height * scale,
          );
          final paintedRect = Rect.fromLTWH(
            box.left + (box.width - paintedSize.width) / 2,
            box.top + (box.height - paintedSize.height) / 2,
            paintedSize.width,
            paintedSize.height,
          );
          contents.add(
            _RenderedContent(
              kind: 'flutter',
              rect: paintedRect,
              imageSize: imageSize,
            ),
          );
        }

        for (var i = 0; i < textureType.evaluate().length; i++) {
          final finder = textureType.at(i);
          final texture = tester.widget<Texture>(finder);
          final handleSize = handleSizes[texture.textureId];
          expect(handleSize, isNotNull);
          final rect = tester.getRect(finder);
          expect(rect.width, closeTo(355, 0.01));
          expect(
            rect.height,
            closeTo(355 * handleSize!.height / handleSize.width, 0.01),
            reason: '原生纹理路径连续阅读必须按精确比例高度布局，不得向上取整',
          );
          contents.add(
            _RenderedContent(kind: 'native', rect: rect, imageSize: handleSize),
          );
        }

        contents.sort((a, b) => a.rect.top.compareTo(b.rect.top));
        expect(contents.map((e) => e.kind).toList(), [
          'flutter',
          'native',
          'flutter',
          'native',
          'flutter',
        ]);
        for (var i = 0; i < contents.length; i++) {
          final entry = contents[i];
          expect(entry.rect.left, closeTo(0, 0.01));
          expect(entry.rect.width, closeTo(355, 0.01));
          expect(
            entry.rect.width / entry.rect.height,
            closeTo(entry.imageSize.width / entry.imageSize.height, 0.001),
            reason: '完整保留图片比例，不得裁切或拉伸',
          );
          if (i > 0) {
            final gap = entry.rect.top - contents[i - 1].rect.bottom;
            expect(
              gap,
              closeTo(0, 0.01),
              reason: '第 ${i - 1} 页与第 $i 页实际绘制内容之间不得出现黑缝',
            );
          }
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
