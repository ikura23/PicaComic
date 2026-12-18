import 'dart:async';

import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/components/components.dart';

class FavoriteDownloading extends DownloadingItem {
  FavoriteDownloading(
    this.comic,
    super.whenFinish,
    super.onError,
    super.updateInfo,
    super.id, {
    super.type = DownloadType.favorite,
  });

  FavoriteItem comic;

  DownloadingItem? downloadLogic;

  int _generation = 0;
  bool _resolving = false;

  bool _active(int generation) =>
      generation == _generation &&
      identical(DownloadManager().downloading.firstOrNull, this);

  @override
  void start() async {
    if (_resolving) return;
    _resolving = true;
    final generation = ++_generation;
    try {
      final next = await _createDownloadLogic();
      if (!_active(generation)) return;
      final queue = DownloadManager().downloading;
      downloadLogic = next;
      queue.removeFirst();
      queue.addFirst(next);
      next.start();
    } catch (e, s) {
      if (!_active(generation)) return;
      Log.error("Download", "$e$s");
      showToast(message: '无法读取漫画详情，请检查漫画源后重试');
      onError?.call();
    } finally {
      if (generation == _generation) _resolving = false;
    }
  }

  @override
  void pause() {
    // This placeholder owns no image tasks. Just invalidate the pending lookup.
    _generation++;
    _resolving = false;
  }

  // The placeholder owns no download directory. Once resolved, the real
  // download replaces it and handles its own stop / cleanup.
  @override
  void stop() => pause();

  Future<DownloadingItem> _createDownloadLogic() async {
    final source = comic.type.comicSource;
    if (source.isBuiltIn) throw "Comic Source Not Found: ${source.key}";
    if (source.loadComicInfo == null || source.loadComicPages == null) {
      throw "Comic source ${source.name} does not support downloading";
    }
    final res = await source.loadComicInfo!(comic.target);
    if (res.error) throw res.errorMessageWithoutNull;
    final eps = List.generate(res.data.chapters?.length ?? 0, (i) => i);
    return CustomDownloadingItem(
      res.data,
      eps,
      onFinish,
      onError,
      updateInfo,
      DownloadManager().generateId(source.key, res.data.comicId),
    );
  }

  @override
  String get cover => comic.coverPath;

  @override
  Future<Map<int, List<String>>> getLinks() => downloadLogic!.getLinks();

  @override
  String get title => comic.name;

  @override
  Map<String, dynamic> toMap() {
    return {"comic": comic.toJson(), ...toBaseMap()};
  }

  FavoriteDownloading.fromMap(
    Map<String, dynamic> json,
    DownloadProgressCallback whenFinish,
    DownloadProgressCallback whenError,
    DownloadProgressCallbackAsync updateInfo,
    String id,
  ) : comic = FavoriteItem.fromJson(json["comic"]),
      super.fromMap(json, whenFinish, whenError, updateInfo);

  @override
  FutureOr<DownloadedItem> toDownloadedItem() =>
      downloadLogic!.toDownloadedItem();

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async {
    return downloadLogic!.downloadImage(link);
  }
}
