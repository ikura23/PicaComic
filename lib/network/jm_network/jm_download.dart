import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'headers.dart';
import 'jm_image.dart';
import 'jm_models.dart';
import 'jm_network.dart';

typedef JmChapterLoader = Future<Res<List<String>>> Function(String chapterId);

typedef JmImageStreamLoader = Future<Stream<DownloadProgress>> Function(
  String url,
  String epsId,
  String scrambleId,
  String pictureName,
);

typedef JmCoverBytesLoader = Future<List<int>> Function(String url);

class DownloadedJmComic extends DownloadedItem {
  JmComicInfo comic;
  double? size;
  List<int> downloadedChapters;

  DownloadedJmComic(this.comic, this.size, this.downloadedChapters);

  Map<String, dynamic> toMap() => {
        "comic": comic.toJson(),
        "size": size,
        "downloadedChapters": downloadedChapters
      };

  DownloadedJmComic.fromMap(Map<String, dynamic> map)
      : comic = JmComicInfo.fromMap(map["comic"]),
        size = map["size"],
        downloadedChapters = [] {
    if (map["downloadedChapters"] == null) {
      //旧版本中的数据不包含这一项
      for (int i = 0; i < (comic.series.length); i++) {
        downloadedChapters.add(i);
      }
      if (downloadedChapters.isEmpty) {
        downloadedChapters.add(0);
      }
    } else {
      downloadedChapters = List<int>.from(map["downloadedChapters"]);
    }
  }

  @override
  DownloadType get type => DownloadType.jm;

  @override
  List<int> get downloadedEps => downloadedChapters;

  @override
  List<String> get eps => comic.epNames.isEmpty
      ? (List<String>.generate(comic.series.isEmpty ? 1 : comic.series.length,
          (index) => "第${index + 1}章"))
      : comic.epNames;

  @override
  String get name => comic.name;

  @override
  String get id => "jm${comic.id}";

  @override
  String get subTitle => comic.author.elementAtOrNull(0) ?? "";

  @override
  double? get comicSize => size;

  @override
  Map<String, dynamic> toJson() => toMap();

  @override
  set comicSize(double? value) => size = value;

  @override
  List<String> get tags => comic.tags;
}

class JmDownloadingItem extends DownloadingItem {
  JmDownloadingItem(this.comic, this._downloadEps, super.whenFinish,
      super.whenError, super.updateInfo, super.id,
      {super.type = DownloadType.jm,
      JmChapterLoader? chapterLoader,
      JmImageStreamLoader? imageLoader,
      JmCoverBytesLoader? coverLoader})
      : _chapterLoader = chapterLoader,
        _imageLoader = imageLoader,
        _coverLoader = coverLoader;

  JmComicInfo comic;

  ///要下载的章节
  List<int> _downloadEps;

  final JmChapterLoader? _chapterLoader;
  final JmImageStreamLoader? _imageLoader;
  final JmCoverBytesLoader? _coverLoader;
  final Map<int, List<String>> _chapterLinks = {};
  final Map<String, Set<String>> _triedImageHosts = {};
  final Map<String, Set<String>> _triedCoverHosts = {};

  @override
  String get cover => getJmCoverUrl(comic.id);

  @override
  String get title => comic.name;

  @override
  int get maxRetryAttempts => 4;

  @override
  Duration retryDelay(int attempt) {
    final exponent = (attempt - 1).clamp(0, 5);
    return Duration(milliseconds: 200 * (1 << exponent));
  }

  /// 单章列表请求内部的有限指数退避。
  Duration chapterRetryDelay(int attempt) {
    final exponent = (attempt - 1).clamp(0, 5);
    return Duration(milliseconds: 200 * (1 << exponent));
  }

  /// 多章列表并发批次之间的短暂间隔。
  Duration get chapterBatchDelay => const Duration(milliseconds: 100);

  /// 封面重试的有限指数退避。
  Duration coverRetryDelay(int attempt) {
    final exponent = (attempt - 1).clamp(0, 5);
    return Duration(milliseconds: 200 * (1 << exponent));
  }

  Future<void> getOneEp(int key, Map<int, List<String>> res,
      {int? runKey}) async {
    if (res[key] != null) return;
    final cached = _chapterLinks[key];
    if (cached != null && cached.isNotEmpty) {
      res[key] = cached;
      return;
    }

    final chapterId = comic.series[key];
    if (chapterId == null || chapterId.isEmpty) {
      throw Exception('缺少章节ID');
    }
    final loader =
        _chapterLoader ?? (String id) => JmNetwork().getChapter(id);
    final activeRun = runKey ?? this.runKey;
    Object? lastError;
    StackTrace? lastStack;
    const maxAttempts = 3;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (!isRunActive(activeRun)) return;
      try {
        final loaded = await loader(chapterId);
        if (!isRunActive(activeRun)) return;
        if (loaded.error) {
          throw Exception(loaded.errorMessageWithoutNull);
        }
        final pages = loaded.dataOrNull;
        if (pages == null || pages.isEmpty) {
          throw Exception('章节没有可下载的页面');
        }
        final copy = List<String>.unmodifiable(pages);
        _chapterLinks[key] = copy;
        res[key] = copy;
        return;
      } catch (e, s) {
        lastError = e;
        lastStack = s;
        if (attempt >= maxAttempts) break;
        await Future.delayed(chapterRetryDelay(attempt));
        if (!isRunActive(activeRun)) return;
      }
    }

    Error.throwWithStackTrace(
      lastError ?? Exception("Failed to get chapter"),
      lastStack ?? StackTrace.current,
    );
  }

  @override
  Future<Map<int, List<String>>> getLinks() async {
    if (comic.series.isEmpty) {
      comic.series[1] = id.replaceFirst(RegExp(r'^jm'), '');
    }
    final run = runKey;
    final keys = comic.series.keys.toList()..sort();
    final selected = keys.where((key) => _downloadEps.contains(key - 1));
    final res = <int, List<String>>{};
    final pending = <int>[];
    for (final key in selected) {
      final cached = _chapterLinks[key];
      if (cached != null && cached.isNotEmpty) {
        res[key] = cached;
      } else {
        pending.add(key);
      }
    }

    const batchSize = 5;
    for (var start = 0; start < pending.length; start += batchSize) {
      if (!isRunActive(run)) break;
      final end =
          start + batchSize < pending.length ? start + batchSize : pending.length;
      await Future.wait(
        pending
            .sublist(start, end)
            .map((key) => getOneEp(key, res, runKey: run)),
      );
      if (!isRunActive(run)) break;
      if (end < pending.length) {
        await Future.delayed(chapterBatchDelay);
        if (!isRunActive(run)) break;
      }
    }

    // 并发请求完成顺序不确定，必须按章节顺序返回，避免章节文件夹错位。
    return {
      for (final key in selected)
        if (res[key] != null && res[key]!.isNotEmpty) key: res[key]!,
    };
  }

  ({String epsId, String pictureName}) _parseImageLink(String link) {
    final uri = Uri.tryParse(link);
    final segments = uri?.pathSegments
            .where((segment) => segment.isNotEmpty)
            .toList() ??
        const <String>[];
    var pictureName = '';
    String? urlEpsId;
    if (segments.isNotEmpty) {
      pictureName = segments.last;
      final dot = pictureName.lastIndexOf('.');
      if (dot > 0) pictureName = pictureName.substring(0, dot);
      final photosIndex = segments.indexOf('photos');
      if (photosIndex >= 0 && photosIndex + 2 < segments.length) {
        final candidate = segments[photosIndex + 1];
        if (candidate.isNotEmpty) urlEpsId = candidate;
      }
    }
    if (pictureName.isEmpty) {
      final last = link.split('/').last;
      final dot = last.lastIndexOf('.');
      pictureName = dot > 0 ? last.substring(0, dot) : last;
    }

    var fallbackEpId = comic.id;
    final currentLinks = links;
    if (currentLinks != null && currentLinks.isNotEmpty) {
      final keys = currentLinks.keys.toList();
      final chapterKey = downloadingEp >= 0 && downloadingEp < keys.length
          ? keys[downloadingEp]
          : keys.first;
      fallbackEpId = comic.series[chapterKey] ?? comic.id;
    } else {
      fallbackEpId = comic.series.values.firstOrNull ?? comic.id;
    }
    return (epsId: urlEpsId ?? fallbackEpId, pictureName: pictureName);
  }

  String _rewriteJmImageTarget(String originalUrl, Set<String> tried) {
    if (!SourceHealthManager.instance.isJmImageUrl(originalUrl)) {
      return originalUrl;
    }
    final rewritten =
        SourceHealthManager.instance.rewriteJmUrlIfNeeded(originalUrl);
    final rewrittenHost = Uri.tryParse(rewritten)?.host.toLowerCase() ?? '';
    if (rewrittenHost.isNotEmpty && !tried.contains(rewrittenHost)) {
      return rewritten;
    }
    final baseUri = Uri.tryParse(rewritten) ?? Uri.tryParse(originalUrl);
    if (baseUri != null) {
      for (final candidate in SourceHealthManager.jmImageHosts) {
        if (!tried.contains(candidate.toLowerCase())) {
          return baseUri.replace(host: candidate).toString();
        }
      }
    }
    return rewritten;
  }

  void _recordHostFailure(
      String originalUrl, String targetUrl, Map<String, Set<String>> triedMap) {
    final host = Uri.tryParse(targetUrl)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return;
    triedMap.putIfAbsent(originalUrl, () => <String>{}).add(host);
    if (SourceHealthManager.instance.isJmImageUrl(originalUrl)) {
      SourceHealthManager.instance.rotateJmImageHostOnFailure(host);
    }
  }

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async {
    final parsed = _parseImageLink(link);
    final tried = _triedImageHosts.putIfAbsent(link, () => <String>{});
    final targetUrl = _rewriteJmImageTarget(link, tried);
    final run = runKey;
    final Stream<DownloadProgress> source;
    try {
      final loader = _imageLoader;
      if (loader != null) {
        source = await loader(
            targetUrl, parsed.epsId, "220980", parsed.pictureName);
      } else {
        source = ImageManager().getJmImage(
          targetUrl,
          getImgHeaders(),
          epsId: parsed.epsId,
          scrambleId: "220980",
          bookId: parsed.pictureName,
        );
      }
    } catch (e, s) {
      if (isRunActive(run)) {
        _recordHostFailure(link, targetUrl, _triedImageHosts);
      }
      Error.throwWithStackTrace(e, s);
    }
    return _watchJmImageStream(link, targetUrl, source, run);
  }

  Stream<DownloadProgress> _watchJmImageStream(
    String originalUrl,
    String targetUrl,
    Stream<DownloadProgress> source,
    int run,
  ) async* {
    try {
      var finished = false;
      await for (final progress in source) {
        if (progress.finished) finished = true;
        yield progress;
      }
      if (!finished) {
        throw Exception('JM image stream ended before completion');
      }
    } catch (e, s) {
      if (isRunActive(run)) {
        _recordHostFailure(originalUrl, targetUrl, _triedImageHosts);
      }
      Error.throwWithStackTrace(e, s);
    }
  }

  @override
  Future<void> downloadCover() async {
    final file = File("$path/cover.jpg");
    if (await hasCompleteImage(file)) return;
    final run = runKey;
    final originalUrl = cover;
    final tried = _triedCoverHosts.putIfAbsent(originalUrl, () => <String>{});
    final loader = _coverLoader ?? _loadJmCoverBytes;
    Object? lastError;
    StackTrace? lastStack;
    const maxAttempts = 3;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (!isRunActive(run)) return;
      final targetUrl = _rewriteJmImageTarget(originalUrl, tried);
      try {
        final bytes = await loader(targetUrl);
        if (!isRunActive(run)) return;
        await writeDownloadedImage(file, bytes);
        if (!isRunActive(run)) return;
        return;
      } catch (e, s) {
        lastError = e;
        lastStack = s;
        if (!isRunActive(run)) return;
        _recordHostFailure(originalUrl, targetUrl, _triedCoverHosts);
        if (attempt >= maxAttempts) break;
        await Future.delayed(coverRetryDelay(attempt));
        if (!isRunActive(run)) return;
      }
    }
    Error.throwWithStackTrace(
      lastError ?? Exception("Failed to download cover"),
      lastStack ?? StackTrace.current,
    );
  }

  Future<List<int>> _loadJmCoverBytes(String url) async {
    final dio = logDio();
    try {
      final res = await dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: getImgHeaders(),
        ),
      );
      final data = res.data;
      if (data == null || data.isEmpty) {
        throw Exception('封面下载为空');
      }
      return data;
    } finally {
      dio.close(force: true);
    }
  }

  @override
  Map<String, dynamic> toMap() => {
        "comic": comic.toJson(),
        "_downloadEps": _downloadEps,
        "chapterLinks": {
          for (final entry in _chapterLinks.entries)
            entry.key.toString(): entry.value,
        },
        ...super.toBaseMap()
      };

  JmDownloadingItem.fromMap(
      Map<String, dynamic> map,
      DownloadProgressCallback whenFinish,
      DownloadProgressCallback whenError,
      DownloadProgressCallbackAsync updateInfo,
      String id,
      {JmChapterLoader? chapterLoader,
      JmImageStreamLoader? imageLoader,
      JmCoverBytesLoader? coverLoader})
      : comic = JmComicInfo.fromMap(map["comic"]),
        _downloadEps = const [],
        _chapterLoader = chapterLoader,
        _imageLoader = imageLoader,
        _coverLoader = coverLoader,
        super.fromMap(map, whenFinish, whenError, updateInfo) {
    if (comic.series.isEmpty) {
      comic.series[1] = this.id.replaceFirst(RegExp(r'^jm'), '');
    }
    final rawEps = map["_downloadEps"];
    if (rawEps is List) {
      _downloadEps = List<int>.from(rawEps);
    } else {
      final count = comic.series.isEmpty ? 1 : comic.series.length;
      _downloadEps = List<int>.generate(count, (index) => index);
    }
    final restoredLinks = links;
    if (restoredLinks != null) {
      for (final entry in restoredLinks.entries) {
        if (entry.value.isNotEmpty) {
          _chapterLinks[entry.key] = List<String>.unmodifiable(entry.value);
        }
      }
    }
    final rawChapterLinks = map["chapterLinks"];
    if (rawChapterLinks is Map) {
      for (final entry in rawChapterLinks.entries) {
        final key = int.tryParse(entry.key.toString());
        if (key != null && entry.value is List) {
          final pages = List<String>.from(entry.value as List);
          if (pages.isNotEmpty) {
            _chapterLinks[key] = List<String>.unmodifiable(pages);
          }
        }
      }
    }
  }

  @override
  FutureOr<DownloadedItem> toDownloadedItem() async {
    var previous = <int>[];
    if (DownloadManager().isExists(id)) {
      final existing = await DownloadManager().getComicOrNull(id);
      if (existing != null) previous = existing.downloadedEps;
    }
    var downloadEps = (_downloadEps + previous).toSet().toList();
    downloadEps.sort();
    return DownloadedJmComic(
        comic, await getFolderSize(Directory(path)), downloadEps);
  }
}
