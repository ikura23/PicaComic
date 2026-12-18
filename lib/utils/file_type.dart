import 'dart:typed_data';

import 'package:mime/mime.dart';

class FileType {
  final String ext;
  final String mime;

  const FileType(this.ext, this.mime);

  static fromExtension(String ext) {}
}

FileType detectFileType(List<int> data) {
  var mime = lookupMimeType('no-file', headerBytes: data);
  var ext = mime == null ? '' : extensionFromMime(mime);
  if(ext == 'jpe') {
    ext = 'jpg';
  }
  return FileType(".$ext", mime ?? 'application/octet-stream');
}

bool _startsWith(Uint8List data, List<int> magic) {
  if (data.length < magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (data[i] != magic[i]) return false;
  }
  return true;
}

bool _containsTail(
    Uint8List data, List<int> pattern, int tailLength) {
  if (pattern.isEmpty || data.length < pattern.length) return false;
  final start = data.length - tailLength < 0 ? 0 : data.length - tailLength;
  final lastStart = data.length - pattern.length;
  for (var i = start; i <= lastStart; i++) {
    var matched = true;
    for (var j = 0; j < pattern.length; j++) {
      if (data[i + j] != pattern[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return true;
  }
  return false;
}

/// 判断下载得到的字节是否像一张完整的图片，用于拦截被截断的响应。
///
/// 空数据、过短数据以及未被识别的二进制一律返回 `false`。
bool isLikelyCompleteImageBytes(Uint8List data, {int? fileLength}) {
  if (data.isEmpty || data.length < 12) return false;

  // JPEG: 以 FF D8 开头，结尾附近应存在 EOI(FF D9)。
  if (data[0] == 0xFF && data[1] == 0xD8) {
    return _containsTail(data, const [0xFF, 0xD9], 64);
  }

  // PNG: 8 字节签名，结尾附近应存在 IEND 块标记。
  if (_startsWith(data, const [0x89, 0x50, 0x4E, 0x47])) {
    return _containsTail(data, const [0x49, 0x45, 0x4E, 0x44], 64);
  }

  // WebP: RIFF....WEBP，按小端读取偏移 4 的 chunkSize 校验完整长度。
  if (data.length >= 12 &&
      _startsWith(data, const [0x52, 0x49, 0x46, 0x46]) &&
      data[8] == 0x57 &&
      data[9] == 0x45 &&
      data[10] == 0x42 &&
      data[11] == 0x50) {
    final chunkSize = data[4] |
        (data[5] << 8) |
        (data[6] << 16) |
        (data[7] << 24);
    return chunkSize > 0 && (fileLength ?? data.length) >= chunkSize + 8;
  }

  // GIF: GIF87a / GIF89a，末尾附近应存在 trailer(0x3B)。
  if (_startsWith(data, const [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]) ||
      _startsWith(data, const [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])) {
    return _containsTail(data, const [0x3B], 16);
  }

  // 其他已识别的合法图片类型: 校验魔数合法即可。
  if (_startsWith(data, const [0x42, 0x4D])) {
    // BMP: 'BM'
    return true;
  }
  if (_startsWith(data, const [0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20])
      || _startsWith(data, const [0xFF, 0x0A])) {
    // JXL: 容器格式或裸码流
    return true;
  }
  if (_startsWith(data, const [0x00, 0x00, 0x01, 0x00])) {
    // ICO
    return true;
  }
  if (_startsWith(data, const [0x49, 0x49, 0x2A, 0x00]) ||
      _startsWith(data, const [0x4D, 0x4D, 0x00, 0x2A])) {
    // TIFF
    return true;
  }
  if (data.length >= 12 &&
      data[4] == 0x66 &&
      data[5] == 0x74 &&
      data[6] == 0x79 &&
      data[7] == 0x70) {
    // AVIF / HEIC / HEIF: ISO BMFF 容器，偏移 4 处为 'ftyp'
    return true;
  }
  return false;
}
