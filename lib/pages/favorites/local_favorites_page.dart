part of 'favorites_page.dart';

const _localAllFolderLabel = '^_^[%local_all%]^_^';

/// If the number of comics in a folder exceeds this limit, it will be
/// fetched asynchronously.
const _asyncDataFetchLimit = 500;

/// 按阅读状态、标签与排序模式过滤本地收藏；无筛选且默认排序时零拷贝返回。
List<FavoriteItem> filterLocalFavoriteComics(
  List<FavoriteItem> curComics, {
  required String readFilterSelect,
  required Set<String> selectedTagFilters,
  required String sortMode,
  required String folder,
}) {
  final filterRead = readFilterSelect != readFilterList[0];
  final filterTags = selectedTagFilters.isNotEmpty;
  if (!filterRead && !filterTags && sortMode == 'default') {
    return curComics;
  }

  List<FavoriteItem> filtered;
  if (!filterRead && !filterTags) {
    filtered = List<FavoriteItem>.of(curComics);
  } else {
    final requiredTags = filterTags
        ? [for (final req in selectedTagFilters) req.toLowerCase()]
        : const <String>[];
    final historyManager = HistoryManager();
    filtered = <FavoriteItem>[];
    for (final comic in curComics) {
      if (filterRead) {
        final history = historyManager.findSync(comic.target);
        if (readFilterSelect == "未完成") {
          if (!(history == null || history.page != history.maxPage)) {
            continue;
          }
        } else if (readFilterSelect == "已完成") {
          if (!(history != null && history.page == history.maxPage)) {
            continue;
          }
        }
      }
      if (filterTags) {
        final comicTagsNormalized = <String>{
          for (final t in comic.tags) ...[
            t.trim().toLowerCase(),
            if (t.contains(':')) t.split(':').last.trim().toLowerCase(),
          ],
        };
        var matched = true;
        for (final req in requiredTags) {
          if (!comicTagsNormalized.contains(req)) {
            matched = false;
            break;
          }
        }
        if (!matched) continue;
      }
      filtered.add(comic);
    }
  }

  if (sortMode == 'default' || filtered.length < 2) {
    return filtered;
  }
  switch (sortMode) {
    case 'added_desc':
      filtered.sort((a, b) => b.time.compareTo(a.time));
      break;
    case 'read_desc':
      final historyManager = HistoryManager();
      final readTimes = <FavoriteItem, int>{
        for (final c in filtered)
          c: historyManager
                  .findSync(c.target)
                  ?.time
                  .millisecondsSinceEpoch ??
              0,
      };
      filtered.sort((a, b) => readTimes[b]!.compareTo(readTimes[a]!));
      break;
    case 'updated_desc':
      final manager = LocalFavoritesManager();
      final updateTimes = <FavoriteItem, int>{
        for (final c in filtered)
          c: manager.getUpdateTime(folder, c.target, c.type) ?? 0,
      };
      filtered.sort((a, b) {
        final ua = updateTimes[a]!;
        final ub = updateTimes[b]!;
        if (ua != ub) return ub.compareTo(ua);
        return b.time.compareTo(a.time);
      });
      break;
    case 'title_asc':
      final titles = <FavoriteItem, String>{
        for (final c in filtered) c: c.name.toLowerCase(),
      };
      filtered.sort((a, b) => titles[a]!.compareTo(titles[b]!));
      break;
  }
  return filtered;
}

class _LocalFavoritesPage extends StatefulWidget {
  const _LocalFavoritesPage({required this.folder, super.key});

  final String folder;

  @override
  State<_LocalFavoritesPage> createState() => _LocalFavoritesPageState();
}

class _LocalFavoritesPageState extends State<_LocalFavoritesPage> {
  late _FavoritesPageState favPage;

  late List<FavoriteItem> comics;

  String? networkSource;
  String? networkFolder;

  Map<FavoriteItem, bool> selectedComics = {};

  var selectedLocalFolders = <String>{};

  late List<String> added = [];

  String keyword = "";
  bool searchHasUpper = false;

  bool searchMode = false;

  bool multiSelectMode = false;

  int? lastSelectedIndex;

  bool get isAllFolder => widget.folder == _localAllFolderLabel;

  LocalFavoritesManager get manager => LocalFavoritesManager();

  bool isLoading = false;

  late String readFilterSelect;
  String sortMode = "default";
  Set<String> selectedTagFilters = {};

  static const Map<String, String> _sortModeLabels = {
    'default': '默认手动顺序',
    'added_desc': '最近收藏',
    'read_desc': '最近阅读',
    'updated_desc': '最近更新',
    'title_asc': '按标题 A-Z',
  };

  /// 分页相关
  int currentPage = 1;
  int pageSize = 20;
  int maxPage = 1;
  bool liftRandomButtonForPagination = false;

  /// 获取当前显示模式（连续或分页）
  bool get isPaginationMode => appdata.settings[25] == "1";

  /// 重置分页
  void resetPagination() {
    currentPage = 1;
    maxPage = 1;
  }

  static const double _randomButtonLiftDistance = 32;
  static const double _paginationLiftTriggerDistance = 28;

  var searchResults = <FavoriteItem>[];

  void openRandomComic(List<FavoriteItem> sourceComics) {
    if (sourceComics.isEmpty) {
      showToast(message: '当前收藏为空'.tl);
      return;
    }
    final c = sourceComics[Random().nextInt(sourceComics.length)];
    try {
      final source = c.type.comicSource;
      if (source.isBuiltIn) throw "请先添加对应漫画源".tl;
      App.globalTo(() => ComicPage(
            id: c.target,
            sourceKey: source.key,
            cover: c.coverPath,
          ));
    } catch (e) {
      showToast(message: e.toString());
    }
  }

  void updateSearchResult() {
    if (keyword.trim().isEmpty) {
      setState(() {
        searchResults = comics;
      });
      return;
    }
    final tokens = keyword.split(" ");
    final nextResults = <FavoriteItem>[];
    for (final comic in comics) {
      if (_matchesKeywordTokens(tokens, comic)) {
        nextResults.add(comic);
      }
    }
    setState(() {
      searchResults = nextResults;
    });
  }

  void updateComics() {
    if (isLoading) return;
    if (isAllFolder) {
      var totalComics = manager.totalComics;
      if (totalComics < _asyncDataFetchLimit) {
        comics = manager.allComics().map((e) => e.comic).toList();
      } else {
        isLoading = true;
        Future(() async {
          var all = manager.allComics().map((e) => e.comic).toList();
          await Future.delayed(const Duration(milliseconds: 200));
          if (mounted) {
            setState(() {
              isLoading = false;
              comics = all;
            });
          }
        });
      }
    } else {
      var folderComics = manager.folderComics(widget.folder);
      if (folderComics < _asyncDataFetchLimit) {
        comics = manager.getAllComics(widget.folder);
      } else {
        isLoading = true;
        Future(() async {
          var all = manager.getAllComics(widget.folder);
          await Future.delayed(const Duration(milliseconds: 200));
          if (mounted) {
            setState(() {
              isLoading = false;
              comics = all;
            });
          }
        });
      }
    }
    // 保留当前分页位置（仅做越界钳制，避免看漫返回时无故重置到第一页）
    if (isPaginationMode) {
      final totalPages = (comics.length / pageSize).ceil();
      maxPage = totalPages < 1 ? 1 : totalPages;
      if (currentPage > maxPage) currentPage = maxPage;
      if (currentPage < 1) currentPage = 1;
    }
    setState(() {});
  }

  /// 获取分页后的漫画列表
  List<FavoriteItem> getPaginatedComics(List<FavoriteItem> sourceComics) {
    if (!isPaginationMode || searchMode) {
      return sourceComics;
    }
    maxPage = (sourceComics.length / pageSize).ceil();
    if (maxPage < 1) maxPage = 1;
    if (currentPage > maxPage) currentPage = maxPage;
    if (currentPage < 1) currentPage = 1;

    int startIndex = (currentPage - 1) * pageSize;
    int endIndex = startIndex + pageSize;
    if (endIndex > sourceComics.length) {
      endIndex = sourceComics.length;
    }
    if (startIndex >= sourceComics.length) {
      return [];
    }
    return sourceComics.sublist(startIndex, endIndex);
  }

  List<FavoriteItem> filterComics(List<FavoriteItem> curComics) {
    return filterLocalFavoriteComics(
      curComics,
      readFilterSelect: readFilterSelect,
      selectedTagFilters: selectedTagFilters,
      sortMode: sortMode,
      folder: widget.folder,
    );
  }

  List<String> _collectTopTags(List<FavoriteItem> items, {int limit = 24}) {
    final counts = <String, int>{};
    for (final c in items) {
      for (final raw in c.tags) {
        final tag = raw.contains(':') ? raw.split(':').last.trim() : raw.trim();
        if (tag.isEmpty) continue;
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.take(limit).map((e) => e.key).toList();
  }

  void _showDuplicateFavoritesDialog() {
    final allFolders = LocalFavoritesManager().folderNames;
    final byKey = <String, List<({String folder, FavoriteItem comic})>>{};
    for (final folder in allFolders) {
      for (final comic in LocalFavoritesManager().getAllComics(folder)) {
        final normTitle = comic.name
            .toLowerCase()
            .replaceAll(RegExp(r'[\s\[\]【】()（）\-_]+'), '');
        final key = comic.target.isNotEmpty
            ? 'id:${comic.target}'
            : 'title:$normTitle';
        byKey.putIfAbsent(key, () => []).add((folder: folder, comic: comic));
      }
    }
    final dupGroups = byKey.values.where((g) => g.length > 1).toList();
    if (dupGroups.isEmpty) {
      showToast(message: "未发现重复收藏");
      return;
    }

    final toRemove = <({String folder, FavoriteItem comic})>{};
    for (final group in dupGroups) {
      for (int i = 1; i < group.length; i++) {
        toRemove.add(group[i]);
      }
    }

    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return AlertDialog(
              title: Text("发现 ${dupGroups.length} 组重复收藏"),
              content: SizedBox(
                width: 420,
                height: 380,
                child: ListView.builder(
                  itemCount: dupGroups.length,
                  itemBuilder: (_, gi) {
                    final group = dupGroups[gi];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 4),
                          child: Text(
                            group.first.comic.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.titleSmall,
                          ),
                        ),
                        for (final item in group)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text("收藏夹：${item.folder}"),
                            subtitle: Text(
                              item.comic.time,
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                            value: toRemove.contains(item),
                            onChanged: (checked) {
                              setModalState(() {
                                if (checked == true) {
                                  final selectedInGroup =
                                      group.where(toRemove.contains).length;
                                  if (selectedInGroup >= group.length - 1) {
                                    showToast(message: "每组至少保留 1 份收藏");
                                    return;
                                  }
                                  toRemove.add(item);
                                } else {
                                  toRemove.remove(item);
                                }
                              });
                            },
                          ),
                        const Divider(height: 8),
                      ],
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(),
                  child: Text("取消".tl),
                ),
                FilledButton(
                  onPressed: toRemove.isEmpty
                      ? null
                      : () {
                          for (final item in toRemove) {
                            LocalFavoritesManager().deleteComicWithTarget(
                              item.folder,
                              item.comic.target,
                              item.comic.type,
                            );
                          }
                          Navigator.of(dialogCtx).pop();
                          updateComics();
                          showToast(message: "已清理 ${toRemove.length} 条重复收藏");
                        },
                  child: Text("清理选中 (${toRemove.length})"),
                ),
              ],
            );
          },
        );
      },
    );
  }

  bool matchKeyword(String keyword, FavoriteItem comic) {
    return _matchesKeywordTokens(keyword.split(" "), comic);
  }

  bool _matchesKeywordTokens(List<String> tokens, FavoriteItem comic) {
    for (final k in tokens) {
      if (k.isEmpty) continue;
      if (checkKeyWordMatch(k, comic.name, false)) {
        continue;
      } else if (comic.author.isNotEmpty && checkKeyWordMatch(k, comic.author, false)) {
        continue;
      } else if (comic.tags.any((tag) {
        if (checkKeyWordMatch(k, tag, true)) {
          return true;
        } else if (tag.contains(':') && checkKeyWordMatch(k, tag.split(':')[1], true)) {
          return true;
        } else if (App.locale.languageCode != 'en' &&
            checkKeyWordMatch(k, tag.translateTagsToCN, true)) {
          return true;
        }
        return false;
      })) {
        continue;
      } else if (checkKeyWordMatch(k, comic.author, true)) {
        continue;
      }
      return false;
    }
    return true;
  }

  bool checkKeyWordMatch(String keyword, String compare, bool needEqual) {
    String temp = compare;
    // 没有大写的话, 就转成小写比较, 避免搜索需要注意大小写
    if (!searchHasUpper) {
      temp = temp.toLowerCase();
    }
    if (needEqual) {
      return keyword == temp;
    }
    return temp.contains(keyword);
  }

  // Convert keyword to traditional Chinese to match comics
  bool matchKeywordT(String keyword, FavoriteItem comic) {
    return false; // Simplified for now
  }

  // Convert keyword to simplified Chinese to match comics
  bool matchKeywordS(String keyword, FavoriteItem comic) {
    return false; // Simplified for now
  }

  @override
  void initState() {
    readFilterSelect = (appdata.implicitData.length > 1 &&
            readFilterList.contains(appdata.implicitData[1]))
        ? appdata.implicitData[1]
        : readFilterList[0];
    if (!isAllFolder) {
      var syncs = LocalFavoritesManager().folderSync;
      var sync = syncs.firstWhereOrNull((s) => s.folderName == widget.folder);
      if (sync != null) {
        networkSource = sync.key;
        var data = jsonDecode(sync.syncData);
        networkFolder = data['folderId']?.toString();
      }
    } else {
      networkSource = null;
      networkFolder = null;
    }
    comics = [];
    updateComics();
    LocalFavoritesManager().changeVersion.addListener(_onFavoritesChanged);
    super.initState();
  }

  void _onFavoritesChanged() {
    if (!mounted) return;
    updateComics();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    favPage = context.findAncestorStateOfType<_FavoritesPageState>()!;
  }

  @override
  void dispose() {
    LocalFavoritesManager().changeVersion.removeListener(_onFavoritesChanged);
    scrollController.dispose();
    super.dispose();
  }

  void selectAll() {
    setState(() {
      if (searchMode) {
        selectedComics = {for (var c in searchResults) c: true};
      } else {
        selectedComics = {for (var c in comics) c: true};
      }
    });
  }

  void invertSelection() {
    setState(() {
      if (searchMode) {
        for (var c in searchResults) {
          if (selectedComics.containsKey(c)) {
            selectedComics.remove(c);
          } else {
            selectedComics[c] = true;
          }
        }
      } else {
        for (var c in comics) {
          if (selectedComics.containsKey(c)) {
            selectedComics.remove(c);
          } else {
            selectedComics[c] = true;
          }
        }
      }
    });
  }

  void _updateRandomButtonLift(
    ScrollMetrics metrics, {
    required bool showPaginationControls,
  }) {
    final shouldLift =
        showPaginationControls &&
        metrics.maxScrollExtent > 0 &&
        metrics.pixels >=
            (metrics.maxScrollExtent - _paginationLiftTriggerDistance)
                .clamp(0, double.infinity);
    if (shouldLift == liftRandomButtonForPagination || !mounted) {
      return;
    }
    setState(() {
      liftRandomButtonForPagination = shouldLift;
    });
  }

  bool downloadComic(FavoriteItem c) {
    return c.addDownload();
  }

  void downloadSelected() {
    int count = 0;
    for (var c in selectedComics.keys) {
      if (downloadComic(c)) {
        count++;
      }
    }
    if (count > 0) {
      showToast(
        message: "Added @c comics to download queue.".tlParams({"c": count.toString()}),
      );
    }
  }

  var scrollController = ScrollController();

  Widget _buildGlassToolbarIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color? color,
  }) {
    if (!enableLiquidGlassUi) {
      return IconButton(
        icon: Icon(icon, color: color),
        onPressed: onTap,
      );
    }
    return IconTheme(
      data: IconThemeData(color: color),
      child: GlassIconActionButton(
        icon: icon,
        tooltip: tooltip,
        onTap: onTap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = bottomOverlayInsetOf(context);
    var title = favPage.folder ?? "未选择".tl;
    if (title == _localAllFolderLabel) {
      title = "全部".tl;
    }

    var displayComics = searchMode ? searchResults : comics;
    displayComics = filterComics(displayComics);
    final showPaginationControls =
        isPaginationMode &&
        !searchMode &&
        !multiSelectMode &&
        displayComics.isNotEmpty;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scrollController.hasClients) {
        return;
      }
      _updateRandomButtonLift(
        scrollController.position,
        showPaginationControls: showPaginationControls,
      );
    });

    // 应用分页（仅在非搜索模式下）
    var paginatedComics = getPaginatedComics(displayComics);

    Widget body = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis != Axis.vertical) {
          return false;
        }
        _updateRandomButtonLift(
          notification.metrics,
          showPaginationControls: showPaginationControls,
        );
        return false;
      },
      child: AppScrollBar(
        controller: scrollController,
        topPadding: MediaQuery.of(context).padding.top + 52,
        bottomPadding: bottomInset,
        child: ScrollConfiguration(
          behavior: const ScrollBehavior().copyWith(scrollbars: false),
          child: CustomScrollView(
            key: PageStorageKey('local_scroll_${widget.folder}'),
            controller: scrollController,
            slivers: [
        if (!searchMode && !multiSelectMode)
          SliverPersistentHeader(
            pinned: true,
            delegate: _LocalFavoritesAppBarDelegate(
              title: title,
              topPadding: MediaQuery.of(context).padding.top,
              leading: MediaQuery.of(context).size.width <= _kTwoPanelChangeWidth
                  ? _buildGlassToolbarIcon(
                      icon: Icons.menu,
                      tooltip: "菜单".tl,
                      color: Theme.of(context).colorScheme.primary,
                      onTap: favPage.showFolderSelector,
                    )
                  : null,
              titleGesture: MediaQuery.of(context).size.width < _kTwoPanelChangeWidth
                  ? favPage.showFolderSelector
                  : null,
              actions: [
              if (networkSource != null && !isAllFolder)
                Tooltip(
                  message: "同步".tl,
                  child: Flyout(
                    flyoutBuilder: (context) {
                      final GlobalKey<_SelectUpdatePageNumState>
                          selectUpdatePageNumKey =
                          GlobalKey<_SelectUpdatePageNumState>();
                      var updatePageWidget = _SelectUpdatePageNum(
                        networkSource: networkSource!,
                        networkFolder: networkFolder,
                        key: selectUpdatePageNumKey,
                      );
                      return FlyoutContent(
                        title: "同步".tl,
                        content: updatePageWidget,
                        actions: [
                          Button.filled(
                            child: Text("更新".tl),
                            onPressed: () {
                              context.pop();
                              importNetworkFolder(
                                networkSource!,
                                selectUpdatePageNumKey
                                    .currentState!.updatePageNum,
                                widget.folder,
                                networkFolder,
                              ).then(
                                (value) {
                                  updateComics();
                                },
                              );
                            },
                          ),
                        ],
                      );
                    },
                    child: Builder(builder: (context) {
                      return _buildGlassToolbarIcon(
                        icon: Icons.sync,
                        tooltip: "同步".tl,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        onTap: () {
                          Flyout.of(context).show();
                        },
                      );
                    }),
                  ),
                ),
              Tooltip(
                message: "筛选与排序",
                child: _buildGlassToolbarIcon(
                  icon: Icons.sort_rounded,
                  tooltip: "筛选与排序",
                  color: (readFilterSelect != "全部" ||
                          sortMode != "default" ||
                          selectedTagFilters.isNotEmpty)
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                  onTap: () {
                    final availableTags = _collectTopTags(comics);
                    showDialog(
                      context: context,
                      builder: (context) {
                        return _LocalFavoritesFilterDialog(
                          initReadFilterSelect: readFilterSelect,
                          initSortMode: sortMode,
                          initSelectedTags: selectedTagFilters,
                          availableTags: availableTags,
                          sortModeLabels: _sortModeLabels,
                          updateConfig: (readFilter, nextSort, nextTags) {
                            setState(() {
                              readFilterSelect = readFilter;
                              sortMode = nextSort;
                              selectedTagFilters = nextTags;
                            });
                            updateComics();
                          },
                        );
                      },
                    );
                  },
                ),
              ),
              Tooltip(
                message: "搜索".tl,
                child: _buildGlassToolbarIcon(
                  icon: Icons.search,
                  tooltip: "搜索".tl,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  onTap: () {
                    keyword = "";
                    searchMode = true;
                    updateSearchResult();
                  },
                ),
              ),
              if (!isAllFolder)
                MenuButton(
                  entries: [
                    MenuEntry(
                      icon: Icons.edit_outlined,
                      text: "重命名".tl,
                      onClick: () {
                        showDialog(
                          context: App.globalContext!,
                          builder: (context) => RenameFolderDialog(widget.folder),
                        ).then((_) => favPage.folderList?.updateFolders());
                      },
                    ),
                    MenuEntry(
                      icon: Icons.reorder,
                      text: "排序".tl,
                      onClick: () {
                        App.globalTo(() => LocalFavoritesFolder(widget.folder));
                      },
                    ),
                    MenuEntry(
                      icon: Icons.upload_file,
                      text: "导出".tl,
                      onClick: () async {
                        var json = LocalFavoritesManager().folderToJsonString(widget.folder);
                        await exportStringDataAsFile(json, "${widget.folder}.json");
                      },
                    ),
                    MenuEntry(
                      icon: Icons.update,
                      text: "更新漫画信息".tl,
                      onClick: () {
                        UpdateFavoritesInfoDialog.show(comics, widget.folder);
                      },
                    ),
                    MenuEntry(
                      icon: Icons.cleaning_services_outlined,
                      text: "扫描重复收藏",
                      onClick: _showDuplicateFavoritesDialog,
                    ),
                    MenuEntry(
                      icon: Icons.delete_outline,
                      text: "删除收藏夹".tl,
                      color: context.colorScheme.error,
                      onClick: () {
                        showConfirmDialog(
                          context: App.globalContext!,
                          title: "删除".tl,
                          content: "Delete folder '@f' ?".tlParams({"f": widget.folder}),
                          onConfirm: () {
                            favPage.setFolder(false, null);
                            LocalFavoritesManager().deleteFolder(widget.folder);
                            favPage.folderList?.updateFolders();
                          },
                        );
                      },
                    ),
                  ],
                ),
            ],
            ),
          )
        else if (multiSelectMode)
          SliverAppBar(
            pinned: true,
            leading: Tooltip(
              message: "取消".tl,
              child: _buildGlassToolbarIcon(
                icon: Icons.close,
                tooltip: "取消".tl,
                onTap: () {
                  setState(() {
                    multiSelectMode = false;
                    selectedComics.clear();
                  });
                },
              ),
            ),
            title: Text(
                "已选择 @c 本漫画".tlParams({"c": selectedComics.length.toString()})),
            actions: [
              MenuButton(entries: [
                if (!isAllFolder)
                  MenuEntry(
                      icon: Icons.drive_file_move,
                      text: "移动到文件夹".tl,
                      onClick: () => favoriteOption('move')),
                if (!isAllFolder)
                  MenuEntry(
                      icon: Icons.copy,
                      text: "复制到文件夹".tl,
                      onClick: () => favoriteOption('add')),
                MenuEntry(
                    icon: Icons.select_all,
                    text: "全选".tl,
                    onClick: selectAll),
                MenuEntry(
                    icon: Icons.deselect,
                    text: "取消选择".tl,
                    onClick: () => setState(() => selectedComics.clear())),
                MenuEntry(
                    icon: Icons.flip,
                    text: "反选".tl,
                    onClick: invertSelection),
                if (!isAllFolder)
                  MenuEntry(
                      icon: Icons.delete_outline,
                      text: "删除漫画".tl,
                      color: context.colorScheme.error,
                      onClick: () {
                        showConfirmDialog(
                          context: context,
                          title: "删除".tl,
                          content: "删除 @c 本漫画？"
                              .tlParams({"c": selectedComics.length.toString()}),
                          btnColor: context.colorScheme.error,
                          onConfirm: () {
                            _deleteComicWithId();
                          },
                        );
                      }),
                MenuEntry(
                  icon: Icons.download,
                  text: "下载".tl,
                  onClick: downloadSelected,
                ),
                if (selectedComics.length == 1)
                  MenuEntry(
                    icon: Icons.edit_note,
                    text: "编辑标签".tl,
                    onClick: () {
                      _editTags(selectedComics.keys.first);
                    },
                  ),
                MenuEntry(
                  icon: Icons.update,
                  text: "更新漫画信息".tl,
                  onClick: () {
                    UpdateFavoritesInfoDialog.show(
                      selectedComics.keys.toList(),
                      widget.folder,
                    );
                  },
                ),
                if (selectedComics.length == 1)
                  MenuEntry(
                    icon: Icons.copy,
                    text: "复制标题".tl,
                    onClick: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: selectedComics.keys.first.name,
                        ),
                      );
                      showToast(message: "已复制".tl);
                    },
                  ),
                if (selectedComics.length == 1)
                  MenuEntry(
                    icon: Icons.chrome_reader_mode_outlined,
                    text: "阅读".tl,
                    onClick: () {
                      final c = selectedComics.keys.first;
                      _readComic(c);
                    },
                  ),
                if (selectedComics.length == 1)
                  MenuEntry(
                    icon: Icons.arrow_forward_ios,
                    text: "查看详情".tl,
                    onClick: () {
                      final c = selectedComics.keys.first;
                      try {
                        final source = c.type.comicSource;
                        if (source.isBuiltIn) throw "请先添加对应漫画源".tl;
                        App.mainNavigatorKey?.currentContext?.to(() => ComicPage(
                              id: c.target,
                              sourceKey: source.key,
                            ));
                      } catch (e) {
                        showToast(message: e.toString());
                      }
                    },
                  ),
              ]),
            ],
          )
        else if (searchMode)
          SliverAppBar(
            pinned: true,
            leading: Tooltip(
              message: "取消".tl,
              child: _buildGlassToolbarIcon(
                icon: Icons.close,
                tooltip: "取消".tl,
                onTap: () {
                  setState(() {
                    searchMode = false;
                  });
                },
              ),
            ),
            title: enableLiquidGlassUi
                ? GlassSurface(
                    height: 42,
                    borderRadius: 20,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Center(
                      child: TextField(
                        autofocus: true,
                        decoration: InputDecoration(
                          hintText: "搜索".tl,
                          border: InputBorder.none,
                        ),
                        onChanged: (s) {
                          keyword = s;
                          searchHasUpper = s.toLowerCase() != s;
                          updateSearchResult();
                        },
                      ),
                    ),
                  )
                : TextField(
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: "搜索".tl,
                      border: InputBorder.none,
                    ),
                    onChanged: (s) {
                      keyword = s;
                      searchHasUpper = s.toLowerCase() != s;
                      updateSearchResult();
                    },
                  ),
          ),
        // 顶部分页控件（在AppBar下方）
        if (isPaginationMode && !searchMode && !multiSelectMode && displayComics.isNotEmpty)
          _buildPaginationSliver(context),
        if (isLoading)
          const SliverFillRemaining(
            child: Center(child: CircularProgressIndicator()),
          )
        else if (displayComics.isEmpty)
          SliverFillRemaining(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.folder_open,
                    size: 64,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    "这里什么都没有".tl,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  RichText(
                    text: TextSpan(
                      style: Theme.of(context).textTheme.bodyMedium,
                      children: [
                        TextSpan(
                          text: '前往'.tl,
                        ),
                        TextSpan(
                          text: '探索页面'.tl,
                        ),
                        TextSpan(
                          text: '寻找漫画'.tl,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          SliverGrid(
            key: ValueKey('favorites_grid_$currentPage'),
            gridDelegate: SliverGridDelegateWithComics(),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                var comic = paginatedComics[index];
                var tile = LocalFavoriteTile(
                  comic,
                  widget.folder,
                  () {
                    setState(() {
                      comics.remove(comic);
                    });
                  },
                  true,
                  onLongPressed: () {
                    setState(() {
                      multiSelectMode = true;
                      selectedComics[comic] = true;
                    });
                  },
                  onTap: () {
                    if (multiSelectMode) {
                      setState(() {
                        if (selectedComics.containsKey(comic)) {
                          selectedComics.remove(comic);
                        } else {
                          selectedComics[comic] = true;
                        }
                      });
                      return true;
                    }
                    return false;
                  },
                );

                Color? color;
                if (selectedComics.containsKey(comic)) {
                  color = Theme.of(context).colorScheme.surfaceContainerHighest;
                }
                return AnimatedContainer(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  margin: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
                  duration: const Duration(milliseconds: 160),
                  child: tile,
                );
              },
              childCount: paginatedComics.length,
            ),
          ),
        // 底部分页控件
        if (showPaginationControls)
          _buildPaginationSliver(context),
        SliverToBoxAdapter(
          child: SizedBox(height: bottomInset),
        ),
        ],
          ),
        ),
      ),
    );

    return Stack(
      children: [
        Positioned.fill(child: body),
        AnimatedPositioned(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          right: 16,
          bottom:
              MediaQuery.of(context).padding.bottom +
              bottomInset +
              16 +
              (showPaginationControls && liftRandomButtonForPagination
                  ? _randomButtonLiftDistance
                  : 0),
          child: Tooltip(
            message: '随机'.tl,
            child: enableLiquidGlassUi
                ? GlassIconActionButton(
                    icon: Icons.shuffle,
                    tooltip: '随机'.tl,
                    onTap: () => openRandomComic(displayComics),
                    size: 56,
                  )
                : FloatingActionButton(
                    heroTag: 'local_fav_random_${widget.folder}',
                    onPressed: () => openRandomComic(displayComics),
                    child: const Icon(Icons.shuffle),
                  ),
          ),
        ),
      ],
    );
  }

  /// 构建分页控件
  Widget _buildPaginationSliver(BuildContext context) {
    return SliverToBoxAdapter(
      child: Row(
        children: [
          FilledButton(
            onPressed: currentPage > 1
                ? () {
                    setState(() {
                      currentPage--;
                      scrollController.animateTo(
                        0,
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOut,
                      );
                    });
                  }
                : null,
            child: Text("后退".tl),
          ).fixWidth(84),
          Expanded(
            child: Center(
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () async {
                    int? page = await showDialog<int>(
                      context: context,
                      builder: (context) {
                        TextEditingController controller =
                            TextEditingController(text: currentPage.toString());
                        return ContentDialog(
                          title: "输入页码".tl,
                          content: TextField(
                            controller: controller,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: "页码".tl,
                              hintText: "1-$maxPage",
                            ),
                            inputFormatters: <TextInputFormatter>[
                              FilteringTextInputFormatter.digitsOnly
                            ],
                          ).paddingHorizontal(16),
                          actions: [
                            Button.filled(
                              onPressed: () {
                                int? p = int.tryParse(controller.text);
                                if (p != null && p >= 1 && p <= maxPage) {
                                  Navigator.pop(context, p);
                                } else {
                                  showToast(message: "页码无效".tl);
                                }
                              },
                              child: Text("确认".tl),
                            ),
                          ],
                        );
                      },
                    );
                    if (page != null) {
                      setState(() {
                        currentPage = page;
                        scrollController.animateTo(
                          0,
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOut,
                        );
                      });
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Text("${"页面".tl} $currentPage / $maxPage"),
                  ),
                ),
              ),
            ),
          ),
          FilledButton(
            onPressed: currentPage < maxPage
                ? () {
                    setState(() {
                      currentPage++;
                      scrollController.animateTo(
                        0,
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOut,
                      );
                    });
                  }
                : null,
            child: Text("前进".tl),
          ).fixWidth(84),
        ],
      ).paddingVertical(8).paddingHorizontal(16),
    );
  }

  void _deleteComicWithId() {
    for (var c in selectedComics.keys) {
      LocalFavoritesManager().deleteComic(widget.folder, c);
    }
    setState(() {
      selectedComics.clear();
      multiSelectMode = false;
      updateComics();
    });
  }

  void favoriteOption(String type) {
    var folders = LocalFavoritesManager().folderNames;
    folders.remove(widget.folder);

    showDialog(
      context: App.globalContext!,
      builder: (context) {
        String? selectedFolder;

        return StatefulBuilder(builder: (context, setState) {
          return ContentDialog(
            title: type == 'move' ? "移动到文件夹".tl : "复制到文件夹".tl,
            content: ListTile(
              title: Text("文件夹".tl),
              trailing: DropdownButton<String>(
                value: selectedFolder,
                items: folders.map((f) => DropdownMenuItem(
                  value: f,
                  child: Text(f),
                )).toList(),
                onChanged: (v) {
                  setState(() {
                    selectedFolder = v;
                  });
                },
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () {
                  if (selectedFolder != null) {
                    for (var c in selectedComics.keys) {
                      if (type == 'move') {
                        LocalFavoritesManager().deleteComic(widget.folder, c);
                      }
                      LocalFavoritesManager().addComic(selectedFolder!, c);
                    }
                    Navigator.of(context).pop();
                    setState(() {
                      selectedComics.clear();
                      multiSelectMode = false;
                      updateComics();
                    });
                  }
                },
                child: Text("确认".tl),
              ),
            ],
          );
        });
      },
    );
  }

  void _readComic(FavoriteItem c) async {
    if (DownloadManager().isExists(c.toDownloadId())) {
      var download = await DownloadManager().getComicOrNull(c.toDownloadId());
      if (download != null) {
        download.read();
        return;
      }
    }

    late final ComicSource comicSource;
    try {
      comicSource = c.type.comicSource;
      if (comicSource.isBuiltIn) throw "请先添加对应漫画源".tl;
      if (comicSource.loadComicInfo == null ||
          comicSource.loadComicPages == null) {
        throw "漫画源不支持阅读".tl;
      }
    } catch (e) {
      showToast(message: e.toString());
      return;
    }

    bool cancel = false;
    var dialog = showLoadingDialog(
      App.globalContext!,
      onCancel: () => cancel = true,
      barrierDismissible: false,
    );

    try {
      var res = await comicSource.loadComicInfo!(c.target);
      if (cancel) return;
      dialog.close();
      if (res.error) {
        showToast(message: res.errorMessage ?? "Error");
      } else {
        var history = await HistoryManager().find(c.target);
        App.globalTo(
          () => ComicReadingPage(
            CustomReadingData(
              c.target,
              res.data.title,
              comicSource,
              res.data.chapters,
              historySubTitle: res.data.subTitle ?? '',
              historyCover: res.data.cover,
            ),
            history?.page ?? 1,
            history?.ep ?? 1,
          ),
        );
      }
    } catch (e) {
      if (!cancel) showToast(message: e.toString());
    } finally {
      if (!cancel) dialog.close();
    }
  }

  void _editTags(FavoriteItem comic) {
    showDialog(
        context: App.globalContext!,
        builder: (context) {
          var tags = comic.tags;
          var controller = TextEditingController();
          return ContentDialog(
            title: "编辑标签".tl,
            content: StatefulBuilder(
                builder: (context, setState) => SizedBox(
                      width: 400,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Wrap(
                            children: tags
                                .map((e) => Container(
                                      margin: const EdgeInsets.all(4),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 6),
                                      decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .secondaryContainer,
                                          borderRadius:
                                              BorderRadius.circular(8)),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(e),
                                          const SizedBox(
                                            width: 4,
                                          ),
                                          InkWell(
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            child: const Icon(
                                              Icons.close,
                                              size: 20,
                                            ),
                                            onTap: () {
                                              tags.remove(e);
                                              setState(() {});
                                            },
                                          )
                                        ],
                                      ),
                                    ))
                                .toList(),
                          ),
                          const SizedBox(
                            height: 8,
                          ),
                          SizedBox(
                            height: 56,
                            child: TextField(
                              controller: controller,
                              decoration: InputDecoration(
                                border: const UnderlineInputBorder(),
                                suffix: IconButton(
                                  icon: const Icon(Icons.add),
                                  onPressed: () {
                                    var value = controller.text;
                                    if (value.isNotEmpty) {
                                      controller.clear();
                                      tags.add(value);
                                      setState(() {});
                                    }
                                  },
                                ).paddingTop(8),
                              ),
                              onSubmitted: (value) {
                                if (value.isNotEmpty) {
                                  tags.add(value);
                                  controller.clear();
                                  setState(() {});
                                }
                              },
                            ),
                          ).paddingHorizontal(16),
                        ],
                      ),
                    )),
            actions: [
              Button.filled(
                onPressed: () {
                  LocalFavoritesManager().editTags(
                      comic.target, widget.folder, tags);
                  App.globalBack();
                  updateComics();
                },
                child: Text("提交".tl),
              ),
            ],
          );
        });
  }
}

class _LocalFavoritesFilterDialog extends StatefulWidget {
  const _LocalFavoritesFilterDialog({
    required this.initReadFilterSelect,
    required this.initSortMode,
    required this.initSelectedTags,
    required this.availableTags,
    required this.sortModeLabels,
    required this.updateConfig,
  });

  final String initReadFilterSelect;
  final String initSortMode;
  final Set<String> initSelectedTags;
  final List<String> availableTags;
  final Map<String, String> sortModeLabels;
  final void Function(String readFilter, String sortMode, Set<String> tags)
      updateConfig;

  @override
  State<_LocalFavoritesFilterDialog> createState() =>
      _LocalFavoritesFilterDialogState();
}

const readFilterList = ['全部', '未完成', '已完成'];

class _LocalFavoritesFilterDialogState
    extends State<_LocalFavoritesFilterDialog> {
  late String readFilter = readFilterList.contains(widget.initReadFilterSelect)
      ? widget.initReadFilterSelect
      : readFilterList[0];
  late String sortMode = widget.sortModeLabels.containsKey(widget.initSortMode)
      ? widget.initSortMode
      : 'default';
  late Set<String> selectedTags = Set<String>.from(widget.initSelectedTags);

  @override
  Widget build(BuildContext context) {
    final sortKeys = widget.sortModeLabels.keys.toList();
    final sortLabels = widget.sortModeLabels.values.toList();
    return AlertDialog(
      title: const Text("筛选与排序"),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text("过滤阅读状态".tl),
                trailing: Select(
                  current: readFilter.tl,
                  values: readFilterList.map((e) => e.tl).toList(),
                  minWidth: 84,
                  onTap: (index) {
                    setState(() {
                      readFilter = readFilterList[index];
                    });
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text("排序方式"),
                trailing: Select(
                  current: widget.sortModeLabels[sortMode] ?? '默认手动顺序',
                  values: sortLabels,
                  minWidth: 112,
                  onTap: (index) {
                    setState(() {
                      sortMode = sortKeys[index];
                    });
                  },
                ),
              ),
              if (widget.availableTags.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      "按标签筛选",
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const Spacer(),
                    if (selectedTags.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(() => selectedTags.clear()),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text("清空标签"),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in widget.availableTags)
                      FilterChip(
                        label: Text(
                          App.locale.languageCode == 'zh'
                              ? tag.translateTagsToCN
                              : tag,
                        ),
                        selected: selectedTags.contains(tag),
                        onSelected: (v) {
                          setState(() {
                            if (v) {
                              selectedTags.add(tag);
                            } else {
                              selectedTags.remove(tag);
                            }
                          });
                        },
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            setState(() {
              readFilter = '全部';
              sortMode = 'default';
              selectedTags.clear();
            });
          },
          child: const Text("重置"),
        ),
        FilledButton(
          onPressed: () {
            appdata.implicitData[1] = readFilter;
            appdata.writeImplicitData();
            widget.updateConfig(readFilter, sortMode, selectedTags);
            Navigator.of(context).pop();
          },
          child: Text("确认".tl),
        ),
      ],
    );
  }
}

class _SelectUpdatePageNum extends StatefulWidget {
  const _SelectUpdatePageNum({
    required this.networkSource,
    this.networkFolder,
    super.key,
  });

  final String? networkFolder;
  final String networkSource;

  @override
  State<_SelectUpdatePageNum> createState() => _SelectUpdatePageNumState();
}

class _SelectUpdatePageNumState extends State<_SelectUpdatePageNum> {
  int updatePageNum = 9999999;

  String get _allPageText => '全部'.tl;

  List<String> get pageNumList =>
      ['1', '2', '3', '5', '10', '20', '50', '100', '200', _allPageText];

  @override
  void initState() {
    updatePageNum = appdata.favoriteUpdatePages;
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    var source = ComicSource.find(widget.networkSource);
    var sourceName = source?.name ?? widget.networkSource;
    var text = "文件夹已关联到 @source".tlParams({
      "source": sourceName,
    });
    if (widget.networkFolder != null && widget.networkFolder!.isNotEmpty) {
      text += "\n${"源文件夹".tl}: ${widget.networkFolder}";
    }

    return Column(
      children: [
        Row(
          children: [Text(text)],
        ),
        Row(
          children: [
            Text("按最新收藏更新页数".tl),
            const Spacer(),
            Select(
              current: updatePageNum.toString() == '9999999'
                  ? _allPageText
                  : updatePageNum.toString(),
              values: pageNumList,
              minWidth: 48,
              onTap: (index) {
                setState(() {
                  updatePageNum = int.parse(pageNumList[index] == _allPageText
                      ? '9999999'
                      : pageNumList[index]);
                  appdata.implicitData[16] = updatePageNum.toString();
                  appdata.writeImplicitData();
                });
              },
            )
          ],
        ),
      ],
    );
  }
}

class _LocalFavoritesAppBarDelegate extends SliverPersistentHeaderDelegate {
  final String title;
  final Widget? leading;
  final VoidCallback? titleGesture;
  final List<Widget> actions;
  final double topPadding;

  _LocalFavoritesAppBarDelegate({
    required this.title,
    this.leading,
    this.titleGesture,
    required this.actions,
    required this.topPadding,
  });

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final child = Row(
      children: [
        const SizedBox(width: 8),
        leading ?? const SizedBox(),
        const SizedBox(width: 16),
        Expanded(
          child: GestureDetector(
            onTap: titleGesture,
            child: Text(
              title,
              style: const TextStyle(fontSize: 20),
            ),
          ),
        ),
        ...actions,
        const SizedBox(width: 8),
      ],
    ).paddingTop(topPadding);

    return SizedBox.expand(
      child: enableLiquidGlassUi
          ? Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: GlassSurface(
                borderRadius: 20,
                child: child,
              ),
            )
          : Material(
              color: Theme.of(context).colorScheme.surface,
              elevation: shrinkOffset > 0 ? 2 : 0,
              child: child,
            ),
    );
  }

  @override
  double get maxExtent => 52.0 + topPadding;

  @override
  double get minExtent => 52.0 + topPadding;

  @override
  bool shouldRebuild(covariant SliverPersistentHeaderDelegate oldDelegate) {
    return oldDelegate is! _LocalFavoritesAppBarDelegate ||
        title != oldDelegate.title ||
        leading != oldDelegate.leading ||
        actions != oldDelegate.actions;
  }
}
