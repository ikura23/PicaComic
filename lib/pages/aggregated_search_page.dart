import "package:flutter/material.dart";
import 'package:shimmer_animation/shimmer_animation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
//import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/translations.dart';

import 'package:pica_comic/foundation/search_sources.dart';

class AggregatedSearchPage extends StatefulWidget {
  const AggregatedSearchPage({
    super.key,
    required this.keyword,
    this.displayMode = 1,
  });

  final String keyword;

  /// 1: separate display (分开展示), 2: merged display (合并展示)
  final int displayMode;

  @override
  State<AggregatedSearchPage> createState() => _AggregatedSearchPageState();
}

class _AggregatedSearchPageState extends State<AggregatedSearchPage> {
  late final List<ComicSource> sources;

  late final TextEditingController searchController;

  var _keyword = "";

  @override
  void initState() {
    var all = ComicSource.sources
        .where(
          (e) =>
              e.searchPageData != null && e.searchPageData!.loadPage != null,
        )
        .map((e) => e.key)
        .toList();
    sources = all.map((e) => ComicSource.find(e)!).toList();
    _keyword = widget.keyword;
    searchController = TextEditingController(text: widget.keyword);
    super.initState();
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  void onSearch(String text) {
    final next = text.trim();
    if (next.isEmpty || next == _keyword) return;
    setState(() {
      _keyword = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.displayMode == 2) {
      return Scaffold(
        appBar: AppBar(
          title: TextField(
            controller: searchController,
            decoration: InputDecoration(
              hintText: "搜索".tl,
              border: InputBorder.none,
            ),
            onSubmitted: onSearch,
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.search),
              onPressed: () => onSearch(searchController.text),
            ),
          ],
        ),
        body: _MergedSearchComicList(
          key: ValueKey(_keyword),
          keyword: _keyword,
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: enableLiquidGlassUi
            ? GlassSurface(
                height: 42,
                borderRadius: 20,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Center(
                  child: TextField(
                    controller: searchController,
                    decoration: InputDecoration(
                      hintText: "搜索".tl,
                      border: InputBorder.none,
                    ),
                    onSubmitted: onSearch,
                  ),
                ),
              )
            : TextField(
                controller: searchController,
                decoration: InputDecoration(
                  hintText: "搜索".tl,
                  border: InputBorder.none,
                ),
                onSubmitted: onSearch,
              ),
        actions: [
          enableLiquidGlassUi
              ? GlassIconActionButton(
                  icon: Icons.search,
                  tooltip: "搜索".tl,
                  onTap: () => onSearch(searchController.text),
                )
              : IconButton(
                  icon: const Icon(Icons.search),
                  onPressed: () => onSearch(searchController.text),
                ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverList(
            key: ValueKey(_keyword),
            delegate: SliverChildBuilderDelegate((context, index) {
              final source = sources[index];
              return _SearchResultItem(
                key: ValueKey(source.key + _keyword),
                source: source,
                keyword: _keyword,
              );
            }, childCount: sources.length),
          ),
        ],
      ),
    );
  }
}

String _shortSearchFailure(String? message) {
  final text = (message ?? '').trim();
  if (text.isEmpty) return '搜索失败';
  final firstLine = text.split('\n').first.trim();
  if (firstLine.length <= 26) return firstLine;
  return '${firstLine.substring(0, 26)}…';
}

class _MergedSearchComicList extends StatefulWidget {
  const _MergedSearchComicList({
    super.key,
    required this.keyword,
  });

  final String keyword;

  @override
  State<_MergedSearchComicList> createState() => _MergedSearchComicListState();
}

class _MergedSearchComicListState extends State<_MergedSearchComicList> {
  final ValueNotifier<Map<String, String>> _failed =
      ValueNotifier<Map<String, String>>(const {});
  final ValueNotifier<Set<String>> _retrying =
      ValueNotifier<Set<String>>(const {});
  final _tag = 'aggregated_merged_${UniqueKey()}';
  final Map<BaseComic, String> _comicSources = Map.identity();

  @override
  void dispose() {
    _failed.dispose();
    _retrying.dispose();
    super.dispose();
  }

  void _applyFailures(Map<String, String> failures, {required bool replace}) {
    if (!mounted) return;
    final next = replace
        ? <String, String>{}
        : Map<String, String>.from(_failed.value);
    next.addAll(failures);
    _failed.value = Map.unmodifiable(next);
  }

  void _clearFailure(String key) {
    if (!mounted) return;
    if (!_failed.value.containsKey(key)) return;
    final next = Map<String, String>.from(_failed.value)..remove(key);
    _failed.value = Map.unmodifiable(next);
  }

  void _setFailure(String key, String reason) {
    if (!mounted) return;
    final next = Map<String, String>.from(_failed.value);
    next[key] = reason;
    _failed.value = Map.unmodifiable(next);
  }

  Future<void> _retrySource(String key) async {
    if (_retrying.value.contains(key)) return;
    _retrying.value = Set.unmodifiable({..._retrying.value, key});
    final source = ComicSource.find(key);
    final data = source?.searchPageData;
    if (source == null || data == null || data.loadPage == null) {
      _setFailure(key, '不支持搜索');
      _retrying.value = Set.unmodifiable(
        Set<String>.from(_retrying.value)..remove(key),
      );
      return;
    }
    final logic = StateController.findOrNull<ComicsPageLogic<BaseComic>>(
      tag: _tag,
    );
    final page = logic?.current ?? 1;
    final generation = logic?.generation;
    final keyword = widget.keyword;
    bool isCurrent() => mounted && keyword == widget.keyword &&
        logic != null && generation != null &&
        logic.isCurrent(generation) && logic.current == page;
    try {
      final options = (data.searchOptions ?? [])
          .map((e) => e.defaultValue)
          .toList();
      final res = await loadSearchSource(
        () => data.loadPage!(widget.keyword, page, options),
      );
      if (!isCurrent() || logic == null) return;
      if (res.error) {
        _setFailure(key, _shortSearchFailure(res.errorMessage));
        return;
      }
      _clearFailure(key);
      final count = res.subData;
      if (count is int && count > (logic.maxPage ?? 0)) {
        logic.maxPage = count;
      } else if (count == null && res.data.isNotEmpty && logic.maxPage == page) {
        logic.maxPage = null;
      }
      _mergeRetriedComics(key, res.data, logic);
    } catch (e) {
      if (isCurrent()) _setFailure(key, _shortSearchFailure(e.toString()));
    } finally {
      if (mounted) {
        _retrying.value = Set.unmodifiable(
          Set<String>.from(_retrying.value)..remove(key),
        );
      }
    }
  }

  void _mergeRetriedComics(
    String key,
    List<BaseComic> fresh,
    ComicsPageLogic<BaseComic>? logic,
  ) {
    final existing = <String>{};
    if (logic != null) {
      final currentList =
          appdata.settings[25] == '0'
              ? logic.comics ?? const <BaseComic>[]
              : logic.dividedComics?[logic.current] ?? const <BaseComic>[];
      for (final c in currentList) {
        existing.add('${_comicSources[c] ?? '__aggregated__'}:${c.id}');
      }
    }
    final added = <BaseComic>[];
    for (final comic in fresh) {
      if (existing.add('$key:${comic.id}')) {
        _comicSources[comic] = key;
        added.add(comic);
      }
    }
    if (added.isEmpty || logic == null) return;
    if (logic.comics == null) {
      final list = List<BaseComic>.from(added);
      logic.comics = list;
      logic.dividedComics = {logic.current: list};
      logic.message = null;
      logic.loading = false;
    } else {
      final pageList = appdata.settings[25] == '0'
          ? logic.comics : logic.dividedComics?[logic.current];
      pageList?.addAll(added);
    }
    logic.update();
  }

  @override
  Widget build(BuildContext context) {
    return _MergedComicsPage(
      key: ValueKey(widget.keyword),
      keyword: widget.keyword,
      tagName: _tag,
      comicSources: _comicSources,
      failed: _failed,
      retrying: _retrying,
      onFailures: _applyFailures,
      onRetry: _retrySource,
    );
  }
}

class _MergedComicsPage extends ComicsPage<BaseComic> {
  const _MergedComicsPage({
    super.key,
    required this.keyword,
    required this.tagName,
    required this.comicSources,
    required this.failed,
    required this.retrying,
    required this.onFailures,
    required this.onRetry,
  });

  final String tagName;

  final String keyword;
  final Map<BaseComic, String> comicSources;
  final ValueNotifier<Map<String, String>> failed;
  final ValueNotifier<Set<String>> retrying;
  final void Function(Map<String, String> failures, {required bool replace})
      onFailures;
  final void Function(String key) onRetry;

  @override
  String get sourceKey => "__aggregated__";

  @override
  String? get title => null;

  @override
  String? get tag => tagName;

  @override
  Widget get header => SliverToBoxAdapter(
        child: _MergedFailedSourcesBar(
          failed: failed,
          retrying: retrying,
          onRetry: onRetry,
        ),
      );

  @override
  Future<Res<List<BaseComic>>> getComics(int i) async {
    final sources = ComicSource.sources
        .where(
          (e) => e.searchPageData != null && e.searchPageData!.loadPage != null,
        )
        .toList();
    if (sources.isEmpty) {
      return const Res.error('没有可用的搜索源');
    }

    final logic = StateController.find<ComicsPageLogic<BaseComic>>(tag: tagName);
    final generation = logic.generation;
    // Fetch all sources in parallel
    final results = <String, Res<List<BaseComic>>>{};
    await forEachSourceLimited(sources, (source) async {
        if (!logic.isCurrent(generation)) return;
        final options = (source.searchPageData!.searchOptions ?? [])
            .map((e) => e.defaultValue)
            .toList();
        final res = await loadSearchSource(
          () => source.searchPageData!.loadPage!(keyword, i, options),
        );
        results[source.key] = res;
      }, parallel: 8);

    if (!logic.isCurrent(generation)) {
      return const Res.error('搜索已刷新');
    }
    if (i == 1) comicSources.clear();
    final pages = <String, List<BaseComic>>{};
    int? maxPages;
    final failures = <String, String>{};
    for (final source in sources) {
      final result = results[source.key]!;
      if (result.error) {
        failures[source.key] = _shortSearchFailure(result.errorMessage);
        continue;
      }
      pages[source.key] = result.data;
      final count = result.subData;
      if (count is int && (maxPages == null || count > maxPages)) {
        maxPages = count;
      }
    }
    onFailures(failures, replace: i == 1);
    if (pages.isEmpty && results.isNotEmpty) {
      // 保留空列表而非整体错误页，让顶部「失败源提示条」可逐个重试。
      return const Res<List<BaseComic>>([], subData: 1);
    }
    final merged = <BaseComic>[];
    for (final (key, comic) in interleaveSearchResults(
      pages,
      (item) => item.id,
    )) {
      comicSources[comic] = key;
      merged.add(comic);
    }
    return Res<List<BaseComic>>(merged, subData: maxPages);
  }

  @override
  Widget buildItem(BuildContext context, BaseComic item) {
    return buildComicTile(
      context,
      item,
      comicSources[item] ?? sourceKey,
      addonMenuOptions: addonMenuOptions,
    );
  }
}

class _MergedFailedSourcesBar extends StatelessWidget {
  const _MergedFailedSourcesBar({
    required this.failed,
    required this.retrying,
    required this.onRetry,
  });

  final ValueNotifier<Map<String, String>> failed;
  final ValueNotifier<Set<String>> retrying;
  final void Function(String key) onRetry;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<String, String>>(
      valueListenable: failed,
      builder: (context, failedMap, _) {
        if (failedMap.isEmpty) return const SizedBox.shrink();
        return ValueListenableBuilder<Set<String>>(
          valueListenable: retrying,
          builder: (context, retryingSet, _) {
            final cs = Theme.of(context).colorScheme;
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.error_outline, size: 15, color: cs.error),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '部分来源搜索失败，点击标签可单独重试'.tl,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.error,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: failedMap.entries.map((entry) {
                      final name =
                          ComicSource.find(entry.key)?.name.tl ?? entry.key;
                      final busy = retryingSet.contains(entry.key);
                      return ActionChip(
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        avatar: busy
                            ? const SizedBox(
                                width: 12,
                                height: 12,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Icon(
                                Icons.refresh,
                                size: 14,
                                color: cs.error,
                              ),
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 220),
                          child: Text(
                            '$name：${entry.value}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        onPressed: busy ? null : () => onRetry(entry.key),
                      );
                    }).toList(),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _SearchResultItem extends StatefulWidget {
  const _SearchResultItem({
    required this.source,
    required this.keyword,
    super.key,
  });

  final ComicSource source;

  final String keyword;

  @override
  State<_SearchResultItem> createState() => _SearchResultItemState();
}

class _SearchResultItemState extends State<_SearchResultItem>
    with AutomaticKeepAliveClientMixin {
  bool isLoading = true;

  static const _kComicHeight = 200.0;

  get _comicWidth => _kComicHeight * 0.7;

  static const _kLeftPadding = 16.0;

  List<BaseComic>? comics;

  String? error;

  int _request = 0;

  bool get _hasFailed => !isLoading && error != null;

  bool get _isEmptyResult =>
      !isLoading && error == null && (comics == null || comics!.isEmpty);

  Future<void> load() async {
    final request = ++_request;
    final data = widget.source.searchPageData!;
    final loader = data.loadPage;
    final options = (data.searchOptions ?? [])
        .map((e) => e.defaultValue)
        .toList();
    final result = loader == null
        ? Res<List<BaseComic>>.error('Search not supported'.tl)
        : await loadSearchSource(() => loader(widget.keyword, 1, options));
    if (!mounted || request != _request) return;
    setState(() {
      comics = result.dataOrNull;
      error = result.errorMessage;
      isLoading = false;
    });
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(_SearchResultItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyword != widget.keyword ||
        oldWidget.source != widget.source) {
      setState(() {
        isLoading = true;
        comics = null;
        error = null;
      });
      load();
    }
  }

  Widget buildPlaceHolder() {
    return Container(
      height: _kComicHeight,
      width: _comicWidth,
      margin: const EdgeInsets.only(left: _kLeftPadding),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
      ),
    );
  }

  Widget buildComic(BaseComic c) {
    final content = SizedBox(
      width: _comicWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: AnimatedImage(
                image: StreamImageProvider(
                  () => ImageManager()
                      .getCustomThumbnail(c.cover, widget.source.key),
                  c.id,
                ),
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Text(
              c.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
    final child = enableLiquidGlassUi
        ? GlassSurface(
            borderRadius: 16,
            onTap: () {
              App.mainNavigatorKey!.currentContext!.to(
                () => ComicPage(
                  sourceKey: widget.source.key,
                  id: c.id,
                  cover: c.cover,
                ),
              );
            },
            child: content,
          )
        : Card(
            clipBehavior: Clip.antiAlias,
            margin: EdgeInsets.zero,
            child: InkWell(
              onTap: () {
                App.mainNavigatorKey!.currentContext!.to(
                  () => ComicPage(
                    sourceKey: widget.source.key,
                    id: c.id,
                    cover: c.cover,
                  ),
                );
              },
              child: content,
            ),
          );
    return child.paddingLeft(_kLeftPadding).paddingBottom(2);
  }

  void _retry() {
    setState(() {
      isLoading = true;
      error = null;
      comics = null;
    });
    load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final canRetry = widget.source.searchPageData?.loadPage != null;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          title: Text(widget.source.name.tl),
          trailing: _hasFailed && canRetry
              ? TextButton.icon(
                  onPressed: _retry,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: Text('重试'.tl),
                )
              : null,
        ),
        if (isLoading)
          SizedBox(
            height: _kComicHeight,
            width: double.infinity,
            child: Shimmer(
              child: LayoutBuilder(
                builder: (context, constrains) {
                  var itemWidth = _comicWidth + _kLeftPadding;
                  var items = (constrains.maxWidth / itemWidth).ceil();
                  return Stack(
                    children: [
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        child: Row(
                          children: List.generate(
                            items,
                            (index) => buildPlaceHolder(),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          )
        else if (_hasFailed)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 72),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.errorContainer.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.cloud_off_rounded,
                        size: 18, color: cs.error),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        formatDisplayErrorMessage(error!),
                        style: TextStyle(
                          fontSize: 13,
                          color: cs.onErrorContainer,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )
        else if (_isEmptyResult)
          SizedBox(
            height: 64,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Icon(Icons.search_off, color: cs.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      "No search results found".tl,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          SizedBox(
            height: _kComicHeight,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [for (var c in comics!) buildComic(c)],
            ),
          ),
      ],
    );
    return enableLiquidGlassUi
        ? GlassSurface(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            borderRadius: 20,
            onTap: () {
              App.mainNavigatorKey!.currentContext!.to(
                () => SearchResultPage(
                  keyword: widget.keyword,
                  sourceKey: widget.source.key,
                ),
              );
            },
            child: content,
          )
        : Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                App.mainNavigatorKey!.currentContext!.to(
                  () => SearchResultPage(
                    keyword: widget.keyword,
                    sourceKey: widget.source.key,
                  ),
                );
              },
              child: content,
            ),
          );
  }

  @override
  bool get wantKeepAlive => true;
}
