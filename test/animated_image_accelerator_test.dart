import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';

void main() {
  group('动图加速与倍速核心算法测试', () {
    test('精准识别 GIF 与 Animated WebP 字节头，静图返回 false', () {
      final gif89a = Uint8List.fromList([
        0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // GIF89a
        0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
      ]);
      expect(isAnimatedImageBytes(gif89a), isTrue);

      // Animated WebP (RIFF....WEBP + VP8X with Animation bit 0x02)
      final animWebp = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, // RIFF
        0x20, 0x00, 0x00, 0x00,
        0x57, 0x45, 0x42, 0x50, // WEBP
        0x56, 0x50, 0x38, 0x58, // VP8X
        0x0A, 0x00, 0x00, 0x00,
        0x02, // flags: Animation bit
        0x00, 0x00, 0x00,
      ]);
      expect(isAnimatedImageBytes(animWebp), isTrue);

      // 静态 WebP (VP8X flags = 0x00)
      final staticWebp = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46,
        0x20, 0x00, 0x00, 0x00,
        0x57, 0x45, 0x42, 0x50,
        0x56, 0x50, 0x38, 0x58,
        0x0A, 0x00, 0x00, 0x00,
        0x00,
        0x00, 0x00, 0x00,
      ]);
      expect(isAnimatedImageBytes(staticWebp), isFalse);

      // 静态 JPEG
      final jpeg = Uint8List.fromList([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
      ]);
      expect(isAnimatedImageBytes(jpeg), isFalse);
    });

    test('按 EhViewer 规则计算降采样尺寸：超大动图等比缩小，接近或小于阈值保持原尺寸', () {
      // 2880x2160 超过 1440 上限 -> 等比缩至 1440x1080
      final big = computeAnimatedDecodeDimensions(
        srcWidth: 2880,
        srcHeight: 2160,
        maxDimension: 1440,
      );
      expect(big.downscaled, isTrue);
      expect(big.width, 1440);
      expect(big.height, 1080);

      // 1500x1000 缩放比 1440/1500 = 0.96 >= 0.85 -> 保持原尺寸不降采样
      final close = computeAnimatedDecodeDimensions(
        srcWidth: 1500,
        srcHeight: 1000,
        maxDimension: 1440,
      );
      expect(close.downscaled, isFalse);
      expect(close.width, 1500);
      expect(close.height, 1000);

      // 800x600 小于上限 -> 保持原尺寸不放大
      final small = computeAnimatedDecodeDimensions(
        srcWidth: 800,
        srcHeight: 600,
        maxDimension: 1440,
      );
      expect(small.downscaled, isFalse);
      expect(small.width, 800);
      expect(small.height, 600);
    });

    test('VSync 单调媒体时钟按倍速精确推进并支持高倍速追帧跳帧', () {
      expect(computeMaxSkipFrames(0.5), 0);
      expect(computeMaxSkipFrames(1.0), 0);
      expect(computeMaxSkipFrames(1.25), 0);
      expect(computeMaxSkipFrames(2.0), 3);
      expect(computeMaxSkipFrames(3.0), 4);

      // 1x 原速：50ms 帧在 16.6ms 节拍下第 3 拍不足、第 4 拍换帧
      final clock1x = AnimatedPlaybackClock(initialSpeed: 1.0);
      expect(clock1x.advanceByDeltaMs(deltaMs: 20, currentFrameDurationMs: 50), 0);
      expect(clock1x.advanceByDeltaMs(deltaMs: 20, currentFrameDurationMs: 50), 0);
      expect(clock1x.advanceByDeltaMs(deltaMs: 20, currentFrameDurationMs: 50), 1);

      // 0.5x 慢放：50ms 帧实际需要 100ms 才推进 1 帧
      final clockHalf = AnimatedPlaybackClock(initialSpeed: 0.5);
      expect(clockHalf.advanceByDeltaMs(deltaMs: 50, currentFrameDurationMs: 50), 0);
      expect(clockHalf.advanceByDeltaMs(deltaMs: 50, currentFrameDurationMs: 50), 1);

      // 3x 高倍速：单步 40ms 推进媒体时间 120ms -> 对 40ms 帧直接推进 3 帧（含跳 2 帧）
      final clock3x = AnimatedPlaybackClock(initialSpeed: 3.0);
      expect(clock3x.advanceByDeltaMs(deltaMs: 40, currentFrameDurationMs: 40), 3);

      // 切后台卡顿保护：单步 5000ms 被钳制为 100ms，不发生巨幅跳变
      final clockBg = AnimatedPlaybackClock(initialSpeed: 1.0);
      expect(
        clockBg.advanceByDeltaMs(deltaMs: 5000, currentFrameDurationMs: 100),
        1,
      );
    });

    test('格式化倍速标签清晰简洁', () {
      expect(formatAnimatedSpeedLabel(0.25), '0.25x');
      expect(formatAnimatedSpeedLabel(0.5), '0.5x');
      expect(formatAnimatedSpeedLabel(1.0), '1x');
      expect(formatAnimatedSpeedLabel(1.5), '1.5x');
      expect(formatAnimatedSpeedLabel(2.0), '2x');
      expect(formatAnimatedSpeedLabel(3.0), '3x');
    });
  });
}
