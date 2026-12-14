import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/search_sources.dart';
import 'package:pica_comic/network/res.dart';

void main() {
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
