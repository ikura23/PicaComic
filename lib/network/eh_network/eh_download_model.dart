import 'dart:async';
import 'dart:isolate';
import 'package:collection/collection.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart' show showToast;
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/http_client.dart';
import 'dart:io';
import '../../utils/io_tools.dart';
import '../download.dart';
import 'eh_main_network.dart';
import 'get_gallery_id.dart';
import 'package:pica_comic/utils/zip_utils.dart';
import 'package:pica_comic/utils/translations.dart';

class DownloadedGallery extends DownloadedItem{
  Gallery gallery;
  double? size;
  DownloadedGallery(this.gallery,this.size);

  @override
  Map<String, dynamic> toJson()=>{
    "gallery": gallery.toJson(),
    "size": size
  };
  DownloadedGallery.fromJson(Map<String, dynamic> map):
        gallery = Gallery.fromJson(map["gallery"]),
        size = map["size"];

  @override
  DownloadType get type => DownloadType.ehentai;

  @override
  List<int> get downloadedEps => [0];

  @override
  List<String> get eps => ["EP 1"];

  @override
  String get name {
    if(appdata.settings[78] == "1"){
      return gallery.subTitle ?? gallery.title;
    } else {
      return gallery.title;
    }
  }

  @override
  String get id => getGalleryId(gallery.link);

  @override
  String get subTitle => gallery.uploader;

  @override
  double? get comicSize => size;

  @override
  set comicSize(double? value) {
    size = value;
  }

  List<String> _getTags(){
    var res = <String>[];
    for (final tags in gallery.tags.values) {
      res.addAll(tags);
    }
    return res;
  }

  @override
  List<String> get tags => _getTags();
}

///e-hentai的下载进程模型
class EhDownloadingItem extends DownloadingItem{
  EhDownloadingItem(
      this.gallery,
      super.whenFinish,
      super.onError,
      super.updateInfo,
      super.id,
      this.downloadType,
      {super.type = DownloadType.ehentai}
  );

  ///画廊模型
  final Gallery gallery;

  final int downloadType;

  @override
  Map<String, String> get headers => {
    "Cookie": EhNetwork().cookiesStr,
    "User-Agent": webUA,
    "Referer": EhNetwork().ehBaseUrl,
  };

  @override
  String get cover => gallery.coverPath.replaceFirst('s.exhentai.org', 'ehgt.org');

  @override
  String get title => gallery.title;

  @override
  Future<Map<int, List<String>>> getLinks() async{
    return {
      0: List.generate((int.parse(gallery.maxPage)), (index) => (index+1).toString())
    };
  }

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async {
    return ImageManager().getEhImageNew(gallery, int.parse(link));
  }

  @override
  Map<String, dynamic> toMap() => {
    "gallery": gallery.toJson(),
    "downloadType": downloadType,
    "_downloadLink": _downloadLink,
    "_currentBytes": _currentBytes,
    "_totalBytes": _totalBytes,
    ...super.toBaseMap()
  };

  @override
  Future<void> onStart() async{
    await super.onStart();
  }

  @override
  Future<void> downloadCover() async {
    final file = File('$path/cover.jpg');
    if (file.existsSync()) return;
    final source = ComicSource.find('ehentai');
    if (source == null || source.isBuiltIn) {
      throw '请先添加对应漫画源'.tl;
    }
    DownloadProgress? result;
    await for (final progress
        in ImageManager().getCustomThumbnail(cover, source.key, {})) {
      if (progress.finished) result = progress;
    }
    if (result == null) throw StateError('Cover download did not complete');
    final bytes = result.data ?? await result.getFile().readAsBytes();
    // 使用原子写入并校验图片完整性，避免截断坏图落盘
    await writeDownloadedImage(file, bytes);
  }

  int? _currentBytes;

  int? _totalBytes;

  @override
  int get totalPages {
    if(downloadType == 0){
      return super.totalPages;
    } else {
      return _totalBytes ?? 1;
    }
  }

  @override
  int get downloadedPages {
    if(downloadType == 0){
      return super.downloadedPages;
    } else {
      return _currentBytes ?? 0;
    }
  }

  _IsolateDownloader? _downloader;

  bool _stop = false;
  int _generation = 0;

  String? _downloadLink;

  int _currentSpeed = 0;

  @override
  int get currentSpeed => downloadType == 0
      ? super.currentSpeed
      : _currentSpeed;

  @override
  start() async{
    if(downloadType == 0){
      return super.start();
    } else {
      final generation = ++_generation;
      _stop = false;
      await Future<void>.value();
      if (_stop || generation != _generation) return;
      try{
        final source = ComicSource.find('ehentai');
        if (source == null || source.isBuiltIn) {
          throw '请先添加对应漫画源'.tl;
        }
        final archive = source.archiveDownloader;
        if (archive == null) throw '漫画源不支持归档下载'.tl;
        await onStart();
        if (_stop || generation != _generation) return;
        await downloadCover();
        if (_stop || generation != _generation) return;
        if(_downloadLink == null) {
          final options = await archive.getArchives(gallery.link);
          if (_stop || generation != _generation) return;
          if (options.error) throw options.errorMessageWithoutNull;
          final archiveId = (downloadType - 1).toString();
          if (!options.data.any((item) => item.id == archiveId)) {
            throw '漫画源未提供旧任务选定的归档类型'.tl;
          }
          final res = await archive.getDownloadUrl(gallery.link, archiveId);
          if (_stop || generation != _generation) {
            return;
          }
          if (res.error) {
            throw res.errorMessage!;
          }
          _downloadLink = res.data;
        }
        if (!identical(source, ComicSource.find('ehentai'))) {
          throw '请先添加对应漫画源'.tl;
        }
        _downloader = _IsolateDownloader(
            _downloadLink!,
            path,
            (current, total, speed){
              if (_stop || generation != _generation) return;
              _currentBytes = current;
              _totalBytes = total;
              _currentSpeed = speed;
              updateInfo?.call();
              if(current == total){
                if (DownloadManager().downloading.firstOrNull != this) return;
                finish();
              }
            },
            onError!
        );
        _downloader!.start();
      }
      catch(e, s){
        if (_stop || generation != _generation) return;
        log("$e\n$s", "Download", LogLevel.error);
        showToast(message: e.toString());
        onError?.call();
        return;
      }
    }
  }

  void finish() async{
    onFinish?.call();
  }

  Future<void>? _pendingDownloaderStop;

  @override
  pause() async{
    if(downloadType == 0){
      return super.pause();
    } else {
      _stop = true;
      _generation++;
      final active = _downloader;
      _downloader = null;
      if (active != null) {
        _pendingDownloaderStop = active.stop();
      }
    }
  }

  @override
  stop() async{
    if(downloadType == 0){
      return super.stop();
    } else {
      _stop = true;
      _generation++;
      final active = _downloader;
      _downloader = null;
      if (active != null) {
        await active.stop();
      }
      final pendingStop = _pendingDownloaderStop;
      _pendingDownloaderStop = null;
      if (pendingStop != null) {
        await pendingStop;
      }
      // 若该画廊已存在于下载数据库（例如重复任务或已入库），不误删既有已下载目录。
      if (DownloadManager().isExists(id)) {
        return;
      }
      var directory = Directory(path);
      if(await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  }

  EhDownloadingItem.fromMap(
      Map<String, dynamic> map,
      DownloadProgressCallback whenFinish,
      DownloadProgressCallback whenError,
      DownloadProgressCallbackAsync updateInfo,
      String id
      ):gallery=Gallery.fromJson(map["gallery"]),
        downloadType = map["downloadType"],
        _currentBytes = map["_currentBytes"],
        _totalBytes = map["_totalBytes"],
        _downloadLink = map["_downloadLink"],
        super.fromMap(map, whenFinish, whenError, updateInfo);

  @override
  FutureOr<DownloadedItem> toDownloadedItem() async {
    return DownloadedGallery(gallery, await getFolderSize(Directory(path)));
  }
}

class _IsolateDownloader{
  final String url;

  final String savePath;

  ReceivePort? port;
  ReceivePort? _exitPort;

  SendPort? sendPort;
  bool _stopped = false;

  final void Function(int current, int total, int speed) updateInfo;

  final void Function() onError;

  _IsolateDownloader(this.url, this.savePath, this.updateInfo,
      this.onError);

  Isolate? isolate;
  Completer<void>? _exitCompleter;
  Future<void>? _startFuture;
  Future<void>? _stopFuture;

  Future<void> stop() => _stopFuture ??= _stopInternal();

  Future<void> _stopInternal() async {
    _stopped = true;
    if (sendPort != null) {
      try {
        sendPort!.send("stop");
      } catch (_) {}
      sendPort = null;
    }
    // 若启动流程尚未完成（如正在 await getProxy() 或 Isolate.spawn），先等待其收尾，
    // 防止遗漏刚创建出来的 Isolate。
    if (_startFuture != null) {
      try {
        await _startFuture;
      } catch (_) {}
    }
    if (sendPort != null) {
      try {
        sendPort!.send("stop");
      } catch (_) {}
      sendPort = null;
    }
    final activeIsolate = isolate;
    final exitDone = _exitCompleter;
    if (activeIsolate != null) {
      if (exitDone != null && !exitDone.isCompleted) {
        try {
          await exitDone.future.timeout(const Duration(milliseconds: 1500));
        } catch (_) {
          activeIsolate.kill(priority: Isolate.immediate);
          try {
            await exitDone.future.timeout(const Duration(milliseconds: 500));
          } catch (_) {}
        }
      } else {
        activeIsolate.kill(priority: Isolate.immediate);
      }
    }
    isolate = null;
    try {
      port?.close();
    } catch (_) {}
    port = null;
    try {
      _exitPort?.close();
    } catch (_) {}
    _exitPort = null;
  }

  void pause(){
    unawaited(stop());
  }

  void start() {
    _startFuture ??= _startInternal();
  }

  Future<void> _startInternal() async {
    final proxy = await getProxy();
    if (_stopped) {
      return;
    }
    final receivePort = ReceivePort();
    final exitPort = ReceivePort();
    port = receivePort;
    _exitPort = exitPort;
    final exitCompleter = Completer<void>();
    _exitCompleter = exitCompleter;
    exitPort.listen((_) {
      if (!exitCompleter.isCompleted) {
        exitCompleter.complete();
      }
      exitPort.close();
    });
    final spawned = await Isolate.spawn<_DownloadData>(
      run,
      _DownloadData(receivePort.sendPort, url, savePath, proxy),
      onExit: exitPort.sendPort,
    );
    isolate = spawned;
    if (_stopped) {
      spawned.kill(priority: Isolate.immediate);
      return;
    }
    var total = 0;
    receivePort.listen((message) {
      if(message is SendPort){
        sendPort = message;
        if (_stopped) {
          try {
            message.send("stop");
          } catch (_) {}
          unawaited(stop());
        }
      } else if(message is DownloadingStatus){
        if (_stopped) return;
        updateInfo(message.downloadedBytes, message.totalBytes+1, message.bytesPerSecond);
        total = message.totalBytes;
      } else if(message == "finish"){
        isolate?.kill(priority: Isolate.immediate);
        isolate = null;
        updateInfo(total+1, total+1, 0);
      } else if(message is _DownloadException){
        isolate?.kill(priority: Isolate.immediate);
        isolate = null;
        LogManager.addLog(LogLevel.error, "Download", message.message);
        onError();
      }
    });
  }

  static void run(_DownloadData data) async{
    var receivePort = ReceivePort();

    final sendPort = data.port;

    sendPort.send(receivePort.sendPort);

    final url = data.url;

    final savePath = data.savePath;

    FileDownloader? task;

    receivePort.listen((message) {
      if(message == "stop"){
        task?.stop().then((value) => Isolate.current.kill());
      }
    });

    Future.sync(() async{
      task = FileDownloader(url, "$savePath/temp.zip", data.proxy);

      try {
        await for (var status in task!.start()) {
          sendPort.send(status);
        }
        await extractZipFile("$savePath/temp.zip", savePath);
        // 收集所有解压后的文件并按自然数字顺序排序，彻底修复 E 站归档第 10 页排在第 2 页前面及乱序问题
        final allFiles = Directory(savePath)
            .listSync(recursive: true)
            .whereType<File>()
            .toList()
          ..sort((a, b) => compareNatural(a.path, b.path));
        const imageExts = {
          'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'avif',
        };
        int index = 0;
        for (var entry in allFiles) {
          var name = entry.path.split(pathSep).last;
          final lower = name.toLowerCase();
          if (lower.endsWith(".zip")) {
            entry.deleteSync();
          } else if (lower.endsWith(".download") ||
              lower.endsWith(".part") ||
              lower.endsWith(".tmp")) {
            // 忽略残留临时文件，避免污染阅读页
            continue;
          } else if (!lower.contains("cover") && !name.startsWith("._")) {
            final dot = name.lastIndexOf(".");
            final ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : "";
            if (!imageExts.contains(ext)) {
              continue;
            }
            var baseName = index.toString();
            index++;
            entry.renameSync("$savePath/$baseName.$ext");
          }
        }
        sendPort.send("finish");
      }
      catch(e, s){
        sendPort.send(_DownloadException("$e\n$s"));
      }
    });
  }
}

class _DownloadData{
  final SendPort port;
  final String url;
  final String savePath;
  final String? proxy;

  const _DownloadData(this.port, this.url, this.savePath,
      this.proxy);
}

class _DownloadException{
  final String message;

  const _DownloadException(this.message);
}
