import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'reader_memory_budget.dart';

/// 将已解码的静态超长图按 [computeLongImageStripPlan] 分段绘制。
///
/// 只绘制与 [Canvas.getLocalClipBounds] 可见区域相交的分段，不创建额外像素
/// 副本或整幅 [RepaintBoundary]；图片句柄通过 clone/dispose 独立管理。
class ReaderStripImage extends StatefulWidget {
  const ReaderStripImage({
    super.key,
    required this.image,
    required this.width,
    required this.height,
    required this.filterQuality,
  });

  /// 已解码的静态图片。
  final ui.Image image;

  /// 绘制区域的逻辑宽度。
  final double width;

  /// 绘制区域的逻辑高度。
  final double height;

  /// 传给 `drawImageRect` 的过滤质量。
  final FilterQuality filterQuality;

  @override
  State<ReaderStripImage> createState() => _ReaderStripImageState();
}

class _ReaderStripImageState extends State<ReaderStripImage> {
  late ui.Image _image;

  @override
  void initState() {
    super.initState();
    _image = widget.image.clone();
  }

  @override
  void didUpdateWidget(covariant ReaderStripImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.image, widget.image)) {
      final previous = _image;
      _image = widget.image.clone();
      previous.dispose();
    }
  }

  @override
  void dispose() {
    _image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = widget.width;
    final height = widget.height;
    if (!width.isFinite || width <= 0 || !height.isFinite || height <= 0) {
      return const SizedBox.shrink();
    }
    return CustomPaint(
      size: Size(width, height),
      painter: _ReaderStripPainter(
        image: _image,
        width: width,
        height: height,
        filterQuality: widget.filterQuality,
      ),
    );
  }
}

class _ReaderStripPainter extends CustomPainter {
  const _ReaderStripPainter({
    required this.image,
    required this.width,
    required this.height,
    required this.filterQuality,
  });

  final ui.Image image;
  final double width;
  final double height;
  final FilterQuality filterQuality;

  @override
  void paint(Canvas canvas, Size size) {
    final clipBounds = canvas.getLocalClipBounds();
    if (clipBounds.isEmpty) {
      return;
    }

    final plan = computeLongImageStripPlan(
      width: image.width,
      height: image.height,
    );
    final paint = Paint()..filterQuality = filterQuality;
    final imageWidth = image.width.toDouble();
    final planHeight = plan.height.toDouble();

    for (final segment in plan.segments) {
      final dstTop = segment.top / planHeight * height;
      final dstBottom = segment.bottom / planHeight * height;
      final dst = Rect.fromLTRB(0, dstTop, width, dstBottom);
      if (!dst.overlaps(clipBounds)) {
        continue;
      }
      final src = Rect.fromLTRB(
        0,
        segment.top.toDouble(),
        imageWidth,
        segment.bottom.toDouble(),
      );
      canvas.drawImageRect(image, src, dst, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ReaderStripPainter oldDelegate) {
    return !identical(oldDelegate.image, image) ||
        oldDelegate.width != width ||
        oldDelegate.height != height ||
        oldDelegate.filterQuality != filterQuality;
  }
}
