import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_search_index.dart';
import 'package:pica_comic/pages/history_page.dart';

History _h(String target, {String title = '合成历史', String subtitle = '合成作者',
    int ep = 0, int page = 0, List<String> tags = const []}) =>
    History(HistoryType.picacg, DateTime.fromMillisecondsSinceEpoch(1700000000000),
        title, subtitle, '', ep, page, target, null, 10, tags);

void main() {
  group('历史记录损坏数据兼容', () {
    test('损坏或越界时间戳回落到 epoch 0，不使整条记录加载失败', () {
      final cases = <Object?>[
        null, 'not-a-time', '9223372036854775808', 1e30, double.nan, double.infinity,
      ];
      for (final raw in cases) {
        final h = History.fromMap({
          'type': 0, 'time': raw, 'title': '损坏时间', 'ep': 2, 'page': 7,
        });
        expect(h.time.millisecondsSinceEpoch, 0, reason: 'raw=$raw');
        expect(h.title, '损坏时间');
        expect(h.ep, 2);
        expect(h.page, 7);
      }
      final valid = History.fromMap({'time': '1700000000123', 'title': 'ok'});
      expect(valid.time.millisecondsSinceEpoch, 1700000000123);
    });

    test('坏章节列表和坏章节字符串只跳过坏项', () {
      final fromList = History.fromMap({
        'title': '坏章节列表', 'readEpisode': [1, '2', 'bad', null, 3.9, true],
      });
      expect(fromList.readEpisode, {1, 2, 3});
      final fromString = History.fromMap({
        'title': '坏章节字符串', 'readEpisode': ' 4, bad, ,5 ,6 ',
      });
      expect(fromString.readEpisode, {4, 5, 6});
      expect(History.fromMap({'title': '无章节'}).readEpisode, isEmpty);
    });

    test('非有限数字章节不应抛异常', () {
      final h = History.fromMap({
        'title': 'NaN 章节', 'readEpisode': [1, double.nan, double.infinity, 2],
      });
      expect(h.readEpisode, containsAll(<int>[1, 2]));
    });
  });

  group('正常阅读进度往返', () {
    test('章节、页码、已读集合、总页数与滚动偏移完整保留', () {
      final raw = <String, dynamic>{
        'type': 0, 'time': 1712345678901, 'title': '正常进度', 'subtitle': '作者',
        'cover': 'cover.jpg', 'ep': 5, 'page': 12, 'target': 'synthetic-normal',
        'readEpisode': [1, 2, 3, 4, 5], 'max_page': 24,
        'tags': ['纯爱', 'full_color'], 'scroll_offset': 0.375,
      };
      final h = History.fromMap(raw);
      expect(h.ep, 5);
      expect(h.page, 12);
      expect(h.readEpisode, {1, 2, 3, 4, 5});
      expect(h.maxPage, 24);
      expect(h.tags, ['纯爱', 'full_color']);
      expect(h.scrollOffset, 0.375);

      final again = History.fromMap(h.toMap());
      expect(again.ep, 5);
      expect(again.page, 12);
      expect(again.readEpisode, {1, 2, 3, 4, 5});
      expect(again.maxPage, 24);
      expect(again.tags, ['纯爱', 'full_color']);
      expect(again.scrollOffset, 0.375);
      expect(again.time.millisecondsSinceEpoch, 1712345678901);
    });

    test('旧备份字符串章节与异常滚动偏移安全归一', () {
      final h = History.fromMap({
        'title': '旧备份', 'ep': '3', 'page': '8', 'readEpisode': '1,2,3',
        'scroll_offset': '99.0', 'tags': '[null," tag1 ","","tag2"]',
      });
      expect(h.ep, 3);
      expect(h.page, 8);
      expect(h.readEpisode, {1, 2, 3});
      expect(h.scrollOffset, 1.0);
      expect(h.tags, ['tag1', 'tag2']);
      expect(History.fromMap({'title': '坏偏移', 'scroll_offset': double.nan}).scrollOffset, 0.0);
    });
  });

  group('分页与删除末页记录', () {
    test('空列表与边界页归一', () {
      expect(historyMaxPage(0), 1);
      expect(historyMaxPage(-3), 1);
      expect(historyMaxPage(1), 1);
      expect(historyMaxPage(20), 1);
      expect(historyMaxPage(21), 2);
      expect(clampHistoryPage(0, 2), 1);
      expect(clampHistoryPage(9, 2), 2);
      expect(paginateHistoryPage(const [], 5), isEmpty);
    });

    test('41 条删掉末页唯一条目后回落到上一页且不为空', () {
      final comics = List.generate(41, (i) => _h('t$i', title: '漫画$i'));
      expect(historyMaxPage(comics.length), 3);
      expect(paginateHistoryPage(comics, 3).map((e) => e.target), ['t40']);

      comics.removeLast();
      final maxPage = historyMaxPage(comics.length);
      final page = clampHistoryPage(3, maxPage);
      final visible = paginateHistoryPage(comics, 3);
      expect(maxPage, 2);
      expect(page, 2);
      expect(visible, hasLength(20));
      expect(visible.first.target, 't20');
      expect(visible.last.target, 't39');
    });

    test('21 条删掉末页唯一记录后回到第一页', () {
      final comics = List.generate(21, (i) => _h('p$i'));
      comics.removeLast();
      final page = clampHistoryPage(2, historyMaxPage(comics.length));
      final visible = paginateHistoryPage(comics, 2);
      expect(page, 1);
      expect(visible, hasLength(20));
      expect(visible.first.target, 'p0');
    });
  });

  group('搜索索引重建与多词搜索', () {
    test('空格多词按 AND 匹配标题/作者/标签', () async {
      final comics = [
        _h('s1', title: '[汉化组] 夏日海滩物语', subtitle: '山田太郎', tags: ['full_color', '纯爱']),
        _h('s2', title: '异世界冒险者公会日志', subtitle: 'Kurokawa', tags: ['fantasy']),
      ];
      final index = HistorySearchIndex();
      await index.buildForHistories(comics);
      expect(index.indexedCount, 2);
      expect(queryHistoryMatches(comics, index, '海滩 山田').map((e) => e.target), ['s1']);
      expect(queryHistoryMatches(comics, index, '纯爱 fullcolor').map((e) => e.target), ['s1']);
      expect(queryHistoryMatches(comics, index, '山田 不存在'), isEmpty);
      expect(queryHistoryMatches(comics, index, '   '), hasLength(2));
    });

    test('重建索引后新词命中、remove 后回退可用', () async {
      final comics = [_h('r1', title: '冬日温泉', subtitle: '新作者', tags: ['治愈'])];
      final index = HistorySearchIndex();
      index.remove('r1');
      await index.buildForHistories(comics);
      expect(index.matches(comics.first, '温泉 治愈'), isTrue);
      expect(queryHistoryMatches(comics, index, '新作者'), hasLength(1));

      index.remove('r1');
      expect(index.indexedCount, 0);
      // 未建立文档时回退轻量文档，仍可搜索且不崩溃。
      expect(queryHistoryMatches(comics, index, '冬日'), hasLength(1));

      await index.buildForHistories(comics);
      comics.first.title = '秋日枫叶';
      comics.first.subtitle = '另一作者';
      comics.first.tags = ['校园'];
      await index.buildForHistories(comics);
      expect(index.matches(comics.first, '枫叶 校园'), isTrue);
      expect(queryHistoryMatches(comics, index, '温泉'), isEmpty);
      index.clear();
      expect(index.indexedCount, 0);
    });
  });
}
