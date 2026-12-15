import 'dart:async';

import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/res.dart';

Future<Res<List<T>>> loadSearchSource<T>(
  Future<Res<List<T>>> Function() load, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  try {
    return await load().timeout(timeout);
  } on TimeoutException catch (e) {
    return Res<List<T>>.error(
      formatFriendlyNetworkError(
        e.toString(),
        sourceName: '搜索',
      ),
    );
  } catch (e) {
    return Res<List<T>>.error(
      formatFriendlyNetworkError(
        e,
        sourceName: '搜索',
      ),
    );
  }
}

Iterable<(String, T)> interleaveSearchResults<T>(
  Map<String, List<T>> pages,
  String Function(T) id,
) sync* {
  final seen = <(String, String)>{};
  for (var index = 0; ; index++) {
    var found = false;
    for (final entry in pages.entries) {
      if (index >= entry.value.length) continue;
      found = true;
      final item = entry.value[index];
      if (seen.add((entry.key, id(item)))) yield (entry.key, item);
    }
    if (!found) return;
  }
}
