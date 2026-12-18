import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/res.dart';

final _gif = base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==');

const _sourceKey = 'jm-script-test';

ComicInfoData _comic({
  ComicChapters chapters = const ComicChapters({'ep-1': '第1话'}),
}) =>
    ComicInfoData(
      '脚本源测试漫画',
      null,
      'https://offline.invalid/cover.jpg',
      null,
      const {},
      chapters,
      null,
      null,
      0,
      null,
      _sourceKey,
      '123456',
    );

Stream<DownloadProgress> _imageStream(String url) =>
    Stream<DownloadProgress>.value(
      DownloadProgress(_gif.length, _gif.length, url, '', _gif),
    );

Stream<DownloadProgress> _failingStream(Completer<void> trigger) async* {
  await trigger.future;
  throw Exception('expired script image link');
}

class _ScriptJob extends CustomDownloadingItem {
  _ScriptJob(
    ComicInfoData comic,
    List<int> eps, {
    required String id,
    required Future<Stream<DownloadProgress>> Function(String link) onImage,
    Future<void> Function()? onStartHook,
    void Function()? onFinish,
    void Function()? onError,
    Future<void> Function()? updateInfo,
  })  : _onImage = onImage,
        _onStartHook = onStartHook,
        super(comic, eps, onFinish, onError, updateInfo, id);

  final Future<Stream<DownloadProgress>> Function(String link) _onImage;
  final Future<void> Function()? _onStartHook;
  final Map<String, int> imageCalls = {};

  @override
  Future<void> downloadCover() async {}

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async {
    imageCalls[link] = (imageCalls[link] ?? 0) + 1;
    return _onImage(link);
  }

  @override
  Future<void> onStart() async {
    await _onStartHook?.call();
    await super.onStart();
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('等待脚本源下载状态超时');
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
    root = await Directory.systemTemp.createTemp('pica-jm-script-retry-');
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

  void registerSource(
      Future<Res<List<String>>> Function(String id, String? ep) loader) {
    final saved = List<ComicSource>.from(ComicSource.sources);
    addTearDown(() {
      ComicSource.sources
        ..clear()
        ..addAll(saved);
    });
    ComicSource.registerOrReplaceSource(ComicSource.named(
      name: 'JM脚本源测试',
      key: _sourceKey,
      filePath: '/tmp/jm-script-test.js',
      loadComicPages: loader,
    ));
  }

  test('脚本源图片失败后刷新失效链接并完成，不沿用旧链接', () async {
    registerSource((id, ep) async {
      final call = _scriptPageLoads = _scriptPageLoads + 1;
      return Res<List<String>>(call == 1
          ? const [
              'https://stale.invalid/1/0.jpg',
              'https://stale.invalid/1/1.jpg',
            ]
          : const [
              'https://fresh.invalid/1/0.jpg',
              'https://fresh.invalid/1/1.jpg',
            ]);
    });
    _scriptPageLoads = 0;
    final finished = Completer<void>();
    var errors = 0;
    final job = _ScriptJob(
      _comic(),
      const [0],
      id: 'jm-script-refresh',
      onFinish: () {
        if (!finished.isCompleted) finished.complete();
      },
      onError: () => errors++,
      onImage: (link) async {
        if (link.contains('stale')) {
          throw Exception('expired script image link');
        }
        return _imageStream(link);
      },
    )..directory = 'refresh';
    downloads.downloading.add(job);

    job.start();
    await finished.future.timeout(const Duration(seconds: 5));

    expect(_scriptPageLoads, 2);
    expect(errors, 0);
    expect(job.imageCalls['https://stale.invalid/1/0.jpg'], 1);
    expect(job.imageCalls['https://fresh.invalid/1/0.jpg'], 1);
    expect(job.imageCalls['https://fresh.invalid/1/1.jpg'], 1);
    expect(job.downloadedPages, 2);
    for (var i = 0; i < 2; i++) {
      expect(
        await File('${root.path}/refresh/1/$i.gif').readAsBytes(),
        _gif,
      );
    }
  });

  test('脚本源刷新链接重试时不重复下载已预取的有效页', () async {
    registerSource((id, ep) async {
      final call = _scriptPageLoads = _scriptPageLoads + 1;
      return Res<List<String>>(call == 1
          ? const [
              'https://old.invalid/1/0.jpg',
              'https://old.invalid/1/1.jpg',
              'https://old.invalid/1/2.jpg',
            ]
          : const [
              'https://new.invalid/1/0.jpg',
              'https://new.invalid/1/1.jpg',
              'https://new.invalid/1/2.jpg',
            ]);
    });
    _scriptPageLoads = 0;
    final failTrigger = Completer<void>();
    final releaseFirst = Completer<void>();
    addTearDown(() {
      if (!releaseFirst.isCompleted) releaseFirst.complete();
      if (!failTrigger.isCompleted) failTrigger.complete();
    });
    final finished = Completer<void>();
    var errors = 0;
    final job = _ScriptJob(
      _comic(),
      const [0],
      id: 'jm-script-prefetch',
      onFinish: () {
        if (!finished.isCompleted) finished.complete();
      },
      onError: () => errors++,
      onImage: (link) async {
        if (link == 'https://old.invalid/1/1.jpg') {
          return _failingStream(failTrigger);
        }
        // 保持首张在途，让后页先失败、尾页先落盘。
        if (link == 'https://old.invalid/1/0.jpg') {
          return Stream.fromFuture(releaseFirst.future.then(
            (_) => DownloadProgress(_gif.length, _gif.length, link, '', _gif),
          ));
        }
        return _imageStream(link);
      },
    )..directory = 'prefetch';
    downloads.downloading.add(job);

    job.start();
    await _waitFor(() {
      final finishedTasks = job.toBaseMap()['finishedTasks'] as List;
      return finishedTasks.contains('1:2');
    });
    failTrigger.complete();
    await Future<void>.delayed(Duration.zero);
    releaseFirst.complete();
    await finished.future.timeout(const Duration(seconds: 5));

    expect(_scriptPageLoads, 2);
    expect(errors, 0);
    expect(job.imageCalls['https://old.invalid/1/0.jpg'], 1);
    expect(job.imageCalls['https://old.invalid/1/1.jpg'], 1);
    expect(job.imageCalls['https://old.invalid/1/2.jpg'], 1);
    expect(job.imageCalls['https://new.invalid/1/1.jpg'], 1);
    expect(job.imageCalls.containsKey('https://new.invalid/1/0.jpg'), isFalse);
    expect(job.imageCalls.containsKey('https://new.invalid/1/2.jpg'), isFalse);
    expect(job.downloadedPages, 3);
    for (var i = 0; i < 3; i++) {
      expect(
        await File('${root.path}/prefetch/1/$i.gif').readAsBytes(),
        _gif,
      );
    }
  });

  test('脚本源 onStart 被暂停中断后不会自动重试', () async {
    registerSource((id, ep) async =>
        const Res<List<String>>(['https://offline.invalid/1/0.jpg']));
    _scriptPageLoads = 0;
    final entered = Completer<void>();
    final gate = Completer<void>();
    var errors = 0;
    final job = _ScriptJob(
      _comic(),
      const [0],
      id: 'jm-script-onstart-pause',
      onStartHook: () async {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
        throw Exception('onStart interrupted');
      },
      onError: () => errors++,
      onImage: (link) async => _imageStream(link),
    )..directory = 'onstart';
    downloads.downloading.add(job);

    job.start();
    await entered.future.timeout(const Duration(seconds: 3));
    final runBeforePause = job.runKey;
    job.pause();
    expect(job.isRunActive(runBeforePause), isFalse);
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(_scriptPageLoads, 0);
    expect(job.imageCalls, isEmpty);
    expect(errors, 0);
    expect(job.runKey, isNot(runBeforePause));
    expect(job.downloadedPages, 0);
  });

  test('脚本源章节加载失败退避期间暂停后取消后续请求', () async {
    registerSource((id, ep) async {
      _scriptPageLoads++;
      throw Exception('chapter request failed');
    });
    _scriptPageLoads = 0;
    var errors = 0;
    final job = _ScriptJob(
      _comic(),
      const [0],
      id: 'jm-script-chapter-pause',
      onError: () => errors++,
      onImage: (link) async => _imageStream(link),
    )..directory = 'chapter-pause';
    downloads.downloading.add(job);

    job.start();
    await _waitFor(() => _scriptPageLoads == 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final runBeforePause = job.runKey;
    job.pause();
    expect(job.isRunActive(runBeforePause), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(_scriptPageLoads, 1);
    expect(job.imageCalls, isEmpty);
    expect(errors, 0);
    expect(job.isRunActive(runBeforePause), isFalse);
  });

  test('脚本源失败重试耗尽后上报错误且不会死循环', () async {
    registerSource((id, ep) async {
      _scriptPageLoads++;
      return const Res<List<String>>(['https://expired.invalid/1/0.jpg']);
    });
    _scriptPageLoads = 0;
    final exhausted = Completer<void>();
    var errors = 0;
    final job = _ScriptJob(
      _comic(),
      const [0],
      id: 'jm-script-exhaust',
      onError: () {
        errors++;
        if (!exhausted.isCompleted) exhausted.complete();
      },
      onImage: (link) async => throw Exception('expired script image link'),
    )..directory = 'exhaust';
    downloads.downloading.add(job);

    job.start();
    await exhausted.future.timeout(const Duration(seconds: 8));

    expect(job.imageCalls['https://expired.invalid/1/0.jpg'], 5);
    expect(_scriptPageLoads, 5);
    expect(errors, 1);
    expect(job.downloadedPages, 0);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(job.imageCalls['https://expired.invalid/1/0.jpg'], 5);
    expect(_scriptPageLoads, 5);
    expect(errors, 1);
  });

  test('脚本源多章节乱序完成时仍按请求章节顺序返回链接', () async {
    final gates = <String, Completer<void>>{
      'ep-1': Completer<void>(),
      'ep-2': Completer<void>(),
      'ep-3': Completer<void>(),
    };
    var entered = 0;
    registerSource((id, ep) async {
      entered++;
      await gates[ep]!.future;
      return Res<List<String>>([
        'https://offline.invalid/$ep/0.jpg',
        'https://offline.invalid/$ep/1.jpg',
      ]);
    });
    final job = _ScriptJob(
      _comic(
        chapters: const ComicChapters({
          'ep-1': '第1话',
          'ep-2': '第2话',
          'ep-3': '第3话',
        }),
      ),
      const [0, 1, 2],
      id: 'jm-script-order',
      onImage: (link) async => _imageStream(link),
    )..directory = 'order';

    final linksFuture = job.getLinks();
    await _waitFor(() => entered == 3);
    gates['ep-3']!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gates['ep-2']!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gates['ep-1']!.complete();
    final links = await linksFuture.timeout(const Duration(seconds: 5));

    expect(links.keys.toList(), [1, 2, 3]);
    for (final ep in ['ep-1', 'ep-2', 'ep-3']) {
      final slot = int.parse(ep.split('-').last);
      expect(links[slot], [
        'https://offline.invalid/$ep/0.jpg',
        'https://offline.invalid/$ep/1.jpg',
      ]);
    }
  });
}

var _scriptPageLoads = 0;
