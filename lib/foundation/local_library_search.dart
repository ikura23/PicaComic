/// 本地书库搜索索引：为每本漫画按对象缓存一次小写检索文本，
/// 支持空格分隔的多关键词 AND 匹配，避免在列表重建或翻页时重复拼接与遍历章节。
class LocalShelfSearchIndex<T extends Object> {
  Expando<String> _haystacks = Expando<String>();
  int _buildCount = 0;

  /// 实际构建检索文本的次数（缓存命中不增加），便于验证大库重复搜索不重复拼接。
  int get buildCount => _buildCount;

  void clear() {
    _haystacks = Expando<String>();
    _buildCount = 0;
  }

  String haystackFor(T item, String Function(T item) builder) {
    final cached = _haystacks[item];
    if (cached != null) return cached;
    _buildCount++;
    final built = builder(item).toLowerCase();
    _haystacks[item] = built;
    return built;
  }

  bool matchesKeyword(String haystack, String keyword) {
    final tokens = keyword
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return true;
    for (final token in tokens) {
      if (!haystack.contains(token)) return false;
    }
    return true;
  }

  List<T> filter(
    List<T> items,
    String keyword,
    String Function(T item) builder,
  ) {
    final tokens = keyword
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return items;
    final result = <T>[];
    for (final item in items) {
      final haystack = haystackFor(item, builder);
      var matched = true;
      for (final token in tokens) {
        if (!haystack.contains(token)) {
          matched = false;
          break;
        }
      }
      if (matched) result.add(item);
    }
    return result;
  }
}
