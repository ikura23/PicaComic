import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/utils/tags_translation.dart';

/// 已下载页面排序设置。
///
/// [order] 与 `DownloadSortType` 下标一致：0 时间、1 漫画名、2 作者名、3 大小；
/// [ascending] 为 true 时对应原 `settings[26][1] == '1'` 的升序方向。
class DownloadLibrarySort {
  const DownloadLibrarySort({
    required this.order,
    required this.ascending,
  });

  final int order;
  final bool ascending;

  static DownloadLibrarySort parse(String value) {
    final order = int.tryParse(value.isEmpty ? '' : value[0]) ?? 0;
    final ascending = value.length > 1 && value[1] == '1';
    return DownloadLibrarySort(
      order: order >= 0 && order <= 3 ? order : 0,
      ascending: ascending,
    );
  }

  String get settingValue => '$order${ascending ? 1 : 0}';

  DownloadLibrarySort copyWith({int? order, bool? ascending}) {
    return DownloadLibrarySort(
      order: order ?? this.order,
      ascending: ascending ?? this.ascending,
    );
  }

  int compareEntries(UnifiedLibraryEntry a, UnifiedLibraryEntry b) {
    final cmp = switch (order) {
      1 => _compareText(
          a.displayTitle.toLowerCase(),
          b.displayTitle.toLowerCase(),
          a.displayTitle,
          b.displayTitle,
        ),
      2 => _compareText(
          a.subtitle.toLowerCase(),
          b.subtitle.toLowerCase(),
          a.subtitle,
          b.subtitle,
        ),
      3 => (a.downloadedItem?.comicSize ?? 0)
          .compareTo(b.downloadedItem?.comicSize ?? 0),
      _ => a.updatedAt.compareTo(b.updatedAt),
    };
    return ascending ? cmp : -cmp;
  }

  static int _compareText(
    String aLower,
    String bLower,
    String aRaw,
    String bRaw,
  ) {
    final cmp = aLower.compareTo(bLower);
    return cmp != 0 ? cmp : aRaw.compareTo(bRaw);
  }
}

/// 将排序设置转换为 `DownloadManager.getAll` 的排序参数。
({String order, String direction}) downloadSortQuery(String sortSetting) {
  final sort = DownloadLibrarySort.parse(sortSetting);
  final order = switch (sort.order) {
    1 => 'title',
    2 => 'subtitle',
    3 => 'size',
    _ => 'time',
  };
  return (order: order, direction: sort.ascending ? 'asc' : 'desc');
}

/// 已下载条目在页面上的来源类型（脚本记录按 sourceKey 归类，不改变下载数据本身）。
DownloadType downloadDisplayType(DownloadedItem item) {
  if (item is CustomDownloadedItem) {
    return switch (item.sourceKey) {
      'picacg' => DownloadType.picacg,
      'ehentai' => DownloadType.ehentai,
      'jm' => DownloadType.jm,
      'hitomi' => DownloadType.hitomi,
      'htmanga' => DownloadType.htmanga,
      'nhentai' => DownloadType.nhentai,
      _ => DownloadType.other,
    };
  }
  return item.type;
}

/// 用于分类搜索与详情展示的分类列表。
List<String> downloadDisplayCategories(DownloadedItem item) {
  if (item is DownloadedComic) {
    return List.of(item.comicItem.categories);
  }
  if (item is CustomDownloadedItem) {
    return List.of(item.categories);
  }
  return const <String>[];
}

/// 搜索索引中的单条记录，缓存小写标题 / 标签 / 分类，避免每次键入全量重算。
class DownloadLibraryIndexEntry {
  DownloadLibraryIndexEntry._({
    required this.entry,
    required this.searchFields,
    required this.tagTokens,
    required this.categoryTokens,
    required this.size,
  });

  final UnifiedLibraryEntry entry;
  final List<String> searchFields;
  final List<String> tagTokens;
  final List<String> categoryTokens;
  final double size;

  bool matchesKeyword(String query) =>
      searchFields.any((field) => field.contains(query));

  bool matchesTag(String query) =>
      tagTokens.any((token) => token.contains(query));

  bool matchesCategory(String query) =>
      categoryTokens.any((token) => token.contains(query));
}

class DownloadLibraryQueryResult {
  const DownloadLibraryQueryResult({
    required this.entries,
    required this.total,
    required this.currentPage,
    required this.maxPage,
  });

  final List<UnifiedLibraryEntry> entries;
  final int total;
  final int currentPage;
  final int maxPage;
}

/// 下载页统一书库的搜索 / 筛选 / 排序索引。
///
/// 只在书库数据或排序设置变化时重建一次；输入关键词、切换来源 / 类型 / 分页时
/// 仅遍历预计算好的轻量索引，不再反复重建所有条目与翻译标签。
class DownloadLibraryIndex {
  DownloadLibraryIndex._(this._entries, this.sort);

  final List<DownloadLibraryIndexEntry> _entries;
  final DownloadLibrarySort sort;

  int get length => _entries.length;

  static DownloadLibraryIndex build({
    required List<DownloadedItem> downloaded,
    required List<UnifiedLocalComicRef> local,
    String sortSetting = '00',
  }) {
    final sort = DownloadLibrarySort.parse(sortSetting);
    final rawEntries = buildUnifiedLibraryEntries(
      downloaded: downloaded,
      local: local,
    );
    final items = <DownloadLibraryIndexEntry>[];
    for (final entry in rawEntries) {
      final downloadedItem = entry.downloadedItem;
      final searchFields = <String>[
        entry.displayTitle.toLowerCase(),
        entry.subtitle.toLowerCase(),
        if (downloadedItem != null) ...[
          downloadedItem.name.toLowerCase(),
          downloadedItem.subTitle.toLowerCase(),
        ],
      ].where((field) => field.isNotEmpty).toList(growable: false);

      final tagTokens = <String>{};
      for (final tag in entry.tags) {
        final trimmed = tag.trim();
        if (trimmed.isEmpty) continue;
        tagTokens.add(trimmed.toLowerCase());
        tagTokens.add(trimmed.translateTagsToCN.toLowerCase());
      }

      final categoryTokens = <String>{};
      if (downloadedItem != null) {
        for (final category in downloadDisplayCategories(downloadedItem)) {
          final trimmed = category.trim();
          if (trimmed.isEmpty) continue;
          categoryTokens.add(trimmed.toLowerCase());
          categoryTokens.add(trimmed.translateTagsToCN.toLowerCase());
        }
      }

      items.add(
        DownloadLibraryIndexEntry._(
          entry: entry,
          searchFields: searchFields,
          tagTokens: tagTokens.toList(growable: false),
          categoryTokens: categoryTokens.toList(growable: false),
          size: downloadedItem?.comicSize ?? 0,
        ),
      );
    }

    // 默认按时间倒序时，buildUnifiedLibraryEntries 已按 updatedAt 倒序稳定排序；
    // 原二次排序对所有同键项仅再按下标保序，结果与当前顺序一致，可直接复用。
    if (items.length < 2 || (sort.order == 0 && !sort.ascending)) {
      return DownloadLibraryIndex._(items, sort);
    }
    final indexed = items.indexed.toList();
    indexed.sort((a, b) {
      final cmp = sort.compareEntries(a.$2.entry, b.$2.entry);
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    return DownloadLibraryIndex._(
      [for (final item in indexed) item.$2],
      sort,
    );
  }

  DownloadLibraryQueryResult query({
    UnifiedLibrarySource sourceFilter = UnifiedLibrarySource.all,
    DownloadType? downloadTypeFilter,
    bool searchMode = false,
    bool tagSearchMode = false,
    bool categorySearchMode = false,
    String keyword = '',
    String tagKeyword = '',
    String categoryKeyword = '',
    bool pagination = false,
    int pageSize = 20,
    int currentPage = 1,
  }) {
    final keywordQuery = keyword.trim().toLowerCase();
    final tagQuery = tagKeyword.trim().toLowerCase();
    final categoryQuery = categoryKeyword.trim().toLowerCase();
    final filtered = <DownloadLibraryIndexEntry>[];
    for (final item in _entries) {
      final entry = item.entry;
      if (sourceFilter != UnifiedLibrarySource.all &&
          entry.sourceKind != sourceFilter) {
        continue;
      }
      if (downloadTypeFilter != null) {
        final downloaded = entry.downloadedItem;
        if (downloaded == null) continue;
        if (downloadDisplayType(downloaded) != downloadTypeFilter) continue;
      }
      if (tagSearchMode) {
        if (tagQuery.isNotEmpty && !item.matchesTag(tagQuery)) continue;
      } else if (categorySearchMode) {
        if (categoryQuery.isNotEmpty && !item.matchesCategory(categoryQuery)) {
          continue;
        }
      } else if (searchMode) {
        if (keywordQuery.isNotEmpty && !item.matchesKeyword(keywordQuery)) {
          continue;
        }
      }
      filtered.add(item);
    }

    final total = filtered.length;
    if (!pagination) {
      return DownloadLibraryQueryResult(
        entries: [for (final item in filtered) item.entry],
        total: total,
        currentPage: 1,
        maxPage: 1,
      );
    }

    final safePageSize = pageSize < 1 ? 1 : pageSize;
    final maxPage = (total / safePageSize).ceil();
    var page = currentPage < 1 ? 1 : currentPage;
    if (maxPage == 0) {
      page = 1;
    } else if (page > maxPage) {
      page = maxPage;
    }
    // 空结果仍提供有效首页，避免分页条显示 1/0 或页码输入范围异常。
    final safeMaxPage = maxPage < 1 ? 1 : maxPage;
    final start = (page - 1) * safePageSize;
    final end = start + safePageSize > total ? total : start + safePageSize;
    return DownloadLibraryQueryResult(
      entries: start >= total
          ? <UnifiedLibraryEntry>[]
          : [
              for (var i = start; i < end; i++) filtered[i].entry,
            ],
      total: total,
      currentPage: page,
      maxPage: safeMaxPage,
    );
  }
}
