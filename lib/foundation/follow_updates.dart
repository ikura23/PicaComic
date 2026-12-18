import 'dart:async';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';

class ComicUpdateResult {
  final bool updated;
  final String? errorMessage;

  ComicUpdateResult(this.updated, this.errorMessage);
}

Future<ComicUpdateResult> updateComic(
  FavoriteItemWithUpdateInfo c,
  String folder,
) async {
  final source = c.type.comicSourceOrNull;
  if (source == null) {
    return ComicUpdateResult(false, '未添加对应漫画源');
  }
  final load = source.loadComicInfo;
  if (load == null) {
    return ComicUpdateResult(false, '该漫画源不支持检查更新');
  }
  int retries = 3;
  while (true) {
    try {
      final res = await load(c.target).timeout(const Duration(seconds: 30));
      if (res.error) {
        return ComicUpdateResult(
          false,
          formatFriendlyNetworkError(res.errorMessage, sourceName: source.name),
        );
      }
      final newInfo = res.data;

      var newTags = <String>[];
      for (var entry in newInfo.tags.entries) {
        const shouldIgnore = ['author', 'artist', 'time'];
        var namespace = entry.key;
        if (shouldIgnore.contains(namespace.toLowerCase())) {
          continue;
        }
        for (var tag in entry.value) {
          newTags.add("$namespace:$tag");
        }
      }

      var item = FavoriteItem(
        target: c.target,
        name: newInfo.title,
        coverPath: newInfo.cover,
        author:
            newInfo.subTitle ?? newInfo.tags['author']?.firstOrNull ?? c.author,
        type: c.type,
        tags: newTags,
      );

      LocalFavoritesManager().updateInfo(folder, item, false);

      var updated = false;
      var updateTime = newInfo.findUpdateTime();
      if (updateTime != null && updateTime != c.updateTime) {
        LocalFavoritesManager().updateUpdateTime(
          folder,
          c.target,
          c.type,
          updateTime,
        );
        updated = true;
      } else {
        LocalFavoritesManager().updateCheckTime(folder, c.target, c.type);
      }
      return ComicUpdateResult(updated, null);
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Check Updates", "$e\n$s");
      if (--retries == 0) {
        return ComicUpdateResult(
          false,
          formatFriendlyNetworkError(e, sourceName: source.name),
        );
      }
      await Future.delayed(const Duration(seconds: 2));
    }
  }
}

class UpdateProgress {
  final int total;
  final int current;
  final int errors;
  final int updated;
  final FavoriteItemWithUpdateInfo? comic;
  final String? errorMessage;

  UpdateProgress(
    this.total,
    this.current,
    this.errors,
    this.updated, [
    this.comic,
    this.errorMessage,
  ]);
  double get fraction => total == 0 ? 1 : current / total;
}

Stream<UpdateProgress> updateFolder(
  String folder,
  bool ignoreCheckTime,
) async* {
  final comics = LocalFavoritesManager().getComicsWithUpdatesInfo(folder);
  final now = DateTime.now();
  final pending = comics.where((comic) {
    final checked = comic.lastCheckTime;
    return ignoreCheckTime ||
        checked == null ||
        now.difference(checked).inDays >= 1;
  }).toList();
  final total = comics.length;
  var current = total - pending.length;
  var errors = 0;
  var updated = 0;
  yield UpdateProgress(total, current, errors, updated);

  // Keep the original request spacing, but never sleep after the last batch.
  const batchSize = 5;
  try {
    for (int start = 0; start < pending.length; start += batchSize) {
      final timer = Stopwatch()..start();
      final batch = pending.getRange(
        start,
        (start + batchSize).clamp(0, pending.length),
      );
      final results = Stream.fromFutures(
        batch.map((comic) async => (comic, await updateComic(comic, folder))),
      );
      await for (final (comic, result) in results) {
        current++;
        if (result.updated) updated++;
        if (result.errorMessage != null) errors++;
        yield UpdateProgress(
          total,
          current,
          errors,
          updated,
          comic,
          result.errorMessage,
        );
      }
      final end = start + batchSize;
      if (end < pending.length) {
        final interval = Duration(seconds: (end % 100 + 1).clamp(1, 10));
        final wait = interval - timer.elapsed;
        if (!wait.isNegative) await Future<void>.delayed(wait);
      }
    }
  } finally {
    if (updated > 0) LocalFavoritesManager().updateUI();
  }
}
