part of pica_settings;

/// 漫画评论分组信息
class _ComicCommentsGroup {
  final String sourceKey;
  final String comicId;
  String? comicName;
  final List<_ChapterCommentsInfo> chapters = [];
  int get totalSize => chapters.fold(0, (sum, c) => sum + c.fileSize);

  _ComicCommentsGroup({
    required this.sourceKey,
    required this.comicId,
    this.comicName,
  });

  String get displayName => comicName ?? comicId;
}

/// 单个章节的评论信息
class _ChapterCommentsInfo {
  final String epId;
  String? chapterTitle;
  final DateTime? savedAt;
  final int fileSize;
  final List<dynamic> comments;
  final String filePath;
  bool isLocked;

  _ChapterCommentsInfo({
    required this.epId,
    this.chapterTitle,
    this.savedAt,
    required this.fileSize,
    required this.comments,
    required this.filePath,
    this.isLocked = false,
  });

  String get displayTitle => chapterTitle ?? "章节 $epId".tl;
}

const int _comicCommentsPageSize = 20;
const int _chapterCommentsPageSize = 30;

int _calculatePageCount(int totalItems, int pageSize) {
  if (totalItems <= 0) {
    return 1;
  }
  return ((totalItems - 1) ~/ pageSize) + 1;
}

int _normalizePage(int page, int maxPage) {
  if (page < 1) {
    return 1;
  }
  if (page > maxPage) {
    return maxPage;
  }
  return page;
}

List<T> _slicePageItems<T>(List<T> items, int page, int pageSize) {
  if (items.isEmpty) {
    return const [];
  }
  var maxPage = _calculatePageCount(items.length, pageSize);
  var normalizedPage = _normalizePage(page, maxPage);
  var start = (normalizedPage - 1) * pageSize;
  var end = start + pageSize;
  if (end > items.length) {
    end = items.length;
  }
  return items.sublist(start, end);
}

String _formatCommentManagerSize(int bytes) {
  if (bytes < 1024) return "$bytes B";
  if (bytes < 1024 * 1024) return "${(bytes / 1024).toStringAsFixed(1)} KB";
  return "${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB";
}

String _formatCommentManagerDate(DateTime? date, {bool includeTime = false}) {
  if (date == null) return "";
  var day =
      "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
  if (!includeTime) return day;
  return "$day ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}";
}

/// 普通评论与章节评论管理器共用的列表、搜索和分页状态。
class _CommentManagerListController<T> {
  _CommentManagerListController({
    required this.pageSize,
    required this.matches,
  });

  final int pageSize;
  final bool Function(T item, String keyword) matches;
  final TextEditingController searchController = TextEditingController();

  List<T> _items = [];
  List<T> _filtered = [];
  bool _loading = true;
  int _currentPage = 1;

  List<T> get items => _items;
  List<T> get filtered => _filtered;
  bool get loading => _loading;
  int get currentPage => _currentPage;
  bool get hasKeyword => searchController.text.trim().isNotEmpty;
  int get maxPage => _calculatePageCount(_filtered.length, pageSize);
  List<T> get pageItems => _slicePageItems(_filtered, _currentPage, pageSize);

  void setItems(List<T> items) {
    _items = List<T>.from(items);
    _loading = false;
    _rebuildView();
  }

  void _rebuildView({bool resetPage = false}) {
    var keyword = searchController.text.trim().toLowerCase();
    _filtered = keyword.isEmpty
        ? List<T>.from(_items)
        : _items.where((item) => matches(item, keyword)).toList();

    if (_filtered.isEmpty) {
      _currentPage = 1;
      return;
    }

    _currentPage = resetPage ? 1 : _normalizePage(_currentPage, maxPage);
  }

  void onSearchChanged(String _) {
    _rebuildView(resetPage: true);
  }

  bool nextPage() {
    if (_currentPage >= maxPage) {
      return false;
    }
    _currentPage++;
    return true;
  }

  bool previousPage() {
    if (_currentPage <= 1) {
      return false;
    }
    _currentPage--;
    return true;
  }

  void selectPage(int page) {
    _currentPage = page;
  }

  void dispose() {
    searchController.dispose();
  }
}

Future<bool> _showCommentDeleteConfirmDialog({
  required BuildContext context,
  required String title,
  required String content,
  required String confirmText,
}) async {
  var confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text("取消".tl),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(
            confirmText,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
    ),
  );
  return confirmed == true;
}

Future<void> _confirmAndDeleteCommentManagerItem({
  required BuildContext context,
  required String content,
  required Future<bool> Function() delete,
  required Future<void> Function() reload,
}) async {
  var confirmed = await _showCommentDeleteConfirmDialog(
    context: context,
    title: "确认删除".tl,
    content: content,
    confirmText: "删除".tl,
  );
  if (!confirmed) return;

  var success = await delete();
  if (success) {
    await reload();
    if (context.mounted) {
      context.showMessage(message: "删除成功".tl);
    }
  } else if (context.mounted) {
    context.showMessage(message: "删除失败".tl);
  }
}

Future<void> _deleteAllCommentManagerData({
  required BuildContext context,
  required String content,
  required String directoryName,
  required Future<void> Function() reload,
}) async {
  var confirmed = await _showCommentDeleteConfirmDialog(
    context: context,
    title: "确认删除全部".tl,
    content: content,
    confirmText: "全部删除".tl,
  );
  if (!confirmed) return;

  try {
    var baseDir = Directory("${App.dataPath}/$directoryName");
    if (await baseDir.exists()) {
      await baseDir.delete(recursive: true);
    }
    await reload();
    if (context.mounted) {
      context.showMessage(message: "已全部删除".tl);
    }
  } catch (e) {
    if (context.mounted) {
      context.showMessage(message: "删除失败: $e".tl);
    }
  }
}

class _CommentManagerSummaryCard extends StatelessWidget {
  const _CommentManagerSummaryCard({
    required this.summary,
    required this.totalSize,
    required this.margin,
    this.icon = Icons.storage,
  });

  final String summary;
  final int totalSize;
  final EdgeInsets margin;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      margin: margin,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(summary.tl),
                Text(
                  "占用空间: ${_formatCommentManagerSize(totalSize)}".tl,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CommentManagerEmptyHint extends StatelessWidget {
  const _CommentManagerEmptyHint({
    required this.icon,
    required this.message,
  });

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 64, color: outline),
          const SizedBox(height: 16),
          Text(message.tl, style: TextStyle(color: outline)),
        ],
      ),
    );
  }
}

Widget _buildManagerSearchBox({
  required BuildContext context,
  required TextEditingController controller,
  required ValueChanged<String> onChanged,
  String hintText = "搜索",
}) {
  final field = TextField(
    controller: controller,
    decoration: InputDecoration(
      border: InputBorder.none,
      hintText: hintText.tl,
      prefixIcon: const Icon(Icons.search),
      suffixIcon: controller.text.isEmpty
          ? null
          : IconButton(
              onPressed: () {
                controller.clear();
                onChanged("");
                FocusScope.of(context).unfocus();
              },
              icon: const Icon(Icons.close),
              tooltip: "清空".tl,
            ),
    ),
    onChanged: onChanged,
  );

  return Material(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: field,
    ),
  );
}

Widget _buildManagerPageSelector({
  required BuildContext context,
  required int currentPage,
  required int totalPages,
  required VoidCallback onPrevPage,
  required VoidCallback onNextPage,
  required VoidCallback onSelectPage,
}) {
  final currentPageButton = Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    borderRadius: BorderRadius.circular(8),
    child: InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onSelectPage,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Text("${"页面".tl} $currentPage / $totalPages"),
      ),
    ),
  );

  return Row(
        children: [
          FilledButton(
            onPressed: currentPage > 1 ? onPrevPage : null,
            child: Text("后退".tl),
          ).fixWidth(84),
          Expanded(
            child: Center(child: currentPageButton),
          ),
          FilledButton(
            onPressed: currentPage < totalPages ? onNextPage : null,
            child: Text("前进".tl),
          ).fixWidth(84),
        ],
      )
      .paddingHorizontal(16);
}

Future<void> _selectManagerPage({
  required BuildContext context,
  required int maxPage,
  required ValueChanged<int> onSelected,
}) async {
  String value = "";
  await showDialog(
    context: context,
    builder: (dialogContext) {
      return ContentDialog(
        title: "跳转到页面".tl,
        content: TextField(
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: "页面".tl,
          ),
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
          ],
          onChanged: (v) {
            value = v;
          },
        ).paddingHorizontal(16),
        actions: [
          Button.filled(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              var page = int.tryParse(value);
              if (page == null || page < 1 || page > maxPage) {
                context.showMessage(message: "输入的数字不正确".tl);
                return;
              }
              onSelected(page);
            },
            child: Text("跳转".tl),
          ),
        ],
      );
    },
  );
}

class ChapterCommentsManagerPage extends StatefulWidget {
  const ChapterCommentsManagerPage({super.key});

  @override
  State<ChapterCommentsManagerPage> createState() => _ChapterCommentsManagerPageState();
}

class _ChapterCommentsManagerPageState extends State<ChapterCommentsManagerPage> {
  late final _CommentManagerListController<_ComicCommentsGroup> _controller;
  int _totalFiles = 0;
  int _totalSize = 0;

  @override
  void initState() {
    super.initState();
    _controller = _CommentManagerListController<_ComicCommentsGroup>(
      pageSize: _comicCommentsPageSize,
      matches: _matchesComic,
    );
    _loadData();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    var allComments = await ChapterCommentsStorage.getAllSavedComments();
    if (!mounted) return;

    // 按漫画分组
    var groupMap = <String, _ComicCommentsGroup>{};

    for (var data in allComments) {
      var sourceKey = data['sourceKey'] as String? ?? '';
      var comicId = data['comicId'] as String? ?? '';
      var groupKey = '${sourceKey}_$comicId';

      var group = groupMap.putIfAbsent(groupKey, () => _ComicCommentsGroup(
        sourceKey: sourceKey,
        comicId: comicId,
        comicName: data['comicName'] as String?,
      ));

      // 如果之前没有漫画名但这条数据有，更新漫画名
      if (group.comicName == null && data['comicName'] != null) {
        group.comicName = data['comicName'] as String;
      }

      var savedAtStr = data['savedAt'] as String?;
      DateTime? savedAt;
      if (savedAtStr != null) {
        try {
          savedAt = DateTime.parse(savedAtStr);
        } catch (_) {}
      }

      group.chapters.add(_ChapterCommentsInfo(
        epId: data['epId'] as String? ?? '',
        chapterTitle: data['chapterTitle'] as String?,
        savedAt: savedAt,
        fileSize: data['fileSize'] as int? ?? 0,
        comments: data['comments'] as List<dynamic>? ?? [],
        filePath: data['filePath'] as String? ?? '',
        isLocked: data['isLocked'] == true,
      ));
    }

    var comics = groupMap.values.toList();
    // 按最新评论时间排序
    comics.sort((a, b) {
      var aTime = a.chapters.isNotEmpty ? a.chapters.map((c) => c.savedAt).reduce((v, e) => v?.isAfter(e ?? DateTime(0)) ?? false ? v : e) : null;
      var bTime = b.chapters.isNotEmpty ? b.chapters.map((c) => c.savedAt).reduce((v, e) => v?.isAfter(e ?? DateTime(0)) ?? false ? v : e) : null;
      return (bTime ?? DateTime(0)).compareTo(aTime ?? DateTime(0));
    });

    var totalFiles = allComments.length;
    var totalSize = allComments.fold(0, (sum, c) => sum + (c['fileSize'] as int? ?? 0));

    setState(() {
      _totalFiles = totalFiles;
      _totalSize = totalSize;
      _controller.setItems(comics);
    });
  }

  int get _filteredFiles =>
      _controller.filtered.fold(0, (sum, comic) => sum + comic.chapters.length);

  bool _matchesComic(_ComicCommentsGroup comic, String keyword) {
    if (comic.displayName.toLowerCase().contains(keyword) ||
        comic.comicId.toLowerCase().contains(keyword) ||
        comic.sourceKey.toLowerCase().contains(keyword)) {
      return true;
    }
    return comic.chapters.any((chapter) =>
        chapter.displayTitle.toLowerCase().contains(keyword) ||
        chapter.epId.toLowerCase().contains(keyword));
  }

  void _nextPage() {
    if (!_controller.nextPage()) {
      showToast(message: "已经是最后一页了".tl);
      return;
    }
    setState(() {});
  }

  void _prevPage() {
    if (!_controller.previousPage()) {
      showToast(message: "已经是第一页了".tl);
      return;
    }
    setState(() {});
  }

  Future<void> _selectPage() async {
    await _selectManagerPage(
      context: context,
      maxPage: _controller.maxPage,
      onSelected: (page) {
        setState(() {
          _controller.selectPage(page);
        });
      },
    );
  }

  Future<void> _deleteComic(_ComicCommentsGroup comic) async {
    var displayName = comic.displayName;
    await _confirmAndDeleteCommentManagerItem(
      context: context,
      content: "确定要删除《$displayName》及其所有 ${comic.chapters.length} 个章节的评论吗？".tl,
      delete: () =>
          ChapterCommentsStorage.deleteComicComments(comic.sourceKey, comic.comicId),
      reload: _loadData,
    );
  }

  Future<void> _deleteAll() async {
    await _deleteAllCommentManagerData(
      context: context,
      content: "确定要删除所有已保存的章节评论吗？此操作不可恢复。".tl,
      directoryName: "chapter_comments",
      reload: _loadData,
    );
  }

  void _openComicChapters(_ComicCommentsGroup comic) {
    context.to(() => _ChapterCommentsListPage(comic: comic));
  }

  @override
  Widget build(BuildContext context) {
    var comics = _controller.items;
    var filteredComics = _controller.filtered;
    var pageComics = _controller.pageItems;
    var hasKeyword = _controller.hasKeyword;

    return Scaffold(
      appBar: Appbar(
        title: Text("已保存的章节评论".tl),
        actions: [
          if (comics.isNotEmpty)
            IconButton(
              onPressed: _deleteAll,
              icon: const Icon(Icons.delete_forever),
              tooltip: "全部删除".tl,
            ),
        ],
      ),
      body: _controller.loading
          ? const Center(child: CircularProgressIndicator())
          : comics.isEmpty
              ? const _CommentManagerEmptyHint(
                  icon: Icons.folder_open,
                  message: "暂无已保存的评论",
                )
              : Column(
                  children: [
                    _CommentManagerSummaryCard(
                      summary:
                          "共 ${filteredComics.length} / ${comics.length} 个漫画, $_filteredFiles / $_totalFiles 个章节",
                      totalSize: _totalSize,
                      margin: const EdgeInsets.all(8),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: _buildManagerSearchBox(
                        context: context,
                        controller: _controller.searchController,
                        hintText: "搜索漫画名、章节名、ID",
                        onChanged: (value) {
                          setState(() {
                            _controller.onSearchChanged(value);
                          });
                        },
                      ),
                    ),
                    if (filteredComics.isNotEmpty)
                      _buildManagerPageSelector(
                        context: context,
                        currentPage: _controller.currentPage,
                        totalPages: _controller.maxPage,
                        onPrevPage: _prevPage,
                        onNextPage: _nextPage,
                        onSelectPage: _selectPage,
                      ),
                    Expanded(
                      child: filteredComics.isEmpty
                          ? _CommentManagerEmptyHint(
                              icon: Icons.search_off,
                              message: hasKeyword ? "没有匹配的搜索结果" : "暂无已保存的评论",
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              itemCount: pageComics.length,
                              itemBuilder: (context, index) {
                                var comic = pageComics[index];
                                var subtitle = comic.comicName != null
                                    ? "${comic.sourceKey} · ${comic.chapters.length}个章节".tl
                                    : "来源: ${comic.sourceKey} · ${comic.chapters.length}个章节".tl;

                                return Card(
                                  margin: const EdgeInsets.symmetric(vertical: 4),
                                  child: ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                                      child: Text(
                                        comic.displayName.isNotEmpty
                                            ? comic.displayName.substring(0, 1).toUpperCase()
                                            : "?",
                                        style: TextStyle(
                                          fontSize: 16,
                                          color: Theme.of(context).colorScheme.onPrimaryContainer,
                                        ),
                                      ),
                                    ),
                                    title: Text(
                                      comic.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(subtitle),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          onPressed: () => _openComicChapters(comic),
                                          icon: const Icon(Icons.folder_open),
                                          tooltip: "查看章节".tl,
                                        ),
                                        IconButton(
                                          onPressed: () => _deleteComic(comic),
                                          icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
                                          tooltip: "删除".tl,
                                        ),
                                      ],
                                    ),
                                    onTap: () => _openComicChapters(comic),
                                  ),
                                );
                              },
                            ),
                    ),
                    if (filteredComics.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _buildManagerPageSelector(
                          context: context,
                          currentPage: _controller.currentPage,
                          totalPages: _controller.maxPage,
                          onPrevPage: _prevPage,
                          onNextPage: _nextPage,
                          onSelectPage: _selectPage,
                        ),
                      ),
                  ],
                ),
    );
  }
}

class _ChapterCommentsListPage extends StatefulWidget {
  final _ComicCommentsGroup comic;

  const _ChapterCommentsListPage({required this.comic});

  @override
  State<_ChapterCommentsListPage> createState() => _ChapterCommentsListPageState();
}

class _ChapterCommentsListPageState extends State<_ChapterCommentsListPage> {
  late List<_ChapterCommentsInfo> _allChapters;
  late final _CommentManagerListController<_ChapterCommentsInfo> _controller;

  @override
  void initState() {
    super.initState();
    _controller = _CommentManagerListController<_ChapterCommentsInfo>(
      pageSize: _chapterCommentsPageSize,
      matches: _matchesChapter,
    );
    _allChapters = List.from(widget.comic.chapters);
    // 按保存时间排序，最新的在前
    _allChapters.sort((a, b) => (b.savedAt ?? DateTime(0)).compareTo(a.savedAt ?? DateTime(0)));
    _controller.setItems(_allChapters);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _matchesChapter(_ChapterCommentsInfo chapter, String keyword) {
    return chapter.displayTitle.toLowerCase().contains(keyword) ||
        chapter.epId.toLowerCase().contains(keyword) ||
        _formatCommentManagerDate(chapter.savedAt, includeTime: true)
            .toLowerCase()
            .contains(keyword);
  }

  void _nextPage() {
    if (!_controller.nextPage()) {
      showToast(message: "已经是最后一页了".tl);
      return;
    }
    setState(() {});
  }

  void _prevPage() {
    if (!_controller.previousPage()) {
      showToast(message: "已经是第一页了".tl);
      return;
    }
    setState(() {});
  }

  Future<void> _selectPage() async {
    await _selectManagerPage(
      context: context,
      maxPage: _controller.maxPage,
      onSelected: (page) {
        setState(() {
          _controller.selectPage(page);
        });
      },
    );
  }

  Future<void> _toggleLock(_ChapterCommentsInfo chapter) async {
    var newState = await ChapterCommentsStorage.toggleLock(
      widget.comic.sourceKey,
      widget.comic.comicId,
      chapter.epId,
    );
    if (!mounted) return;
    setState(() {
      chapter.isLocked = newState;
    });
    context.showMessage(message: newState ? "已锁定，禁止联网更新".tl : "已解锁，允许联网更新".tl);
  }

  Future<void> _deleteChapter(_ChapterCommentsInfo chapter) async {
    await _confirmAndDeleteCommentManagerItem(
      context: context,
      content: "确定要删除《${chapter.displayTitle}》的评论吗？".tl,
      delete: () => ChapterCommentsStorage.deleteComments(
        widget.comic.sourceKey,
        widget.comic.comicId,
        chapter.epId,
      ),
      reload: () async {
        if (mounted) {
          setState(() {
            _allChapters.remove(chapter);
            _controller.setItems(_allChapters);
          });
        }
      },
    );
  }

  void _viewChapter(_ChapterCommentsInfo chapter) async {
    var result = await context.to<bool>(() => _ChapterCommentsDetailPage(
      comicName: widget.comic.displayName,
      chapterTitle: chapter.displayTitle,
      sourceKey: widget.comic.sourceKey,
      comicId: widget.comic.comicId,
      epId: chapter.epId,
      comments: chapter.comments,
    ));
    // 如果返回true，说明有评论被删除，刷新数据
    if (result == true) {
      _refreshChapterData(chapter);
    }
  }

  void _refreshChapterData(_ChapterCommentsInfo chapter) async {
    var meta = await ChapterCommentsStorage.loadCommentsWithMeta(
      widget.comic.sourceKey,
      widget.comic.comicId,
      chapter.epId,
    );
    if (meta != null && mounted) {
      setState(() {
        var newComments = meta['comments'] as List<dynamic>? ?? [];
        chapter.comments.clear();
        chapter.comments.addAll(newComments);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    var filteredChapters = _controller.filtered;
    var pageChapters = _controller.pageItems;
    var hasKeyword = _controller.hasKeyword;

    return Scaffold(
      appBar: Appbar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("章节列表".tl, style: const TextStyle(fontSize: 18)),
            Text(widget.comic.displayName, style: const TextStyle(fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
      body: _allChapters.isEmpty
          ? const _CommentManagerEmptyHint(
              icon: Icons.insert_drive_file,
              message: "暂无评论文件",
            )
          : Column(
              children: [
                _CommentManagerSummaryCard(
                  summary:
                      "共 ${filteredChapters.length} / ${_allChapters.length} 个章节",
                  totalSize: filteredChapters.fold(
                    0,
                    (sum, chapter) => sum + chapter.fileSize,
                  ),
                  margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  icon: Icons.comment,
                ),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: _buildManagerSearchBox(
                    context: context,
                    controller: _controller.searchController,
                    hintText: "搜索章节名或章节 ID",
                    onChanged: (value) {
                      setState(() {
                        _controller.onSearchChanged(value);
                      });
                    },
                  ),
                ),
                if (filteredChapters.isNotEmpty)
                  _buildManagerPageSelector(
                    context: context,
                    currentPage: _controller.currentPage,
                    totalPages: _controller.maxPage,
                    onPrevPage: _prevPage,
                    onNextPage: _nextPage,
                    onSelectPage: _selectPage,
                  ),
                Expanded(
                  child: filteredChapters.isEmpty
                      ? _CommentManagerEmptyHint(
                          icon: Icons.search_off,
                          message: hasKeyword ? "没有匹配的章节" : "暂无评论文件",
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          itemCount: pageChapters.length,
                          itemBuilder: (context, index) {
                            var chapter = pageChapters[index];

                            return Card(
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              child: ListTile(
                                leading: const Icon(Icons.comment, color: Colors.blue),
                                title: Text(chapter.displayTitle),
                                subtitle: Text(
                                    "${chapter.comments.length}条评论 · ${_formatCommentManagerSize(chapter.fileSize)} · ${_formatCommentManagerDate(chapter.savedAt, includeTime: true)}"
                                        .tl),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      onPressed: () => _toggleLock(chapter),
                                      icon: Icon(
                                        chapter.isLocked ? Icons.lock : Icons.lock_open,
                                        color: chapter.isLocked ? Colors.orange : Colors.green,
                                      ),
                                      tooltip: chapter.isLocked ? "已锁定，点击解锁".tl : "未锁定，点击锁定".tl,
                                    ),
                                    IconButton(
                                      onPressed: () => _viewChapter(chapter),
                                      icon: const Icon(Icons.visibility),
                                      tooltip: "查看评论".tl,
                                    ),
                                    IconButton(
                                      onPressed: () => _deleteChapter(chapter),
                                      icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
                                      tooltip: "删除".tl,
                                    ),
                                  ],
                                ),
                                onTap: () => _viewChapter(chapter),
                              ),
                            );
                          },
                        ),
                ),
                if (filteredChapters.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _buildManagerPageSelector(
                      context: context,
                      currentPage: _controller.currentPage,
                      totalPages: _controller.maxPage,
                      onPrevPage: _prevPage,
                      onNextPage: _nextPage,
                      onSelectPage: _selectPage,
                    ),
                  ),
              ],
            ),
    );
  }
}

class _ChapterCommentsDetailPage extends StatefulWidget {
  final String comicName;
  final String chapterTitle;
  final String sourceKey;
  final String comicId;
  final String epId;
  final List<dynamic> comments;

  const _ChapterCommentsDetailPage({
    required this.comicName,
    required this.chapterTitle,
    required this.sourceKey,
    required this.comicId,
    required this.epId,
    required this.comments,
  });

  @override
  State<_ChapterCommentsDetailPage> createState() => _ChapterCommentsDetailPageState();
}

class _ChapterCommentsDetailPageState extends State<_ChapterCommentsDetailPage> {
  late List<Map<String, dynamic>> _comments;
  bool _hasChanges = false;

  @override
  void initState() {
    super.initState();
    _comments = widget.comments.map((c) => Map<String, dynamic>.from(c as Map)).toList();
  }

  void _showCommentOptions(Map<String, dynamic> comment, int index) {
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit),
              title: Text("编辑评论".tl),
              onTap: () {
                Navigator.pop(context);
                _editComment(comment);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
              title: Text("删除评论".tl, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () {
                Navigator.pop(context);
                _deleteComment(comment, index);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _editComment(Map<String, dynamic> comment) {
    showDialog(
      context: context,
      builder: (context) => DialogTextController(
        initialText: comment['content'] as String? ?? '',
        builder: (context, controller) => AlertDialog(
          title: Text("编辑评论".tl),
          content: TextField(
            controller: controller,
            maxLines: 5,
            decoration: InputDecoration(
              hintText: "输入评论内容".tl,
              border: const OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text("取消".tl),
            ),
            TextButton(
              onPressed: () async {
                var newContent = controller.text.trim();
                if (newContent.isEmpty) {
                  context.showMessage(message: "评论内容不能为空".tl);
                  return;
                }

                var updatedComment = Map<String, dynamic>.from(comment);
                updatedComment['content'] = newContent;

                var success = await ChapterCommentsStorage.updateComment(
                  widget.sourceKey,
                  widget.comicId,
                  widget.epId,
                  comment['id'] as String,
                  updatedComment,
                );

                if (!mounted || !context.mounted) return;
                if (success) {
                  final row = _comments.indexWhere((c) => c['id'] == comment['id']);
                  if (row >= 0) {
                    setState(() {
                      _comments[row] = updatedComment;
                      _hasChanges = true;
                    });
                  }
                  context.showMessage(message: "编辑成功".tl);
                  Navigator.pop(context);
                } else {
                  context.showMessage(message: "编辑失败".tl);
                }
              },
              child: Text("保存".tl),
            ),
          ],
        ),
      ),
    );
  }

  void _deleteComment(Map<String, dynamic> comment, int index) async {
    var confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text("确认删除".tl),
        content: Text("确定要删除这条评论吗？".tl),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text("取消".tl),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text("删除".tl, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      var success = await ChapterCommentsStorage.deleteSingleComment(
        widget.sourceKey,
        widget.comicId,
        widget.epId,
        comment['id'] as String,
      );

      if (success && mounted) {
        setState(() {
          _comments.removeAt(index);
        });
        context.showMessage(message: "删除成功".tl);
        // 标记有数据变化，返回时通知上级页面刷新
        _hasChanges = true;
      } else {
        if (mounted) {
          context.showMessage(message: "删除失败".tl);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: Appbar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            Navigator.of(context).pop(_hasChanges);
          },
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.chapterTitle, style: const TextStyle(fontSize: 18)),
            Text("${widget.comicName} (${_comments.length}条)".tl, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
      body: _comments.isEmpty
          ? Center(
              child: Text("暂无评论".tl, style: TextStyle(color: Theme.of(context).colorScheme.outline)),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: _comments.length,
              itemBuilder: (context, index) {
                var comment = _comments[index];
                return GestureDetector(
                  onLongPress: () => _showCommentOptions(comment, index),
                  child: Card(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              CircleAvatar(
                                radius: 16,
                                backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                                child: Text(
                                  (comment['userName'] as String? ?? "?").substring(0, 1).toUpperCase(),
                                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onPrimaryContainer),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  comment['userName'] as String? ?? "Unknown".tl,
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                              if (comment['time'] != null)
                                Text(
                                  comment['time'].toString(),
                                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(comment['content'] as String? ?? ""),
                          if (comment['replyCount'] != null && (comment['replyCount'] as num) > 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                "${comment['replyCount']} 条回复".tl,
                                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.primary),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}
