import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/foundation/reader_strip_image.dart';

class _DrawCall {
  _DrawCall(this.image, this.src, this.dst, this.filterQuality);

  final ui.Image image;
  final ui.Rect src;
  final ui.Rect dst;
  final ui.FilterQuality filterQuality;
}

class _RecordingCanvas implements ui.Canvas {
  _RecordingCanvas(this.clipBounds);

  final ui.Rect clipBounds;
  final List<_DrawCall> draws = <_DrawCall>[];

  @override
  ui.Rect getLocalClipBounds() => clipBounds;

  @override
  void drawImageRect(
    ui.Image image,
    ui.Rect src,
    ui.Rect dst,
    ui.Paint paint,
  ) {
    assert(!image.debugDisposed);
    draws.add(_DrawCall(image, src, dst, paint.filterQuality));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ui.Image> _createLongImage(WidgetTester tester) async {
  return (await tester.runAsync(
    () => createTestImage(width: 10, height: 9000, cache: false),
  ))!;
}

Future<CustomPaint> _pumpReaderStrip(
  WidgetTester tester, {
  required ui.Image image,
  double width = 100,
  double height = 9000,
  ui.FilterQuality filterQuality = ui.FilterQuality.low,
}) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: SingleChildScrollView(
        child: ReaderStripImage(
          image: image,
          width: width,
          height: height,
          filterQuality: filterQuality,
        ),
      ),
    ),
  );
  return tester.widget<CustomPaint>(find.descendant(of: find.byType(ReaderStripImage), matching: find.byType(CustomPaint)));
}

void main() {
  testWidgets('静态超长图按 plan 分段绘制，首尾完整且分段无缝衔接', (tester) async {
    final image = await _createLongImage(tester);
    addTearDown(image.dispose);
    final customPaint = await _pumpReaderStrip(tester, image: image);
    final painter = customPaint.painter;
    expect(painter, isNotNull);

    final plan = computeLongImageStripPlan(
      width: image.width,
      height: image.height,
    );
    expect(plan.isLongImage, isTrue);
    expect(plan.segmentCount, 3);

    final canvas = _RecordingCanvas(const ui.Rect.fromLTWH(0, 0, 100, 9000));
    painter!.paint(canvas, const Size(100, 9000));

    expect(canvas.draws, hasLength(plan.segmentCount));
    for (var i = 0; i < plan.segmentCount; i++) {
      final segment = plan.segments[i];
      final call = canvas.draws[i];
      expect(call.image.width, image.width);
      expect(call.image.height, image.height);
      expect(
        call.src,
        ui.Rect.fromLTRB(
          0,
          segment.top.toDouble(),
          image.width.toDouble(),
          segment.bottom.toDouble(),
        ),
      );
      expect(call.dst.left, 0);
      expect(call.dst.right, 100);
      expect(call.dst.top, closeTo(segment.top / plan.height * 9000, 1e-9));
      expect(
        call.dst.bottom,
        closeTo(segment.bottom / plan.height * 9000, 1e-9),
      );
      expect(call.filterQuality, ui.FilterQuality.low);
      if (i > 0) {
        expect(call.src.top, canvas.draws[i - 1].src.bottom);
        expect(call.dst.top, canvas.draws[i - 1].dst.bottom);
      }
    }
    expect(canvas.draws.first.src.top, 0);
    expect(canvas.draws.first.dst.top, 0);
    expect(canvas.draws.last.src.bottom, image.height.toDouble());
    expect(canvas.draws.last.dst.bottom, 9000);
  });

  testWidgets('仅绘制与 Canvas.getLocalClipBounds 相交的可见分段', (tester) async {
    final image = await _createLongImage(tester);
    addTearDown(image.dispose);
    final customPaint = await _pumpReaderStrip(
      tester,
      image: image,
      filterQuality: ui.FilterQuality.high,
    );
    final painter = customPaint.painter!;

    final middleCanvas = _RecordingCanvas(
      const ui.Rect.fromLTRB(0, 3300, 100, 3600),
    );
    painter.paint(middleCanvas, const Size(100, 9000));
    expect(middleCanvas.draws, hasLength(1));
    final middle = middleCanvas.draws.single;
    expect(middle.src.top, 3072);
    expect(middle.src.bottom, 6144);
    expect(middle.dst.top, 3072);
    expect(middle.dst.bottom, 6144);
    expect(middle.filterQuality, ui.FilterQuality.high);

    final boundaryCanvas = _RecordingCanvas(
      const ui.Rect.fromLTRB(0, 3000, 100, 3100),
    );
    painter.paint(boundaryCanvas, const Size(100, 9000));
    expect(boundaryCanvas.draws, hasLength(2));
    expect(boundaryCanvas.draws.first.dst.bottom, 3072);
    expect(boundaryCanvas.draws.last.dst.top, 3072);

    final outsideCanvas = _RecordingCanvas(
      const ui.Rect.fromLTRB(0, 9500, 100, 9600),
    );
    painter.paint(outsideCanvas, const Size(100, 9000));
    expect(outsideCanvas.draws, isEmpty);
  });

  testWidgets('克隆持有图片句柄并安全释放，不接管调用方原句柄', (tester) async {
    final image = await _createLongImage(tester);
    var callerDisposed = false;
    addTearDown(() {
      if (!callerDisposed) {
        image.dispose();
      }
    });

    await _pumpReaderStrip(tester, image: image);
    image.dispose();
    callerDisposed = true;
    expect(image.debugDisposed, isTrue);

    final canvas = _RecordingCanvas(const ui.Rect.fromLTWH(0, 0, 100, 9000));
    final painter = tester.widget<CustomPaint>(find.descendant(of: find.byType(ReaderStripImage), matching: find.byType(CustomPaint))).painter;
    painter!.paint(canvas, const Size(100, 9000));
    expect(canvas.draws, hasLength(3));

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
