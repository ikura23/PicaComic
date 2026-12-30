import 'dart:async';
import 'dart:convert';
import 'package:pica_comic/foundation/download_recovery.dart';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/components/components.dart'
    show showSideBar, showToast;
import 'package:pica_comic/components/page_number_dialog.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/local_gallery_scanner.dart';
import 'package:pica_comic/foundation/local_library_runtime.dart';
import 'package:pica_comic/foundation/local_library_search.dart';
import 'package:pica_comic/foundation/local_match_assistant.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/utils/comic_info_xml.dart';
import 'package:pica_comic/utils/io.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;

class LocalAddComicPage extends StatefulWidget {
  const LocalAddComicPage({super.key});

  @override
  State<LocalAddComicPage> createState() => _LocalAddComicPageState();
}

class _LocalAddComicPageState extends State<LocalAddComicPage> {
  static const _desktopBreakpoint = 980.0;
  static const _pageSize = 20;
  static const _directoryChannel = MethodChannel("ezvenera/directory");

  final _controller = LocalLibraryController.instance;
  final ScrollController _contentScrollController = ScrollController();
  late String _selectedShelfKey;
  bool _sidebarCollapsed = false;
  bool _showList = false;
  String _searchKeyword = "";
  int _currentPage = 1;
  final _searchIndex = LocalShelfSearchIndex<LocalLibraryComic>();
  List<LocalLibraryComic>? _filterCacheSource;
  String _filterCacheKeyword = "";
  List<LocalLibraryComic> _filterCacheResult = const <LocalLibraryComic>[];

  @override
  void initState() {
    super.initState();
    _selectedShelfKey = _restoreShelfKey();
    _sidebarCollapsed = _restoreSidebarCollapsed();
    _showList = _restoreShowList();
    _controller.addListener(_onChanged);
    _controller.initialize();
  }

  @override
  void dispose() {
    _contentScrollController.dispose();
    _controller.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _ensureSelectionIsValid();
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= _desktopBreakpoint;
        final sidebar = _LocalSidebar(
          selectedShelfKey: _selectedShelfKey,
          sidebarCollapsed: isDesktop ? _sidebarCollapsed : false,
          folders: _controller.folders,
          folderCounts: {
            for (final folder in _controller.folders)
              folder.id: _controller.comicsFor(folder.id).length,
          },
          loadingFolderIds: {
            for (final folder in _controller.folders)
              if (_controller.isLoading(folder.id)) folder.id,
          },
          onSelectShelf: _selectShelf,
          onAddFolder: _addFolder,
          onRemoveFolder: _removeFolderEntry,
          onRefreshFolder: _refreshFolderEntry,
          onToggleCollapse: isDesktop ? _toggleSidebar : null,
        );

        final content = _buildContent(context, isDesktop: isDesktop);

        if (isDesktop) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    width: _sidebarCollapsed ? 88 : 292,
                    child: sidebar,
                  ),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                  Expanded(child: content),
                ],
              ),
            ),
          );
        }

        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                _buildMobileToolbar(context),
                Expanded(child: content),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMobileToolbar(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final metadata = _selectedMetadata();
    final folder = _selectedFolder;
    final hasSearch = _searchKeyword.trim().isNotEmpty;

    return Material(
      color: cs.surface,
      elevation: 0,
      child: Container(
        height: kToolbarHeight + 4,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: cs.outlineVariant.withValues(alpha: 0.55),
              width: 0.75,
            ),
          ),
        ),
        child: Row(
          children: [
            IconButton(
              onPressed: context.pop,
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: "返回".tl,
            ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _openFolderSheet,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 6,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              metadata.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                      Text(
                        hasSearch
                            ? "${metadata.subtitle} · 筛选: $_searchKeyword"
                            : metadata.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: hasSearch ? cs.primary : cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              onPressed: _openSearchDialog,
              icon: Icon(
                Icons.search_rounded,
                color: hasSearch ? cs.primary : null,
              ),
              tooltip: hasSearch ? "${"搜索".tl}: $_searchKeyword" : "搜索".tl,
            ),
            IconButton(
              onPressed: _showImportSheet,
              icon: const Icon(Icons.add_rounded),
              tooltip: "导入本地漫画",
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert_rounded),
              tooltip: "更多操作",
              onSelected: (value) {
                switch (value) {
                  case 'folders':
                    _openFolderSheet();
                    break;
                  case 'view':
                    _toggleDisplayMode();
                    break;
                  case 'refresh':
                    if (folder != null) _refreshFolderEntry(folder);
                    break;
                  case 'open':
                    if (folder != null) _openFolder(folder);
                    break;
                  case 'remove':
                    if (folder != null) _removeFolderEntry(folder);
                    break;
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem<String>(
                  value: 'folders',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_copy_outlined, size: 20),
                    title: Text("切换文件夹".tl),
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'view',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      _showList
                          ? Icons.grid_view_rounded
                          : Icons.view_list_rounded,
                      size: 20,
                    ),
                    title: Text(
                      _showList ? "切换为网格视图".tl : "切换为列表视图".tl,
                    ),
                  ),
                ),
                if (folder != null) ...[
                  const PopupMenuDivider(),
                  PopupMenuItem<String>(
                    value: 'refresh',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.refresh_rounded, size: 20),
                      title: Text("刷新文件夹".tl),
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'open',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.folder_open_outlined, size: 20),
                      title: Text("打开文件夹".tl),
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'remove',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: cs.error,
                      ),
                      title: Text(
                        "移除文件夹".tl,
                        style: TextStyle(color: cs.error),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 移动端「+」导入菜单：清晰区分导入文件夹与免解压导入压缩包。
  void _showImportSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.create_new_folder_outlined),
                title: Text("导入漫画文件夹".tl),
                subtitle: const Text("扫描手机目录（兼容 EhViewer 下载目录）"),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _addFolder();
                },
              ),
              ListTile(
                leading: const Icon(Icons.folder_zip_outlined),
                title: const Text("导入压缩包 (.cbz / .zip)"),
                subtitle: const Text("免解压直读，自动识别内嵌漫画信息"),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _importArchiveFiles();
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Widget _buildContent(BuildContext context, {required bool isDesktop}) {
    final metadata = _selectedMetadata();

    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          if (isDesktop) _buildDesktopHeader(context, metadata),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              layoutBuilder: (currentChild, previousChildren) {
                return Stack(
                  alignment: Alignment.topCenter,
                  children: [
                    ...previousChildren,
                    if (currentChild != null) currentChild,
                  ],
                );
              },
              child: SingleChildScrollView(
                controller: _contentScrollController,
                key: ValueKey<String>(_selectedShelfKey),
                padding: isDesktop
                    ? const EdgeInsets.all(24)
                    : const EdgeInsets.fromLTRB(12, 12, 12, 16),
                child: _buildSelectedSection(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopHeader(BuildContext context, _SelectedMetadata metadata) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: context.pop,
            icon: const Icon(Icons.arrow_back_sharp),
            tooltip: "返回".tl,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  metadata.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  metadata.subtitle,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          ..._buildHeaderActions(),
        ],
      ),
    );
  }

  List<Widget> _buildHeaderActions() {
    final folder = _selectedFolder;
    return [
      IconButton(
        onPressed: _openSearchDialog,
        icon: const Icon(Icons.search),
        tooltip: _searchKeyword.trim().isEmpty
            ? "搜索".tl
            : "${"搜索".tl}: $_searchKeyword",
      ),
      IconButton(
        onPressed: _toggleDisplayMode,
        icon: Icon(
          _showList ? Icons.grid_view_outlined : Icons.view_list_outlined,
        ),
        tooltip: _showList ? "切换为网格视图".tl : "切换为列表视图".tl,
      ),
      if (folder != null) ...[
        IconButton(
          onPressed: () => _refreshFolderEntry(folder),
          icon: const Icon(Icons.refresh),
          tooltip: "刷新文件夹".tl,
        ),
        IconButton(
          onPressed: () => _openFolder(folder),
          icon: const Icon(Icons.folder_open_outlined),
          tooltip: "打开文件夹".tl,
        ),
        IconButton(
          onPressed: () => _removeFolderEntry(folder),
          icon: const Icon(Icons.delete_outline),
          tooltip: "删除".tl,
        ),
      ],
      IconButton(
        onPressed: _importArchiveFiles,
        icon: const Icon(Icons.folder_zip_outlined),
        tooltip: "导入压缩包 (.cbz / .zip)",
      ),
      IconButton(
        onPressed: _addFolder,
        icon: const Icon(Icons.create_new_folder_outlined),
        tooltip: "选择文件夹".tl,
      ),
    ];
  }

  Future<void> _importArchiveFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: const ['cbz', 'zip'],
      );
      if (result == null || result.files.isEmpty) return;

      final archivesDir = Directory(
        '${App.dataPath}${Platform.pathSeparator}local_add_comic${Platform.pathSeparator}archives',
      );
      if (!archivesDir.existsSync()) {
        archivesDir.createSync(recursive: true);
      }

      int importedCount = 0;
      int enrichedCount = 0;
      for (final picked in result.files) {
        final srcPath = picked.path;
        if (srcPath == null || srcPath.isEmpty) continue;
        final srcFile = File(srcPath);
        if (!srcFile.existsSync()) continue;
        if (!isSupportedLocalArchivePath(srcPath)) continue;

        // 先检验源文件，跳过损坏的压缩包，不删除用户已选中的原件。
        final probed = (await scanLocalGalleryArchive(srcPath))?.probedArchive;
        if (probed == null) continue;
        final destName = p.basename(srcPath);
        var destPath = p.join(archivesDir.path, destName);
        if (File(destPath).existsSync() &&
            File(destPath).absolute.path.toLowerCase() !=
                srcFile.absolute.path.toLowerCase()) {
          final stem = p.basenameWithoutExtension(destName);
          final ext = p.extension(destName);
          destPath = p.join(
            archivesDir.path,
            '${stem}_${DateTime.now().millisecondsSinceEpoch}$ext',
          );
        }
        if (File(destPath).absolute.path.toLowerCase() !=
            srcFile.absolute.path.toLowerCase()) {
          await srcFile.copy(destPath);
        }

        importedCount++;
        final meta = await LocalComicSourceEnricher.tryAutoEnrich(
          comicPath: destPath,
          rawTitle: probed.displayTitle,
          comicInfo: probed.comicInfo,
          ehViewerHint: probed.ehViewerHint,
        );
        if (meta != null && meta.hasSourceInfo) {
          enrichedCount++;
        }
      }

      if (importedCount == 0) {
        if (mounted) _showMessage("未导入有效漫画压缩包（仅支持含图片的 .cbz / .zip）");
        return;
      }

      final folder = await _controller.addFolder(archivesDir.path);
      if (mounted) {
        _selectShelf('folder:${folder.id}');
        final error = _controller.errorFor(folder.id);
        if (error != null) {
          _showMessage(error);
          return;
        }
        _showMessage(
          enrichedCount > 0
              ? "已导入 $importedCount 个压缩包，自动识别补全 $enrichedCount 本元数据"
              : "已导入 $importedCount 个压缩包（免解压直读）",
        );
      }
    } catch (_) {
      if (mounted) {
        _showMessage("导入压缩包失败，请检查所选压缩包是否可读");
      }
    }
  }

  Widget _buildSelectedSection(BuildContext context) {
    final folder = _selectedFolder;
    if (folder == null) {
      return _LocalPlaceholder(
        title: "还没有本地漫画".tl,
        body: "可导入手机里的漫画文件夹（兼容 EhViewer 下载目录），或直接免解压导入 .cbz / .zip 压缩包。",
        actions: [
          FilledButton.icon(
            onPressed: _addFolder,
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text("导入文件夹"),
          ),
          OutlinedButton.icon(
            onPressed: _importArchiveFiles,
            icon: const Icon(Icons.folder_zip_outlined, size: 18),
            label: const Text("导入压缩包"),
          ),
        ],
      );
    }
    return _buildLocalFolder(context, folder);
  }

  Widget _buildLocalFolder(BuildContext context, LocalComicFolderEntry folder) {
    final error = _controller.errorFor(folder.id);
    final loading = _controller.isLoading(folder.id);
    final comics = _controller.comicsFor(folder.id);
    final filteredComics = _filterComics(comics);
    final maxPage = _maxPageForCount(filteredComics.length);
    final currentPage = _clampPage(_currentPage, maxPage);
    final visibleComics = _paginateComics(filteredComics, currentPage);

    if (loading && comics.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (error != null && comics.isEmpty) {
      return _LocalPlaceholder(
        title: "文件夹不可用".tl,
        body: error,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (loading) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 16),
        ],
        if (filteredComics.isEmpty)
          _LocalPlaceholder(
            title: _searchKeyword.trim().isEmpty ? "未找到漫画".tl : "未找到结果".tl,
            body: _searchKeyword.trim().isEmpty
                ? "每部漫画应为一个目录，目录内包含图片或章节子目录。".tl
                : "${"没有找到匹配的本地漫画".tl}\n$_searchKeyword",
          )
        else ...[
          Transform.translate(
            offset: const Offset(0, -8),
            child: _buildPaginationSection(
              context,
              currentPage: currentPage,
              maxPage: maxPage,
            ),
          ),
          _LocalComicGrid<LocalLibraryComic>(
            items: visibleComics,
            showList: _showList,
            itemBuilder: (context, comic) {
              final meta = comic.metadata ??
                  LocalComicMetadataStore.instance.getSync(comic.path);
              final displayTitle = resolveLocalDisplayTitle(comic.title, meta);
              final pageText = _localChaptersPages(
                comic.chapters.length,
                comic.totalPages,
              );
              final displaySubtitle = (meta != null && meta.author.isNotEmpty)
                  ? meta.author
                  : pageText;
              final badge = _sourceBadgeLabel(comic, meta);

              return _LocalComicCard(
                showList: _showList,
                title: displayTitle,
                subtitle: displaySubtitle,
                meta: pageText,
                accent: badge,
                coverPath: comic.coverPath,
                onTap: () => _showComicActions(context, comic),
                // 纯封面规范（Q186A）：封面保持干净无遮挡，网格视图通过长按触发操作菜单
                onLongPress: () => _showGridComicMenu(context, comic),
                topRight: PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  onSelected: (value) {
                    if (value == "open") {
                      openLocalComicReader(comic);
                    } else if (value == "info") {
                      _showComicActions(context, comic);
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem<String>(
                      value: "open",
                      child: Text("开始阅读".tl),
                    ),
                    const PopupMenuItem<String>(
                      value: "info",
                      child: Text("详情 / 获取漫画信息"),
                    ),
                  ],
                ),
              );
            },
          ),
          Transform.translate(
            offset: const Offset(0, 8),
            child: _buildPaginationSection(
              context,
              currentPage: currentPage,
              maxPage: maxPage,
            ),
          ),
        ],
      ],
    );
  }

  void _onChanged() {
    _ensureSelectionIsValid();
    _filterCacheSource = null;
    _searchIndex.clear();
    if (mounted) {
      setState(() {});
    }
  }

  void _selectShelf(String shelfKey) {
    if (_selectedShelfKey == shelfKey) {
      return;
    }
    setState(() {
      _selectedShelfKey = shelfKey;
      _currentPage = 1;
    });
    _persistString("local_add_comic.selectedShelf", shelfKey);
  }

  String _restoreShelfKey() {
    return _readString("local_add_comic.selectedShelf") ?? "";
  }

  bool _restoreSidebarCollapsed() {
    return _readString("local_add_comic.sidebarCollapsed") == "1";
  }

  bool _restoreShowList() {
    return _readString("local_add_comic.showList") == "1";
  }

  void _toggleSidebar() {
    setState(() {
      _sidebarCollapsed = !_sidebarCollapsed;
    });
    _persistString(
      "local_add_comic.sidebarCollapsed",
      _sidebarCollapsed ? "1" : "0",
    );
  }

  void _toggleDisplayMode() {
    setState(() {
      _showList = !_showList;
      _currentPage = 1;
    });
    _persistString("local_add_comic.showList", _showList ? "1" : "0");
  }

  List<LocalLibraryComic> _filterComics(List<LocalLibraryComic> comics) {
    final keyword = _searchKeyword.trim().toLowerCase();
    if (keyword.isEmpty) {
      return comics;
    }
    if (identical(comics, _filterCacheSource) &&
        keyword == _filterCacheKeyword) {
      return _filterCacheResult;
    }
    final result = _searchIndex.filter(
      comics,
      keyword,
      (comic) {
        final meta = comic.metadata ??
            LocalComicMetadataStore.instance.getSync(comic.path);
        return buildLocalComicSearchHaystack(comic, meta);
      },
    );
    _filterCacheSource = comics;
    _filterCacheKeyword = keyword;
    _filterCacheResult = result;
    return result;
  }

  String _sourceBadgeLabel(LocalLibraryComic comic, LocalComicMetadata? meta) {
    final key = meta?.sourceKey ?? '';
    switch (key) {
      case 'ehentai':
        return 'E-Hentai';
      case 'jm':
        return '禁漫';
      case 'picacg':
        return '哔咔';
      case 'nhentai':
        return 'NHentai';
      case 'htmanga':
        return '绅士漫画';
      case 'hitomi':
        return 'Hitomi';
      default:
        if (key.isNotEmpty) return key;
        return comic.isArchive ? '压缩包' : "本地".tl;
    }
  }

  int _maxPageForCount(int count) {
    if (count <= 0) {
      return 1;
    }
    return ((count - 1) ~/ _pageSize) + 1;
  }

  int _clampPage(int page, int maxPage) {
    if (page < 1) {
      return 1;
    }
    if (page > maxPage) {
      return maxPage;
    }
    return page;
  }

  List<LocalLibraryComic> _paginateComics(
    List<LocalLibraryComic> comics,
    int currentPage,
  ) {
    final startIndex = (currentPage - 1) * _pageSize;
    if (startIndex >= comics.length) {
      return const <LocalLibraryComic>[];
    }
    final endIndex = startIndex + _pageSize;
    return comics.sublist(
      startIndex,
      endIndex > comics.length ? comics.length : endIndex,
    );
  }

  Future<void> _scrollToTop() async {
    if (!mounted || !_contentScrollController.hasClients) {
      return;
    }
    await _contentScrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  void _updateSearchKeyword(String keyword) {
    setState(() {
      _searchKeyword = keyword.trim();
      _currentPage = 1;
    });
    _scrollToTop();
  }

  void _changePage(int page, int maxPage) {
    final nextPage = _clampPage(page, maxPage);
    if (nextPage == _currentPage) {
      return;
    }
    setState(() {
      _currentPage = nextPage;
    });
    _scrollToTop();
  }

  Future<void> _openSearchDialog() async {
    final controller = TextEditingController(text: _searchKeyword);
    final keyword = await showDialog<String>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text("搜索".tl),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: "关键词".tl,
              hintText: "输入标题或目录名".tl,
            ),
            onSubmitted: (value) => Navigator.pop(context, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text("取消".tl),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, ""),
              child: Text("清除".tl),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: Text("确认".tl),
            ),
          ],
        );
      },
    );
    if (keyword == null) {
      return;
    }
    _updateSearchKeyword(keyword);
  }

  Widget _buildPaginationSection(
    BuildContext context, {
    required int currentPage,
    required int maxPage,
  }) {
    return Row(
      children: [
        FilledButton(
          onPressed: currentPage > 1
              ? () => _changePage(currentPage - 1, maxPage)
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
                  final page = await showPageNumberDialog(
                    context,
                    maxPage,
                    initialPage: currentPage,
                  );
                  if (page != null && mounted) {
                    _changePage(page, maxPage);
                  }
                },
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: Text("${"页面".tl} $currentPage / $maxPage"),
                ),
              ),
            ),
          ),
        ),
        FilledButton(
          onPressed: currentPage < maxPage
              ? () => _changePage(currentPage + 1, maxPage)
              : null,
          child: Text("前进".tl),
        ).fixWidth(84),
      ],
    ).paddingVertical(8).paddingHorizontal(16);
  }

  void _ensureSelectionIsValid() {
    if (_selectedShelfKey.startsWith("folder:")) {
      final folderId = _selectedShelfKey.substring("folder:".length);
      if (_controller.folderById(folderId) != null) {
        return;
      }
    }
    final firstFolder =
        _controller.folders.isEmpty ? null : _controller.folders.first;
    _selectedShelfKey = firstFolder == null ? "" : "folder:${firstFolder.id}";
  }

  _SelectedMetadata _selectedMetadata() {
    final folder = _selectedFolder;
    return _SelectedMetadata(
      title: folder == null
          ? "漫画库".tl
          : stripLeadingNumericId(folder.name),
      subtitle: folder == null
          ? "还没有漫画文件夹".tl
          : _controller.errorFor(folder.id) != null
              ? "文件夹不可用".tl
              : _localComicsCount(_controller.comicsFor(folder.id).length),
    );
  }

  LocalComicFolderEntry? get _selectedFolder {
    if (!_selectedShelfKey.startsWith("folder:")) {
      return null;
    }
    return _controller
        .folderById(_selectedShelfKey.substring("folder:".length));
  }

  Future<void> _addFolder() async {
    try {
      final copyToLocal = await _showAddFolderDialog();
      if (copyToLocal == null) {
        return;
      }
      final selected = await _pickDirectoryPath();
      if (selected == null || selected.trim().isEmpty) {
        return;
      }
      final target = copyToLocal
          ? await _copyToLocalAddComicFolder(selected)
          : selected;
      if (target == null) {
        return;
      }
      final folder = await _controller.addFolder(target);
      if (!mounted) {
        return;
      }
      _selectShelf("folder:${folder.id}");
      _showMessage(_controller.errorFor(folder.id) ?? "已添加文件夹".tl);
    } catch (_) {
      if (!mounted) {
        return;
      }
      _showMessage("无法打开文件夹选择器".tl);
    }
  }

  Future<bool?> _showAddFolderDialog() async {
    return showDialog<bool>(
      context: context,
      builder: (context) {
        // iOS 安全作用域授权不持久，重启后会失去对所选目录的访问权限，因此强制复制到本地存储目录
        final forceCopyToLocal = App.isIOS;
        var copyToLocal = forceCopyToLocal;
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: Text("添加文件夹".tl),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CheckboxListTile(
                    value: copyToLocal,
                    onChanged: forceCopyToLocal
                        ? null
                        : (v) => setState(() => copyToLocal = v ?? false),
                    title: Text("将漫画复制到本地存储目录中".tl),
                  ),
                  if (forceCopyToLocal)
                    Text(
                      "因 iOS 系统限制，无法直接引用所选文件夹，漫画将被复制到本地存储目录中。"
                          .tl,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text("取消".tl),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, copyToLocal),
                  child: Text("确认".tl),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<String?> _copyToLocalAddComicFolder(String sourcePath) async {
    final targetRoot = _managedLocalRoot;
    final rootDir = Directory(targetRoot);
    if (!rootDir.existsSync()) {
      rootDir.createSync(recursive: true);
    }
    final safeName = findValidDirectoryName(targetRoot, _basename(sourcePath));
    final destPath = FilePath.join(targetRoot, safeName);
    final destDir = Directory(destPath);
    if (!destDir.existsSync()) {
      destDir.createSync(recursive: true);
    }
    await copyDirectoryIsolate(Directory(sourcePath), destDir);
    return destPath;
  }

  Future<String?> _pickDirectoryPath() async {
    if (App.isAndroid) {
      final canUseExternalStorage =
          await _directoryChannel.invokeMethod<bool>("ensureStorageAccess") ??
          false;
      if (!canUseExternalStorage) {
        throw PlatformException(
          code: "storage_permission_required",
          message:
              "Storage permission is required before choosing a shared folder.",
        );
      }
      final path = await _directoryChannel.invokeMethod<String>(
        "pickDirectory",
      );
      if (path == null || path.trim().isEmpty) {
        return null;
      }
      return path;
    }
    if (App.isIOS) {
      // file_selector 在 iOS 上未实现目录选择，改用原生 UIDocumentPicker 通道
      const channel = MethodChannel("venera/method_channel");
      final path = await channel.invokeMethod<String?>("getDirectoryPath");
      if (path == null || path.trim().isEmpty) {
        return null;
      }
      return path;
    }
    return getDirectoryPath();
  }

  Future<void> _refreshFolderEntry(LocalComicFolderEntry folder) async {
    await _controller.refreshFolder(folder.id);
  }

  Future<void> _openFolder(LocalComicFolderEntry folder) async {
    try {
      if (App.isWindows) {
        await Process.start("explorer.exe", [folder.path], runInShell: true);
      } else if (App.isMacOS) {
        await Process.start("open", [folder.path]);
      } else if (App.isLinux) {
        await Process.start("xdg-open", [folder.path]);
          } else if (App.isAndroid) {
            final opened =
                await _directoryChannel.invokeMethod<bool>(
                  "openDirectory",
                  folder.path,
                ) ??
                false;
            if (!opened) {
              throw Exception("failed_to_open_directory");
            }
      } else {
        throw Exception("unsupported");
      }
    } catch (_) {
      if (mounted) {
        _showMessage("无法打开该文件夹。".tl);
      }
    }
  }

  Future<void> _removeFolderEntry(LocalComicFolderEntry folder) async {
    // 仅托管在 `${App.dataPath}/local_add_comic/` 内的副本才允许删除磁盘文件，
    // 外部本地目录永远只从书库列表移除记录。
    final isManagedCopy = _controller.isManagedCopyPath(folder.path);
    final displayName = stripLeadingNumericId(folder.name);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(isManagedCopy ? "删除托管副本".tl : "从书库移除（保留原文件）".tl),
          content: Text(
            isManagedCopy
                ? '“$displayName”是复制到应用本地目录（local_add_comic）中的托管副本，'
                    '确认后将从书库移除并删除该副本文件夹。\n\n'
                    '原始目录中的漫画文件不受影响。'
                : '仅从书库列表移除，不会删除磁盘上的原始文件。\n\n'
                    '“$displayName”的目录与其中的漫画原件会完整保留在磁盘上，之后可重新导入。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text("取消".tl),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(isManagedCopy ? "删除托管副本".tl : "从书库移除".tl),
            ),
          ],
        );
      },
    );

    if (confirmed != true) {
      return;
    }

    // 先只解除书库中的目录记录（removeFolder 内部不触碰任何磁盘文件）
    await _controller.removeFolder(folder.id);
    if (isManagedCopy) {
      // 仅托管副本走带路径越界校验的安全删除，拒绝越界路径
      try {
        await deleteManagedLocalCopy(
          targetPath: folder.path,
          managedRootPath: _managedLocalRoot,
        );
      } on StateError catch (e) {
        if (mounted) {
          _showMessage("已移除文件夹，但拒绝删除非托管路径：$e");
        }
      }
    } else {
      // 外部原始目录：仅清理本地书库记录，100% 不删除磁盘上的原文件
      await removeLocalRecordOnly(folder.path);
      await LocalComicMetadataStore.instance.removeUnderDirectory(folder.path);
    }
    if (_selectedShelfKey == "folder:${folder.id}") {
      _ensureSelectionIsValid();
    }
    if (mounted) {
      _showMessage(
        isManagedCopy ? "已移除文件夹并删除托管副本".tl : "已从书库移除（保留原文件）".tl,
      );
    }
  }

  void _openFolderSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.72,
            child: _LocalSidebar(
              selectedShelfKey: _selectedShelfKey,
              sidebarCollapsed: false,
              folders: _controller.folders,
              folderCounts: {
                for (final folder in _controller.folders)
                  folder.id: _controller.comicsFor(folder.id).length,
              },
              loadingFolderIds: {
                for (final folder in _controller.folders)
                  if (_controller.isLoading(folder.id)) folder.id,
              },
              onSelectShelf: (value) {
                Navigator.of(context).pop();
                _selectShelf(value);
              },
              onAddFolder: () async {
                Navigator.of(context).pop();
                await _addFolder();
              },
              onRemoveFolder: (folder) async {
                Navigator.of(context).pop();
                await _removeFolderEntry(folder);
              },
              onRefreshFolder: (folder) async {
                Navigator.of(context).pop();
                await _refreshFolderEntry(folder);
              },
            ),
          ),
        );
      },
    );
  }

  Future<void> _showComicActions(
    BuildContext context,
    LocalLibraryComic comic,
  ) async {
    if (UiMode.m1(context)) {
      await showModalBottomSheet(
        context: context,
        builder: (context) => LocalComicInfoView(comic),
      );
    } else {
      showSideBar(App.globalContext!, LocalComicInfoView(comic));
    }
  }

  /// 网格视图长按操作菜单：封面不允许叠加任何控件，操作统一收进长按菜单。
  Future<void> _showGridComicMenu(
    BuildContext context,
    LocalLibraryComic comic,
  ) async {
    final value = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) {
        final title = resolveLocalDisplayTitle(
          comic.title,
          comic.metadata ?? LocalComicMetadataStore.instance.getSync(comic.path),
        );
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                dense: true,
                title: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text("开始阅读".tl),
                onTap: () => Navigator.of(sheetCtx).pop("open"),
              ),
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text("详情 / 获取漫画信息"),
                onTap: () => Navigator.of(sheetCtx).pop("info"),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (!context.mounted) return;
    if (value == "open") {
      openLocalComicReader(comic);
    } else if (value == "info") {
      _showComicActions(context, comic);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}

class _LocalSidebar extends StatelessWidget {
  const _LocalSidebar({
    required this.selectedShelfKey,
    required this.sidebarCollapsed,
    required this.folders,
    required this.folderCounts,
    required this.loadingFolderIds,
    required this.onSelectShelf,
    required this.onAddFolder,
    required this.onRemoveFolder,
    required this.onRefreshFolder,
    this.onToggleCollapse,
  });

  final String selectedShelfKey;
  final bool sidebarCollapsed;
  final List<LocalComicFolderEntry> folders;
  final Map<String, int> folderCounts;
  final Set<String> loadingFolderIds;
  final ValueChanged<String> onSelectShelf;
  final Future<void> Function() onAddFolder;
  final Future<void> Function(LocalComicFolderEntry folder) onRemoveFolder;
  final Future<void> Function(LocalComicFolderEntry folder) onRefreshFolder;
  final VoidCallback? onToggleCollapse;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ColoredBox(
      color: theme.colorScheme.surface.withValues(alpha: 0.95),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 18, 14, 12),
            child: Row(
              children: [
                Icon(
                  Icons.folder_copy_outlined,
                  color: theme.colorScheme.primary,
                ),
                if (!sidebarCollapsed) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      "漫画库".tl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (onToggleCollapse != null)
                  IconButton(
                    onPressed: onToggleCollapse,
                    icon: Icon(
                      sidebarCollapsed
                          ? Icons.chevron_right
                          : Icons.chevron_left,
                    ),
                    tooltip: sidebarCollapsed ? "展开侧栏".tl : "收起侧栏".tl,
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 18),
              children: [
                _SidebarFolderHeader(
                  title: "漫画文件夹".tl,
                  collapsed: sidebarCollapsed,
                  onAdd: onAddFolder,
                ),
                const SizedBox(height: 10),
                if (folders.isEmpty)
                  _SidebarEmptyHint(
                    title: "还没有漫画文件夹".tl,
                    body: "添加一个包含漫画目录或图片文件的文件夹。".tl,
                    collapsed: sidebarCollapsed,
                  )
                else
                  for (final folder in folders) ...[
                    _SidebarItem(
                      label: resolveLocalFolderDisplayName(folder),
                      icon: Icons.folder_outlined,
                      selected: selectedShelfKey == "folder:${folder.id}",
                      count: folderCounts[folder.id] ?? 0,
                      collapsed: sidebarCollapsed,
                      trailing: sidebarCollapsed
                          ? null
                          : PopupMenuButton<String>(
                              icon: loadingFolderIds.contains(folder.id)
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.more_horiz),
                              onSelected: (value) async {
                                if (value == "refresh") {
                                  await onRefreshFolder(folder);
                                } else if (value == "delete") {
                                  await onRemoveFolder(folder);
                                }
                              },
                              itemBuilder: (context) => [
                                PopupMenuItem<String>(
                                  value: "refresh",
                                  child: Text("刷新文件夹".tl),
                                ),
                                PopupMenuItem<String>(
                                  value: "delete",
                                  child: Text("删除".tl),
                                ),
                              ],
                            ),
                      onTap: () => onSelectShelf("folder:${folder.id}"),
                    ),
                    const SizedBox(height: 8),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarFolderHeader extends StatelessWidget {
  const _SidebarFolderHeader({
    required this.title,
    required this.collapsed,
    required this.onAdd,
  });

  final String title;
  final bool collapsed;
  final Future<void> Function() onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      children: [
        if (!collapsed)
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          )
        else
          const Spacer(),
        IconButton(
          onPressed: onAdd,
          icon: const Icon(Icons.create_new_folder_outlined),
          tooltip: "添加文件夹".tl,
        ),
      ],
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.count,
    required this.collapsed,
    required this.onTap,
    this.trailing,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final int count;
  final bool collapsed;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = selected
        ? theme.colorScheme.onSecondaryContainer
        : theme.colorScheme.onSurfaceVariant;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Ink(
          padding: EdgeInsets.symmetric(
            horizontal: collapsed ? 0 : 14,
            vertical: 12,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: selected
                ? theme.colorScheme.secondaryContainer
                : Colors.transparent,
            border: Border.all(
              color: selected
                  ? Colors.transparent
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            mainAxisAlignment:
                collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              Icon(icon, color: foreground),
              if (!collapsed) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: foreground,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                trailing ??
                    _SidebarCountBadge(count: count, selected: selected),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarCountBadge extends StatelessWidget {
  const _SidebarCountBadge({required this.count, required this.selected});

  final int count;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 30),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: selected
            ? theme.colorScheme.primary.withValues(alpha: 0.14)
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        "$count",
        textAlign: TextAlign.center,
        style: theme.textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SidebarEmptyHint extends StatelessWidget {
  const _SidebarEmptyHint({
    required this.title,
    required this.body,
    required this.collapsed,
  });

  final String title;
  final String body;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    if (collapsed) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class _SelectedMetadata {
  const _SelectedMetadata({required this.title, required this.subtitle});

  final String title;
  final String subtitle;
}

class _LocalPlaceholder extends StatelessWidget {
  const _LocalPlaceholder({
    required this.title,
    required this.body,
    this.actions = const [],
  });

  final String title;
  final String body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 28),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.7),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.collections_bookmark_outlined,
                  color: cs.onPrimaryContainer,
                  size: 26,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LocalComicGrid<T> extends StatelessWidget {
  const _LocalComicGrid({
    required this.items,
    required this.itemBuilder,
    required this.showList,
  });

  final List<T> items;
  final Widget Function(BuildContext context, T item) itemBuilder;
  final bool showList;

  @override
  Widget build(BuildContext context) {
    if (showList) {
      return ListView.separated(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, index) => itemBuilder(context, items[index]),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _gridColumnCount(constraints.maxWidth);
        final isCompact = constraints.maxWidth < 600;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: isCompact ? 10 : 14,
            mainAxisSpacing: isCompact ? 10 : 14,
            childAspectRatio: isCompact ? 0.64 : (columns >= 5 ? 0.72 : 0.68),
          ),
          itemBuilder: (context, index) => itemBuilder(context, items[index]),
        );
      },
    );
  }
}

class _LocalComicCard extends StatelessWidget {
  const _LocalComicCard({
    required this.showList,
    required this.title,
    required this.subtitle,
    required this.meta,
    required this.accent,
    required this.onTap,
    this.coverPath,
    this.topRight,
    this.onLongPress,
  });

  final bool showList;
  final String title;
  final String subtitle;
  final String meta;
  final String accent;
  final String? coverPath;
  final VoidCallback onTap;
  final Widget? topRight;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    if (showList) {
      return _buildListCard(context);
    }
    return _buildGridCard(context);
  }

  Widget _buildListCard(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Ink(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
              width: 0.75,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 68,
                height: 94,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _LocalComicCover(coverPath: coverPath),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.replaceAll("\n", " "),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      subtitle.trim().isNotEmpty ? subtitle : meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primaryContainer.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            accent,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onPrimaryContainer,
                              fontWeight: FontWeight.w600,
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                        if (topRight != null) topRight!,
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGridCard(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Material(
      color: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Ink(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
              width: 0.75,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 纯封面规范（Q186A）：封面区域只保留图片本身，不叠加来源标签与操作按钮
              Expanded(
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(11),
                  ),
                  child: _LocalComicCover(coverPath: coverPath),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            title.replaceAll("\n", " "),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              height: 1.25,
                            ),
                          ),
                        ),
                        if (topRight != null) ...[
                          const SizedBox(width: 2),
                          topRight!,
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primaryContainer.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            accent,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onPrimaryContainer,
                              fontWeight: FontWeight.w600,
                              fontSize: 10,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            subtitle.trim().isNotEmpty ? subtitle : meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontSize: 11,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LocalComicCover extends StatelessWidget {
  const _LocalComicCover({this.coverPath});

  final String? coverPath;

  @override
  Widget build(BuildContext context) {
    final path = coverPath?.trim();
    Widget child;
    if (path != null && path.isNotEmpty && File(path).existsSync()) {
      child = Image.file(File(path), fit: BoxFit.cover);
    } else {
      child = const _LocalCoverFallback();
    }

    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: SizedBox.expand(child: child),
    );
  }
}

class _LocalCoverFallback extends StatelessWidget {
  const _LocalCoverFallback();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Icon(
        Icons.menu_book_outlined,
        size: 40,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

Future<void> openLocalComicReader(
  LocalLibraryComic comic, {
  int ep = 1,
  int page = 0,
}) async {
  await History.findOrCreate(LocalComicHistoryEntry(comic));
  App.globalTo(
    () => ComicReadingPage(
      comic.isArchive
          ? LocalArchiveReadingData(comic)
          : LocalFolderReadingData(comic),
      page,
      ep,
    ),
  );
}

bool isLocalHistoryEntry(History history) {
  return history.type.value == "local-folder".hashCode;
}

Future<void> openLocalHistory(History history) async {
  final comic = await LocalLibraryController.instance.loadComicByPath(
    history.target,
  );
  if (comic == null) {
    if (App.globalContext != null) {
      ScaffoldMessenger.of(App.globalContext!).showSnackBar(
        SnackBar(content: Text("本地漫画不存在或无法读取".tl)),
      );
    }
    return;
  }
  await openLocalComicReader(
    comic,
    ep: history.ep <= 0 ? 1 : history.ep,
    page: history.page,
  );
}

class LocalComicInfoView extends StatefulWidget {
  const LocalComicInfoView(this.comic, {super.key});

  final LocalLibraryComic comic;

  @override
  State<LocalComicInfoView> createState() => _LocalComicInfoViewState();
}

class _LocalComicInfoViewState extends State<LocalComicInfoView> {
  int selectedChapter = 0;
  LocalComicMetadata? _meta;
  bool _matching = false;

  @override
  void initState() {
    super.initState();
    _meta = widget.comic.metadata ??
        LocalComicMetadataStore.instance.getSync(widget.comic.path);
  }

  Future<void> _enrichMetadata({bool forceManualSelection = false}) async {
    if (_matching) return;
    setState(() => _matching = true);
    try {
      // 1/2 级：先安全解析 ComicInfo.xml 与新版二进制/旧版文本 .ehviewer
      ComicInfoMetadata? info;
      ({String gid, String token})? ehHint;
      if (widget.comic.isArchive) {
        final probed = probeLocalComicArchiveSync(widget.comic.path);
        info = probed?.comicInfo;
        ehHint = probed?.ehViewerHint;
      } else {
        final xmlFile = File(p.join(widget.comic.path, 'ComicInfo.xml'));
        if (xmlFile.existsSync()) {
          try {
            info = ComicInfoMetadata.parseXmlString(xmlFile.readAsStringSync());
          } catch (_) {}
        }
        final ehFile = File(p.join(widget.comic.path, '.ehviewer'));
        if (ehFile.existsSync()) {
          try {
            ehHint = parseEhViewerInfoBytes(ehFile.readAsBytesSync());
          } catch (_) {}
        }
      }

      final detected = detectComicSourceFromHints(
        fileNameOrTitle: p.basename(widget.comic.path),
        comicInfo: info,
        ehViewerHint: ehHint,
      );
      if (!forceManualSelection && detected != null) {
        final autoMeta = await LocalComicSourceEnricher.tryAutoEnrich(
          comicPath: widget.comic.path,
          rawTitle: widget.comic.title,
          comicInfo: info,
          ehViewerHint: ehHint,
        );
        if (!mounted) return;
        if (autoMeta != null && autoMeta.hasRichDetails) {
          setState(() => _meta = autoMeta);
          unawaited(
            LocalLibraryController.instance.refreshFolder(widget.comic.folderId),
          );
          final tagHint =
              autoMeta.tags.isNotEmpty ? "，共 ${autoMeta.tags.length} 个标签" : "";
          showToast(message: "已获取漫画信息$tagHint");
          return;
        }
      }

      // 第 3 级：未命中精准编号或精准接口拉取失败时，清洗书名并向所有已启用源搜索候选供人工确认。
      // 搜索结果只用于排序推荐，任何评分都不得绕过用户确认自动写入元数据。
      final displayTitle =
          resolveLocalDisplayTitle(widget.comic.title, _meta);
      final candidates = await LocalComicSourceEnricher.searchCandidates(
        displayTitle,
      );
      if (!mounted) return;
      if (candidates.isEmpty) {
        showToast(
          message: detected != null
              ? "联网获取失败，请检查网络或对应漫画源登录状态"
              : "未在已启用漫画源中找到匹配作品",
        );
        return;
      }
      final decision = LocalMatchAssistant.evaluate(
        localTitle: displayTitle,
        localFileName: p.basename(widget.comic.path),
        existingMetadata: _meta,
        localTags: _meta?.tags ?? const [],
        candidates: candidates,
      );
      if (!mounted) return;

      // 始终展示推荐候选、冲突理由并等待用户手动确认；旧版本标题搜索不得自动写入。
      final picked = await _showCandidateDialog(decision);
      if (picked == null || !mounted) return;
      final applied = await LocalComicSourceEnricher.applyCandidate(
        comicPath: widget.comic.path,
        candidate: picked.candidate,
      );
      if (mounted && applied != null) {
        setState(() => _meta = applied);
        unawaited(
          LocalLibraryController.instance.refreshFolder(widget.comic.folderId),
        );
        showToast(message: "已更新漫画作者与标签信息");
      }
    } catch (e) {
      if (mounted) {
        showToast(message: "获取漫画信息失败：$e");
      }
    } finally {
      if (mounted) {
        setState(() => _matching = false);
      }
    }
  }

  Future<void> _manualSelectMatch() async {
    await _enrichMetadata(forceManualSelection: true);
  }

  Future<LocalMatchAssessment?> _showCandidateDialog(
    LocalMatchDecision decision,
  ) {
    final cs = Theme.of(context).colorScheme;
    return showDialog<LocalMatchAssessment>(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          title: const Text("选择匹配的漫画信息"),
          content: SizedBox(
            width: 460,
            height: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: decision.confidence == LocalMatchConfidence.high
                        ? cs.secondaryContainer.withValues(alpha: 0.45)
                        : cs.errorContainer.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        decision.summary,
                        style: Theme.of(dialogCtx).textTheme.bodySmall?.copyWith(
                              color:
                                  decision.confidence == LocalMatchConfidence.high
                                      ? cs.onSecondaryContainer
                                      : cs.onErrorContainer,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        "搜索结果仅用于推荐排序，不会自动写入；请核对冲突理由后手动选择。",
                        style: Theme.of(dialogCtx).textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    itemCount: decision.assessments.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, idx) {
                      final item = decision.assessments[idx];
                      final c = item.candidate;
                      final isRecommended = idx == 0 && decision.best != null;
                      final issueLabels =
                          item.issues.map((e) => e.label).join(' · ');
                      final reasonLabels = item.reasons.join(' · ');
                      return ListTile(
                        selected: isRecommended,
                        leading: CircleAvatar(
                          radius: 14,
                          child: Text(
                            '${idx + 1}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        title: Text(
                          c.comic.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "${isRecommended ? '推荐候选 · ' : ''}${c.sourceName}${c.comic.subTitle.isNotEmpty ? ' · ${c.comic.subTitle}' : ''} · ${item.confidenceLabel}",
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (reasonLabels.isNotEmpty)
                              Text(
                                reasonLabels,
                                style: Theme.of(dialogCtx)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            if (issueLabels.isNotEmpty)
                              Text(
                                "冲突/待核对：$issueLabels",
                                style: TextStyle(color: cs.error),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                        onTap: () => Navigator.of(dialogCtx).pop(item),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text("保留当前信息"),
            ),
          ],
        );
      },
    );
  }

  Widget _buildMetadataSummary(BuildContext context) {
    final meta = _meta;
    final cs = Theme.of(context).colorScheme;
    if (meta == null || !meta.hasSourceInfo) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (meta.author.isNotEmpty || meta.sourceKey.isNotEmpty)
            Text(
              [
                if (meta.author.isNotEmpty) "作者：${meta.author}",
                if (meta.sourceKey.isNotEmpty) "来源：${meta.sourceKey}",
              ].join("  ·  "),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          if (meta.summary.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              meta.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (meta.tags.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final t in meta.tags.take(12))
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.secondaryContainer.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      App.locale.languageCode == 'zh'
                          ? t.translateTagsToCN
                          : t,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _matching ? null : _manualSelectMatch,
              icon: const Icon(Icons.swap_horiz_rounded, size: 16),
              label: const Text("手动选择其他匹配"),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final comic = widget.comic;

    if (App.isFluent) {
      return fluent.ScaffoldPage(
        header: fluent.PageHeader(
          title: Text(resolveLocalDisplayTitle(comic.title, _meta)),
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
                  itemCount: comic.chapters.length,
                  itemBuilder: (context, i) {
                    final chapter = comic.chapters[i];
                    final selected = i == selectedChapter;
                    return fluent.Button(
                      onPressed: () => readSpecifiedEps(i),
                      child: Container(
                        color: Colors.transparent,
                        child: Row(
                          children: [
                            const SizedBox(width: 16),
                            Expanded(child: Text(chapter.title)),
                            const SizedBox(width: 4),
                            if (selected)
                              const Icon(fluent.FluentIcons.check_mark),
                            const SizedBox(width: 16),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: fluent.FilledButton(
                      onPressed: read,
                      child: Text("阅读".tl),
                    ),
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
            padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
            child: Text(
              resolveLocalDisplayTitle(comic.title, _meta),
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: _buildMetadataSummary(context),
          ),
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 300,
                childAspectRatio: 4,
              ),
              itemCount: comic.chapters.length,
              itemBuilder: (context, i) {
                final chapter = comic.chapters[i];
                final selected = i == selectedChapter;
                return Padding(
                  padding: const EdgeInsets.all(4),
                  child: InkWell(
                    borderRadius: const BorderRadius.all(Radius.circular(16)),
                    onTap: () => readSpecifiedEps(i),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                        color: selected
                            ? Theme.of(context).colorScheme.primaryContainer
                            : Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                      ),
                      child: Row(
                        children: [
                          const SizedBox(width: 16),
                          Expanded(child: Text(chapter.title)),
                          const SizedBox(width: 4),
                          if (selected) const Icon(Icons.check),
                          const SizedBox(width: 16),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(
            height: 50,
            child: Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _matching ? null : _enrichMetadata,
                  icon: _matching
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome_outlined, size: 18),
                  label: const Text("获取漫画信息"),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: read,
                    child: Text("阅读".tl),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: MediaQuery.of(context).padding.bottom,
          ),
        ],
      ),
    );
  }

  void read() {
    openLocalComicReader(widget.comic, ep: selectedChapter + 1);
  }

  void readSpecifiedEps(int i) {
    setState(() {
      selectedChapter = i;
    });
    openLocalComicReader(widget.comic, ep: i + 1);
  }
}

class LocalReaderPage extends StatefulWidget {
  const LocalReaderPage({
    required this.comic,
    this.initialChapterId,
    super.key,
  });

  final LocalLibraryComic comic;
  final String? initialChapterId;

  @override
  State<LocalReaderPage> createState() => _LocalReaderPageState();
}

class _LocalReaderPageState extends State<LocalReaderPage> {
  late LocalLibraryChapter selectedChapter = _resolveInitialChapter();

  @override
  Widget build(BuildContext context) {
    final files = _chapterFiles(selectedChapter);
    return Scaffold(
      appBar: AppBar(title: Text(selectedChapter.title)),
      body: Column(
        children: [
          if (widget.comic.chapters.length > 1)
            SizedBox(
              height: 64,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                scrollDirection: Axis.horizontal,
                itemBuilder: (context, index) {
                  final chapter = widget.comic.chapters[index];
                  return ChoiceChip(
                    label: Text(chapter.title),
                    selected: chapter.id == selectedChapter.id,
                    onSelected: (_) {
                      setState(() {
                        selectedChapter = chapter;
                      });
                    },
                  );
                },
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemCount: widget.comic.chapters.length,
              ),
            ),
          Expanded(
            child: ListView.builder(
              itemCount: files.length,
              itemBuilder: (context, index) {
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Image.file(
                      files[index],
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stackTrace) {
                        return Container(
                          height: 220,
                          alignment: Alignment.center,
                          child: const Text("Failed to load image"),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  LocalLibraryChapter _resolveInitialChapter() {
    if (widget.initialChapterId != null) {
      for (final chapter in widget.comic.chapters) {
        if (chapter.id == widget.initialChapterId) {
          return chapter;
        }
      }
    }
    return widget.comic.chapters.first;
  }

  List<File> _chapterFiles(LocalLibraryChapter chapter) {
    final directory = Directory(chapter.path);
    if (!directory.existsSync()) {
      return const <File>[];
    }
    return widget.comic.recovered
        ? recoveredPages(directory)
        : listLocalGalleryImages(directory);
  }
}

class LocalComicFolderEntry {
  const LocalComicFolderEntry({
    required this.id,
    required this.name,
    required this.path,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String path;
  final DateTime createdAt;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      "id": id,
      "name": name,
      "path": path,
      "createdAt": createdAt.millisecondsSinceEpoch,
    };
  }

  factory LocalComicFolderEntry.fromJson(Map<String, dynamic> json) {
    return LocalComicFolderEntry(
      id: json["id"].toString(),
      name: json["name"].toString(),
      path: json["path"].toString(),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (json["createdAt"] as num?)?.toInt() ?? 0,
      ),
    );
  }
}

class LocalLibraryComic {
  factory LocalLibraryComic.fromRecovery(LocalGalleryComicScan scan) =>
      LocalLibraryComic(
        folderId: '',
        recovered: true,
        title: scan.title,
        path: scan.path,
        coverPath: scan.coverImagePath!,
        modifiedAt: scan.modifiedAt,
        chapters: [
          for (final ch in scan.chapters)
            LocalLibraryChapter(
              id: ch.id, title: ch.title, path: ch.path, pageCount: ch.pageCount,
            ),
        ],
      );


  const LocalLibraryComic({
    required this.folderId,
    required this.title,
    required this.path,
    required this.coverPath,
    required this.modifiedAt,
    required this.chapters,
    this.isArchive = false,
    this.recovered = false,
    this.metadata,
  });

  final String folderId;
  final String title;
  final String path;
  final String coverPath;
  final DateTime modifiedAt;
  final List<LocalLibraryChapter> chapters;
  final bool isArchive;
  final bool recovered;
  final LocalComicMetadata? metadata;

  int get totalPages =>
      chapters.fold<int>(0, (count, chapter) => count + chapter.pageCount);
}

/// 解析本地漫画的展示标题：优先清洗元数据标题，其次清洗回退标题。
///
/// 仅用于界面展示与历史/阅读标题，绝不改动物理路径、`metadata.title` 原件
/// 或 `detectComicSourceFromHints` 传入的原始文件名。
String resolveLocalDisplayTitle(
  String fallbackTitle, [
  LocalComicMetadata? meta,
]) {
  if (meta != null && meta.title.trim().isNotEmpty) {
    return stripLeadingNumericId(meta.title);
  }
  return stripLeadingNumericId(fallbackTitle);
}

/// 构造本地漫画的搜索文本（已转小写）：涵盖原始标题、展示标题、作者、来源、
/// 标签、文件名、路径以及章节标题/路径，供 [LocalShelfSearchIndex] 缓存复用。
String buildLocalComicSearchHaystack(
  LocalLibraryComic comic,
  LocalComicMetadata? meta,
) {
  final buffer = StringBuffer();
  void add(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    buffer.write(trimmed.toLowerCase());
    buffer.write('\n');
  }

  add(comic.title);
  add(resolveLocalDisplayTitle(comic.title, meta));
  if (meta != null) {
    add(meta.title);
    add(meta.author);
    add(meta.sourceKey);
    for (final tag in meta.tags) {
      add(tag);
    }
  }
  add(_basename(comic.path));
  add(comic.path);
  for (final chapter in comic.chapters) {
    add(chapter.title);
    add(chapter.path);
  }
  return buffer.toString();
}

/// 收藏夹/书库文件夹的展示名称：仅清洗前导编号，绝不改动 [LocalComicFolderEntry.path]。
String resolveLocalFolderDisplayName(LocalComicFolderEntry folder) {
  return stripLeadingNumericId(folder.name);
}

class LocalLibraryChapter {
  const LocalLibraryChapter({
    required this.id,
    required this.title,
    required this.path,
    required this.pageCount,
    this.archiveEntryNames = const [],
  });

  final String id;
  final String title;
  final String path;
  final int pageCount;
  final List<String> archiveEntryNames;
}

class LocalComicHistoryEntry with HistoryMixin {
  const LocalComicHistoryEntry(this.comic);

  final LocalLibraryComic comic;

  @override
  String get title => resolveLocalDisplayTitle(comic.title, comic.metadata);

  @override
  String? get subTitle {
    if (comic.metadata != null && comic.metadata!.author.isNotEmpty) {
      return comic.metadata!.author;
    }
    return comic.chapters.isEmpty ? null : comic.chapters.first.title;
  }

  @override
  String get cover => comic.coverPath;

  @override
  String get target => comic.path;

  @override
  List<String> get historyTags => comic.metadata?.tags ?? const [];

  @override
  HistoryType get historyType => HistoryType("local-folder".hashCode);
}

String? resolveLocalComicCoverSync(String comicPath) {
  if (isSupportedLocalArchivePath(comicPath) && File(comicPath).existsSync()) {
    final probed = probeLocalComicArchiveSync(comicPath);
    if (probed == null) return null;
    final cachePath = LocalComicMetadataStore.buildArchiveCachePath(
      bucket: 'local_archive_covers',
      archivePath: comicPath,
      entryName: probed.coverEntryName,
    );
    if (File(cachePath).existsSync()) {
      return cachePath;
    }
    return null;
  }
  final directory = Directory(comicPath);
  if (!directory.existsSync()) {
    return null;
  }

  final rootImages = listLocalGalleryImages(directory);

  for (final file in rootImages) {
    if (_basenameWithoutExtension(file.path).toLowerCase() == "cover") {
      return file.path;
    }
  }
  if (rootImages.isNotEmpty) {
    return rootImages.first.path;
  }

  final chapterDirectories = directory
      .listSync(followLinks: false)
      .whereType<Directory>()
      .toList()
    ..sort((a, b) => naturalComparePaths(a.path, b.path));

  for (final chapter in chapterDirectories) {
    final images = listLocalGalleryImages(chapter);
    if (images.isNotEmpty) {
      return images.first.path;
    }
  }
  return null;
}

class LocalFolderReadingData extends ReadingData {
  LocalFolderReadingData(this.comic)
      : _eps = {
          for (final chapter in comic.chapters) chapter.id: chapter.title,
        };

  final LocalLibraryComic comic;
  final Map<String, String> _eps;

  @override
  String get title => resolveLocalDisplayTitle(comic.title, comic.metadata);

  @override
  String get id => comic.path;

  @override
  String get downloadId => "local-folder:${comic.path.hashCode}";

  @override
  ComicType get type => ComicType.other;

  @override
  String get sourceKey => "local-folder";

  @override
  bool get hasEp => true;

  @override
  Map<String, String>? get eps => _eps;

  @override
  FavoriteType get favoriteType => const FavoriteType(-1000);

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async {
    final chapter = comic.chapters.elementAt(ep - 1);
    final directory = Directory(chapter.path);
    if (!directory.existsSync()) {
      return const Res.error("Folder not found");
    }
    final files = comic.recovered
        ? recoveredPages(directory)
        : listLocalGalleryImages(directory);
    return Res(files.map((e) => e.path).toList());
  }

  @override
  Stream<DownloadProgress> loadImageNetwork(
      int ep, int page, String url) async* {
    yield DownloadProgress(1, 1, "", url);
  }

  @override
  ImageProvider createImageProvider(int ep, int page, String url) {
    return FileImage(File(url));
  }

  @override
  String buildImageKey(int ep, int page, String url) => "$ep-$page-$url";
}

/// 移植自 EhViewer 的本地 `.cbz`/`.zip` 免解压按需直读数据源。
class LocalArchiveReadingData extends ReadingData {
  LocalArchiveReadingData(this.comic)
      : _eps = {
          for (final chapter in comic.chapters) chapter.id: chapter.title,
        };

  final LocalLibraryComic comic;
  final Map<String, String> _eps;

  @override
  String get title => resolveLocalDisplayTitle(comic.title, comic.metadata);

  @override
  String get id => comic.path;

  @override
  String get downloadId => "local-archive:${comic.path.hashCode}";

  @override
  ComicType get type => ComicType.other;

  @override
  String get sourceKey => "local-folder";

  @override
  bool get hasEp => comic.chapters.length > 1;

  @override
  Map<String, String>? get eps => _eps;

  @override
  FavoriteType get favoriteType => const FavoriteType(-1000);

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async {
    if (!File(comic.path).existsSync()) {
      return const Res.error("压缩包不存在");
    }
    if (comic.chapters.isEmpty) {
      return const Res.error("空压缩包");
    }
    final safeEp = (ep - 1).clamp(0, comic.chapters.length - 1);
    final chapter = comic.chapters[safeEp];
    return Res(List<String>.from(chapter.archiveEntryNames));
  }

  @override
  Stream<DownloadProgress> loadImageNetwork(
      int ep, int page, String url) async* {
    final destPath = LocalComicMetadataStore.buildArchiveCachePath(
      bucket: 'local_archive_pages',
      archivePath: comic.path,
      entryName: url,
    );
    final extracted = await extractSingleArchiveEntry(
      archivePath: comic.path,
      entryName: url,
      destinationFilePath: destPath,
    );
    yield DownloadProgress(1, 1, "", extracted.path);
  }

  @override
  String buildImageKey(int ep, int page, String url) =>
      "arc-$ep-$page-${comic.path}-${comic.modifiedAt.microsecondsSinceEpoch}-$url";
}

class LocalLibraryController extends ChangeNotifier {
  LocalLibraryController._();

  static final LocalLibraryController instance = LocalLibraryController._();

  List<LocalComicFolderEntry> _folders = const <LocalComicFolderEntry>[];
  final Map<String, List<LocalLibraryComic>> _comicsByFolderId =
      <String, List<LocalLibraryComic>>{};
  final Map<String, String> _errorsByFolderId = <String, String>{};
  final Set<String> _loadingFolderIds = <String>{};
  final _refreshCoordinator = LocalRefreshCoordinator();
  final Set<String> _autoEnrichInFlight = <String>{};
  Future<void>? _initializeFuture;
  bool _initialized = false;

  /// 仅用于测试注入扫描结果以确定性地覆盖并发刷新/页面退出场景，生产环境保持 null。
  Future<List<LocalLibraryComic>> Function(LocalComicFolderEntry folder)?
      debugScanFolderOverride;

  List<LocalComicFolderEntry> get folders =>
      List<LocalComicFolderEntry>.unmodifiable(_folders);

  List<LocalLibraryComic> comicsFor(String folderId) {
    return _comicsByFolderId[folderId] ?? const <LocalLibraryComic>[];
  }

  String? errorFor(String folderId) => _errorsByFolderId[folderId];

  bool isLoading(String folderId) => _loadingFolderIds.contains(folderId);

  LocalComicFolderEntry? folderById(String folderId) {
    for (final folder in _folders) {
      if (folder.id == folderId) {
        return folder;
      }
    }
    return null;
  }

  Future<void> initialize() {
    if (_initialized) {
      return Future<void>.value();
    }
    final pending = _initializeFuture;
    if (pending != null) return pending;
    final future = _loadFolders();
    _initializeFuture = future;
    return future;
  }

  Future<void> _loadFolders() async {
    try {
      final file = File(_storePath);
      if (await file.exists()) {
        try {
          final raw = jsonDecode(await file.readAsString()) as List<dynamic>;
          _folders = raw
              .whereType<Map>()
              .map((item) => LocalComicFolderEntry.fromJson(
                  Map<String, dynamic>.from(item)))
              .toList()
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        } catch (_) {
          _folders = const <LocalComicFolderEntry>[];
        }
      }
      _initialized = true;
      notifyListeners();
      await refreshAll();
    } finally {
      _initializeFuture = null;
    }
  }

  Future<LocalComicFolderEntry> addFolder(String path) async {
    await initialize();
    final normalizedPath = _normalizePath(path);
    for (final folder in _folders) {
      if (_samePath(folder.path, normalizedPath)) {
        await refreshFolder(folder.id);
        return folder;
      }
    }

    final directory = Directory(normalizedPath);
    if (!await directory.exists()) {
      throw StateError("Folder not found.");
    }

    final entry = LocalComicFolderEntry(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: _displayNameForPath(normalizedPath),
      path: normalizedPath,
      createdAt: DateTime.now(),
    );
    _folders = [..._folders, entry];
    await _persist();
    notifyListeners();
    await refreshFolder(entry.id);
    return entry;
  }

  Future<void> removeFolder(String folderId) async {
    await initialize();
    _refreshCoordinator.invalidate(folderId);
    _folders = _folders.where((folder) => folder.id != folderId).toList();
    _comicsByFolderId.remove(folderId);
    _errorsByFolderId.remove(folderId);
    _loadingFolderIds.remove(folderId);
    await _persist();
    notifyListeners();
  }

  Future<void> refreshAll() async {
    await initialize();
    for (final folder in List<LocalComicFolderEntry>.of(_folders)) {
      if (folderById(folder.id) == null) continue;
      await refreshFolder(folder.id);
    }
  }

  Future<void> refreshFolder(String folderId) async {
    await initialize();
    final folder = folderById(folderId);
    if (folder == null) {
      return;
    }

    final token = _refreshCoordinator.begin(folderId);
    _loadingFolderIds.add(folderId);
    _errorsByFolderId.remove(folderId);
    notifyListeners();

    try {
      final comics = await _scanFolder(folder);
      if (!_refreshCoordinator.isCurrent(folderId, token) ||
          folderById(folderId) == null) {
        return;
      }
      _comicsByFolderId[folderId] =
          List<LocalLibraryComic>.unmodifiable(comics);
    } catch (_) {
      if (!_refreshCoordinator.isCurrent(folderId, token) ||
          folderById(folderId) == null) {
        return;
      }
      _comicsByFolderId[folderId] = const <LocalLibraryComic>[];
      _errorsByFolderId[folderId] = Directory(folder.path).existsSync()
          ? "无法读取所选文件夹，请检查访问权限。"
          : "所选文件夹不存在或已被移动。";
    } finally {
      if (_refreshCoordinator.isCurrent(folderId, token) &&
          folderById(folderId) != null) {
        _loadingFolderIds.remove(folderId);
        notifyListeners();
      }
    }
  }

  // Repeated opens reuse the chapter index, never page images or file handles.
  ({String path, DateTime modified, int size, LocalGalleryComicScan scan})? _lastArchive;

  Future<LocalLibraryComic?> loadComicByPath(String comicPath) async {
    await initialize();
    await LocalComicMetadataStore.instance.ensureLoaded();
    if (isSupportedLocalArchivePath(comicPath)) {
      final stat = await File(comicPath).stat();
      if (stat.type == FileSystemEntityType.file) {
        final last = _lastArchive;
        final scan = last != null && last.path == comicPath &&
            last.modified == stat.modified && last.size == stat.size
            ? last.scan : await scanLocalGalleryArchive(comicPath);
        if (scan == null) return null;
        _lastArchive = (path: comicPath, modified: stat.modified, size: stat.size, scan: scan);
        return _buildArchiveComic(scan, folderId: "");
      }
    }
    final directory = Directory(comicPath);
    if (!await directory.exists()) {
      return null;
    }

    final parent = directory.parent.path;
    final name = p.basename(directory.path);
    final index = RecoveryIndex(App.dataPath, parent);
    if (await index.file.exists() && (await index.read()).contains(name)) {
      final scans = await scanLostDownloads(parent, exclude: {}, only: {name});
      return scans.isEmpty ? null : LocalLibraryComic.fromRecovery(scans.first);
    }

    String folderId = "";
    final normalizedComicPath = _normalizePath(comicPath).toLowerCase();
    for (final folder in _folders) {
      final normalizedFolderPath = _normalizePath(folder.path).toLowerCase();
      if (normalizedComicPath.startsWith(normalizedFolderPath)) {
        folderId = folder.id;
        break;
      }
    }

    final scan = await scanLocalGalleryDirectory(directory.path);
    if (scan == null) return null;
    return _buildDirectoryComic(scan, folderId: folderId);
  }

  Future<void> _persist() async {
    final file = File(_storePath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsString(
      jsonEncode(_folders.map((folder) => folder.toJson()).toList()),
    );
  }

  Future<List<LocalLibraryComic>> _scanFolder(
    LocalComicFolderEntry folder,
  ) async {
    await LocalComicMetadataStore.instance.ensureLoaded();
    final directory = Directory(folder.path);
    if (!await directory.exists()) {
      throw StateError("Folder not found: ${folder.path}");
    }
    final override = debugScanFolderOverride;
    if (override != null) {
      return override(folder);
    }

    final scanned = await scanLocalGalleryFolder(folder.path);
    final comics = <LocalLibraryComic>[];
    for (final item in scanned) {
      try {
        final comic = item.isArchive
            ? await _buildArchiveComic(item, folderId: folder.id)
            : await _buildDirectoryComic(item, folderId: folder.id);
        if (comic != null) {
          comics.add(comic);
        }
      } catch (_) {
        // 单个损坏或不可读的条目不应影响同目录其他画廊。
      }
    }
    comics.sort((a, b) {
      final byDate = b.modifiedAt.compareTo(a.modifiedAt);
      return byDate != 0 ? byDate : naturalComparePaths(a.title, b.title);
    });
    return comics;
  }

  /// 免解压扫描单个 `.cbz` / `.zip` 漫画压缩包，只抽首图缓存封面并解析本地元数据。
  Future<LocalLibraryComic?> _buildArchiveComic(
    LocalGalleryComicScan scan, {
    required String folderId,
  }) async {
    final probed = scan.probedArchive;
    if (probed == null) return null;
    final archivePath = scan.path;

    final coverCachePath = LocalComicMetadataStore.buildArchiveCachePath(
      bucket: 'local_archive_covers',
      archivePath: archivePath,
      entryName: probed.coverEntryName,
    );
    try {
      await extractSingleArchiveEntry(
        archivePath: archivePath,
        entryName: probed.coverEntryName,
        destinationFilePath: coverCachePath,
      );
    } catch (_) {
      return null;
    }

    var meta = LocalComicMetadataStore.instance.getSync(archivePath);
    if (meta == null && (probed.comicInfo != null || probed.ehViewerHint != null)) {
      meta = LocalComicMetadata(
        title: stripLeadingNumericId(
          probed.comicInfo?.title.isNotEmpty == true
              ? probed.comicInfo!.title
              : probed.displayTitle,
        ),
        author: probed.comicInfo?.author ?? '',
        summary: probed.comicInfo?.summary ?? '',
        tags: probed.comicInfo?.tags ?? const [],
        sourceUrl: probed.comicInfo?.web ?? '',
      );
      _scheduleAutoEnrich(
        comicPath: archivePath,
        rawTitle: probed.displayTitle,
        comicInfo: probed.comicInfo,
        ehViewerHint: probed.ehViewerHint,
      );
    } else if (meta == null) {
      final hint = detectComicSourceFromHints(
        fileNameOrTitle: p.basename(archivePath),
      );
      if (hint != null) {
        _scheduleAutoEnrich(
          comicPath: archivePath,
          rawTitle: probed.displayTitle,
        );
      }
    }

    return LocalLibraryComic(
      folderId: folderId,
      title: resolveLocalDisplayTitle(probed.displayTitle, meta),
      path: archivePath,
      coverPath: coverCachePath,
      modifiedAt: scan.modifiedAt,
      isArchive: true,
      metadata: meta,
      chapters: [
        for (final ch in scan.chapters)
          LocalLibraryChapter(
            id: ch.id,
            title: ch.title,
            path: archivePath,
            pageCount: ch.pageCount,
            archiveEntryNames: ch.archiveEntryNames,
          ),
      ],
    );
  }

  Future<LocalLibraryComic?> _buildDirectoryComic(
    LocalGalleryComicScan scan, {
    required String folderId,
  }) async {
    final directoryPath = scan.path;
    final coverPath = scan.coverImagePath;
    if (coverPath == null) {
      return null;
    }

    await LocalComicMetadataStore.instance.ensureLoaded();
    var meta = LocalComicMetadataStore.instance.getSync(directoryPath);

    // 扫描目录内的 ComicInfo.xml 与 .ehviewer（兼容新版 CBOR 二进制）
    ComicInfoMetadata? xmlInfo;
    ({String gid, String token})? ehHint;
    final xmlFile = File(p.join(directoryPath, 'ComicInfo.xml'));
    if (xmlFile.existsSync()) {
      try {
        xmlInfo = ComicInfoMetadata.parseXmlString(xmlFile.readAsStringSync());
      } catch (_) {}
    }
    final ehFile = File(p.join(directoryPath, '.ehviewer'));
    if (ehFile.existsSync()) {
      try {
        ehHint = parseEhViewerInfoBytes(ehFile.readAsBytesSync());
      } catch (_) {}
    }

    final rawDirName = _basename(directoryPath);
    final cleanDirTitle = stripLeadingNumericId(rawDirName);

    if (meta == null && (xmlInfo != null || ehHint != null)) {
      if (xmlInfo != null) {
        meta = LocalComicMetadata(
          title: stripLeadingNumericId(
            xmlInfo.title.isNotEmpty ? xmlInfo.title : cleanDirTitle,
          ),
          author: xmlInfo.author,
          summary: xmlInfo.summary,
          tags: xmlInfo.tags,
          sourceKey: ehHint != null ? 'ehentai' : '',
          sourceUrl: ehHint != null
              ? 'https://e-hentai.org/g/${ehHint.gid}/${ehHint.token}/'
              : xmlInfo.web,
        );
      } else if (ehHint != null) {
        meta = LocalComicMetadata(
          title: cleanDirTitle,
          sourceKey: 'ehentai',
          comicId: 'https://e-hentai.org/g/${ehHint.gid}/${ehHint.token}/',
          sourceUrl: 'https://e-hentai.org/g/${ehHint.gid}/${ehHint.token}/',
        );
      }
      // 后台自动尝试联网补全，拉到完整作者/标签后主动通知刷新列表
      _scheduleAutoEnrich(
        comicPath: directoryPath,
        rawTitle: cleanDirTitle,
        comicInfo: xmlInfo,
        ehViewerHint: ehHint,
      );
    }

    final resolvedTitle = (meta != null && meta.title.isNotEmpty)
        ? stripLeadingNumericId(meta.title)
        : cleanDirTitle;

    return LocalLibraryComic(
      folderId: folderId,
      title: resolvedTitle,
      path: directoryPath,
      coverPath: coverPath,
      modifiedAt: scan.modifiedAt,
      metadata: meta,
      chapters: [
        for (final chapter in scan.chapters)
          LocalLibraryChapter(
            id: chapter.id,
            title: chapter.title,
            path: chapter.path,
            pageCount: chapter.pageCount,
          ),
      ],
    );
  }

  /// 同一路径只保留一条后台自动补全任务，避免大书库反复刷新时重复触发网络请求；
  /// 完成后仅在仍挂载于书库中的路径上通知界面刷新。
  void _scheduleAutoEnrich({
    required String comicPath,
    required String rawTitle,
    ComicInfoMetadata? comicInfo,
    ({String gid, String token})? ehViewerHint,
  }) {
    final key = comicPath.trim().toLowerCase();
    if (!_autoEnrichInFlight.add(key)) return;
    unawaited(
      LocalComicSourceEnricher.tryAutoEnrich(
        comicPath: comicPath,
        rawTitle: rawTitle,
        comicInfo: comicInfo,
        ehViewerHint: ehViewerHint,
      ).then((enriched) {
        if (enriched != null && enriched.hasRichDetails) {
          notifyListeners();
        }
      }).whenComplete(() => _autoEnrichInFlight.remove(key)),
    );
  }

  String _displayNameForPath(String path) {
    final basename = _basename(path);
    return basename.isEmpty ? path : basename;
  }

  String _normalizePath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      return trimmed;
    }
    return Directory(trimmed).absolute.path;
  }

  bool _samePath(String a, String b) {
    return _normalizePath(a).toLowerCase() == _normalizePath(b).toLowerCase();
  }

  /// 判断路径是否位于应用托管的本地副本目录（local_add_comic）之内。
  ///
  /// 统一复用 [isManagedLocalCopyPath] 的严格判定（含 `..` 穿越与符号链接逃逸防护），
  /// 只有托管副本才允许删除磁盘文件，外部本地目录永不删除。
  bool isManagedCopyPath(String path) {
    return isManagedLocalCopyPath(path, _managedLocalRoot);
  }
}

/// 应用托管本地副本根目录：`${App.dataPath}/local_add_comic`。
///
/// 所有删除磁盘文件的操作都必须以该目录为安全边界，配合
/// [isManagedLocalCopyPath] / [deleteManagedLocalCopy] 做越界校验。
String get _managedLocalRoot =>
    "${App.dataPath}${Platform.pathSeparator}local_add_comic";

String get _storePath =>
    "${App.dataPath}${Platform.pathSeparator}local_comic_folders.json";

int _gridColumnCount(double width) {
  if (width >= 1400) return 6;
  if (width >= 1180) return 5;
  if (width >= 900) return 4;
  if (width >= 640) return 3;
  if (width >= 360) return 2;
  return 1;
}

String _localComicsCount(int count) => "$count ${"部漫画".tl}";

String _localChaptersPages(int chapters, int pages) =>
    "$chapters ${"章".tl} · $pages ${"页".tl}";

String _basename(String path) {
  final normalized = path.replaceAll("\\", "/");
  final segments = normalized.split("/").where((e) => e.isNotEmpty).toList();
  return segments.isEmpty ? path : segments.last;
}

String _basenameWithoutExtension(String path) {
  final base = _basename(path);
  final index = base.lastIndexOf(".");
  if (index <= 0) {
    return base;
  }
  return base.substring(0, index);
}

Future<void> _persistString(String key, String value) async {
  final file = File(
    "${App.dataPath}${Platform.pathSeparator}local_add_comic_ui.json",
  );
  Map<String, dynamic> data = <String, dynamic>{};
  if (await file.exists()) {
    try {
      data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
  }
  data[key] = value;
  if (!await file.parent.exists()) {
    await file.parent.create(recursive: true);
  }
  await file.writeAsString(jsonEncode(data));
}

String? _readString(String key) {
  final file = File(
    "${App.dataPath}${Platform.pathSeparator}local_add_comic_ui.json",
  );
  if (!file.existsSync()) {
    return null;
  }
  try {
    final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    return data[key]?.toString();
  } catch (_) {
    return null;
  }
}
