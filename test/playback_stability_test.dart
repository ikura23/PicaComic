import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';

// 与现有动图解码测试一致的 4x4 微型 GIF / Animated WebP。
const _miniFixtures = {
  'GIF':
      'R0lGODlhBAAEAIEAAAoAAAAAAAAAAAAAACH5BAAEAAAALAAAAAAEAAQAAAgJAAEIHEiwIICAACH5BAEIAAEALAAAAAAEAAQAgTIAAAAAAAAAAAAAAAgJAAEIHEiwIICAACH5BAEEAAEALAAAAAAEAAQAgWQAAAAAAAAAAAAAAAgJAAEIHEiwIICAACH5BAEEAAEALAAAAAAEAAQAgZYAAAAAAAAAAAAAAAgJAAEIHEiwIICAACH5BAEEAAEALAAAAAAEAAQAgcgAAAAAAAAAAAAAAAgJAAEIHEiwIICAADs=',
  'WEBP':
      'UklGRhQBAABXRUJQVlA4WAoAAAACAAAAAwAAAwAAQU5JTQYAAAAAAAAAAQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAAJWUDhMDwAAAC8DwAAABxBViP4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAAFAAAABWUDhMDwAAAC8DwAAABxCVif4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAABWUDhMDwAAAC8DwAAABxAli/4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAABWUDhMDwAAAC8DwAAABxC1jP4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAABWUDhMDwAAAC8DwAAABxBFjv4HIqL/AQA=',
};

class _StabilityFrame implements ui.FrameInfo {
  _StabilityFrame(this.image);

  @override
  final ui.Image image;

  @override
  Duration get duration => const Duration(milliseconds: 20);
}

class _StabilityCodec implements ui.Codec {
  _StabilityCodec(this.image);

  final ui.Image image;
  int decoded = 0;
  int disposeCalls = 0;

  @override
  int get frameCount => 1000000;

  @override
  int get repetitionCount => -1;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    decoded++;
    return _StabilityFrame(image.clone());
  }

  @override
  void dispose() {
    disposeCalls++;
    image.dispose();
  }
}

class _CountingCodec implements ui.Codec {
  _CountingCodec(this._inner);

  final ui.Codec _inner;
  int decoded = 0;
  int disposeCalls = 0;

  @override
  int get frameCount => _inner.frameCount;

  @override
  int get repetitionCount => _inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    decoded++;
    return _inner.getNextFrame();
  }

  @override
  void dispose() {
    disposeCalls++;
    _inner.dispose();
  }
}

Map<String, dynamic> _texturePayload(int textureId) {
  return <String, dynamic>{
    'textureId': textureId,
    'width': 100,
    'height': 200,
    'decodeWidth': 200,
    'decodeHeight': 400,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, null);
    NativeAnimatedTextureBridge.resetForTest();
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
  });

  for (final hz in [60, 90, 120, 144]) {
    testWidgets('$hz Hz 虚拟时钟多分钟长稳：解码帧数匹配且单缓冲队列无累积', (tester) async {
      final speed = AnimatedPlaybackSpeedController.instance;
      speed.setSpeed(1.0);
      animatedPlaybackActive.value = true;
      final codec = _StabilityCodec(
        (await tester.runAsync(() => createTestImage(width: 32, height: 32)))!,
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
        speed.setSpeed(1.0);
      });
      await tester.pump();
      await tester.pump();

      final tick = Duration(microseconds: (1000000 / hz).round());
      final startDecoded = codec.decoded;
      final startDisplayed = displayed;
      const virtualSeconds = 120;
      final totalTicks = hz * virtualSeconds;
      for (var i = 0; i < totalTicks; i++) {
        await tester.pump(tick);
        if (i % hz == hz - 1) {
          expect(
            codec.decoded - displayed,
            lessThanOrEqualTo(4),
            reason: '$hz Hz 第 ${i ~/ hz + 1} 秒解码队列不应累积',
          );
          expect(tester.binding.transientCallbackCount, lessThanOrEqualTo(1));
        }
      }
      const expectedFrames = virtualSeconds * 1000 ~/ 20;
      expect(
        codec.decoded - startDecoded,
        closeTo(expectedFrames, expectedFrames * 0.05),
        reason: '$hz Hz 两分钟解码帧数应匹配媒体时间',
      );
      expect(
        displayed - startDisplayed,
        closeTo(expectedFrames, expectedFrames * 0.05),
        reason: '$hz Hz 两分钟展示帧数应匹配媒体时间',
      );

      stream.removeListener(listener);
      expect(codec.disposeCalls, 1);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      final releasedDecoded = codec.decoded;
      final releasedDisplayed = displayed;
      await tester.pump(const Duration(seconds: 10));
      expect(codec.decoded, releasedDecoded);
      expect(displayed, releasedDisplayed);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  }

  test('媒体时钟 60/90/120/144 Hz 多分钟与大量变速循环无漂移、滞后有界', () {
    const frameMs = 20;
    const virtualSeconds = 180;
    var totalSpeedChanges = 0;
    for (final hz in [60, 90, 120, 144]) {
      final clock = AnimatedPlaybackClock();
      var now = Duration.zero;
      clock.tick(now);
      var consumedFrames = 0;
      var expectedMediaMs = 0.0;
      final changeEvery = hz ~/ 2;
      final totalTicks = hz * virtualSeconds;
      for (var i = 0; i < totalTicks; i++) {
        if (i % changeEvery == 0) {
          final rate =
              kAnimatedSpeedOptions[(i ~/ changeEvery) %
                  kAnimatedSpeedOptions.length];
          clock.speed = rate;
          totalSpeedChanges++;
        }
        final previous = now;
        now += Duration(microseconds: (1000000 / hz).round());
        final deltaMs = (now - previous).inMicroseconds / 1000.0;
        clock.tick(now);
        expectedMediaMs += deltaMs * clock.speed;
        while (clock.consume(frameMs)) {
          consumedFrames++;
        }
        expect(clock.accumulatedMs, greaterThanOrEqualTo(0));
        expect(clock.accumulatedMs, lessThan(frameMs + 1e-6));
      }
      final totalMediaMs = consumedFrames * frameMs + clock.accumulatedMs;
      expect(
        totalMediaMs,
        closeTo(expectedMediaMs, 1.0),
        reason: '$hz Hz 三分钟变速媒体时间不应漂移',
      );
      expect(
        consumedFrames,
        closeTo(expectedMediaMs / frameMs, 2),
        reason: '$hz Hz 三分钟消费帧数',
      );
      clock.resetClockAnchor();
      final beforeGap = clock.accumulatedMs;
      final gapEnd = now + const Duration(minutes: 30);
      clock.tick(gapEnd);
      expect(clock.accumulatedMs, beforeGap);
      clock.tick(gapEnd + const Duration(milliseconds: 20));
      expect(clock.accumulatedMs, closeTo(beforeGap + 20 * clock.speed, 0.001));
    }
    expect(totalSpeedChanges, greaterThan(1000));
  });

  testWidgets('重复进出后台 200 轮：后台零解码、恢复不追赶、帧回调不累积', (tester) async {
    final speed = AnimatedPlaybackSpeedController.instance;
    speed.setSpeed(1.0);
    animatedPlaybackActive.value = true;
    final codec = _StabilityCodec(
      (await tester.runAsync(() => createTestImage(width: 32, height: 32)))!,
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
      speed.setSpeed(1.0);
    });
    await tester.pump();
    await tester.pump();

    for (var round = 0; round < 200; round++) {
      final backgroundDecoded = codec.decoded;
      final backgroundDisplayed = displayed;
      animatedPlaybackActive.value = false;
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(codec.decoded, backgroundDecoded, reason: '第 $round 轮后台不得解码');
      expect(displayed, backgroundDisplayed, reason: '第 $round 轮后台不得展示新帧');
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.binding.transientCallbackCount, 0);

      animatedPlaybackActive.value = true;
      await tester.pump();
      expect(displayed, backgroundDisplayed, reason: '第 $round 轮恢复首帧仅重锚时间轴');
      await tester.pump(const Duration(milliseconds: 20));
      expect(displayed, backgroundDisplayed + 1, reason: '第 $round 轮恢复后按帧时长继续');
      expect(tester.binding.transientCallbackCount, lessThanOrEqualTo(1));
    }

    stream.removeListener(listener);
    expect(codec.disposeCalls, 1);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    final releasedDecoded = codec.decoded;
    final releasedDisplayed = displayed;
    await tester.pump(const Duration(seconds: 30));
    expect(codec.decoded, releasedDecoded);
    expect(displayed, releasedDisplayed);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('切换监听者 150 轮：帧回调不累积、释放后销毁 codec 且不再解码', (tester) async {
    final speed = AnimatedPlaybackSpeedController.instance;
    speed.setSpeed(1.0);
    animatedPlaybackActive.value = true;
    final codec = _StabilityCodec(
      (await tester.runAsync(() => createTestImage(width: 32, height: 32)))!,
    );
    final stream = AcceleratedMultiFrameImageStreamCompleter(
      codec: Future.value(codec),
      scale: 1,
    );
    var displayed = 0;
    ImageStreamListener makeListener(List<int> received) {
      return ImageStreamListener((frame, _) {
        received[0]++;
        displayed++;
        frame.dispose();
      });
    }

    final firstReceived = <int>[0];
    var current = makeListener(firstReceived);
    stream.addListener(current);
    addTearDown(() {
      animatedPlaybackActive.value = true;
      speed.setSpeed(1.0);
    });
    await tester.pump();
    await tester.pump();
    expect(firstReceived[0], greaterThan(0));

    for (var round = 0; round < 150; round++) {
      final received = <int>[0];
      final next = makeListener(received);
      stream.addListener(next);
      stream.removeListener(current);
      current = next;
      await tester.pump(const Duration(milliseconds: 20));
      expect(
        received[0],
        greaterThanOrEqualTo(1),
        reason: '第 $round 轮新监听者应继续收帧',
      );
      expect(codec.disposeCalls, 0, reason: '第 $round 轮仍有监听者，不应销毁 codec');
      expect(tester.binding.transientCallbackCount, lessThanOrEqualTo(1));
    }

    stream.removeListener(current);
    expect(codec.disposeCalls, 1);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    final releasedDecoded = codec.decoded;
    final releasedDisplayed = displayed;
    await tester.pump(const Duration(seconds: 5));
    expect(codec.decoded, releasedDecoded);
    expect(displayed, releasedDisplayed);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('420 轮全档变速虚拟时钟：解码不失控、收尾队列不膨胀、释放干净', (tester) async {
    final speed = AnimatedPlaybackSpeedController.instance;
    speed.setSpeed(1.0);
    animatedPlaybackActive.value = true;
    final codec = _StabilityCodec(
      (await tester.runAsync(() => createTestImage(width: 32, height: 32)))!,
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
      speed.setSpeed(1.0);
    });
    await tester.pump();
    await tester.pump();

    const hz = 144;
    const tickUs = 6944;
    const ticksPerCycle = 17;
    const cycles = 420;
    const tickMs = tickUs / 1000.0;
    final startDecoded = codec.decoded;
    final startDisplayed = displayed;
    var totalExpectedFrames = 0.0;
    for (var cycle = 0; cycle < cycles; cycle++) {
      final rate = kAnimatedSpeedOptions[cycle % kAnimatedSpeedOptions.length];
      speed.setSpeed(rate);
      final cycleStartDecoded = codec.decoded;
      final cycleStartDisplayed = displayed;
      for (var i = 0; i < ticksPerCycle; i++) {
        await tester.pump(const Duration(microseconds: tickUs));
      }
      final expectedCycle = ticksPerCycle * tickMs * rate / 20.0;
      totalExpectedFrames += expectedCycle;
      final cycleDecoded = codec.decoded - cycleStartDecoded;
      expect(
        cycleDecoded,
        lessThanOrEqualTo(expectedCycle.ceil() + 8),
        reason: '第 $cycle 轮 ${rate}x 解码帧数不应失控',
      );
      expect(
        displayed,
        greaterThan(cycleStartDisplayed),
        reason: '第 $cycle 轮 ${rate}x 应继续展示帧',
      );
      expect(tester.binding.transientCallbackCount, lessThanOrEqualTo(1));
    }
    final totalDecoded = codec.decoded - startDecoded;
    final totalDisplayed = displayed - startDisplayed;
    expect(
      totalDecoded,
      closeTo(totalExpectedFrames, totalExpectedFrames * 0.06 + 12),
      reason: '420 轮变速总解码媒体时间不应漂移',
    );
    expect(
      totalDisplayed,
      greaterThan((totalExpectedFrames * 0.75).round()),
      reason: '420 轮变速仍应持续展示帧',
    );

    // 收尾回到 1x 两秒，确认队列长度没有在变速后膨胀。
    speed.setSpeed(1.0);
    await tester.pump();
    final settleStartDecoded = codec.decoded;
    final settleStartDisplayed = displayed;
    for (var i = 0; i < hz * 2; i++) {
      await tester.pump(const Duration(microseconds: tickUs));
    }
    final settleDecoded = codec.decoded - settleStartDecoded;
    final settleDisplayed = displayed - settleStartDisplayed;
    expect(settleDisplayed, closeTo(100, 8), reason: '收尾 2 秒 1x 应展示约 100 帧');
    expect(
      settleDecoded,
      closeTo(settleDisplayed, 6),
      reason: '收尾阶段解码与展示差值应保持单缓冲容量',
    );

    stream.removeListener(listener);
    expect(codec.disposeCalls, 1);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    final releasedDecoded = codec.decoded;
    final releasedDisplayed = displayed;
    await tester.pump(const Duration(seconds: 10));
    expect(codec.decoded, releasedDecoded);
    expect(displayed, releasedDisplayed);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('微型 GIF/WebP 多轮后台停播与销毁：零后台解码、无回调残留', (tester) async {
    final speed = AnimatedPlaybackSpeedController.instance;
    speed.setSpeed(1.0);
    animatedPlaybackActive.value = true;
    addTearDown(() {
      animatedPlaybackActive.value = true;
      speed.setSpeed(1.0);
    });
    for (final entry in _miniFixtures.entries) {
      for (var round = 0; round < 4; round++) {
        final rawCodec = await tester.runAsync(() async {
          final bytes = base64Decode(entry.value);
          final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
          return decodeCodecWithAnimatedAcceleration(
            buffer: buffer,
            maybeAnimated: isAnimatedImageBytes(bytes),
            fallbackDecode: (_, {getTargetSize}) => throw StateError('意外回退'),
          );
        });
        expect(rawCodec, isNotNull);
        final codec = _CountingCodec(rawCodec!);
        final stream = AcceleratedMultiFrameImageStreamCompleter(
          codec: Future.value(codec),
          loopMode: AnimatedLoopMode.file,
          scale: 1,
        );
        var displayed = 0;
        final listener = ImageStreamListener((frame, _) {
          displayed++;
          frame.dispose();
        });
        stream.addListener(listener);
        for (var i = 0; i < 60 && displayed == 0; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
        }
        expect(displayed, 1, reason: '${entry.key} 第 $round 轮首帧解码');
        for (var i = 0; i < 20 && displayed < 2; i++) {
          await tester.pump(const Duration(milliseconds: 40));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
        }
        expect(
          displayed,
          greaterThanOrEqualTo(2),
          reason: '${entry.key} 第 $round 轮第二帧解码',
        );

        animatedPlaybackActive.value = false;
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        final backgroundDecoded = codec.decoded;
        final backgroundDisplayed = displayed;
        await tester.pump(const Duration(seconds: 5));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        expect(
          codec.decoded,
          backgroundDecoded,
          reason: '${entry.key} 第 $round 轮后台不得解码',
        );
        expect(displayed, backgroundDisplayed);
        expect(tester.binding.hasScheduledFrame, isFalse);

        animatedPlaybackActive.value = true;
        stream.removeListener(listener);
        expect(codec.disposeCalls, 1);
        expect(tester.binding.transientCallbackCount, 0);
        await tester.pump();
        expect(tester.binding.hasScheduledFrame, isFalse);
        final releasedDecoded = codec.decoded;
        final releasedDisplayed = displayed;
        await tester.pump(const Duration(seconds: 5));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        expect(codec.decoded, releasedDecoded);
        expect(displayed, releasedDisplayed);
        expect(tester.binding.hasScheduledFrame, isFalse);
      }
    }
  });

  testWidgets('原生纹理重复进出后台 100 轮：只同步状态不重建或释放', (tester) async {
    var nextId = 1;
    var createCount = 0;
    var disposeCount = 0;
    final updates = <Map<String, dynamic>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, (
          MethodCall call,
        ) async {
          switch (call.method) {
            case 'create':
              createCount++;
              return _texturePayload(nextId++);
            case 'update':
              updates.add((call.arguments as Map).cast<String, dynamic>());
              return null;
            case 'dispose':
              disposeCount++;
              return null;
            default:
              return null;
          }
        });
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: NativeAnimatedImageWidget(
            filePath: '/tmp/playback_stability/bg.gif',
            width: 100,
            height: 100,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(createCount, 1);
    expect(updates, isNotEmpty);
    expect(updates.last['playing'], isTrue);
    for (var round = 0; round < 100; round++) {
      animatedPlaybackActive.value = false;
      await tester.pump();
      expect(updates.last['playing'], isFalse, reason: '第 $round 轮后台应暂停');
      animatedPlaybackActive.value = true;
      await tester.pump();
      expect(updates.last['playing'], isTrue, reason: '第 $round 轮恢复应播放');
    }
    expect(createCount, 1);
    expect(disposeCount, 0);
    expect(find.byType(Texture), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    expect(disposeCount, 1);
    expect(find.byType(Texture), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('快速翻页离屏 160 次：纹理全部释放、无重复销毁与监听残留', (tester) async {
    var nextId = 100;
    var createCount = 0;
    var updateCount = 0;
    final open = <int>{};
    final disposed = <int>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, (
          MethodCall call,
        ) async {
          switch (call.method) {
            case 'create':
              createCount++;
              final id = nextId++;
              open.add(id);
              return _texturePayload(id);
            case 'update':
              updateCount++;
              return null;
            case 'dispose':
              final id = (call.arguments as Map)['textureId'] as int;
              disposed.add(id);
              open.remove(id);
              return null;
            default:
              return null;
          }
        });
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
    final window = ValueNotifier<AnimatedViewportWindow>(
      AnimatedViewportWindow.fromVisible(const [0], totalPages: 30),
    );
    addTearDown(window.dispose);
    Widget buildPage(int page) {
      return MaterialApp(
        home: Center(
          child: NativeAnimatedImageWidget(
            filePath: '/tmp/playback_stability/page_$page.gif',
            width: 200,
            height: 200,
            viewportWindow: window,
            pageIndex: page,
          ),
        ),
      );
    }

    await tester.pumpWidget(buildPage(0));
    await tester.pump();
    expect(find.byType(Texture), findsOneWidget);
    expect(open, hasLength(1));
    for (var i = 1; i <= 160; i++) {
      final page = i % 30;
      window.value = AnimatedViewportWindow.fromVisible([page], totalPages: 30);
      await tester.pumpWidget(buildPage(page));
      await tester.pump();
      expect(open.length, lessThanOrEqualTo(1), reason: '第 $i 次翻页后只应保留当前纹理');
      expect(find.byType(Texture), findsOneWidget, reason: '第 $i 次翻页后应渲染当前纹理');
    }
    expect(createCount, greaterThanOrEqualTo(161));
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    expect(open, isEmpty);
    expect(disposed.length, createCount);
    expect(disposed.toSet().length, disposed.length, reason: '同一纹理不应被重复销毁');
    final updatesAfterUnmount = updateCount;
    AnimatedPlaybackSpeedController.instance.setSpeed(2.0);
    animatedPlaybackActive.value = false;
    await tester.pump();
    expect(updateCount, updatesAfterUnmount, reason: '卸载后不应残留倍速/播放监听');
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
