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
  int disposeCalls = 0;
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
  void dispose() {
    disposeCalls++;
    image.dispose();
  }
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

  testWidgets('144 Hz 全档 0.25~3x 五圈媒体时间与展示帧误差均不超过 5%', (tester) async {
    const hz = 144;
    const frameMs = 20;
    const framesPerLoop = 50;
    const loops = 5;
    const expectedFrames = framesPerLoop * loops;
    const mediaMs = expectedFrames * frameMs;
    const tick = Duration(microseconds: 1000000 ~/ hz);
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
      animatedPlaybackActive.value = true;
      speed.setSpeed(1);
    });
    await tester.pump();
    await tester.pump();

    for (final rate in kAnimatedSpeedOptions) {
      speed.setSpeed(rate);
      final startDecoded = codec.decoded;
      final startDisplayed = displayed;
      final wallMs = mediaMs / rate;
      final ticks = (wallMs * hz / 1000).round();
      for (var i = 0; i < ticks; i++) {
        await tester.pump(tick);
      }
      final decodedAdvance = codec.decoded - startDecoded;
      final shownAdvance = displayed - startDisplayed;
      expect(
        decodedAdvance,
        closeTo(expectedFrames, expectedFrames * 0.05),
        reason: '${rate}x 144Hz 五圈解码媒体时间应接近 $expectedFrames 帧',
      );
      // 144Hz 在 3x 下只有 240 次展示机会，展示帧上限取两者较小值；
      // 其余档位都应完整展示五圈，误差同样不超过 5%。
      final maxDisplayable = ticks < expectedFrames ? ticks : expectedFrames;
      expect(
        shownAdvance,
        closeTo(maxDisplayable, maxDisplayable * 0.05),
        reason: '${rate}x 144Hz 五圈实际展示帧数',
      );
    }
    stream.removeListener(listener);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('144 Hz 前后台切换不追赶，释放后停止解码并销毁 codec', (tester) async {
    const hz = 144;
    const tick = Duration(microseconds: 1000000 ~/ hz);
    final speed = AnimatedPlaybackSpeedController.instance;
    speed.setSpeed(1);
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
      animatedPlaybackActive.value = true;
      speed.setSpeed(1);
    });
    await tester.pump();
    await tester.pump();
    for (var i = 0; i < hz; i++) {
      await tester.pump(tick);
    }
    expect(displayed, greaterThan(40));

    // 切后台：保持监听但停止解码与帧调度。
    final beforeBackgroundDecoded = codec.decoded;
    final beforeBackgroundShown = displayed;
    animatedPlaybackActive.value = false;
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(codec.decoded, beforeBackgroundDecoded);
    expect(displayed, beforeBackgroundShown);
    expect(tester.binding.hasScheduledFrame, isFalse);

    // 回前台：首帧仅重锚时间轴，不追赶后台 30 秒。
    animatedPlaybackActive.value = true;
    await tester.pump();
    expect(displayed, beforeBackgroundShown);
    await tester.pump(const Duration(milliseconds: 20));
    expect(displayed, beforeBackgroundShown + 1);

    // 释放：最后一个监听移除后同步销毁 codec，之后不再解码也不再有帧调度。
    final beforeReleaseShown = displayed;
    stream.removeListener(listener);
    expect(codec.disposeCalls, 1);
    // cancelFrameCallbackWithId 只移除回调，不会撤销此前已请求的帧；
    // 直接验证播放框架回调已注销，再 pump 清掉已请求的帧后不再调度。
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    final afterReleaseDecoded = codec.decoded;
    await tester.pump(const Duration(seconds: 1));
    expect(codec.decoded, afterReleaseDecoded);
    expect(displayed, beforeReleaseShown);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
