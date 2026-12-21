part of 'comic_reading_page.dart';

class ComicImage extends StatefulWidget {
  /// Modified from flutter Image
  ComicImage({
        required ImageProvider image,
        super.key,
        double scale = 1.0,
        this.semanticLabel,
        this.excludeFromSemantics = false,
        this.width,
        this.height,
        this.color,
        this.opacity,
        this.colorBlendMode,
        this.fit,
        this.alignment = Alignment.center,
        this.repeat = ImageRepeat.noRepeat,
        this.centerSlice,
        this.matchTextDirection = false,
        this.gaplessPlayback = false,
        this.filterQuality = FilterQuality.medium,
        this.isAntiAlias = false,
        this.errorBuilder,
        this.onInit,
        this.onDispose,
        this.viewportWindow,
        this.pageIndex,
        Map<String, String>? headers,
        int? cacheWidth,
        int? cacheHeight,
      }
  ): image = ResizeImage.resizeIfNeeded(cacheWidth, cacheHeight, image),
  assert(cacheWidth == null || cacheWidth > 0),
  assert(cacheHeight == null || cacheHeight > 0);

  final ImageProvider image;

  final String? semanticLabel;

  final bool excludeFromSemantics;

  final double? width;

  final double? height;

  final bool gaplessPlayback;

  final bool matchTextDirection;

  final Rect? centerSlice;

  final ImageRepeat repeat;

  final AlignmentGeometry alignment;

  final BoxFit? fit;

  final BlendMode? colorBlendMode;

  final FilterQuality filterQuality;

  final Animation<double>? opacity;

  final Color? color;

  final bool isAntiAlias;

  final Widget Function(
    BuildContext context,
    Object error,
    StackTrace? stackTrace,
    VoidCallback retry,
  )? errorBuilder;

  final void Function(State<ComicImage> state)? onInit;

  final void Function(State<ComicImage> state)? onDispose;

  /// 阅读器实时视口窗口：控制屏幕内全播、紧邻待命停播与远页释放。
  final ValueListenable<AnimatedViewportWindow>? viewportWindow;

  /// 当前页码（0-based），配合 [viewportWindow] 使用。
  final int? pageIndex;

  static void clear() => _ComicImageState.clear();

  @override
  State<ComicImage> createState() => _ComicImageState();
}

class _ComicImageState extends State<ComicImage> {
  ImageStream? _imageStream;
  ImageInfo? _imageInfo;
  /// 当前 [_imageInfo] 对应的图片提供者，避免切换图片时复用上一张静图的比例。
  ImageProvider? _imageInfoProvider;
  final ValueNotifier<ImageInfo?> _frameNotifier = ValueNotifier<ImageInfo?>(null);
  bool _isAnimated = false;
  /// 下载/解压进度通过 ValueNotifier 局部刷新进度环，避免每收到一个 chunk 就整卡 setState。
  final ValueNotifier<ImageChunkEvent?> _loadingProgress =
      ValueNotifier<ImageChunkEvent?>(null);
  bool _isListeningToStream = false;
  late bool _invertColors;
  int? _frameNumber;
  bool _wasSynchronouslyLoaded = false;
  late DisposableBuildContext<State<ComicImage>> _scrollAwareContext;
  Object? _lastException;
  ImageStreamCompleterHandle? _completerHandle;

  /// 已命中的本地动图文件路径；非空时完全走原生纹理，不再创建 Flutter ImageStream。
  String? _nativeAnimatedPath;

  /// 原生纹理创建失败后标记回退，避免反复探测。
  bool _nativeFallback = false;

  /// 探测代际令牌，用于丢弃过期的异步探测结果。
  int _nativeProbeToken = 0;

  /// 是否已在首帧回调后尝试过一次原生探测。
  bool _probedAfterFirstFrame = false;

  /// 正在等待 <0.5ms 的本地动图头探测结果，期间暂不启动 Flutter 流以避免双解码。
  bool _awaitingNativeProbe = false;

  static final Map<int, Size> _cache = {};

  static clear() => _cache.clear();

  @override
  void initState() {
    super.initState();
    _scrollAwareContext = DisposableBuildContext<State<ComicImage>>(this);
    widget.onInit?.call(this);
  }

  @override
  void dispose() {
    // 原生直通模式下可能从未创建过 ImageStream，因此不能断言其非空。
    _nativeProbeToken++;
    if (_imageStream != null) {
      _stopListeningToStream();
    }
    _completerHandle?.dispose();
    _scrollAwareContext.dispose();
    _replaceImage(info: null);
    _frameNotifier.dispose();
    _loadingProgress.dispose();
    widget.onDispose?.call(this);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    _updateInvertColors();
    _resolveImage();

    if (TickerMode.valuesOf(context).enabled) {
      _listenToStream();
    } else {
      _stopListeningToStream(keepStreamAlive: true);
    }

    super.didChangeDependencies();
  }

  @override
  void didUpdateWidget(ComicImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.image != oldWidget.image) {
      _nativeAnimatedPath = null;
      _nativeFallback = false;
      _probedAfterFirstFrame = false;
      _awaitingNativeProbe = false;
      _nativeProbeToken++;
      // 先彻底解绑旧图片流，避免新图原生探测期间旧流继续解码或回调旧帧。
      if (_isListeningToStream) {
        _stopListeningToStream();
      }
      _completerHandle?.dispose();
      _completerHandle = null;
      _imageStream = null;
      _resolveImage();
      if (!_awaitingNativeProbe &&
          _imageStream != null &&
          TickerMode.valuesOf(context).enabled) {
        _listenToStream();
      }
    }
  }

  @override
  void reassemble() {
    _resolveImage(); // in case the image cache was flushed
    super.reassemble();
  }

  void _updateInvertColors() {
    _invertColors = MediaQuery.maybeInvertColorsOf(context)
        ?? SemanticsBinding.instance.accessibilityFeatures.invertColors;
  }

  /// 判断图片提供者是否可能已经落盘为本地文件（用于提前启动原生探测）。
  bool _mayHaveLocalAnimatedFile(ImageProvider provider) {
    ImageProvider current = provider;
    while (current is ResizeImage) {
      current = current.imageProvider;
    }
    if (current is AcceleratedFileImage ||
        current is FileImage ||
        current is FileImageProvider) {
      return true;
    }
    if (current is StreamImageProvider) {
      try {
        return StreamImageProvider.lookupResolvedFilePath(current.key) != null;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  /// 异步探测当前图片是否可交给原生纹理播放。
  ///
  /// - [deferFlutterStream] 为 true 时，在探测完成前暂不启动 Flutter ImageStream，
  ///   命中动图则 0 次触发 Flutter 解码（彻底消灭首开双解码）；未命中再立即启动 Flutter 流。
  Future<void> _probeNativeAnimatedPath({bool deferFlutterStream = false}) async {
    if (_nativeFallback || _nativeAnimatedPath != null) {
      return;
    }

    final token = ++_nativeProbeToken;
    final supported = NativeAnimatedTextureBridge.isSupportedSync ||
        await NativeAnimatedTextureBridge.isSupported();
    if (!mounted || token != _nativeProbeToken) {
      return;
    }
    if (!supported) {
      if (deferFlutterStream && _awaitingNativeProbe) {
        _awaitingNativeProbe = false;
        _resolveFlutterImageStream();
        if (TickerMode.valuesOf(context).enabled) {
          _listenToStream();
        }
      }
      return;
    }

    final path = await resolveLocalAnimatedFilePath(widget.image);
    if (!mounted || token != _nativeProbeToken || _nativeFallback) {
      return;
    }

    if (path == null) {
      if (deferFlutterStream && _awaitingNativeProbe) {
        _awaitingNativeProbe = false;
        _resolveFlutterImageStream();
        if (TickerMode.valuesOf(context).enabled) {
          _listenToStream();
        }
      }
      return;
    }

    _awaitingNativeProbe = false;
    setState(() {
      _nativeAnimatedPath = path;
      _isAnimated = true;
      _loadingProgress.value = null;
      _lastException = null;
      // 原生纹理接管后释放上一张图片遗留的 Flutter 解码帧，避免长期多保留一帧。
      if (_imageInfo != null && _imageInfoProvider != widget.image) {
        _replaceImage(info: null);
      }
    });

    // 彻底释放 Flutter 动图 ui.Codec，停止双解码。
    _stopListeningToStream();
    _completerHandle?.dispose();
    _completerHandle = null;
  }

  void _resolveImage() {
    // 已命中本地动图文件：完全走原生纹理，不再创建 Flutter ImageStream。
    if (_nativeAnimatedPath != null) {
      return;
    }

    if (!_nativeFallback && _mayHaveLocalAnimatedFile(widget.image)) {
      // 先花 <0.5ms 探测文件头，确认不是动图再启动 Flutter 解码，彻底杜绝首开双解码。
      if (!_awaitingNativeProbe) {
        _awaitingNativeProbe = true;
        unawaited(_probeNativeAnimatedPath(deferFlutterStream: true));
      }
      return;
    }

    _resolveFlutterImageStream();
  }

  void _resolveFlutterImageStream() {
    if (!mounted || _nativeAnimatedPath != null) {
      return;
    }
    final ScrollAwareImageProvider provider = ScrollAwareImageProvider<Object>(
      context: _scrollAwareContext,
      imageProvider: widget.image,
    );
    final ImageStream newStream =
    provider.resolve(createLocalImageConfiguration(
      context,
      size: widget.width != null && widget.height != null ? Size(widget.width!, widget.height!) : null,
    ));
    _updateSourceStream(newStream);
  }

  ImageStreamListener? _imageStreamListener;
  ImageStreamListener _getListener({bool recreateListener = false}) {
    if(_imageStreamListener == null || recreateListener) {
      _lastException = null;
      _imageStreamListener = ImageStreamListener(
        _handleImageFrame,
        onChunk: _handleImageChunk,
        onError: (Object error, StackTrace? stackTrace) {
          setState(() {
            _lastException = error;
          });
        },
      );
    }
    return _imageStreamListener!;
  }

  void _handleImageFrame(ImageInfo imageInfo, bool synchronousCall) {
    final isFirstFrame = _frameNumber == null || _imageInfo == null;
    final becameAnimated = !_isAnimated && _frameNumber != null;
    _imageInfoProvider = widget.image;
    _replaceImage(info: imageInfo);
    _loadingProgress.value = null;
    _lastException = null;
    _frameNumber = _frameNumber == null ? 0 : _frameNumber! + 1;
    _wasSynchronouslyLoaded = _wasSynchronouslyLoaded | synchronousCall;
    if (becameAnimated) {
      _isAnimated = true;
    }

    // 首帧显示或首次确认为动图（需要绕过画质增强 Shader）时刷新结构，其余动图帧仅局部刷新 RawImage；
    // 同步回调发生在 build/didUpdateWidget/didChangeDependencies 期间，无需重复 setState。
    if (!synchronousCall && (isFirstFrame || becameAnimated) && mounted) {
      setState(() {});
    }

    // 在线首次下载或未解压 CBZ 落盘后，首帧之后立刻再探测一次，
    // 命中则无缝切入原生纹理并卸载 Flutter 解码器。
    if (_nativeAnimatedPath == null && !_nativeFallback && !_probedAfterFirstFrame) {
      _probedAfterFirstFrame = true;
      unawaited(_probeNativeAnimatedPath());
    }
  }

  void _handleImageChunk(ImageChunkEvent event) {
    // 仅更新进度容器，不触发整卡重建。
    _loadingProgress.value = event;
    if (_lastException != null) {
      _lastException = null;
    }
  }

  void _replaceImage({required ImageInfo? info}) {
    final ImageInfo? oldImageInfo = _imageInfo;
    SchedulerBinding.instance.addPostFrameCallback((_) => oldImageInfo?.dispose());
    _imageInfo = info;
    if (info == null) {
      _imageInfoProvider = null;
    }
    _frameNotifier.value = info;
  }

  // Updates _imageStream to newStream, and moves the stream listener
  // registration from the old stream to the new stream (if a listener was
  // registered).
  void _updateSourceStream(ImageStream newStream) {
    if (_imageStream?.key == newStream.key) {
      return;
    }

    if (_isListeningToStream) {
      _imageStream!.removeListener(_getListener());
    }

    if (!widget.gaplessPlayback) {
      _replaceImage(info: null);
    }

    _loadingProgress.value = null;
    _frameNumber = null;
    _isAnimated = false;
    _wasSynchronouslyLoaded = false;

    _imageStream = newStream;
    if (_isListeningToStream) {
      _imageStream!.addListener(_getListener());
    }
  }

  void _listenToStream() {
    if (_imageStream == null || _nativeAnimatedPath != null) {
      return;
    }

    if (_isListeningToStream) {
      return;
    }

    _imageStream!.addListener(_getListener());
    _completerHandle?.dispose();
    _completerHandle = null;

    _isListeningToStream = true;
  }

  /// Stops listening to the image stream, if this state object has attached a
  /// listener.
  ///
  /// If the listener from this state is the last listener on the stream, the
  /// stream will be disposed. To keep the stream alive, set `keepStreamAlive`
  /// to true, which create [ImageStreamCompleterHandle] to keep the completer
  /// alive and is compatible with the [TickerMode] being off.
  void _stopListeningToStream({bool keepStreamAlive = false}) {
    if (!_isListeningToStream) {
      return;
    }

    if (keepStreamAlive && _completerHandle == null && _imageStream?.completer != null) {
      _completerHandle = _imageStream!.completer!.keepAlive();
    }

    _imageStream!.removeListener(_getListener());
    _isListeningToStream = false;
  }

  void _retry() {
    setState(() {
      _loadingProgress.value = null;
      _lastException = null;
      _nativeAnimatedPath = null;
      _nativeFallback = false;
      _probedAfterFirstFrame = false;
      _awaitingNativeProbe = false;
      _nativeProbeToken++;
    });
    _resolveImage();
    _listenToStream();
  }

  @override
  Widget build(BuildContext context) {
    if (_lastException != null) {
      if (widget.errorBuilder != null) {
        return widget.errorBuilder!(
          context,
          _lastException!,
          null,
          _retry,
        );
      }
      // display error and retry button on screen
      return SizedBox(
        height: 300,
        child: Center(
          child: SizedBox(
            height: 300,
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: Text(_lastException.toString(), maxLines: 3,),
                  ),
                ),
                const SizedBox(height: 4,),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Listener(
                    onPointerDown: (details){
                      TapController.ignoreNextTap = true;
                      _retry();
                    },
                    child: const SizedBox(
                      width: 84,
                      height: 36,
                      child: Center(
                        child: Text("Retry", style: TextStyle(color: Colors.blue),),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16,),
              ],
            ),
          ),
        ),
      );
    }

    var width = widget.width??MediaQuery.of(context).size.width;
    double? height = widget.height;

    // 记录当前解码尺寸，供未指定高度的静图/Flutter 动图按实际比例展开。
    // 只接受当前图片提供者的解码结果，防止切换图片时把旧静图比例写入新图。
    final decodedInfo = _imageInfoProvider == widget.image ? _imageInfo : null;
    final decoded = decodedInfo?.image;
    if (decoded != null) {
      _cache[widget.image.hashCode] = Size(
        decoded.width.toDouble(),
        decoded.height.toDouble(),
      );
    }

    // 连续居中阅读的宽度约束模式：动图按真实长宽比铺满给定宽度，
    // 原生纹理由 handle 自身计算高度，不复用可能过期的静图缓存比例。
    final nativeContinuous = _nativeAnimatedPath != null &&
        widget.width != null &&
        widget.height == null;
    if (height == null && !nativeContinuous) {
      final size = _cache[widget.image.hashCode];
      if (size != null && size.width > 0 && size.height > 0) {
        // 连续阅读按真实比例展开：不得向上取整，否则 contain 居中会把
        // 不足 1 逻辑像素的余量分摊到上下，相邻页叠加后形成可见黑缝。
        height = width * size.height / size.width;
      }
    }
    final BoxFit? effectiveFit = widget.fit;
    final AlignmentGeometry effectiveAlignment = widget.alignment;

    var brightness = Theme.of(context).brightness;
    if(appdata.appSettings.useDarkBackground) {
      brightness = Brightness.dark;
    }

    // 本地动图直通原生纹理：不经过 Flutter 动图解码，零双解码开销。
    if (_nativeAnimatedPath != null) {
      return NativeAnimatedImageWidget(
        filePath: _nativeAnimatedPath!,
        width: width,
        height: height,
        fit: effectiveFit,
        alignment: effectiveAlignment,
        filterQuality: widget.filterQuality,
        semanticLabel: widget.semanticLabel,
        excludeFromSemantics: widget.excludeFromSemantics,
        viewportWindow: widget.viewportWindow,
        pageIndex: widget.pageIndex,
        onSizeResolved: (size) {
          _cache[widget.image.hashCode] = size;
        },
        onFallback: () {
          if (!mounted) return;
          setState(() {
            _nativeFallback = true;
            _nativeAnimatedPath = null;
            _isAnimated = false;
          });
          _resolveImage();
          if (TickerMode.valuesOf(context).enabled) {
            _listenToStream();
          }
        },
        placeholder: decodedInfo != null
            ? RawImage(
                image: decodedInfo.image,
                width: width,
                height: height,
                fit: effectiveFit,
                alignment: effectiveAlignment,
              )
            : null,
      );
    }

    if (_imageInfo != null) {
      Widget paint(ui.Image image, ImageInfo? info) => RawImage(
            // Do not clone the image, because RawImage is a stateless wrapper.
            // The image will be disposed by this state object when it is not needed
            // anymore, such as when it is unmounted or when the image stream pushes
            // a new image.
            image: image,
            debugImageLabel: info?.debugLabel,
            width: width,
            height: height,
            scale: info?.scale ?? 1.0,
            color: widget.color,
            opacity: widget.opacity,
            colorBlendMode: widget.colorBlendMode,
            fit: effectiveFit,
            alignment: effectiveAlignment,
            repeat: widget.repeat,
            centerSlice: widget.centerSlice,
            matchTextDirection: widget.matchTextDirection,
            invertColors: _invertColors,
            isAntiAlias: widget.isAntiAlias,
            filterQuality: widget.filterQuality,
          );

      final stripPlan = decoded == null
          ? null
          : computeLongImageStripPlan(
              width: decoded.width,
              height: decoded.height,
            );
      final canUseStrip = !_isAnimated &&
          stripPlan != null &&
          stripPlan.isLongImage &&
          widget.width != null &&
          widget.height == null &&
          effectiveFit == BoxFit.contain &&
          effectiveAlignment == Alignment.center &&
          height != null &&
          height.isFinite &&
          height > 0 &&
          widget.color == null &&
          widget.opacity == null &&
          widget.colorBlendMode == null &&
          widget.repeat == ImageRepeat.noRepeat &&
          widget.centerSlice == null &&
          !widget.matchTextDirection &&
          !widget.isAntiAlias &&
          !_invertColors &&
          !ImageEnhanceShader.instance.isEnabled;

      Widget result;
      if (canUseStrip) {
        result = ReaderStripImage(
          image: decoded!,
          width: width,
          height: height,
          filterQuality: widget.filterQuality,
        );
      } else {
        // 动图跳过画质增强 Shader（防止每帧离屏 GPU 重烘培），并通过 RepaintBoundary + ValueListenableBuilder 局部刷新
        result = RepaintBoundary(
          child: ValueListenableBuilder<ImageInfo?>(
            valueListenable: _frameNotifier,
            builder: (context, currentInfo, _) {
              final active = currentInfo ?? _imageInfo;
              if (active == null) return const SizedBox.shrink();
              if (!_isAnimated && ImageEnhanceShader.instance.isEnabled) {
                return EnhancedComicImage(
                  image: active.image,
                  builder: (img) => paint(img, active),
                );
              }
              return paint(active.image, active);
            },
          ),
        );
      }

      if (!widget.excludeFromSemantics) {
        result = Semantics(
          container: widget.semanticLabel != null,
          image: true,
          label: widget.semanticLabel ?? '',
          child: result,
        );
      }
      result = SizedBox(
        width: width,
        height: height,
        child: Align(
          alignment: effectiveAlignment,
          child: result,
        ),
      );
      return result;
    } else {
      // build progress
      return SizedBox(
        width: width,
        height: height??300,
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: ValueListenableBuilder<ImageChunkEvent?>(
              valueListenable: _loadingProgress,
              builder: (context, progress, _) {
                return CircularProgressIndicator(
                  backgroundColor: brightness == Brightness.dark
                      ? Colors.white24
                      : Colors.black12,
                  strokeWidth: 3,
                  value: (progress != null &&
                          progress.expectedTotalBytes != null &&
                          progress.expectedTotalBytes! != 0)
                      ? progress.cumulativeBytesLoaded /
                          progress.expectedTotalBytes!
                      : 0,
                );
              },
            ),
          ),
        ),
      );
    }
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder description) {
    super.debugFillProperties(description);
    description.add(DiagnosticsProperty<ImageStream>('stream', _imageStream));
    description.add(DiagnosticsProperty<ImageInfo>('pixels', _imageInfo));
    description.add(DiagnosticsProperty<ImageChunkEvent>(
        'loadingProgress', _loadingProgress.value));
    description.add(DiagnosticsProperty<int>('frameNumber', _frameNumber));
    description.add(DiagnosticsProperty<bool>('wasSynchronouslyLoaded', _wasSynchronouslyLoaded));
  }
}
