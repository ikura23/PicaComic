import 'dart:io';

import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/network/download.dart' show DownloadManager;
import 'package:pica_comic/network/download_model.dart';

/// 统一书库条目的来源类型。
enum UnifiedLibrarySource {
  /// 全部（已下载 + 本地）。
  all,

  /// 应用内下载的漫画。
  downloaded,

  /// 本地导入的漫画（文件夹 / 压缩包）。
  local,
}

/// 轻量本地漫画引用：解耦 `local_add_comic.dart`（含 UI 依赖），便于纯单测直接构造。
class UnifiedLocalComicRef {
  const UnifiedLocalComicRef({
    required this.id,
    required this.path,
    required this.title,
    this.coverPath = '',
    this.modifiedAt,
    this.subtitle = '',
    this.tags = const [],
    this.metadata,
  });

  /// 唯一标识（本地漫画通常使用规范化路径）。
  final String id;

  /// 本地漫画物理路径（文件夹或压缩包）。
  final String path;

  /// 原始标题（展示前会经 [stripLeadingNumericId] 清洗）。
  final String title;

  /// 封面文件路径（可能为空）。
  final String coverPath;

  /// 修改时间（用于倒序排序）。
  final DateTime? modifiedAt;

  /// 附加副标题（如章节名），可留空。
  final String subtitle;

  /// 附加标签。
  final List<String> tags;

  /// 可选元数据，用于补全标题 / 作者 / 标签。
  final LocalComicMetadata? metadata;
}

/// 统一书库条目（已下载漫画与本地漫画的共同展示模型）。
class UnifiedLibraryEntry {
  const UnifiedLibraryEntry({
    required this.id,
    required this.sourceKind,
    required this.displayTitle,
    this.subtitle = '',
    this.coverPath = '',
    required this.updatedAt,
    this.tags = const [],
    this.downloadedItem,
    this.localComic,
  });

  final String id;
  final UnifiedLibrarySource sourceKind;

  /// 已使用 [stripLeadingNumericId] 清洗后的展示标题。
  final String displayTitle;
  final String subtitle;
  final String coverPath;
  final DateTime updatedAt;
  final List<String> tags;
  final DownloadedItem? downloadedItem;
  final UnifiedLocalComicRef? localComic;
}

DateTime _earliestDateTime() => DateTime.fromMillisecondsSinceEpoch(0);

String _resolveDownloadedCoverPath(DownloadedItem item) {
  final directory = item.directory?.trim() ?? '';
  if (directory.isNotEmpty) {
    try {
      final root = DownloadManager().path;
      if (root != null && root.trim().isNotEmpty) {
        return '$root${Platform.pathSeparator}$directory'
            '${Platform.pathSeparator}cover.jpg';
      }
    } catch (_) {
      // DownloadManager 尚未初始化时退回目录相对路径。
    }
    return '$directory${Platform.pathSeparator}cover.jpg';
  }
  try {
    final root = DownloadManager().path;
    if (root != null && root.trim().isNotEmpty) {
      final dir = DownloadManager().getDirectory(item.id);
      return '$root${Platform.pathSeparator}$dir'
          '${Platform.pathSeparator}cover.jpg';
    }
  } catch (_) {
    // 无法解析下载目录时保持空封面路径。
  }
  return '';
}

UnifiedLibraryEntry _entryFromDownloaded(DownloadedItem item) {
  final rawTitle = item.name.trim();
  final displayTitle = stripLeadingNumericId(rawTitle);
  final subtitle = item.subTitle.trim();
  final updatedAt = item.time ?? _earliestDateTime();
  return UnifiedLibraryEntry(
    id: 'downloaded:${item.id}',
    sourceKind: UnifiedLibrarySource.downloaded,
    displayTitle: displayTitle.isNotEmpty ? displayTitle : rawTitle,
    subtitle: subtitle,
    coverPath: _resolveDownloadedCoverPath(item),
    updatedAt: updatedAt,
    tags: item.tags
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false),
    downloadedItem: item,
  );
}

UnifiedLibraryEntry _entryFromLocal(UnifiedLocalComicRef ref) {
  final meta = ref.metadata;
  final rawTitle = (meta != null && meta.title.trim().isNotEmpty)
      ? meta.title.trim()
      : ref.title.trim();
  final displayTitle = stripLeadingNumericId(rawTitle);

  final subtitle = (() {
    if (meta != null && meta.author.trim().isNotEmpty) {
      return meta.author.trim();
    }
    if (ref.subtitle.trim().isNotEmpty) return ref.subtitle.trim();
    return '';
  })();

  final tags = <String>[];
  if (meta != null) {
    for (final tag in meta.tags) {
      final t = tag.trim();
      if (t.isNotEmpty) tags.add(t);
    }
  }
  for (final tag in ref.tags) {
    final t = tag.trim();
    if (t.isNotEmpty && !tags.contains(t)) tags.add(t);
  }

  final updatedAt = ref.modifiedAt ??
      (meta != null && meta.matchedAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(meta.matchedAt)
          : _earliestDateTime());

  return UnifiedLibraryEntry(
    id: 'local:${ref.id}',
    sourceKind: UnifiedLibrarySource.local,
    displayTitle: displayTitle.isNotEmpty ? displayTitle : rawTitle,
    subtitle: subtitle,
    coverPath: ref.coverPath,
    updatedAt: updatedAt,
    tags: List<String>.unmodifiable(tags),
    localComic: ref,
  );
}

bool _matchesKeyword(UnifiedLibraryEntry entry, String lowerKeyword) {
  if (lowerKeyword.isEmpty) return true;
  if (entry.displayTitle.toLowerCase().contains(lowerKeyword)) return true;
  if (entry.subtitle.toLowerCase().contains(lowerKeyword)) return true;
  for (final tag in entry.tags) {
    if (tag.toLowerCase().contains(lowerKeyword)) return true;
  }
  return false;
}

/// 构建统一书库条目列表（纯函数，无 UI 依赖）。
///
/// - 按 [filter] 过滤来源（[UnifiedLibrarySource.all] 表示不筛选）；
/// - [keyword] 非空时对标题 / 副标题 / 标签做大小写不敏感匹配；
/// - 按 `updatedAt` 倒序稳定排序（时间相同保持输入顺序）。
List<UnifiedLibraryEntry> buildUnifiedLibraryEntries({
  required List<DownloadedItem> downloaded,
  required List<UnifiedLocalComicRef> local,
  UnifiedLibrarySource filter = UnifiedLibrarySource.all,
  String keyword = '',
}) {
  final entries = <UnifiedLibraryEntry>[];

  if (filter == UnifiedLibrarySource.all ||
      filter == UnifiedLibrarySource.downloaded) {
    for (final item in downloaded) {
      entries.add(_entryFromDownloaded(item));
    }
  }
  if (filter == UnifiedLibrarySource.all ||
      filter == UnifiedLibrarySource.local) {
    for (final ref in local) {
      entries.add(_entryFromLocal(ref));
    }
  }

  final lowerKeyword = keyword.trim().toLowerCase();
  final filtered = lowerKeyword.isEmpty
      ? entries
      : entries.where((e) => _matchesKeyword(e, lowerKeyword)).toList();

  // 稳定倒序：用原始索引作为次级键，避免相同时间打乱输入顺序。
  final indexed = <(int, UnifiedLibraryEntry)>[
    for (var i = 0; i < filtered.length; i++) (i, filtered[i]),
  ];
  indexed.sort((a, b) {
    final cmp = b.$2.updatedAt.compareTo(a.$2.updatedAt);
    if (cmp != 0) return cmp;
    return a.$1.compareTo(b.$1);
  });

  return [for (final item in indexed) item.$2];
}
