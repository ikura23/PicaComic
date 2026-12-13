import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:pica_comic/foundation/app.dart';

/// 动图倍速可选挡位（与 EhViewer 习惯对齐，覆盖慢放与高速）。
const List<double> kAnimatedSpeedOptions = [
  0.25,
  0.5,
  0.75,
  1.0,
  1.5,
  2.0,
  3.0,
];

/// 单帧推进允许的最大壁钟步长（毫秒），防止切后台恢复时单步巨幅跳变。
const int kAnimatedMaxFrameStepMs = 100;

/// 高倍速追帧时单次允许跳过的最大中间帧数。
const int kAnimatedMaxSkipFramesCap = 8;

/// 触发降采样的最小缩放阈值（移植自 EhViewer AnimatedWebPDrawable）。
const double kAnimatedDownscaleThreshold = 0.85;

/// 降采样后允许的最小边长（像素）。
const int kAnimatedMinDownscaledDim = 16;

/// 默认动图解码长边像素上限（兼顾手机清晰度与 GPU 纹理上传带宽）。
const int kDefaultMaxAnimatedDecodeDim = 1440;

/// 检测字节流头部是否为 GIF 或多帧 Animated WebP。
///
/// 静态 JPEG / PNG / 静态 WebP 会在此快速返回 `false`，零额外解码开销。
bool isAnimatedImageBytes(Uint8List bytes) {
  if (bytes.length < 12) return false;

  // GIF87a / GIF89a
  if (bytes[0] == 0x47 && // G
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x38 && // 8
      (bytes[4] == 0x37 || bytes[4] == 0x39) && // 7 or 9
      bytes[5] == 0x61) {
    return true;
  }

  // RIFF....WEBP
  if (bytes[0] == 0x52 && // R
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x46 && // F
      bytes[8] == 0x57 && // W
      bytes[9] == 0x45 && // E
      bytes[10] == 0x42 && // B
      bytes[11] == 0x50) {
    // 检查 VP8X chunk flags 的 Animation 位 (bit 1, 0x02)
    if (bytes.length >= 21 &&
        bytes[12] == 0x56 && // V
        bytes[13] == 0x50 && // P
        bytes[14] == 0x38 && // 8
        bytes[15] == 0x58) {
      if ((bytes[20] & 0x02) != 0) {
        return true;
      }
    }
    // 兜底：扫描前 128 字节是否存在 ANIM chunk
    final scanEnd = math.min(bytes.length - 4, 128);
    for (int i = 12; i <= scanEnd; i++) {
      if (bytes[i] == 0x41 && // A
          bytes[i + 1] == 0x4E && // N
          bytes[i + 2] == 0x49 && // I
          bytes[i + 3] == 0x4D) {
        return true;
      }
    }
  }

  return false;
}

/// 读取文件前 128 字节判断是否为潜在动图（GIF / Animated WebP）。
Future<bool> isAnimatedImageFile(File file) async {
  RandomAccessFile? raf;
  try {
    raf = await file.open(mode: FileMode.read);
    final header = await raf.read(128);
    return isAnimatedImageBytes(header);
  } catch (_) {
    return false;
  } finally {
    try {
      await raf?.close();
    } catch (_) {}
  }
}

/// 移植自 EhViewer `computeWebPDecodeDimensions`：计算动图实际解码尺寸。
///
/// 仅当原图明显超过 `maxDimension`（缩放比 < 0.85）时等比降采样，绝不放大。
({int width, int height, bool downscaled}) computeAnimatedDecodeDimensions({
  required int srcWidth,
  required int srcHeight,
  int maxDimension = kDefaultMaxAnimatedDecodeDim,
}) {
  if (srcWidth <= 0 || srcHeight <= 0) {
    return (
      width: math.max(1, srcWidth),
      height: math.max(1, srcHeight),
      downscaled: false,
    );
  }
  if (maxDimension <= 0) {
    return (width: srcWidth, height: srcHeight, downscaled: false);
  }

  final maxSrc = math.max(srcWidth, srcHeight);
  if (maxSrc <= maxDimension) {
    return (width: srcWidth, height: srcHeight, downscaled: false);
  }

  final rawScale = maxDimension / maxSrc;
  if (rawScale >= kAnimatedDownscaleThreshold) {
    return (width: srcWidth, height: srcHeight, downscaled: false);
  }

  final dstW = (srcWidth * rawScale).round().clamp(1, srcWidth);
  final dstH = (srcHeight * rawScale).round().clamp(1, srcHeight);
  if (dstW < kAnimatedMinDownscaledDim || dstH < kAnimatedMinDownscaledDim) {
    return (width: srcWidth, height: srcHeight, downscaled: false);
  }
  return (width: dstW, height: dstH, downscaled: true);
}

/// 移植自 EhViewer `computeMaxSkipFrames`：根据播放倍速计算单次追帧允许跳过的中间帧数。
///
/// `<= 1.25x` 返回 `0`，保证慢放和原速逐帧无损播放；高倍速允许适度跳帧防止卡顿堆积。
int computeMaxSkipFrames(double speed) {
  if (speed <= 1.25) return 0;
  return (speed.floor() + 1).clamp(1, kAnimatedMaxSkipFramesCap);
}

/// 格式化动图倍速显示文本（如 `1x`、`1.5x`、`0.25x`、`2x`）。
String formatAnimatedSpeedLabel(double speed) {
  final rounded = (speed * 100).round() / 100.0;
  if (rounded == rounded.roundToDouble()) {
    return '${rounded.toInt()}x';
  }
  final oneDecimal = (rounded * 10).round() / 10.0;
  if ((rounded - oneDecimal).abs() < 0.001) {
    return '${oneDecimal.toStringAsFixed(1)}x';
  }
  return '${rounded.toStringAsFixed(2)}x';
}

/// 移植自 EhViewer `AnimatedWebPClock`：基于 VSync 单调时钟的动图媒体时间轴控制器。
///
/// 负责消除帧解码抖动导致的累积漂移、动态支持倍速切换，并在高倍速时返回需追跳的中间帧数。
class AnimatedPlaybackClock {
  AnimatedPlaybackClock({double initialSpeed = 1.0})
      : _speed = initialSpeed.clamp(0.1, 8.0);

  double _speed;
  double _accumulatedMs = 0.0;
  Duration? _lastVsyncTimestamp;

  double get speed => _speed;

  set speed(double value) {
    _speed = value.clamp(0.1, 8.0);
  }

  /// 暂停或切离屏幕后重置基准时间戳，避免恢复时产生大跳变。
  void resetClockAnchor() {
    _lastVsyncTimestamp = null;
  }

  /// 清零累积媒体时间（例如重新开始或帧切换异常恢复）。
  void resetAll() {
    _lastVsyncTimestamp = null;
    _accumulatedMs = 0.0;
  }

  /// 推进一个 VSync 节拍，返回本次应当推进的帧数（`0` 表示当前帧尚未到期，`1` 表示切下一帧，`>1` 表示含追帧跳帧）。
  int advanceOnVsync({
    required Duration timestamp,
    required int currentFrameDurationMs,
  }) {
    if (_lastVsyncTimestamp == null) {
      _lastVsyncTimestamp = timestamp;
      return 0;
    }
    final rawDeltaMs =
        (timestamp - _lastVsyncTimestamp!).inMicroseconds / 1000.0;
    _lastVsyncTimestamp = timestamp;
    return advanceByDeltaMs(
      deltaMs: rawDeltaMs,
      currentFrameDurationMs: currentFrameDurationMs,
    );
  }

  /// 纯函数时间步进（便于单元测试直接验证任意帧间隔与倍速组合）。
  int advanceByDeltaMs({
    required double deltaMs,
    required int currentFrameDurationMs,
  }) {
    if (deltaMs <= 0) return 0;
    final clampedDelta = math.min(deltaMs, kAnimatedMaxFrameStepMs.toDouble());
    final safeFrameMs = normalizeFrameDurationMs(currentFrameDurationMs);

    _accumulatedMs += clampedDelta * _speed;
    if (_accumulatedMs < safeFrameMs) {
      return 0;
    }

    final maxSteps = 1 + computeMaxSkipFrames(_speed);
    int steps = 0;
    while (_accumulatedMs >= safeFrameMs && steps < maxSteps) {
      _accumulatedMs -= safeFrameMs;
      steps++;
    }
    // 若单帧间隔极端卡顿导致剩余时间仍大于两帧，安全丢弃溢出避免死追
    if (_accumulatedMs > safeFrameMs * 2) {
      _accumulatedMs = _accumulatedMs % safeFrameMs;
    }
    return steps;
  }

  /// 规范化 GIF / WebP 帧持续时间（遵循浏览器与 EhViewer 惯例：`<= 10ms` 回退 100ms）。
  static int normalizeFrameDurationMs(int rawMs) {
    if (rawMs <= 10) return 100;
    return rawMs;
  }
}

/// 全局动图播放倍速控制器（实时广播给所有正在播放的动图流，并持久化记住上次选择）。
class AnimatedPlaybackSpeedController {
  AnimatedPlaybackSpeedController._();

  static final AnimatedPlaybackSpeedController instance =
      AnimatedPlaybackSpeedController._();

  final ValueNotifier<double> speedNotifier = ValueNotifier<double>(1.0);
  bool _loaded = false;

  double get speed {
    _ensureLoadedSync();
    return speedNotifier.value;
  }

  File? _resolveStoreFile() {
    try {
      final dir = App.dataPath;
      if (dir.isEmpty) return null;
      return File('$dir${Platform.pathSeparator}animated_playback_speed.txt');
    } catch (_) {
      return null;
    }
  }

  void _ensureLoadedSync() {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = _resolveStoreFile();
      if (file != null && file.existsSync()) {
        final parsed = double.tryParse(file.readAsStringSync().trim());
        if (parsed != null && parsed >= 0.25 && parsed <= 4.0) {
          speedNotifier.value = parsed;
        }
      }
    } catch (_) {}
  }

  void setSpeed(double newSpeed) {
    _ensureLoadedSync();
    final clamped = newSpeed.clamp(0.25, 3.0).toDouble();
    if ((speedNotifier.value - clamped).abs() < 0.001) return;
    speedNotifier.value = clamped;
    try {
      final file = _resolveStoreFile();
      if (file != null) {
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(clamped.toString());
      }
    } catch (_) {}
  }
}

/// 解码图像缓冲区：若是动图且分辨率超过阈值，则自动在 C++ Skia/libwebp 层硬件降采样。
Future<ui.Codec> decodeCodecWithAnimatedAcceleration({
  required ui.ImmutableBuffer buffer,
  required bool maybeAnimated,
  required ImageDecoderCallback fallbackDecode,
  int maxAnimatedDimension = kDefaultMaxAnimatedDecodeDim,
}) async {
  if (!maybeAnimated) {
    return fallbackDecode(buffer);
  }
  ui.ImageDescriptor? descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final dims = computeAnimatedDecodeDimensions(
      srcWidth: descriptor.width,
      srcHeight: descriptor.height,
      maxDimension: maxAnimatedDimension,
    );
    if (dims.downscaled) {
      return await descriptor.instantiateCodec(
        targetWidth: dims.width,
        targetHeight: dims.height,
      );
    }
    return await descriptor.instantiateCodec();
  } catch (_) {
    return fallbackDecode(buffer);
  } finally {
    descriptor?.dispose();
  }
}

/// 移植自 EhViewer 核心思想的高性能多帧流控器：
/// - 静态图（`frameCount == 1`）零额外开销，解码完立刻释放 codec；
/// - 动图（`frameCount > 1`）开启 **后台预解码双缓冲 + VSync 单调时间轴 + 实时倍速调节 + 高倍速跳帧追帧**；
/// - 不可见（无监听者）时自动停表零耗电，销毁时彻底释放所有 GPU 图像与解码器。
class AcceleratedMultiFrameImageStreamCompleter extends ImageStreamCompleter {
  AcceleratedMultiFrameImageStreamCompleter({
    required Future<ui.Codec> codec,
    required this.scale,
    String? debugLabel,
    Stream<ImageChunkEvent>? chunkEvents,
    InformationCollector? informationCollector,
  }) : _informationCollector = informationCollector {
    this.debugLabel = debugLabel;
    _clock = AnimatedPlaybackClock(
      initialSpeed: AnimatedPlaybackSpeedController.instance.speed,
    );
    AnimatedPlaybackSpeedController.instance.speedNotifier
        .addListener(_onSpeedChanged);

    codec.then<void>(
      _handleCodecReady,
      onError: (Object error, StackTrace stack) {
        reportError(
          context: ErrorDescription('resolving an image codec'),
          exception: error,
          stack: stack,
          informationCollector: _informationCollector,
          silent: true,
        );
      },
    );

    if (chunkEvents != null) {
      _chunkSubscription = chunkEvents.listen(
        reportImageChunkEvent,
        onError: (Object error, StackTrace stack) {
          reportError(
            context: ErrorDescription('loading an image'),
            exception: error,
            stack: stack,
            informationCollector: _informationCollector,
            silent: true,
          );
        },
      );
    }
  }

  final double scale;
  final InformationCollector? _informationCollector;

  late final AnimatedPlaybackClock _clock;
  StreamSubscription<ImageChunkEvent>? _chunkSubscription;

  ui.Codec? _codec;
  ui.FrameInfo? _prefetchedFrame;
  bool _isDecodingNext = false;
  bool _vsyncScheduled = false;
  int _currentFrameDurationMs = 100;
  int _framesDecoded = 0;
  int _completedCycles = 0;
  bool _disposed = false;

  void _onSpeedChanged() {
    if (_disposed) return;
    _clock.speed = AnimatedPlaybackSpeedController.instance.speedNotifier.value;
  }

  Future<void> _handleCodecReady(ui.Codec codec) async {
    if (_disposed) {
      codec.dispose();
      return;
    }
    _codec = codec;

    try {
      final firstFrame = await codec.getNextFrame();
      if (_disposed) {
        firstFrame.image.dispose();
        return;
      }
      _advanceCycleCounter();
      _emitFrame(firstFrame);

      // 静态图：仅 1 帧，立刻释放 codec，零额外开销
      if (codec.frameCount <= 1) {
        _codec?.dispose();
        _codec = null;
        return;
      }

      // 动图：立刻后台预解码第 2 帧，并若当前有监听者则启动 VSync 播放
      unawaited(_prefetchNextFrame());
      if (hasListeners) {
        _ensureVsyncRunning();
      }
    } catch (error, stack) {
      reportError(
        context: ErrorDescription('decoding first image frame'),
        exception: error,
        stack: stack,
        informationCollector: _informationCollector,
        silent: true,
      );
    }
  }

  void _emitFrame(ui.FrameInfo frame) {
    _currentFrameDurationMs = AnimatedPlaybackClock.normalizeFrameDurationMs(
      frame.duration.inMilliseconds,
    );
    setImage(
      ImageInfo(
        image: frame.image,
        scale: scale,
        debugLabel: debugLabel,
      ),
    );
  }

  bool get _hasFinishedAllRepeats {
    final codec = _codec;
    if (codec == null) return true;
    if (codec.repetitionCount == -1) return false;
    return _completedCycles > codec.repetitionCount;
  }

  Future<void> _prefetchNextFrame({int skipCount = 0}) async {
    final codec = _codec;
    if (_disposed || codec == null || _isDecodingNext || _hasFinishedAllRepeats) {
      return;
    }
    if (_prefetchedFrame != null && skipCount == 0) {
      return;
    }

    _isDecodingNext = true;
    try {
      // 高倍速追帧时按需跳过中间帧并立即释放中间帧显存
      int remainingSkips = skipCount;
      while (remainingSkips > 0 && !_disposed && _codec != null) {
        final skipped = await _codec!.getNextFrame();
        skipped.image.dispose();
        _advanceCycleCounter();
        remainingSkips--;
      }
      if (_disposed || _codec == null || _hasFinishedAllRepeats) return;

      final next = await _codec!.getNextFrame();
      if (_disposed) {
        next.image.dispose();
        return;
      }
      _advanceCycleCounter();
      _prefetchedFrame?.image.dispose();
      _prefetchedFrame = next;
    } catch (_) {
      // 单帧解码偶发错误时静默跳过，避免整图变红
    } finally {
      _isDecodingNext = false;
    }
  }

  void _advanceCycleCounter() {
    final codec = _codec;
    if (codec == null || codec.frameCount <= 1) return;
    _framesDecoded++;
    if (_framesDecoded % codec.frameCount == 0) {
      _completedCycles++;
    }
  }

  void _ensureVsyncRunning() {
    if (_disposed ||
        _vsyncScheduled ||
        !hasListeners ||
        _codec == null ||
        _codec!.frameCount <= 1 ||
        _hasFinishedAllRepeats) {
      return;
    }
    _vsyncScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback(_onVsync);
  }

  void _onVsync(Duration timestamp) {
    _vsyncScheduled = false;
    if (_disposed || !hasListeners || _codec == null || _hasFinishedAllRepeats) {
      _clock.resetClockAnchor();
      return;
    }

    final steps = _clock.advanceOnVsync(
      timestamp: timestamp,
      currentFrameDurationMs: _currentFrameDurationMs,
    );

    if (steps > 0) {
      final ready = _prefetchedFrame;
      if (ready != null) {
        _prefetchedFrame = null;
        _emitFrame(ready);
        // 如果高倍速下需要追帧（steps > 1），把多出来的步数折算为跳过中间帧
        unawaited(_prefetchNextFrame(skipCount: math.max(0, steps - 1)));
      } else if (!_isDecodingNext) {
        unawaited(_prefetchNextFrame(skipCount: math.max(0, steps - 1)));
      }
    }

    if (!_disposed && hasListeners && !_hasFinishedAllRepeats) {
      _ensureVsyncRunning();
    }
  }

  @override
  void addListener(ImageStreamListener listener) {
    final hadListeners = hasListeners;
    super.addListener(listener);
    if (!hadListeners && hasListeners && _codec != null && _codec!.frameCount > 1) {
      _clock.resetClockAnchor();
      if (_prefetchedFrame == null && !_isDecodingNext) {
        unawaited(_prefetchNextFrame());
      }
      _ensureVsyncRunning();
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _clock.resetClockAnchor();
    }
  }

  @override
  void onDisposed() {
    _disposeResources();
    super.onDisposed();
  }

  void _disposeResources() {
    if (_disposed) return;
    _disposed = true;
    AnimatedPlaybackSpeedController.instance.speedNotifier
        .removeListener(_onSpeedChanged);
    _chunkSubscription?.cancel();
    _chunkSubscription = null;
    _prefetchedFrame?.image.dispose();
    _prefetchedFrame = null;
    _codec?.dispose();
    _codec = null;
  }
}

/// 支持动图硬件降采样、预解码双缓冲与实时倍速调节的本地文件 ImageProvider。
class AcceleratedFileImage extends ImageProvider<AcceleratedFileImage> {
  const AcceleratedFileImage(this.file, {this.scale = 1.0});

  final File file;
  final double scale;

  @override
  Future<AcceleratedFileImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<AcceleratedFileImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    AcceleratedFileImage key,
    ImageDecoderCallback decode,
  ) {
    return AcceleratedMultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode: decode),
      scale: key.scale,
      debugLabel: key.file.path,
    );
  }

  Future<ui.Codec> _loadAsync(
    AcceleratedFileImage key, {
    required ImageDecoderCallback decode,
  }) async {
    final lengthInBytes = await file.length();
    if (lengthInBytes == 0) {
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError('$file is empty and cannot be loaded as an image.');
    }
    final animated = await isAnimatedImageFile(file);
    final ui.ImmutableBuffer buffer;
    if (Platform.isWindows) {
      final bytes = await file.readAsBytes();
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    } else {
      buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
    }
    return decodeCodecWithAnimatedAcceleration(
      buffer: buffer,
      maybeAnimated: animated,
      fallbackDecode: decode,
    );
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is AcceleratedFileImage &&
        other.file.path == file.path &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(file.path, scale);

  @override
  String toString() => 'AcceleratedFileImage("${file.path}", scale: $scale)';
}

