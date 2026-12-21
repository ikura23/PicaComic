import 'dart:io';
import 'dart:typed_data';

import 'package:pica_comic/foundation/animated_image_accelerator.dart';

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

/// 真实合法 8 位灰度 PNG；纯色内容压缩后很小，可按需生成真实尺寸大图。
Uint8List solidPng(
  int width,
  int height, {
  int compressionLevel = 1,
}) {
  final stride = width + 1;
  final raw = Uint8List(height * stride);
  for (var y = 0; y < height; y++) {
    final rowStart = y * stride;
    raw[rowStart] = 0;
    raw.fillRange(rowStart + 1, rowStart + stride, 0x80);
  }
  final compressed = ZLibCodec(level: compressionLevel).encode(raw);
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

Future<({int width, int height, int frameCount})> decodeStaticFile(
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
