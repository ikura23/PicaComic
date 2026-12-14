import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';

// 4×4 单次播放，红色通道依次为 10/50/100/150/200，第二帧时长 80ms。
const fixtures = {
  'GIF':
      'R0lGODlhBAAEAIEAAAoAAAAAAAAAAAAAACH5BAAEAAAALAAAAAAEAAQAAAgJAAEIHEiwIICAACH5BAEIAAEALAAAAAAEAAQAgTIAAAAAAAAAAAAAAAgJAAEIHEiwIICAACH5BAEEAAEALAAAAAAEAAQAgWQAAAAAAAAAAAAAAAgJAAEIHEiwIICAACH5BAEEAAEALAAAAAAEAAQAgZYAAAAAAAAAAAAAAAgJAAEIHEiwIICAACH5BAEEAAEALAAAAAAEAAQAgcgAAAAAAAAAAAAAAAgJAAEIHEiwIICAADs=',
  'WEBP':
      'UklGRhQBAABXRUJQVlA4WAoAAAACAAAAAwAAAwAAQU5JTQYAAAAAAAAAAQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAAJWUDhMDwAAAC8DwAAABxBViP4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAAFAAAABWUDhMDwAAAC8DwAAABxCVif4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAABWUDhMDwAAAC8DwAAABxAli/4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAABWUDhMDwAAAC8DwAAABxC1jP4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAACgAAABWUDhMDwAAAC8DwAAABxBFjv4HIqL/AQA=',
};

void main() {
  test('单帧 GIF 允许在创建 codec 后延迟解码首帧', () async {
    final bytes = base64Decode(
      'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
    );
    expect(isAnimatedImageBytes(bytes), isTrue);
    final codec = await decodeCodecWithAnimatedAcceleration(
      buffer: await ui.ImmutableBuffer.fromUint8List(bytes),
      maybeAnimated: true,
      fallbackDecode: ui.instantiateImageCodecWithSize,
    );
    addTearDown(codec.dispose);
    expect(codec.frameCount, 1);
    await Future<void>.delayed(Duration.zero);
    final frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, 1);
  });
  for (final entry in fixtures.entries) {
    testWidgets('${entry.key} 解码、变长帧、实时变速及末帧停留', (tester) async {
      final codec = await tester.runAsync(() async {
        final bytes = base64Decode(entry.value);
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        return decodeCodecWithAnimatedAcceleration(
          buffer: buffer,
          maybeAnimated: isAnimatedImageBytes(bytes),
          fallbackDecode: (_, {getTargetSize}) => throw StateError('意外回退'),
        );
      });
      expect(codec!.frameCount, 5);
      expect(codec.repetitionCount, 0);
      final speed = AnimatedPlaybackSpeedController.instance;
      speed.setSpeed(1);
      final frames = <ImageInfo>[];
      final stream = AcceleratedMultiFrameImageStreamCompleter(
        codec: Future.value(codec),
        loopMode: AnimatedLoopMode.file,
        scale: 1,
      );
      final listener = ImageStreamListener((frame, _) => frames.add(frame));
      stream.addListener(listener);
      addTearDown(() {
        stream.removeListener(listener);
        for (final frame in frames) {
          frame.dispose();
        }
        speed.setSpeed(1);
      });
      for (var i = 0; i < 50; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
      }
      expect(frames, hasLength(1));
      await tester.pump(const Duration(milliseconds: 40));
      expect(frames, hasLength(2));
      speed.setSpeed(0.5);
      await tester.pump(const Duration(milliseconds: 80));
      expect(frames, hasLength(2));
      speed.setSpeed(2);
      await tester.pump(const Duration(milliseconds: 20));
      expect(frames, hasLength(3));
      speed.setSpeed(3);
      await tester.pump(const Duration(milliseconds: 30));
      await tester.pump(const Duration(milliseconds: 100));
      expect(frames, hasLength(4));
      final reds = await tester.runAsync(
        () async => [
          for (final frame in frames)
            (await frame.image.toByteData())!.getUint8(0),
        ],
      );
      expect(reds, [10, 50, 100, 200]);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  }
}
