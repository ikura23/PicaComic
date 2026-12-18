import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/search_sources.dart';
import 'package:pica_comic/network/res.dart';

void main() {
  test('单源同步抛错与超时互不影响，后续慢结果不会污染已完成结果', () async {
    final late = Completer<Res<List<String>>>();
    final results = await Future.wait([
      loadSearchSource<String>(() => throw StateError('sync-fail')),
      loadSearchSource<String>(() => Future.error(StateError('async-fail'))),
      loadSearchSource<String>(() => late.future, timeout: Duration.zero),
      loadSearchSource<String>(() async => const Res(['ok'])),
    ]);
    expect(results.map((e) => e.error), [true, true, true, false]);
    expect(results.last.data, ['ok']);
    late.complete(const Res(['late']));
    await Future<void>.delayed(Duration.zero);
    expect(results[2].error, isTrue);
  });

  test('聚合交错输出按源顺序稳定，空源与重复编号不影响其他源尾页', () {
    final pages = <String, List<String>>{
      'empty': [],
      'a': ['1', '1'],
      'b': ['1'],
    };
    expect(interleaveSearchResults(pages, (id) => id).toList(), [
      ('a', '1'),
      ('b', '1'),
    ]);
    expect(
      interleaveSearchResults(<String, List<String>>{}, (id) => id),
      isEmpty,
    );
  });
}
