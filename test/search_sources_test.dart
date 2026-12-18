import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/search_sources.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/picacg_network/methods.dart'
    show picacgMediaUrl;

void main() {
  test('一个慢源不会卡住其他源，也不会超过同时查询的数量', () async {
    final held = Completer<void>();
    final last = Completer<void>();
    final calls = <int>[];
    var peak = 0;
    var running = 0;
    final work = forEachSourceLimited(List.generate(10, (i) => i), (id) async {
      running++;
      if (running > peak) peak = running;
      calls.add(id);
      if (id == 0) await held.future;
      await Future<void>.delayed(Duration.zero);
      if (id == 9) last.complete();
      running--;
    }, parallel: 3);
    await last.future.timeout(const Duration(seconds: 2));
    held.complete();
    await work;
    expect(peak, 3);
    expect(calls, List.generate(10, (i) => i));
    expect(running, 0);
  });
  test('图片地址保留路径，缺少必要字段时不生成无效链接', () {
    expect(
      picacgMediaUrl({'fileServer': 'https://cdn.example', 'path': 'p/a.jpg'}),
      'https://cdn.example/static/p/a.jpg',
    );
    for (final item in [
      null,
      {},
      {'path': 'x'},
      {'fileServer': 'a', 'path': 0},
    ]) {
      expect(picacgMediaUrl(item), isEmpty);
    }
  });
  test('跨源同编号保留，源内去重，交错输出不遗漏尾页', () {
    expect(
      interleaveSearchResults({
        'a': ['1', '1', '2'],
        'b': ['1', '3'],
      }, (id) => id),
      [('a', '1'), ('b', '1'), ('b', '3'), ('a', '2')],
    );
  });
  test('失败及超时不影响正常来源', () async {
    final pending = Completer<Res<List<int>>>();
    final entries = await Future.wait([
      loadSearchSource<int>(() => throw StateError('error')),
      loadSearchSource<int>(() => pending.future, timeout: Duration.zero),
      loadSearchSource<int>(() async => const Res([1], subData: 4)),
    ]);
    expect(entries.map((r) => r.error), [true, true, false]);
    expect(entries.last.subData, 4);
    pending.complete(const Res([]));
  });
}
