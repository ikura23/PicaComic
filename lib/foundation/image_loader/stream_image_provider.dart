import 'dart:async' show Future, StreamController;
import 'dart:collection';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../image_manager.dart';
import 'base_image_provider.dart';

/// Function which is called after loading the image failed.
typedef ErrorListener = void Function();

class StreamImageProvider
    extends BaseImageProvider<StreamImageProvider> {

  /// Image provider with [Stream<DownloadProgress>].
  const StreamImageProvider(this.streamBuilder, this.key);

  final Stream<DownloadProgress> Function() streamBuilder;

  @override
  final String key;

  /// 已落盘文件路径的轻量 LRU 索引，最多保留 [maxResolvedFilePathCount] 条。
  static final LinkedHashMap<String, String> _resolvedFilePaths =
      LinkedHashMap<String, String>();

  static const int maxResolvedFilePathCount = 256;

  /// 查询某个图片 key 对应的已落盘路径。
  ///
  /// 命中时会把该条目移动到 LRU 末尾；若路径为空或文件已不存在则返回 null。
  static String? lookupResolvedFilePath(String key) {
    final path = _resolvedFilePaths.remove(key);
    if (path == null || path.isEmpty) {
      return null;
    }
    if (!File(path).existsSync()) {
      return null;
    }
    _resolvedFilePaths[key] = path;
    return path;
  }

  /// 记录某个图片 key 对应的已落盘路径，并淘汰最旧条目。
  static void recordResolvedFilePath(String key, String path) {
    if (path.isEmpty) {
      return;
    }
    _resolvedFilePaths.remove(key);
    _resolvedFilePaths[key] = path;
    while (_resolvedFilePaths.length > maxResolvedFilePathCount) {
      _resolvedFilePaths.remove(_resolvedFilePaths.keys.first);
    }
  }

  /// 清空内存中的路径索引，不删除磁盘文件。
  static void forgetResolvedFilePath(String key) {
    _resolvedFilePaths.remove(key);
  }

  static void clearResolvedFilePaths() => _resolvedFilePaths.clear();

  @override
  Future<Uint8List> load(StreamController<ImageChunkEvent> chunkEvents) async{
    chunkEvents.add(const ImageChunkEvent(
        cumulativeBytesLoaded: 0,
        expectedTotalBytes: 100)
    );
    DownloadProgress? finishProgress;

    await for (var progress in streamBuilder()) {
      if (progress.currentBytes == progress.expectedBytes) {
        finishProgress = progress;
      }
      chunkEvents.add(ImageChunkEvent(
          cumulativeBytesLoaded: progress.currentBytes,
          expectedTotalBytes:
              progress.expectedBytes > 0 ? progress.expectedBytes : null)
      );
    }

    if (finishProgress == null) {
      throw StateError('图片未下载完成，请重试');
    }

    if (finishProgress.savePath.isNotEmpty &&
        File(finishProgress.savePath).existsSync()) {
      recordResolvedFilePath(key, finishProgress.savePath);
    }

    if(finishProgress.data != null && finishProgress.data!.isNotEmpty){
      return finishProgress.data!;
    }

    if(finishProgress.savePath.isEmpty) {
      throw StateError('图片内容为空，请重试');
    }

    var file = finishProgress.getFile();
    if (file.path.isNotEmpty) {
      recordResolvedFilePath(key, file.path);
    }
    final data = await file.readAsBytes();
    if(data.isEmpty) {
      throw StateError('图片文件为空，请重试');
    }
    return data;
  }

  @override
  Future<StreamImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }
}
