import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/reader_strip_image.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

Future<Uint8List> _staticPng(int width, int height) async {
  final image = await createTestImage(width: width, height: height);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

void _writeLe16(BytesBuilder builder, int value) {
  builder.addByte(value & 0xFF);
  builder.addByte((value >> 8) & 0xFF);
}

Uint8List _lzwSolidZeroFrame(int pixelCount) {
  final packed = <int>[];
  var bitBuffer = 0;
  var bitCount = 0;

  void writeCode(int code, int width) {
    bitBuffer |= code << bitCount;
    bitCount += width;
    while (bitCount >= 8) {
      packed.add(bitBuffer & 0xFF);
      bitBuffer >>= 8;
      bitCount -= 8;
    }
  }

  var codeSize = 3;
  var nextCode = 6;
  writeCode(4, codeSize);
  if (pixelCount > 0) {
    var prefix = 0;
    final dictionary = <int, int>{};
    for (var i = 1; i < pixelCount; i++) {
      final key = (prefix << 8);
      final found = dictionary[key];
      if (found != null) {
        prefix = found;
        continue;
      }
      writeCode(prefix, codeSize);
      if (nextCode < 4096) {
        dictionary[key] = nextCode++;
        if (nextCode > (1 << codeSize) && codeSize < 12) {
          codeSize++;
        }
      } else {
        writeCode(4, codeSize);
        dictionary.clear();
        nextCode = 6;
        codeSize = 3;
      }
      prefix = 0;
    }
    writeCode(prefix, codeSize);
  }
  if (nextCode == (1 << codeSize) && codeSize < 12) {
    codeSize++;
  }
  writeCode(5, codeSize);
  if (bitCount > 0) {
    packed.add(bitBuffer & 0xFF);
  }

  final result = <int>[2];
  for (var i = 0; i < packed.length; i += 255) {
    final end = i + 255 < packed.length ? i + 255 : packed.length;
    result.add(end - i);
    result.addAll(packed.sublist(i, end));
  }
  result.add(0);
  return Uint8List.fromList(result);
}

Uint8List _twoFrameLongGif({
  int width = 10,
  int height = 4200,
  int delayCentiseconds = 10,
}) {
  final builder = BytesBuilder();
  builder.add('GIF89a'.codeUnits);
  _writeLe16(builder, width);
  _writeLe16(builder, height);
  builder.add(const [0x80, 0x00, 0x00]);
  builder.add(const [0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF]);
  final lzw = _lzwSolidZeroFrame(width * height);
  for (var frame = 0; frame < 2; frame++) {
    builder.add(const [0x21, 0xF9, 0x04, 0x04]);
    _writeLe16(builder, delayCentiseconds);
    builder.add(const [0x00, 0x00]);
    builder.add(const [0x2C]);
    _writeLe16(builder, 0);
    _writeLe16(builder, 0);
    _writeLe16(builder, width);
    _writeLe16(builder, height);
    builder.addByte(0x00);
    builder.add(lzw);
  }
  builder.addByte(0x3B);
  return builder.toBytes();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxTries = 150,
}) async {
  for (var i = 0; i < maxTries && !condition(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue, reason: '等待图片解码/多帧切换超时');
}

Widget _readerApp(
  ImageProvider provider, {
  Color? color,
  String? semanticLabel,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: Align(
          alignment: Alignment.topCenter,
          child: ComicImage(
            image: provider,
            width: 20,
            fit: BoxFit.contain,
            alignment: Alignment.center,
            filterQuality: FilterQuality.high,
            color: color,
            semanticLabel: semanticLabel,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('真实 ComicImage 连续居中渲染长条静图接入 ReaderStripImage 且保留语义', (
    tester,
  ) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final png = (await tester.runAsync(() => _staticPng(10, 4200)))!;
    await tester.pumpWidget(
      _readerApp(MemoryImage(png), semanticLabel: '长条静图'),
    );

    final comicFinder = find.byType(ComicImage);
    final stripFinder = find.byType(ReaderStripImage);
    await _pumpUntil(tester, () => stripFinder.evaluate().isNotEmpty);

    expect(stripFinder, findsOneWidget);
    expect(
      find.descendant(of: comicFinder, matching: stripFinder),
      findsOneWidget,
    );
    expect(
      find.descendant(of: comicFinder, matching: find.byType(RawImage)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: comicFinder,
        matching: find.byType(RepaintBoundary),
      ),
      findsNothing,
    );

    final strip = tester.widget<ReaderStripImage>(stripFinder);
    expect(strip.width, closeTo(20, 0.01));
    expect(strip.height, closeTo(20 * 4200 / 10, 0.01));
    expect(strip.filterQuality, FilterQuality.high);
    final rect = tester.getRect(stripFinder);
    expect(rect.width, closeTo(20, 0.01));
    expect(rect.height, closeTo(8400, 0.01));
    expect(find.bySemanticsLabel('长条静图'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('特殊颜色属性下长条静图回退原 RawImage 绘制路径', (tester) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final png = (await tester.runAsync(() => _staticPng(10, 4200)))!;
    await tester.pumpWidget(_readerApp(MemoryImage(png), color: Colors.red));

    final comicFinder = find.byType(ComicImage);
    final rawFinder = find.descendant(
      of: comicFinder,
      matching: find.byType(RawImage),
    );
    await _pumpUntil(tester, () => rawFinder.evaluate().isNotEmpty);

    expect(find.byType(ReaderStripImage), findsNothing);
    expect(rawFinder, findsOneWidget);
    expect(tester.widget<RawImage>(rawFinder).color, Colors.red);
    expect(
      find.descendant(
        of: comicFinder,
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('长条两帧动图识别后回原逻辑且不残留 ReaderStripImage', (tester) async {
    final saved = List<String>.of(appdata.settings);
    addTearDown(() {
      appdata.settings = saved;
      ComicImage.clear();
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(240, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(_readerApp(MemoryImage(_twoFrameLongGif())));

    final comicFinder = find.byType(ComicImage);
    final rawFinder = find.descendant(
      of: comicFinder,
      matching: find.byType(RawImage),
    );
    await _pumpUntil(tester, () => rawFinder.evaluate().isNotEmpty);

    expect(find.byType(ReaderStripImage), findsNothing);
    expect(rawFinder, findsOneWidget);
    expect(tester.widget<RawImage>(rawFinder).fit, BoxFit.contain);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
