library pica_reader;

import 'dart:async';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/foundation/reader_strip_image.dart';
import 'package:pica_comic/foundation/reader_prefetch.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:battery_plus/battery_plus.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/custom_slider.dart';
import 'package:pica_comic/components/scrollable_list/src/item_positions_listener.dart';
import 'package:pica_comic/components/scrollable_list/src/scrollable_positioned_list.dart';
import 'package:window_manager/window_manager.dart';
import 'package:pica_comic/components/window_frame.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/pages/local_add_comic.dart';
import 'package:pica_comic/foundation/image_loader/base_image_provider.dart';
import 'package:pica_comic/foundation/image_loader/file_image_loader.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart' as eh;
import 'package:pica_comic/network/eh_network/get_gallery_id.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart' as jm;
import 'package:pica_comic/network/jm_network/jm_image.dart';
import 'package:pica_comic/network/jm_network/jm_photo.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/follow_updates_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/utils/keep_screen_on.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/image_enhance_shader.dart';
import 'package:pica_comic/pages/reader/shader_image.dart';
import 'package:pica_comic/pages/settings/image_enhance_preview.dart';
import 'package:pica_comic/foundation/image_translation/llm_translator.dart';
import 'package:pica_comic/foundation/image_translation/translation_config.dart';
import 'package:pica_comic/foundation/image_translation/translation_service.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:pica_comic/foundation/image_translation/translation_types.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/utils/save_image.dart';
import 'package:pica_comic/utils/time.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import '../../foundation/app.dart';
import '../../foundation/platform_utils.dart';
import '../../network/hitomi_network/hitomi_models.dart';
import '../../utils/key_down_event.dart';
import '../../utils/ohos_continuation.dart';
import '../../utils/ohos_battery.dart';
import '../../utils/ohos_decor.dart';
import '../../utils/ohos_device_info.dart';
import 'package:pica_comic/network/picacg_network/methods.dart' as picacg;
import 'package:pica_comic/utils/translations.dart';

import 'package:pica_comic/network/cloudflare.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

part 'eps_view.dart';

part 'chapter_comments.dart';

part 'image_view.dart';

part 'image.dart';

part 'touch_control.dart';

part 'reading_logic.dart';

part 'tool_bar.dart';

part 'reading_type.dart';

part 'reading_settings.dart';

part 'reading_data.dart';

part 'translated_image_provider.dart';

part 'continuation.dart';

void _setReaderSystemUi({required bool showBars}) {
  final alwaysShowStatusBar =
      appdata.settings.length > 95 && appdata.settings[95] == "1";
  final mode = showBars || alwaysShowStatusBar
      ? SystemUiMode.edgeToEdge
      : (PlatformUtils.isOhos
          ? SystemUiMode.immersiveSticky
          : SystemUiMode.immersive);
  SystemChrome.setEnabledSystemUIMode(mode);
}

void _restoreAppOrientations() {
  if (App.isAndroid || App.isIOS) {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  } else if (OhosDeviceInfoBridge.shouldLockAppPortrait) {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
  } else {
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }
}

///阅读器
class ComicReadingPage extends StatelessWidget {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final ReadingData readingData;

  late final History history = _findOrCreateHistory(readingData);

  final int initialPage;

  final int initialEp;

  ReadingType get type => readingData.type;

  ComicReadingPage(this.readingData, this.initialPage, this.initialEp,
      {super.key}) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.picacg(
      String target, this.initialEp, List<String> eps, String title,
      {super.key,
      this.initialPage = 1,
      String historySubTitle = '',
      String historyCover = ''})
      : readingData = PicacgReadingData(
          title,
          target,
          eps,
          historySubTitle: historySubTitle,
          historyCover: historyCover,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.ehentai(eh.Gallery gallery,
      {super.key, this.initialPage = 1})
      : initialEp = 1,
        readingData = EhReadingData(gallery) {
    StateController.put(ComicReadingPageLogic(
        1,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.jmComic(jm.JmComicInfo comic, this.initialEp,
      {super.key, this.initialPage = 1})
      : readingData = JmReadingData(
          comic.name,
          comic.id,
          comic.series.values.toList(),
          comic.epNames,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.hitomi(HitomiComic comic, String link,
      {super.key, this.initialPage = 1})
      : initialEp = 1,
        readingData = HitomiReadingData(
          comic.title,
          comic.target,
          comic.files,
          link,
          historySubTitle: comic.subTitle,
          historyCover: comic.cover,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.htmanga(String target, String title,
      {super.key,
      this.initialPage = 1,
      String historySubTitle = '',
      String historyCover = ''})
      : initialEp = 1,
        readingData = HtReadingData(
          title,
          target,
          historySubTitle: historySubTitle,
          historyCover: historyCover,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.nhentai(String target, String title,
      {super.key,
      this.initialPage = 1,
      String historySubTitle = '',
      String historyCover = ''})
      : initialEp = 1,
        readingData = NhentaiReadingData(
          title,
          target,
          historySubTitle: historySubTitle,
          historyCover: historyCover,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  _updateHistory(ComicReadingPageLogic? logic, bool updateMePage) {
    if (logic == null || logic.isLoading || logic.urls.isEmpty) return;
    if (readingData.hasEp) {
      if (logic.order == 1 && logic.index == 1) {
        history.ep = 0;
        history.page = 0;
      } else {
        if (logic.order == readingData.eps?.length &&
            logic.index == logic.length) {
          history.ep = logic.order;
          history.page = logic.length;
        } else {
          history.ep = logic.order;
          history.page = logic.index;
        }
      }
    } else {
      if (logic.index == 1) {
        history.ep = 0;
        history.page = 0;
      } else if (logic.index == logic.length) {
        history.ep = 0;
        history.page = logic.length;
      } else {
        history.ep = 1;
        history.page = logic.index;
      }
    }
    history.maxPage = logic.length;
    // 条漫连续模式记录页内精确滚动对齐比例；其他模式或页码范围外时复位为 0。
    if (logic.readingMethod == ReadingMethod.topToBottomContinuously &&
        logic.urls.isNotEmpty &&
        logic.index >= 1 &&
        logic.index <= logic.urls.length) {
      final alignment = logic.scrollAlignment;
      history.scrollOffset = alignment.isFinite
          ? alignment.clamp(-10.0, 1.0).toDouble()
          : 0.0;
    } else {
      history.scrollOffset = 0.0;
    }
    HistoryManager().saveReadHistory(history, updateMePage);
  }

  History _findOrCreateHistory(ReadingData readingData) {
    final historyManager = HistoryManager();
    final target = readingData.historyTarget;
    final history = historyManager.findSync(target);
    if (history != null) {
      // 本地漫画老历史记录打开时同步洗白标题，保证阅读器与「继续阅读」展示一致。
      if (isLocalHistoryEntry(history) && readingData.title.isNotEmpty) {
        final nextTitle = stripLeadingNumericId(readingData.title);
        if (nextTitle.isNotEmpty && nextTitle != history.title) {
          history.title = nextTitle;
          unawaited(historyManager.updateHistoryTitle(history));
        }
      }
      return history;
    }
    final newHistory = History(
      readingData.historyType,
      DateTime.now(),
      readingData.title,
      readingData.historySubTitle,
      readingData.historyCover,
      0,
      0,
      target,
    );
    unawaited(historyManager.addHistory(newHistory));
    return newHistory;
  }

  bool get useDarkBackground => appdata.appSettings.useDarkBackground;

  @override
  Widget build(BuildContext context) {
    return StateBuilder<ComicReadingPageLogic>(initState: (logic) {
      _setReaderSystemUi(showBars: false);
      if (supportsKeepScreenOn && appdata.settings[14] == "1") {
        setKeepScreenOn();
      }
      if (appdata.settings[76] == "1") {
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight
        ]);
      } else if (appdata.settings[76] == "2") {
        SystemChrome.setPreferredOrientations(
            [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
      } else if (App.isMobile) {
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
      //进入阅读器时清除内存中的缓存, 并且增大限制
      BaseImageProvider.clearCache();
      BaseImageProvider.setCacheSizeLimit(100 * 1024 * 1024);
      ImageTranslationService.instance
          .addListener(logic.refreshTranslatedImages);
      logic.openEpsView = openEpsDrawer;
      logic.onLongPressPage = () {
        final ctx = App.globalContext;
        if (ctx != null && ctx.mounted) {
          showPageActionsSheet(ctx, logic);
        }
      };
      logic.continuationIndexCallback ??= (_) {
        unawaited(syncReaderContinuationState(readingData, logic));
      };
      logic.addIndexChangeCallback(logic.continuationIndexCallback!);
      unawaited(syncReaderContinuationState(readingData, logic));
      OhosDecorBridge.holdDecorDark(this);
      if (useDarkBackground) {}
    }, dispose: (logic) {
      ImageTranslationService.instance
          .removeListener(logic.refreshTranslatedImages);
      ImageTranslationService.instance.clearQueue();
      //清除缓存并减小最大缓存
      BaseImageProvider.clearCache();
      BaseImageProvider.setCacheSizeLimit(50 * 1024 * 1024);
      logic.clearPhotoViewControllers();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      _restoreAppOrientations();
      if (logic.listenVolume != null) {
        logic.listenVolume!.stop();
        logic.listenVolume = null;
      }
      if (logic.continuationIndexCallback != null) {
        logic.removeIndexChangeCallback(logic.continuationIndexCallback!);
        logic.continuationIndexCallback = null;
      }
      unawaited(clearReaderContinuationState());
      if (supportsKeepScreenOn && appdata.settings[14] == "1") {
        cancelKeepScreenOn();
      }
      logic.runningAutoPageTurning = false;
      TapController.reset();
      ComicImage.clear();
      // 退出全屏需在释放 focusNode/控制器前发起，避免已释放资源被晚到回调访问。
      if (logic.isFullScreen) {
        logic.fullscreen();
      }
      logic.disposeResources();
      logic.dispose();
      if (logic.hasReadChapter) {
        LocalFavoritesManager()
            .onReadEnd(readingData.favoriteId, readingData.favoriteType);
        LocalFavoritesManager()
            .markAsRead(readingData.favoriteId, readingData.favoriteType);
        updateFollowUpdatesUI();
        _updateHistory(logic, true);
        unawaited(HistoryManager().flushPendingReadHistory());
      }
      if (!DownloadManager().isDownloading) {
        ImageManager.clearTasks();
      }
      // 更新漫画详情页面
      Future.microtask(() {
        if (BaseComicPage.tagsStack.isNotEmpty) {
          BaseComicPage.tagsStack.last.updateHistory(history);
        }
      });
      OhosDecorBridge.releaseDecorDark(this);
      if (useDarkBackground) {}
    }, builder: (logic) {
      Widget reader = Scaffold(
        backgroundColor: useDarkBackground ? Colors.black : null,
        endDrawerEnableOpenDragGesture: false,
        key: _scaffoldKey,
        endDrawer: Drawer(
          child: buildEpsView(),
        ),
        body: StateBuilder<ComicReadingPageLogic>(builder: (logic) {
          if (logic.isLoading || logic.loadingChapter) {
            if (logic.isLoading) loadInfo(logic);
            return const Center(
              child: CircularProgressIndicator(),
            );
          } else if (logic.urls.isNotEmpty) {
            if (logic.readingMethod == ReadingMethod.topToBottomContinuously &&
                !logic.haveUsedInitialPage &&
                initialPage != 0) {
              Future.microtask(() {
                if (logic.isDisposed) {
                  return;
                }
                final savedAlignment = history.scrollOffset;
                final savedPage = initialPage;
                // 恢复页内精确位置：alignment 必须落在 (-10.0, 1.0] 内。
                if (savedAlignment.isFinite &&
                    savedAlignment > -10.0 &&
                    savedAlignment <= 1.0 &&
                    savedAlignment != 0.0 &&
                    logic.itemScrollController.isAttached) {
                  logic.scrollAlignment = savedAlignment;
                  logic.itemScrollController.jumpTo(
                    index: savedPage - 1,
                    alignment: savedAlignment,
                  );
                } else {
                  logic.jumpToPage(savedPage);
                }
                logic.haveUsedInitialPage = true;
              });
            }
            //监听音量键
            if (appdata.settings[7] == "1") {
              if (logic.listenVolume == null) {
                logic.listenVolume = ListenVolumeController(
                    () => logic.jumpToLastPage(), () => logic.jumpToNextPage());
                logic.listenVolume!.listenVolumeChange();
              }
            } else if (logic.listenVolume != null) {
              logic.listenVolume!.stop();
              logic.listenVolume = null;
            }

            if (appdata.settings[9] == "4") {
              logic.scrollManager ??= ScrollManager(logic);
            }

            var body = Listener(
              onPointerMove: TapController.onPointerMove,
              onPointerUp: TapController.onTapUp,
              onPointerDown: TapController.onTapDown,
              behavior: HitTestBehavior.translucent,
              onPointerCancel: TapController.onTapCancel,
              child: Stack(
                children: [
                  buildComicView(
                    logic,
                    context,
                    readingData.id,
                  ),
                  if (_resolveReaderDimPercent() > 0)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: Colors.black.withValues(
                            alpha: _resolveReaderDimPercent() / 100.0,
                          ),
                        ),
                      ),
                    ),
                  if (appdata.appSettings.showPageInfoInReader &&
                      !logic.isOnChapterCommentsPage)
                    buildPageInfoText(logic, context),
                  if (appdata.appSettings.enableClockAndBatteryInfoInReader &&
                      !logic.isOnChapterCommentsPage)
                    buildStatusInfo(logic, context),
                  if (!logic.isOnChapterCommentsPage)
                    buildBottomToolBar(logic, context, readingData.hasEp),
                  if (!logic.isOnChapterCommentsPage)
                    ...buildButtons(logic, context),
                  if (!logic.isOnChapterCommentsPage)
                    buildTopToolBar(logic, context),
                ],
              ),
            );

            return KeyboardListener(
              focusNode: logic.focusNode,
              autofocus: true,
              onKeyEvent: logic.handleKeyboard,
              child: body,
            );
          } else {
            return buildErrorView(logic, context);
          }
        }),
      );
      if (PlatformUtils.isOhos) {
        reader = MediaQuery.removeViewPadding(
          context: context,
          removeTop: true,
          removeLeft: true,
          removeRight: true,
          removeBottom: true,
          child: reader,
        );
      }
      return DefaultTextStyle.merge(
        style: TextStyle(
          color: useDarkBackground ? Colors.white : null,
          fontSize: 16,
        ),
        child: reader,
      );
    });
  }

  Widget buildErrorView(ComicReadingPageLogic logic, BuildContext context) {
    return SafeArea(
        child: Stack(
      children: [
        Positioned(
          left: 8,
          top: 12,
          child: IconButton(
            icon: const Icon(
              Icons.arrow_back,
            ),
            onPressed: () => App.globalBack(),
          ),
        ),
        Positioned(
          top: MediaQuery.of(App.globalContext!).size.height / 2 - 80,
          left: 0,
          right: 0,
          child: const Align(
            alignment: Alignment.topCenter,
            child: Icon(
              Icons.error_outline,
              size: 60,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: MediaQuery.of(App.globalContext!).size.height / 2 - 10,
          child: Align(
            alignment: Alignment.topCenter,
            child: Text(
              logic.errorMessage ?? "未知错误".tl,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: MediaQuery.of(App.globalContext!).size.height / 2 + 30,
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 250,
              height: 40,
              child: Builder(
                builder: (context) {
                  // 检查是否是 Cloudflare 错误
                  final cfe =
                      CloudflareException.fromString(logic.errorMessage ?? "");
                  if (cfe != null) {
                    // Cloudflare 错误：显示验证按钮和切换章节按钮
                    return Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            onPressed: () {
                              passCloudflare(cfe, () {
                                logic.change();
                              });
                            },
                            child: Text("验证".tl),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
                            onPressed: () {
                              if (!readingData.hasEp) {
                                showToast(message: "没有其它章节".tl);
                                return;
                              }
                              if (MediaQuery.of(context).size.width > 600) {
                                showSideBar(
                                  context,
                                  buildEpsView(),
                                  title: null,
                                  addTopPadding: true,
                                  width: 400,
                                );
                              } else {
                                showModalBottomSheet(
                                  context: context,
                                  useSafeArea: false,
                                  builder: (context) {
                                    return buildEpsView();
                                  },
                                );
                              }
                            },
                            child: Text("切换章节".tl),
                          ),
                        ),
                      ],
                    );
                  } else {
                    // 普通错误：显示重试和切换章节按钮
                    return Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            onPressed: () {
                              logic.change();
                            },
                            child: Text("重试".tl),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
                            onPressed: () {
                              if (!readingData.hasEp) {
                                showToast(message: "没有其它章节".tl);
                                return;
                              }
                              if (MediaQuery.of(context).size.width > 600) {
                                showSideBar(
                                  context,
                                  buildEpsView(),
                                  title: null,
                                  addTopPadding: true,
                                  width: 400,
                                );
                              } else {
                                showModalBottomSheet(
                                  context: context,
                                  useSafeArea: false,
                                  builder: (context) {
                                    return buildEpsView();
                                  },
                                );
                              }
                            },
                            child: Text("切换章节".tl),
                          ),
                        ),
                      ],
                    );
                  }
                },
              ),
            ),
          ),
        ),
      ],
    ));
  }

  void loadInfo(ComicReadingPageLogic logic) async {
    if (!logic.isLoading) {
      return;
    }
    final token = ++logic.loadToken;
    logic.isLoading = false;
    logic.loadingChapter = true;
    logic.errorMessage = null;
    logic.urls = [];
    final order = logic.order;
    final res = await readingData.loadEp(order);
    // 页面已销毁或已切章/重载时丢弃过期结果，避免对已 dispose 的控制器操作。
    if (logic.isDisposed || token != logic.loadToken) {
      return;
    }
    logic.loadingChapter = false;
    if (logic.isLoading || order != logic.order) return;
    if (res.error) {
      logic.errorMessage = res.errorMessage;
    } else {
      logic.hasReadChapter = true;
      history.readEpisode.add(order);
      logic.urls = List.of(res.data);
      logic.syncAnimatedViewport();
    }
    logic.isLoading = false;
    logic.update();
    if (logic.jumpToLastPageOnChapterLoad && res.success) {
      logic.jumpToLastPageOnChapterLoad = false;
      // 章节内容构建完成后再跳转到末尾
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (logic.isDisposed || token != logic.loadToken || logic.urls.isEmpty) {
          return;
        }
        logic.jumpToPage(logic.urls.length);
      });
    }
  }

  Widget buildEpsView() {
    return EpsView(readingData);
  }

  void openEpsDrawer() {
    var context = App.globalContext!;
    showSideBar(
      context,
      buildEpsView(),
      title: null,
      width: 400,
      addTopPadding: true,
    );
  }

  /// Used when [ComicReadingPageLogic.readingMethod] is [ReadingMethod.topToBottomContinuously].
  ///
  /// 带真实缩略图预览的单图选择对话框（用于分享 / 收藏单图）。
  Future<int?> selectImage() async {
    var logic = StateController.find<ComicReadingPageLogic>();
    var items = logic.itemScrollListener.itemPositions.value
        .where((item) => item.index >= 0 && item.index < logic.urls.length)
        .toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    if (items.isEmpty) {
      return null;
    }
    if (items.length == 1) {
      return items[0].index;
    }
    int? res;
    await showModalBottomSheet<void>(
      context: App.globalContext!,
      showDragHandle: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.65,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Text(
                    "选择屏幕上的图片".tl,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final idx = items[i].index;
                      return _ReaderImagePreviewTile(
                        pageIndex: idx,
                        fileFuture: _getFileFromStream(
                          readingData.loadImage(
                              logic.order, idx, logic.urls[idx]),
                        ),
                        onTap: () {
                          res = idx;
                          Navigator.of(context).pop();
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    return res;
  }

  /// 条漫模式带缩略图预览的多选保存（支持单张、多张逐张保存、以及多张自动纵向拼接长图保存）。
  Future<void> _selectAndSaveImagesWebtoon(ComicReadingPageLogic logic) async {
    if (logic.urls.isEmpty) {
      showToast(message: "图片尚未加载".tl);
      return;
    }
    final visibleIndices = logic.itemScrollListener.itemPositions.value
        .where((item) => item.index >= 0 && item.index < logic.urls.length)
        .map((e) => e.index)
        .toList()
      ..sort();
    if (visibleIndices.isEmpty) {
      final fallback = (logic.index - 1).clamp(0, logic.urls.length - 1);
      visibleIndices.add(fallback);
    }

    // 扩展当前屏前后各 2 页，方便条漫跨页连选拼接
    final startIdx = (visibleIndices.first - 2).clamp(0, logic.urls.length - 1);
    final endIdx = (visibleIndices.last + 2).clamp(0, logic.urls.length - 1);
    final candidateIndices = [
      for (int idx = startIdx; idx <= endIdx; idx++) idx,
    ];
    final selected = <int>{visibleIndices.first};
    final fileFutures = <int, Future<File>>{
      for (final idx in candidateIndices)
        idx: _getFileFromStream(
          readingData.loadImage(logic.order, idx, logic.urls[idx]),
        ),
    };

    String? action;
    await showModalBottomSheet<void>(
      context: App.globalContext!,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        final cs = Theme.of(sheetCtx).colorScheme;
        return StatefulBuilder(
          builder: (context, setModalState) {
            final sortedSelected = selected.toList()..sort();
            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.78,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 16, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              "预览选图保存（已选 ${selected.length} 张）",
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              setModalState(() {
                                if (selected.length == visibleIndices.length &&
                                    visibleIndices.every(selected.contains)) {
                                  selected.clear();
                                } else {
                                  selected
                                    ..clear()
                                    ..addAll(visibleIndices);
                                }
                              });
                            },
                            child: const Text("全选当前屏"),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Flexible(
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                        itemCount: candidateIndices.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, i) {
                          final idx = candidateIndices[i];
                          final isSelected = selected.contains(idx);
                          final isOnScreen = visibleIndices.contains(idx);
                          return _ReaderImagePreviewTile(
                            pageIndex: idx,
                            fileFuture: fileFutures[idx]!,
                            selected: isSelected,
                            badgeText: isOnScreen ? "当前屏" : "邻近页",
                            onTap: () {
                              setModalState(() {
                                if (isSelected) {
                                  selected.remove(idx);
                                } else {
                                  selected.add(idx);
                                }
                              });
                            },
                          );
                        },
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: cs.outlineVariant),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: sortedSelected.isEmpty
                                  ? null
                                  : () {
                                      action = 'single';
                                      Navigator.of(sheetCtx).pop();
                                    },
                              child: Text(
                                sortedSelected.length > 1
                                    ? "逐张保存 (${sortedSelected.length})"
                                    : "保存图片",
                              ),
                            ),
                          ),
                          if (sortedSelected.length >= 2) ...[
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton(
                                onPressed: () {
                                  action = 'stitch';
                                  Navigator.of(sheetCtx).pop();
                                },
                                child: Text("拼接长图 (${sortedSelected.length})"),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    final chosen = selected.toList()..sort();
    if (action == null || chosen.isEmpty) return;

    if (action == 'single') {
      int ok = 0;
      for (final idx in chosen) {
        try {
          final file = await fileFutures[idx]!;
          if (await saveImage(file, showSuccessToast: chosen.length == 1)) {
            ok++;
          }
        } catch (_) {}
      }
      if (chosen.length > 1) {
        showToast(message: "已保存 $ok / ${chosen.length} 张图片");
      }
    } else if (action == 'stitch') {
      final controller = showLoadingDialog(
        App.globalContext!,
        barrierDismissible: false,
        allowCancel: false,
        message: "正在拼接长图...",
      );
      try {
        final paths = <String>[];
        for (final idx in chosen) {
          final file = await fileFutures[idx]!;
          paths.add(file.path);
        }
        final stitched = await stitchImageFilesVertically(paths);
        controller.close();
        if (stitched == null) {
          showToast(message: "拼接失败".tl);
          return;
        }
        final saved = await saveImageBytes(
          stitched,
          suggestedName:
              'pica_stitch_${chosen.first + 1}_${chosen.last + 1}.jpg',
          showSuccessToast: false,
        );
        if (saved) {
          showToast(message: "已拼接并保存长图");
        }
      } catch (e) {
        controller.close();
        showToast(message: "拼接失败: $e");
      }
    }
  }

  String getImageKey(int index) {
    var logic = StateController.find<ComicReadingPageLogic>();
    if (type == ComicType.ehentai) {
      return "${readingData.id}${index + 1}";
    }
    return type == ReadingType.hitomi
        ? (readingData as HitomiReadingData).images[index].hash
        : logic.urls[index];
  }

  Future<File> _getFileFromStream(Stream<DownloadProgress> stream) async {
    await for (var event in stream) {
      if (event.finished) {
        return event.getFile();
      }
    }
    throw "failed";
  }

  void share() async {
    var logic = StateController.find<ComicReadingPageLogic>();
    if (logic.urls.isEmpty) {
      return;
    }
    int? index = logic.index - 1;
    if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
      index = await selectImage();
    }
    if (index == null || index < 0 || index >= logic.urls.length) {
      return;
    }

    var file = await _getFileFromStream(
        readingData.loadImage(logic.order, index, logic.urls[index]));

    shareImage(file);
  }

  Future<String?> _persistentCurrentImage() async {
    var logic = StateController.find<ComicReadingPageLogic>();
    if (logic.urls.isEmpty) {
      return null;
    }
    int? index = logic.index - 1;
    if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
      index = await selectImage();
    }
    if (index == null || index < 0 || index >= logic.urls.length) {
      return null;
    }

    var file = await _getFileFromStream(
        readingData.loadImage(logic.order, index, logic.urls[index]));

    return persistentCurrentImage(file);
  }

  /// 切换当前页的图片收藏状态（供长按浮框调用）。
  Future<void> toggleFavoriteCurrentImage(ComicReadingPageLogic logic) async {
    try {
      final id = "${logic.data.sourceKey}-${logic.data.id}";
      var image = await _persistentCurrentImage();
      if (image != null) {
        image = image.split("/").last;
        var otherInfo = <String, dynamic>{};
        if (logic.data.type == ReadingType.ehentai) {
          otherInfo["gallery"] =
              (logic.data as EhReadingData).gallery.toJson();
        } else if (logic.data.type == ReadingType.hitomi) {
          otherInfo["hitomi"] = (readingData as HitomiReadingData)
              .images
              .map((e) => e.toMap())
              .toList();
          otherInfo["galleryId"] = readingData.id;
        } else if (logic.data.type == ReadingType.jm) {
          otherInfo["jmEpNames"] = readingData.eps!.values.toList();
          otherInfo["epsId"] =
              readingData.eps!.keys.elementAtOrNull(logic.order - 1) ??
                  readingData.id;
          otherInfo["bookId"] = readingData.id;
        }
        if (logic.data.type != ComicType.other) {
          otherInfo["eps"] = readingData.eps?.keys.toList() ?? [];
        } else {
          otherInfo["eps"] = readingData.eps;
        }
        if (logic.urls.isEmpty) return;
        final safeIdx = (logic.index - 1).clamp(0, logic.urls.length - 1);
        otherInfo["url"] = logic.urls[safeIdx];
        otherInfo["epTotalPages"] = logic.urls.length;
        var favorite = ImageFavorite(
          id,
          image,
          readingData.title,
          logic.order,
          logic.index,
          otherInfo,
        );
        if (!ImageFavoriteManager.exist(id, logic.order, logic.index)) {
          ImageFavoriteManager.add(favorite);
          showToast(message: "已添加至图片收藏".tl);
        } else {
          ImageFavoriteManager.delete(favorite);
          showToast(message: "已取消图片收藏".tl);
        }
      }
    } catch (e) {
      showToast(message: e.toString());
    }
  }

  /// 长按画面弹出 EhViewer 同款圆角底部操作浮框（保存、分享、收藏、重新加载单张图片）。
  void showPageActionsSheet(
    BuildContext context,
    ComicReadingPageLogic logic,
  ) {
    final id = "${logic.data.sourceKey}-${logic.data.id}";
    final isFav = ImageFavoriteManager.exist(id, logic.order, logic.index);
    final epName = readingData.eps?.values.elementAtOrNull(logic.order - 1);
    final pageTitle = epName != null
        ? '$epName · 第 ${logic.index} / ${logic.urls.length} 页'
        : '第 ${logic.index} / ${logic.urls.length} 页';

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        final cs = Theme.of(sheetCtx).colorScheme;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    pageTitle,
                    style: Theme.of(sheetCtx).textTheme.titleSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: Text(
                    logic.readingMethod == ReadingMethod.topToBottomContinuously
                        ? "保存 / 拼接图片"
                        : "保存单张图片".tl,
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    saveCurrentImage();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.share_outlined),
                  title: Text("分享图片".tl),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    share();
                  },
                ),
                ListTile(
                  leading: Icon(
                    isFav ? Icons.favorite : Icons.favorite_outline,
                    color: isFav ? cs.primary : null,
                  ),
                  title: Text(isFav ? "取消图片收藏".tl : "收藏此图片".tl),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    toggleFavoriteCurrentImage(logic);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.refresh_rounded),
                  title: Text("重新加载此页".tl),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    logic.reloadCurrentPage();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void saveCurrentImage() async {
    var logic = StateController.find<ComicReadingPageLogic>();
    if (logic.urls.isEmpty) {
      showToast(message: "图片尚未加载".tl);
      return;
    }
    if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
      await _selectAndSaveImagesWebtoon(logic);
      return;
    }
    int index = (logic.index - 1).clamp(0, logic.urls.length - 1);
    var file = await _getFileFromStream(
        readingData.loadImage(logic.order, index, logic.urls[index]));
    await saveImage(file);
  }
}

/// 解析阅读器护眼降亮遮罩浓度（0–70%）。兼容旧版布尔开关："0"→0%，"1"→20%，"5"~"70"→对应百分比。
int _resolveReaderDimPercent() {
  final raw = appdata.settings.length > 18 ? appdata.settings[18].trim() : "0";
  if (raw.isEmpty || raw == "0") return 0;
  if (raw == "1") return 20;
  final parsed = int.tryParse(raw);
  if (parsed == null) return 0;
  return parsed.clamp(0, 70);
}

/// 阅读器选图保存/分享用的带缩略图预览条目。
class _ReaderImagePreviewTile extends StatelessWidget {
  const _ReaderImagePreviewTile({
    required this.pageIndex,
    required this.fileFuture,
    required this.onTap,
    this.selected,
    this.badgeText,
  });

  final int pageIndex;
  final Future<File> fileFuture;
  final VoidCallback onTap;
  final bool? selected;
  final String? badgeText;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isSelected = selected ?? false;
    return Material(
      color: isSelected
          ? cs.primaryContainer.withValues(alpha: 0.45)
          : cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected
              ? cs.primary
              : cs.outlineVariant.withValues(alpha: 0.4),
          width: isSelected ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 64,
                  height: 84,
                  child: FutureBuilder<File>(
                    future: fileFuture,
                    builder: (context, snapshot) {
                      // 不在 build 期做同步 IO：FileImage 解析/解码均异步进行，失败走 errorBuilder。
                      if (snapshot.hasData) {
                        return Image.file(
                          snapshot.data!,
                          fit: BoxFit.cover,
                          cacheWidth: 200,
                          errorBuilder: (_, __, ___) => const Center(
                            child: Icon(Icons.broken_image_outlined, size: 22),
                          ),
                        );
                      }
                      if (snapshot.hasError) {
                        return Container(
                          color: cs.surfaceContainerHighest,
                          child: const Center(
                            child: Icon(Icons.broken_image_outlined, size: 22),
                          ),
                        );
                      }
                      return Container(
                        color: cs.surfaceContainerHighest,
                        child: const Center(
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "第 ${pageIndex + 1} 页",
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    if (badgeText != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        badgeText!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selected != null)
                Checkbox(
                  value: isSelected,
                  onChanged: (_) => onTap(),
                )
              else
                const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}
