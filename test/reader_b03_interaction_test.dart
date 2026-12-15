import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/foundation/reader_prefetch.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

/// 构造一份最小可用历史记录，供序列化往返与兼容性用例复用。
History _newHistory() => History(
      HistoryType.picacg,
      DateTime.fromMillisecondsSinceEpoch(1700000000000),
      '测试漫画',
      '测试副标题',
      'https://example.com/cover.jpg',
      2,
      7,
      'picacg:12345',
      {1, 3},
      40,
      ['纯爱', '全彩'],
      0.35,
    );

void main() {
  group('阅读器内存预算（静态解码宽度与超长图分段）', () {
    test('普通页、超宽跨页与超高条漫的安全限宽', () {
      // 普通页：360 * 3.0 * 1.25 = 1350，落在钳制区间内
      expect(computeStaticDecodeWidth(logicalWidth: 360, devicePixelRatio: 3.0), 1350);
      // 超宽跨页：1200 * 2.0 * 1.25 = 3000，被上限 2400 钳制
      expect(
        computeStaticDecodeWidth(logicalWidth: 1200, devicePixelRatio: 2.0),
        kStaticDecodeWidthMax,
      );
      // 4000px+ 超高条漫（1200×12000）按宽度计算仍受上限保护
      expect(
        computeStaticDecodeWidth(logicalWidth: 1200, devicePixelRatio: 2.5),
        kStaticDecodeWidthMax,
      );
      // 极小宽度被下限 720 兜底；非法/非有限参数回落保守默认值
      expect(
        computeStaticDecodeWidth(logicalWidth: 100, devicePixelRatio: 1.0),
        kStaticDecodeWidthMin,
      );
      expect(
        computeStaticDecodeWidth(logicalWidth: -1, devicePixelRatio: 0),
        kStaticDecodeWidthMin,
      );
      expect(
        computeStaticDecodeWidth(logicalWidth: double.nan, devicePixelRatio: double.infinity),
        kStaticDecodeWidthMin,
      );
      // 放大倍率生效：500 * 2.0 * 1.5 * 1.25 = 1875
      expect(
        computeStaticDecodeWidth(logicalWidth: 500, devicePixelRatio: 2.0, scale: 1.5),
        1875,
      );
    });

    test('长条漫分段计算与分段区间', () {
      // 1200×12000：高度超阈值且高宽比 10 >= 2.5，按 3072 切 4 段
      final plan = computeLongImageStripPlan(width: 1200, height: 12000);
      expect(plan.isLongImage, isTrue);
      expect(plan.segmentHeight, kLongImageDefaultSegmentHeight);
      expect(plan.segmentCount, 4);
      final segments = plan.segments;
      expect(segments.length, 4);
      expect(segments.first, (top: 0, bottom: 3072));
      expect(segments.last, (top: 9216, bottom: 12000));
      // 相邻分段首尾相接，不丢像素
      for (var i = 1; i < segments.length; i++) {
        expect(segments[i].top, segments[i - 1].bottom);
      }

      // 普通页不触发分段
      final normal = computeLongImageStripPlan(width: 1000, height: 1500);
      expect(normal.isLongImage, isFalse);
      expect(normal.segmentCount, 1);
      expect(normal.segmentHeight, 1500);
      expect(normal.segments.single, (top: 0, bottom: 1500));

      // 高宽比不足或高度未超阈值均不视为条漫
      expect(computeLongImageStripPlan(width: 3000, height: 5000).isLongImage, isFalse);
      expect(computeLongImageStripPlan(width: 400, height: 4000).isLongImage, isFalse);

      // 自定义分段高度与非法入参兜底
      final custom = computeLongImageStripPlan(
        width: 800,
        height: 4100,
        maxSegmentHeight: 2000,
      );
      expect(custom.segmentCount, 3);
      expect(custom.segments.last, (top: 4000, bottom: 4100));
      final fallback = computeLongImageStripPlan(width: 0, height: 0, maxSegmentHeight: 0);
      expect(fallback.width, 1);
      expect(fallback.height, 1);
      expect(fallback.isLongImage, isFalse);
    });

    test('内存压力总线递增并让预取降为 0，恢复后正常', () {
      final bus = ReaderMemoryPressureBus.instance;
      final start = bus.pressureTick.value;
      bus.notifyMemoryPressure();
      bus.notifyMemoryPressure();
      expect(bus.pressureTick.value, start + 2);

      int prefetch({bool pressure = false}) => readerPrefetchCount(
            configured: 6,
            ios: false,
            busy: false,
            usedBytes: 0,
            maximumBytes: 100,
            pending: 0,
            memoryPressure: pressure,
          );
      // 压力期间预取降为 0，恢复后按配置正常预取
      expect(prefetch(pressure: true), 0);
      expect(prefetch(), 6);
    });
  });

  group('历史记录 scrollOffset 读写与旧数据兼容', () {
    test('scrollOffset 经 toMap/fromMap 往返保持一致', () {
      final map = _newHistory().toMap();
      expect(map['scroll_offset'], 0.35);
      expect(map['tags'], ['纯爱', '全彩']);
      expect(map['max_page'], 40);

      final restored = History.fromMap(map);
      expect(restored.scrollOffset, 0.35);
      expect(restored.tags, ['纯爱', '全彩']);
      expect(restored.maxPage, 40);
      expect(restored.readEpisode, {1, 3});
      expect(restored.title, '测试漫画');
      expect(restored.ep, 2);
      expect(restored.page, 7);
      expect(restored.target, 'picacg:12345');
      expect(restored.type, HistoryType.picacg);
    });

    test('旧记录缺少 scroll_offset/tags/max_page 时回落安全默认值', () {
      final legacy = <String, dynamic>{
        'type': 0,
        'time': 1700000000000,
        'title': '旧记录',
        'subtitle': '',
        'cover': '',
        'ep': 1,
        'page': 3,
        'target': 'picacg:legacy',
        'readEpisode': <dynamic>[1, 2],
      };
      final restored = History.fromMap(legacy);
      expect(restored.scrollOffset, 0.0);
      expect(restored.tags, isEmpty);
      expect(restored.maxPage, isNull);
      expect(restored.readEpisode, {1, 2});

      // 非法或越界的 scroll_offset 被钳制/回落
      double offsetOf(Object? raw) =>
          History.fromMap({...legacy, 'scroll_offset': raw}).scrollOffset;
      expect(offsetOf(5.0), 1.0);
      expect(offsetOf(-50), -10.0);
      expect(offsetOf('0.5'), 0.5);
      expect(offsetOf('  abc '), 0.0);
      expect(offsetOf(null), 0.0);
      expect(offsetOf(double.nan), 0.0);

      // 旧版 tags 兼容 JSON 字符串与逗号分隔字符串
      expect(History.fromMap({...legacy, 'tags': '["纯爱","全彩"]'}).tags, ['纯爱', '全彩']);
      expect(History.fromMap({...legacy, 'tags': '纯爱, 全彩 ,'}).tags, ['纯爱', '全彩']);
    });
  });

  group('阅读器纯静态辅助逻辑', () {
    test('双页模式屏数与页码/下标换算', () {
      expect(ComicReadingPageLogic.twoPageScreenCount(0, false), 1);
      expect(ComicReadingPageLogic.twoPageScreenCount(-3, true), 1);
      expect(ComicReadingPageLogic.twoPageScreenCount(1, false), 1);
      expect(ComicReadingPageLogic.twoPageScreenCount(5, false), 3);
      expect(ComicReadingPageLogic.twoPageScreenCount(6, false), 3);
      // 首页单图时：第 1 页独占一屏，其余两两成屏
      expect(ComicReadingPageLogic.twoPageScreenCount(5, true), 3);
      expect(ComicReadingPageLogic.twoPageScreenCount(6, true), 4);

      // 列表项下标恒在 [1, 屏数] 内（含前导/尾随空白页）
      expect(ComicReadingPageLogic.twoPageViewIndexFor(1, 5, false), 1);
      expect(ComicReadingPageLogic.twoPageViewIndexFor(2, 5, false), 1);
      expect(ComicReadingPageLogic.twoPageViewIndexFor(3, 5, false), 2);
      expect(ComicReadingPageLogic.twoPageViewIndexFor(5, 5, false), 3);
      expect(ComicReadingPageLogic.twoPageViewIndexFor(99, 5, false), 3);
      expect(ComicReadingPageLogic.twoPageViewIndexFor(0, 0, false), 1);
      expect(ComicReadingPageLogic.twoPageViewIndexFor(4, 5, true), 2);

      // 下标反推该屏首张 1 基页码
      expect(ComicReadingPageLogic.twoPageFirstPageFor(0, false), 1);
      expect(ComicReadingPageLogic.twoPageFirstPageFor(1, false), 1);
      expect(ComicReadingPageLogic.twoPageFirstPageFor(3, false), 5);
      expect(ComicReadingPageLogic.twoPageFirstPageFor(1, true), 1);
      expect(ComicReadingPageLogic.twoPageFirstPageFor(2, true), 2);
    });

    test('TapController.reset 清理触点计数与静态状态', () {
      TapController.debugMarkPointerDown(1);
      TapController.debugMarkPointerDown(2);
      expect(TapController.fingers, 2);
      TapController.debugMarkPointerUp(1);
      expect(TapController.fingers, 1);

      TapController.ignoreNextTap = true;
      TapController.onTapUpReplacement = (_) {};
      TapController.reset();

      expect(TapController.fingers, 0);
      expect(TapController.ignoreNextTap, isFalse);
      expect(TapController.onTapUpReplacement, isNull);
      // reset 可重复调用，幂等且不抛异常
      TapController.reset();
      expect(TapController.fingers, 0);
    });
  });
}
