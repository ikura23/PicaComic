part of 'comic_reading_page.dart';

const _kMaxTapOffset = 4.0;

/// Control scroll when readingMethod is [ReadingMethod.topToBottomContinuously]
/// and the image has been enlarge
class ScrollManager {
  ComicReadingPageLogic logic;

  ScrollManager(this.logic);

  Offset? tapLocation;

  int? startTime;

  Offset? moveOffset;

  int get fingers => TapController.fingers;

  void tapDown(PointerDownEvent details) {
    moveOffset = Offset.zero;
    startTime = DateTime.now().millisecondsSinceEpoch;
    var logic = StateController.find<ComicReadingPageLogic>();
    var temp = logic.noScroll;
    logic.noScroll = fingers >= 2;
    if (temp != logic.noScroll) {
      logic.update();
    }
  }

  void tapUp(PointerUpEvent details) {
    var logic = StateController.find<ComicReadingPageLogic>();
    var temp = logic.noScroll;
    logic.noScroll = fingers >= 2;
    if (temp != logic.noScroll) {
      logic.update();
    }
    tapLocation = null;

    if (moveOffset != null && moveOffset != Offset.zero && startTime != null) {
      if (moveOffset!.dx * moveOffset!.dx + moveOffset!.dy * moveOffset!.dy >
          400) {
        final elapsedMs =
            (DateTime.now().millisecondsSinceEpoch - startTime!).clamp(1, 60000);
        final offset = moveOffset! / elapsedMs.toDouble() * 100;
        final controller = logic.activePhotoViewController;
        if (controller != null && offset.isFinite) {
          controller.animatePosition
              ?.call(controller.position, controller.position + offset);
        }
      }
    }
    moveOffset = null;
    startTime = null;
  }

  /// handle pointer move event
  void addOffset(Offset value) {
    final controller = logic.activePhotoViewController;
    if (controller == null) return;
    final scale = controller.scale ?? 1.0;
    if ((scale - 1.0).abs() < 0.01) {
      // 未放大时列表自身负责滚动, 到达章节边界后继续拖动则直接切章。
      if (value.dy < 0 && logic.isAtChapterEnd) {
        logic.jumpToNextChapter();
      } else if (value.dy > 0 && logic.isAtChapterStart) {
        logic.jumpToLastChapter(jumpToLast: true);
      }
      return;
    }
    if (moveOffset != null) {
      moveOffset = moveOffset! + value;
    }
    final scroll = logic.scrollController;
    var adjusted = value;
    if (scroll.hasClients) {
      final pos = scroll.position;
      final offset = pos.pixels;
      final maxExtent = pos.maxScrollExtent;
      final minExtent = pos.minScrollExtent;
      // 列表可滚动时由列表消费纵向位移；放大后仅在列表到达边界时做纵向微调，
      // 并按剩余可滚动距离钳制，避免在边界处继续拖动导致图片飞出屏幕。
      final canScrollList = maxExtent > minExtent;
      if (!canScrollList) {
        adjusted = Offset(value.dx, 0);
      } else if (value.dy > 0) {
        final remaining = (offset - minExtent).clamp(0.0, double.infinity);
        final dy = value.dy > remaining ? remaining : 0.0;
        adjusted = Offset(value.dx, dy);
      } else if (value.dy < 0) {
        final remaining = (maxExtent - offset).clamp(0.0, double.infinity);
        final dy = -value.dy > remaining ? -remaining : 0.0;
        adjusted = Offset(value.dx, dy);
      } else {
        adjusted = Offset(value.dx, 0);
      }
    }
    final next = controller.position + adjusted;
    if (!next.dx.isFinite || !next.dy.isFinite) {
      return;
    }
    controller.updateMultiple(position: next);
  }
}

class _TapDownPointer {
  int id;
  Offset offset;

  double getDistance() {
    return offset.dx * offset.dx + offset.dy * offset.dy;
  }

  _TapDownPointer(this.id) : offset = const Offset(0, 0);
}

class TapController {
  static Offset? _tapOffset;

  static DateTime lastScrollTime = DateTime(2023);

  static bool ignoreNextTap = false;

  static _TapDownPointer? _tapDownPointer;

  static void Function(PointerUpEvent event)? onTapUpReplacement;

  /// 当前活跃触点集合。用集合而非计数，根治多指/系统手势中断导致
  /// pointer cancel 漏发时 `fingers` 计数漂移、`noScroll` 永久卡死的问题。
  static final Set<int> _activePointers = <int>{};

  /// 当前按下的活跃触点数。
  static int get fingers => _activePointers.length;

  /// 兜底复位所有触点状态（退出阅读器/手势异常中断时调用）。
  static void resetPointers() {
    _activePointers.clear();
  }

  /// 仅供单测注入活跃触点。
  static void debugMarkPointerDown(int pointer) {
    _activePointers.add(pointer);
  }

  /// 仅供单测注入触点抬起/取消。
  static void debugMarkPointerUp(int pointer) {
    _activePointers.remove(pointer);
  }

  static void onTapCancel(PointerCancelEvent event) {
    _activePointers.remove(event.pointer);
  }

  static void onTapDown(PointerDownEvent event) {
    if (event.buttons == kSecondaryMouseButton) {
      handleSecondaryTapUp(event);
      return;
    }
    _activePointers.add(event.pointer);
    if (ignoreNextTap) {
      ignoreNextTap = false;
      return;
    }
    var logic = StateController.find<ComicReadingPageLogic>();

    if (!logic.tools) {
      // 长按 420ms 静默弹出底部操作浮框（保存/分享/收藏/重载单图），全程不震动
      _longPressTimer?.cancel();
      _tapDownPointer = _TapDownPointer(event.pointer);
      _longPressTimer = Timer(const Duration(milliseconds: 420), () {
        if (event.pointer == _tapDownPointer?.id && fingers == 1) {
          _tapDownPointer = null;
          _tapOffset = null;
          onTapUpReplacement = (_) {};
          logic.onLongPressPage?.call();
        }
      });
    }

    if (appdata.settings[9] == "4") {
      logic.scrollManager!.tapDown(event);
    }

    if (logic.tools &&
        (event.position.dy <
                MediaQuery.of(App.globalContext!).padding.top + 56 ||
            MediaQuery.of(App.globalContext!).size.height - event.position.dy <
                148 + MediaQuery.of(App.globalContext!).padding.bottom)) {
      return;
    }

    if (event.buttons == kSecondaryMouseButton) {
      if (logic.showSettings) {
        logic.showSettings = false;
        logic.update();
        return;
      }
      logic.tools = !logic.tools;
      logic.update();
      _setReaderSystemUi(showBars: logic.tools);
      return;
    }

    if (!logic.scrollController.hasClients) {
      _tapOffset = event.position;
    } else if (logic.scrollController.hasClients &&
        (DateTime.now() - lastScrollTime).inMilliseconds > 50) {
      _tapOffset = event.position;
    }
  }

  static Timer? _longPressTimer;

  static void Function(PointerUpEvent detail)? _doubleClickRecognizer;

  /// 退出阅读器时清理静态触摸状态与长按定时器。
  static void reset() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _tapDownPointer = null;
    _tapOffset = null;
    _doubleClickRecognizer = null;
    onTapUpReplacement = null;
    _activePointers.clear();
    ignoreNextTap = false;
  }

  static void handleSecondaryTapUp(PointerDownEvent detail) {
    var logic = StateController.find<ComicReadingPageLogic>();
    showMenu(
        context: App.globalContext!,
        position: RelativeRect.fromLTRB(detail.position.dx, detail.position.dy,
            detail.position.dx, detail.position.dy),
        items: [
          PopupMenuItem(
            child: Text("设置".tl),
            onTap: () => showSettings(App.globalContext!),
          ),
          if (App.isWindows)
            PopupMenuItem(
              onTap: logic.fullscreen,
              child: Text("全屏".tl),
            ),
          PopupMenuItem(
            child: Text("退出".tl),
            onTap: () => App.globalBack(),
          ),
          if (logic.data.hasEp)
            PopupMenuItem(
              onTap: logic.openEpsView,
              child: Text("章节".tl),
            ),
        ]);
  }

  static void onTapUp(PointerUpEvent detail) async {
    _activePointers.remove(detail.pointer);
    _longPressTimer?.cancel();
    _longPressTimer = null;
    if (onTapUpReplacement != null) {
      onTapUpReplacement!(detail);
      onTapUpReplacement = null;
      return;
    }

    var logic = StateController.find<ComicReadingPageLogic>();

    _tapDownPointer = null;

    if (appdata.settings[9] == "4") {
      logic.scrollManager?.tapUp(detail);
    }

    if (_tapOffset != null) {
      var distance = (detail.position - _tapOffset!).distanceSquared;
      if (distance > _kMaxTapOffset || distance < -_kMaxTapOffset) {
        return;
      }
      _tapOffset = null;
    } else {
      return;
    }

    if (appdata.settings[49] == "1") {
      if (_doubleClickRecognizer == null) {
        bool flag = false;
        _doubleClickRecognizer = (another) {
          var d = detail.delta - another.delta;
          if (d.dx.abs() < 30 && d.dy.abs() < 30) {
            flag = true;
          }
        };
        await Future.delayed(const Duration(milliseconds: 200));
        _doubleClickRecognizer = null;
        if (logic.isDisposed) {
          return;
        }
        if (flag) {
          _handleDoubleClick(detail.position);
          return;
        }
      } else {
        _doubleClickRecognizer!.call(detail);
        return;
      }
    }

    if (logic.isDisposed) {
      return;
    }
    final ctx = App.globalContext;
    if (ctx == null || !ctx.mounted) {
      return;
    }
    _handleClick(detail, logic, ctx);
  }

  static void onPointerMove(PointerMoveEvent event) {
    final logic = StateController.find<ComicReadingPageLogic>();
    if (event.pointer == _tapDownPointer?.id) {
      _tapDownPointer!.offset += event.delta;
      if (_tapDownPointer!.getDistance() > 144) {
        _tapDownPointer = null;
      }
    }
    if (appdata.settings[9] == "4" && logic.scrollManager!.fingers != 2) {
      logic.scrollManager!.addOffset(event.delta);
    }
  }

  static void _handleClick(PointerUpEvent detail, ComicReadingPageLogic logic,
      BuildContext context) {
    if (logic.isOnChapterCommentsPage) {
      logic.tools = !logic.tools;
      logic.update(["ToolBar"]);
      _setReaderSystemUi(showBars: logic.tools);
      return;
    }
    bool flag = false;
    bool flag2 = false;
    final range = int.parse(appdata.settings[40]) / 100;
    if (appdata.settings[0] == "1" && !logic.tools) {
      final bothSidesNext = logic.tapBothSidesNext;
      void updatePageWithSetting(bool next) {
        if (bothSidesNext) {
          logic.jumpToNextPage();
          return;
        }
        if (appdata.settings[70] == "1") {
          next = !next;
        }
        next ? logic.jumpToNextPage() : logic.jumpToLastPage();
      }

      final screenW = MediaQuery.of(context).size.width;
      final screenH = MediaQuery.of(context).size.height;

      if (bothSidesNext) {
        // 「左右点击均向下一页」：点屏幕左/右边缘或底部区域都向下一页，点中央呼出菜单
        final hitLeft = detail.position.dx < screenW * range;
        final hitRight = detail.position.dx > screenW * (1 - range);
        final hitBottom = (appdata.settings[9] == "3" || appdata.settings[9] == "4") &&
            detail.position.dy > screenH * (1 - range);
        if (hitLeft || hitRight || hitBottom) {
          logic.jumpToNextPage();
        } else {
          flag = flag2 = true;
        }
      } else {
        switch (appdata.settings[9]) {
          case "1":
          case "5":
            detail.position.dx > screenW * (1 - range)
                ? updatePageWithSetting(true)
                : flag = true;
            detail.position.dx < screenW * range
                ? updatePageWithSetting(false)
                : flag2 = true;
            break;
          case "2":
          case "6":
            detail.position.dx > screenW * (1 - range)
                ? updatePageWithSetting(false)
                : flag = true;
            detail.position.dx < screenW * range
                ? updatePageWithSetting(true)
                : flag2 = true;
            break;
          case "3":
            detail.position.dy > screenH * (1 - range)
                ? updatePageWithSetting(true)
                : flag = true;
            detail.position.dy < screenH * range
                ? updatePageWithSetting(false)
                : flag2 = true;
            break;
          case "4":
            detail.position.dy > screenH * (1 - range)
                ? updatePageWithSetting(true)
                : flag = true;
            detail.position.dy < screenH * range
                ? updatePageWithSetting(false)
                : flag2 = true;
            break;
        }
      }
    } else {
      flag = flag2 = true;
    }
    if (flag && flag2) {
      logic.tools = !logic.tools;
      logic.update(["ToolBar"]);
      _setReaderSystemUi(showBars: logic.tools);
    }
  }

  static void _handleDoubleClick(Offset position) async {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null || logic.isDisposed) {
      return;
    }
    final controller = logic.activePhotoViewController;
    if (controller == null) {
      return;
    }
    double target;
    if (controller.scale == null ||
        controller.getInitialScale?.call() == null) {
      return;
    }
    final initialScale = controller.getInitialScale!.call()!;
    if ((controller.scale! - initialScale).abs() > 0.05) {
      target = initialScale;
    } else {
      target = initialScale * 1.75;
    }
    final ctx = App.globalContext;
    if (ctx == null || !ctx.mounted) {
      return;
    }
    var size = MediaQuery.of(ctx).size;
    controller.animateScale?.call(target,
        Offset(size.width / 2 - position.dx, size.height / 2 - position.dy));
  }
}
