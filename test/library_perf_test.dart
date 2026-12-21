// 26121709 第二批：历史、收藏与下载书库列表热点离线回归。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_search_index.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/favorites/favorites_page.dart';
import 'package:pica_comic/pages/history_page.dart';

import 'support/slim_fixtures_download.dart';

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

  test('历史搜索覆盖标题/作者/标签多词与容错匹配，空关键词命中全部', () {
    final doc = HistorySearchDoc(
      title: '夏日海滩物语',
      author: '山田太郎',
      tags: ['female:Swimsuit', '纯爱'],
    );
    expect(doc.matchesQuery(''), isTrue);
    expect(doc.matchesQuery('   '), isTrue);
    expect(doc.matchesQuery('海滩 山田'), isTrue);
    expect(doc.matchesQuery('swimsuit'), isTrue);
    expect(doc.matchesQuery('纯爱'), isTrue);
    expect(doc.matchesQuery('海滩物'), isTrue);
    expect(doc.matchesQuery('swimsuitx'), isTrue);
    expect(doc.matchesQuery('不存在'), isFalse);
    expect(doc.matchesQuery('海滩 不存在'), isFalse);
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

  test('本地收藏阅读状态筛选与更新时间排序语义不变', () {
    final items = [
      _favorite('1', 'Beta', '2026-01-02 00:00:00', tags: ['female:Swimsuit']),
      _favorite('2', 'Alpha', '2026-01-03 00:00:00', tags: ['标签:治愈']),
      _favorite('3', 'Gamma', '2026-01-01 00:00:00'),
    ];

    final unread = filterLocalFavoriteComics(
      items,
      readFilterSelect: '未完成',
      selectedTagFilters: const {},
      sortMode: 'default',
      folder: '测试',
    );
    expect(unread.map((e) => e.target).toList(), ['1', '2', '3']);

    final finished = filterLocalFavoriteComics(
      items,
      readFilterSelect: '已完成',
      selectedTagFilters: const {},
      sortMode: 'default',
      folder: '测试',
    );
    expect(finished, isEmpty);

    final updated = filterLocalFavoriteComics(
      items,
      readFilterSelect: readFilterList[0],
      selectedTagFilters: const {},
      sortMode: 'updated_desc',
      folder: '测试',
    );
    expect(updated.map((e) => e.target).toList(), ['2', '1', '3']);
  });

  test('收藏条目序列化保持旧备份字段兼容', () {
    final item = FavoriteItem(
      target: 'target-1',
      name: '标题',
      coverPath: 'cover.jpg',
      author: '作者',
      type: FavoriteType.jm,
      tags: ['female:Swimsuit', '纯爱'],
    );
    item.time = '2026-01-02 03:04:05';

    final restored = FavoriteItem.fromJson(item.toJson());
    expect(restored.target, 'target-1');
    expect(restored.name, '标题');
    expect(restored.author, '作者');
    expect(restored.coverPath, 'cover.jpg');
    expect(restored.type, FavoriteType.jm);
    expect(restored.tags, ['female:Swimsuit', '纯爱']);
    expect(restored.time, '2026-01-02 03:04:05');
    expect(item.toJson().keys, containsAll([
      'name',
      'author',
      'type',
      'tags',
      'target',
      'coverPath',
      'time',
    ]));
  });

  test('收藏夹名称校验拒绝空名、引号与超长名称', () {
    expect(validateFolderName(''), isNotNull);
    expect(validateFolderName('含"引号'), isNotNull);
    expect(validateFolderName(List.filled(51, '长').join()), isNotNull);
    expect(validateFolderName('长度正好'.padRight(50, '字')), isNull);
  });

  testWidgets('网络多文件夹收藏在漫画源缺失时显示错误且不重复请求', (tester) async {
    var loadFolderCalls = 0;
    final data = FavoriteData(
      key: 'missing_fav_source',
      title: '网络收藏',
      multiFolder: true,
      loadComic: (page, [folder]) async =>
          const Res<List<BaseComic>>.error('漫画源不支持网络收藏'),
      loadFolders: ([String? comicId]) async {
        loadFolderCalls++;
        return const Res<Map<String, String>>.error('漫画源不支持网络收藏');
      },
    );
    await tester.pumpWidget(
      MaterialApp(home: NetworkFavoritePage(data)),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('请先添加对应漫画源'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(loadFolderCalls, 0);
  });

  testWidgets('下载详情章节用集合判断已下载章节，显示结果不变', (tester) async {
    final episodes = List<String>.generate(90, (i) => '第${i + 1}话');
    final downloaded = [for (var i = 0; i < episodes.length; i += 3) i];
    final item = FakeDownloadedItem(
      id: 'perf-downloaded',
      name: '性能测试漫画',
      eps: episodes,
      downloadedEps: downloaded,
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
    expect(
      find.descendant(
        of: find.ancestor(of: find.text('第1话'), matching: find.byType(InkWell)),
        matching: find.byIcon(Icons.download_done),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.ancestor(of: find.text('第2话'), matching: find.byType(InkWell)),
        matching: find.byIcon(Icons.download_done),
      ),
      findsNothing,
    );
  });
}
