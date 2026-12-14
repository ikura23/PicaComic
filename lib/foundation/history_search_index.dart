import 'dart:math' as math;

import 'package:pica_comic/foundation/comic_details_cache.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/pages/local_add_comic.dart' show isLocalHistoryEntry;
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/utils/opencc.dart';
import 'package:pica_comic/utils/tags_translation.dart';

/// 归一化搜索文本：全角转半角、小写化、折叠空白并做简繁统一。
String normalizeFuzzyText(String input) {
  if (input.isEmpty) return '';
  final sb = StringBuffer();
  for (final rune in input.runes) {
    if (rune == 0x3000) {
      sb.write(' ');
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      sb.writeCharCode(rune - 0xFEE0);
    } else {
      sb.writeCharCode(rune);
    }
  }
  final simplified = OpenCC.traditionalToSimplified(sb.toString());
  return simplified.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 去除标点与空白的紧凑文本，用于跨标点/漏字宽泛匹配。
String _compactText(String normalized) =>
    normalized.replaceAll(RegExp(r'[\s\-_:,./\\|()\[\]【】（）·~`!@#$%^&*+=?<>"]+'), '');

/// 判断 [needle] 是否按顺序作为子序列出现在 [haystack] 中（用于漏字模糊匹配）。
bool _isOrderedSubsequence(String needle, String haystack) {
  if (needle.isEmpty) return true;
  if (needle.length > haystack.length) return false;
  int ni = 0;
  for (int hi = 0; hi < haystack.length && ni < needle.length; hi++) {
    if (haystack.codeUnitAt(hi) == needle.codeUnitAt(ni)) {
      ni++;
    }
  }
  return ni == needle.length;
}

/// 判断两个长度相近的词段是否编辑距离 <= 1（用于英文或长词拼写容错）。
bool _isWithinEditDistanceOne(String a, String b) {
  final la = a.length;
  final lb = b.length;
  if ((la - lb).abs() > 1) return false;
  int i = 0;
  int j = 0;
  int edits = 0;
  while (i < la && j < lb) {
    if (a.codeUnitAt(i) == b.codeUnitAt(j)) {
      i++;
      j++;
    } else {
      edits++;
      if (edits > 1) return false;
      if (la > lb) {
        i++;
      } else if (lb > la) {
        j++;
      } else {
        i++;
        j++;
      }
    }
  }
  if (i < la || j < lb) edits++;
  return edits <= 1;
}

/// 单条历史的预构建多维搜索条目（包含标题、作者、标签原词与中文译名）。
class HistorySearchDoc {
  HistorySearchDoc({
    required this.title,
    required this.author,
    required this.tags,
    String? displayTitle,
    bool includeTagCnTranslation = true,
  }) {
    final fields = <String>[];
    final normTitle = normalizeFuzzyText(title);
    final normDisplayTitle = normalizeFuzzyText(displayTitle ?? '');
    final normAuthor = normalizeFuzzyText(author);
    if (normTitle.isNotEmpty) fields.add(normTitle);
    if (normDisplayTitle.isNotEmpty && normDisplayTitle != normTitle) {
      fields.add(normDisplayTitle);
    }
    if (normAuthor.isNotEmpty) fields.add(normAuthor);

    final tagTokens = <String>{};
    for (final raw in tags) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      tagTokens.add(normalizeFuzzyText(trimmed));
      if (trimmed.contains(':')) {
        final bare = trimmed.split(':').last.trim();
        if (bare.isNotEmpty) {
          tagTokens.add(normalizeFuzzyText(bare));
        }
      }
      if (includeTagCnTranslation) {
        try {
          final cn = trimmed.translateTagsToCN;
          if (cn.isNotEmpty && cn != trimmed) {
            tagTokens.add(normalizeFuzzyText(cn));
          }
        } catch (_) {
          // 单元测试或未加载翻译词库时安全跳过
        }
      }
    }
    fields.addAll(tagTokens.where((e) => e.isNotEmpty));

    _normalizedFields = fields;
    _compactFields = fields.map(_compactText).where((e) => e.isNotEmpty).toList();
    _wordSegments = <String>{
      for (final f in fields)
        ...f
            .split(RegExp(r'[\s\-_:,./\\|()\[\]【】（）]+'))
            .where((w) => w.length >= 3),
    }.toList();
  }

  final String title;
  final String author;
  final List<String> tags;

  late final List<String> _normalizedFields;
  late final List<String> _compactFields;
  late final List<String> _wordSegments;

  /// 对输入查询串执行宽泛模糊匹配（空格多词 AND，支持标题/作者/Tag、简繁互通与容错匹配）。
  bool matchesQuery(String rawQuery) {
    final normalizedQuery = normalizeFuzzyText(rawQuery);
    if (normalizedQuery.isEmpty) return true;

    final tokens = normalizedQuery
        .split(' ')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return true;

    for (final token in tokens) {
      if (!_matchesSingleToken(token)) {
        return false;
      }
    }
    return true;
  }

  bool _matchesSingleToken(String token) {
    // 1. 直接子串命中（最快最准）
    for (final field in _normalizedFields) {
      if (field.contains(token)) return true;
    }

    // 2. 去标点紧凑子串命中（如搜 "fullcolor" 命中 "full_color"）
    final compactToken = _compactText(token);
    if (compactToken.isEmpty) return true;
    for (final cf in _compactFields) {
      if (cf.contains(compactToken)) return true;
    }

    // 3. 漏字/有序子序列宽泛匹配（长度 >= 2 且不过短）
    if (compactToken.length >= 2) {
      for (final cf in _compactFields) {
        // 避免超长文本偶然拼凑噪声：目标字段不能过长超过 24 倍或短词直接匹配
        if (cf.length <= math.max(36, compactToken.length * 10) &&
            _isOrderedSubsequence(compactToken, cf)) {
          return true;
        }
      }
    }

    // 4. 长词容错匹配（长度 >= 4 时允许 1 个字符拼写误差）
    if (compactToken.length >= 4) {
      for (final word in _wordSegments) {
        if (_isWithinEditDistanceOne(compactToken, word)) {
          return true;
        }
      }
    }
    return false;
  }
}

/// 为历史记录构建并缓存多路补齐的搜索索引（融合历史库、本地收藏、下载库、详情缓存与本地压缩包元数据）。
class HistorySearchIndex {
  final Map<String, HistorySearchDoc> _docs = {};

  Future<void> buildForHistories(List<History> histories) async {
    _docs.clear();

    // 1. 收集本地收藏索引
    final favByTarget = <String, ({String author, List<String> tags})>{};
    try {
      for (final item in LocalFavoritesManager().allComics()) {
        final c = item.comic;
        favByTarget[c.target] = (author: c.author, tags: c.tags);
      }
    } catch (_) {}

    // 2. 收集已下载漫画索引
    final dlByTarget = <String, ({String author, List<String> tags})>{};
    try {
      final downloaded = DownloadManager().getAll();
      for (final d in downloaded) {
        dlByTarget[d.id] = (author: d.subTitle, tags: d.tags);
        if (d.id.startsWith('jm')) {
          dlByTarget[d.id.substring(2)] = (author: d.subTitle, tags: d.tags);
        }
      }
    } catch (_) {}

    // 3. 收集详情缓存只读索引
    Map<String, ({String author, List<String> tags})> cacheByTarget = const {};
    try {
      cacheByTarget = ComicDetailsCache().readAllSearchIndex();
    } catch (_) {}

    // 4. 确保本地压缩包/文件夹元数据已加载
    try {
      await LocalComicMetadataStore.instance.ensureLoaded();
    } catch (_) {}

    for (final h in histories) {
      final authors = <String>[
        if (h.subtitle.trim().isNotEmpty) h.subtitle.trim(),
      ];
      final tags = <String>{...h.tags};

      void mergeHint(({String author, List<String> tags})? hint) {
        if (hint == null) return;
        if (hint.author.trim().isNotEmpty) {
          authors.add(hint.author.trim());
        }
        tags.addAll(hint.tags);
      }

      mergeHint(favByTarget[h.target]);
      mergeHint(dlByTarget[h.target]);
      mergeHint(cacheByTarget[h.target]);

      final localMeta = LocalComicMetadataStore.instance.getSync(h.target);
      if (localMeta != null) {
        if (localMeta.author.isNotEmpty) authors.add(localMeta.author);
        tags.addAll(localMeta.tags);
      }

      _docs[h.target] = HistorySearchDoc(
        title: h.title,
        author: authors.toSet().join(' '),
        tags: tags.toList(),
        // 本地历史条目额外纳入清洗后的展示标题，保证展示标题可被搜索命中
        displayTitle: isLocalHistoryEntry(h) ? stripLeadingNumericId(h.title) : null,
      );
    }
  }

  /// 匹配历史条目（若索引尚未就绪，临时构造轻量文档直接匹配，保证首帧可用）。
  bool matches(History h, String query) {
    final doc = _docs[h.target] ??
        HistorySearchDoc(
          title: h.title,
          author: h.subtitle,
          tags: h.tags,
          displayTitle:
              isLocalHistoryEntry(h) ? stripLeadingNumericId(h.title) : null,
        );
    return doc.matchesQuery(query);
  }
}
