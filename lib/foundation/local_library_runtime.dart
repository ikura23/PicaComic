/// 本地书库异步刷新协调器：通过递增令牌丢弃过期扫描结果，
/// 避免慢扫描覆盖新刷新结果或在文件夹被移除后回填数据。
class LocalRefreshCoordinator {
  final Map<String, int> _generations = <String, int>{};

  int begin(String folderId) {
    final next = (_generations[folderId] ?? 0) + 1;
    _generations[folderId] = next;
    return next;
  }

  bool isCurrent(String folderId, int token) {
    return _generations[folderId] == token;
  }

  void invalidate(String folderId) {
    _generations[folderId] = (_generations[folderId] ?? 0) + 1;
  }

  void forget(String folderId) {
    _generations.remove(folderId);
  }

  void clear() {
    _generations.clear();
  }
}
