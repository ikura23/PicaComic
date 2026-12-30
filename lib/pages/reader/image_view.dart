part of 'comic_reading_page.dart';

extension ScrollExtension on ScrollController {
  static double? futurePosition;

  void smoothTo(double value) {
    futurePosition ??= position.pixels;
    futurePosition = futurePosition! + value * 1.2;
    futurePosition = futurePosition!
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    animateTo(futurePosition!,
        duration: const Duration(milliseconds: 200), curve: Curves.linear);
  }
}

const Set<PointerDeviceKind> _kTouchLikeDeviceTypes = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.mouse,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

extension ImageExt on ComicReadingPage {
  /// build comic image
  Widget buildComicView(
      ComicReadingPageLogic logic, BuildContext context, String target) {
    ScrollExtension.futurePosition = null;
    Widget buildType4(Size viewport) {
      final showChapterTransitionPage = _shouldShowChapterTransitionPage(logic);
      final alignMode = appdata.getReaderSetting(
        target,
        logic.data.sourceKey,
        113,
      );
      final mediaPadding = MediaQuery.of(context).padding;
      final listPadding = switch (alignMode) {
        "2" => EdgeInsets.only(bottom: mediaPadding.bottom),
        _ => EdgeInsets.zero,
      };
      return ScrollablePositionedList.builder(
        padding: listPadding,
        itemScrollController: logic.itemScrollController,
        itemPositionsListener: logic.itemScrollListener,
        itemCount: logic.urls.length + (showChapterTransitionPage ? 1 : 0),
        addSemanticIndexes: false,
        scrollController: logic.scrollController,
        scrollBehavior: const MaterialScrollBehavior()
            .copyWith(scrollbars: false, dragDevices: _kTouchLikeDeviceTypes),
        physics: (logic.noScroll || logic.isCtrlPressed || logic.mouseScroll)
            ? const NeverScrollableScrollPhysics()
            : const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics()),
        itemBuilder: (context, index) {
          if (showChapterTransitionPage && index == logic.urls.length) {
            return _ChapterTransitionPage(
              comicTitle: readingData.title,
              currentChapterTitle:
                  readingData.eps?.values.elementAtOrNull(logic.order - 1) ??
                      "",
              nextChapterTitle:
                  readingData.eps?.values.elementAtOrNull(logic.order) ?? "",
              useDarkBackground: useDarkBackground,
            );
          }

          final width = viewport.width;
          final height = viewport.height;

          double imageWidth = width;

          if (height / width < 1.2 && appdata.settings[43] == "1") {
            imageWidth = height / 1.2;
          }

          final media = MediaQuery.of(context);
          // 预取必须与实际绘制使用同一份静态解码限宽，确保共享同一个
          // ResizeImage 缓存键，避免预取按原图尺寸重复硬解大图。
          precacheComicImage(
            logic,
            context,
            index + 1,
            target,
            logicalWidth: imageWidth,
            devicePixelRatio: media.devicePixelRatio,
          );

          ImageProvider image = createImageProvider(type, logic, index, target);
          image = applyStaticDecodeWidthLimit(
            image,
            logicalWidth: imageWidth,
            devicePixelRatio: media.devicePixelRatio,
          );
          final page = Center(
            child: ComicImage(
              filterQuality: FilterQuality.medium,
              image: image,
              width: imageWidth,
              // 连续阅读仅约束宽度，每页按实际宽高比展开。
              fit: BoxFit.contain,
              alignment: Alignment.center,
              viewportWindow: logic.animatedViewportNotifier,
              pageIndex: index,
              onInit: (state) => logic.imageStates.add(state),
              onDispose: (state) => logic.imageStates.remove(state),
            ),
          );
          if (alignMode == '0' && (index == 0 || index == logic.urls.length - 1)) {
            return _ReaderBoundary(
              viewportHeight: height,
              first: index == 0,
              last: index == logic.urls.length - 1,
              child: page,
            );
          }
          return page;
        },
      );
    }

    final decoration = BoxDecoration(
      color: useDarkBackground
          ? Colors.black
          : Theme.of(context).colorScheme.surface,
    );

    Widget buildType123() {
      final showCommentsAtEnd = _shouldShowChapterCommentsAtEnd();
      final extraPage = showCommentsAtEnd ? 1 : 0;
      return PhotoViewGallery.builder(
        backgroundDecoration: decoration,
        key: Key('${logic.readingMethod.index}_$showCommentsAtEnd'),
        reverse: appdata.settings[9] == "2",
        scrollDirection:
            appdata.settings[9] != "3" ? Axis.horizontal : Axis.vertical,
        itemCount: logic.urls.length + 2 + extraPage,
        builder: (BuildContext context, int index) {
          ImageProvider? imageProvider;
          if (index != 0 && index != logic.urls.length + 1 + extraPage) {
            if (showCommentsAtEnd && index == logic.urls.length + 1) {
              var source = ComicSource.find(readingData.sourceKey);
              var epId = readingData.eps!.keys.elementAt(logic.order - 1);
              var chapterTitle =
                  readingData.eps!.values.elementAt(logic.order - 1);
              return PhotoViewGalleryPageOptions.customChild(
                scaleStateController: PhotoViewScaleStateController(),
                child: _EmbeddedChapterCommentsPage(
                  comicId: readingData.id,
                  epId: epId,
                  source: source!,
                  comicTitle: readingData.title,
                  chapterTitle: chapterTitle,
                ),
              );
            }
            imageProvider = createImageProvider(type, logic, index - 1, target);
            imageProvider = applyStaticDecodeWidthLimit(
              imageProvider,
              logicalWidth: MediaQuery.of(context).size.width,
              devicePixelRatio: MediaQuery.of(context).devicePixelRatio,
            );
          } else {
            return PhotoViewGalleryPageOptions.customChild(
              scaleStateController: PhotoViewScaleStateController(),
              child: const SizedBox(),
            );
          }

          precacheComicImage(
            logic,
            context,
            index,
            target,
            logicalWidth: MediaQuery.of(context).size.width,
            devicePixelRatio: MediaQuery.of(context).devicePixelRatio,
          );

          BoxFit getFit() {
            switch (appdata.settings[41]) {
              case "1":
                return BoxFit.fitWidth;
              case "2":
                return BoxFit.fitHeight;
              default:
                return BoxFit.contain;
            }
          }

          logic.photoViewControllers[index] ??= PhotoViewController();

          final verticalAlignMode = appdata.getReaderSetting(
            target,
            logic.data.sourceKey,
            113,
          );
          final Alignment singlePageAlignment = switch (verticalAlignMode) {
            "1" => Alignment.topCenter,
            "2" => Alignment.bottomCenter,
            _ => Alignment.center,
          };
          final screenSize = MediaQuery.of(context).size;
          final topSafePad =
              (verticalAlignMode == "1" && appdata.settings.length > 95 && appdata.settings[95] == "1")
                  ? MediaQuery.of(context).padding.top
                  : 0.0;

          return PhotoViewGalleryPageOptions.customChild(
            controller: logic.photoViewControllers[index],
            initialScale: 1.0,
            minScale: 1.0,
            maxScale: 3.0,
            heroAttributes:
                PhotoViewHeroAttributes(tag: "$index/${logic.urls.length}"),
            child: Padding(
              padding: EdgeInsets.only(top: topSafePad),
              child: ComicImage(
                filterQuality: FilterQuality.medium,
                image: imageProvider,
                fit: getFit(),
                alignment: singlePageAlignment,
                viewportWindow: logic.animatedViewportNotifier,
                pageIndex: index - 1,
                height: verticalAlignMode == "0"
                    ? null
                    : (screenSize.height - topSafePad),
              errorBuilder: (_, error, s, retry) {
                return Center(
                  child: SizedBox(
                    height: 300,
                    width: 400,
                    child: Column(
                      children: [
                        Expanded(
                          child: Center(
                            child: Text(
                              error.toString(),
                              style: TextStyle(
                                  color: appdata.appSettings.useDarkBackground
                                      ? Colors.white
                                      : null,
                                ),
                                maxLines: 3,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Listener(
                              onPointerDown: (details) {
                                TapController.ignoreNextTap = true;
                                retry();
                              },
                              child: const SizedBox(
                                width: 84,
                                height: 36,
                                child: Center(
                                  child: Text(
                                    "Retry",
                                    style: TextStyle(color: Colors.blue),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                  );
                },
                onInit: (state) => logic.imageStates.add(state),
                onDispose: (state) => logic.imageStates.remove(state),
              ),
            ),
          );
        },
        pageController: logic.pageController,
        loadingBuilder: (context, event) => Center(
          child: SizedBox(
            width: 20.0,
            height: 20.0,
            child: CircularProgressIndicator(
              backgroundColor: context.colorScheme.surfaceContainerHigh,
              value: event == null || event.expectedTotalBytes == null
                  ? null
                  : event.cumulativeBytesLoaded / event.expectedTotalBytes!,
            ),
          ),
        ),
        onPageChanged: (i) {
          if (i == 0) {
            if (!logic.data.hasEp) {
              logic.jumpByDeviceType(1);
              return;
            }
            logic.jumpToLastChapter(jumpToLast: true);
          } else if (i == logic.urls.length + 1 + extraPage) {
            if (!logic.data.hasEp) {
              logic.jumpByDeviceType(i - 1);
              return;
            }
            logic.jumpToNextChapter();
          } else {
            logic.index = i;
            logic.isOnChapterCommentsPage =
                showCommentsAtEnd && i == logic.urls.length + 1;
            // 120Hz 热点：页码变化只需局部刷新工具栏与浮层，避免整卡重建。
            logic.update(["ToolBar", "ReaderOverlay"]);
          }
        },
      );
    }

    Widget buildComicImageOrEmpty(
        {required int imageIndex,
        required BoxFit fit,
        required Alignment alignment}) {
      if (imageIndex < 0 || imageIndex >= logic.urls.length) {
        return const SizedBox();
      }

      return ComicImage(
        key: ValueKey(imageIndex),
        image: applyStaticDecodeWidthLimit(
          createImageProvider(type, logic, imageIndex, target),
          logicalWidth: MediaQuery.of(context).size.width / 2,
          devicePixelRatio: MediaQuery.of(context).devicePixelRatio,
        ),
        fit: fit,
        alignment: alignment,
        viewportWindow: logic.animatedViewportNotifier,
        pageIndex: imageIndex,
        onInit: (state) => logic.imageStates.add(state),
        onDispose: (state) => logic.imageStates.remove(state),
      );
    }

    Widget buildType56() {
      int calcItemCount() {
        int count = logic.urls.length ~/ 2;
        if (logic.urls.length % 2 != 0) {
          count++;
        } else if (logic.singlePageForFirstScreen) {
          count++;
        }
        return count + 2;
      }

      return PhotoViewGallery.builder(
        key: Key(logic.readingMethod.index.toString()),
        backgroundDecoration: decoration,
        itemCount: calcItemCount(),
        reverse: logic.readingMethod == ReadingMethod.twoPageReversed,
        builder: (BuildContext context, int index) {
          if (index == 0 || index == calcItemCount() - 1) {
            return PhotoViewGalleryPageOptions.customChild(
                child: const SizedBox());
          }
          precacheComicImage(
            logic,
            context,
            index * 2 + 1,
            target,
            logicalWidth: MediaQuery.of(context).size.width / 2,
            devicePixelRatio: MediaQuery.of(context).devicePixelRatio,
          );

          logic.photoViewControllers[index] ??= PhotoViewController();

          int firstImage = index * 2 - 2;
          if (firstImage % 2 != 0) {
            firstImage++;
          }
          if (logic.singlePageForFirstScreen) {
            firstImage--;
          }
          var images = <int>[firstImage, firstImage + 1];
          if (logic.readingMethod == ReadingMethod.twoPageReversed) {
            images = images.reversed.toList();
          }

          final verticalAlignMode = appdata.getReaderSetting(
            target,
            logic.data.sourceKey,
            113,
          );
          final leftPageAlignment = switch (verticalAlignMode) {
            "1" => Alignment.topRight,
            "2" => Alignment.bottomRight,
            _ => Alignment.centerRight,
          };
          final rightPageAlignment = switch (verticalAlignMode) {
            "1" => Alignment.topLeft,
            "2" => Alignment.bottomLeft,
            _ => Alignment.centerLeft,
          };

          return PhotoViewGalleryPageOptions.customChild(
            controller: logic.photoViewControllers[index],
            minScale: 1.0,
            maxScale: 3.0,
            initialScale: 1.0,
            child: Row(
              children: [
                Expanded(
                  child: buildComicImageOrEmpty(
                    imageIndex: images[0],
                    fit: BoxFit.contain,
                    alignment: leftPageAlignment,
                  ),
                ),
                Expanded(
                  child: buildComicImageOrEmpty(
                    imageIndex: images[1],
                    fit: BoxFit.contain,
                    alignment: rightPageAlignment,
                  ),
                ),
              ],
            ),
          );
        },
        pageController: logic.pageController,
        onPageChanged: (i) {
          if (i == 0) {
            if (!logic.data.hasEp || logic.order == 1) {
              logic.pageController.jumpByDeviceType(1);
              return;
            }
            logic.jumpToLastChapter(jumpToLast: true);
          } else if (i == calcItemCount() - 1) {
            if (!logic.data.hasEp || logic.order == logic.data.eps?.length) {
              logic.pageController
                  .jumpByDeviceType(logic.pageController.page!.round() - 1);
              return;
            }
            logic.jumpToNextChapter();
          } else {
            logic.index = ComicReadingPageLogic.twoPageFirstPageFor(
              i,
              logic.singlePageForFirstScreen,
            ).clamp(1, logic.urls.length);
            logic.update(["ToolBar", "ReaderOverlay"]);
          }
        },
      );
    }

    Widget body;

    if (["1", "2", "3"].contains(appdata.settings[9])) {
      body = buildType123();
    } else if (appdata.settings[9] == "4") {
      logic.photoViewControllers[0] ??= PhotoViewController();
      // Use the actual reader viewport for both the zoom surface and every page.
      body = LayoutBuilder(builder: (context, constraints) {
        final viewport = constraints.constrain(
          Size(
            constraints.hasBoundedWidth ? constraints.maxWidth : MediaQuery.sizeOf(context).width,
            constraints.hasBoundedHeight ? constraints.maxHeight : MediaQuery.sizeOf(context).height,
          ),
        );
        return PhotoView.customChild(
          backgroundDecoration: decoration,
          key: Key(logic.order.toString()),
          minScale: 1.0,
          maxScale: 3.0,
          strictScale: true,
          controller: logic.photoViewControllers[0],
          onScaleEnd: (context, detail, value) {
            var prev = logic.currentScale;
            logic.currentScale = value.scale ?? 1.0;
            if ((prev <= 1.05 && logic.currentScale > 1.05) ||
                (prev > 1.05 && logic.currentScale <= 1.05)) {
              logic.update();
            }
            if (logic.currentScale <= 1.0001) {
              final controller = logic.activePhotoViewController;
              if (controller != null && controller.position != Offset.zero) {
                controller.updateMultiple(position: Offset.zero);
                return true;
              }
              return false;
            }
            if (appdata.settings[43] != "1") {
              return false;
            }
            final controller = logic.activePhotoViewController;
            if (controller == null) return false;
            return updateLocation(viewport, controller);
          },
          child: SizedBox.fromSize(size: viewport, child: buildType4(viewport)),
        );
      });
    } else {
      body = buildType56();
    }

    void onPointerSignal(PointerSignalEvent pointerSignal) {
      logic._pendingPage = null;
      logic.mouseScroll = pointerSignal.kind == PointerDeviceKind.mouse;
      if (pointerSignal is PointerScrollEvent && !logic.isCtrlPressed) {
        if (logic.readingMethod != ReadingMethod.topToBottomContinuously) {
          pointerSignal.scrollDelta.dy > 0
              ? logic.jumpToNextPage()
              : logic.jumpToLastPage();
        } else {
          if (pointerSignal.scrollDelta.dy > 0 && logic.isAtChapterEnd) {
            logic.jumpToNextChapter();
            return;
          }
          if (pointerSignal.scrollDelta.dy < 0 && logic.isAtChapterStart) {
            logic.jumpToLastChapter(jumpToLast: true);
            return;
          }
          if ((logic.scrollController.position.pixels <=
                      logic.scrollController.position.minScrollExtent + 2 &&
                  pointerSignal.scrollDelta.dy < 0) ||
              (logic.scrollController.position.pixels >=
                      logic.scrollController.position.maxScrollExtent - 2 &&
                  pointerSignal.scrollDelta.dy > 0)) {
            final controller = logic.activePhotoViewController;
            controller?.updateMultiple(
                position: controller.position -
                    Offset(0, pointerSignal.scrollDelta.dy));
          } else if (!App.isMacOS) {
            logic.scrollController.smoothTo(pointerSignal.scrollDelta.dy);
          }
        }
      }
    }

    return Positioned.fill(
      top: App.isDesktop ? MediaQuery.of(context).padding.top : 0,
      child: Listener(
        onPointerSignal: onPointerSignal,
        onPointerPanZoomUpdate: (event) {
          if (event.kind == PointerDeviceKind.trackpad &&
              logic.readingMethod == ReadingMethod.topToBottomContinuously) {
            if (event.scale == 1.0) {
              if (event.panDelta.dy < 0 && logic.isAtChapterEnd) {
                logic.jumpToNextChapter();
                return;
              }
              if (event.panDelta.dy > 0 && logic.isAtChapterStart) {
                logic.jumpToLastChapter(jumpToLast: true);
                return;
              }
              logic.scrollController.smoothTo(0 - event.panDelta.dy * 1.2);
            }
          }
        },
        onPointerDown: (details) {
          logic._pendingPage = null;
          logic.mouseScroll = false;
        },
        child: NotificationListener<ScrollUpdateNotification>(
          child: body,
          onNotification: (notification) {
            TapController.lastScrollTime = DateTime.now();
            if (!logic.scrollController.hasClients) return false;
            return true;
          },
        ),
      ),
    );
  }

  /// create a image provider
  ImageProvider createImageProvider(
      ReadingType type, ComicReadingPageLogic logic, int index, String target) {
    final provider = logic.data
        .createImageProvider(logic.order, index, logic.urls[index]);
    if (provider is FileImage) {
      return AcceleratedFileImage(provider.file, scale: provider.scale);
    }
    return provider;
  }

  /// 为静态大图应用安全 `cacheWidth` 上限。
  ///
  /// 动图相关 Provider（本地原生纹理直通的 [AcceleratedFileImage]/[FileImage]、
  /// 已落盘动图的 [FileImageProvider]）与开启画质增强 Shader 时原样返回，
  /// 绝不把动图截断成静态首帧，也不影响增强画质。
  ImageProvider applyStaticDecodeWidthLimit(
    ImageProvider provider, {
    required double logicalWidth,
    required double devicePixelRatio,
  }) {
    if (provider is ResizeImage) return provider;
    if (provider is AcceleratedFileImage || provider is FileImage) {
      return provider;
    }
    if (provider is FileImageProvider) return provider;
    if (ImageEnhanceShader.instance.isEnabled) {
      return provider;
    }
    final cacheWidth = computeStaticDecodeWidth(
      logicalWidth: logicalWidth,
      devicePixelRatio: devicePixelRatio,
    );
    // 译文 Provider 每次译文完成都会切换缓存键；记录本次限宽，供完成时
    // 连同外层 ResizeImage 缓存条目一起驱逐，避免旧原图条目滞留内存。
    if (provider is TranslatedImageProvider) {
      provider.recordCacheWidth(cacheWidth);
    }
    return ResizeImage.resizeIfNeeded(cacheWidth, null, provider);
  }

  /// check current location of [PageView], update location when it is out of range.
  bool updateLocation(Size viewport, PhotoViewController controller) {
    final width = viewport.width;
    final height = viewport.height;
    if (width / height < 1.2) {
      return false;
    }
    final currentLocation = controller.position;
    final scale = controller.scale ?? 1;
    final imageWidth = height / 1.2;
    final showWidth = width / scale;
    if (showWidth >= imageWidth && currentLocation.dx != 0) {
      controller.updateMultiple(
          position: Offset(controller.initial.position.dx, currentLocation.dy));
      return true;
    }
    if (showWidth < imageWidth) {
      final lEdge = (width - imageWidth) / 2;
      final rEdge = width - lEdge;
      final showLEdge =
          (0 - currentLocation.dx) / scale - showWidth / 2 + width / 2;
      final showREdge =
          (0 - currentLocation.dx) / scale + showWidth / 2 + width / 2;
      final updateValue = (width / 2 - (rEdge - showWidth / 2)) * scale;
      if (lEdge > showLEdge) {
        controller.updateMultiple(
            position: Offset(0 - updateValue, currentLocation.dy));
        return true;
      } else if (rEdge < showREdge) {
        controller.updateMultiple(
            position: Offset(updateValue, currentLocation.dy));
        return true;
      }
    }
    return false;
  }

  /// preload image
  void precacheComicImage(
    ComicReadingPageLogic logic,
    BuildContext context,
    int index,
    String target, {
    double? logicalWidth,
    double? devicePixelRatio,
  }) {
    if (logic.requestedLoadingItems.length != logic.urls.length) {
      logic.requestedLoadingItems = List.filled(logic.urls.length, false);
    }
    // 低内存压力期间立即暂停预取。
    if (logic.memoryPressureActive) return;
    final configured = int.tryParse(appdata.settings[28]) ?? 0;
    if (configured <= 0) return;

    // CBZ/ZIP 压缩包直读：只在后台静默解压紧邻的后面 1 页并登记落盘路径，
    // 绝不走 Flutter precacheImage 硬解码抢 CPU，滑到眼前时直接命中原生动图引擎。
    final data = logic.data;
    if (data is LocalArchiveReadingData) {
      final requested = logic.requestedLoadingItems;
      final end = (index + 1).clamp(0, requested.length);
      for (var page = index; page < end; page++) {
        if (page < 0 || page >= requested.length || requested[page]) continue;
        requested[page] = true;
        final url = logic.urls[page];
        final imageKey = data.buildImageKey(logic.order, page, url);
        unawaited(
          Future<void>(() async {
            try {
              final destPath = LocalComicMetadataStore.buildArchiveCachePath(
                bucket: 'local_archive_pages',
                archivePath: data.comic.path,
                entryName: url,
              );
              final extracted = await extractSingleArchiveEntry(
                archivePath: data.comic.path,
                entryName: url,
                destinationFilePath: destPath,
              );
              StreamImageProvider.recordResolvedFilePath(
                imageKey,
                extracted.path,
              );
            } catch (_) {
              requested[page] = false;
            }
          }),
        );
      }
      return;
    }

    final cache = PaintingBinding.instance.imageCache;
    final ahead = readerPrefetchCount(
      configured: configured,
      ios: App.isIOS,
      busy: ImageManager.haveTask,
      usedBytes: cache.currentSizeBytes,
      maximumBytes: cache.maximumSizeBytes,
      pending: cache.pendingImageCount,
      memoryPressure: logic.memoryPressureActive,
    );
    final requested = logic.requestedLoadingItems;
    final end = index + ahead;
    for (; index < end && index < requested.length; index++) {
      if (requested[index]) continue;
      final page = index;
      final provider = applyStaticDecodeWidthLimit(
        createImageProvider(type, logic, page, target),
        logicalWidth: logicalWidth ?? MediaQuery.of(context).size.width,
        devicePixelRatio:
            devicePixelRatio ?? MediaQuery.of(context).devicePixelRatio,
      );
      // 本地文件夹与已下载文件已在磁盘，跳过 Flutter precacheImage 防止把后方动图全塞进引擎硬解。
      if (provider is AcceleratedFileImage || provider is FileImageProvider) {
        requested[page] = true;
        continue;
      }
      requested[page] = true;
      precacheImage(
        provider,
        context,
        onError: (_, __) => requested[page] = false,
      );
    }
  }

  bool _shouldShowChapterCommentsAtEnd() {
    if (!readingData.hasEp ||
        readingData.eps == null ||
        readingData.eps!.isEmpty) {
      return false;
    }
    var showChapterComments =
        appdata.settings.length > 92 && appdata.settings[92] == "1";
    if (!showChapterComments) return false;
    var showAtEnd = appdata.settings.length > 99 && appdata.settings[99] == "1";
    if (!showAtEnd) return false;
    var source = ComicSource.find(readingData.sourceKey);
    if (source == null || source.chapterCommentsLoader == null) return false;
    var readingMethod =
        ReadingMethod.values[int.parse(appdata.settings[9]) - 1];
    if (readingMethod != ReadingMethod.leftToRight &&
        readingMethod != ReadingMethod.rightToLeft &&
        readingMethod != ReadingMethod.topToBottom) {
      return false;
    }
    return true;
  }

  bool _shouldShowChapterTransitionPage(ComicReadingPageLogic logic) {
    return appdata.settings[9] == "4" &&
        readingData.hasEp &&
        readingData.eps != null &&
        logic.order < readingData.eps!.length;
  }
}

class _ChapterTransitionPage extends StatelessWidget {
  const _ChapterTransitionPage({
    required this.comicTitle,
    required this.currentChapterTitle,
    required this.nextChapterTitle,
    required this.useDarkBackground,
  });

  final String comicTitle;
  final String currentChapterTitle;
  final String nextChapterTitle;
  final bool useDarkBackground;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final textColor = useDarkBackground ? Colors.white : null;

    return Container(
      width: size.width,
      height: size.height,
      color: useDarkBackground
          ? Colors.black
          : Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: EdgeInsets.only(
          left: 32,
          right: 32,
          top: size.height * 0.22,
          bottom: size.height * 0.14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "已读完:".tl,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color: textColor,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              "$currentChapterTitle $comicTitle",
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: textColor,
                height: 1.35,
              ),
            ),
            SizedBox(height: size.height * 0.13),
            Text(
              "下一章:".tl,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color: textColor,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              nextChapterTitle,
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: textColor,
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
    );
  }
}


/// 只在首尾外侧补足短页居中所需空间，解码或视口变化后在当次布局重算。
class _ReaderBoundary extends SingleChildRenderObjectWidget {
  const _ReaderBoundary({
    required this.viewportHeight,
    required this.first,
    required this.last,
    required super.child,
  });

  final double viewportHeight;
  final bool first;
  final bool last;

  @override
  _ReaderBoundaryBox createRenderObject(BuildContext context) =>
      _ReaderBoundaryBox(viewportHeight, first, last);

  @override
  void updateRenderObject(BuildContext context, _ReaderBoundaryBox renderObject) {
    renderObject.update(viewportHeight, first, last);
  }
}

class _ReaderBoundaryBox extends RenderShiftedBox {
  _ReaderBoundaryBox(this.viewportHeight, this.first, this.last) : super(null);

  double viewportHeight;
  bool first;
  bool last;

  void update(double height, bool atStart, bool atEnd) {
    if (height == viewportHeight && first == atStart && last == atEnd) return;
    viewportHeight = height;
    first = atStart;
    last = atEnd;
    markNeedsLayout();
  }

  double _space(Size childSize) =>
      ((viewportHeight - childSize.height) / 2).clamp(0.0, viewportHeight);

  Size _measure(BoxConstraints bounds, Size childSize) {
    final extra = _space(childSize);
    return bounds.constrain(Size(childSize.width,
        childSize.height + (first ? extra : 0) + (last ? extra : 0)));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _measure(constraints, child!.getDryLayout(constraints));

  @override
  void performLayout() {
    final page = child!..layout(constraints, parentUsesSize: true);
    size = _measure(constraints, page.size);
    (page.parentData! as BoxParentData).offset =
        Offset(0, first ? _space(page.size) : 0);
  }
}
