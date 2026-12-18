import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';

Uint8List _be32(int value) => Uint8List.fromList([
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
]);

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

void _addPngChunk(BytesBuilder out, String type, List<int> data) {
  final typeBytes = type.codeUnits;
  out
    ..add(_be32(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_be32(_crc32(<int>[...typeBytes, ...data])));
}

/// 生成真实合法的 8 位灰度 PNG，纯色内容经 zlib 压缩后体积很小。
Uint8List _solidPng(int width, int height) {
  final stride = width + 1;
  final raw = Uint8List(height * stride);
  for (var y = 0; y < height; y++) {
    final rowStart = y * stride;
    raw[rowStart] = 0;
    raw.fillRange(rowStart + 1, rowStart + stride, 0x80);
  }
  final compressed = ZLibCodec(level: 9).encode(raw);
  final ihdr = BytesBuilder()
    ..add(_be32(width))
    ..add(_be32(height))
    ..add(const <int>[8, 0, 0, 0, 0]);
  final out = BytesBuilder()
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  _addPngChunk(out, 'IHDR', ihdr.toBytes());
  _addPngChunk(out, 'IDAT', compressed);
  _addPngChunk(out, 'IEND', const <int>[]);
  return out.toBytes();
}

Future<({int width, int height, int frameCount})> _decodeStaticFile(
  File file,
) async {
  final codec = await decodeReaderFile(
    file,
    file.path,
    (buffer, {getTargetSize}) =>
        throw StateError('静态分支不应委托外部 decode'),
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      return (
        width: frame.image.width,
        height: frame.image.height,
        frameCount: codec.frameCount,
      );
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('静态文件解码预算', () {
    test('普通图保持原尺寸，绝不放大或降低画质', () {
      expect(
        computeStaticDecodeDimensions(width: 800, height: 600),
        (width: 800, height: 600, downscaled: false),
      );
      expect(
        computeStaticDecodeDimensions(width: 320, height: 200),
        (width: 320, height: 200, downscaled: false),
      );
      expect(
        computeStaticDecodeDimensions(
          width: kStaticDecodeMaxWidth,
          height: kStaticDecodeMaxPixels ~/ kStaticDecodeMaxWidth,
        ),
        (
          width: kStaticDecodeMaxWidth,
          height: kStaticDecodeMaxPixels ~/ kStaticDecodeMaxWidth,
          downscaled: false,
        ),
      );
    });

    test('超宽图按宽度上限等比缩小', () {
      expect(
        computeStaticDecodeDimensions(width: 5000, height: 1000),
        (width: kStaticDecodeMaxWidth, height: 480, downscaled: true),
      );
      final justOver = computeStaticDecodeDimensions(width: 2401, height: 1000);
      expect(justOver.downscaled, isTrue);
      expect(justOver.width, kStaticDecodeMaxWidth);
      expect(justOver.height, lessThanOrEqualTo(1000));
    });

    test('超高像素图按约 16MP 上限等比缩小', () {
      final tall = computeStaticDecodeDimensions(width: 2000, height: 12000);
      expect(tall.downscaled, isTrue);
      expect(tall.width, lessThan(2000));
      expect(tall.height, lessThan(12000));
      expect(tall.width * tall.height, lessThanOrEqualTo(kStaticDecodeMaxPixels));
      expect(tall.width / tall.height, closeTo(2000 / 12000, 0.001));

      final square = computeStaticDecodeDimensions(width: 10000, height: 10000);
      expect(square, (width: 2400, height: 2400, downscaled: true));
      expect(square.width * square.height, lessThanOrEqualTo(kStaticDecodeMaxPixels));

      final justOverPixels = computeStaticDecodeDimensions(
        width: kStaticDecodeMaxWidth,
        height: (kStaticDecodeMaxPixels ~/ kStaticDecodeMaxWidth) + 1,
      );
      expect(justOverPixels.downscaled, isTrue);
      expect(
        justOverPixels.width * justOverPixels.height,
        lessThanOrEqualTo(kStaticDecodeMaxPixels),
      );
    });

    test('像素上限与宽度上限共同生效并支持自定义边界', () {
      final custom = computeStaticDecodeDimensions(
        width: 1000,
        height: 3000,
        maxWidth: 1000,
        maxPixels: 750000,
      );
      expect(custom, (width: 500, height: 1500, downscaled: true));
      expect(custom.width * custom.height, 750000);

      final narrow = computeStaticDecodeDimensions(
        width: 1,
        height: 2000,
        maxPixels: 1000,
      );
      expect(narrow.width, 1);
      expect(narrow.width * narrow.height, lessThanOrEqualTo(1000));

      final thinWide = computeStaticDecodeDimensions(
        width: 10000,
        height: 1,
        maxWidth: 5000,
        maxPixels: 1000,
      );
      expect(thinWide.height, 1);
      expect(thinWide.width * thinWide.height, lessThanOrEqualTo(1000));
    });

    test('非法尺寸兜底为至少 1 像素且不抛异常', () {
      expect(
        computeStaticDecodeDimensions(width: 0, height: 0),
        (width: 1, height: 1, downscaled: false),
      );
      final negative = computeStaticDecodeDimensions(width: -10, height: -20);
      expect(negative.width, greaterThanOrEqualTo(1));
      expect(negative.height, greaterThanOrEqualTo(1));
      final overWidth = computeStaticDecodeDimensions(width: 3000, height: 0);
      expect(overWidth.width, kStaticDecodeMaxWidth);
      expect(overWidth.height, 1);
    });

    testWidgets('真实静态文件经 decodeReaderFile 解码并受尺寸预算约束', (tester) async {
      late Directory tempDir;
      tempDir =
          (await tester.runAsync(
            () => Directory.systemTemp.createTemp('pica-static-budget-'),
          ))!;
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final result = await tester.runAsync(() async {
        final smallFile = File('${tempDir.path}/small.png');
        final wideFile = File('${tempDir.path}/wide.png');
        await smallFile.writeAsBytes(_solidPng(320, 200), flush: true);
        await wideFile.writeAsBytes(_solidPng(3000, 1000), flush: true);
        return (
          small: await _decodeStaticFile(smallFile),
          wide: await _decodeStaticFile(wideFile),
        );
      });

      expect(result, isNotNull);
      final small = result!.small;
      expect(small.frameCount, 1);
      expect(small.width, 320);
      expect(small.height, 200);

      final wide = result.wide;
      expect(wide.frameCount, 1);
      expect(wide.width, kStaticDecodeMaxWidth);
      expect(wide.height, 800);
    });
  });
}
