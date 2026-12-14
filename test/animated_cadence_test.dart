import 'dart:ui' as ui;
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';

class _Frame implements ui.FrameInfo {
  _Frame(this.image);
  @override
  final ui.Image image;
  @override
  Duration get duration => const Duration(milliseconds: 20);
}

class _Codec implements ui.Codec {
  _Codec(this.image);
  final ui.Image image;
  int decoded = 0;
  @override
  int get frameCount => 50;
  @override
  int get repetitionCount => -1;
  @override
  Future<ui.FrameInfo> getNextFrame() async {
    decoded++;
    return _Frame(image.clone());
  }

  @override
  void dispose() => image.dispose();
}

void main() {
  testWidgets('保留监听时后台停播，恢复时不追赶离开期间的帧', (tester) async {
    final codec = _Codec(
      (await tester.runAsync(() => createTestImage(width: 32, height: 32)))!,
    );
    final stream = AcceleratedMultiFrameImageStreamCompleter(
      codec: Future.value(codec),
      scale: 1,
    );
    var shown = 0;
    final listener = ImageStreamListener((image, _) {
      shown++;
      image.dispose();
    });
    stream.addListener(listener);
    addTearDown(() {
      animatedPlaybackActive.value = true;
    });
    await tester.pump();
    await tester.pump();
    final before = codec.decoded;
    animatedPlaybackActive.value = false;
    await tester.pump(const Duration(seconds: 20));
    expect(codec.decoded, before);
    expect(tester.binding.hasScheduledFrame, isFalse);
    animatedPlaybackActive.value = true;
    await tester.pump(const Duration(seconds: 20));
    expect(shown, 1);
    await tester.pump(const Duration(milliseconds: 20));
    expect(shown, 2);
    stream.removeListener(listener);
    expect(tester.binding.transientCallbackCount, 0);
  });
  for (final hz in [60, 90, 120]) {
    testWidgets('$hz Hz 大帧单缓冲，50 FPS 全档倍速', (tester) async {
      final speed = AnimatedPlaybackSpeedController.instance;
      final codec = _Codec(
        (await tester.runAsync(
          () => createTestImage(width: 2048, height: 1024),
        ))!,
      );
      final stream = AcceleratedMultiFrameImageStreamCompleter(
        codec: Future.value(codec),
        scale: 1,
      );
      var displayed = 0;
      final listener = ImageStreamListener((frame, _) {
        displayed++;
        frame.dispose();
      });
      stream.addListener(listener);
      addTearDown(() {
        speed.setSpeed(1);
      });
      await tester.pump();
      await tester.pump();
      for (final rate in kAnimatedSpeedOptions) {
        speed.setSpeed(rate);
        final start = codec.decoded;
        final shown = displayed;
        for (var i = 0; i < hz * 2; i++) {
          await tester.pump(Duration(microseconds: (1000000 / hz).round()));
        }
        final advanced = codec.decoded - start;
        expect(advanced, closeTo(rate * 100, rate * 5), reason: '$rate×');
        expect(
          displayed - shown,
          greaterThanOrEqualTo((rate * 100).clamp(0, hz * 2) - 2),
        );
      }
      stream.removeListener(listener);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  }
}
