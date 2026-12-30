import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

/// 真实内存双帧 GIF（2x1，两帧各 100ms），每次返回新副本避免用例间共享可变缓冲。
Uint8List twoFrameGif() => Uint8List.fromList(const <int>[
      // Header + logical screen descriptor (2x1, global color table, 2 colors)
      0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
      0x02, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
      // Global color table: red, blue
      0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF,
      // Frame 1 (delay 100ms)
      0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
      0x2C, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01, 0x00, 0x00,
      0x02, 0x02, 0x44, 0x0A, 0x00,
      // Frame 2 (delay 100ms)
      0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
      0x2C, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01, 0x00, 0x00,
      0x02, 0x02, 0x0C, 0x0A, 0x00,
      // Trailer
      0x3B,
    ]);

Future<Uint8List> staticPngBytes(int width, int height) async {
  final image = await createTestImage(width: width, height: height);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Future<MemoryImage> staticPngMemoryImage(int width, int height) async {
  return MemoryImage(await staticPngBytes(width, height));
}

class ReaderGalleryFixture extends Fake implements ReadingData {
  ReaderGalleryFixture(this.pages);

  @override
  String get id => 'reader-gallery';

  final List<ImageProvider> pages;

  @override
  ComicType get type => ComicType.other;

  @override
  String get sourceKey => 'local-folder';

  @override
  bool get hasEp => false;

  @override
  ImageProvider createImageProvider(int ep, int page, String url) =>
      pages[page];
}

Future<void> pumpUntilCondition(
  WidgetTester tester,
  bool Function() condition, {
  required int maxTries,
  required int stepMilliseconds,
  required String reason,
}) async {
  for (var i = 0; i < maxTries && !condition(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(Duration(milliseconds: stepMilliseconds));
  }
  expect(condition(), isTrue, reason: reason);
}
