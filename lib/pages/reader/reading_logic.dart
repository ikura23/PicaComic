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

  /// 当前展示页对应的 [PhotoViewController]（安全可空，按阅读模式精确映射索引，避免双页或重建期空指针/缩放错页）。
  PhotoViewController? get activePhotoViewController {
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      return photoViewControllers[0];
    }
    if (readingMethod.isTwoPage) {
      if (urls.isEmpty) return null;
      final viewIndex = twoPageViewIndexFor(
        index.clamp(1, urls.length),
        urls.length,
        singlePageForFirstScreen,
      );
      return photoViewControllers[viewIndex];
    }
    return photoViewControllers[index] ?? photoViewControllers[0];
  }

  ///用于从上至下(连续)阅读方式, 获取放缩大小（保留向后兼容，调用方优先使用 [activePhotoViewController]）
  PhotoViewController get photoViewController =>
      activePhotoViewController ?? photoViewControllers[0]!;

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

  /// 预取请求记录的滑动窗口半径：超出当前页窗口的远页标记会被清理，避免集合只增不减。
  static const int _requestedLoadingWindowRadius = 24;

  /// 低内存压力状态的短期截止时间。
  DateTime? _memoryPressureUntil;

  /// 当前是否处于短期内存压力窗口内（预取应暂停/收缩）。
  bool get memoryPressureActive {
    final until = _memoryPressureUntil;
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _memoryPressureUntil = null;
      return false;
    }
    return true;
  }

  /// 标记短期内存压力并收缩预取窗口。
  void _onMemoryPressure() {
    if (isDisposed) {
      return;
    }
    _memoryPressureUntil = DateTime.now().add(const Duration(seconds: 15));
    _trimRequestedLoadingItems(forceFarCleanup: true);
    // 释放当前没有监听者的已解码静图缓存，仅保留屏幕上仍存活的图片。
    try {
      PaintingBinding.instance.imageCache.clear();
    } catch (_) {}
    // 通知非当前可见的驻留动图立即释放原生纹理，仅保当前可见主图。
    // 复用统一视口同步逻辑：压力窗口内 preloadBefore/After 为 0，
    // 防止随后的滚动/翻页同步立刻把刚释放的邻页纹理又重建回来。
    syncAnimatedViewport();
  }

  /// 供离线测试调整低内存压力窗口的截止时间。
  @visibleForTesting
  void debugSetMemoryPressureUntil(DateTime? until) {
    _memoryPressureUntil = until;
  }

  /// 清理远页预取请求标记，[forceFarCleanup] 为 true 时窗口半径收紧为 0。
  void _trimRequestedLoadingItems({bool forceFarCleanup = false}) {
    if (requestedLoadingItems.isEmpty) return;
    final center = (index - 1).clamp(0, requestedLoadingItems.length - 1);
    final radius = forceFarCleanup ? 0 : _requestedLoadingWindowRadius;
    for (int i = 0; i < requestedLoadingItems.length; i++) {
      if (requestedLoadingItems[i] && (i - center).abs() > radius) {
        requestedLoadingItems[i] = false;
      }
    }
  }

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

  /// 条漫连续模式下首可见项的对齐比例（ItemPosition.itemLeadingEdge），
  /// 用于精确恢复页内滚动位置与退出时写回历史。
  double scrollAlignment = 0.0;

  /// 是否处于双页（含反向双页）阅读模式。
  static bool get _isTwoPageSetting =>
      appdata.settings[9] == "5" || appdata.settings[9] == "6";

  /// 1 基页码 -> 双页 PageView 列表项下标（含前导/尾随空白页，间隔为 1）。
  ///
  /// 与 `_syncIndexFromPageController` / `jumpToPage` 保持严格互逆：
  /// - 首页单图开启时：imgs [0] 独立一屏（下标 1），之后每屏 2 张；
  /// - 否则：imgs [0,1] 同屏（下标 1），之后每屏 2 张；
  /// - 尾部不足 2 张独占最后一屏，总下标为屏数 + 1。
  static int twoPageViewIndexFor(int page, int totalPages, bool singleFirst) {
    if (totalPages <= 0) return 1;
    final p = page.clamp(1, totalPages);
    final index = (p + 1) ~/ 2;
    final maxIndex = twoPageScreenCount(totalPages, singleFirst);
    return index.clamp(1, maxIndex);
  }

  /// 双页模式屏数（不含前导/尾随空白页）。
  static int twoPageScreenCount(int totalPages, bool singleFirst) {
    if (totalPages <= 0) return 1;
    if (singleFirst) {
      return 1 + (totalPages - 1 + 1) ~/ 2;
    }
    return (totalPages + 1) ~/ 2;
  }

  /// 双页 PageView 列表项下标 -> 该屏的首张 1 基页码。
  static int twoPageFirstPageFor(int viewIndex, bool singleFirst) {
    final i = viewIndex < 1 ? 1 : viewIndex;
    if (singleFirst) {
      return i == 1 ? 1 : (i - 1) * 2;
    }
    return i * 2 - 1;
  }

  var focusNode = FocusNode();

  static int _getIndex(int initPage) {
    if (!_isTwoPageSetting) {
      return initPage;
    }
    final single = appdata.implicitData[1] == '1';
    return twoPageFirstPageFor(
      twoPageViewIndexFor(initPage, initPage, single),
      single,
    );
  }

  static int _getPage(int initPage) {
    if (!_isTwoPageSetting) {
      return initPage;
    }
    final single = appdata.implicitData[1] == '1';
    return twoPageViewIndexFor(initPage, initPage, single);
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
    ReaderMemoryPressureBus.instance.pressureTick
        .addListener(_onMemoryPressure);
  }

  void _bindItemScrollListener() {
    _unbindItemScrollListener();
    if (isDisposed) {
      return;
    }
    _itemScrollListenerCallback = () {
      if (isDisposed) {
        return;
      }
      if (itemScrollListener.itemPositions.value.isEmpty) {
        return;
      }
      final page = focusedReaderPage(itemScrollListener.itemPositions.value, urls.length);
      if (page != null) {
        // 页码、重载与历史偏移必须对应同一张图，列表顺序并不固定。
        final edge = page.itemLeadingEdge;
        scrollAlignment = edge > -10 && edge <= 1 ? edge : 0;
        if (page.index + 1 != index) {
          index = page.index + 1;
          update(["ToolBar", "ReaderOverlay"]);
        }
      }
      if (_pendingPage != null) scheduleMicrotask(_finishPageAlignment);
      _trimRequestedLoadingItems();
      syncAnimatedViewport();
    };
    itemScrollListener.itemPositions.addListener(_itemScrollListenerCallback!);
  }

  VoidCallback? _itemScrollListenerCallback;

  /// 解绑旧的 itemScrollListener 监听，避免重建监听时旧回调泄漏。
  void _unbindItemScrollListener() {
    final callback = _itemScrollListenerCallback;
    if (callback != null) {
      try {
        itemScrollListener.itemPositions.removeListener(callback);
      } catch (_) {}
      _itemScrollListenerCallback = null;
    }
  }

  /// 根据当前阅读模式同步屏幕上真正可见的动图页码与紧邻待命窗口。
  void syncAnimatedViewport() {
    if (isDisposed) {
      return;
    }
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
      preloadBefore: memoryPressureActive ? 0 : 1,
      preloadAfter: memoryPressureActive ? 0 : 1,
    );
    if (animatedViewportNotifier.value != nextWindow) {
      animatedViewportNotifier.value = nextWindow;
    }
  }

  PageController _createPageController(int initialPage) {
    final controller = PageController(initialPage: initialPage);
    controller.addListener(() {
      if (isDisposed) {
        return;
      }
      _syncIndexFromPageController();
    });
    return controller;
  }

  void _syncIndexFromPageController() {
    if (isDisposed ||
        urls.isEmpty ||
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
      newIndex = twoPageFirstPageFor(page, singlePageForFirstScreen)
          .clamp(1, urls.length);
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
  bool loadingChapter = false;
  bool hasReadChapter = false;

  /// 并发加载代际令牌：每次触发重新加载自增，用于丢弃过期的异步加载结果。
  int loadToken = 0;

  ///旋转方向: null-跟随系统, false-竖向, true-横向
  bool? rotation;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  late int _index;

  bool isDisposed = false;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  int get index => _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  set index(int value) {
    if (isDisposed) {
      return;
    }
    if (_index == value) {
      return;
    }
    _index = value;
    syncAnimatedViewport();
    for (var element in _indexChangeCallbacks) {
      element(value);
    }
    updateHistory();
    update(["ToolBar", "ReaderOverlay"]);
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
    if (isDisposed) {
      return;
    }
    index = 1;
    isOnChapterCommentsPage = false;
    replacePageController(1);
    isLoading = true;
    requestedLoadingItems = [];
    update();
  }

  void change() {
    if (isDisposed) {
      return;
    }
    if (!isLoading) {
      loadToken++;
    }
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
  Future<void> reloadCurrentPage() async {
    final page = index - 1;
    if (page < 0 || page >= urls.length) return;
    final state = imageStates.whereType<_ComicImageState>().where(
        (s) => s.mounted && s.widget.pageIndex == page).firstOrNull;
    if (state == null) return;
    final provider = state.widget.image;
    final url = urls[page];
    try {
      // EH and Hitomi resolve URLs lazily. Empty URL doesn't imply a local page.
      if (data.sourceKey != 'local-folder' &&
          !(data.downloaded && data.checkEpDownloaded(order))) {
        final key = data.buildImageKey(order, page, url);
        // EH requests use one-based page numbers, while provider keys are zero-based.
        final diskKey = data is EhReadingData ? '${data.id}${page + 1}' : key;
        if (diskKey.isNotEmpty) {
          await ImageManager().deleteReaderPage(diskKey, modified: data is CustomReadingData);
        }
        BaseImageProvider.forgetPage(key);
      }
      await provider.evict();
      if (!state.mounted || state.widget.image != provider || isDisposed) return;
      state._retry();
      showToast(message: '正在重新加载当前页'.tl);
    } catch (_) {
      if (!isDisposed) showToast(message: '重新加载失败，请重试'.tl);
    }
  }

  void _animatePageControllerTo(int targetPage) {
    if (isDisposed) {
      return;
    }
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
    if (isDisposed || !scrollController.hasClients) return;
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

    final currentItem = focusedReaderPage(positions, urls.length);
    if (currentItem == null) {
      scrollByDelta(forward ? step : -step);
      return;
    }
    _pendingPage = null;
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
      _scrollContinuousToIndex(prevIdx, positions, animate: animate, backward: true);
    }
  }

  int? _pendingPage;
  bool _alignBackward = false;
  int _pendingMode = 0;

  // 等图片解码和滚动动画结束后校准，手动拖动立即放弃。
  void _finishPageAlignment() {
    final target = _pendingPage;
    if (target == null || isDisposed || !scrollController.hasClients ||
        !itemScrollController.isAttached ||
        scrollController.position.isScrollingNotifier.value) {
      return;
    }
    final hit = itemScrollListener.itemPositions.value
        .where((p) => p.index == target).firstOrNull;
    if (hit == null) return;
    final state = imageStates.whereType<_ComicImageState>().where(
        (s) => s.mounted && s.widget.pageIndex == target).firstOrNull;
    if (state == null ||
        (state._imageInfo == null && state._nativeAnimatedPath == null)) {
      return;
    }
    final anchor = _pageAnchor(hit);
    _pendingPage = null;
    final position = scrollController.position;
    final delta = (hit.itemLeadingEdge - anchor) * position.viewportDimension;
    final offset = (position.pixels + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((offset - position.pixels).abs() > 0.5) scrollController.jumpTo(offset);
  }

  double _pageAnchor(ItemPosition page) {
    final fraction = page.itemTrailingEdge - page.itemLeadingEdge;
    // 首尾短页的列表高度已包含外侧留白。
    if (_pendingMode == 0 && fraction < 1) {
      if (page.index == 0) return 0;
      if (page.index == urls.length - 1) return 1 - fraction;
    }
    return readerPageAnchor(fraction, _pendingMode, backward: _alignBackward);
  }

  void _scrollContinuousToIndex(
    int targetIdx,
    Iterable<ItemPosition> visiblePositions, {
    required bool animate,
    bool backward = false,
  }) {
    _pendingPage = targetIdx;
    _pendingMode = pageAlignMode;
    _alignBackward = backward;
    final hit = visiblePositions.where((p) => p.index == targetIdx).firstOrNull;
    final alignment = hit == null ? 0.0 : _pageAnchor(hit);
    if (animate) {
      itemScrollController.scrollTo(
        index: targetIdx,
        alignment: alignment,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ).then((_) => _finishPageAlignment());
    } else {
      if (hit != null && scrollController.hasClients) {
        _finishPageAlignment();
        if (_pendingPage == null) return;
      }
      itemScrollController.jumpTo(index: targetIdx, alignment: alignment);
    }
  }

  void jumpToNextPage() {
    if (isDisposed || urls.isEmpty) {
      return;
    }
    if (isAtChapterEnd) {
      jumpToNextChapter();
      return;
    }
    if (readingMethod.index < 3) {
      _animatePageControllerTo(index + 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      _scrollContinuousPage(forward: true);
    } else {
      final currentPage = pageController.hasClients
          ? (pageController.page?.round() ?? _getPage(index))
          : _getPage(index);
      _animatePageControllerTo(currentPage + 1);
    }
  }

  void jumpToLastPage() {
    if (isDisposed || urls.isEmpty) {
      return;
    }
    if (isAtChapterStart) {
      jumpToLastChapter(jumpToLast: true);
      return;
    }
    if (readingMethod.index < 3) {
      _animatePageControllerTo(index - 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      _scrollContinuousPage(forward: false);
    } else {
      final currentPage = pageController.hasClients
          ? (pageController.page?.round() ?? _getPage(index))
          : _getPage(index);
      _animatePageControllerTo(currentPage - 1);
    }
  }

  void jumpToPage(int i, [bool updateWidget = false]) {
    if (isDisposed || urls.isEmpty) {
      return;
    }
    i = i.clamp(1, length);
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      _scrollContinuousToIndex(i - 1, itemScrollListener.itemPositions.value, animate: false);
    } else if (!readingMethod.isTwoPage) {
      if (pageController.hasClients) {
        pageController.jumpToPage(i);
      }
    } else {
      final page = twoPageViewIndexFor(
        i,
        urls.isEmpty ? i : urls.length,
        singlePageForFirstScreen,
      );
      if (pageController.hasClients) {
        pageController.jumpToPage(page);
      }
    }
    if (index != i) {
      index = i;
    }
    if (updateWidget) {
      update(["ToolBar", "ReaderOverlay"]);
    }
  }

  void jumpByDeviceType(int page) {
    if (isDisposed) {
      return;
    }
    final controller = pageController;
    Future.microtask(() {
      if (isDisposed || !identical(controller, pageController)) {
        return;
      }
      if (mouseScroll) {
        controller.jumpToPage(page);
      } else {
        controller.animatedJumpToPage(page);
      }
    });
  }

  void jumpToNextChapter() {
    if (isDisposed) {
      return;
    }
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
    if (isDisposed) {
      return;
    }
    final old = pageController;
    pageController = _createPageController(initialPage);
    Future.microtask(() {
      try {
        old.dispose();
      } catch (_) {}
    });
  }

  /// 公开的 PageController 替换入口：正确定位到 [initialPage] 对应页并释放旧控制器，
  /// 避免任何地方直接覆写未 dispose 的 [PageController] 造成泄漏。
  void replacePageController(int initialPage) {
    _replacePageController(_getPage(initialPage <= 0 ? 1 : initialPage));
  }

  void _replaceScrollController() {
    if (isDisposed) {
      return;
    }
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
    if (isDisposed) {
      return;
    }
    isDisposed = true;
    runningAutoPageTurning = false;
    try {
      listenVolume?.stop();
    } catch (_) {}
    listenVolume = null;
    scrollManager = null;
    ReaderMemoryPressureBus.instance.pressureTick
        .removeListener(_onMemoryPressure);
    _unbindItemScrollListener();
    try {
      animatedViewportNotifier.dispose();
    } catch (_) {}
    clearPhotoViewControllers();
    imageStates.clear();
    _indexChangeCallbacks.clear();
    requestedLoadingItems = [];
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
    if (isDisposed) {
      return;
    }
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
    if (isDisposed) {
      return;
    }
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
    if (isDisposed) {
      return;
    }
    if (index == urls.length - 1) {
      runningAutoPageTurning = false;
      update();
      return;
    }
    int sec = int.parse(appdata.settings[33]);
    for (int i = 0; i < sec * 10; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (isDisposed || !runningAutoPageTurning) {
        return;
      }
    }
    if (isDisposed || !runningAutoPageTurning) {
      return;
    }
    jumpToNextPage();
    if (isDisposed || !runningAutoPageTurning) {
      return;
    }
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
    if (isDisposed) {
      return;
    }
    _pendingPage = null;
    _unbindItemScrollListener();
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
    if (isDisposed) {
      return;
    }
    final context = App.globalContext;
    if (context != null && context.mounted) {
      WindowFrame.of(context).setWindowFrame(!isFullScreen);
    }
    if (!isDisposed) {
      focusNode.requestFocus();
    }
  }

  void handleKeyboard(KeyEvent event) {
    if (isDisposed) {
      return;
    }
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


/// 短页按实际高度居中；长页顺翻从顶部读，逆翻从底部接续。
double readerPageAnchor(double fraction, int mode, {bool backward = false}) {
  if (!fraction.isFinite || fraction <= 0) return 0;
  if (fraction >= 1) return backward ? 1 - fraction : 0;
  return switch (mode) {
    1 => 0,
    2 => 1 - fraction,
    _ => (1 - fraction) / 2,
  };
}

ItemPosition? focusedReaderPage(Iterable<ItemPosition> positions, int count) {
  ItemPosition? result;
  var distance = double.infinity;
  for (final item in positions) {
    if (item.index < 0 || item.index >= count ||
        item.itemLeadingEdge >= 1 || item.itemTrailingEdge <= 0) {
      continue;
    }
    if (item.itemLeadingEdge <= .5 && item.itemTrailingEdge > .5) return item;
    final d = ((item.itemLeadingEdge + item.itemTrailingEdge) / 2 - .5).abs();
    if (d < distance) {
      distance = d;
      result = item;
    }
  }
  return result;
}
