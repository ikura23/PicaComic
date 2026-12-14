part of 'comic_reading_page.dart';

extension PageControllerExtension on PageController {
  void animatedJumpToPage(int page) {
    final current = this.page?.round() ?? 0;
    if ((current - page).abs() > 1) {
      jumpToPage(page > current ? page - 1 : page + 1);
    }
    animateToPage(page,
        duration: const Duration(milliseconds: 300), curve: Curves.ease);
  }

  void jumpByDeviceType(int page) {
    if (StateController.find<ComicReadingPageLogic>().mouseScroll) {
      jumpToPage(page);
    } else {
      animatedJumpToPage(page);
    }
  }
}

class ComicReadingPageLogic extends StateController {
  ///控制页面, 用于非从上至下(连续)阅读方式
  late PageController pageController;

  ///用于从上至下(连续)阅读方式, 跳转至指定项目
  var itemScrollController = ItemScrollController();

  ///用于从上至下(连续)阅读方式, 获取当前滚动到的元素的序号
  var itemScrollListener = ItemPositionsListener.create();

  /// 阅读器动图实时视口窗口：
  /// 屏幕上可见的所有页全速播放，上下紧邻各 1 页保持首帧待命（0% 后台解码），远页立即释放。
  final ValueNotifier<AnimatedViewportWindow> animatedViewportNotifier =
      ValueNotifier<AnimatedViewportWindow>(
    const AnimatedViewportWindow(
      playingPages: <int>{},
      residentPages: <int>{},
    ),
  );

  ///用于从上至下(连续)阅读方式, 控制滚动
  var scrollController = ScrollController(keepScrollOffset: true);

  ///用于从上至下(连续)阅读方式, 获取放缩大小
  PhotoViewController get photoViewController =>
      photoViewControllers[index] ?? photoViewControllers[0]!;

  var photoViewControllers = <int, PhotoViewController>{};

  final imageStates = <State<ComicImage>>{};

  ListenVolumeController? listenVolume;

  ScrollManager? scrollManager;

  String? errorMessage;

  void clearPhotoViewControllers() {
    photoViewControllers.forEach((key, value) => value.dispose());
    photoViewControllers.clear();
  }

  bool noScroll = false;

  bool mouseScroll = false;

  double currentScale = 1.0;

  bool get isCtrlPressed => HardwareKeyboard.instance.isControlPressed;

  List<bool> requestedLoadingItems = [];

  bool haveUsedInitialPage = false;

  /// 切换到上一章后, 章节加载完成时跳转到该章末尾
  bool jumpToLastPageOnChapterLoad = false;

  bool isOnChapterCommentsPage = false;

  /// 当前是否为连续滚动阅读模式
  bool get isContinuousMode =>
      readingMethod == ReadingMethod.topToBottomContinuously;

  /// 是否已滚动到本章开头(带 2px 容差, 避免浮点严格相等判断失效)
  bool get isAtScrollStart =>
      scrollController.hasClients &&
      scrollController.position.pixels <=
          scrollController.position.minScrollExtent + 2;

  /// 是否已滚动到本章末尾(带 2px 容差)
  bool get isAtScrollEnd =>
      scrollController.hasClients &&
      scrollController.position.pixels >=
          scrollController.position.maxScrollExtent - 2;

  /// 已滚动到章末且存在下一章
  bool get isAtChapterEnd =>
      isContinuousMode &&
      data.hasEp &&
      order < (data.eps?.length ?? 1) &&
      isAtScrollEnd;

  /// 已滚动到章首且存在上一章
  bool get isAtChapterStart =>
      isContinuousMode && data.hasEp && order > 1 && isAtScrollStart;

  /// 双页模式下是否在第一页时显示单页
  bool get singlePageForFirstScreen => appdata.implicitData[1] == '1';

  var focusNode = FocusNode();

  static int _getIndex(int initPage) {
    if (appdata.settings[9] == "5" || appdata.settings[9] == "6") {
      return initPage % 2 == 1 ? initPage : initPage - 1;
    } else {
      return initPage;
    }
  }

  static int _getPage(int initPage) {
    if (appdata.settings[9] == "5" || appdata.settings[9] == "6") {
      return (initPage + 2) ~/ 2;
    } else {
      return initPage;
    }
  }

  ComicReadingPageLogic(
      this.order, this.data, int initialPage, this.updateHistory) {
    if (initialPage <= 0) {
      initialPage = 1;
    }
    pageController = _createPageController(_getPage(initialPage));
    _index = _getIndex(initialPage);
    order <= 0 ? order = 1 : order;
    _bindItemScrollListener();
  }

  void _bindItemScrollListener() {
    itemScrollListener.itemPositions.addListener(() {
      if (itemScrollListener.itemPositions.value.isEmpty) {
        return;
      }
      var newIndex = (itemScrollListener.itemPositions.value.first.index + 1)
          .clamp(1, urls.isEmpty ? 1 : urls.length);
      if (newIndex != index) {
        index = newIndex;
        update(["ToolBar"]);
      }
      syncAnimatedViewport();
    });
  }

  /// 根据当前阅读模式同步屏幕上真正可见的动图页码与紧邻待命窗口。
  void syncAnimatedViewport() {
    if (urls.isEmpty) {
      animatedViewportNotifier.value = const AnimatedViewportWindow(
        playingPages: <int>{},
        residentPages: <int>{},
      );
      return;
    }
    Iterable<int> visible;
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      final positions = itemScrollListener.itemPositions.value;
      final onScreen = positions
          .where((p) =>
              p.index >= 0 &&
              p.index < urls.length &&
              p.itemTrailingEdge > 0.0 &&
              p.itemLeadingEdge < 1.0)
          .map((p) => p.index)
          .toList();
      visible = onScreen.isNotEmpty
          ? onScreen
          : <int>[(index - 1).clamp(0, urls.length - 1)];
    } else if (readingMethod.isTwoPage) {
      final first = (index - 1).clamp(0, urls.length - 1);
      if (singlePageForFirstScreen && first == 0) {
        visible = <int>[0];
      } else if (first + 1 < urls.length) {
        visible = <int>[first, first + 1];
      } else {
        visible = <int>[first];
      }
    } else {
      visible = <int>[(index - 1).clamp(0, urls.length - 1)];
    }
    final nextWindow = AnimatedViewportWindow.fromVisible(
      visible,
      totalPages: urls.length,
    );
    if (animatedViewportNotifier.value != nextWindow) {
      animatedViewportNotifier.value = nextWindow;
    }
  }

  PageController _createPageController(int initialPage) {
    final controller = PageController(initialPage: initialPage);
    controller.addListener(() {
      _syncIndexFromPageController();
    });
    return controller;
  }

  void _syncIndexFromPageController() {
    if (urls.isEmpty ||
        readingMethod == ReadingMethod.topToBottomContinuously ||
        !pageController.hasClients) {
      return;
    }
    final page = pageController.page?.round();
    if (page == null) {
      return;
    }
    int? newIndex;
    if (readingMethod.isTwoPage) {
      if (page <= 0) {
        return;
      }
      newIndex = singlePageForFirstScreen
          ? (page * 2 - 2).clamp(1, urls.length)
          : page * 2 - 1;
    } else {
      if (page <= 0 || page > urls.length) {
        return;
      }
      newIndex = page;
    }
    if (newIndex >= 1 && newIndex <= urls.length && newIndex != index) {
      index = newIndex;
    }
  }

  final void Function() updateHistory;

  ReadingData data;

  bool isLoading = true;

  ///旋转方向: null-跟随系统, false-竖向, true-横向
  bool? rotation;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  late int _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  int get index => _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  set index(int value) {
    if (_index == value) {
      return;
    }
    _index = value;
    syncAnimatedViewport();
    for (var element in _indexChangeCallbacks) {
      element(value);
    }
    updateHistory();
    update(["ToolBar"]);
  }

  final _indexChangeCallbacks = <void Function(int)>[];

  void Function(int)? continuationIndexCallback;

  void addIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.add(callback);
  }

  void removeIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.remove(callback);
  }

  ///当前的章节位置, 从1开始
  int order;

  ///工具栏是否打开
  bool tools = false;

  ///是否显示设置窗口
  bool showSettings = false;

  ///所有的图片链接
  var urls = <String>[];

  /// 仅在当前阅读会话中切换原图，便于与译文对照。
  bool get showOriginalPages => data.showOriginalPages;

  void toggleShowOriginalPages() {
    data.showOriginalPages = !data.showOriginalPages;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    refreshTranslatedImages();
    update(["ToolBar"]);
  }

  void refreshTranslatedImages() {
    requestedLoadingItems = [];
    update();
  }

  void reload() {
    index = 1;
    isOnChapterCommentsPage = false;
    pageController = _createPageController(1);
    isLoading = true;
    requestedLoadingItems = [];
    update();
  }

  void change() {
    isLoading = !isLoading;
    update();
  }

  ReadingMethod get readingMethod =>
      ReadingMethod.values[int.parse(appdata.settings[9]) - 1];

  VoidCallback? onLongPressPage;

  bool get useTapPageAnimation {
    final val = appdata.getReaderSetting(data.id, data.sourceKey, 115);
    return val != "0";
  }

  bool get tapBothSidesNext =>
      appdata.getReaderSetting(data.id, data.sourceKey, 114) == "1";

  int get pageAlignMode =>
      int.tryParse(appdata.getReaderSetting(data.id, data.sourceKey, 113)) ?? 0;

  /// 重新加载当前页（供长按浮框「重新加载此页」使用）。
  void reloadCurrentPage() {
    for (final state in imageStates.whereType<_ComicImageState>()) {
      if (state.mounted) {
        state._retry();
      }
    }
    showToast(message: '正在重新加载当前页'.tl);
  }

  void _animatePageControllerTo(int targetPage) {
    if (useTapPageAnimation && !mouseScroll) {
      pageController.animateToPage(
        targetPage,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    } else {
      pageController.jumpToPage(targetPage);
    }
  }

  /// 对标 EhViewer WebtoonPageScroll：条漫连续模式下按页边缘与对齐偏好丝滑翻页。
  void _scrollContinuousPage({required bool forward}) {
    if (!scrollController.hasClients) return;
    final viewportHeight = scrollController.position.viewportDimension;
    final step = viewportHeight > 0 ? viewportHeight * 0.82 : 600.0;
    final animate = useTapPageAnimation && !mouseScroll;

    void scrollByDelta(double delta) {
      final minExt = scrollController.position.minScrollExtent;
      final maxExt = scrollController.position.maxScrollExtent;
      final target = (scrollController.position.pixels + delta).clamp(minExt, maxExt);
      if (animate) {
        scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else {
        scrollController.jumpTo(target);
      }
    }

    final positions = itemScrollListener.itemPositions.value
        .where((p) => p.index >= 0 && p.index < urls.length)
        .toList();
    if (positions.isEmpty) {
      scrollByDelta(forward ? step : -step);
      return;
    }

    // 优先取覆盖视口中心点(0.5)的条目作为当前页，避免被边缘短图抢占
    final currentItem = positions.firstWhere(
      (p) => p.itemLeadingEdge <= 0.5 && p.itemTrailingEdge >= 0.5,
      orElse: () => positions.first,
    );

    if (forward) {
      // 长图底部尚未进入视口时，先向下滚看本页剩余部分
      if (currentItem.itemTrailingEdge > 1.03) {
        scrollByDelta(step);
        return;
      }
      final nextIdx = currentItem.index + 1;
      if (nextIdx >= urls.length) {
        scrollByDelta(step);
        return;
      }
      _scrollContinuousToIndex(nextIdx, positions, animate: animate);
    } else {
      // 长图顶部尚未进入视口时，先向上滚看本页上半部分
      if (currentItem.itemLeadingEdge < -0.03) {
        scrollByDelta(-step);
        return;
      }
      final prevIdx = currentItem.index - 1;
      if (prevIdx < 0) {
        scrollByDelta(-step);
        return;
      }
      _scrollContinuousToIndex(prevIdx, positions, animate: animate);
    }
  }

  void _scrollContinuousToIndex(
    int targetIdx,
    List<ItemPosition> visiblePositions, {
    required bool animate,
  }) {
    final mode = pageAlignMode; // 0-居中, 1-靠上, 2-靠下
    double alignment = 0.0;
    if (mode == 0 || mode == 2) {
      final hit = visiblePositions.where((p) => p.index == targetIdx);
      double frac = 0.72;
      if (hit.isNotEmpty) {
        frac = (hit.first.itemTrailingEdge - hit.first.itemLeadingEdge)
            .clamp(0.2, 1.0);
      }
      if (mode == 0) {
        alignment = ((1.0 - frac) / 2.0).clamp(0.0, 0.42);
      } else {
        alignment = (1.0 - frac).clamp(0.0, 0.85);
      }
    }
    if (animate) {
      itemScrollController.scrollTo(
        index: targetIdx,
        alignment: alignment,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    } else {
      itemScrollController.jumpTo(index: targetIdx, alignment: alignment);
    }
  }

  void jumpToNextPage() {
    if (isAtChapterEnd) {
      jumpToNextChapter();
      return;
    }
    if (readingMethod.index < 3) {
      _animatePageControllerTo(index + 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      _scrollContinuousPage(forward: true);
    } else {
      _animatePageControllerTo(pageController.page!.round() + 1);
    }
  }

  void jumpToLastPage() {
    if (isAtChapterStart) {
      jumpToLastChapter(jumpToLast: true);
      return;
    }
    if (readingMethod.index < 3) {
      _animatePageControllerTo(index - 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      _scrollContinuousPage(forward: false);
    } else {
      _animatePageControllerTo(pageController.page!.round() - 1);
    }
  }

  void jumpToPage(int i, [bool updateWidget = false]) {
    i = i.clamp(1, length);
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      itemScrollController.jumpTo(index: i - 1);
    } else if (!readingMethod.isTwoPage) {
      pageController.jumpToPage(i);
    } else {
      var page = singlePageForFirstScreen ? i ~/ 2 + 1 : (i + 1) ~/ 2;
      pageController.jumpToPage(page);
    }
    if (index != i) {
      index = i;
    }
    if (updateWidget) {
      update(["ToolBar"]);
    }
  }

  void jumpByDeviceType(int page) {
    Future.microtask(() {
      if (mouseScroll) {
        pageController.jumpToPage(page);
      } else {
        pageController.animatedJumpToPage(page);
      }
    });
  }

  void jumpToNextChapter() {
    var eps = data.eps;
    if (!data.hasEp || order == eps?.length) {
      if (readingMethod != ReadingMethod.topToBottomContinuously) {
        if (readingMethod.index < 3) {
          jumpByDeviceType(urls.length);
        } else if (readingMethod == ReadingMethod.twoPage) {
          jumpByDeviceType((urls.length % 2 + urls.length) ~/ 2);
        }
      } else {
        jumpToPage(urls.length);
        index = urls.length;
        update(["ToolBar"]);
      }
      return;
    }
    order += 1;
    urls = [];
    isLoading = true;
    tools = false;
    index = 1;
    isOnChapterCommentsPage = false;
    _replacePageController(1);
    requestedLoadingItems = [];
    clearPhotoViewControllers();
    update();
  }

  void _replacePageController(int initialPage) {
    final old = pageController;
    pageController = _createPageController(initialPage);
    Future.microtask(() {
      try {
        old.dispose();
      } catch (_) {}
    });
  }

  void _replaceScrollController() {
    final old = scrollController;
    scrollController = ScrollController(keepScrollOffset: true);
    Future.microtask(() {
      try {
        old.dispose();
      } catch (_) {}
    });
  }

  /// 退出阅读器时统一释放控制器与焦点资源，防止长时阅读累积内存泄漏。
  void disposeResources() {
    runningAutoPageTurning = false;
    clearPhotoViewControllers();
    try {
      pageController.dispose();
    } catch (_) {}
    try {
      scrollController.dispose();
    } catch (_) {}
    try {
      focusNode.dispose();
    } catch (_) {}
  }

  void jumpToChapter(int index) {
    order = index;
    urls = [];
    isLoading = true;
    tools = false;
    this.index = 1;
    isOnChapterCommentsPage = false;
    _replacePageController(1);
    requestedLoadingItems = [];
    clearPhotoViewControllers();
    update();
  }

  void jumpToLastChapter({bool jumpToLast = false}) {
    if (order == 1 || !data.hasEp) {
      if (readingMethod != ReadingMethod.topToBottomContinuously) {
        jumpByDeviceType(1);
      } else {
        jumpToPage(1);
        index = 1;
        update(["ToolBar"]);
      }
      return;
    }

    order -= 1;
    urls = [];
    isLoading = true;
    tools = false;
    isOnChapterCommentsPage = false;
    _replacePageController(1);
    index = 1;
    requestedLoadingItems = [];
    clearPhotoViewControllers();
    jumpToLastPageOnChapterLoad = jumpToLast;
    update();
  }

  ///当前章节的长度
  int get length => urls.length;

  /// 是否处于自动翻页状态
  bool runningAutoPageTurning = false;

  /// 自动翻页
  void autoPageTurning() async {
    if (index == urls.length - 1) {
      runningAutoPageTurning = false;
      update();
      return;
    }
    int sec = int.parse(appdata.settings[33]);
    for (int i = 0; i < sec * 10; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!runningAutoPageTurning) {
        return;
      }
    }
    jumpToNextPage();
    autoPageTurning();
  }

  /// 原地重载当前章所有图片（保留当前页码，清除缓存并重新拉取裂图/失败图）。
  void reloadCurrentChapterImages() {
    final keepPage = index;
    BaseImageProvider.clearCache();
    ComicImage.clear();
    requestedLoadingItems = [];
    for (int i = 0; i < urls.length; i++) {
      final key = i.toString();
      update([key]);
    }
    index = keepPage;
    update();
  }

  void refresh_() {
    _replacePageController(1);
    itemScrollController = ItemScrollController();
    itemScrollListener = ItemPositionsListener.create();
    _bindItemScrollListener();
    _replaceScrollController();
    clearPhotoViewControllers();
    noScroll = false;
    currentScale = 1.0;
    index = 1;
    urls.clear();
    isLoading = true;
    tools = false;
    showSettings = false;
    requestedLoadingItems = [];
    update();
  }

  bool isFullScreen = false;
  Rect? _preFullscreenRect;
  bool _wasMaximized = false;

  void fullscreen() async {
    if (App.isDesktop) {
      if (isFullScreen) {
        isFullScreen = false;
        await windowManager.setFullScreen(false);
        if (_wasMaximized) {
          await windowManager.maximize();
        } else if (_preFullscreenRect != null) {
          await windowManager.setBounds(_preFullscreenRect!);
        }
      } else {
        isFullScreen = true;
        _wasMaximized = await windowManager.isMaximized();
        if (!_wasMaximized) {
          _preFullscreenRect = await windowManager.getBounds();
        }
        await windowManager.setFullScreen(true);
      }
    } else {
      const channel = MethodChannel("pica_comic/full_screen");
      channel.invokeMethod("set", !isFullScreen);
      isFullScreen = !isFullScreen;
    }
    WindowFrame.of(App.globalContext!).setWindowFrame(!isFullScreen);
    focusNode.requestFocus();
  }

  void handleKeyboard(KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      bool reverse = appdata.settings[9] == "2" || appdata.settings[9] == "6";
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
        case LogicalKeyboardKey.arrowRight:
          reverse ? jumpToLastPage() : jumpToNextPage();
        case LogicalKeyboardKey.arrowUp:
        case LogicalKeyboardKey.arrowLeft:
          reverse ? jumpToNextPage() : jumpToLastPage();
        case LogicalKeyboardKey.f12:
          fullscreen();
      }
    }
  }

  late final void Function() openEpsView;
}
