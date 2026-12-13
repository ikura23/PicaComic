part of 'components.dart';

class SmoothCustomScrollView extends StatelessWidget {
  const SmoothCustomScrollView(
      {super.key, required this.slivers, this.controller});

  final ScrollController? controller;

  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    return SmoothScrollProvider(
      controller: controller,
      builder: (context, controller, physics) {
        return CustomScrollView(
          controller: controller,
          physics: physics,
          slivers: slivers,
        );
      },
    );
  }
}

class SmoothScrollProvider extends StatefulWidget {
  const SmoothScrollProvider(
      {super.key, this.controller, required this.builder});

  final ScrollController? controller;

  final Widget Function(BuildContext, ScrollController, ScrollPhysics) builder;

  static bool get isMouseScroll => _SmoothScrollProviderState._isMouseScroll;

  @override
  State<SmoothScrollProvider> createState() => _SmoothScrollProviderState();
}

class _SmoothScrollProviderState extends State<SmoothScrollProvider> {
  late final ScrollController _controller;

  double? _futurePosition;

  static bool _isMouseScroll = App.isDesktop;

  @override
  void initState() {
    _controller = widget.controller ?? ScrollController();
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    if (App.isMacOS) {
      return widget.builder(
        context,
        _controller,
        const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      );
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (_isMouseScroll) {
          setState(() {
            _isMouseScroll = false;
          });
        }
      },
      onPointerSignal: (pointerSignal) {
        if (pointerSignal is PointerScrollEvent) {
          if (pointerSignal.kind == PointerDeviceKind.mouse &&
              !_isMouseScroll) {
            setState(() {
              _isMouseScroll = true;
            });
          }
          if (!_isMouseScroll) return;
          var currentLocation = _controller.position.pixels;
          _futurePosition ??= currentLocation;
          double k = (_futurePosition! - currentLocation).abs() / 1600 + 1;
          _futurePosition = _futurePosition! + pointerSignal.scrollDelta.dy * k;
          _futurePosition = _futurePosition!.clamp(
              _controller.position.minScrollExtent,
              _controller.position.maxScrollExtent);
          _controller.animateTo(_futurePosition!,
              duration: _fastAnimationDuration, curve: Curves.linear);
        }
      },
      child: widget.builder(
        context,
        _controller,
        _isMouseScroll
            ? const NeverScrollableScrollPhysics()
            : const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics()),
      ),
    );
  }
}

class AppScrollBar extends StatefulWidget {
  const AppScrollBar({
    super.key,
    required this.controller,
    required this.child,
    this.topPadding = 0,
    this.bottomPadding = 0,
  });

  final ScrollController controller;

  final Widget child;

  final double topPadding;

  final double bottomPadding;

  @override
  State<AppScrollBar> createState() => _AppScrollBarState();
}

class _AppScrollBarState extends State<AppScrollBar> {
  late final ScrollController _scrollController;

  double minExtent = 0;
  double maxExtent = 0;
  double position = 0;

  double viewHeight = 0;

  final _scrollIndicatorSize = App.isDesktop ? 44.0 : 56.0;
  static const double _edgeTouchWidth = 32.0;

  late final VerticalDragGestureRecognizer _dragGestureRecognizer;

  bool _isVisible = false;
  bool _isDragging = false;
  Timer? _hideTimer;
  DateTime _lastActivityAt = DateTime.now();
  static const _hideDuration = Duration(seconds: 2);

  /// Repaint signal for the thumb. The scroll listener fires on every scrolled
  /// frame; poking this rebuilds only the thumb subtree instead of setState on
  /// the whole scrollbar (which re-ran the LayoutBuilder and Stack each frame).
  final _thumbSignal = _RepaintSignal();

  @override
  void initState() {
    super.initState();
    _scrollController = widget.controller;
    _scrollController.addListener(onChanged);
    Future.microtask(onChanged);
    _dragGestureRecognizer = VerticalDragGestureRecognizer()
      ..onStart = (_) {
        _isDragging = true;
        _showScrollbar(holdOpen: true);
        _thumbSignal.notify();
      }
      ..onUpdate = onUpdate
      ..onEnd = (_) {
        _isDragging = false;
        _thumbSignal.notify();
        _scheduleHide();
      }
      ..onCancel = () {
        _isDragging = false;
        _thumbSignal.notify();
        _scheduleHide();
      };
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _scrollController.removeListener(onChanged);
    _dragGestureRecognizer.dispose();
    _thumbSignal.dispose();
    super.dispose();
  }

  /// [holdOpen] cancels the pending auto-hide, for hover/drag interactions
  /// that must keep the thumb visible until they end.
  void _showScrollbar({bool holdOpen = false}) {
    if (!_isVisible && mounted) {
      setState(() {
        _isVisible = true;
      });
    }
    if (holdOpen) {
      _hideTimer?.cancel();
      _hideTimer = null;
    }
  }

  /// Refreshes the auto-hide deadline. A single timer re-checks the deadline
  /// when it fires, instead of being cancelled and re-created on every scroll
  /// tick.
  void _scheduleHide() {
    if (_isDragging) return;
    _lastActivityAt = DateTime.now();
    _hideTimer ??= Timer(_hideDuration, _onHideTimeout);
  }

  void _onHideTimeout() {
    _hideTimer = null;
    if (!mounted || _isDragging) return;
    final idle = DateTime.now().difference(_lastActivityAt);
    if (idle < _hideDuration) {
      _hideTimer = Timer(_hideDuration - idle, _onHideTimeout);
      return;
    }
    if (_isVisible) {
      setState(() {
        _isVisible = false;
      });
    }
  }

  void _syncMetricsFromController() {
    if (_scrollController.positions.isEmpty) return;
    final pos = _scrollController.position;
    minExtent = pos.minScrollExtent;
    maxExtent = pos.maxScrollExtent;
    position = pos.pixels;
  }

  void _jumpToTrackDy(double localDy) {
    _syncMetricsFromController();
    final trackHeight = viewHeight - _scrollIndicatorSize;
    if (maxExtent - minExtent <= 0 || trackHeight <= 0) return;
    final ratio = ((localDy - _scrollIndicatorSize / 2) / trackHeight)
        .clamp(0.0, 1.0);
    final target = minExtent + ratio * (maxExtent - minExtent);
    _scrollController.jumpTo(target.clamp(minExtent, maxExtent));
  }

  void onUpdate(DragUpdateDetails details) {
    _syncMetricsFromController();
    final trackHeight = viewHeight - _scrollIndicatorSize;
    if (maxExtent - minExtent <= 0 ||
        trackHeight <= 0 ||
        details.primaryDelta == null) {
      return;
    }
    var offset = details.primaryDelta!;
    var positionOffset = offset / trackHeight * (maxExtent - minExtent);
    _scrollController.jumpTo(
      (position + positionOffset).clamp(minExtent, maxExtent),
    );
  }

  void onChanged() {
    if (_scrollController.positions.isEmpty) return;
    var pos = _scrollController.position;

    if (pos.minScrollExtent == minExtent &&
        pos.maxScrollExtent == maxExtent &&
        pos.pixels == position) {
      return;
    }
    minExtent = pos.minScrollExtent;
    maxExtent = pos.maxScrollExtent;
    position = pos.pixels;

    _thumbSignal.notify();
    if (maxExtent - minExtent > 80) {
      _showScrollbar();
      _scheduleHide();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constrains) {
        final effectiveBottom =
            widget.bottomPadding + MediaQuery.of(context).padding.bottom;
        var height =
            (constrains.maxHeight - widget.topPadding - effectiveBottom)
                .clamp(0.0, double.infinity);
        viewHeight = height;
        return Stack(
          children: [
            Positioned.fill(child: widget.child),
            // 右侧全高度边缘拖拽热区：无需先慢滑出滑块即可直接按住右侧快速定位
            if (height > _scrollIndicatorSize)
              Positioned(
                top: widget.topPadding,
                bottom: effectiveBottom,
                right: 0,
                width: _edgeTouchWidth,
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (event) {
                    _syncMetricsFromController();
                    if (maxExtent - minExtent <= 80) return;
                    // 若点击位置距离滑块较远，直接平滑定位到指尖处再进入拖动
                    final trackHeight = height - _scrollIndicatorSize;
                    if (trackHeight > 0) {
                      final thumbTop = (position - minExtent) /
                          (maxExtent - minExtent) *
                          trackHeight;
                      final dy = event.localPosition.dy;
                      if (dy < thumbTop - 12 ||
                          dy > thumbTop + _scrollIndicatorSize + 12) {
                        _jumpToTrackDy(dy);
                      }
                    }
                    _dragGestureRecognizer.addPointer(event);
                  },
                  child: const SizedBox.expand(),
                ),
              ),
            ListenableBuilder(
              listenable: _thumbSignal,
              builder: (context, _) {
                var scrollHeight = (maxExtent - minExtent);
                if (scrollHeight <= 80 || height <= _scrollIndicatorSize) {
                  return const SizedBox.shrink();
                }
                var top = ((position - minExtent) /
                        scrollHeight *
                        (height - _scrollIndicatorSize))
                    .clamp(0.0, height - _scrollIndicatorSize);
                final scheme = context.colorScheme;
                final thumbWidth = _isDragging ? 10.0 : 6.0;
                return Positioned(
                  top: top + widget.topPadding,
                  right: 3,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: (_isVisible || _isDragging) ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        width: thumbWidth,
                        height: _scrollIndicatorSize,
                        decoration: BoxDecoration(
                          color: _isDragging
                              ? scheme.primary.withValues(alpha: 0.92)
                              : scheme.onSurfaceVariant.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(thumbWidth),
                          boxShadow: _isDragging
                              ? [
                                  BoxShadow(
                                    color: scheme.shadow.withValues(alpha: 0.2),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ]
                              : null,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

/// A [ChangeNotifier] whose only job is exposing [notifyListeners] as a
/// public repaint signal for a scoped [ListenableBuilder].
class _RepaintSignal extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// A [SelectableText] that never scrolls independently, even when content
/// overflows. It should always be placed inside a parent scrollable widget
/// (e.g. CustomScrollView / ListView) so the text scrolls with the page.
Widget Function(BuildContext, EditableTextState)?
    _defaultSelectionContextMenuBuilder(
  Widget Function(BuildContext, EditableTextState)? builder,
) {
  if (builder != null) {
    return builder;
  }
  return (context, editableTextState) {
    return AdaptiveTextSelectionToolbar.editableText(
      editableTextState: editableTextState,
    );
  };
}

class NonScrollableSelectableText extends StatelessWidget {
  const NonScrollableSelectableText(
    this.data, {
    super.key,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.showCursor = false,
    this.autofocus = false,
    this.cursorWidth = 2.0,
    this.cursorHeight,
    this.cursorRadius,
    this.cursorColor,
    this.selectionHeightStyle = ui.BoxHeightStyle.tight,
    this.selectionWidthStyle = ui.BoxWidthStyle.tight,
    this.dragStartBehavior = DragStartBehavior.start,
    this.toolbarOptions,
    this.dataIsRequired = true,
    this.maxLines,
    this.semanticsLabel,
    this.textWidthBasis,
    this.onSelectionChanged,
    this.contextMenuBuilder,
  });

  final String data;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final bool showCursor;
  final bool autofocus;
  final double cursorWidth;
  final double? cursorHeight;
  final Radius? cursorRadius;
  final Color? cursorColor;
  final ui.BoxHeightStyle selectionHeightStyle;
  final ui.BoxWidthStyle selectionWidthStyle;
  final DragStartBehavior dragStartBehavior;
  final ToolbarOptions? toolbarOptions;
  final bool dataIsRequired;
  final int? maxLines;
  final String? semanticsLabel;
  final TextWidthBasis? textWidthBasis;
  final SelectionChangedCallback? onSelectionChanged;
  final Widget Function(BuildContext, EditableTextState)? contextMenuBuilder;

  @override
  Widget build(BuildContext context) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        scrollbars: false,
        physics: const NeverScrollableScrollPhysics(),
      ),
      child: SelectableText(
        data,
        style: style,
        strutStyle: strutStyle,
        textAlign: textAlign,
        textDirection: textDirection,
        showCursor: showCursor,
        autofocus: autofocus,
        cursorWidth: cursorWidth,
        cursorHeight: cursorHeight,
        cursorRadius: cursorRadius,
        cursorColor: cursorColor,
        selectionHeightStyle: selectionHeightStyle,
        selectionWidthStyle: selectionWidthStyle,
        dragStartBehavior: dragStartBehavior,
        toolbarOptions: toolbarOptions,
        maxLines: maxLines,
        semanticsLabel: semanticsLabel,
        textWidthBasis: textWidthBasis,
        onSelectionChanged: onSelectionChanged,
        contextMenuBuilder:
            _defaultSelectionContextMenuBuilder(contextMenuBuilder),
      ),
    );
  }
}

/// A [SelectableText.rich] that never scrolls independently.
class NonScrollableSelectableRichText extends StatelessWidget {
  const NonScrollableSelectableRichText(
    this.textSpan, {
    super.key,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.showCursor = false,
    this.autofocus = false,
    this.cursorWidth = 2.0,
    this.cursorHeight,
    this.cursorRadius,
    this.cursorColor,
    this.selectionHeightStyle = ui.BoxHeightStyle.tight,
    this.selectionWidthStyle = ui.BoxWidthStyle.tight,
    this.dragStartBehavior = DragStartBehavior.start,
    this.toolbarOptions,
    this.maxLines,
    this.semanticsLabel,
    this.textWidthBasis,
    this.onSelectionChanged,
    this.contextMenuBuilder,
  });

  final TextSpan textSpan;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final bool showCursor;
  final bool autofocus;
  final double cursorWidth;
  final double? cursorHeight;
  final Radius? cursorRadius;
  final Color? cursorColor;
  final ui.BoxHeightStyle selectionHeightStyle;
  final ui.BoxWidthStyle selectionWidthStyle;
  final DragStartBehavior dragStartBehavior;
  final ToolbarOptions? toolbarOptions;
  final int? maxLines;
  final String? semanticsLabel;
  final TextWidthBasis? textWidthBasis;
  final SelectionChangedCallback? onSelectionChanged;
  final Widget Function(BuildContext, EditableTextState)? contextMenuBuilder;

  @override
  Widget build(BuildContext context) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        scrollbars: false,
        physics: const NeverScrollableScrollPhysics(),
      ),
      child: SelectableText.rich(
        textSpan,
        style: style,
        strutStyle: strutStyle,
        textAlign: textAlign,
        textDirection: textDirection,
        showCursor: showCursor,
        autofocus: autofocus,
        cursorWidth: cursorWidth,
        cursorHeight: cursorHeight,
        cursorRadius: cursorRadius,
        cursorColor: cursorColor,
        selectionHeightStyle: selectionHeightStyle,
        selectionWidthStyle: selectionWidthStyle,
        dragStartBehavior: dragStartBehavior,
        toolbarOptions: toolbarOptions,
        maxLines: maxLines,
        semanticsLabel: semanticsLabel,
        textWidthBasis: textWidthBasis,
        onSelectionChanged: onSelectionChanged,
        contextMenuBuilder:
            _defaultSelectionContextMenuBuilder(contextMenuBuilder),
      ),
    );
  }
}
