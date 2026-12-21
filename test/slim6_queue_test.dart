// 第六批离线回归：下载队列重试、手动暂停/取消、恢复与持久化顺序。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_manager.dart'
    show DownloadProgress;
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slim_fixtures_io.dart';

class _QueueTask extends DownloadingItem {
  _QueueTask(
    String id, {
    this.retryDelayValue = const Duration(milliseconds: 120),
    this.fail = false,
    this.onErrorCallback,
  }) : super(null, onErrorCallback, null, id, type: DownloadType.picacg);

  final Duration retryDelayValue;
  final void Function()? onErrorCallback;
  bool fail;
  int starts = 0;
  int pauses = 0;
  int stops = 0;
  final List<int> retryAttempts = <int>[];

  @override
  Duration retryDelay(int attempt) {
    retryAttempts.add(attempt);
    return retryDelayValue;
  }

  @override
  void start() {
    starts++;
    if (fail) unawaited(retry());
  }

  @override
  void pause() {
    pauses++;
    super.pause();
  }

  @override
  void stop() {
    stops++;
    super.stop();
  }

  @override
  String get title => id;

  @override
  String get cover => '';

  @override
  Map<String, dynamic> toMap() => toBaseMap();

  @override
  Future<Map<int, List<String>>> getLinks() async => const {};

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async =>
      const Stream.empty();

  @override
  DownloadedItem toDownloadedItem() => throw UnimplementedError();
}

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('等待离线队列条件超时');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DownloadManager();
  late Directory temp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await manager.flushQueue();
    manager.dispose();
    manager.downloading.clear();
    manager.isDownloading = false;
    temp = createBuildTemp('pica-slim6-queue-');
    manager.path = temp.path;
  });

  tearDown(() async {
    await manager.flushQueue();
    manager.dispose();
    manager.downloading.clear();
    manager.isDownloading = false;
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('手动暂停取消重试退避，恢复时只启动队首一次', () async {
    final head = _QueueTask('retry-head', fail: true);
    final tail = _QueueTask('tail');
    manager.downloading.addAll([head, tail]);

    manager.start();
    expect(manager.isDownloading, isTrue);
    expect(head.starts, 1);
    expect(tail.starts, 0);

    manager.pause();
    expect(manager.isDownloading, isFalse);
    expect(head.pauses, 1);
    await manager.flushQueue();
    final paused = jsonDecode(
      await File('${temp.path}/newDownload.json').readAsString(),
    ) as Map<String, dynamic>;
    expect(
      (paused['downloading'] as List).map((item) => (item as Map)['id']),
      ['retry-head', 'tail'],
    );

    await Future<void>.delayed(const Duration(milliseconds: 180));
    expect(head.starts, 1);

    head.fail = false;
    manager.start();
    expect(manager.isDownloading, isTrue);
    expect(head.starts, 2);
    expect(tail.starts, 0);
    manager.start();
    expect(head.starts, 2);

    manager.pause();
    expect(head.pauses, 2);
    await manager.flushQueue();
  });

  test('取消队首推进下一项，非队首和尾项不误重启', () async {
    final head = _QueueTask('head');
    final middle = _QueueTask('middle');
    final tail = _QueueTask('tail');
    manager.downloading.addAll([head, middle, tail]);
    manager.isDownloading = true;

    manager.cancel('missing');
    expect(
      manager.downloading.map((item) => item.id),
      ['head', 'middle', 'tail'],
    );
    expect(manager.isDownloading, isTrue);

    manager.cancel('middle');
    expect(middle.stops, 1);
    expect(head.starts, 0);
    expect(tail.starts, 0);
    expect(manager.downloading.map((item) => item.id), ['head', 'tail']);
    expect(manager.isDownloading, isTrue);

    manager.cancel('head');
    expect(head.stops, 1);
    expect(tail.starts, 1);
    expect(manager.downloading.single, same(tail));
    expect(manager.isDownloading, isTrue);

    manager.cancel('tail');
    expect(tail.stops, 1);
    expect(manager.downloading, isEmpty);
    expect(manager.isDownloading, isFalse);
    await manager.flushQueue();

    final saved = jsonDecode(
      await File('${temp.path}/newDownload.json').readAsString(),
    ) as Map<String, dynamic>;
    expect(saved['downloading'], isEmpty);
  });

  test('启动对已运行和空队列保持幂等，暂停后恢复队首', () async {
    manager.start();
    expect(manager.isDownloading, isFalse);

    final head = _QueueTask('head');
    manager.downloading.add(head);
    manager.isDownloading = true;
    manager.start();
    expect(head.starts, 0);

    manager.pause();
    expect(head.pauses, 1);
    expect(manager.isDownloading, isFalse);
    manager.start();
    expect(manager.isDownloading, isTrue);
    expect(head.starts, 1);
    manager.start();
    expect(head.starts, 1);

    manager.pause();
    expect(head.pauses, 2);
    await manager.flushQueue();
  });

  test('重试耗尽只上报一次错误且不再续试', () async {
    var errors = 0;
    final job = _QueueTask(
      'exhaust',
      fail: true,
      retryDelayValue: const Duration(milliseconds: 1),
      onErrorCallback: () => errors++,
    );
    manager.downloading.add(job);
    manager.start();
    await _waitFor(() => errors == 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(job.starts, 5);
    expect(errors, 1);
    expect(job.retryAttempts, [1, 2, 3, 4]);
    manager.pause();
    await manager.flushQueue();
  });
}
