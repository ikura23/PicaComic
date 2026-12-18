import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/follow_updates.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

class _TestReadingData extends PicacgReadingData {
  _TestReadingData(this.load) : super('test', 'test', ['1']);
  final Future<Res<List<String>>> Function() load;
  @override
  bool get downloaded => false;
  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) => load();
}

class _TestController extends StateController {
  int disposals = 0;
  @override
  void dispose() {
    disposals++;
    super.dispose();
  }
}

void main() {
  test('显示的版本号与安装包一致', () {
    final manifest = File('pubspec.yaml').readAsStringSync();
    expect(
      RegExp(
        r'^version:\s*([^+\s]+)',
        multiLine: true,
      ).firstMatch(manifest)?.group(1),
      appVersion,
    );
  });

  group('漫画列表', () {
    late ComicsPageLogic<String> logic;
    setUp(() => logic = ComicsPageLogic<String>());
    tearDown(() => logic.dispose());

    test('下一页失败后不跳页、不自动反复请求，重试追加到只读返回值', () async {
      final seen = <int>[];
      Future<Res<List<String>>> load(int page) async {
        seen.add(page);
        if (seen.length == 2) return const Res.error('断网');
        return Res(List.unmodifiable(['p$page']), subData: 2);
      }

      await logic.get(load);
      await logic.loadNextPage(load);
      expect(logic.current, 1);
      expect(logic.nextPageFailed, isTrue);
      await logic.loadNextPage(load);
      expect(seen, [1, 2]);
      await logic.retryNextPage(load);
      await logic.loadNextPage(load);
      expect(seen, [1, 2, 2]);
      expect(logic.comics, ['p1', 'p2']);
      expect(logic.current, 2);
      expect(logic.nextPageFailed, isFalse);
    });

    test('同一页只加载一次，刷新优先于迟到的旧请求', () async {
      final old = Completer<Res<List<String>>>();
      var calls = 0;
      Future<Res<List<String>>> first(int page) {
        calls++;
        return old.future;
      }

      final pending = logic.get(first);
      await logic.get(first);
      expect(calls, 1);
      logic.refresh();
      await logic.get((_) async => const Res(['new'], subData: 4));
      old.complete(const Res(['old'], subData: 1));
      await pending;
      expect(logic.comics, ['new']);
      expect(logic.maxPage, 4);
      expect(logic.loadingData, isFalse);
    });

    test('刷新过程中丢弃旧下一页和旧总页数', () async {
      final old = Completer<Res<List<String>>>();
      await logic.get((_) async => const Res(['a'], subData: 3));
      final pending = logic.loadNextPage((_) => old.future);
      logic.refresh();
      expect(logic.maxPage, isNull);
      expect(logic.dividedComics, isNull);
      await logic.get((_) async => const Res(['b']));
      old.complete(const Res.error('late'));
      await pending;
      expect(logic.current, 1);
      expect(logic.comics, ['b']);
      expect(logic.nextPageFailed, isFalse);
    });

    test('分页模式在出错页原地重试，保留前面的页', () async {
      await logic.get((_) async => const Res(['p1'], subData: 4));
      logic.current = 3;
      await logic.get((_) => throw TimeoutException('timeout'));
      expect(logic.message, isNotEmpty);
      expect(logic.loadingData, isFalse);
      logic.retryPage();
      expect(logic.message, isNull);
      expect(logic.loading, isTrue);
      await logic.get((page) async => Res(['p$page']));
      expect(logic.dividedComics, {
        1: ['p1'],
        3: ['p3'],
      });
    });

    test('已知还有下一页时，首页为空仍能继续翻页', () async {
      await logic.get((_) async => const Res([], subData: 2));
      await logic.loadNextPage((_) async => const Res(['p2']));
      expect(logic.comics, ['p2']);
    });
  });

  test('退出列表后不接收旧数据', () async {
    final logic = ComicsPageLogic<String>();
    final response = Completer<Res<List<String>>>();
    final task = logic.get((_) => response.future);
    logic.dispose();
    response.complete(const Res(['late']));
    await task;
    expect(logic.comics, isNull);
  });

  testWidgets('子组件退出只取消自己的订阅，相同标签的其他页面不受影响', (tester) async {
    final owner = _TestController();
    Widget app(bool child) => StateBuilder<_TestController>(
      tag: 'same',
      init: owner,
      builder: (_) => child
          ? StateBuilder<_TestController>(
              tag: 'same',
              builder: (_) => const SizedBox(),
            )
          : const SizedBox(),
    );
    await tester.pumpWidget(app(true));
    expect(owner.stateUpdaters, hasLength(2));
    await tester.pumpWidget(app(false));
    expect(owner.stateUpdaters, hasLength(1));
    expect(StateController.find<_TestController>(tag: 'same'), same(owner));
    final other = StateController.put(_TestController(), tag: 'same');
    addTearDown(other.dispose);
    await tester.pumpWidget(const SizedBox());
    expect(owner.disposals, 1);
    expect(owner.stateUpdaters, isEmpty);
    expect(StateController.find<_TestController>(tag: 'same'), same(other));
  });

  test('下载页重复构建只读取一次，连续刷新合并为一次补读', () async {
    final logic = DownloadPageLogic();
    addTearDown(logic.dispose);
    var calls = 0;
    final first = Completer<void>();
    Future<void> read() async {
      calls++;
      if (calls == 1) await first.future;
    }

    final task = logic.loadLibrary(read);
    await logic.loadLibrary(read);
    expect(calls, 1);
    logic.refresh();
    logic.refresh();
    expect(logic.loading, isTrue);
    first.complete();
    await task;
    expect(calls, 2);
    expect(logic.loading, isFalse);
    expect(logic.loadFailed, isFalse);
  });

  test('读取书库失败后可以重试', () async {
    final logic = DownloadPageLogic();
    addTearDown(logic.dispose);
    await logic.loadLibrary(() => throw StateError('test'));
    expect(logic.loadFailed, isTrue);
    expect(logic.loading, isFalse);
    logic.refresh();
    await logic.loadLibrary(() async {});
    expect(logic.loadFailed, isFalse);
    expect(logic.loading, isFalse);
  });

  test('章节没有图片时提供重试提示', () async {
    final data = _TestReadingData(() async => const Res([]));
    expect((await data.loadEp(1)).errorMessage, contains('没有图片'));
  });

  test('读取章节发生文件错误后可以再次加载', () async {
    var calls = 0;
    final data = _TestReadingData(() async {
      if (++calls == 1) throw const FileSystemException('missing');
      return const Res(['image']);
    });
    expect((await data.loadEp(1)).errorMessage, contains('本地文件'));
    expect((await data.loadEp(1)).data, ['image']);
  });

  test('搜索支持首词、末词和中文译名，空输入不扫描标签', () {
    expect(matchesTag('blu', 'blue sky', '蓝天'), isTrue);
    expect(matchesTag('sk', 'blue sky', '蓝天'), isTrue);
    expect(matchesTag('天', 'blue sky', '蓝天'), isTrue);
    expect(matchesTag('ue', 'blue sky', '蓝天'), isFalse);
    expect(matchesTag('', 'blue sky', '蓝天'), isFalse);
  });

  test('空收藏夹进度为已完成，有内容时按总数计算', () {
    expect(UpdateProgress(0, 0, 0, 0).fraction, 1);
    expect(UpdateProgress(4, 3, 1, 0).fraction, .75);
  });

  test('追更找不到源时直接说明原因，无需等待多轮重试', () async {
    final comic = FavoriteItemWithUpdateInfo(
      FavoriteItem(
        target: 'a',
        name: '示例',
        coverPath: '',
        author: '',
        type: const FavoriteType(912345678),
        tags: const [],
      ),
      null,
      false,
      null,
    );
    final result = await updateComic(comic, '示例');
    expect(result.updated, isFalse);
    expect(result.errorMessage, '未添加对应漫画源');
  }, timeout: const Timeout(Duration(seconds: 2)));

  test('替换底层页面不会改变当前页面，移除时删掉指定页面', () {
    final observer = NaviObserver();
    final base = MaterialPageRoute<void>(builder: (_) => const SizedBox());
    final top = MaterialPageRoute<void>(builder: (_) => const SizedBox());
    final next = MaterialPageRoute<void>(builder: (_) => const SizedBox());
    observer.didPush(base, null);
    observer.didPush(top, base);
    observer.didReplace(oldRoute: base, newRoute: next);
    expect(observer.routes.toList(), [next, top]);
    observer.didRemove(next, null);
    expect(observer.routes.single, same(top));
    observer.didPop(top, null);
    expect(observer.routes, isEmpty);
  });
}
