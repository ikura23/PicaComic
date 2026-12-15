import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// 静态图解码宽度上限的最小值（像素）。
const int kStaticDecodeWidthMin = 720;

/// 静态图解码宽度上限的最大值（像素）。
const int kStaticDecodeWidthMax = 2400;

/// 超长图判定：原始高度超过该阈值（像素）。
const int kLongImageHeightThreshold = 4096;

/// 超长图判定：高宽比达到该阈值时视为超长条漫单图。
const double kLongImageAspectThreshold = 2.5;

/// 超长图默认单段最大高度（像素），避免突破 Android GL `maxTextureSize`。
const int kLongImageDefaultSegmentHeight = 3072;

/// 计算静态图安全解码宽度（`cacheWidth`）。
///
/// 默认按 `(logicalWidth * devicePixelRatio * scale * 1.25).round()` 计算，
/// 并钳制在 `[720, 2400]` 区间，防止 5000px+ 超大图直接吃爆 GPU 纹理与解码内存。
/// 传入非法/非有限参数时按保守默认值处理。
int computeStaticDecodeWidth({
  required double logicalWidth,
  required double devicePixelRatio,
  double scale = 1.0,
}) {
  final safeLogical = logicalWidth.isFinite && logicalWidth > 0
      ? logicalWidth
      : 360.0;
  final safeRatio =
      devicePixelRatio.isFinite && devicePixelRatio > 0 ? devicePixelRatio : 1.0;
  final safeScale = scale.isFinite && scale > 0 ? scale : 1.0;
  final raw = (safeLogical * safeRatio * safeScale * 1.25).round();
  return raw.clamp(kStaticDecodeWidthMin, kStaticDecodeWidthMax);
}

/// 超长图分段裁剪计划。
@immutable
class LongImageStripPlan {
  const LongImageStripPlan({
    required this.isLongImage,
    required this.width,
    required this.height,
    required this.segmentHeight,
    required this.segmentCount,
  });

  /// 是否需要按超长图分段处理。
  final bool isLongImage;

  /// 原图宽度（像素）。
  final int width;

  /// 原图高度（像素）。
  final int height;

  /// 单段最大高度（像素）。
  final int segmentHeight;

  /// 分段数量（非超长图恒为 1）。
  final int segmentCount;

  /// 每一段的裁剪区间（top, bottom），仅非超长图返回单段整图。
  List<({int top, int bottom})> get segments {
    if (!isLongImage || segmentCount <= 1) {
      return <({int top, int bottom})>[(top: 0, bottom: height)];
    }
    final result = <({int top, int bottom})>[];
    for (int i = 0; i < segmentCount; i++) {
      final top = i * segmentHeight;
      final bottom = math.min(height, top + segmentHeight);
      if (bottom > top) {
        result.add((top: top, bottom: bottom));
      }
    }
    return result;
  }

  @override
  bool operator ==(Object other) {
    return other is LongImageStripPlan &&
        other.isLongImage == isLongImage &&
        other.width == width &&
        other.height == height &&
        other.segmentHeight == segmentHeight &&
        other.segmentCount == segmentCount;
  }

  @override
  int get hashCode =>
      Object.hash(isLongImage, width, height, segmentHeight, segmentCount);

  @override
  String toString() =>
      'LongImageStripPlan(isLongImage: $isLongImage, width: $width, '
      'height: $height, segmentHeight: $segmentHeight, '
      'segmentCount: $segmentCount)';
}

/// 判定超长图并计算分段裁剪参数。
///
/// 判定条件：`height > 4096 && height / width >= 2.5`（同时要求 `width > 0`），
/// 命中时按 [maxSegmentHeight] 切分为多段，避免单张超大纹理突破 GPU 纹理上限
/// 导致黑块/裂图或 OOM。
LongImageStripPlan computeLongImageStripPlan({
  required int width,
  required int height,
  int maxSegmentHeight = kLongImageDefaultSegmentHeight,
}) {
  final safeWidth = width <= 0 ? 1 : width;
  final safeHeight = height <= 0 ? 1 : height;
  final safeSegment = maxSegmentHeight <= 0
      ? kLongImageDefaultSegmentHeight
      : maxSegmentHeight;
  final aspect = safeHeight / safeWidth;
  final isLong = safeHeight > kLongImageHeightThreshold &&
      aspect >= kLongImageAspectThreshold;
  final count = isLong ? (safeHeight / safeSegment).ceil() : 1;
  return LongImageStripPlan(
    isLongImage: isLong,
    width: safeWidth,
    height: safeHeight,
    segmentHeight: isLong ? safeSegment : safeHeight,
    segmentCount: count < 1 ? 1 : count,
  );
}

/// 全局低内存广播总线：系统 `didHaveMemoryPressure` 触发后通知阅读器收缩预取、
/// 清理远页请求并释放非可见驻留动图的原生纹理。
class ReaderMemoryPressureBus {
  ReaderMemoryPressureBus._();

  static final ReaderMemoryPressureBus instance = ReaderMemoryPressureBus._();

  /// 每次内存压力通知自增，供监听方比较变化。
  final ValueNotifier<int> pressureTick = ValueNotifier<int>(0);

  /// 广播一次低内存压力事件。
  void notifyMemoryPressure() {
    pressureTick.value = pressureTick.value + 1;
  }
}
