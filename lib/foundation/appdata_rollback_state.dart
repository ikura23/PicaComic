import 'package:pica_comic/base.dart';

/// 导入失败回滚时恢复 appdata 中会被 `readDataFromJson` 就地改写的内存集合，
/// 并重新落盘。部分平台（Android 外部目录 / 桌面的 SharedPreferences）
/// 并不在 `MigrationRollbackSnapshot` 的跟踪文件内，仅恢复文件不足以撤回这些改动。
class AppdataRollbackState {
  AppdataRollbackState._({
    required this.searchHistory,
    required this.favoriteTags,
    required this.blockingKeyword,
    required this.jmBlockingKeyword,
    required this.blockedCommentWords,
    required this.firstUse,
    required this.implicitData,
  });

  final List<String> searchHistory;
  final Set<String> favoriteTags;
  final List<String> blockingKeyword;
  final List<String> jmBlockingKeyword;
  final List<String> blockedCommentWords;
  final List<String> firstUse;
  final List<String> implicitData;

  factory AppdataRollbackState.capture(Appdata data) {
    return AppdataRollbackState._(
      searchHistory: List<String>.of(data.searchHistory),
      favoriteTags: Set<String>.of(data.favoriteTags),
      blockingKeyword: List<String>.of(data.blockingKeyword),
      jmBlockingKeyword: List<String>.of(data.jmBlockingKeyword),
      blockedCommentWords: List<String>.of(data.blockedCommentWords),
      firstUse: List<String>.of(data.firstUse),
      implicitData: List<String>.of(data.implicitData),
    );
  }

  Future<void> restore(Appdata data) async {
    data.searchHistory = List<String>.of(searchHistory);
    data.favoriteTags = Set<String>.of(favoriteTags);
    data.blockingKeyword = List<String>.of(blockingKeyword);
    data.jmBlockingKeyword = List<String>.of(jmBlockingKeyword);
    data.blockedCommentWords = List<String>.of(blockedCommentWords);
    data.firstUse = List<String>.of(firstUse);
    data.implicitData = List<String>.of(implicitData);
    await data.writeSearchHistory();
    await data.writeFavoriteTags();
    await data.writeBlockingKeyword();
    await data.writeJmBlockingKeyword();
    await data.writeBlockedCommentWords();
    await data.writeFirstUse();
    await data.writeImplicitData();
  }
}
