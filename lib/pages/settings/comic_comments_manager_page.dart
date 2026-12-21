part of pica_settings;

/// 漫画普通评论
class _ComicCommentItem {
  final String sourceKey;
  final String comicId;
  final String? comicName;
  final DateTime? savedAt;
  final int fileSize;
  final List<dynamic> comments;
  final String filePath;

  _ComicCommentItem({
    required this.sourceKey,
    required this.comicId,
    this.comicName,
    this.savedAt,
    required this.fileSize,
    required this.comments,
    required this.filePath,
  });

  String get displayName => comicName ?? comicId;
}

class ComicCommentsManagerPage extends StatefulWidget {
  const ComicCommentsManagerPage({super.key});

  @override
  State<ComicCommentsManagerPage> createState() =>
      _ComicCommentsManagerPageState();
}

class _ComicCommentsManagerPageState extends State<ComicCommentsManagerPage> {
  late final _CommentManagerListController<_ComicCommentItem> _controller =
      _CommentManagerListController<_ComicCommentItem>(
    pageSize: _comicCommentsPageSize,
    matches: _matchesComic,
  );
  int _totalSize = 0;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    var allComments = await ComicCommentsStorage.getAllSavedComments();

    var comics = <_ComicCommentItem>[];
    for (var data in allComments) {
      var savedAtStr = data['savedAt'] as String?;
      DateTime? savedAt;
      if (savedAtStr != null) {
        try {
          savedAt = DateTime.parse(savedAtStr);
        } catch (_) {}
      }
      comics.add(_ComicCommentItem(
        sourceKey: data['sourceKey'] as String? ?? '',
        comicId: data['comicId'] as String? ?? '',
        comicName: data['comicName'] as String?,
        savedAt: savedAt,
        fileSize: data['fileSize'] as int? ?? 0,
        comments: data['comments'] as List<dynamic>? ?? [],
        filePath: data['filePath'] as String? ?? '',
      ));
    }

    // 按保存时间排序, 最新的在前
    comics.sort((a, b) =>
        (b.savedAt ?? DateTime(0)).compareTo(a.savedAt ?? DateTime(0)));

    var totalSize = comics.fold(0, (sum, c) => sum + c.fileSize);

    if (!mounted) return;
    setState(() {
      _controller.setItems(comics);
      _totalSize = totalSize;
    });
  }

  int get _totalComments =>
      _controller.items.fold(0, (sum, c) => sum + c.comments.length);

  int get _filteredComments =>
      _controller.filtered.fold(0, (sum, c) => sum + c.comments.length);

  static bool _matchesComic(_ComicCommentItem comic, String keyword) {
    return comic.displayName.toLowerCase().contains(keyword) ||
        comic.comicId.toLowerCase().contains(keyword) ||
        comic.sourceKey.toLowerCase().contains(keyword);
  }

  void _onSearchChanged(String value) {
    setState(() {
      _controller.onSearchChanged(value);
    });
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

  Future<void> _deleteComic(_ComicCommentItem comic) async {
    var displayName = comic.displayName;
    await _confirmAndDeleteCommentManagerItem(
      context: context,
      content: "确定要删除《$displayName》的 ${comic.comments.length} 条评论吗？".tl,
      delete: () =>
          ComicCommentsStorage.deleteComicComments(comic.sourceKey, comic.comicId),
      reload: _loadData,
    );
  }

  Future<void> _deleteAll() async {
    await _deleteAllCommentManagerData(
      context: context,
      content: "确定要删除所有已保存的普通评论吗？此操作不可恢复。".tl,
      directoryName: "comic_comments",
      reload: _loadData,
    );
  }

  void _viewComic(_ComicCommentItem comic) {
    context.to(() => _ComicCommentsDetailPage(comic: comic));
  }

  @override
  Widget build(BuildContext context) {
    var comics = _controller.items;
    var filteredComics = _controller.filtered;
    var pageComics = _controller.pageItems;
    var hasKeyword = _controller.hasKeyword;

    return Scaffold(
      appBar: Appbar(
        title: Text("已保存的普通评论".tl),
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
                          "共 ${filteredComics.length} / ${comics.length} 个漫画, $_filteredComments / $_totalComments 条评论",
                      totalSize: _totalSize,
                      margin: const EdgeInsets.all(8),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: _buildManagerSearchBox(
                        context: context,
                        controller: _controller.searchController,
                        hintText: "搜索漫画名或 ID",
                        onChanged: _onSearchChanged,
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
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              itemCount: pageComics.length,
                              itemBuilder: (context, index) {
                                var comic = pageComics[index];
                                var subtitle = comic.comicName != null
                                    ? "${comic.sourceKey} · ${comic.comments.length}条评论"
                                    : "来源: ${comic.sourceKey} · ${comic.comments.length}条评论";

                                return Card(
                                  margin:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  child: ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: Theme.of(context)
                                          .colorScheme
                                          .primaryContainer,
                                      child: Text(
                                        comic.displayName.isNotEmpty
                                            ? comic.displayName
                                                .substring(0, 1)
                                                .toUpperCase()
                                            : "?",
                                        style: TextStyle(
                                          fontSize: 16,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onPrimaryContainer,
                                        ),
                                      ),
                                    ),
                                    title: Text(
                                      comic.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(
                                        "$subtitle · ${_formatCommentManagerDate(comic.savedAt)}"
                                            .tl),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          onPressed: () => _viewComic(comic),
                                          icon: const Icon(Icons.visibility),
                                          tooltip: "查看评论".tl,
                                        ),
                                        IconButton(
                                          onPressed: () => _deleteComic(comic),
                                          icon: Icon(Icons.delete,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .error),
                                          tooltip: "删除".tl,
                                        ),
                                      ],
                                    ),
                                    onTap: () => _viewComic(comic),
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

class _ComicCommentsDetailPage extends StatefulWidget {
  final _ComicCommentItem comic;

  const _ComicCommentsDetailPage({required this.comic});

  @override
  State<_ComicCommentsDetailPage> createState() =>
      _ComicCommentsDetailPageState();
}

class _ComicCommentsDetailPageState extends State<_ComicCommentsDetailPage> {
  late List<Map<String, dynamic>> _comments;

  @override
  void initState() {
    super.initState();
    _comments = widget.comic.comments
        .map((c) => Map<String, dynamic>.from(c as Map))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: Appbar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.comic.displayName,
                style: const TextStyle(fontSize: 18)),
            Text(
              "${widget.comic.sourceKey} · ${_comments.length}条评论 · ${_formatCommentManagerDate(widget.comic.savedAt)}"
                  .tl,
              style: const TextStyle(fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
      body: _comments.isEmpty
          ? Center(
              child: Text("暂无评论".tl,
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.outline)),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: _comments.length,
              itemBuilder: (context, index) {
                var comment = _comments[index];
                var replyTo = comment['replyTo'] as String?;
                var content = comment['content'] as String? ?? "";
                if (replyTo != null && replyTo.isNotEmpty) {
                  content = "${"回复".tl} @$replyTo：\n$content";
                }
                return Card(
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
                              backgroundColor: Theme.of(context)
                                  .colorScheme
                                  .primaryContainer,
                              child: Text(
                                (comment['userName'] as String? ?? "?")
                                    .substring(0, 1)
                                    .toUpperCase(),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onPrimaryContainer),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                comment['userName'] as String? ?? "Unknown".tl,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                            if (comment['time'] != null)
                              Flexible(
                                child: Text(
                                  comment['time'].toString(),
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outline),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(content),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
