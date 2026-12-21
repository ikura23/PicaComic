// 26121721 数据安全第八批：入库提交边界取消、旧记录保留与旧章节保护。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_manager.dart'
    show DownloadProgress;
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/slim_fixtures_io.dart';

class _QueueTask extends DownloadingItem {
  _QueueTask(
    String id, {
    required String directoryName,
    Map<int, List<String>>? pageLinks,
    this.onToDownloadedItem,
    this.downloadedItem,
  }) : super(null, null, null, id, type: DownloadType.picacg) {
    directory = directoryName;
    links = pageLinks;
  }

  final Future<DownloadedItem> Function()? onToDownloadedItem;
  final DownloadedItem? downloadedItem;

  int starts = 0;
  int pauses = 0;
  int stops = 0;
  int toDownloadedCalls = 0;

  @override
  void start() {
    starts++;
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
  Future<DownloadedItem> toDownloadedItem() {
    toDownloadedCalls++;
    final handler = onToDownloadedItem;
    if (handler != null) return handler();
    return Future<DownloadedItem>.value(downloadedItem!);
  }

  @override
  String get title => id;

  @override
  String get cover => '';

  @override
  Map<String, dynamic> toMap() => toBaseMap();

  @override
  Future<Map<int, List<String>>> getLinks() async => links ?? const {};

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async =>
      const Stream.empty();
}

CustomDownloadedItem _downloadedItem(
  String id,
  String name,
  List<int> downloadedEps,
) =>
    CustomDownloadedItem(
      1.5,
      downloadedEps,
      null,
      id,
      name,
      'Author',
      const ['Tag'],
      'picacg',
      'PicACG',
      '',
      'comic-$id',
      null,
      const [],
    );

Map<String, Object?> _row(String title, String id, String directory,
        String json, int time) =>
    <String, Object?>{
      'id': id,
      'title': title,
      'subtitle': 'Author',
      'time': time,
      'directory': directory,
      'size': 1.5,
      'json': json,
    };

void _createDownloadDb(Directory library, List<Map<String, Object?>> rows) {
  final db = sqlite3.open('${library.path}${Platform.pathSeparator}download.db');
  try {
    db.execute('''
      create table if not exists download (
        id text primary key,
        title text,
        subtitle text,
        time int,
        directory text,
        size int,
        json text
      )
    ''');
    for (final row in rows) {
      db.execute(
        'insert or replace into download values (?,?,?,?,?,?,?)',
        [
          row['id'],
          row['title'],
          row['subtitle'],
          row['time'],
          row['directory'],
          row['size'],
          row['json'],
        ],
      );
    }
  } finally {
    db.dispose();
  }
}

List<Map<String, Object?>> _readDownloadRows(Directory library) {
  final db = sqlite3.open('${library.path}${Platform.pathSeparator}download.db');
  try {
    return db
        .select(
          'select id, title, subtitle, time, directory, size, json '
          'from download order by id',
        )
        .map(
          (row) => <String, Object?>{
            'id': row['id'],
            'title': row['title'],
            'subtitle': row['subtitle'],
            'time': row['time'],
            'directory': row['directory'],
            'size': row['size'],
            'json': row['json'],
          },
        )
        .toList();
  } finally {
    db.dispose();
  }
}

Future<void> _writePage(String path, String content) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(content, flush: true);
}

Future<List<String>> _savedQueueIds(Directory library) async {
  final saved = jsonDecode(
    await File('${library.path}/newDownload.json').readAsString(),
  ) as Map<String, dynamic>;
  return (saved['downloading'] as List)
      .map((item) => (item as Map)['id'] as String)
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DownloadManager();
  late Directory appRoot;
  late Directory library;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    appRoot = createBuildTemp('pica-safety8-queue-app-');
    App.dataPath = App.cachePath = appRoot.path;
  });

  tearDownAll(() async {
    if (await appRoot.exists()) await appRoot.delete(recursive: true);
  });

  setUp(() async {
    await manager.flushQueue();
    manager.dispose();
    manager.downloading.clear();
    manager.isDownloading = false;
    manager.setPathHealth(DownloadPathHealth.ready);
    appdata.settings[22] = '';
    library = createBuildTemp('pica-safety8-queue-lib-');
    appdata.settings[22] = library.path;
  });

  tearDown(() async {
    await manager.flushQueue();
    manager.dispose();
    manager.downloading.clear();
    manager.isDownloading = false;
    manager.setPathHealth(DownloadPathHealth.ready);
    appdata.settings[22] = '';
    if (await library.exists()) await library.delete(recursive: true);
  });

  test('入库写入期间取消不残留幽灵记录，旧记录不存在时删除目录并推进下一项', () async {
    await manager.init();
    final head = _QueueTask(
      'ghost-head',
      directoryName: 'ghost-dir',
      pageLinks: {
        1: ['a'],
        2: ['b'],
      },
      downloadedItem: _downloadedItem('ghost-head', 'Ghost', [0, 1]),
    );
    final tail = _QueueTask('tail-task', directoryName: 'tail-dir');
    await _writePage('${library.path}/ghost-dir/1/0.jpg', 'old');
    await _writePage('${library.path}/ghost-dir/2/0.jpg', 'new');
    manager.downloading.addAll([head, tail]);
    manager.isDownloading = true;

    final blocked = Completer<void>();
    final entered = Completer<void>();
    final gate = DatabaseGateway.instance.runExclusive(() async {
      entered.complete();
      await blocked.future;
    });
    await entered.future;

    late final Future<void> finishing;
    int callsAtCancel = 0;
    int stopsAtCancel = -1;
    List<String> queueAtCancel = const [];
    try {
      finishing = manager.finishHeadForTest();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      callsAtCancel = head.toDownloadedCalls;
      manager.cancel(head.id);
      stopsAtCancel = head.stops;
      queueAtCancel = manager.downloading.map((item) => item.id).toList();
    } finally {
      if (!blocked.isCompleted) blocked.complete();
      await gate;
    }
    await finishing;
    await manager.flushQueue();

    expect(callsAtCancel, 1);
    expect(stopsAtCancel, 0);
    expect(queueAtCancel, ['tail-task']);
    expect(head.stops, 1);
    expect(manager.isExists('ghost-head'), isFalse);
    expect(manager.total, 0);
    expect(_readDownloadRows(library), isEmpty);
    expect(Directory('${library.path}/ghost-dir').existsSync(), isFalse);
    expect(tail.starts, 1);
    expect(manager.downloading.map((item) => item.id), ['tail-task']);
    expect(manager.isDownloading, isTrue);
    expect(await _savedQueueIds(library), ['tail-task']);
  });

  test('入库写入期间取消恢复旧记录与旧章节，只清理本次未提交的新章节并推进队列', () async {
    const oldTime = 1700000000000;
    final oldJson = jsonEncode(_downloadedItem('comic-keep', '旧记录', [0]).toJson());
    _createDownloadDb(library, [
      _row('旧记录', 'comic-keep', 'keep-dir', oldJson, oldTime),
    ]);
    await _writePage('${library.path}/keep-dir/1/0.jpg', 'old-page');
    await _writePage('${library.path}/keep-dir/2/0.jpg', 'new-page');
    await manager.init();
    expect(manager.isExists('comic-keep'), isTrue);
    expect(manager.committedDownloadedEps('comic-keep'), {0});

    final head = _QueueTask(
      'comic-keep',
      directoryName: 'keep-dir',
      pageLinks: {
        1: ['a'],
        2: ['b'],
      },
      downloadedItem: _downloadedItem('comic-keep', '新记录', [0, 1]),
    );
    final tail = _QueueTask('after-keep', directoryName: 'after-dir');
    manager.downloading.addAll([head, tail]);
    manager.isDownloading = true;

    final blocked = Completer<void>();
    final entered = Completer<void>();
    final gate = DatabaseGateway.instance.runExclusive(() async {
      entered.complete();
      await blocked.future;
    });
    await entered.future;

    late final Future<void> finishing;
    int callsAtCancel = 0;
    int stopsAtCancel = -1;
    List<String> queueAtCancel = const [];
    try {
      finishing = manager.finishHeadForTest();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      callsAtCancel = head.toDownloadedCalls;
      manager.cancel('comic-keep');
      stopsAtCancel = head.stops;
      queueAtCancel = manager.downloading.map((item) => item.id).toList();
    } finally {
      if (!blocked.isCompleted) blocked.complete();
      await gate;
    }
    await finishing;
    await manager.flushQueue();

    expect(callsAtCancel, 1);
    expect(stopsAtCancel, 0);
    expect(queueAtCancel, ['after-keep']);
    expect(head.stops, 1);
    expect(manager.isExists('comic-keep'), isTrue);
    final retained = await manager.getComicOrNull('comic-keep');
    expect(retained?.name, '旧记录');
    expect(retained?.downloadedEps, [0]);
    expect(manager.getDirectory('comic-keep'), 'keep-dir');
    expect(manager.committedDownloadedEps('comic-keep'), {0});
    final rows = _readDownloadRows(library);
    expect(rows, hasLength(1));
    expect(rows.single['title'], '旧记录');
    expect(rows.single['time'], oldTime);
    expect(rows.single['directory'], 'keep-dir');
    expect(rows.single['json'], oldJson);
    expect(
      await File('${library.path}/keep-dir/1/0.jpg').readAsString(),
      'old-page',
    );
    expect(Directory('${library.path}/keep-dir/2').existsSync(), isFalse);
    expect(tail.starts, 1);
    expect(manager.downloading.map((item) => item.id), ['after-keep']);
    expect(await _savedQueueIds(library), ['after-keep']);
  });

  test('toDownloadedItem 期间取消不写库、保留旧记录与旧章节并推进下一项', () async {
    const oldTime = 1700000001000;
    final oldJson =
        jsonEncode(_downloadedItem('comic-pending', '旧记录', [0]).toJson());
    _createDownloadDb(library, [
      _row('旧记录', 'comic-pending', 'pending-dir', oldJson, oldTime),
    ]);
    await _writePage('${library.path}/pending-dir/1/0.jpg', 'old-page');
    await _writePage('${library.path}/pending-dir/2/0.jpg', 'new-page');
    await manager.init();
    expect(manager.isExists('comic-pending'), isTrue);

    final toDownloaded = Completer<DownloadedItem>();
    final head = _QueueTask(
      'comic-pending',
      directoryName: 'pending-dir',
      pageLinks: {
        1: ['a'],
        2: ['b'],
      },
      onToDownloadedItem: () => toDownloaded.future,
    );
    final tail = _QueueTask('after-pending', directoryName: 'after-dir');
    manager.downloading.addAll([head, tail]);
    manager.isDownloading = true;

    final finishing = manager.finishHeadForTest();
    await Future<void>.delayed(Duration.zero);
    expect(head.toDownloadedCalls, 1);
    manager.cancel('comic-pending');
    expect(head.stops, 0);
    expect(manager.downloading.map((item) => item.id), ['after-pending']);
    expect(tail.starts, 0);
    expect(File('${library.path}/pending-dir/1/0.jpg').existsSync(), isTrue);
    expect(File('${library.path}/pending-dir/2/0.jpg').existsSync(), isTrue);

    toDownloaded.complete(_downloadedItem('comic-pending', '新记录', [0, 1]));
    await finishing;
    await manager.flushQueue();

    expect(head.stops, 1);
    expect(manager.isExists('comic-pending'), isTrue);
    final retained = await manager.getComicOrNull('comic-pending');
    expect(retained?.name, '旧记录');
    expect(retained?.downloadedEps, [0]);
    expect(manager.committedDownloadedEps('comic-pending'), {0});
    final rows = _readDownloadRows(library);
    expect(rows, hasLength(1));
    expect(rows.single['title'], '旧记录');
    expect(rows.single['json'], oldJson);
    expect(
      await File('${library.path}/pending-dir/1/0.jpg').readAsString(),
      'old-page',
    );
    expect(Directory('${library.path}/pending-dir/2').existsSync(), isFalse);
    expect(tail.starts, 1);
    expect(manager.downloading.map((item) => item.id), ['after-pending']);
    expect(await _savedQueueIds(library), ['after-pending']);
  });

  test('入库期间 moveToFirst 后取消旧任务并暂停，保留旧章节且暂停后不自动恢复', () async {
    const oldTime = 1700000002000;
    final oldJson =
        jsonEncode(_downloadedItem('comic-move', '旧记录', [0]).toJson());
    _createDownloadDb(library, [
      _row('旧记录', 'comic-move', 'move-dir', oldJson, oldTime),
    ]);
    await _writePage('${library.path}/move-dir/1/0.jpg', 'old-page');
    await _writePage('${library.path}/move-dir/2/0.jpg', 'new-page');
    await manager.init();
    expect(manager.isExists('comic-move'), isTrue);
    expect(manager.committedDownloadedEps('comic-move'), {0});

    final head = _QueueTask(
      'comic-move',
      directoryName: 'move-dir',
      pageLinks: {
        1: ['a'],
        2: ['b'],
      },
      downloadedItem: _downloadedItem('comic-move', '新记录', [0, 1]),
    );
    final moved = _QueueTask('moved-task', directoryName: 'moved-dir');
    manager.downloading.addAll([head, moved]);
    manager.isDownloading = true;

    final blocked = Completer<void>();
    final entered = Completer<void>();
    final gate = DatabaseGateway.instance.runExclusive(() async {
      entered.complete();
      await blocked.future;
    });
    await entered.future;

    late final Future<void> finishing;
    int callsAtCancel = 0;
    int stopsAtCancel = -1;
    List<String> queueAfterMove = const [];
    List<String> queueAfterCancel = const [];
    bool runningAfterMove = false;
    bool runningAfterPause = true;
    try {
      finishing = manager.finishHeadForTest();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      manager.moveToFirst(moved);
      runningAfterMove = manager.isDownloading;
      queueAfterMove = manager.downloading.map((item) => item.id).toList();
      callsAtCancel = head.toDownloadedCalls;
      manager.cancel('comic-move');
      stopsAtCancel = head.stops;
      queueAfterCancel = manager.downloading.map((item) => item.id).toList();
      manager.pause();
      runningAfterPause = manager.isDownloading;
    } finally {
      if (!blocked.isCompleted) blocked.complete();
      await gate;
    }
    await finishing;
    await manager.flushQueue();
    await Future<void>.delayed(Duration.zero);

    expect(callsAtCancel, 1);
    expect(stopsAtCancel, 0);
    expect(queueAfterMove, ['moved-task', 'comic-move']);
    expect(queueAfterCancel, ['moved-task']);
    expect(runningAfterMove, isTrue);
    expect(runningAfterPause, isFalse);
    expect(head.pauses, 1);
    expect(head.stops, 1);
    expect(manager.isExists('comic-move'), isTrue);
    final retained = await manager.getComicOrNull('comic-move');
    expect(retained?.name, '旧记录');
    expect(retained?.downloadedEps, [0]);
    expect(manager.getDirectory('comic-move'), 'move-dir');
    expect(manager.committedDownloadedEps('comic-move'), {0});
    final rows = _readDownloadRows(library);
    expect(rows, hasLength(1));
    expect(rows.single['title'], '旧记录');
    expect(rows.single['time'], oldTime);
    expect(rows.single['directory'], 'move-dir');
    expect(rows.single['json'], oldJson);
    expect(
      await File('${library.path}/move-dir/1/0.jpg').readAsString(),
      'old-page',
    );
    expect(Directory('${library.path}/move-dir/2').existsSync(), isFalse);
    expect(moved.starts, 0);
    expect(moved.pauses, 1);
    expect(manager.isDownloading, isFalse);
    expect(manager.downloading.map((item) => item.id), ['moved-task']);
    expect(await _savedQueueIds(library), ['moved-task']);
  });
}
