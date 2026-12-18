import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/network/webdav.dart';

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

/// 触发降采样的最小缩放阈值（移植自 EhViewer AnimatedWebPDrawable）。
const double kAnimatedDownscaleThreshold = 0.85;

/// 降采样后允许的最小边长（像素）。
const int kAnimatedMinDownscaledDim = 16;

/// Avoid starving display indefinitely when decoding cannot keep up.
const int kAnimatedMaxConsecutiveSkippedFrames = 4;

/// 动图解码长边像素上限。提高到 2048，减少高分屏和放大阅读时的模糊，
/// 同时限制预解码纹理占用，避免直接解码超大原图导致内存峰值过高。
const int kDefaultMaxAnimatedDecodeDim = 2048;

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

  /// 切换倍速时调用：更新速度并清空时间余额、重锚 VSync 基准点。
  ///
  /// 保留 [speed] setter 的原有语义（不清空余额），由播放组件在用户切换倍速时
  /// 显式调用本方法，避免高倍速切低倍速的惯性连跳与低倍速切高倍速的残余等待。
  void onSpeedChanged(double value) {
    _speed = value.clamp(0.1, 8.0);
    _accumulatedMs = 0;
    resetClockAnchor();
  }

  /// 当前累计的媒体时间余额（毫秒），仅供测试与诊断使用。
  @visibleForTesting
  double get accumulatedMs => _accumulatedMs;

  /// 暂停或切离屏幕后重置基准时间戳，避免恢复时产生大跳变。
  void resetClockAnchor() {
    _lastVsyncTimestamp = null;
  }

  // 每次只扣掉实际显示过的帧时长，避免变长帧被当成等长帧快进。
  void tick(Duration timestamp) {
    final previous = _lastVsyncTimestamp;
    _lastVsyncTimestamp = timestamp;
    if (previous != null) {
      _accumulatedMs +=
          ((timestamp - previous).inMicroseconds / 1000).clamp(
            0,
            kAnimatedMaxFrameStepMs,
          ) *
          speed;
    }
  }

  bool consume(int durationMs) {
    if (_accumulatedMs < durationMs) return false;
    _accumulatedMs -= durationMs;
    return true;
  }

  // 保留当前帧的时长，只扣掉已经完全错过显示窗口的中间帧。
  bool skipExpired(int currentMs, int nextMs) {
    if (_accumulatedMs < currentMs + nextMs) return false;
    _accumulatedMs -= nextMs;
    return true;
  }

  void limitLag(int durationMs) {
    _accumulatedMs = math.min(_accumulatedMs, durationMs.toDouble());
  }

  /// 规范化 GIF / WebP 帧时长。浏览器常见策略是将过短帧限为 10ms，
  /// 不能把它们扩成 100ms，否则高帧率动图会被强行降到约 10 FPS。
  static int normalizeFrameDurationMs(int rawMs) {
    if (rawMs <= 0) return 100;
    return math.max(rawMs, 10);
  }
}

enum AnimatedLoopMode {
  infinite,
  file,
  once;

  int? frameLimit(int frameCount, int repetitions) => switch (this) {
    infinite => null,
    once => frameCount,
    file => repetitions < 0 ? null : frameCount * (repetitions + 1),
  };
}

/// 全局动图播放倍速控制器（实时广播给所有正在播放的动图流，并持久化记住上次选择）。
class AnimatedPlaybackSpeedController {
  AnimatedPlaybackSpeedController._();

  static final AnimatedPlaybackSpeedController instance =
      AnimatedPlaybackSpeedController._();

  final _notifier = ValueNotifier<double>(1.0);
  ValueNotifier<double> get speedNotifier {
    _ensureLoadedSync();
    return _notifier;
  }

  AnimatedLoopMode _loopMode = AnimatedLoopMode.infinite;
  AnimatedLoopMode get loopMode {
    _ensureLoadedSync();
    return _loopMode;
  }

  /// 异步预加载倍速与循环方式配置，避免在阅读器 UI 线程同步读盘。
  ///
  /// 未完成 preload 时 [speed]/[loopMode] 安全返回默认值，加载完成后通过
  /// [ValueNotifier] 通知已监听方；多次调用仅生效一次。
  Future<void> preload() async {
    if (_loaded) return;
    if (_preloadFuture != null) return _preloadFuture;
    _preloadFuture = _preloadInternal();
    return _preloadFuture;
  }

  Future<void>? _preloadFuture;

  Future<void> _preloadInternal() async {
    try {
      final file = _resolveStoreFile();
      if (file == null) {
        _loaded = true;
        return;
      }
      final loop = File('${file.parent.path}/animated_loop.txt');
      try {
        if (await loop.exists()) {
          final value = (await loop.readAsString()).trim();
          _loopMode = AnimatedLoopMode.values.firstWhere(
            (m) => m.name == value,
            orElse: () => AnimatedLoopMode.infinite,
          );
        }
      } catch (_) {}
      try {
        if (await file.exists()) {
          final parsed = double.tryParse((await file.readAsString()).trim());
          if (parsed != null && kAnimatedSpeedOptions.contains(parsed)) {
            _notifier.value = parsed;
          }
        }
      } catch (_) {}
    } catch (_) {
    } finally {
      _loaded = true;
    }
  }

  void setLoopMode(AnimatedLoopMode mode) {
    _ensureLoadedSync();
    _loopMode = mode;
    final directory = _resolveStoreFile()?.parent;
    if (directory == null) return;
    _saving = _saving.then((_) async {
      try {
        await directory.create(recursive: true);
        await File(
          '${directory.path}/animated_loop.txt',
        ).writeAsString(mode.name);
        _scheduleSyncUpload();
      } on FileSystemException {
        debugPrint('动图循环方式保存失败');
      }
    });
  }

  /// 写盘成功后触发 WebDAV 防抖上传；单测未初始化配置时静默无副作用。
  void _scheduleSyncUpload() {
    try {
      Webdav.scheduleAutoUpload();
    } catch (_) {
      // 单元测试或未初始化 WebDAV 时安全忽略
    }
  }

  Future<void> _saving = Future.value();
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

  /// 兼容旧同步调用：仅在尚未触发过 preload 时做一次同步兜底加载。
  ///
  /// 正常启动流程已通过 [preload] 异步完成加载，此处不再阻塞 UI 线程。
  void _ensureLoadedSync() {
    if (_loaded) return;
    _loaded = true;
    if (_preloadFuture != null) {
      // 后台异步加载进行中，直接返回默认值，加载完成后会通知监听方。
      return;
    }
    try {
      final file = _resolveStoreFile();
      if (file == null) return;
      final loop = File('${file.parent.path}/animated_loop.txt');
      if (loop.existsSync()) {
        final value = loop.readAsStringSync().trim();
        _loopMode = AnimatedLoopMode.values.firstWhere(
          (m) => m.name == value,
          orElse: () => AnimatedLoopMode.infinite,
        );
      }
      if (file.existsSync()) {
        final parsed = double.tryParse(file.readAsStringSync().trim());
        if (parsed != null && kAnimatedSpeedOptions.contains(parsed)) {
          _notifier.value = parsed;
        }
      }
    } catch (_) {}
  }

  void setSpeed(double newSpeed) {
    _ensureLoadedSync();
    final clamped = newSpeed.clamp(0.25, 3.0).toDouble();
    if ((speedNotifier.value - clamped).abs() < 0.001) return;
    speedNotifier.value = clamped;
    final file = _resolveStoreFile();
    if (file != null) {
      _saving = _saving.then((_) async {
        try {
          await file.parent.create(recursive: true);
          await file.writeAsString(clamped.toString());
          _scheduleSyncUpload();
        } on FileSystemException {
          debugPrint('动图倍速保存失败');
        }
      });
    }
  }
}

/// 动图在解码时按目标尺寸缩放，静图保持原有解码流程。
Future<ui.Codec> decodeCodecWithAnimatedAcceleration({
  required ui.ImmutableBuffer buffer,
  required bool maybeAnimated,
  required ImageDecoderCallback fallbackDecode,
  int maxAnimatedDimension = kDefaultMaxAnimatedDecodeDim,
}) async {
  if (!maybeAnimated) {
    return fallbackDecode(buffer);
  }
  // 单帧 GIF 的原生解码器会延迟到 getNextFrame 才读取描述对象。
  // 交给引擎管理其生命周期，避免提前 dispose 清空像素数据。
  return ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (w, h) {
      final dims = computeAnimatedDecodeDimensions(
        srcWidth: w,
        srcHeight: h,
        maxDimension: maxAnimatedDimension,
      );
      return ui.TargetImageSize(width: dims.width, height: dims.height);
    },
  );
}

/// One lifecycle signal shared by live streams and image-cache keep-alives.
final animatedPlaybackActive = ValueNotifier<bool>(true);

/// 移植自 EhViewer 核心思想的高性能多帧流控器：
/// - 静态图（`frameCount == 1`）零额外开销，解码完立刻释放 codec；
/// - 动图（`frameCount > 1`）开启 **按内存预算预解码 + VSync 单调时间轴 + 实时倍速调节 + 高倍速跳帧追帧**；
/// - 不可见（无监听者）时自动停表零耗电，销毁时彻底释放所有 GPU 图像与解码器。
class AcceleratedMultiFrameImageStreamCompleter extends ImageStreamCompleter {
  AcceleratedMultiFrameImageStreamCompleter({
    required Future<ui.Codec> codec,
    required this.scale,
    AnimatedLoopMode? loopMode,
    String? debugLabel,
    Stream<ImageChunkEvent>? chunkEvents,
    InformationCollector? informationCollector,
  }) : _informationCollector = informationCollector {
    this.debugLabel = debugLabel;
    _loopOverride = loopMode;
    _clock = AnimatedPlaybackClock();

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
  final _ready = Queue<ui.FrameInfo>();
  int _capacity = 1;
  bool _failed = false;
  bool _started = false;
  bool _isDecodingNext = false;
  int _consecutiveSkippedFrames = 0;
  int? _vsyncId;
  int _currentFrameDurationMs = 100;
  late final AnimatedLoopMode? _loopOverride;
  int? _frameLimit;
  int _framesDecoded = 0;
  bool _disposed = false;
  bool _finished = false;

  /// 是否已经播放到末帧（循环次数耗尽或单次播放结束）。
  bool get isFinished => _finished;

  void _stopVsync() {
    final id = _vsyncId;
    _vsyncId = null;
    if (id != null) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    _clock.resetClockAnchor();
  }

  void _onPlaybackActivity() {
    _stopVsync();
    if (!animatedPlaybackActive.value || _disposed || !hasListeners) return;
    _ensureVsyncRunning();
    unawaited(_prefetchNextFrame());
  }

  void _onSpeedChanged() {
    if (_disposed) return;
    final newSpeed = AnimatedPlaybackSpeedController.instance.speedNotifier.value;
    // 更新倍速并将积压余额限制在当前帧时长内，避免高倍速切低倍速惯性连跳，
    // 同时保留当前帧已播进度，不因减速误偷跑一帧，加速时在下一 VSync 立即生效。
    _clock.speed = newSpeed;
    if (_currentFrameDurationMs > 0) {
      _clock.limitLag(_currentFrameDurationMs);
    }
    if (!_started ||
        !animatedPlaybackActive.value ||
        !hasListeners ||
        _disposed ||
        _finished) {
      return;
    }
    if (_ready.isEmpty && _canDecode) {
      unawaited(_prefetchNextFrame());
    }
    _ensureVsyncRunning();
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
      _framesDecoded = 1;
      // 预解码预算每张约 12 MiB，超大帧只留一张，最多提前四帧。
      final bytes = firstFrame.image.width * firstFrame.image.height * 4;
      _capacity = ((12 * 1024 * 1024) ~/ bytes).clamp(1, 4);
      _emitFrame(firstFrame);
      if (_disposed) return;

      // 静态图：仅 1 帧，立刻释放 codec，零额外开销
      if (codec.frameCount <= 1) {
        _codec?.dispose();
        _codec = null;
        return;
      }

      _frameLimit =
          (_loopOverride ?? AnimatedPlaybackSpeedController.instance.loopMode)
              .frameLimit(codec.frameCount, codec.repetitionCount);
      _started = true;
      animatedPlaybackActive.addListener(_onPlaybackActivity);
      _onSpeedChanged();
      AnimatedPlaybackSpeedController.instance.speedNotifier.addListener(
        _onSpeedChanged,
      );
      _ensureVsyncRunning();
      unawaited(_prefetchNextFrame());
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
      ImageInfo(image: frame.image, scale: scale, debugLabel: debugLabel),
    );
  }

  bool get _canDecode {
    final codec = _codec;
    return !_failed &&
        codec != null &&
        codec.frameCount > 1 &&
        (_frameLimit == null || _framesDecoded < _frameLimit!);
  }

  Future<void> _prefetchNextFrame() async {
    if (!_started || _isDecodingNext || !_canDecode) return;
    _isDecodingNext = true;
    try {
      while (!_disposed &&
          animatedPlaybackActive.value &&
          hasListeners &&
          _canDecode &&
          _ready.length < _capacity) {
        final next = await _codec!.getNextFrame();
        if (_disposed) {
          next.image.dispose();
          return;
        }
        _framesDecoded++;
        // 单帧缓冲也能在两次刷新之间追帧。依次解码以保留透明合成，
        // 只省略过期画面的展示，有限循环的最后一帧必须保留。
        if (_ready.isEmpty &&
            _consecutiveSkippedFrames < kAnimatedMaxConsecutiveSkippedFrames &&
            hasListeners &&
            _canDecode &&
            _clock.skipExpired(
              _currentFrameDurationMs,
              AnimatedPlaybackClock.normalizeFrameDurationMs(
                next.duration.inMilliseconds,
              ),
            )) {
          next.image.dispose();
          _consecutiveSkippedFrames++;
          continue;
        }
        _consecutiveSkippedFrames = 0;
        _ready.addLast(next);
        _ensureVsyncRunning();
      }
    } catch (error) {
      _failed = true;
      if (!_disposed) debugPrint('动图解码中止: $error');
    } finally {
      _isDecodingNext = false;
    }
  }

  void _ensureVsyncRunning() {
    if (_disposed ||
        !animatedPlaybackActive.value ||
        !_started ||
        _vsyncId != null ||
        !hasListeners ||
        (_ready.isEmpty && !_canDecode)) {
      return;
    }
    _vsyncId = SchedulerBinding.instance.scheduleFrameCallback(_onVsync);
  }

  void _onVsync(Duration timestamp) {
    _vsyncId = null;
    if (_disposed || !animatedPlaybackActive.value || !hasListeners) {
      _clock.resetClockAnchor();
      return;
    }
    _clock.tick(timestamp);
    ui.FrameInfo? selected;
    var duration = _currentFrameDurationMs;
    while (_ready.isNotEmpty && _clock.consume(duration)) {
      selected?.image.dispose();
      selected = _ready.removeFirst();
      duration = AnimatedPlaybackClock.normalizeFrameDurationMs(
        selected.duration.inMilliseconds,
      );
    }
    // 限制持续过载时的追帧工作量，短暂缺帧保留媒体时间。
    if (_ready.isEmpty) _clock.limitLag(duration + 250);
    if (selected != null) _emitFrame(selected);
    if (_disposed || !hasListeners) return;
    if (_ready.isEmpty && !_canDecode && !_isDecodingNext && _codec != null) {
      _finished = true;
      return;
    }
    if (_ready.length < _capacity && _canDecode) {
      unawaited(_prefetchNextFrame());
    }
    _ensureVsyncRunning();
  }

  @override
  void addListener(ImageStreamListener listener) {
    final hadListeners = hasListeners;
    super.addListener(listener);
    if (!hadListeners &&
        hasListeners &&
        _codec != null &&
        _codec!.frameCount > 1) {
      _clock.resetClockAnchor();
      if (_ready.length < _capacity && !_isDecodingNext) {
        unawaited(_prefetchNextFrame());
      }
      _ensureVsyncRunning();
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _stopVsync();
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
    _stopVsync();
    if (_started) {
      animatedPlaybackActive.removeListener(_onPlaybackActivity);
      AnimatedPlaybackSpeedController.instance.speedNotifier.removeListener(
        _onSpeedChanged,
      );
    }
    _chunkSubscription?.cancel();
    _chunkSubscription = null;
    for (final frame in _ready) {
      frame.image.dispose();
    }
    _ready.clear();
    _codec?.dispose();
    _codec = null;
  }
}

/// 本地漫画与下载漫画共用解码和空文件缓存清理逻辑。
Future<ui.Codec> decodeReaderFile(
  File file,
  Object key,
  ImageDecoderCallback decode,
) async {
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
  if (!animated) {
    // 静态文件直接走原生目标尺寸解码，不经过 ResizeImage/decode 包装，
    // 避免双层 getTargetSize 断言；动图分支保持原有解码与调度逻辑不变。
    return ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (width, height) {
        final target = computeStaticDecodeDimensions(
          width: width,
          height: height,
        );
        return ui.TargetImageSize(width: target.width, height: target.height);
      },
    );
  }
  return decodeCodecWithAnimatedAcceleration(
    buffer: buffer,
    maybeAnimated: animated,
    fallbackDecode: decode,
  );
}

/// 支持动图降采样、预解码与实时倍速调节的本地文件 ImageProvider。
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
    return decodeReaderFile(file, key, decode);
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
