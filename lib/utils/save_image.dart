import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_image_gallery_saver/flutter_image_gallery_saver.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/utils/file_type.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:share_plus/share_plus.dart';

import '../foundation/app.dart';

/// 纵向拼接长图时的防 OOM 安全尺寸上限。
const int kMaxStitchOutputWidth = 1440;
const int kMaxStitchOutputHeight = 16384;

Uint8List? _transcodeToCompatibleImage(Uint8List rawBytes) {
  final decoded = img.decodeImage(rawBytes);
  if (decoded == null) return null;
  if (decoded.hasAlpha) {
    return Uint8List.fromList(img.encodePng(decoded));
  }
  return Uint8List.fromList(img.encodeJpg(decoded, quality: 95));
}

/// 将多张原始图片字节按顺序纵向拼接为一张长图（JPG 编码），内置防 OOM 宽高上限缩放。
///
/// 纯函数设计，可直接运行在 Isolate（`compute`）和单元测试中。
Uint8List? stitchImageBytesVertically(
  List<Uint8List> rawImages, {
  int maxWidth = kMaxStitchOutputWidth,
  int maxTotalHeight = kMaxStitchOutputHeight,
}) {
  if (rawImages.isEmpty) return null;
  final decodedList = <img.Image>[];
  for (final bytes in rawImages) {
    final decoded = img.decodeImage(bytes);
    if (decoded != null && decoded.width > 0 && decoded.height > 0) {
      decodedList.add(decoded);
    }
  }
  if (decodedList.isEmpty) return null;
  if (decodedList.length == 1) {
    return Uint8List.fromList(img.encodeJpg(decodedList.first, quality: 92));
  }

  int targetWidth = decodedList
      .map((e) => e.width)
      .reduce(math.max)
      .clamp(1, maxWidth);

  int calcTotalHeight(int width) {
    int total = 0;
    for (final item in decodedList) {
      total += math.max(1, (item.height * width / item.width).round());
    }
    return total;
  }

  int totalHeight = calcTotalHeight(targetWidth);
  if (totalHeight > maxTotalHeight) {
    final ratio = maxTotalHeight / totalHeight;
    targetWidth = math.max(320, (targetWidth * ratio).floor());
    totalHeight = calcTotalHeight(targetWidth);
    if (totalHeight > maxTotalHeight) {
      totalHeight = maxTotalHeight;
    }
  }

  final canvas = img.Image(
    width: targetWidth,
    height: totalHeight,
    numChannels: 3,
  );
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));

  int offsetY = 0;
  for (final item in decodedList) {
    if (offsetY >= totalHeight) break;
    final scaledHeight =
        math.max(1, (item.height * targetWidth / item.width).round());
    final resized = item.width == targetWidth && item.height == scaledHeight
        ? item
        : img.copyResize(
            item,
            width: targetWidth,
            height: scaledHeight,
            interpolation: img.Interpolation.linear,
          );
    img.compositeImage(canvas, resized, dstX: 0, dstY: offsetY);
    offsetY += scaledHeight;
  }

  return Uint8List.fromList(img.encodeJpg(canvas, quality: 92));
}

/// 两遍流式拼接磁盘图片文件：第一遍仅量取宽高即丢弃，第二遍逐张缩放写入画布即释放，大幅降低多长图拼接内存峰值。
Uint8List? _stitchFilesInIsolate(List<String> filePaths) {
  final validPaths = <String>[];
  final dims = <({int width, int height})>[];
  for (final path in filePaths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final decoded = img.decodeImage(file.readAsBytesSync());
    if (decoded != null && decoded.width > 0 && decoded.height > 0) {
      validPaths.add(path);
      dims.add((width: decoded.width, height: decoded.height));
    }
  }
  if (validPaths.isEmpty) return null;
  if (validPaths.length == 1) {
    final single = img.decodeImage(File(validPaths.first).readAsBytesSync());
    if (single == null) return null;
    return Uint8List.fromList(img.encodeJpg(single, quality: 92));
  }

  int targetWidth = dims
      .map((e) => e.width)
      .reduce(math.max)
      .clamp(1, kMaxStitchOutputWidth);

  int calcTotalHeight(int width) {
    int total = 0;
    for (final d in dims) {
      total += math.max(1, (d.height * width / d.width).round());
    }
    return total;
  }

  int totalHeight = calcTotalHeight(targetWidth);
  if (totalHeight > kMaxStitchOutputHeight) {
    final ratio = kMaxStitchOutputHeight / totalHeight;
    targetWidth = math.max(320, (targetWidth * ratio).floor());
    totalHeight = calcTotalHeight(targetWidth);
    if (totalHeight > kMaxStitchOutputHeight) {
      totalHeight = kMaxStitchOutputHeight;
    }
  }

  final canvas = img.Image(
    width: targetWidth,
    height: totalHeight,
    numChannels: 3,
  );
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));

  int offsetY = 0;
  for (int i = 0; i < validPaths.length; i++) {
    if (offsetY >= totalHeight) break;
    final item = img.decodeImage(File(validPaths[i]).readAsBytesSync());
    if (item == null || item.width <= 0 || item.height <= 0) continue;
    final scaledHeight =
        math.max(1, (item.height * targetWidth / item.width).round());
    final resized = item.width == targetWidth && item.height == scaledHeight
        ? item
        : img.copyResize(
            item,
            width: targetWidth,
            height: scaledHeight,
            interpolation: img.Interpolation.linear,
          );
    img.compositeImage(canvas, resized, dstX: 0, dstY: offsetY);
    offsetY += scaledHeight;
  }

  return Uint8List.fromList(img.encodeJpg(canvas, quality: 92));
}

/// 在后台 Isolate 中将多个图片文件纵向拼接为长图字节。
Future<Uint8List?> stitchImageFilesVertically(List<String> filePaths) {
  return compute(_stitchFilesInIsolate, filePaths);
}

/// 保存原始图片字节至相册或桌面文件（兼容 WebP / PNG / JPG / GIF，自动兜底转码）。
Future<bool> saveImageBytes(
  Uint8List data, {
  String? suggestedName,
  bool showSuccessToast = true,
}) async {
  final type = detectFileType(data);
  var fileName = suggestedName ??
      'pica_${DateTime.now().millisecondsSinceEpoch}${type.ext}';
  if (!fileName.contains('.')) {
    fileName += type.ext;
  }

  if (App.isAndroid || App.isIOS) {
    final imageSaver = ImageGallerySaver();
    File? tempFile;
    try {
      final safeExt = type.ext.isNotEmpty ? type.ext : '.jpg';
      final tempPath =
          '${App.cachePath}/save_${DateTime.now().microsecondsSinceEpoch}$safeExt';
      tempFile = File(tempPath);
      await tempFile.writeAsBytes(data, flush: true);
      // 优先通过 saveFile 按真实后缀直写 MediaStore，彻底规避 BitmapFactory 拒绝扩展 WebP 的问题
      await imageSaver.saveFile(tempFile.path);
      if (showSuccessToast) {
        showToast(message: "已保存".tl);
      }
      return true;
    } catch (firstErr, firstStack) {
      LogManager.addLog(
        LogLevel.warning,
        "Save Image",
        "Direct saveFile failed (${type.ext}), falling back to transcode: $firstErr\n$firstStack",
      );
      try {
        final transcoded = await compute(_transcodeToCompatibleImage, data);
        if (transcoded != null) {
          await imageSaver.saveImage(transcoded);
          if (showSuccessToast) {
            showToast(message: "已保存".tl);
          }
          return true;
        }
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, "Save Image", "$e\n$s");
      }
      showToast(message: "保存失败".tl);
      return false;
    } finally {
      if (tempFile != null && tempFile.existsSync()) {
        try {
          tempFile.deleteSync();
        } catch (_) {}
      }
    }
  } else if (App.isDesktop) {
    try {
      final String? path =
          (await getSaveLocation(suggestedName: fileName))?.path;
      if (path != null) {
        final mimeType = type.mime;
        final XFile xFile =
            XFile.fromData(data, mimeType: mimeType, name: fileName);
        await xFile.saveTo(path);
        if (showSuccessToast) {
          showToast(message: "已保存".tl);
        }
        return true;
      }
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Save Image", "$e\n$s");
      showToast(message: "保存失败".tl);
    }
  }
  return false;
}

/// 保存单张图片文件。
Future<bool> saveImage(File file, {bool showSuccessToast = true}) async {
  try {
    final data = await file.readAsBytes();
    return saveImageBytes(
      data,
      suggestedName: file.name,
      showSuccessToast: showSuccessToast,
    );
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "Save Image", "$e\n$s");
    showToast(message: "保存失败".tl);
    return false;
  }
}

Future<String> persistentCurrentImage(File file) async {
  final data = await file.readAsBytes();
  final type = detectFileType(data);
  final hash = md5.convert(data).toString();
  final fileName = "$hash${type.ext}";
  final newFile = File("${App.dataPath}/images/$fileName");
  if (!(await newFile.exists())) {
    newFile.createSync(recursive: true);
    newFile.writeAsBytesSync(data);
  }
  return newFile.path;
}

void shareImage(File file) {
  Share.shareXFiles([XFile(file.path)]);
}
