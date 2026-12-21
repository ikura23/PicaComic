import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/file_type.dart';
import 'package:pica_comic/utils/io_extensions.dart';
import 'package:pica_comic/utils/translations.dart';

import '../base.dart';
import 'app_dio.dart';
import 'download.dart';

/// 仅在写完后将文件放到阅读器可见的页码路径。
int _pageTempSequence = 0;
final Map<String, Future<void>> _pageWriteLocks = {};

String _pageWriteKey(File file) {
  final normalized = p.normalize(p.absolute(file.path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

Future<void> writeDownloadedImage(File file, List<int> data,
    {bool Function()? canceled}) async {
  if (data.isEmpty) throw const FormatException('下载图片为空');
  if (!detectFileType(data).mime.startsWith('image/')) {
    throw const FormatException('下载内容不是可识别的图片');
  }
  final bytes = data is Uint8List ? data : Uint8List.fromList(data);
  if (!isLikelyCompleteImageBytes(bytes)) {
    throw const FormatException('Downloaded image is truncated or invalid');
  }
  final key = _pageWriteKey(file);
  final previous = _pageWriteLocks[key] ?? Future<void>.value();
  final current = previous
      .then<void>((_) {}, onError: (Object _) {})
      .then((_) => _writePageFile(file, bytes, canceled));
  _pageWriteLocks[key] = current;
  try {
    await current;
  } finally {
    if (identical(_pageWriteLocks[key], current)) {
      _pageWriteLocks.remove(key);
    }
  }
}

Future<void> _writePageFile(
    File file, Uint8List bytes, bool Function()? canceled) async {
  if (canceled?.call() == true) return;
  await file.parent.create(recursive: true);
  final sequence = ++_pageTempSequence;
  final name = file.uri.pathSegments.last;
  final temp = File(
      '${file.parent.path}${Platform.pathSeparator}.page-${DateTime.now().microsecondsSinceEpoch}-$sequence-$name.part');
  File? backup;
  try {
    await temp.writeAsBytes(bytes, flush: true);
    if (canceled?.call() == true) return;
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      if (canceled?.call() == true) return;
      if (!await file.exists()) rethrow;
      // Windows 上目标被占用或无法直接替换时，先保留旧文件再替换，失败则还原。
      backup = File(
          '${file.parent.path}${Platform.pathSeparator}.page-${DateTime.now().microsecondsSinceEpoch}-$sequence-$name.tmp');
      await file.rename(backup.path);
      if (canceled?.call() == true) {
        await backup.rename(file.path);
        backup = null;
        return;
      }
      try {
        await temp.rename(file.path);
      } catch (_) {
        try {
          if (await backup.exists() && !await file.exists()) {
            await backup.rename(file.path);
          }
        } catch (_) {}
        rethrow;
      }
      try {
        if (await backup.exists()) await backup.delete();
      } catch (_) {}
      backup = null;
    }
    if (canceled?.call() != true) {
      await _removeStalePageVariants(file);
    }
  } finally {
    try {
      if (await temp.exists()) await temp.delete();
    } catch (_) {}
    if (backup != null) {
      try {
        if (await backup.exists() && !await file.exists()) {
          await backup.rename(file.path);
        }
      } catch (_) {}
    }
  }
}

/// 修正下载后清掉同一页码的其他扩展名旧文件，避免阅读器优先读到旧坏图。
Future<void> _removeStalePageVariants(File file) async {
  final name = file.uri.pathSegments.last;
  final match = RegExp(r'^(\d+)\.([A-Za-z0-9]+)$').firstMatch(name);
  if (match == null) return;
  final stem = match.group(1)!;
  try {
    await for (final entity in file.parent.list(followLinks: false)) {
      if (entity is! File) continue;
      final other = entity.uri.pathSegments.last;
      if (other == name) continue;
      final otherMatch =
          RegExp(r'^(\d+)\.([A-Za-z0-9]+)$').firstMatch(other);
      if (otherMatch != null && otherMatch.group(1) == stem) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  } catch (_) {}
}

/// Check only the first and last bytes of a saved page, even for large images.
Future<bool> hasCompleteImage(File file) async {
  try {
    final handle = await file.open();
    try {
      final length = await handle.length();
      if (length < 12) return false;
      final head = await handle.read(128);
      if (length <= 128) return isLikelyCompleteImageBytes(head);
      await handle.setPosition(length - 64);
      final tail = await handle.read(64);
      if (tail.length != 64) return false;
      return isLikelyCompleteImageBytes(
        Uint8List.fromList([...head.take(64), ...tail]), fileLength: length);
    } finally {
      await handle.close();
    }
  } on FileSystemException {
    return false;
  }
}

abstract class DownloadedItem {
  ///漫画源
  DownloadType get type;

  ///漫画名
  String get name;

  ///章节
  List<String> get eps;

  ///已下载的章节
  List<int> get downloadedEps;

  ///标识符
  String get id;

  ///副标题, 通常为作者
  String get subTitle;

  ///大小
  double? get comicSize;

  ///下载的时间
  DateTime? time;

  /// tags
  List<String> get tags;

  Map<String, dynamic> toJson();

  set comicSize(double? value);

  String? directory;
}

enum DownloadType {
  picacg,
  ehentai,
  jm,
  hitomi,
  htmanga,
  nhentai,
  other,
  favorite;

  ComicType toComicType() => switch (this) {
        picacg => ComicType.picacg,
        ehentai => ComicType.ehentai,
        jm => ComicType.jm,
        hitomi => ComicType.hitomi,
        htmanga => ComicType.htManga,
        nhentai => ComicType.nhentai,
        other => ComicType.other,
        favorite => ComicType.other,
      };
}

typedef DownloadProgressCallback = void Function();

typedef DownloadProgressCallbackAsync = Future<void> Function();

abstract class DownloadingItem with _TransferSpeedMixin {
  ///完成时调用
  final DownloadProgressCallback? onFinish;

  ///出现错误时调用
  final DownloadProgressCallback? onError;

  ///更新下载信息
  final DownloadProgressCallbackAsync? updateInfo;

  ///标识符, 对于哔咔和eh, 直接使用其提供的漫画id, 禁漫开头加jm, hitomi开头加hitomi
  final String id;

  ///类型
  DownloadType type;

  /// run function start will cause this increasing by 1
  ///
  /// this is used for preventing running multiple downloading function at the same time
  int _runtimeKey = 0;

  int _retryTimes = 0;
  bool _refreshLinksPending = false;
  bool _paused = false;
  bool _stopped = false;
  Timer? _retryTimer;
  Completer<void>? _retryCompleter;
  final Set<void Function()> _runWaiters = {};

  String? directory;

  String get path {
    var downloadPath = DownloadManager().path!;
    return "$downloadPath/$directory";
  }

  /// headers for downloading cover
  Map<String, String> get headers => {};

  int _downloadedNum = 0;

  int _downloadingEp = 0;

  /// index of downloading episode
  ///
  /// Attention, this is used for array indexing, so it starts with 0
  int get downloadingEp => _downloadingEp;

  int index = 0;

  /// all image urls
  Map<int, List<String>>? links;

  int get allowedLoadingNumber => (int.tryParse(appdata.settings[79]) ?? 6).clamp(1, 16);

  /// 单次失败后最多自动重试次数。默认保持其他漫画源原有行为。
  int get maxRetryAttempts => 4;

  /// 失败自动重试前是否丢弃已缓存的页面链接并重新向源获取。
  bool get refreshLinksOnRetry => false;

  /// 第 [attempt] 次自动重试前的等待时间，默认沿用原有指数退避。
  Duration retryDelay(int attempt) => Duration(seconds: 2 << attempt);

  /// 当前下载运行的代号，用于忽略暂停/取消后的过期回调。
  int get runKey => _runtimeKey;

  /// 判断某次运行是否仍有效。
  bool isRunActive(int key) => key == _runtimeKey && !_paused && !_stopped;

  bool get _isCurrentQueueHead {
    final queue = DownloadManager().downloading;
    var inQueue = false;
    for (final item in queue) {
      if (identical(item, this)) {
        inQueue = true;
        break;
      }
    }
    if (!inQueue) return true;
    return identical(queue.firstOrNull, this);
  }

  DownloadingItem(this.onFinish, this.onError, this.updateInfo, this.id,
      {required this.type});

  Future<void> downloadCover() async {
    var file = File("$path/cover.jpg");
    if (await hasCompleteImage(file)) return;
    final run = _runtimeKey;
    var dio = logDio();
    try {
      var res = await dio.get<Uint8List>(cover,
          options: Options(responseType: ResponseType.bytes, headers: headers));
      if (run != _runtimeKey) return;
      await writeDownloadedImage(
        file,
        res.data!,
        canceled: () => run != _runtimeKey,
      );
    } finally {
      dio.close(force: true);
    }
  }

  /// retry when error
  Future<void> retry() async {
    if (_paused || _stopped) return;
    if (refreshLinksOnRetry) _refreshLinksPending = true;
    final attempt = ++_retryTimes;
    if (attempt > maxRetryAttempts) {
      _retryTimes = 0;
      if (_isCurrentQueueHead) onError?.call();
      return;
    }
    final key = _runtimeKey;
    await _waitRetryDelay(retryDelay(attempt));
    if (!isRunActive(key) || !_isCurrentQueueHead) return;
    start();
  }

  Future<void> _waitRetryDelay(Duration delay) {
    if (delay <= Duration.zero) return Future<void>.value();
    final completer = Completer<void>();
    _retryCompleter = completer;
    _retryTimer = Timer(delay, () {
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future.whenComplete(() {
      if (identical(_retryCompleter, completer)) {
        _retryTimer?.cancel();
        _retryTimer = null;
        _retryCompleter = null;
      }
    });
  }

  void _cancelPendingRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    final completer = _retryCompleter;
    _retryCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _invalidateRun() {
    for (final waiter in _runWaiters.toList(growable: false)) {
      try {
        waiter();
      } catch (_) {}
    }
  }

  /// Wait [delay] unless this run is paused, stopped or restarted first.
  Future<bool> waitActive(Duration delay, int key) {
    if (!isRunActive(key)) return Future<bool>.value(false);
    if (delay <= Duration.zero) return Future<bool>.value(true);
    final completer = Completer<bool>();
    Timer? timer;
    late void Function() check;
    void cleanup() {
      timer?.cancel();
      timer = null;
      _runWaiters.remove(check);
    }

    check = () {
      if (completer.isCompleted) return;
      if (!isRunActive(key)) {
        cleanup();
        completer.complete(false);
      }
    };
    timer = Timer(delay, () {
      if (completer.isCompleted) return;
      cleanup();
      completer.complete(isRunActive(key));
    });
    _runWaiters.add(check);
    return completer.future;
  }

  @mustCallSuper
  FutureOr<void> onStart() {
    if (directory == null) {
      if(DownloadManager().isExists(id)) {
        directory = DownloadManager().getDirectory(id);
      } else {
      directory = findValidDirectoryName(DownloadManager().path!, title);
      Directory(path).createSync(recursive: true);
      }
    }
  }

  final _downloading = <String, _ImageDownloadWrapper>{};

  /// Recover only pages in this job's saved progress. Rewind at the first
  /// hole, preserving later valid pages so they are not downloaded twice.
  Future<void> reconcileSavedPages() async {
    if (links == null || directory == null) return;
    final run = _runtimeKey;
    final saved = _downloading.entries.where((e) => e.value.isFinished)
        .map((e) => e.key).toSet();
    final available = <String>{};
    final chapters = links!.keys.toList();
    for (var slot = 0; slot < chapters.length; slot++) {
      final ep = chapters[slot];
      final count = links![ep]!.length;
      final end = slot < _downloadingEp ? count : slot == _downloadingEp ? index : 0;
      if (end == 0 && !saved.any((key) => key.startsWith('$ep:'))) continue;
      final folder = Directory(haveEps ? '$path/$ep' : path);
      if (!await folder.exists()) continue;
      await for (final file in folder.list(followLinks: false)) {
        if (run != _runtimeKey) return;
        if (file is! File) continue;
        final name = file.uri.pathSegments.last;
        if (name.endsWith('.part') || name.endsWith('.tmp')) continue;
        final page = int.tryParse(name.split('.').first);
        if (page == null || page < 0 || page >= count) continue;
        final key = '$ep:$page';
        if (page >= end && !saved.contains(key)) continue;
        if (await hasCompleteImage(file)) available.add(key);
      }
    }
    if (run != _runtimeKey) return;
    _downloading.clear();
    _downloadingEp = index = _downloadedNum = 0;
    while (_downloadingEp < chapters.length) {
      final ep = chapters[_downloadingEp];
      while (index < links![ep]!.length && available.remove('$ep:$index')) {
        index++;
        _downloadedNum++;
      }
      if (index < links![ep]!.length) break;
      _downloadingEp++;
      index = 0;
    }
    for (final key in available) {
      _downloading[key] = _ImageDownloadWrapper.finished();
    }
  }

  /// Only look ahead within the requested window. A slow page must not
  /// cause the rest of a chapter to be fetched while the cursor is stuck.
  Future<void> _scheduleTasks(int ep, int index) async {
    final run = _runtimeKey;
    final urls = links![ep]!;
    final end = index + allowedLoadingNumber;
    final folder = haveEps ? '$path/$ep' : path;
    for (var i = index; i < urls.length && i < end; i++) {
      final key = '$ep:$i';
      final task = _downloading[key];
      // 保留预取失败状态，等游标到达后统一退避和刷新链接。重启会清理未完成任务。
      if (task != null) continue;
      final stream = await downloadImage(urls[i]);
      if (run != _runtimeKey) return;
      _downloading[key] = _ImageDownloadWrapper(stream, folder, '$i', onData);
    }
  }

  /// begin or continue downloading
  void start() async {
    _paused = false;
    _stopped = false;
    _runtimeKey++;
    _cancelPendingRetry();
    _invalidateRun();
    _stopAllTasks();
    var currentKey = _runtimeKey;
    try {
      await onStart();
      if (_runtimeKey != currentKey) return;
      notifications.sendProgressNotification(downloadedPages, totalPages,
          "下载中".tl, "${downloadManager.downloading.length} Tasks");

      // get image links and cover
      final previousLinks = links;
      final refresh = _refreshLinksPending && previousLinks != null;
      final loaded = previousLinks == null || refresh
          ? await getLinks()
          : previousLinks;
      if (currentKey != _runtimeKey) return;
      if (loaded.isEmpty || loaded.values.any((urls) => urls.isEmpty)) {
        throw StateError('没有可下载的页面，请稍后重试');
      }
      links = loaded;
      _refreshLinksPending = false;
      await reconcileSavedPages();
      if (currentKey != _runtimeKey) return;
      await updateInfo?.call();
      if (currentKey != _runtimeKey) return;
      await downloadCover();
      if (currentKey != _runtimeKey) return;
      runRecorder();

      // download images
      while (_downloadingEp < links!.length && currentKey == _runtimeKey) {
        int ep = links!.keys.elementAt(_downloadingEp);
        var urls = links![ep]!;
        while (index < urls.length && currentKey == _runtimeKey) {
          notifications.sendProgressNotification(downloadedPages, totalPages,
              "下载中".tl, "${downloadManager.downloading.length} Tasks");
          await _scheduleTasks(ep, index);
          if (currentKey != _runtimeKey) return;
          var task = _downloading["$ep:$index"];
          if (task == null) {
            throw Exception("Task not started");
          }
          await task.wait();
          if (currentKey != _runtimeKey) return;
          if (task.error != null) {
            throw task.error!;
          }
          if (!task.isFinished) {
            throw Exception("Task not finished");
          }
          _downloading.remove("$ep:$index");
          index++;
          _downloadedNum++;
          _retryTimes = 0;
          await updateInfo?.call();
        }
        if (currentKey != _runtimeKey) return;
        index = 0;
        _downloadingEp++;
        await updateInfo?.call();
      }

      // finish downloading
      if (currentKey != _runtimeKey) return;
      stopRecorder();
      if (!identical(DownloadManager().downloading.firstOrNull, this)) {
        _stopAllTasks();
        return;
      }
      _stopAllTasks();
      onFinish?.call();
    } catch (e, s) {
      if (currentKey != _runtimeKey) return;
      stopRecorder();
      LogManager.addLog(LogLevel.error, "Download", "$e\n$s");
      unawaited(retry());
    }
  }

  void _stopAllTasks() {
    var shouldRemove = <String>[];
    for(var entry in _downloading.entries) {
      if(!entry.value.isFinished) {
        entry.value.cancel();
        shouldRemove.add(entry.key);
      }
    }
    for(var key in shouldRemove) {
      _downloading.remove(key);
    }
  }

  /// pause downloading
  void pause() {
    _paused = true;
    _runtimeKey++;
    _retryTimes = 0;
    _cancelPendingRetry();
    _invalidateRun();
    stopRecorder();
    notifications.endProgress();
    _stopAllTasks();
    ImageManager.clearTasks();
  }

  /// stop downloading
  void stop() {
    _stopped = true;
    _runtimeKey++;
    _retryTimes = 0;
    _cancelPendingRetry();
    _invalidateRun();
    stopRecorder();
    _stopAllTasks();
    notifications.endProgress();
    // 同 id 新任务已经接替队列时，旧任务不得删除共享目录里的新进度文件。
    if (downloadManager.downloading
        .any((item) => !identical(item, this) && item.id == id)) {
      return;
    }
    if (!downloadManager.downloadDbAvailable) {
      // 下载库不可用但库文件仍在时，无法判断哪些文件已入库，保留目录。
      if (downloadManager.downloadDbFileExists) return;
      if (directory != null && directory!.isNotEmpty) {
        var file = Directory(path);
        if (file.existsSync()) {
          file.delete(recursive: true);
        }
      }
      return;
    }
    if (downloadManager.hasDownloadRecord(id)) {
      if (links == null) return;
      // 已提交的既有章节不在本次任务的所有权内，取消时不能删除。
      final committedEps = downloadManager.tryCommittedDownloadedEps(id);
      // 旧记录解析失败时无法确认归属，不能贸然删除章节文件。
      if (committedEps == null) return;
      var comicPath = "$path/";
      for (var ep in links!.keys.toList()) {
        final chapterIndex = haveEps ? ep - 1 : 0;
        if (committedEps.contains(chapterIndex)) continue;
        var directory = Directory(comicPath + ep.toString());
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      }
    } else if (directory != null && directory!.isNotEmpty) {
      var file = Directory(path);
      if (file.existsSync()) {
        file.delete(recursive: true);
      }
    }
  }

  Map<String, dynamic> toBaseMap() {
    Map<String, List<String>>? convertedData;
    if (links != null) {
      convertedData = {};
      links!.forEach((key, value) {
        convertedData![key.toString()] = value;
      });
    }

    return {
      "id": id,
      "type": type.index,
      "_downloadedNum": _downloadedNum,
      "_downloadingEp": _downloadingEp,
      "index": index,
      "links": convertedData,
      "directory": directory,
      "finishedTasks": _downloading.entries
          .where((element) => element.value.isFinished)
          .map((e) => e.key)
          .toList(),
    };
  }

  Map<String, dynamic> toMap();

  DownloadingItem.fromMap(
      Map<String, dynamic> map, this.onFinish, this.onError, this.updateInfo)
      : id = map["id"],
        type = DownloadType.values[map["type"]],
        _downloadedNum = map["_downloadedNum"],
        _downloadingEp = map["_downloadingEp"],
        index = map["index"],
        links = null {
    var data = map["links"] as Map<String, dynamic>?;
    if (data != null) {
      links = {};
      data.forEach((key, value) {
        links![int.parse(key)] = List<String>.from(value);
      });
    }
    final rawDirectory = map["directory"];
    if (rawDirectory != null) {
      if (rawDirectory is! String || !_isSafeDownloadDirectory(rawDirectory)) {
        throw const FormatException('非法的下载目录');
      }
    }
    directory = rawDirectory as String?;
    if(map["finishedTasks"] != null) {
      var finishedTasks = List<String>.from(map["finishedTasks"]);
      for (var task in finishedTasks) {
        // 旧版拼接键无法区分 1:23 和 12:3，未确认的预取页重新下载。
        if (task.contains(':')) _downloading[task] = _ImageDownloadWrapper.finished();
      }
    }
  }

  /// get all image links
  ///
  /// key - episode number(starts with 1), value - image links in this episode
  ///
  /// if platform don't have episode, this only have one key: 0.
  Future<Map<int, List<String>>> getLinks();

  /// whether this platform have episode
  bool get haveEps =>
      type != DownloadType.ehentai &&
      type != DownloadType.hitomi &&
      type != DownloadType.htmanga &&
      type != DownloadType.nhentai;

  Future<Stream<DownloadProgress>> downloadImage(String link);

  ///获取封面链接
  String get cover;

  ///总共的图片数量
  int get totalPages => links?.totalLength ?? 0;

  ///已下载的图片数量
  int get downloadedPages => _downloadedNum;

  ///标题
  String get title;

  @override
  bool operator ==(Object other) {
    if (other is DownloadingItem) {
      return id == other.id;
    } else {
      return false;
    }
  }

  @override
  int get hashCode => id.hashCode;

  FutureOr<DownloadedItem> toDownloadedItem();

  Future<void> saveChapterComments() async {}

  @override
  String toString() {
    return "$id: $downloadedPages/$totalPages";
  }
}

/// A restored queue entry must stay inside the download root. Historical
/// snapshots only contain sanitized base names, so separators, absolute paths
/// and dot names indicate a damaged or tampered snapshot.
bool _isSafeDownloadDirectory(String directory) {
  if (directory.isEmpty || directory == '.' || directory == '..') return false;
  if (p.isAbsolute(directory)) return false;
  if (directory.contains('/') || directory.contains('\\')) return false;
  return p.basename(directory) == directory;
}

class _ImageDownloadWrapper {
  final Stream<DownloadProgress> stream;

  final String path;

  final String fileBaseName;

  final void Function(int length)? onReceiveData;

  Object? error;

  bool isFinished = false;

  bool _canceled = false;
  StreamIterator<DownloadProgress>? _iterator;

  void cancel() {
    _canceled = true;
    final iterator = _iterator;
    _iterator = null;
    if (iterator != null) {
      unawaited(iterator.cancel());
    }
    for (final c in completers) {
      if (!c.isCompleted) c.complete(this);
    }
    completers.clear();
  }

  _ImageDownloadWrapper(
    this.stream,
    this.path,
    this.fileBaseName,
    this.onReceiveData,
  ) {
    listen();
  }

  _ImageDownloadWrapper.finished():
    stream = const Stream.empty(),
    path = "",
    fileBaseName = "",
    onReceiveData = null,
    isFinished = true;

  void listen() async {
    final iterator = StreamIterator<DownloadProgress>(stream);
    _iterator = iterator;
    try {
      var last = 0;
      while (await iterator.moveNext()) {
        if (_canceled) {
          await iterator.cancel();
          return;
        }
        final progress = iterator.current;
        onReceiveData?.call(progress.currentBytes - last);
        last = progress.currentBytes;
        if (progress.finished) {
          final data = progress.data ?? await progress.getFile().readAsBytes();
          if (_canceled) return;
          final type = detectFileType(data);
          final file = File("$path/$fileBaseName${type.ext}");
          await writeDownloadedImage(file, data, canceled: () => _canceled);
          if (_canceled) return;
          isFinished = true;
          break;
        }
      }
    } catch (e) {
      if (!_canceled) error = e;
    } finally {
      if (identical(_iterator, iterator)) _iterator = null;
    }
    if (!_canceled && !isFinished && error == null) {
      error = Exception("Failed to download image");
    }
    if (_canceled) return;
    for (var c in completers) {
      if (!c.isCompleted) c.complete(this);
    }
    completers.clear();
  }

  var completers = <Completer<_ImageDownloadWrapper>>[];

  Future<_ImageDownloadWrapper> wait() {
    if (isFinished || error != null || _canceled) {
      return Future.value(this);
    }
    var completer = Completer<_ImageDownloadWrapper>();
    completers.add(completer);
    return completer.future;
  }
}

abstract mixin class _TransferSpeedMixin {
  int _bytesSinceLastSecond = 0;

  int _currentSpeed = 0;

  int get currentSpeed => _currentSpeed;

  Timer? timer;

  void onData(int length) {
    if (timer == null) return;
    _bytesSinceLastSecond += length;
  }

  void onNextSecond(Timer t) {
    _currentSpeed = _bytesSinceLastSecond;
    _bytesSinceLastSecond = 0;
    DownloadManager().notifyListeners();
  }

  void runRecorder() {
    if (timer != null) {
      timer!.cancel();
    }
    timer = Timer.periodic(const Duration(seconds: 1), onNextSecond);
  }

  void stopRecorder() {
    timer?.cancel();
    timer = null;
  }
}
