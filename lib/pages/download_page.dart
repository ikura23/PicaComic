import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/comic_comments_helper.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_download_model.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/htmanga_network/ht_download_model.dart';
import 'package:pica_comic/network/nhentai_network/download.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/downloaded_comic_comments_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/io_extensions.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/utils/pdf.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/pages/local_add_comic.dart';
import 'package:pica_comic/utils/io.dart' hide sanitizeFileName;
import 'package:pica_comic/network/eh_network/eh_download_model.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'dart:io';
import 'package:pica_comic/utils/show_delayed_dialog.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:pica_comic/components/components.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;

enum DownloadSortType {
  time(0),
  name(1),
  author(2),
  size(3);

  final int value;
  const DownloadSortType(this.value);
}

extension ReadComic on DownloadedItem {
  void read({int? ep}) async {
    final comic = this;
    if (comic.type == DownloadType.picacg) {
      var history =
          await History.findOrCreate((comic as DownloadedComic).comicItem);
      App.globalTo(
        () => ComicReadingPage.picacg(
          comic.id,
          ep ?? history.ep,
          comic.eps,
          comic.name,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.ehentai) {
      var history =
          await History.findOrCreate((comic as DownloadedGallery).gallery);
      App.globalTo(
        () => ComicReadingPage.ehentai(
          (comic).gallery,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.jm) {
      var history =
          await History.findOrCreate((comic as DownloadedJmComic).comic);
      App.globalTo(
        () => ComicReadingPage.jmComic(
          comic.comic,
          ep ?? history.ep,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.hitomi) {
      var history =
          await History.findOrCreate((comic as DownloadedHitomiComic).comic);
      App.globalTo(
        () => ComicReadingPage.hitomi(
          comic.comic,
          comic.link,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.htmanga) {
      var history =
          await History.findOrCreate((comic as DownloadedHtComic).comic);
      App.globalTo(
        () => ComicReadingPage.htmanga(
          comic.comic.id,
          comic.comic.title,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.nhentai) {
      var nc = NhentaiComic(
          comic.id.replaceFirst("nhentai", ""),
          comic.name,
          comic.subTitle,
          (comic as NhentaiDownloadedComic).cover,
          {},
          false,
          [],
          [],
          "");
      var history = await History.findOrCreate(nc);
      App.globalTo(
        () => ComicReadingPage.nhentai(
          comic.id.replaceFirst("nhentai", ""),
          comic.title,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.other) {
      comic as CustomDownloadedItem;
      var data = ComicInfoData(
        name,
        subTitle,
        comic.cover,
        null,
        {},
        null,
        null,
        null,
        0,
        null,
        comic.sourceKey,
        comic.comicId,
      );
      var history = await History.findOrCreate(data);
      App.globalTo(
        () => ComicReadingPage(
          CustomReadingData(
            data.target,
            data.title,
            ComicSource.find(comic.sourceKey),
            comic.chapters,
            sourceKey: comic.sourceKey,
            downloadId: comic.id,
          ),
          ep == null ? history.page : 0,
          ep ?? history.ep,
        ),
      );
    }
  }
}

class DownloadPageLogic extends StateController {
  _CustomTextEditingController? searchController;

  // 初始化搜索控制器
  void initSearchController() {
    searchController = _CustomTextEditingController();
  }

  // 释放资源
  void disposeSearchController() {
    searchController?.dispose();
  }

  ///是否正在加载
  bool loading = true;

  ///是否处于选择状态
  bool selecting = false;

  ///已选择的数量
  int selectedNum = 0;

  ///已选择的漫画
  var selected = <bool>[];

  ///当前展示的统一书库条目（已下载 + 本地）
  var comics = <UnifiedLibraryEntry>[];

  ///已下载的漫画（未过滤）
  var baseComics = <DownloadedItem>[];

  ///本地漫画引用（未过滤）
  var localRefs = <UnifiedLocalComicRef>[];

  ///本地漫画对象缓存（按路径）
  var localComicsByPath = <String, LocalLibraryComic>{};

  ///来源筛选（全部 / 已下载 / 本地）
  UnifiedLibrarySource sourceFilter = UnifiedLibrarySource.all;

  bool searchMode = false;
  bool tagSearchMode = false;
  bool categorySearchMode = false;

  bool searchInit = false;

  ///搜索框的焦点节点
  FocusNode? searchFocusNode;

  String keyword = "";
  String keyword_ = "";
  String tagKeyword = "";
  String tagKeyword_ = "";
  String categoryKeyword = "";
  String categoryKeyword_ = "";

  /// 下载类型筛选
  DownloadType? downloadTypeFilter;

  /// 普通搜索防抖计时器
  Timer? _searchDebounceTimer;

  /// 标签搜索防抖计时器
  Timer? _tagDebounceTimer;

  /// 分类搜索防抖计时器
  Timer? _categoryDebounceTimer;

  /// 防抖延迟时间（毫秒）
  final int _debounceDelay = 300;

  ///分页相关
  int currentPage = 1;
  int pageSize = 20;
  //int pageSize = 4;
  int maxPage = 1;
  String _lastTagKeyword = "";
  String _lastCategoryKeyword = "";

  ///获取当前显示模式（连续或分页）
  bool get isPaginationMode => appdata.settings[25] == "1";

  ///重置分页
  void resetPagination() {
    currentPage = 1;
    maxPage = 1;
  }

  void change() {
    loading = !loading;
    try {
      update();
    } catch (e) {
      //忽视
    }
  }

  void searchByTag() {
    final keywordChanged = tagKeyword != _lastTagKeyword;
    _lastTagKeyword = tagKeyword;
    applyFilters(resetPage: keywordChanged);
    update();
  }

  void searchByCategory() {
    final keywordChanged = categoryKeyword != _lastCategoryKeyword;
    _lastCategoryKeyword = categoryKeyword;
    applyFilters(resetPage: keywordChanged);
    update();
  }

  void onTagSearchSubmitted(String value) {
    tagKeyword = value;
    searchByTag();
  }

  /// 普通搜索防抖方法
  void _debounceUpdateKeyword(String value) {
    // 如果已有计时器，先取消
    _searchDebounceTimer?.cancel();

    // 创建新的计时器
    _searchDebounceTimer = Timer(Duration(milliseconds: _debounceDelay), () {
      keyword = value;
      find();
    });
  }

  /// 标签搜索防抖方法
  void _debounceUpdateTagKeyword(String value) {
    // 如果已有计时器，先取消
    _tagDebounceTimer?.cancel();

    // 创建新的计时器
    _tagDebounceTimer = Timer(Duration(milliseconds: _debounceDelay), () {
      tagKeyword = value;
      searchByTag();
    });
  }

  /// 分类搜索防抖方法
  void _debounceUpdateCategoryKeyword(String value) {
    // 如果已有计时器，先取消
    _categoryDebounceTimer?.cancel();

    // 创建新的计时器
    _categoryDebounceTimer = Timer(Duration(milliseconds: _debounceDelay), () {
      categoryKeyword = value;
      searchByCategory();
    });
  }

  void find() {
    if (!searchMode) return;

    final keywordChanged = keyword != keyword_;
    keyword_ = keyword;
    applyFilters(resetPage: keywordChanged);
    update();
  }

  @override
  void refresh() {
    searchMode = false;
    selecting = false;
    selectedNum = 0;
    comics.clear();
    resetPagination();

    // 重新初始化selected数组
    resetSelected(comics.length);

    change();
  }

  void resetSelected(int length) {
    selected = List.generate(length, (index) => false);
    selectedNum = 0;
  }

  /// 更新下载类型筛选，保留当前搜索模式和关键词。
  void updateDownloadTypeFilter(DownloadType? type) {
    downloadTypeFilter = type;
    applyFilters(resetPage: true);
    update();
  }

  /// 更新来源筛选（全部 / 已下载 / 本地）。
  void updateSourceFilter(UnifiedLibrarySource source) {
    sourceFilter = source;
    applyFilters(resetPage: true);
    update();
  }

  /// 删除选中条目：严格按 sourceKind 分流，本地外部目录绝不进入 DownloadManager().delete()。
  Future<void> deleteEntries(List<UnifiedLibraryEntry> entries) async {
    final downloadIds = <String>[];
    final localPaths = <String>[];
    for (final entry in entries) {
      if (entry.sourceKind == UnifiedLibrarySource.downloaded) {
        final item = entry.downloadedItem;
        if (item != null) downloadIds.add(item.id);
      } else {
        final local = entry.localComic;
        if (local != null) localPaths.add(local.path);
      }
    }
    if (downloadIds.isNotEmpty) {
      await downloadManager.delete(downloadIds);
    }
    final managedRoot =
        "${App.dataPath}${Platform.pathSeparator}local_add_comic";
    for (final path in localPaths) {
      if (isManagedLocalCopyPath(path, managedRoot)) {
        try {
          await deleteManagedLocalCopy(
            targetPath: path,
            managedRootPath: managedRoot,
          );
        } catch (_) {
          await removeLocalRecordOnly(path);
        }
      } else {
        await removeLocalRecordOnly(path);
      }
    }
    await loadLocalLibrary();
  }

  /// 收集当前选中条目。
  List<UnifiedLibraryEntry> get selectedEntries {
    final result = <UnifiedLibraryEntry>[];
    for (int i = 0; i < selected.length && i < comics.length; i++) {
      if (selected[i]) result.add(comics[i]);
    }
    return result;
  }

  /// 从 LocalLibraryController 收集本地漫画引用。
  Future<void> loadLocalLibrary() async {
    final controller = LocalLibraryController.instance;
    await controller.initialize();
    await LocalComicMetadataStore.instance.ensureLoaded();
    final refs = <UnifiedLocalComicRef>[];
    final comicsByPath = <String, LocalLibraryComic>{};
    for (final folder in controller.folders) {
      for (final comic in controller.comicsFor(folder.id)) {
        comicsByPath[comic.path] = comic;
        final meta = comic.metadata ??
            LocalComicMetadataStore.instance.getSync(comic.path);
        refs.add(
          UnifiedLocalComicRef(
            id: comic.path,
            path: comic.path,
            title: comic.title,
            coverPath: comic.coverPath,
            modifiedAt: comic.modifiedAt,
            metadata: meta,
          ),
        );
      }
    }
    localRefs = refs;
    localComicsByPath = comicsByPath;
  }

  /// 先应用漫画源筛选，再应用当前搜索条件。
  void applyFilters({bool resetPage = false}) {
    if (resetPage) {
      resetPagination();
    }

    Iterable<UnifiedLibraryEntry> filtered = buildUnifiedLibraryEntries(
      downloaded: baseComics,
      local: localRefs,
      filter: sourceFilter,
    );
    if (downloadTypeFilter != null) {
      filtered = filtered.where((entry) {
        final item = entry.downloadedItem;
        if (item == null) return false;
        return item._displayType == downloadTypeFilter;
      });
    }

    if (tagSearchMode) {
      final query = tagKeyword.toLowerCase();
      if (query.isNotEmpty) {
        filtered = filtered.where((entry) => entry.tags.any((tag) =>
            tag.toLowerCase().contains(query) ||
            tag.translateTagsToCN.toLowerCase().contains(query)));
      }
    } else if (categorySearchMode) {
      final query = categoryKeyword.toLowerCase();
      if (query.isNotEmpty) {
        filtered = filtered.where((entry) {
          final item = entry.downloadedItem;
          if (item == null) return false;
          return item._displayCategories.any((category) =>
              category.toLowerCase().contains(query) ||
              category.translateTagsToCN.toLowerCase().contains(query));
        });
      }
    } else if (searchMode) {
      final query = keyword.toLowerCase();
      if (query.isNotEmpty) {
        filtered = filtered.where((entry) {
          if (entry.displayTitle.toLowerCase().contains(query)) return true;
          if (entry.subtitle.toLowerCase().contains(query)) return true;
          final item = entry.downloadedItem;
          if (item != null) {
            return item.name.toLowerCase().contains(query) ||
                item.subTitle.toLowerCase().contains(query);
          }
          return false;
        });
      }
    }

    final filteredComics = filtered.toList();
    if (isPaginationMode) {
      maxPage = (filteredComics.length / pageSize).ceil();
      if (currentPage > maxPage) {
        currentPage = maxPage > 0 ? maxPage : 1;
      }
      final startIndex = (currentPage - 1) * pageSize;
      final endIndex = startIndex + pageSize > filteredComics.length
          ? filteredComics.length
          : startIndex + pageSize;
      comics = filteredComics.sublist(startIndex, endIndex);
    } else {
      comics = filteredComics;
    }

    resetSelected(comics.length);
  }
}

// Classify script records for this page without changing their download type.
extension _DownloadedItemDisplay on DownloadedItem {
  DownloadType get _displayType {
    final comic = this;
    if (comic is CustomDownloadedItem) {
      return switch (comic.sourceKey) {
        'picacg' => DownloadType.picacg,
        'ehentai' => DownloadType.ehentai,
        'jm' => DownloadType.jm,
        'hitomi' => DownloadType.hitomi,
        'htmanga' => DownloadType.htmanga,
        'nhentai' => DownloadType.nhentai,
        _ => DownloadType.other,
      };
    }
    return type;
  }

  List<String> get _displayCategories => switch (this) {
        DownloadedComic comic => List.of(comic.comicItem.categories),
        CustomDownloadedItem comic => List.of(comic.categories),
        _ => <String>[],
      };
}

/// 获取下载类型的显示名称
String getDownloadTypeName(DownloadType type) {
  const typeNames = {
    DownloadType.picacg: "哔咔",
    DownloadType.ehentai: "E-Hentai",
    DownloadType.jm: "禁漫",
    DownloadType.hitomi: "Hitomi",
    DownloadType.htmanga: "HTManga",
    DownloadType.nhentai: "nhentai",
    DownloadType.other: "其他",
  };
  return typeNames[type] ?? "";
}

// 自定义文本编辑控制器，用于检测IME输入状态
class _CustomTextEditingController extends TextEditingController {
  bool isComposing = false;

  @override
  set value(TextEditingValue newValue) {
    // 检查是否处于 composing 状态
    isComposing = newValue.composing.isValid &&
        newValue.composing.start < newValue.composing.end;
    super.value = newValue;
  }
}

class LowercaseEnglishInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    String newText = newValue.text.split('').map((char) {
      int code = char.codeUnitAt(0);
      if (code >= 65 && code <= 90) {
        // A-Z
        return String.fromCharCode(code + 32);
      }
      return char;
    }).join('');

    return newValue.copyWith(
      text: newText,
      selection: newValue.selection,
      composing: newValue.composing,
    );
  }
}

class DownloadPage extends StatefulWidget {
  const DownloadPage({Key? key}) : super(key: key);

  @override
  _DownloadPageState createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> {
  late final DownloadPageLogic logic;

  @override
  void initState() {
    super.initState();
    logic = DownloadPageLogic();
    logic.downloadTypeFilter = null;
    logic.initSearchController();
  }

  ModalRoute? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      _route?.animation?.removeStatusListener(_handleStatusChange);
      _route = route;
      _route?.animation?.addStatusListener(_handleStatusChange);
    }
  }

  void _handleStatusChange(AnimationStatus status) {
    if (status == AnimationStatus.reverse) {
      if (App.isFluent) {
        App.mainAppbarActions.value = null;
      }
    }
  }

  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _route?.animation?.removeStatusListener(_handleStatusChange);
    _scrollController.dispose();
    logic.disposeSearchController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StateBuilder<DownloadPageLogic>(
        init: logic,
        dispose: (logic) {
          if (App.isFluent) {
            App.mainAppbarActions.value = null;
          }
        },
        builder: (logic) {
          if (logic.loading) {
            Future.wait([
              getComics(logic),
              Future.delayed(const Duration(milliseconds: 300))
            ]).then((v) {
              logic.resetSelected(logic.comics.length);
              logic.change();
            });
            if (App.isFluent) {
              return const fluent.ScaffoldPage(
                content: Center(
                  child: fluent.ProgressBar(),
                ),
              );
            }
            return const Scaffold(
              body: Center(
                child: CircularProgressIndicator(),
              ),
            );
          } else {
            if (App.isFluent) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                var route = ModalRoute.of(context);
                if (mounted && route != null && route.isCurrent) {
                  if (route.animation?.status == AnimationStatus.reverse) {
                    return;
                  }
                  App.mainAppbarActions.value =
                      _buildFluentCommandBar(context, logic);
                }
              });
              return fluent.ScaffoldPage(
                header: fluent.PageHeader(
                  title: (logic.searchMode ||
                          logic.tagSearchMode ||
                          logic.categorySearchMode ||
                          logic.selecting)
                      ? buildTitle(context, logic)
                      : null,
                ),
                content: _buildFluentBody(context, logic),
              );
            }
            return Scaffold(
              floatingActionButton: buildFAB(context, logic),
              body: AppScrollBar(
                controller: _scrollController,
                topPadding: MediaQuery.of(context).padding.top + 56,
                child: SmoothCustomScrollView(
                  key: const PageStorageKey('download_page_scroll'),
                  controller: _scrollController,
                  slivers: [
                  buildAppbar(context, logic),
                  SliverToBoxAdapter(
                    child: _buildPathHealthBanner(context, logic),
                  ),
                  SliverToBoxAdapter(
                    child: _buildSourceFilterBar(context, logic),
                  ),
                  if (logic.isPaginationMode)
                    SliverToBoxAdapter(
                      child: Row(
                        children: [
                          FilledButton(
                            onPressed: logic.currentPage > 1
                                ? () {
                                    logic.currentPage--;
                                    getComics(logic).then((_) {
                                      logic.resetSelected(logic.comics.length);
                                      logic.update();
                                    });
                                  }
                                : null,
                            child: Text("后退".tl),
                          ).fixWidth(84),
                          Expanded(
                            child: Center(
                              child: Material(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainer,
                                borderRadius: BorderRadius.circular(8),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () async {
                                    int? page = await showDialog<int>(
                                      context: context,
                                      builder: (context) {
                                        TextEditingController controller =
                                            TextEditingController(
                                                text: logic.currentPage
                                                    .toString());
                                        return ContentDialog(
                                          title: "输入页码".tl,
                                          content: TextField(
                                            controller: controller,
                                            keyboardType: TextInputType.number,
                                            decoration: InputDecoration(
                                              labelText: "页码".tl,
                                              hintText: "1-${logic.maxPage}",
                                            ),
                                            inputFormatters: <TextInputFormatter>[
                                              FilteringTextInputFormatter
                                                  .digitsOnly
                                            ],
                                          ).paddingHorizontal(16),
                                          actions: [
                                            Button.filled(
                                              onPressed: () {
                                                int? p = int.tryParse(
                                                    controller.text);
                                                if (p != null &&
                                                    p >= 1 &&
                                                    p <= logic.maxPage) {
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
                                      logic.currentPage = page;
                                      getComics(logic).then((_) {
                                        logic
                                            .resetSelected(logic.comics.length);
                                        logic.update();
                                      });
                                    }
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 6),
                                    child: Text(
                                        "${"页面".tl} ${logic.currentPage} / ${logic.maxPage}"),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          FilledButton(
                            onPressed: logic.currentPage < logic.maxPage
                                ? () {
                                    logic.currentPage++;
                                    getComics(logic).then((_) {
                                      logic.resetSelected(logic.comics.length);
                                      logic.update();
                                    });
                                  }
                                : null,
                            child: Text("前进".tl),
                          ).fixWidth(84),
                        ],
                      ).paddingVertical(8).paddingHorizontal(16),
                    ),
                  buildComicsSliver(context, logic),
                  if (logic.isPaginationMode)
                    SliverToBoxAdapter(
                      child: Row(
                        children: [
                          FilledButton(
                            onPressed: logic.currentPage > 1
                                ? () {
                                    logic.currentPage--;
                                    getComics(logic).then((_) {
                                      logic.resetSelected(logic.comics.length);
                                      logic.update();
                                    });
                                  }
                                : null,
                            child: Text("后退".tl),
                          ).fixWidth(84),
                          Expanded(
                            child: Center(
                              child: Material(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainer,
                                borderRadius: BorderRadius.circular(8),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () async {
                                    int? page = await showDialog<int>(
                                      context: context,
                                      builder: (context) {
                                        TextEditingController controller =
                                            TextEditingController(
                                                text: logic.currentPage
                                                    .toString());
                                        return ContentDialog(
                                          title: "输入页码".tl,
                                          content: TextField(
                                            controller: controller,
                                            keyboardType: TextInputType.number,
                                            decoration: InputDecoration(
                                              labelText: "页码".tl,
                                              hintText: "1-${logic.maxPage}",
                                            ),
                                            inputFormatters: <TextInputFormatter>[
                                              FilteringTextInputFormatter
                                                  .digitsOnly
                                            ],
                                          ).paddingHorizontal(16),
                                          actions: [
                                            Button.filled(
                                              onPressed: () {
                                                int? p = int.tryParse(
                                                    controller.text);
                                                if (p != null &&
                                                    p >= 1 &&
                                                    p <= logic.maxPage) {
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
                                      logic.currentPage = page;
                                      getComics(logic).then((_) {
                                        logic
                                            .resetSelected(logic.comics.length);
                                        logic.update();
                                      });
                                    }
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 6),
                                    child: Text(
                                        "${"页面".tl} ${logic.currentPage} / ${logic.maxPage}"),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          FilledButton(
                            onPressed: logic.currentPage < logic.maxPage
                                ? () {
                                    logic.currentPage++;
                                    getComics(logic).then((_) {
                                      logic.resetSelected(logic.comics.length);
                                      logic.update();
                                    });
                                  }
                                : null,
                            child: Text("前进".tl),
                          ).fixWidth(84),
                        ],
                      ).paddingVertical(8).paddingHorizontal(16),
                    ),
                ],
                ),
              ),
            );
          }
        });
  }

  Widget _buildFluentBody(BuildContext context, DownloadPageLogic logic) {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _buildPathHealthBanner(context, logic),
        ),
        SliverToBoxAdapter(
          child: _buildSourceFilterBar(context, logic),
        ),
        if (logic.isPaginationMode)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  fluent.Button(
                    onPressed: logic.currentPage > 1
                        ? () {
                            logic.currentPage--;
                            getComics(logic).then((_) {
                              logic.resetSelected(logic.comics.length);
                              logic.update();
                            });
                          }
                        : null,
                    child: Text("后退".tl),
                  ),
                  const SizedBox(width: 16),
                  Text("${"页面".tl}: ${logic.currentPage}/${logic.maxPage}"),
                  const SizedBox(width: 16),
                  fluent.Button(
                    onPressed: logic.currentPage < logic.maxPage
                        ? () {
                            logic.currentPage++;
                            getComics(logic).then((_) {
                              logic.resetSelected(logic.comics.length);
                              logic.update();
                            });
                          }
                        : null,
                    child: Text("前进".tl),
                  ),
                ],
              ),
            ),
          ),
        buildComicsSliver(context, logic),
        if (logic.isPaginationMode)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  fluent.Button(
                    onPressed: logic.currentPage > 1
                        ? () {
                            logic.currentPage--;
                            getComics(logic).then((_) {
                              logic.resetSelected(logic.comics.length);
                              logic.update();
                            });
                          }
                        : null,
                    child: Text("后退".tl),
                  ),
                  const SizedBox(width: 16),
                  Text("${"页面".tl}: ${logic.currentPage}/${logic.maxPage}"),
                  const SizedBox(width: 16),
                  fluent.Button(
                    onPressed: logic.currentPage < logic.maxPage
                        ? () {
                            logic.currentPage++;
                            getComics(logic).then((_) {
                              logic.resetSelected(logic.comics.length);
                              logic.update();
                            });
                          }
                        : null,
                    child: Text("前进".tl),
                  ),
                ],
              ),
            ),
          ),
        SliverPadding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
        )
      ],
    );
  }

  Widget _buildFluentCommandBar(BuildContext context, DownloadPageLogic logic) {
    if (logic.selecting) {
      return fluent.CommandBar(
        mainAxisAlignment: MainAxisAlignment.end,
        primaryItems: [
          fluent.CommandBarButton(
            icon: const Icon(fluent.FluentIcons.select_all),
            label: Text("全选".tl),
            onPressed: () {
              for (int i = 0; i < logic.selected.length; i++) {
                logic.selected[i] = true;
              }
              logic.selectedNum = logic.comics.length;
              logic.update();
            },
          ),
          fluent.CommandBarButton(
            icon: const Icon(fluent.FluentIcons.delete),
            label: Text("删除".tl),
            onPressed: () {
              if (logic.selectedNum == 0) return;
              fluent.showDialog(
                context: context,
                builder: (dialogContext) {
                  return fluent.ContentDialog(
                    title: Text("删除".tl),
                    content: Text("要删除已选择的项目吗? 此操作无法撤销".tl),
                    actions: [
                      fluent.Button(
                          onPressed: () => App.globalBack(),
                          child: Text("取消".tl)),
                      fluent.FilledButton(
                          onPressed: () async {
                            App.globalBack();
                            await logic
                                .deleteEntries(logic.selectedEntries);
                            logic.refresh();
                            StateController.findOrNull(tag: "me_page_downloads")
                                ?.update();
                          },
                          child: Text("确认".tl)),
                    ],
                  );
                },
              );
            },
          ),
          fluent.CommandBarButton(
            icon: const Icon(fluent.FluentIcons.cancel),
            label: Text("取消".tl),
            onPressed: () {
              logic.selecting = false;
              logic.selectedNum = 0;
              for (int i = 0; i < logic.selected.length; i++) {
                logic.selected[i] = false;
              }
              logic.update();
            },
          ),
          fluent.CommandBarButton(
            icon: const Icon(fluent.FluentIcons.more),
            label: Text("更多".tl),
            onPressed: () {
              // TODO: Implement more options for Fluent UI
            },
          ),
        ],
      );
    }

    return fluent.CommandBar(
      mainAxisAlignment: MainAxisAlignment.end,
      primaryItems: [
        fluent.CommandBarButton(
          icon: const Icon(fluent.FluentIcons.search),
          label: Text(logic.categorySearchMode
              ? "分类搜索".tl
              : (logic.tagSearchMode ? "标签搜索".tl : "搜索".tl)),
          onPressed: () {
            if (logic.categorySearchMode) {
              logic.categorySearchMode = false;
              logic.searchMode = true;
              logic.tagSearchMode = false;
              logic.searchInit = true;
              logic.searchController?.text = logic.keyword;
              logic.searchController?.selection = TextSelection.fromPosition(
                TextPosition(offset: logic.keyword.length),
              );
              logic.find();
              logic.update();
            } else if (logic.tagSearchMode) {
              logic.tagSearchMode = false;
              logic.searchMode = true;
              logic.searchInit = true;
              logic.searchController?.text = logic.keyword;
              logic.searchController?.selection = TextSelection.fromPosition(
                TextPosition(offset: logic.keyword.length),
              );
              logic.find();
              logic.update();
            } else if (logic.searchMode) {
              logic.searchMode = false;
              logic.searchInit = false;
              logic.searchController?.clear();
              logic.keyword = '';
              logic.applyFilters();
              logic.update();
            } else {
              logic.searchMode = true;
              logic.searchInit = true;
              logic.searchController?.text = logic.keyword;
              logic.searchController?.selection = TextSelection.fromPosition(
                TextPosition(offset: logic.keyword.length),
              );
              logic.find();
              logic.update();
            }
          },
        ),
        fluent.CommandBarButton(
          icon: const Icon(fluent.FluentIcons.tag),
          label: Text("标签搜索".tl),
          onPressed: () {
            if (!logic.tagSearchMode) {
              logic.tagSearchMode = true;
              logic.searchMode = false;
              logic.categorySearchMode = false;
              logic.searchInit = true;
              logic.searchController?.text = logic.tagKeyword;
              logic.searchController?.selection = TextSelection.fromPosition(
                TextPosition(offset: logic.tagKeyword.length),
              );
              logic.searchByTag();
            } else {
              logic.tagSearchMode = false;
              logic.searchMode = false;
              logic.selected =
                  List.generate(logic.comics.length, (index) => false);
              logic.selectedNum = 0;
              logic.searchController?.text = '';
              logic.applyFilters();
              logic.update();
            }
          },
        ),
        fluent.CommandBarButton(
          icon: const Icon(Icons.category_outlined),
          label: Text("分类搜索".tl),
          onPressed: () {
            if (!logic.categorySearchMode) {
              logic.categorySearchMode = true;
              logic.searchMode = false;
              logic.tagSearchMode = false;
              logic.searchInit = true;
              logic.searchController?.text = logic.categoryKeyword;
              logic.searchController?.selection = TextSelection.fromPosition(
                TextPosition(offset: logic.categoryKeyword.length),
              );
              logic.searchByCategory();
            } else {
              logic.categorySearchMode = false;
              logic.searchMode = false;
              logic.tagSearchMode = false;
              logic.selected =
                  List.generate(logic.comics.length, (index) => false);
              logic.selectedNum = 0;
              logic.searchController?.text = '';
              logic.applyFilters();
              logic.update();
            }
          },
        ),
        fluent.CommandBarButton(
          icon: const Icon(fluent.FluentIcons.sort),
          label: Text("排序".tl),
          onPressed: () async {
            bool changed = false;
            await showDelayedDialog(
              context: context,
              builder: (context) => fluent.ContentDialog(
                title: Text("漫画排序模式".tl),
                content: SizedBox(
                  height: 100,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text("漫画排序模式".tl),
                          const Spacer(),
                          fluent.ComboBox<int>(
                            value: int.parse(appdata.settings[26][0]),
                            items: ["时间", "漫画名", "作者名", "大小"]
                                .tl
                                .asMap()
                                .entries
                                .map((e) => fluent.ComboBoxItem(
                                      value: e.key,
                                      child: Text(e.value),
                                    ))
                                .toList(),
                            onChanged: (i) {
                              if (i != null) {
                                appdata.settings[26] = appdata.settings[26]
                                    .setValueAt(i.toString(), 0);
                                appdata.updateSettings();
                                changed = true;
                                Navigator.pop(context);
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      fluent.ToggleSwitch(
                        checked: appdata.settings[26][1] == "1",
                        content: Text("倒序".tl),
                        onChanged: (b) {
                          if (b) {
                            appdata.settings[26] =
                                appdata.settings[26].setValueAt("1", 1);
                          } else {
                            appdata.settings[26] =
                                appdata.settings[26].setValueAt("0", 1);
                          }
                          appdata.updateSettings();
                          changed = true;
                          Navigator.pop(context);
                        },
                      ),
                    ],
                  ),
                ),
                actions: [
                  fluent.Button(
                    onPressed: () => Navigator.pop(context),
                    child: Text("取消".tl),
                  ),
                ],
              ),
            );
            if (changed) {
              logic.refresh();
            }
          },
        ),
        fluent.CommandBarButton(
          icon: const Icon(fluent.FluentIcons.download),
          label: Text("下载管理".tl),
          onPressed: () {
            showPopUpWidget(
              App.globalContext!,
              const DownloadingPage(),
            );
          },
        ),
        fluent.CommandBarButton(
          icon: const Icon(fluent.FluentIcons.multi_select),
          label: Text("多选".tl),
          onPressed: () {
            logic.selecting = true;
            logic.update();
          },
        ),
      ],
    );
  }

  /// 顶部下载目录健康恢复横幅：目录缺失或无权限时给出清晰中文指引。
  Widget _buildPathHealthBanner(BuildContext context, DownloadPageLogic logic) {
    final manager = DownloadManager();
    final health = manager.pathHealth;
    if (health == DownloadPathHealth.ready) {
      return const SizedBox.shrink();
    }
    final cs = Theme.of(context).colorScheme;
    final configured = manager.configuredCustomPath.trim();
    final isPermissionDenied =
        health == DownloadPathHealth.permissionDenied;
    final title = isPermissionDenied
        ? "下载目录无访问权限".tl
        : "下载目录不存在或已被移动".tl;
    final description = isPermissionDenied
        ? "当前无法读写已配置的下载目录，请重新授权或重新选择目录。".tl
        : "已配置的下载目录缺失，已下载的漫画暂时无法读取。".tl;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: cs.error.withValues(alpha: 0.45),
          width: 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.folder_off_outlined, color: cs.error, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onErrorContainer,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            description,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.onErrorContainer,
                ),
          ),
          if (configured.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              "${"当前配置目录".tl}: $configured",
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => _repickDownloadDirectory(logic),
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: Text("重新选择/授权目录".tl),
              ),
              OutlinedButton.icon(
                onPressed: () => _useDefaultDownloadDirectory(logic),
                icon: const Icon(Icons.restore_outlined, size: 18),
                label: Text("暂用默认目录（保留原配置）".tl),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _repickDownloadDirectory(DownloadPageLogic logic) async {
    try {
      final picked = await selectDirectory();
      if (picked == null || picked.trim().isEmpty) return;
      final res =
          await DownloadManager().updatePath(picked, transform: false);
      if (res != 'ok') {
        showToast(message: res);
        return;
      }
      appdata.settings[22] = picked;
      await appdata.updateSettings();
      await getComics(logic);
      logic.update();
    } catch (e) {
      showToast(message: "${"选择目录失败".tl}: $e");
    }
  }

  Future<void> _useDefaultDownloadDirectory(DownloadPageLogic logic) async {
    try {
      await DownloadManager().useDefaultPathKeepingConfig();
      await getComics(logic);
      logic.update();
    } catch (e) {
      showToast(message: "${"切换默认目录失败".tl}: $e");
    }
  }

  /// 顶部来源筛选条：全部 / 已下载 / 本地。
  Widget _buildSourceFilterBar(
      BuildContext context, DownloadPageLogic logic) {
    final options = <(UnifiedLibrarySource, String)>[
      (UnifiedLibrarySource.all, "全部".tl),
      (UnifiedLibrarySource.downloaded, "已下载".tl),
      (UnifiedLibrarySource.local, "本地".tl),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final option in options) ...[
              ChoiceChip(
                label: Text(option.$2),
                selected: logic.sourceFilter == option.$1,
                onSelected: (_) {
                  if (logic.sourceFilter == option.$1) return;
                  logic.updateSourceFilter(option.$1);
                },
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  Widget buildComicsSliver(BuildContext context, DownloadPageLogic logic) {
    final comics = logic.comics;

    return SliverGrid(
      gridDelegate: SliverGridDelegateWithComics(),
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          return buildItem(context, logic, index);
        },
        childCount: comics.length,
      ),
    );
  }

  Future<void> getComics(DownloadPageLogic logic) async {
    var order = '', direction = 'desc';
    switch (appdata.settings[26][0]) {
      case "0":
        order = 'time';
      case "1":
        order = 'title';
      case "2":
        order = 'subtitle';
      case "3":
        order = 'size';
      default:
        throw UnimplementedError();
    }
    if (appdata.settings[26][1] == "1") {
      direction = 'asc';
    }
    logic.baseComics = DownloadManager().getAll(order, direction);
    try {
      await logic.loadLocalLibrary();
    } catch (_) {
      logic.localRefs = <UnifiedLocalComicRef>[];
      logic.localComicsByPath = <String, LocalLibraryComic>{};
    }

    logic.applyFilters();
  }

  Future<void> export(DownloadPageLogic logic) async {
    var comics = <DownloadedItem>[];
    for (int i = 0; i < logic.selected.length; i++) {
      if (logic.selected[i]) {
        final item = logic.comics[i].downloadedItem;
        if (item != null) comics.add(item);
      }
    }
    if (comics.isEmpty) {
      return;
    }
    bool res;
    if (comics.length > 1) {
      res = await exportComics(comics);
    } else {
      res = await exportComic(
          comics.first.id, comics.first.name, comics.first.eps);
    }
    App.globalBack();
    if (!res) {
      showToast(message: "导出失败".tl);
    }
  }

  void downloadFont() async {
    bool canceled = false;
    var cancelToken = CancelToken();
    var controller = showLoadingDialog(
      App.globalContext!,
      onCancel: () {
        canceled = true;
        cancelToken.cancel();
      },
      barrierDismissible: false,
      allowCancel: true,
      message: "Downloading",
    );
    var dio = logDio();
    const fontMirrors = <String>[
      "https://cdn.jsdelivr.net/gh/ikura23/PicaComic@master/fonts/NotoSansSC-Regular.ttf",
      "https://fastly.jsdelivr.net/gh/ikura23/PicaComic@master/fonts/NotoSansSC-Regular.ttf",
      "https://raw.githubusercontent.com/ikura23/PicaComic/master/fonts/NotoSansSC-Regular.ttf",
    ];
    final targetPath = "${App.dataPath}/font.ttf";
    final partPath = "$targetPath.part";
    bool success = false;
    for (final url in fontMirrors) {
      if (canceled) break;
      try {
        final partFile = File(partPath);
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
        await dio.download(
          url,
          partPath,
          cancelToken: cancelToken,
        );
        if (canceled) break;
        if (partFile.existsSync() && partFile.lengthSync() > 1024 * 100) {
          final targetFile = File(targetPath);
          if (targetFile.existsSync()) {
            targetFile.deleteSync();
          }
          partFile.renameSync(targetPath);
          success = true;
          break;
        }
      } catch (_) {
        // 尝试下一个镜像源
      }
    }
    if (!success) {
      final partFile = File(partPath);
      if (partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }
      if (!canceled) {
        showToast(message: "下载失败".tl);
        controller.close();
      }
      return;
    }
    if (!canceled) {
      controller.close();
      showToast(message: "下载完成".tl);
    }
  }

  void exportAsCbz(DownloadedItem? comic, DownloadPageLogic logic) async {
    if (comic == null) {
      for (int i = 0; i < logic.selected.length; i++) {
        if (logic.selected[i]) {
          comic = logic.comics[i].downloadedItem;
          if (comic != null) break;
        }
      }
    }
    if (comic == null) {
      showToast(message: "请选择一个漫画".tl);
      return;
    }
    final controller = showLoadingDialog(
      App.globalContext!,
      barrierDismissible: false,
      allowCancel: false,
      message: "正在打包 CBZ...",
    );
    final ok = await exportComicAsCbz(comic);
    controller.close();
    if (!ok) {
      showToast(message: "导出失败".tl);
    }
  }

  void exportAsPdf(DownloadedItem? comic, DownloadPageLogic logic) async {
    if (comic == null) {
      for (int i = 0; i < logic.selected.length; i++) {
        if (logic.selected[i]) {
          comic = logic.comics[i].downloadedItem;
        }
      }
    }
    if (comic == null) {
      showToast(message: "请选择一个漫画".tl);
      return;
    }
    var file = File("${App.dataPath}/font.ttf");
    if (!App.isWindows && !await file.exists()) {
      showConfirmDialog(
        context: App.globalContext!,
        title: "缺少字体".tl,
        content: "需要下载字体文件(10.1MB), 是否继续?".tl,
        onConfirm: downloadFont,
      );
    } else {
      bool canceled = false;
      var controller = showLoadingDialog(
        App.globalContext!,
        onCancel: () => canceled = true,
        allowCancel: false,
      );
      // Android single filename limit is 255 bytes; reserve 4 bytes for ".pdf"
      var fileName = "${sanitizeFileName(comic.name, maxLength: 251)}.pdf";
      await createPdfFromComicWithIsolate(
          title: comic.name,
          comicPath:
              "${downloadManager.path}/${downloadManager.getDirectory(comic.id)}",
          savePath: "${App.cachePath}/$fileName",
          chapters: comic.eps,
          chapterIndexes: comic.downloadedEps);
      if (!canceled) {
        controller.close();
        await exportPdf("${App.cachePath}/$fileName");
      }
    }
  }

  Widget buildItem(BuildContext context, DownloadPageLogic logic, int index) {
    // 添加边界检查以防止越界访问
    if (index < 0 ||
        index >= logic.selected.length ||
        index >= logic.comics.length) {
      // 如果索引越界，返回一个空的容器
      return const SizedBox.shrink();
    }

    bool selected = logic.selected[index];
    final entry = logic.comics[index];
    final isLocal = entry.sourceKind == UnifiedLibrarySource.local;
    final downloaded = entry.downloadedItem;
    final localComic = entry.localComic == null
        ? null
        : logic.localComicsByPath[entry.localComic!.path];

    var type = '本地'.tl;
    var categories = <String>[];
    var tags = entry.tags;
    DateTime? downloadTime = entry.updatedAt;
    String sizeText = "未知大小".tl;
    File coverFile;
    if (isLocal) {
      final coverPath = entry.coverPath;
      coverFile = File(coverPath);
      if (localComic != null) {
        sizeText =
            _localChaptersPagesText(localComic.chapters.length, localComic.totalPages);
      }
      type = entry.subtitle.isNotEmpty ? entry.subtitle : '本地'.tl;
    } else {
      if (downloaded != null) {
        type = downloaded.type.name;
        if (downloaded.type == DownloadType.other) {
          final comic = downloaded as CustomDownloadedItem;
          type = comic._displayType == DownloadType.other
              ? comic.sourceName
              : getDownloadTypeName(comic._displayType);
        }
        categories = downloaded._displayCategories;
        tags = downloaded.tags;
        downloadTime = downloaded.time;
        if (downloaded.comicSize != null) {
          sizeText = downloaded.comicSize!.toStringAsFixed(2);
        }
      }
      coverFile = entry.coverPath.isNotEmpty
          ? File(entry.coverPath)
          : downloadManager.getCover(downloaded?.id ?? entry.id);
    }

    return Padding(
      padding: const EdgeInsets.all(2),
      child: Container(
        decoration: BoxDecoration(
            color: selected
                ? Theme.of(context).colorScheme.surfaceContainerHighest
                : Colors.transparent,
            borderRadius: const BorderRadius.all(Radius.circular(16))),
        child: DownloadedComicTile(
          name: entry.displayTitle,
          author: entry.subtitle,
          imagePath: coverFile,
          type: type,
          tag: tags,
          category: categories,
          downloadTime: downloadTime,
          onTap: () async {
            // 再次检查边界，防止在异步操作期间数组发生变化
            if (index < 0 ||
                index >= logic.selected.length ||
                index >= logic.comics.length) {
              return;
            }

            if (logic.selecting) {
              logic.selected[index] = !logic.selected[index];
              logic.selected[index] ? logic.selectedNum++ : logic.selectedNum--;
              if (logic.selectedNum == 0) {
                logic.selecting = false;
              }
              logic.update();
            } else {
              showInfo(index, logic, context);
            }
          },
          size: sizeText,
          onLongTap: () {
            // 添加边界检查
            if (index < 0 ||
                index >= logic.selected.length ||
                index >= logic.comics.length) {
              return;
            }

            if (logic.selecting) return;
            logic.selected[index] = true;
            logic.selectedNum++;
            logic.selecting = true;
            logic.update();
          },
          onSecondaryTap: (details) {
            // 添加边界检查
            if (index < 0 ||
                index >= logic.selected.length ||
                index >= logic.comics.length) {
              return;
            }

            showDesktopMenu(App.globalContext!,
                Offset(details.globalPosition.dx, details.globalPosition.dy), [
              if (!isLocal) ...[
                DesktopMenuEntry(
                  text: "阅读".tl,
                  onClick: () {
                    downloaded?.read();
                  },
                ),
              ],
              if (isLocal && localComic != null) ...[
                DesktopMenuEntry(
                  text: "开始阅读".tl,
                  onClick: () {
                    openLocalComicReader(localComic);
                  },
                ),
              ],
              DesktopMenuEntry(
                text: isLocal ? "从书库移除（保留原文件）".tl : "删除".tl,
                onClick: () {
                  showConfirmDialog(
                    context: context,
                    title: isLocal ? "从书库移除".tl : "确认删除".tl,
                    content: isLocal
                        ? "仅从书库列表移除，不会删除磁盘上的原始文件。".tl
                        : "此操作无法撤销, 是否继续?".tl,
                    onConfirm: () async {
                      await logic.deleteEntries([logic.comics[index]]);
                      logic.applyFilters();
                      logic.update();
                      StateController.findOrNull(tag: "me_page_downloads")
                          ?.update();
                    },
                  );
                },
              ),
              if (!isLocal) DesktopMenuEntry(
                text: "导出".tl,
                onClick: () =>
                    Future.delayed(const Duration(milliseconds: 200), () {
                  Future<void>.delayed(
                    const Duration(milliseconds: 200),
                    () => showDialog(
                      context: App.globalContext!,
                      barrierDismissible: false,
                      barrierColor: Colors.black26,
                      builder: (context) => SimpleDialog(
                        children: [
                          SizedBox(
                            width: 200,
                            height: 200,
                            child: Center(
                              child: SizedBox(
                                width: 50,
                                height: 80,
                                child: Column(
                                  children: [
                                    const SizedBox(
                                      height: 10,
                                    ),
                                    const CircularProgressIndicator(),
                                    const SizedBox(
                                      height: 9,
                                    ),
                                    Text("打包中".tl)
                                  ],
                                ),
                              ),
                            ),
                          )
                        ],
                      ),
                    ),
                  );
                  Future<void>.delayed(const Duration(milliseconds: 500),
                      () async {
                    final item = logic.comics[index].downloadedItem;
                    if (item == null) return;
                    var res = await exportComic(
                        item.id, item.name, item.eps);
                    App.globalBack();
                    if (res) {
                      //忽视
                    } else {
                      showToast(message: "导出失败".tl);
                    }
                  });
                }),
              ),
              if (!isLocal) DesktopMenuEntry(
                text: "导出为 CBZ (含元数据)",
                onClick: () {
                  exportAsCbz(logic.comics[index].downloadedItem, logic);
                },
              ),
              if (!isLocal) DesktopMenuEntry(
                text: "导出为pdf".tl,
                onClick: () {
                  exportAsPdf(logic.comics[index].downloadedItem, logic);
                },
              ),
              if (!isLocal) DesktopMenuEntry(
                text: "查看漫画详情".tl,
                onClick: () {
                  Future.delayed(const Duration(milliseconds: 300), () {
                    final item = logic.comics[index].downloadedItem;
                    if (item != null) toComicInfoPage(item);
                  });
                },
              ),
              DesktopMenuEntry(
                text: "复制路径".tl,
                onClick: () {
                  Future.delayed(const Duration(milliseconds: 300), () {
                    final current = logic.comics[index];
                    String path;
                    if (current.sourceKind == UnifiedLibrarySource.local) {
                      path = current.localComic?.path ?? '';
                    } else {
                      final id = current.downloadedItem?.id ?? '';
                      path =
                          "${downloadManager.path}/${downloadManager.getDirectory(id)}";
                    }
                    Clipboard.setData(ClipboardData(text: path));
                  });
                },
              ),
            ]);
          },
        ),
      ),
    );
  }

  void toComicInfoPage(DownloadedItem comic) => _toComicInfoPage(comic);

  void showInfo(int index, DownloadPageLogic logic, BuildContext context) {
    if (index < 0 || index >= logic.comics.length) return;
    final entry = logic.comics[index];
    if (entry.sourceKind == UnifiedLibrarySource.local) {
      final local = entry.localComic == null
          ? null
          : logic.localComicsByPath[entry.localComic!.path];
      if (local == null) {
        showToast(message: "本地漫画不存在或无法读取".tl);
        return;
      }
      if (UiMode.m1(context)) {
        showModalBottomSheet(
            context: context,
            builder: (context) {
              return LocalComicInfoView(local);
            });
      } else {
        showSideBar(App.globalContext!, LocalComicInfoView(local));
      }
      return;
    }
    final downloaded = entry.downloadedItem;
    if (downloaded == null) return;
    if (UiMode.m1(context)) {
      showModalBottomSheet(
          context: context,
          builder: (context) {
            return DownloadedComicInfoView(downloaded, logic);
          });
    } else {
      showSideBar(App.globalContext!,
          DownloadedComicInfoView(downloaded, logic));
    }
  }

  Widget buildFAB(BuildContext context, DownloadPageLogic logic) {
    final icon = logic.selecting
        ? Icons.delete_forever_outlined
        : Icons.checklist_outlined;
    final onPressed = () {
      if (!logic.selecting) {
        logic.selecting = true;
        logic.update();
      } else {
        if (logic.selectedNum == 0) return;
        showConfirmDialog(
          context: context,
          title: "删除".tl,
          content: "要删除已选择的项目吗? 此操作无法撤销".tl,
          btnColor: context.colorScheme.error,
          onConfirm: () async {
            await logic.deleteEntries(logic.selectedEntries);
            logic.refresh();
            StateController.findOrNull(tag: "me_page_downloads")?.update();
          },
        );
      }
    };
    if (enableLiquidGlassUi) {
      return GlassIconActionButton(
        icon: icon,
        onTap: onPressed,
        size: 56,
      );
    }
    return FloatingActionButton(
      enableFeedback: true,
      onPressed: onPressed,
      child: Icon(icon),
    );
  }

  Widget buildTitle(BuildContext context, DownloadPageLogic logic) {
    if ((logic.searchMode || logic.tagSearchMode || logic.categorySearchMode) &&
        !logic.selecting) {
      // 使用一个持久化的focusNode，避免每次build都创建新的
      // 控制器已经在State初始化时创建

      // 同步控制器文本内容
      final currentText = logic.searchMode
          ? logic.keyword
          : (logic.tagSearchMode ? logic.tagKeyword : logic.categoryKeyword);
      if (logic.searchController?.text != currentText) {
        logic.searchController?.text = currentText;
        logic.searchController?.selection = TextSelection.fromPosition(
          TextPosition(offset: currentText.length),
        );
      }

      if (logic.searchFocusNode == null) {
        logic.searchFocusNode = FocusNode();
      }
      // 只在初始进入搜索模式时请求焦点
      if (logic.searchInit) {
        logic.searchFocusNode?.requestFocus();
        logic.searchInit = false;
      }

      if (App.isFluent) {
        return fluent.TextBox(
          focusNode: logic.searchFocusNode,
          placeholder: logic.searchMode
              ? "搜索漫画名".tl
              : (logic.tagSearchMode ? "搜索标签".tl : "搜索分类".tl),
          controller: logic.searchController,
          inputFormatters: [LowercaseEnglishInputFormatter()],
          onChanged: (s) {
            if (!logic.searchController!.isComposing) {
              if (logic.searchMode) {
                logic._debounceUpdateKeyword(s);
              } else if (logic.tagSearchMode) {
                logic._debounceUpdateTagKeyword(s);
              } else {
                logic._debounceUpdateCategoryKeyword(s);
              }
            }
          },
          onSubmitted: (s) {
            if (logic.searchMode) {
              logic.keyword = s;
              logic.find();
            } else if (logic.tagSearchMode) {
              logic.tagKeyword = s;
              logic.searchByTag();
            } else {
              logic.categoryKeyword = s;
              logic.searchByCategory();
            }
          },
        );
      }

      final searchField = TextField(
        focusNode: logic.searchFocusNode,
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: logic.searchMode
              ? "搜索漫画名".tl
              : (logic.tagSearchMode ? "搜索标签".tl : "搜索分类".tl),
        ),
        controller: logic.searchController,
        inputFormatters: [LowercaseEnglishInputFormatter()],
        onChanged: (s) {
          // 只有当输入完成（非 composing 状态）时才更新关键词
          if (!logic.searchController!.isComposing) {
            if (logic.searchMode) {
              logic._debounceUpdateKeyword(s);
            } else if (logic.tagSearchMode) {
              print('标签搜索模式下更新关键词: $s');
              logic._debounceUpdateTagKeyword(s);
            } else {
              print('分类搜索模式下更新关键词: $s');
              logic._debounceUpdateCategoryKeyword(s);
            }
          }
        },
        onSubmitted: (s) {
          if (logic.searchMode) {
            logic.keyword = s;
            logic.find();
          } else if (logic.tagSearchMode) {
            print('标签搜索模式下提交搜索: $s');
            logic.tagKeyword = s;
            logic.searchByTag();
          } else {
            print('分类搜索模式下提交搜索: $s');
            logic.categoryKeyword = s;
            logic.searchByCategory();
          }
        },
      );
      if (enableLiquidGlassUi) {
        return GlassSurface(
          height: 42,
          borderRadius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Center(child: searchField),
        );
      }
      return searchField;
    } else {
      return logic.selecting
          ? Text("已选择 @num 个项目".tlParams({"num": logic.selectedNum.toString()}))
          : Text("已下载".tl);
    }
  }

  Widget buildAppbar(BuildContext context, DownloadPageLogic logic) {
    return SliverAppbar(
      radius: UiMode.m1(context) ? 0 : 16,
      color: logic.selecting
          ? Theme.of(context).colorScheme.primaryContainer
          : null,
      leading: logic.selecting
          ? enableLiquidGlassUi
              ? GlassIconActionButton(
                  icon: Icons.close,
                  tooltip: "关闭".tl,
                  onTap: () {
                    logic.selecting = false;
                    logic.selectedNum = 0;
                    for (int i = 0; i < logic.selected.length; i++) {
                      logic.selected[i] = false;
                    }
                    logic.update();
                  },
                )
              : IconButton(
                  onPressed: () {
                    logic.selecting = false;
                    logic.selectedNum = 0;
                    for (int i = 0; i < logic.selected.length; i++) {
                      logic.selected[i] = false;
                    }
                    logic.update();
                  },
                  icon: const Icon(Icons.close))
          : enableLiquidGlassUi
              ? GlassIconActionButton(
                  icon: Icons.arrow_back,
                  tooltip: "返回".tl,
                  onTap: () => Navigator.pop(context),
                )
              : IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.arrow_back)),
      title: buildTitle(context, logic),
      actions: buildActions(context, logic),
    );
  }

  List<Widget> buildActions(BuildContext context, DownloadPageLogic logic) {
    List<Widget> actions = [];

    Widget buildActionIcon({
      required String tooltip,
      required IconData icon,
      required VoidCallback onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: enableLiquidGlassUi
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: GlassIconActionButton(
                  icon: icon,
                  tooltip: tooltip,
                  onTap: onTap,
                ),
              )
            : IconButton(
                icon: Icon(icon),
                onPressed: onTap,
              ),
      );
    }

    // 添加排序和下载管理器按钮
    if (!logic.selecting && !logic.searchMode) {
      actions.add(
        buildActionIcon(
            tooltip: "排序".tl,
            icon: Icons.sort,
            onTap: () async {
              bool changed = false;
              var sortType =
                  DownloadSortType.values[int.parse(appdata.settings[26][0])];
              await showDialog(
                context: context,
                builder: (context) {
                  return StatefulBuilder(builder: (context, setState) {
                    return ContentDialog(
                      title: "漫画排序模式".tl,
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RadioGroup<DownloadSortType>(
                            groupValue: sortType,
                            onChanged: (v) {
                              setState(() {
                                sortType = v ?? sortType;
                              });
                            },
                            child: Column(
                              children: [
                                RadioListTile<DownloadSortType>(
                                  title: Text("时间".tl),
                                  value: DownloadSortType.time,
                                ),
                                RadioListTile<DownloadSortType>(
                                  title: Text("漫画名".tl),
                                  value: DownloadSortType.name,
                                ),
                                RadioListTile<DownloadSortType>(
                                  title: Text("作者名".tl),
                                  value: DownloadSortType.author,
                                ),
                                RadioListTile<DownloadSortType>(
                                  title: Text("大小".tl),
                                  value: DownloadSortType.size,
                                ),
                              ],
                            ),
                          ),
                          ListTile(
                            title: Text("倒序".tl),
                            trailing: StatefulSwitch(
                              initialValue: appdata.settings[26][1] == "1",
                              onChanged: (b) {
                                if (b) {
                                  appdata.settings[26] =
                                      appdata.settings[26].setValueAt("1", 1);
                                } else {
                                  appdata.settings[26] =
                                      appdata.settings[26].setValueAt("0", 1);
                                }
                                appdata.updateSettings();
                                changed = true;
                              },
                            ),
                          ),
                        ],
                      ),
                      actions: [
                        FilledButton(
                          onPressed: () {
                            appdata.settings[26] = appdata.settings[26]
                                .setValueAt(sortType.index.toString(), 0);
                            appdata.updateSettings();
                            changed = true;
                            Navigator.pop(context);
                          },
                          child: Text("确认".tl),
                        ),
                      ],
                    );
                  });
                },
              );
              if (changed) {
                logic.refresh();
              }
            }),
      );
      actions.add(
        buildActionIcon(
            tooltip: "下载管理器".tl,
            icon: Icons.download_for_offline,
            onTap: () {
              showPopUpWidget(
                App.globalContext!,
                const DownloadingPage(),
              );
            }),
      );
    } else if (logic.selecting) {
      // 添加选择状态下的更多按钮
      actions.add(
        buildActionIcon(
            tooltip: "更多".tl,
            icon: Icons.more_horiz,
            onTap: () {
              showMenuX(
                context,
                Offset(
                  MediaQuery.of(context).size.width - 16,
                  MediaQuery.of(context).padding.top,
                ),
                [
                  MenuEntry(
                    icon: Icons.select_all,
                    text: "全选".tl,
                    onClick: () {
                      for (int i = 0; i < logic.selected.length; i++) {
                        logic.selected[i] = true;
                      }
                      logic.selectedNum = logic.comics.length;
                      logic.update();
                    },
                  ),
                  MenuEntry(
                    icon: Icons.favorite_border,
                    text: "添加至本地收藏".tl,
                    onClick: () =>
                        addToLocalFavoriteFolder(App.globalContext!, logic),
                  ),
                  MenuEntry(
                    icon: Icons.chrome_reader_mode_outlined,
                    text: "查看漫画详情".tl,
                    onClick: () {
                      if (logic.selectedNum != 1) {
                        showToast(message: "请选择一个漫画".tl);
                      } else {
                        for (int i = 0; i < logic.selected.length; i++) {
                          if (logic.selected[i]) {
                            final entry = logic.comics[i];
                            if (entry.sourceKind ==
                                UnifiedLibrarySource.local) {
                              showInfo(i, logic, context);
                            } else {
                              final item = entry.downloadedItem;
                              if (item != null) toComicInfoPage(item);
                            }
                          }
                        }
                      }
                    },
                  ),
                  MenuEntry(
                    icon: Icons.outbox_outlined,
                    text: "导出为zip".tl,
                    onClick: () => exportSelectedComic(context, logic),
                  ),
                  MenuEntry(
                    icon: Icons.inventory_2_outlined,
                    text: "导出为 CBZ (含元数据)",
                    onClick: () => exportAsCbz(null, logic),
                  ),
                  MenuEntry(
                    icon: Icons.picture_as_pdf_outlined,
                    text: "导出为pdf".tl,
                    onClick: () => exportAsPdf(null, logic),
                  ),
                ],
              );
            }),
      );
    }

    // 添加漫画源筛选按钮
    if (!logic.selecting) {
      actions.add(
        Builder(
          builder: (buttonContext) => Tooltip(
            message: "漫画源筛选".tl,
            child: enableLiquidGlassUi
                ? GlassIconActionButton(
                    icon: Icons.filter_list,
                    tooltip: "漫画源筛选".tl,
                    onTap: () {
                      showDownloadTypeFilterMenu(
                        buttonContext: buttonContext,
                        logic: logic,
                      );
                    },
                  )
                : IconButton(
                    icon: const Icon(Icons.filter_list),
                    onPressed: () {
                      showDownloadTypeFilterMenu(
                        buttonContext: buttonContext,
                        logic: logic,
                      );
                    },
                  ),
          ),
        ),
      );
    }

    // 添加标签搜索和普通搜索按钮
    if (!logic.selecting) {
      actions.add(
        buildActionIcon(
            tooltip: "标签搜索".tl,
            icon: Icons.tag_rounded,
            onTap: () {
              if (!logic.tagSearchMode) {
                // 切换到标签搜索模式
                logic.tagSearchMode = true;
                logic.searchMode = false;
                logic.categorySearchMode = false;
                logic.searchInit = true;
                // 同步标签关键词到搜索控制器
                logic.searchController?.text = logic.tagKeyword;
                logic.searchController?.selection = TextSelection.fromPosition(
                  TextPosition(offset: logic.tagKeyword.length),
                );
                // 执行标签搜索
                logic.searchByTag();
              } else {
                // 退出标签搜索模式
                logic.tagSearchMode = false;
                logic.searchMode = false;
                // 保留当前页面，不重置为第一页
                // logic.currentPage = 1;
                logic.selected =
                    List.generate(logic.comics.length, (index) => false);
                logic.selectedNum = 0;
                logic.searchController?.text = '';
                logic.applyFilters();
                // 退出搜索模式时保留当前页面，不调用会重置分页的refresh()
                // 只更新UI而不重置分页信息
                logic.update();
              }
            }),
      );
      actions.add(
        buildActionIcon(
            tooltip: "分类搜索".tl,
            icon: Icons.category,
            onTap: () {
              if (!logic.categorySearchMode) {
                // 切换到分类搜索模式
                logic.categorySearchMode = true;
                logic.searchMode = false;
                logic.tagSearchMode = false;
                logic.searchInit = true;
                // 同步分类关键词到搜索控制器
                logic.searchController?.text = logic.categoryKeyword;
                logic.searchController?.selection = TextSelection.fromPosition(
                  TextPosition(offset: logic.categoryKeyword.length),
                );
                // 执行分类搜索
                logic.searchByCategory();
              } else {
                // 退出分类搜索模式
                logic.categorySearchMode = false;
                logic.searchMode = false;
                logic.tagSearchMode = false;
                // 保留当前页面，不重置为第一页
                // logic.currentPage = 1;
                logic.selected =
                    List.generate(logic.comics.length, (index) => false);
                logic.selectedNum = 0;
                logic.searchController?.text = '';
                logic.applyFilters();
                // 退出搜索模式时保留当前页面，不调用会重置分页的refresh()
                // 只更新UI而不重置分页信息
                logic.update();
              }
            }),
      );
      // 始终显示搜索按钮，根据模式执行不同的搜索逻辑
      actions.add(
        buildActionIcon(
            tooltip: logic.categorySearchMode
                ? "分类搜索".tl
                : (logic.tagSearchMode ? "标签搜索".tl : "搜索".tl),
            icon: Icons.search,
            onTap: () {
              if (logic.categorySearchMode) {
                // 从分类搜索模式切换到普通搜索模式
                logic.categorySearchMode = false;
                logic.searchMode = true;
                logic.tagSearchMode = false;
                logic.searchInit = true;
                // 同步普通关键词到搜索控制器
                logic.searchController?.text = logic.keyword;
                logic.searchController?.selection = TextSelection.fromPosition(
                  TextPosition(offset: logic.keyword.length),
                );
                // 执行普通搜索
                logic.find();
                // 确保UI更新
                logic.update();
              } else if (logic.tagSearchMode) {
                // 从标签搜索模式切换到普通搜索模式
                logic.tagSearchMode = false;
                logic.searchMode = true;
                logic.searchInit = true;
                // 同步普通关键词到搜索控制器
                logic.searchController?.text = logic.keyword;
                logic.searchController?.selection = TextSelection.fromPosition(
                  TextPosition(offset: logic.keyword.length),
                );
                // 执行普通搜索
                logic.find();
                // 确保UI更新
                logic.update();
              } else if (logic.searchMode) {
                // 普通搜索模式下退出搜索
                logic.searchMode = false;
                logic.searchInit = false;
                // 清空搜索控制器
                logic.searchController?.clear();
                // 重置搜索关键词
                logic.keyword = '';
                logic.applyFilters();
                // 退出搜索模式时保留当前页面，不调用会重置分页的refresh()
                // 只更新UI而不重置分页信息
                logic.update();
              } else {
                // 主界面下进入普通搜索模式
                logic.searchMode = true;
                logic.searchInit = true;
                // 同步普通关键词到搜索控制器
                logic.searchController?.text = logic.keyword;
                logic.searchController?.selection = TextSelection.fromPosition(
                  TextPosition(offset: logic.keyword.length),
                );
                // 执行普通搜索
                logic.find();
                // 确保UI更新
                logic.update();
              }
              // 所有分支中已包含UI更新，无需重复调用
              // logic.update();
            }),
      );
    }

    return actions;
  }

  void exportSelectedComic(BuildContext context, DownloadPageLogic logic) {
    if (logic.selectedNum == 0) {
      showToast(message: "请选择漫画".tl);
    } else {
      Future<void>.delayed(
        const Duration(milliseconds: 200),
        () => showDialog(
          context: App.globalContext!,
          barrierColor: Colors.black26,
          barrierDismissible: false,
          builder: (context) => const SimpleDialog(
            children: [
              SizedBox(
                width: 200,
                height: 200,
                child: Center(
                  child: SizedBox(
                    width: 50,
                    height: 75,
                    child: Column(
                      children: [
                        SizedBox(
                          height: 10,
                        ),
                        CircularProgressIndicator(),
                        SizedBox(
                          height: 9,
                        ),
                        Text("打包中")
                      ],
                    ),
                  ),
                ),
              )
            ],
          ),
        ),
      );
      Future<void>.delayed(
          const Duration(milliseconds: 500), () => export(logic));
    }
  }

  void addToLocalFavoriteFolder(BuildContext context, DownloadPageLogic logic) {
    String? folder;
    showDialog(
        context: App.globalContext!,
        builder: (context) => SimpleDialog(
              title: const Text("复制到..."),
              children: [
                SizedBox(
                  width: 400,
                  height: 132,
                  child: Column(
                    children: [
                      ListTile(
                        title: Text("收藏夹".tl),
                        trailing: Select(
                          width: 156,
                          values: LocalFavoritesManager().folderNames,
                          initialValue: null,
                          onChange: (i) =>
                              folder = LocalFavoritesManager().folderNames[i],
                        ),
                      ),
                      const Spacer(),
                      Center(
                        child: FilledButton(
                          child: Text("确认".tl),
                          onPressed: () {
                            if (folder == null) {
                              return;
                            }
                            for (int i = 0; i < logic.selected.length; i++) {
                              if (logic.selected[i]) {
                                final comic =
                                    logic.comics[i].downloadedItem;
                                if (comic == null) continue;
                                LocalFavoritesManager().addComic(
                                    folder!,
                                    switch (comic.type) {
                                      DownloadType.picacg =>
                                        FavoriteItem.fromPicacg(
                                            (comic as DownloadedComic)
                                                .comicItem
                                                .toBrief()),
                                      DownloadType.ehentai =>
                                        FavoriteItem.fromEhentai(
                                            (comic as DownloadedGallery)
                                                .gallery
                                                .toBrief()),
                                      DownloadType.jm =>
                                        FavoriteItem.fromJmComic(
                                            (comic as DownloadedJmComic)
                                                .comic
                                                .toBrief()),
                                      DownloadType.nhentai => FavoriteItem
                                          .fromNhentai(NhentaiComicBrief(
                                              comic.name,
                                              (comic as NhentaiDownloadedComic)
                                                  .cover,
                                              comic.id,
                                              "",
                                              const [])),
                                      DownloadType.hitomi =>
                                        FavoriteItem.fromHitomi((comic
                                                as DownloadedHitomiComic)
                                            .comic
                                            .toBrief(comic.link, comic.cover)),
                                      DownloadType.htmanga =>
                                        FavoriteItem.fromHtcomic(
                                            (comic as DownloadedHtComic)
                                                .comic
                                                .toBrief()),
                                      DownloadType.other => () {
                                          var c =
                                              (comic as CustomDownloadedItem);
                                          return FavoriteItem.custom(
                                              CustomComic(
                                                  c.name,
                                                  c.subTitle,
                                                  c.cover,
                                                  c.comicId,
                                                  c.tags,
                                                  "",
                                                  c.sourceKey));
                                        }(),
                                      DownloadType.favorite =>
                                        throw UnimplementedError(),
                                    });
                              }
                            }
                            App.globalBack();
                          },
                        ),
                      ),
                      const SizedBox(
                        height: 16,
                      ),
                    ],
                  ),
                )
              ],
            ));
  }
}

class DownloadedComicInfoView extends StatefulWidget {
  const DownloadedComicInfoView(this.item, this.logic, {Key? key})
      : super(key: key);
  final DownloadedItem item;
  final DownloadPageLogic logic;

  @override
  State<DownloadedComicInfoView> createState() =>
      _DownloadedComicInfoViewState();
}

class _DownloadedComicInfoViewState extends State<DownloadedComicInfoView>
    with SingleTickerProviderStateMixin {
  String name = "";
  List<String> eps = [];
  List<int> downloadedEps = [];
  List<int> _visibleEpIndexes = [];
  late DownloadedItem comic = widget.item;

  ComicChapters? _chapters;
  int _selectedGroupIndex = 0;
  TabController? _tabController;

  bool get _isGrouped => _chapters != null && _chapters!.isGrouped;

  bool get shouldShowComments => ComicCommentsHelper.supports(comic);

  @override
  void initState() {
    super.initState();
    _initFromStored();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fetchLatestEps();
    });
  }

  /// 从已存储的下载项初始化章节信息
  void _initFromStored() {
    name = comic.name;
    downloadedEps = comic.downloadedEps;
    _refreshVisibleEpisodes(
      allEps: comic.eps,
      chapters: comic is CustomDownloadedItem
          ? (comic as CustomDownloadedItem).chapters
          : null,
    );
    _buildTabController();
  }

  void _buildTabController() {
    final oldController = _tabController;
    _selectedGroupIndex = 0;
    if (_isGrouped) {
      _tabController = TabController(
        length: _chapters!.groupCount,
        initialIndex: 0,
        vsync: this,
      );
    } else {
      _tabController = null;
    }
    if (oldController != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldController.dispose();
      });
    }
  }

  /// 从网络获取最新的章节列表，使新发布的章节能够显示
  ///
  /// 当网络获取的章节与已存储的不同时，会更新已存储的章节列表，
  /// 这样在无网时也能看到最新的章节列表。
  Future<void> _fetchLatestEps() async {
    try {
      if (comic is! DownloadedComic &&
          comic is! DownloadedJmComic &&
          comic is! CustomDownloadedItem) {
        return;
      }
      final source = ComicSource.find(ComicCommentsHelper.getSourceKey(comic));
      if (source == null || source.isBuiltIn) {
        showToast(message: '请先添加对应漫画源'.tl);
        return;
      }
      if (source.loadComicInfo == null) {
        showToast(message: '漫画源不支持加载详情'.tl);
        return;
      }
      final res =
          await source.loadComicInfo!(ComicCommentsHelper.getComicId(comic));
      if (!mounted) return;
      if (res.error) throw res.errorMessageWithoutNull;
      if (!identical(source, ComicSource.find(source.key))) {
        throw '请先添加对应漫画源'.tl;
      }
      final newChapters = res.data.chapters;
      if (newChapters == null || newChapters.length == 0) return;
      if (comic is DownloadedComic) {
        var c = comic as DownloadedComic;
        var oldEps = c.eps;
        var newEps = _preserveDownloaded(newChapters.titles.toList(), oldEps);
        setState(() {
          _refreshVisibleEpisodes(allEps: newEps);
        });
        if (!_listEquals(newEps, oldEps)) {
          c.chapters = newEps;
          _persistComic(c);
        }
      } else if (comic is DownloadedJmComic) {
        var c = comic as DownloadedJmComic;
        final ids = newChapters.ids.toList();
        for (final old in c.comic.series.entries) {
          if (ids.elementAtOrNull(old.key - 1) != old.value) {
            throw '章节顺序已变化，已保留旧下载章节'.tl;
          }
        }
        var oldEps = c.eps;
        var newEps = _preserveDownloaded(newChapters.titles.toList(), oldEps);
        setState(() {
          _refreshVisibleEpisodes(allEps: newEps);
        });
        if (!_listEquals(newEps, oldEps) ||
            c.comic.series.length != ids.length) {
          c.comic.epNames = newEps;
          c.comic.series = {
            for (int i = 0; i < ids.length; i++) i + 1: ids[i],
          };
          _persistComic(c);
        }
      } else if (comic is CustomDownloadedItem) {
        var c = comic as CustomDownloadedItem;
        final merged = _preserveDownloadedChapters(
            newChapters, c.chapters, c.downloadedEps);
        final mergedChapters = merged.chapters;
        final newEps = mergedChapters.titles.toList();
        final chaptersChanged = c.chapters == null ||
            jsonEncode(c.chapters!.toJson()) !=
                jsonEncode(mergedChapters.toJson());
        final downloadedChanged =
            !_listEquals(c.downloadedEps, merged.downloadedEps);
        final subIdMissing = c.subId == null && res.data.subId != null;

        if (downloadedChanged) {
          _moveDownloadedEpisodes(c, merged.moves);
        }
        if (chaptersChanged || downloadedChanged || subIdMissing) {
          final json = c.toJson();
          json["chapters"] = mergedChapters.toJson();
          json["downloadedEps"] = merged.downloadedEps;
          if (res.data.subId != null) {
            json["subId"] = res.data.subId;
          }
          final updated = CustomDownloadedItem.fromJson(json);
          updated.time = c.time;
          updated.directory = c.directory;
          DownloadManager().updateComic(updated);
          comic = updated;
          final index = widget.logic.comics.indexWhere(
              (item) => item.downloadedItem?.id == updated.id);
          if (index != -1) {
            final old = widget.logic.comics[index];
            widget.logic.comics[index] = UnifiedLibraryEntry(
              id: old.id,
              sourceKind: old.sourceKind,
              displayTitle: old.displayTitle,
              subtitle: old.subtitle,
              coverPath: old.coverPath,
              updatedAt: old.updatedAt,
              tags: old.tags,
              downloadedItem: updated,
            );
          }
        }
        setState(() {
          downloadedEps = merged.downloadedEps;
          _refreshVisibleEpisodes(allEps: newEps, chapters: mergedChapters);
          _buildTabController();
        });
      }
    } catch (e) {
      if (mounted) showToast(message: e.toString());
    }
  }

  List<T> _preserveDownloaded<T>(List<T> latest, List<T> stored) {
    final result = latest.toList();
    for (final index in comic.downloadedEps) {
      if (index < 0 || index >= stored.length) continue;
      while (result.length <= index) {
        result.add(stored[result.length]);
      }
      result[index] = stored[index];
    }
    return result;
  }

  ({
    ComicChapters chapters,
    List<int> downloadedEps,
    Map<int, int> moves,
  }) _preserveDownloadedChapters(
      ComicChapters latest, ComicChapters? stored, List<int> downloadedEps) {
    if (stored == null) {
      return (
        chapters: latest,
        downloadedEps: downloadedEps.toList(),
        moves: const {},
      );
    }

    List<({String? group, String id, String title})> entries(
        ComicChapters chapters) {
      if (!chapters.isGrouped) {
        return [
          for (final entry in chapters.allChapters.entries)
            (group: null, id: entry.key, title: entry.value),
        ];
      }
      return [
        for (final group in chapters.groups)
          for (final entry in chapters.getGroup(group).entries)
            (group: group, id: entry.key, title: entry.value),
      ];
    }

    final storedEntries = entries(stored);
    final downloaded = <String, ({String? group, int index, String title})>{};
    for (final index in downloadedEps) {
      if (index < 0 || index >= storedEntries.length) continue;
      final entry = storedEntries[index];
      downloaded[entry.id] =
          (group: entry.group, index: index, title: entry.title);
    }

    final matched = <String>{};
    final groups = <String, Map<String, String>>{};
    if (latest.isGrouped) {
      for (final group in latest.groups) {
        final chapters = <String, String>{};
        for (final entry in latest.getGroup(group).entries) {
          final old = downloaded[entry.key];
          chapters[entry.key] = old?.title ?? entry.value;
          if (old != null) matched.add(entry.key);
        }
        groups[group] = chapters;
      }
      for (final entry in downloaded.entries) {
        if (matched.contains(entry.key)) continue;
        final storedGroup = entry.value.group;
        final group = storedGroup != null && groups.containsKey(storedGroup)
            ? storedGroup
            : groups.keys.last;
        groups[group]![entry.key] = entry.value.title;
      }
    } else {
      final chapters = <String, String>{};
      for (final entry in latest.allChapters.entries) {
        final old = downloaded[entry.key];
        chapters[entry.key] = old?.title ?? entry.value;
        if (old != null) matched.add(entry.key);
      }
      for (final entry in downloaded.entries) {
        if (!matched.contains(entry.key)) {
          chapters[entry.key] = entry.value.title;
        }
      }
      groups[""] = chapters;
    }

    final merged = latest.isGrouped
        ? ComicChapters.grouped(groups)
        : ComicChapters(groups[""]!);
    final ids = merged.ids.toList();
    final newIndexes = <String, int>{
      for (int i = 0; i < ids.length; i++) ids[i]: i,
    };
    final newDownloadedEps = <int>[];
    final moves = <int, int>{};
    for (final entry in downloaded.entries) {
      final oldIndex = entry.value.index;
      final newIndex = newIndexes[entry.key];
      if (newIndex == null) continue;
      newDownloadedEps.add(newIndex);
      if (oldIndex != newIndex) moves[oldIndex] = newIndex;
    }
    newDownloadedEps.sort();
    return (
      chapters: merged,
      downloadedEps: newDownloadedEps,
      moves: moves,
    );
  }

  void _moveDownloadedEpisodes(
      CustomDownloadedItem comic, Map<int, int> moves) {
    if (moves.isEmpty) return;
    final manager = DownloadManager();
    final root =
        "${manager.path}/${comic.directory ?? manager.getDirectory(comic.id)}";
    final temporary = <int, Directory>{};
    for (final oldIndex in moves.keys) {
      final source = Directory("$root/${oldIndex + 1}");
      final temp = Directory("$root/.chapter_refresh_${oldIndex + 1}");
      if (!source.existsSync() || temp.existsSync()) {
        throw '下载章节目录更新失败'.tl;
      }
      temporary[oldIndex] = temp;
    }
    for (final newIndex in moves.values) {
      if (!moves.containsKey(newIndex) &&
          Directory("$root/${newIndex + 1}").existsSync()) {
        throw '下载章节目录更新失败'.tl;
      }
    }
    for (final oldIndex in moves.keys) {
      Directory("$root/${oldIndex + 1}").renameSync(temporary[oldIndex]!.path);
    }
    for (final entry in moves.entries) {
      temporary[entry.key]!.renameSync("$root/${entry.value + 1}");
    }
  }

  void _refreshVisibleEpisodes({
    required List<String> allEps,
    ComicChapters? chapters,
  }) {
    _visibleEpIndexes = List<int>.generate(allEps.length, (index) => index);
    eps = allEps;
    _chapters = chapters;
  }

  /// 比较两个章节列表是否相同
  bool _listEquals<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 将更新后的下载项持久化到数据库
  void _persistComic(DownloadedItem item) {
    try {
      DownloadManager().updateComic(item);
    } catch (_) {}
  }

  @override
  void dispose() {
    _tabController?.dispose();
    super.dispose();
  }

  deleteEpisode(int i) {
    showConfirmDialog(
      context: context,
      title: "确认删除".tl,
      content: "要删除这个章节吗".tl,
      onConfirm: () async {
        var message = await DownloadManager().deleteEpisode(comic, i);
        if (message == null) {
          setState(() {
            downloadedEps = comic.downloadedEps;
            _refreshVisibleEpisodes(
              allEps: comic.eps,
              chapters: comic is CustomDownloadedItem
                  ? (comic as CustomDownloadedItem).chapters
                  : null,
            );
            _buildTabController();
          });
        } else {
          showToast(message: message);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    getInfo();
    if (App.isFluent) {
      return fluent.ScaffoldPage(
        header: fluent.PageHeader(
          title: Text(name),
          leading: fluent.IconButton(
            icon: const Icon(fluent.FluentIcons.back),
            onPressed: () => Navigator.pop(context),
          ),
        ),
        content: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.start,
            children: [
              Expanded(
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 300,
                    childAspectRatio: 4,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemBuilder: (BuildContext context, int i) {
                    var epIndex = _visibleEpIndexes[i];
                    return fluent.Button(
                      child: Row(
                        children: [
                          const SizedBox(width: 16),
                          Expanded(child: Text(eps[i])),
                          const SizedBox(width: 4),
                          if (downloadedEps.contains(epIndex))
                            const Icon(fluent.FluentIcons.download),
                          const SizedBox(width: 16),
                        ],
                      ),
                      onPressed: () => readSpecifiedEps(epIndex),
                      onLongPress: () => deleteEpisode(epIndex),
                    );
                  },
                  itemCount: eps.length,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: fluent.Button(
                        onPressed: () {
                          App.globalBack();
                          _toComicInfoPage(widget.item);
                        },
                        child: Text("查看详情".tl)),
                  ),
                  const SizedBox(width: 16),
                  if (shouldShowComments) ...[
                    Expanded(
                      child: fluent.Button(
                          onPressed: () =>
                              showDownloadedComicComments(context, widget.item),
                          child: Text("查看评论".tl)),
                    ),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: fluent.FilledButton(
                        onPressed: () => read(), child: Text("阅读".tl)),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 16, 0, 16),
            child: Text(
              name,
              style: const TextStyle(fontSize: 22),
            ),
          ),
          if (_isGrouped) ...[
            SizedBox(
              height: 40,
              child: TabBar(
                controller: _tabController,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelPadding: const EdgeInsets.symmetric(horizontal: 12),
                indicatorSize: TabBarIndicatorSize.label,
                indicatorWeight: 2.5,
                indicatorColor: Theme.of(context).colorScheme.primary,
                labelColor: Theme.of(context).colorScheme.primary,
                unselectedLabelColor: Theme.of(context).colorScheme.onSurface,
                labelStyle:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                unselectedLabelStyle: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.normal),
                overlayColor: WidgetStateProperty.all(Colors.transparent),
                onTap: (index) {
                  if (index != _selectedGroupIndex) {
                    setState(() {
                      _selectedGroupIndex = index;
                    });
                  }
                },
                tabs: _chapters!.groups.map((g) => Tab(text: g)).toList(),
              ),
            ),
            const SizedBox(height: 4),
          ],
          Expanded(
            child: Builder(builder: (context) {
              List<String> displayEps;
              int Function(int) epOffset;
              if (_isGrouped) {
                var group = _chapters!.getGroupByIndex(_selectedGroupIndex);
                displayEps = group.values.toList();
                int offset = 0;
                for (int j = 0; j < _selectedGroupIndex; j++) {
                  offset += _chapters!.getGroupByIndex(j).length;
                }
                epOffset = (i) => offset + i;
              } else {
                displayEps = eps;
                epOffset = (i) => i;
              }
              return GridView.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 300,
                  childAspectRatio: 4,
                ),
                itemBuilder: (BuildContext context, int i) {
                  var visibleIndex = epOffset(i);
                  var globalIndex = _visibleEpIndexes[visibleIndex];
                  return Padding(
                    padding: const EdgeInsets.all(4),
                    child: InkWell(
                      borderRadius: const BorderRadius.all(Radius.circular(16)),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius:
                              const BorderRadius.all(Radius.circular(16)),
                          color: downloadedEps.contains(globalIndex)
                              ? Theme.of(context).colorScheme.primaryContainer
                              : Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                        ),
                        child: Row(
                          children: [
                            const SizedBox(width: 16),
                            Expanded(child: Text(displayEps[i])),
                            const SizedBox(width: 4),
                            if (downloadedEps.contains(globalIndex))
                              const Icon(Icons.download_done),
                            const SizedBox(width: 16),
                          ],
                        ),
                      ),
                      onTap: () => readSpecifiedEps(globalIndex),
                      onLongPress: () => deleteEpisode(globalIndex),
                      onSecondaryTapDown: (details) =>
                          deleteEpisode(globalIndex),
                    ),
                  );
                },
                itemCount: displayEps.length,
              );
            }),
          ),
          SizedBox(
              height: 50,
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton(
                        onPressed: () {
                          App.globalBack();
                          _toComicInfoPage(widget.item);
                        },
                        child: Text("查看详情".tl)),
                  ),
                  const SizedBox(
                    width: 16,
                  ),
                  if (shouldShowComments) ...[
                    Expanded(
                      child: FilledButton(
                          onPressed: () =>
                              showDownloadedComicComments(context, widget.item),
                          child: Text("查看评论".tl)),
                    ),
                    const SizedBox(
                      width: 16,
                    ),
                  ],
                  Expanded(
                    child: FilledButton(
                        onPressed: () => read(), child: Text("阅读".tl)),
                  ),
                ],
              )),
          SizedBox(
            height: MediaQuery.of(context).padding.bottom,
          )
        ],
      ),
    );
  }

  void getInfo() {
    name = comic.name;
    downloadedEps = comic.downloadedEps;
  }

  void read() {
    comic.read();
  }

  void readSpecifiedEps(int i) {
    comic.read(ep: i + 1);
  }
}

class DownloadedComicTile extends ComicTile {
  final String size;
  final File imagePath;
  final String author;
  final String name;
  final String type;
  final List<String> tag;
  final List<String>? category;
  final DateTime? downloadTime;
  final void Function() onTap;
  final void Function() onLongTap;
  final void Function(TapDownDetails details) onSecondaryTap;

  @override
  List<String>? get tags => tag
      .map((e) => App.locale.languageCode == "zh" ? e.translateTagsToCN : e)
      .toList();

  @override
  List<String>? get categories => category
      ?.map((e) => App.locale.languageCode == "zh" ? e.translateTagsToCN : e)
      .toList();

  @override
  String get description => "";

  @override
  Widget? buildSubDescription(BuildContext context) {
    String timeStr = "";
    if (downloadTime != null) {
      timeStr =
          "${downloadTime!.year}/${downloadTime!.month.toString().padLeft(2, '0')}/${downloadTime!.day.toString().padLeft(2, '0')} ${downloadTime!.hour.toString().padLeft(2, '0')}:${downloadTime!.minute.toString().padLeft(2, '0')}";
    }
    final isNumericSize = double.tryParse(size) != null;
    final sizeLabel = isNumericSize ? "大小:${size}MB" : size;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(sizeLabel, style: const TextStyle(fontSize: 12.0)),
        if (timeStr.isNotEmpty) ...[
          Text("下载时间:$timeStr", style: const TextStyle(fontSize: 12.0)),
        ],
      ],
    );
  }

  @override
  Widget get image => Image.file(
        imagePath,
        fit: BoxFit.cover,
        height: double.infinity,
        errorBuilder: (context, error, stackTrace) {
          return Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(
              Icons.broken_image_outlined,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          );
        },
      );

  @override
  void onTap_() => onTap();

  @override
  String get subTitle => author;

  @override
  String get title => name;

  @override
  int get maxLines => 1;

  @override
  void onLongTap_() => onLongTap();

  @override
  void onSecondaryTap_(details) => onSecondaryTap(details);

  @override
  String? get badge => type;

  const DownloadedComicTile(
      {required this.size,
      required this.imagePath,
      required this.author,
      required this.name,
      required this.onTap,
      required this.onLongTap,
      required this.onSecondaryTap,
      required this.type,
      required this.tag,
      this.category,
      this.downloadTime,
      super.key});
}

/// 格式化本地漫画的章节与页数摘要。
String _localChaptersPagesText(int chapters, int pages) {
  if (chapters > 1) {
    return "$chapters话 · $pages页";
  }
  return "$pages页";
}

void _toComicInfoPage(DownloadedItem comic) {
  var context = App.mainNavigatorKey!.currentContext!;
  if (comic is DownloadedComic) {
    context.to(() => ComicPage(sourceKey: 'picacg', id: comic.comicItem.id));
  } else if (comic is DownloadedGallery) {
    context.to(() => ComicPage(sourceKey: 'ehentai', id: comic.gallery.link));
  } else if (comic is DownloadedJmComic) {
    context.to(() => ComicPage(sourceKey: 'jm', id: comic.comic.id));
  } else if (comic is DownloadedHitomiComic) {
    context.to(() => ComicPage(sourceKey: 'hitomi', id: comic.comic.id));
  } else if (comic is DownloadedHtComic) {
    context.to(() =>
        ComicPage(sourceKey: 'htmanga', id: comic.id.replaceFirst('Ht', '')));
  } else if (comic is NhentaiDownloadedComic) {
    context.to(() => ComicPage(
        sourceKey: 'nhentai', id: comic.id.replaceFirst("nhentai", "")));
  } else if (comic is CustomDownloadedItem) {
    context.to(() => ComicPage(sourceKey: comic.sourceKey, id: comic.comicId));
  }
}

/// 显示下载类型筛选菜单
void showDownloadTypeFilterMenu({
  required BuildContext buttonContext,
  required DownloadPageLogic logic,
}) {
  final RenderBox? renderBox = buttonContext.findRenderObject() as RenderBox?;
  if (renderBox == null) return;

  final Offset offset = renderBox.localToGlobal(Offset.zero);
  final Size buttonSize = renderBox.size;
  final Size screenSize = MediaQuery.of(App.globalContext!).size;

  showMenu<DownloadType?>(
    context: App.globalContext!,
    position: RelativeRect.fromLTRB(
      offset.dx,
      offset.dy + buttonSize.height,
      screenSize.width - offset.dx - buttonSize.width,
      screenSize.height - offset.dy - buttonSize.height,
    ),
    items: [
      PopupMenuItem<DownloadType?>(
        value: null,
        child: Row(
          children: [
            if (logic.downloadTypeFilter == null)
              const Icon(Icons.check, size: 20),
            if (logic.downloadTypeFilter != null) const SizedBox(width: 28),
            const SizedBox(width: 8),
            Text("全部".tl),
          ],
        ),
        onTap: () {
          Future.delayed(const Duration(milliseconds: 100), () {
            logic.updateDownloadTypeFilter(null);
          });
        },
      ),
      const PopupMenuDivider(),
      ...[
        DownloadType.picacg,
        DownloadType.ehentai,
        DownloadType.jm,
        DownloadType.hitomi,
        DownloadType.htmanga,
        DownloadType.nhentai,
        DownloadType.other,
      ].map((type) {
        final typeName = getDownloadTypeName(type);
        return PopupMenuItem<DownloadType?>(
          value: type,
          child: Row(
            children: [
              if (logic.downloadTypeFilter == type)
                const Icon(Icons.check, size: 20),
              if (logic.downloadTypeFilter != type) const SizedBox(width: 28),
              Text(typeName),
            ],
          ),
          onTap: () {
            Future.delayed(const Duration(milliseconds: 100), () {
              logic.updateDownloadTypeFilter(type);
            });
          },
        );
      }),
    ],
  );
}
