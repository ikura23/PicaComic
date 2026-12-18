import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/network/res.dart';

final _gif = base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==');

JmComicInfo _comic() => JmComicInfo(
  '离线测试',
  '123',
  const ['作者'],
  '',
  0,
  0,
  {1: 'chapter-1'},
  const [],
  const [],
  const [],
  const [],
  false,
  false,
  0,
  const ['第1话'],
);

Stream<DownloadProgress> _imageStream(String url) =>
    Stream<DownloadProgress>.value(
      DownloadProgress(_gif.length, _gif.length, url, '', _gif),
    );

Stream<DownloadProgress> _failingStream(Completer<void> trigger) async* {
  await trigger.future;
  throw Exception('offline injected failure');
}

JmDownloadingItem _newJob({
  required String id,
  required List<String> pages,
  required JmImageStreamLoader imageLoader,
  required String directory,
  JmChapterLoader? chapterLoader,
  void Function()? onFinish,
  void Function()? onError,
  Future<void> Function()? updateInfo,
}) {
  final job = JmDownloadingItem(
    _comic(),
    const [0],
    onFinish,
    onError,
    updateInfo,
    id,
    chapterLoader: chapterLoader ?? (_) async => Res<List<String>>(pages),
    imageLoader: imageLoader,
    coverLoader: (_) async => _gif,
  );
  job.directory = directory;
  return job;
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('等待下载状态超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  final downloads = DownloadManager();
  String? previousParallel;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-jm-retry-');
    downloads.path = root.path;
    downloads.downloading.clear();
    downloads.isDownloading = false;
    previousParallel = appdata.settings[79];
    appdata.settings[79] = '4';
  });

  tearDown(() async {
    for (final item in downloads.downloading.toList()) {
      item.pause();
    }
    downloads.downloading.clear();
    downloads.isDownloading = false;
    await downloads.flushQueue();
    appdata.settings[79] = previousParallel ?? '6';
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('失败页按退避重试后成功并保存进度', () async {
    final counts = <String, int>{};
    final snapshots = <Map<String, dynamic>>[];
    final finished = Completer<void>();
    var errors = 0;
    late final JmDownloadingItem job;
    job = _newJob(
      id: 'jm-retry',
      pages: const ['https://offline.invalid/1/0.jpg'],
      directory: 'retry',
      updateInfo: () async {
        snapshots.add(job.toMap());
      },
      onFinish: () {
        if (!finished.isCompleted) finished.complete();
      },
      onError: () {
        errors++;
      },
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        counts[pictureName] = (counts[pictureName] ?? 0) + 1;
        if (counts[pictureName] == 1) {
          throw Exception('offline injected failure');
        }
        return _imageStream(url);
      },
    );
    downloads.downloading.add(job);

    job.start();
    await finished.future.timeout(const Duration(seconds: 5));

    expect(counts['0'], 2);
    expect(errors, 0);
    expect(job.downloadedPages, 1);
    expect(
      await File('${root.path}/retry/1/0.gif').readAsBytes(),
      _gif,
    );
    expect(snapshots, isNotEmpty);
    expect(snapshots.last['_downloadedNum'], 1);
    expect(snapshots.last['_downloadingEp'], 1);
    expect(snapshots.last['index'], 0);
  });

  test('失败页重试时不重下已预取成功的后续页', () async {
    final counts = <String, int>{};
    final failTrigger = Completer<void>();
    final finished = Completer<void>();
    var errors = 0;
    final job = _newJob(
      id: 'jm-prefetch',
      pages: const [
        'https://offline.invalid/1/0.jpg',
        'https://offline.invalid/1/1.jpg',
        'https://offline.invalid/1/2.jpg',
      ],
      directory: 'prefetch',
      onFinish: () {
        if (!finished.isCompleted) finished.complete();
      },
      onError: () {
        errors++;
      },
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        counts[pictureName] = (counts[pictureName] ?? 0) + 1;
        if (pictureName == '1' && counts[pictureName] == 1) {
          return _failingStream(failTrigger);
        }
        return _imageStream(url);
      },
    );
    downloads.downloading.add(job);

    job.start();
    await _waitFor(() {
      final finishedTasks = job.toBaseMap()['finishedTasks'] as List;
      return finishedTasks.contains('1:2');
    });
    failTrigger.complete();
    await finished.future.timeout(const Duration(seconds: 5));

    expect(counts['0'], 1);
    expect(counts['1'], 2);
    expect(counts['2'], 1);
    expect(errors, 0);
    expect(job.downloadedPages, 3);
    for (var i = 0; i < 3; i++) {
      expect(
        await File('${root.path}/prefetch/1/$i.gif').readAsBytes(),
        _gif,
      );
    }
  });

  test('手动暂停取消待执行的重试退避', () async {
    final counts = <String, int>{};
    var errors = 0;
    final job = _newJob(
      id: 'jm-pause',
      pages: const ['https://offline.invalid/1/0.jpg'],
      directory: 'pause',
      onError: () {
        errors++;
      },
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        counts[pictureName] = (counts[pictureName] ?? 0) + 1;
        throw Exception('offline injected failure');
      },
    );
    downloads.downloading.add(job);

    job.start();
    await _waitFor(() => counts['0'] == 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final runBeforePause = job.runKey;
    downloads.pause();
    expect(job.isRunActive(runBeforePause), isFalse);
    expect(job.isRunActive(job.runKey), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(counts['0'], 1);
    expect(errors, 0);
    expect(job.downloadedPages, 0);
  });

  test('手动停止取消重试退避并清理目录', () async {
    final counts = <String, int>{};
    var errors = 0;
    var finished = 0;
    final job = _newJob(
      id: 'jm-stop',
      pages: const ['https://offline.invalid/1/0.jpg'],
      directory: 'stop',
      onFinish: () {
        finished++;
      },
      onError: () {
        errors++;
      },
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        counts[pictureName] = (counts[pictureName] ?? 0) + 1;
        throw Exception('offline injected failure');
      },
    );
    downloads.downloading.add(job);

    job.start();
    await _waitFor(() => counts['0'] == 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final runBeforeStop = job.runKey;
    downloads.cancel(job.id);
    expect(job.isRunActive(runBeforeStop), isFalse);
    expect(downloads.downloading, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(counts['0'], 1);
    expect(errors, 0);
    expect(finished, 0);
    expect(Directory('${root.path}/stop').existsSync(), isFalse);
    await downloads.flushQueue();
  });

  test('重试耗尽后上报错误且不再继续尝试', () async {
    final counts = <String, int>{};
    final exhausted = Completer<void>();
    var errors = 0;
    var finished = 0;
    final job = _newJob(
      id: 'jm-exhaust',
      pages: const ['https://offline.invalid/1/0.jpg'],
      directory: 'exhaust',
      onFinish: () {
        finished++;
      },
      onError: () {
        errors++;
        if (!exhausted.isCompleted) exhausted.complete();
      },
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        counts[pictureName] = (counts[pictureName] ?? 0) + 1;
        throw Exception('offline injected failure');
      },
    );
    downloads.downloading.add(job);

    job.start();
    await exhausted.future.timeout(const Duration(seconds: 8));

    expect(counts['0'], 5);
    expect(errors, 1);
    expect(finished, 0);
    expect(job.downloadedPages, 0);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(counts['0'], 5);
    expect(errors, 1);
  });

  test('进度写入队列文件并可恢复续传跳过已完成页', () async {
    final firstCounts = <String, int>{};
    final failTrigger = Completer<void>();
    final firstProgress = Completer<void>();
    late final JmDownloadingItem job;
    job = _newJob(
      id: 'jm-progress',
      pages: const [
        'https://offline.invalid/1/0.jpg',
        'https://offline.invalid/1/1.jpg',
      ],
      directory: 'progress',
      updateInfo: () async {
        final map = job.toMap();
        if (map['_downloadedNum'] == 1 &&
            map['index'] == 1 &&
            !firstProgress.isCompleted) {
          firstProgress.complete();
        }
      },
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        firstCounts[pictureName] = (firstCounts[pictureName] ?? 0) + 1;
        if (pictureName == '1') return _failingStream(failTrigger);
        return _imageStream(url);
      },
    );
    downloads.downloading.add(job);

    job.start();
    await firstProgress.future.timeout(const Duration(seconds: 4));
    expect(firstCounts['0'], 1);
    failTrigger.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    downloads.pause();
    await downloads.flushQueue();

    final queueFile = File('${root.path}/newDownload.json');
    expect(await queueFile.exists(), isTrue);
    final queue =
        jsonDecode(await queueFile.readAsString()) as Map<String, dynamic>;
    final items = queue['downloading'] as List;
    final saved = Map<String, dynamic>.from(
      items.firstWhere((e) => (e as Map)['id'] == 'jm-progress') as Map,
    );
    expect(saved['_downloadedNum'], 1);
    expect(saved['index'], 1);
    expect(saved['directory'], 'progress');
    expect((saved['links'] as Map)['1'], hasLength(2));
    expect(
      await File('${root.path}/progress/1/0.gif').readAsBytes(),
      _gif,
    );

    downloads.downloading.clear();
    final restoredCounts = <String, int>{};
    final restoredFinished = Completer<void>();
    var restoredErrors = 0;
    final restored = JmDownloadingItem.fromMap(
      saved,
      () {
        if (!restoredFinished.isCompleted) restoredFinished.complete();
      },
      () {
        restoredErrors++;
      },
      () async {},
      'jm-progress',
      chapterLoader: (_) async => throw StateError('恢复时不应重新请求章节'),
      imageLoader: (url, epsId, scrambleId, pictureName) async {
        restoredCounts[pictureName] =
            (restoredCounts[pictureName] ?? 0) + 1;
        return _imageStream(url);
      },
      coverLoader: (_) async => _gif,
    );
    downloads.downloading.add(restored);

    restored.start();
    await restoredFinished.future.timeout(const Duration(seconds: 5));

    expect(restoredErrors, 0);
    expect(restoredCounts['0'], isNull);
    expect(restoredCounts['1'], 1);
    expect(restored.downloadedPages, 2);
    expect(
      await File('${root.path}/progress/1/1.gif').readAsBytes(),
      _gif,
    );
  });
}
