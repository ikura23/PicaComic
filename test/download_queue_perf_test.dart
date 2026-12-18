import 'dart:async';
import 'package:pica_comic/foundation/image_manager.dart' show DownloadProgress;
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _WriteCounter {
  int count = 0;

  String toJson() {
    count++;
    return 'marker';
  }
}

class _QueueItem extends DownloadingItem {
  _QueueItem(String id, this.counter)
    : super(null, null, null, id, type: DownloadType.picacg);

  final _WriteCounter counter;
  int progress = 0;

  @override
  String get title => id;

  @override
  String get cover => '';

  @override
  void start() {}

  @override
  void pause() {}

  @override
  void stop() {}

  @override
  Map<String, dynamic> toMap() => {
    ...toBaseMap(),
    'progress': progress,
    'counter': counter,
  };

  @override
  Future<Map<int, List<String>>> getLinks() async => const {};

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async =>
      const Stream.empty();

  @override
  DownloadedItem toDownloadedItem() => throw UnimplementedError();
}

class _StoppedTransfer extends _QueueItem {
  _StoppedTransfer(super.id, super.counter);

  int stops = 0;

  @override
  void stop() => stops++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DownloadManager();

  Future<Directory> tempDir() =>
      Directory.systemTemp.createTemp('pica-queue-perf-');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    manager.downloading.clear();
    manager.isDownloading = false;
  });

  tearDown(() async {
    manager.downloading.clear();
    manager.isDownloading = false;
    await manager.flushQueue();
    manager.dispose();
  });

  test('连续进度保存合并写入并落盘最新快照', () async {
    final dir = await tempDir();
    addTearDown(() => dir.delete(recursive: true));
    manager.path = dir.path;
    final counter = _WriteCounter();
    final item = _QueueItem('burst', counter);
    manager.downloading.add(item);
    manager.isDownloading = true;

    for (var i = 0; i < 80; i++) {
      item.progress = i;
      manager.pause();
    }
    await manager.flushQueue();

    expect(counter.count, lessThanOrEqualTo(2));
    final saved = jsonDecode(
      await File('${dir.path}/newDownload.json').readAsString(),
    );
    expect(saved['downloading'], hasLength(1));
    expect(saved['downloading'][0]['progress'], 79);
    final leftovers = await dir
        .list()
        .where((entity) => entity.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('暂停后连续取消不会让旧快照覆盖最新空队列', () async {
    final dir = await tempDir();
    addTearDown(() => dir.delete(recursive: true));
    manager.path = dir.path;
    final counter = _WriteCounter();
    final head = _StoppedTransfer('head', counter);
    final tail = _StoppedTransfer('tail', counter);
    manager.downloading.addAll([head, tail]);
    manager.isDownloading = true;

    for (var i = 0; i < 40; i++) {
      head.progress = i;
      manager.pause();
    }
    manager.cancel('head');
    expect(manager.downloading.single, same(tail));
    manager.cancel('tail');

    expect(head.stops, 1);
    expect(tail.stops, 1);
    expect(manager.downloading, isEmpty);
    expect(manager.isDownloading, isFalse);
    await manager.flushQueue();

    final saved = jsonDecode(
      await File('${dir.path}/newDownload.json').readAsString(),
    );
    expect(saved['downloading'], isEmpty);
    final leftovers = await dir
        .list()
        .where((entity) => entity.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('单次队列写入失败后后续保存仍能落盘', () async {
    final dir = await tempDir();
    addTearDown(() => dir.delete(recursive: true));
    manager.path = dir.path;
    final counter = _WriteCounter();
    final item = _QueueItem('recover-save', counter);
    manager.downloading.add(item);
    manager.isDownloading = true;
    final blocked = Directory('${dir.path}/newDownload.json');
    await blocked.create();

    manager.pause();
    await manager.flushQueue();
    expect(blocked.existsSync(), isTrue);
    expect(File('${dir.path}/newDownload.json.tmp').existsSync(), isFalse);

    await blocked.delete();
    item.progress = 7;
    manager.isDownloading = true;
    manager.pause();
    await manager.flushQueue();

    final saved = jsonDecode(
      await File('${dir.path}/newDownload.json').readAsString(),
    );
    expect(saved['downloading'], hasLength(1));
    expect(saved['downloading'][0]['progress'], 7);
  });

  test('损坏队列保留原始字节备份后重建可读队列', () async {
    final dir = await tempDir();
    final previousPath = appdata.settings[22];
    addTearDown(() async {
      manager.dispose();
      appdata.settings[22] = previousPath;
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    appdata.settings[22] = dir.path;
    final corrupt = <int>[0xff, 0xfe, 0x7b, 0x22, 0xc3, 0x28];
    final queueFile = File('${dir.path}/newDownload.json');
    await queueFile.writeAsBytes(corrupt);

    await manager.init();
    expect(manager.downloading, isEmpty);
    final backups = dir
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.corrupt'))
        .toList();
    expect(backups, hasLength(1));
    expect(await backups.single.readAsBytes(), corrupt);
    final rebuilt = jsonDecode(await queueFile.readAsString());
    expect(rebuilt, {'downloading': <dynamic>[]});
  });
}
