import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/utils/translations.dart';

class SelectDownloadChapter extends StatefulWidget {
  const SelectDownloadChapter(this.eps, this.finishSelect, this.downloadedEps,
      {this.chapters,
      this.readEps,
      this.title,
      this.allActionText,
      this.selectedActionText,
      Key? key})
      : super(key: key);
  final List<String> eps;
  final void Function(List<int>) finishSelect;
  final List<int> downloadedEps;
  final ComicChapters? chapters;

  /// 已读章节编号集合（1-based，与 History.readEpisode 一致）。
  final Set<int>? readEps;
  final String? title;
  final String? allActionText;
  final String? selectedActionText;

  @override
  State<SelectDownloadChapter> createState() => _SelectDownloadChapterState();
}

class _SelectDownloadChapterState extends State<SelectDownloadChapter>
    with SingleTickerProviderStateMixin {
  final List<int> selected = [];
  int _selectedGroupIndex = 0;
  TabController? _tabController;

  bool get _isGrouped => widget.chapters != null && widget.chapters!.isGrouped;

  @override
  void initState() {
    super.initState();
    if (_isGrouped) {
      _tabController = TabController(
        length: widget.chapters!.groupCount,
        initialIndex: 0,
        vsync: this,
      );
    }
  }

  @override
  void dispose() {
    _tabController?.dispose();
    super.dispose();
  }

  List<int> _currentGroupGlobalIndices() {
    if (!_isGrouped) {
      return List<int>.generate(widget.eps.length, (i) => i);
    }
    int offset = 0;
    for (int j = 0; j < _selectedGroupIndex; j++) {
      offset += widget.chapters!.getGroupByIndex(j).length;
    }
    final len = widget.chapters!.getGroupByIndex(_selectedGroupIndex).length;
    return List<int>.generate(len, (i) => offset + i);
  }

  void _selectAllInCurrentGroup() {
    final downloadedSet = widget.downloadedEps.toSet();
    final indices = _currentGroupGlobalIndices();
    setState(() {
      for (final idx in indices) {
        if (!downloadedSet.contains(idx) && !selected.contains(idx)) {
          selected.add(idx);
        }
      }
    });
  }

  void _invertCurrentGroup() {
    final downloadedSet = widget.downloadedEps.toSet();
    final indices = _currentGroupGlobalIndices();
    setState(() {
      for (final idx in indices) {
        if (downloadedSet.contains(idx)) continue;
        if (selected.contains(idx)) {
          selected.remove(idx);
        } else {
          selected.add(idx);
        }
      }
    });
  }

  void _selectUnreadInCurrentGroup() {
    final downloadedSet = widget.downloadedEps.toSet();
    final readSet = widget.readEps ?? const <int>{};
    final indices = _currentGroupGlobalIndices();
    setState(() {
      // 先清除当前分组已有选择，再只选中当前分组中“未下载且未读”的章节
      selected.removeWhere(indices.contains);
      for (final idx in indices) {
        if (!downloadedSet.contains(idx) && !readSet.contains(idx + 1)) {
          selected.add(idx);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final downloadedSet = widget.downloadedEps.toSet();
    final readSet = widget.readEps ?? const <int>{};

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title ?? "下载漫画".tl),
        backgroundColor: colorScheme.surfaceContainerLow,
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
                indicatorColor: colorScheme.primary,
                labelColor: colorScheme.primary,
                unselectedLabelColor: colorScheme.onSurface,
                labelStyle:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                unselectedLabelStyle: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.normal),
                overlayColor: WidgetStateProperty.all(Colors.transparent),
                onTap: (index) {
                  if (index != _selectedGroupIndex) {
                    setState(() {
                      // 保留跨分组已选章节，不再清空 selected
                      _selectedGroupIndex = index;
                    });
                  }
                },
                tabs: widget.chapters!.groups.map((g) => Tab(text: g)).toList(),
              ),
            ),
          ],
          // 批量快捷选择栏
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  TextButton(
                    onPressed: _selectAllInCurrentGroup,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text("全选".tl),
                  ),
                  TextButton(
                    onPressed: _invertCurrentGroup,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text("反选".tl),
                  ),
                  if (widget.readEps != null)
                    TextButton(
                      onPressed: _selectUnreadInCurrentGroup,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text("仅选未读"),
                    ),
                  if (selected.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(() => selected.clear()),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: Text("取消选择".tl),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Builder(builder: (context) {
              List<String> displayEps;
              int Function(int) epOffset;
              if (_isGrouped) {
                var group =
                    widget.chapters!.getGroupByIndex(_selectedGroupIndex);
                displayEps = group.values.toList();
                int offset = 0;
                for (int j = 0; j < _selectedGroupIndex; j++) {
                  offset += widget.chapters!.getGroupByIndex(j).length;
                }
                epOffset = (i) => offset + i;
              } else {
                displayEps = widget.eps;
                epOffset = (i) => i;
              }
              return ListView.builder(
                padding: EdgeInsets.zero,
                itemCount: displayEps.length,
                itemBuilder: (context, i) {
                  var globalIndex = epOffset(i);
                  final isDownloaded = downloadedSet.contains(globalIndex);
                  final isRead = readSet.contains(globalIndex + 1);
                  final statusLabel = isDownloaded
                      ? "已下载".tl
                      : (isRead ? "已读" : null);
                  return CheckboxListTile(
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            displayEps[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: isRead ? colorScheme.outline : null,
                            ),
                          ),
                        ),
                        if (statusLabel != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.outline,
                            ),
                          ),
                        ],
                      ],
                    ),
                    value: selected.contains(globalIndex) || isDownloaded,
                    onChanged: isDownloaded
                        ? null
                        : (v) {
                            setState(() {
                              if (selected.contains(globalIndex)) {
                                selected.remove(globalIndex);
                              } else {
                                selected.add(globalIndex);
                              }
                            });
                          },
                  );
                },
              );
            }),
          ),
          Container(
            height: 50,
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
            child: Row(
              children: [
                const SizedBox(width: 16),
                Expanded(
                  child: TextButton(
                    onPressed: () {
                      var res = <int>[];
                      for (int i = 0; i < widget.eps.length; i++) {
                        if (!downloadedSet.contains(i)) {
                          res.add(i);
                        }
                      }
                      widget.finishSelect(res);
                    },
                    child: Text(widget.allActionText ?? "下载全部".tl),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: FilledButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () {
                            final sorted = List<int>.from(selected)..sort();
                            widget.finishSelect(sorted);
                          },
                    child: Text(
                      selected.isEmpty
                          ? (widget.selectedActionText ?? "下载选中".tl)
                          : "${widget.selectedActionText ?? "下载选中".tl} (${selected.length})",
                    ),
                  ),
                ),
                const SizedBox(width: 16),
              ],
            ),
          ),
          SizedBox(height: MediaQuery.of(context).padding.bottom),
        ],
      ),
    );
  }
}
