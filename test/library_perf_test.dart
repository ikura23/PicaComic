// 26121709 第二批：历史、收藏与下载书库列表热点离线回归。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_search_index.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/favorites/favorites_page.dart';
import 'package:pica_comic/pages/history_page.dart';

class _FakeDownloadedItem extends DownloadedItem {
  _FakeDownloadedItem({
    required this.id,
    required this.name,
    required this.epList,
    required this.downloadedList,
  });

  @override
  final String id;

  @override
  final String name;

  @override
  String get subTitle => '';

  @override
  List<String> get tags => const [];

  @override
  double? comicSize;

  @override
  DownloadType get type => DownloadType.other;

  final List<String> epList;
  final List<int> downloadedList;

  @override
  List<String> get eps => epList;

  @override
  List<int> get downloadedEps => downloadedList;

  @override
  Map<String, dynamic> toJson() => const <String, dynamic>{};
}

History _history(
  String target,
  String title,
  String author,
  String tag,
) {
  return History(
    HistoryType.jmComic,
    DateTime(2026, 1, 1),
    title,
    author,
    '',
    1,
    1,
    target,
    null,
    null,
    [tag],
  );
}

FavoriteItem _favorite(
  String target,
  String name,
  String time, {
  String author = '',
  List<String> tags = const [],
}) {
  final item = FavoriteItem(
    target: target,
    name: name,
    coverPath: '',
    author: author,
    type: FavoriteType.jm,
    tags: List<String>.of(tags),
  );
  item.time = time;
  return item;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('历史搜索空关键词保持顺序，多词模糊匹配语义不变', () {
    final comics = [
      _history('a', '夏日海滩物语', '山田太郎', '纯爱'),
      _history('b', '异世界冒险', 'Kurokawa', 'fantasy'),
    ];
    final index = HistorySearchIndex();

    final all = queryHistoryMatches(comics, index, '   ');
    expect(all.map((e) => e.target).toList(), ['a', 'b']);
    expect(identical(all, comics), isFalse);

    final matched = queryHistoryMatches(comics, index, '海滩 山田');
    expect(matched.map((e) => e.target).toList(), ['a']);
    expect(queryHistoryMatches(comics, index, '不存在'), isEmpty);
  });

  test('历史搜索只在关键词或数据变化后重算，避免每次 build 全量扫描', () {
    final source = File('lib/pages/history_page.dart').readAsStringSync();
    expect(source, contains('if (!_searchDirty)'));
    expect(source, contains('_searchDirty = false;'));
    expect(source, contains('_searchDirty = true;'));
    expect(source, contains('if (isLocal)'));
  });

  test('本地收藏无筛选默认排序零拷贝，标签过滤与标题排序语义不变', () {
    final items = [
      _favorite(
        '1',
        'Beta',
        '2026-01-02 00:00:00',
        tags: ['female:Swimsuit', '纯爱'],
      ),
      _favorite(
        '2',
        'Alpha',
        '2026-01-03 00:00:00',
        tags: ['female:Swimsuit', '标签:治愈'],
      ),
      _favorite('3', 'Gamma', '2026-01-01 00:00:00', tags: ['动作']),
    ];

    final same = filterLocalFavoriteComics(
      items,
      readFilterSelect: readFilterList[0],
      selectedTagFilters: const {},
      sortMode: 'default',
      folder: '测试',
    );
    expect(identical(same, items), isTrue);

    final tagged = filterLocalFavoriteComics(
      items,
      readFilterSelect: readFilterList[0],
      selectedTagFilters: const {'swimsuit', '治愈'},
      sortMode: 'default',
      folder: '测试',
    );
    expect(tagged.map((e) => e.target).toList(), ['2']);

    final byTitle = filterLocalFavoriteComics(
      items,
      readFilterSelect: readFilterList[0],
      selectedTagFilters: const {},
      sortMode: 'title_asc',
      folder: '测试',
    );
    expect(byTitle.map((e) => e.target).toList(), ['2', '1', '3']);
    expect(items.map((e) => e.target).toList(), ['1', '2', '3']);

    final byAdded = filterLocalFavoriteComics(
      items,
      readFilterSelect: readFilterList[0],
      selectedTagFilters: const {},
      sortMode: 'added_desc',
      folder: '测试',
    );
    expect(byAdded.map((e) => e.target).toList(), ['2', '1', '3']);
  });

  test('本地收藏筛选排序按键预计算，不再在比较器中逐行线性扫描', () {
    final source =
        File('lib/pages/favorites/local_favorites_page.dart').readAsStringSync();
    expect(source, contains('filterLocalFavoriteComics('));
    expect(source, contains('final tokens = keyword.split(" ");'));
    expect(source, contains('final updateTimes = <FavoriteItem, int>{'));
    expect(source, contains('final readTimes = <FavoriteItem, int>{'));
  });

  test('主收藏列表复用同步查找与选中集合，避免滚动时逐行扫描', () {
    final source =
        File('lib/pages/favorites/main_favorites_page.dart').readAsStringSync();
    expect(source, contains('final hasFolderSync = folderSync() != null;'));
    expect(source, contains('return hasFolderSync;'));
    expect(
      source,
      contains('final selectedComics = widget.selectedComics.toSet();'),
    );
    expect(source, contains('if (selectedComics.contains(comic))'));
  });

  test('网络多文件夹收藏加载防重入，重复 build 不重复请求', () {
    final source = File(
      'lib/pages/favorites/network_favorites_page.dart',
    ).readAsStringSync();
    expect(source, contains('if (_loadInProgress) return;'));
    expect(source, contains('_loadInProgress = false;'));
  });

  testWidgets('下载详情章节用集合判断已下载章节，显示结果不变', (tester) async {
    final episodes = List<String>.generate(90, (i) => '第${i + 1}话');
    final downloaded = [for (var i = 0; i < episodes.length; i += 3) i];
    final item = _FakeDownloadedItem(
      id: 'perf-downloaded',
      name: '性能测试漫画',
      epList: episodes,
      downloadedList: downloaded,
    );
    final logic = DownloadPageLogic();
    addTearDown(logic.dispose);
    await tester.binding.setSurfaceSize(const Size(1200, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DownloadedComicInfoView(item, logic)),
      ),
    );
    await tester.pump();

    expect(find.text('第1话'), findsOneWidget);
    expect(find.byIcon(Icons.download_done), findsWidgets);
    final source = File('lib/pages/download_page.dart').readAsStringSync();
    expect(source, contains('final downloadedEpSet = downloadedEps.toSet();'));
    expect(RegExp(r'downloadedEps\.contains').hasMatch(source), isFalse);
  });
}
