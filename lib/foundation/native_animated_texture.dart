import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/image_loader/file_image_loader.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/network/download.dart';

/// 阅读器动图视口窗口状态：
///
/// - [playingPages]：当前屏幕内实际可见的全部页码（支持同屏 1~3 张全部流畅播放）；
/// - [residentPages]：保留原生纹理驻留的页码（可见页 + 上一张 + 紧邻后一张，
///   非可见驻留页保持首帧静止、0% 后台解码占用，窗口外的远页立即释放）。
@immutable
class AnimatedViewportWindow {
  const AnimatedViewportWindow({
    required this.playingPages,
    required this.residentPages,
  });

  /// 根据当前屏幕上可见的页码集合构造窗口（向上保留 1 页，向下预留 1 页）。
  factory AnimatedViewportWindow.fromVisible(
    Iterable<int> visiblePages, {
    required int totalPages,
    int preloadBefore = 1,
    int preloadAfter = 1,
  }) {
    if (totalPages <= 0) {
      return const AnimatedViewportWindow(
        playingPages: <int>{},
        residentPages: <int>{},
      );
    }
    final playing = <int>{};
    int? minPage;
    int? maxPage;
    for (final p in visiblePages) {
      if (p < 0 || p >= totalPages) continue;
      playing.add(p);
      if (minPage == null || p < minPage) minPage = p;
      if (maxPage == null || p > maxPage) maxPage = p;
    }
    if (minPage == null || maxPage == null) {
      return const AnimatedViewportWindow(
        playingPages: <int>{},
        residentPages: <int>{},
      );
    }
    final resident = <int>{};
    final start = (minPage - preloadBefore).clamp(0, totalPages - 1);
    final end = (maxPage + preloadAfter).clamp(0, totalPages - 1);
    for (int i = start; i <= end; i++) {
      resident.add(i);
    }
    return AnimatedViewportWindow(
      playingPages: Set<int>.unmodifiable(playing),
      residentPages: Set<int>.unmodifiable(resident),
    );
  }

  final Set<int> playingPages;
  final Set<int> residentPages;

  bool isPlaying(int pageIndex) => playingPages.contains(pageIndex);

  bool isResident(int pageIndex) => residentPages.contains(pageIndex);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AnimatedViewportWindow &&
        setEquals(other.playingPages, playingPages) &&
        setEquals(other.residentPages, residentPages);
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAllUnordered(playingPages),
        Object.hashAllUnordered(residentPages),
      );
}

/// 原生动图纹理句柄：描述一个由 Android 原生层创建的纹理及其尺寸信息。
@immutable
class NativeAnimatedTextureHandle {
  const NativeAnimatedTextureHandle({
    required this.textureId,
    required this.width,
    required this.height,
    required this.decodeWidth,
    required this.decodeHeight,
  });

  /// 原生纹理 ID，供 [Texture] 组件使用。
  final int textureId;

  /// 图片显示宽度（逻辑像素）。
  final int width;

  /// 图片显示高度（逻辑像素）。
  final int height;

  /// 原生解码宽度（物理像素）。
  final int decodeWidth;

  /// 原生解码高度（物理像素）。
  final int decodeHeight;
}

/// 与 Android 原生动图纹理播放器通信的桥接层。
///
/// 所有平台调用都做了异常兜底，失败时静默降级，绝不向上抛异常。
class NativeAnimatedTextureBridge {
  /// 原生通道名称。
  static const MethodChannel channel = MethodChannel(
    'com.ikura.picacomic/animated_texture',
  );

  static bool? _supportedCache;
  static Future<bool>? _supportedFuture;

  /// 供单元测试覆盖支持态；非 Android 桌面环境可借此模拟 Android 能力。
  @visibleForTesting
  static bool? debugOverrideSupported;

  /// 同步读取当前是否支持原生动图纹理（未探测前默认为 false）。
  static bool get isSupportedSync =>
      debugOverrideSupported ?? (_supportedCache ?? false);

  /// 探测当前平台是否支持原生动图纹理，结果会被缓存。
  static Future<bool> isSupported() {
    final override = debugOverrideSupported;
    if (override != null) {
      return Future<bool>.value(override);
    }
    if (!Platform.isAndroid) {
      _supportedCache = false;
      return Future<bool>.value(false);
    }
    final cached = _supportedCache;
    if (cached != null) {
      return Future<bool>.value(cached);
    }
    final pending = _supportedFuture;
    if (pending != null) {
      return pending;
    }
    final future = _querySupported();
    _supportedFuture = future;
    return future;
  }

  static Future<bool> _querySupported() async {
    var supported = false;
    try {
      supported = await channel.invokeMethod<bool>('isSupported') ?? false;
    } catch (_) {
      // 平台通道不可用时按不支持处理。
      supported = false;
    }
    _supportedCache = supported;
    _supportedFuture = null;
    return supported;
  }

  /// 重置所有缓存状态，仅供测试使用。
  @visibleForTesting
  static void resetForTest() {
    _supportedCache = null;
    _supportedFuture = null;
    debugOverrideSupported = null;
  }

  /// 创建一个原生动图纹理，失败时返回 null。
  static Future<NativeAnimatedTextureHandle?> create({
    required String filePath,
    required int maxDimension,
    required double speed,
    required AnimatedLoopMode loopMode,
    required bool playing,
  }) async {
    try {
      final result = await channel
          .invokeMapMethod<String, dynamic>('create', <String, dynamic>{
            'filePath': filePath,
            'maxDimension': maxDimension,
            'speed': speed,
            'loopMode': loopMode.name,
            'playing': playing,
          });
      if (result == null) {
        return null;
      }
      final textureId = result['textureId'];
      final width = result['width'];
      final height = result['height'];
      final decodeWidth = result['decodeWidth'];
      final decodeHeight = result['decodeHeight'];
      if (textureId is! int ||
          width is! int ||
          height is! int ||
          decodeWidth is! int ||
          decodeHeight is! int) {
        return null;
      }
      if (textureId < 0 || width <= 0 || height <= 0) {
        return null;
      }
      return NativeAnimatedTextureHandle(
        textureId: textureId,
        width: width,
        height: height,
        decodeWidth: decodeWidth,
        decodeHeight: decodeHeight,
      );
    } catch (_) {
      return null;
    }
  }

  /// 更新指定纹理的播放状态、倍速或循环方式。
  static Future<void> update(
    int textureId, {
    bool? playing,
    double? speed,
    AnimatedLoopMode? loopMode,
  }) async {
    final args = <String, dynamic>{'textureId': textureId};
    if (playing != null) {
      args['playing'] = playing;
    }
    if (speed != null) {
      args['speed'] = speed;
    }
    if (loopMode != null) {
      args['loopMode'] = loopMode.name;
    }
    try {
      await channel.invokeMethod<void>('update', args);
    } catch (_) {
      // 原生侧异常不应影响界面。
    }
  }

  /// 销毁指定纹理。
  static Future<void> dispose(int textureId) async {
    try {
      await channel.invokeMethod<void>('dispose', <String, dynamic>{
        'textureId': textureId,
      });
    } catch (_) {
      // 原生侧异常不应影响界面。
    }
  }

  /// 销毁全部原生动图纹理。
  static Future<void> disposeAll() async {
    try {
      await channel.invokeMethod<void>('disposeAll');
    } catch (_) {
      // 原生侧异常不应影响界面。
    }
  }
}

/// 统一探测图片提供者对应的本地动图文件路径。
///
/// 仅当文件存在且确实为动图（GIF / Animated WebP）时返回路径，否则返回 null。
Future<String?> resolveLocalAnimatedFilePath(ImageProvider provider) async {
  ImageProvider current = provider;
  while (current is ResizeImage) {
    current = current.imageProvider;
  }

  String? path;

  if (current is AcceleratedFileImage) {
    path = current.file.path;
  } else if (current is FileImage) {
    path = current.file.path;
  } else if (current is FileImageProvider) {
    try {
      final f = await DownloadManager()
          .getImageAsync(current.id, current.ep, current.index);
      path = f.path;
    } catch (_) {
      path = null;
    }
  } else if (current is StreamImageProvider) {
    try {
      path = StreamImageProvider.lookupResolvedFilePath(current.key) ??
          await CacheManager().findCache(current.key);
    } catch (_) {
      path = null;
    }
  }

  if (path == null || path.isEmpty) {
    return null;
  }

  try {
    final file = File(path);
    if (!file.existsSync()) {
      return null;
    }
    if (!await isAnimatedImageFile(file)) {
      return null;
    }
    return path;
  } catch (_) {
    return null;
  }
}

/// 使用原生纹理播放动图的组件，排版与 `ComicImage` 保持一致。
class NativeAnimatedImageWidget extends StatefulWidget {
  const NativeAnimatedImageWidget({
    super.key,
    required this.filePath,
    this.width,
    this.height,
    this.fit,
    this.alignment = Alignment.center,
    this.filterQuality = FilterQuality.medium,
    this.semanticLabel,
    this.excludeFromSemantics = false,
    this.onSizeResolved,
    this.onFallback,
    this.placeholder,
    this.viewportWindow,
    this.pageIndex,
  });

  /// 本地动图文件路径。
  final String filePath;

  final double? width;
  final double? height;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final FilterQuality filterQuality;
  final String? semanticLabel;
  final bool excludeFromSemantics;

  /// 原生纹理尺寸解析完成后的回调。
  final ValueChanged<Size>? onSizeResolved;

  /// 原生纹理创建失败时的回调，调用方应回退到普通图片渲染。
  final VoidCallback? onFallback;

  /// 纹理创建期间的占位组件。
  final Widget? placeholder;

  /// 阅读器实时视口窗口：离屏时自动停播，滑出驻留窗口立即释放原生内存。
  final ValueListenable<AnimatedViewportWindow>? viewportWindow;

  /// 当前页码（0-based），配合 [viewportWindow] 精确控制播放与驻留。
  final int? pageIndex;

  @override
  State<NativeAnimatedImageWidget> createState() =>
      _NativeAnimatedImageWidgetState();
}

class _NativeAnimatedImageWidgetState extends State<NativeAnimatedImageWidget> {
  NativeAnimatedTextureHandle? _handle;
  int _requestToken = 0;
  /// 当前在途的原生 create 令牌；同一时刻只允许一个 create，
  /// 避免快速翻页/视口抖动时为同一页重复创建原生解码会话。
  int? _activeCreateToken;
  bool _tickerEnabled = true;
  bool _dependenciesReady = false;
  int _maxDimension = 1080;

  ValueNotifier<double> get _speedNotifier =>
      AnimatedPlaybackSpeedController.instance.speedNotifier;

  bool get _isResidentInViewport {
    final notifier = widget.viewportWindow;
    final idx = widget.pageIndex;
    if (notifier == null || idx == null) return true;
    final window = notifier.value;
    if (window.residentPages.isEmpty) return true;
    return window.isResident(idx);
  }

  bool get _isPlayingInViewport {
    final notifier = widget.viewportWindow;
    final idx = widget.pageIndex;
    if (notifier == null || idx == null) return true;
    final window = notifier.value;
    if (window.playingPages.isEmpty) return true;
    return window.isPlaying(idx);
  }

  bool get _effectivePlaying =>
      _tickerEnabled && animatedPlaybackActive.value && _isPlayingInViewport;

  @override
  void initState() {
    super.initState();
    _speedNotifier.addListener(_onSpeedChanged);
    animatedPlaybackActive.addListener(_onPlaybackActiveChanged);
    widget.viewportWindow?.addListener(_onViewportChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final mediaSize = MediaQuery.sizeOf(context);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);

    // 按「屏幕显示宽度」与「屏幕短边」的较小值智能降采样：
    // 手机端上限收紧到 1440（与 EhViewer 保持一致），像素面积相比 2048
    // 减少约 2.5 倍，解码耗时与零拷贝带宽压力随之骤降，画面依然清晰锐利。
    final screenWidthPx = mediaSize.width * devicePixelRatio;
    final screenShortSidePx =
        (mediaSize.width < mediaSize.height ? mediaSize.width : mediaSize.height) *
            devicePixelRatio;
    final referencePx =
        screenWidthPx < screenShortSidePx ? screenWidthPx : screenShortSidePx;
    _maxDimension = referencePx.round().clamp(1080, 1440);

    if (!_dependenciesReady) {
      _dependenciesReady = true;
      _tickerEnabled = tickerEnabled;
      if (_isResidentInViewport) {
        unawaited(_createTexture());
      }
      return;
    }

    if (_tickerEnabled != tickerEnabled) {
      _tickerEnabled = tickerEnabled;
      _syncPlaying();
    }
  }

  @override
  void didUpdateWidget(covariant NativeAnimatedImageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewportWindow != widget.viewportWindow) {
      oldWidget.viewportWindow?.removeListener(_onViewportChanged);
      widget.viewportWindow?.addListener(_onViewportChanged);
    }
    if (oldWidget.filePath != widget.filePath) {
      // didUpdateWidget 之后框架立即 build，无需同步触发多余 setState。
      _releaseHandle(rebuild: false);
      if (_isResidentInViewport) {
        unawaited(_createTexture());
      }
    } else if (oldWidget.pageIndex != widget.pageIndex ||
        oldWidget.viewportWindow != widget.viewportWindow) {
      _onViewportChanged();
    }
  }

  void _releaseHandle({required bool rebuild}) {
    final oldHandle = _handle;
    _cancelPendingCreate();
    _handle = null;
    if (oldHandle != null) {
      unawaited(NativeAnimatedTextureBridge.dispose(oldHandle.textureId));
    }
    if (rebuild && mounted) {
      setState(() {});
    }
  }

  void _onViewportChanged() {
    if (!mounted || !_dependenciesReady) return;
    if (!_isResidentInViewport) {
      // 已滑出驻留窗口：立刻释放原生纹理与后台解码线程，压低内存和线程数
      if (_handle != null) {
        _releaseHandle(rebuild: true);
      } else {
        _cancelPendingCreate();
      }
      return;
    }
    if (_handle == null) {
      unawaited(_createTexture());
    } else {
      _syncPlaying();
    }
  }

  void _onSpeedChanged() {
    _syncPlaying();
  }

  void _onPlaybackActiveChanged() {
    _syncPlaying();
  }

  void _syncPlaying() {
    final handle = _handle;
    if (handle == null) {
      return;
    }
    unawaited(
      NativeAnimatedTextureBridge.update(
        handle.textureId,
        playing: _effectivePlaying,
        speed: _speedNotifier.value,
        loopMode: AnimatedPlaybackSpeedController.instance.loopMode,
      ),
    );
  }

  Future<void> _createTexture() async {
    if (_activeCreateToken != null) {
      return;
    }
    final token = ++_requestToken;
    _activeCreateToken = token;
    final filePath = widget.filePath;
    NativeAnimatedTextureHandle? handle;
    try {
      handle = await NativeAnimatedTextureBridge.create(
        filePath: filePath,
        maxDimension: _maxDimension,
        speed: _speedNotifier.value,
        loopMode: AnimatedPlaybackSpeedController.instance.loopMode,
        playing: _effectivePlaying,
      );
    } finally {
      if (_activeCreateToken == token) {
        _activeCreateToken = null;
      }
    }

    if (!mounted || token != _requestToken || !_isResidentInViewport) {
      if (handle != null) {
        unawaited(NativeAnimatedTextureBridge.dispose(handle.textureId));
      }
      return;
    }

    if (handle == null) {
      widget.onFallback?.call();
      return;
    }

    widget.onSizeResolved?.call(
      Size(handle.width.toDouble(), handle.height.toDouble()),
    );
    setState(() {
      _handle = handle;
    });
    // 创建期间视口可见态或倍速可能已变化，创建完立即补同步一次
    _syncPlaying();
  }

  /// 作废所有在途 create 请求，并允许后续重新发起新的创建。
  void _cancelPendingCreate() {
    _requestToken++;
    _activeCreateToken = null;
  }

  @override
  void dispose() {
    _speedNotifier.removeListener(_onSpeedChanged);
    animatedPlaybackActive.removeListener(_onPlaybackActiveChanged);
    widget.viewportWindow?.removeListener(_onViewportChanged);
    _cancelPendingCreate();
    final handle = _handle;
    _handle = null;
    if (handle != null) {
      unawaited(NativeAnimatedTextureBridge.dispose(handle.textureId));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final handle = _handle;

    if (handle == null) {
      return widget.placeholder ??
          SizedBox(width: widget.width, height: widget.height ?? 300);
    }

    Widget result = RepaintBoundary(
      child: FittedBox(
        fit: widget.fit ?? BoxFit.contain,
        alignment: widget.alignment,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: handle.width.toDouble(),
          height: handle.height.toDouble(),
          child: Texture(
            textureId: handle.textureId,
            filterQuality: widget.filterQuality,
          ),
        ),
      ),
    );

    if (!widget.excludeFromSemantics) {
      result = Semantics(
        image: true,
        label: widget.semanticLabel,
        child: result,
      );
    }

    final resolvedWidth = widget.width;
    final resolvedHeight = widget.height ??
        (resolvedWidth != null && handle.width > 0
            // 与 Flutter 路径保持一致：按原始比例返回精确高度，避免向上取整
            // 在 contain 居中时留下上下缝隙并在连续阅读中累积成黑边。
            ? resolvedWidth * handle.height / handle.width
            : null);
    final fillGivenWidth = widget.height == null &&
        resolvedWidth != null &&
        resolvedHeight != null;

    return SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: fillGivenWidth
          ? result
          : Align(
              alignment: widget.alignment,
              child: result,
            ),
    );
  }
}
