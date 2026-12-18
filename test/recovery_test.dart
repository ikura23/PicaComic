import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _gif = base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==');

class _Transfer extends DownloadingItem {
  _Transfer(String id) : super(null, null, null, id, type: DownloadType.picacg);
  _Transfer.restore(Map<String, dynamic> map)
    : super.fromMap(map, null, null, null);
  int starts = 0;
  @override
  void start() => starts++;
  @override
  void stop() {}
  @override
  String get title => id;
  @override
  String get cover => '';
  @override
  Map<String, dynamic> toMap() => toBaseMap();
  @override
  Future<Map<int, List<String>>> getLinks() async => links!;
  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async =>
      const Stream.empty();
  @override
  DownloadedItem toDownloadedItem() => throw UnimplementedError();
}

class _Flow extends DownloadingItem {
  _Flow(Completer<void> done)
    : super(
        done.complete,
        () => done.completeError('下载失败'),
        null,
        'flow',
        type: DownloadType.picacg,
      ) {
    directory = 'flow';
    links = {
      1: ['a', 'b', 'c', 'd'],
      2: ['e'],
    };
  }
  final calls = <String>[];
  final held = StreamController<DownloadProgress>();
  @override
  String get title => id;
  @override
  String get cover => '';
  @override
  Future<void> downloadCover() async {}
  @override
  Map<String, dynamic> toMap() => toBaseMap();
  @override
  Future<Map<int, List<String>>> getLinks() async => links!;
  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async {
    calls.add(link);
    if (calls.length == 1) return held.stream;
    return Stream.value(DownloadProgress(1, 1, '', '', _gif));
  }

  @override
  DownloadedItem toDownloadedItem() => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final root = Directory.systemTemp.createTempSync('pica-recovery-');
  final base = root.path;
  final db = HistoryManager();
  final downloads = DownloadManager();
  History history(String id) => History(
    HistoryType.picacg,
    DateTime.now(),
    id,
    '',
    '',
    2,
    1,
    id,
    {1, 2},
    25,
  );
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    App.dataPath = base;
    App.cachePath = base;
    appdata.settings[22] = base;
    await db.init();
    final helper = FavoriteDownloading(
      FavoriteItem(
        target: 'book',
        name: 'test',
        coverPath: '',
        author: '',
        type: FavoriteType.picacg,
        tags: [],
      ),
      () {},
      () {},
      () async {},
      'book',
    );
    final queue = [
      helper.toMap(),
      {'type': -1},
      {...helper.toMap(), 'id': 'second'},
    ];
    await File(
      '$base/newDownload.json',
    ).writeAsString(jsonEncode({'downloading': queue}));
    await downloads.init();
  });
  tearDownAll(() async {
    await db.flushPendingReadHistory();
    await downloads.flushQueue();
    await root.delete(recursive: true);
  });
  test('中间一条任务损坏时恢复前后两项并保留备份', () {
    expect(downloads.downloading.map((e) => e.id), ['book', 'second']);
    expect(
      root.listSync().where((f) => f.path.endsWith('.corrupt')),
      hasLength(1),
    );
    downloads.downloading.clear();
  });
  test('重启回到第一张坏页，后续完整页无需重下', () async {
    final job = _Transfer('sample')
      ..links = {
        1: ['a', 'b', 'c', 'd'],
        2: ['e'],
      }
      ..directory = 'sample';
    final dir = '$base/sample/1';
    await Directory(dir).create(recursive: true);
    final saved = {
      ...job.toBaseMap(),
      'index': 3,
      '_downloadedNum': 3,
      'finishedTasks': ['1:3'],
    };
    for (int i = 0; i < 4; i++) {
      await File(
        '$dir/$i.gif',
      ).writeAsBytes(i == 1 ? _gif.take(18).toList() : _gif);
    }
    final resumed = _Transfer.restore(saved);
    await resumed.reconcileSavedPages();
    expect(resumed.downloadingEp, 0);
    expect(resumed.index, 1);
    expect(resumed.downloadedPages, 1);
    expect(
      resumed.toBaseMap()['finishedTasks'],
      unorderedEquals(['1:2', '1:3']),
    );
    await File('$dir/1.gif').writeAsBytes(_gif);
    final fixed = _Transfer.restore(saved);
    await fixed.reconcileSavedPages();
    expect(fixed.downloadingEp, 1);
    expect(fixed.index, 0);
    expect(fixed.downloadedPages, 4);
    expect(fixed.toBaseMap()['finishedTasks'], isEmpty);
  });
  test('批量读取本地页跳过临时文件和空文件，缓存失效后重新定位', () async {
    final dir = Directory('$base/lookup')..createSync();
    for (int i = 0; i < 12; i++) {
      await File('$base/lookup/$i.gif').writeAsBytes(_gif);
    }
    await File('$base/lookup/13.part').writeAsBytes(_gif);
    await File('$base/lookup/14.gif').create();
    expect(await countDownloadedPages(dir), 12);
    final index = DownloadPageIndex();
    final found = await Future.wait(
      List.generate(12, (i) => index.lookup(dir, i)),
    );
    expect(found.map((f) => f.path).toSet(), hasLength(12));
    await found.first.delete();
    await expectLater(
      index.lookup(dir, 0),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      index.lookup(dir, 13),
      throwsA(isA<FileSystemException>()),
    );
    await File('$base/lookup/0.new.gif').writeAsBytes(_gif);
    expect((await index.lookup(dir, 0)).path, endsWith('0.new.gif'));
  });
  test('慢页限制预取范围，暂停后忽略旧结果，续传保留已完成页', () async {
    final prev = appdata.settings[79];
    appdata.settings[79] = '2';
    final finished = Completer<void>();
    final job = _Flow(finished);
    downloads.downloading
      ..clear()
      ..add(job);
    addTearDown(() async {
      appdata.settings[79] = prev;
      downloads.downloading.clear();
      job.pause();
      if (!job.held.isClosed) unawaited(job.held.close());
    });
    job.start();
    Future<void> waitForSecond() async {
      while (!(job.toBaseMap()['finishedTasks'] as List).contains('1:1')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    await waitForSecond().timeout(const Duration(seconds: 4));
    expect(job.calls, ['a', 'b']);
    job.pause();
    job.held.add(DownloadProgress(1, 1, '', '', _gif));
    await job.held.close();
    expect(File('$base/flow/1/0.gif').existsSync(), isFalse);
    expect(finished.isCompleted, isFalse);
    job.start();
    await finished.future.timeout(const Duration(seconds: 5));
    expect(job.calls, ['a', 'b', 'a', 'c', 'd', 'e']);
    expect(job.downloadedPages, 5);
    for (final path in ['1/0', '1/1', '1/2', '1/3', '2/0']) {
      expect(await File('$base/flow/$path.gif').readAsBytes(), _gif);
    }
  });
  test('连续翻页遇到重载和并发保存时仍能恢复最新进度', () async {
    final a = history('a');
    await db.addHistory(a);
    await db.addHistory(history('b'));
    a.page = 7;
    await db.saveReadHistory(a, false);
    await db.updateCache();
    expect(db.getRecent().first.target, 'a');
    expect(db.getRecent().first.page, 7);
    final flush = db.flushPendingReadHistory();
    a
      ..page = 15
      ..scrollOffset = .42;
    await db.saveReadHistory(a, false);
    await Future.wait([flush, db.flushPendingReadHistory()]);
    final copy = HistoryManager.create();
    await copy.init();
    expect(copy.getRecent().first.target, 'a');
    expect(copy.findSync('a')?.page, 15);
    expect(copy.findSync('a')?.scrollOffset, .42);
  });
  test('删除历史后延迟保存不会清掉删除记录', () async {
    final item = history('remove');
    await db.addHistory(item);
    await db.saveReadHistory(item, false);
    final count = await db.getTombstoneCount();
    await db.remove(item.target);
    await db.flushPendingReadHistory();
    expect(await db.getTombstoneCount(), count + 1);
    expect(db.findSync(item.target), isNull);
  });
  test('图片流中断提供可读错误，完整图片可读取', () async {
    final events = StreamController<ImageChunkEvent>();
    addTearDown(() => events.close());
    events.stream.listen((_) {});
    final broken = StreamImageProvider(() => const Stream.empty(), 'missing');
    await expectLater(broken.load(events), throwsA(isA<StateError>()));
    final valid = StreamImageProvider(
      () => Stream.value(DownloadProgress(1, 1, '', '', _gif)),
      'ok',
    );
    expect(await valid.load(events), _gif);
  });
  test('取消后排任务或不存在的任务不会重启队首', () async {
    final first = _Transfer('head');
    downloads.downloading
      ..clear()
      ..add(first)
      ..add(_Transfer('back'));
    downloads.isDownloading = true;
    downloads.cancel('missing');
    downloads.cancel('back');
    expect(downloads.downloading.single, same(first));
    expect(first.starts, 0);
    downloads.isDownloading = false;
    await downloads.flushQueue();
  });
}
