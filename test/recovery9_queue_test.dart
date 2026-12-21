// 26121722 合并批次：下载队列快照写入中断、损坏与取消恢复回归（纯合成临时数据）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slim_fixtures_io.dart';

Map<String, dynamic> _favoriteMap(String id, {String? directory}) {
  final task = FavoriteDownloading(
    FavoriteItem(
      target: 'book-$id',
      name: 'test-$id',
      coverPath: '',
      author: '',
      type: FavoriteType.picacg,
      tags: const [],
    ),
    () {},
    () {},
    () async {},
    id,
  );
  final map = task.toMap();
  map['id'] = id;
  map['directory'] = directory ?? 'dir-$id';
  return map;
}

String _snapshot(List<String> ids) => jsonEncode(<String, dynamic>{
  'downloading': [for (final id in ids) _favoriteMap(id)],
});

Future<List<String>> _savedIds(File file) async {
  final decoded = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  return (decoded['downloading'] as List)
      .map((item) => (item as Map)['id'] as String)
      .toList();
}

List<File> _corruptBackups(Directory directory) => directory
    .listSync()
    .whereType<File>()
    .where((file) => file.path.endsWith('.corrupt'))
    .toList();

Future<void> _expectNotAutoStarted(DownloadManager manager) async {
  await Future<void>.delayed(const Duration(milliseconds: 20));
  expect(manager.isDownloading, isFalse);
  expect(manager.error, isFalse);
  for (final item in manager.downloading) {
    if (item is FavoriteDownloading) {
      expect(item.downloadLogic, isNull);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DownloadManager();
  late Directory appRoot;
  late Directory library;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    appRoot = createBuildTemp('pica-recovery9-queue-app-');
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
    library = createBuildTemp('pica-recovery9-queue-lib-');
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

  test('过期临时队列不能覆盖主文件最新的取消记录', () async {
    final main = File('${library.path}/newDownload.json');
    final tmp = File('${main.path}.tmp');
    await tmp.writeAsString(
      _snapshot(['cancelled-task', 'kept-task']),
      flush: true,
    );
    await main.writeAsString(_snapshot(['kept-task']), flush: true);
    await tmp.setLastModified(
      (await main.lastModified()).subtract(const Duration(minutes: 1)),
    );
    await manager.init();
    expect(manager.downloading.map((item) => item.id), ['kept-task']);
    expect(await _savedIds(main), ['kept-task']);
    expect(await tmp.exists(), isFalse);
    await _expectNotAutoStarted(manager);
  });

  test('有效 tmp 残留代表较新取消结果时优先恢复，不复活已取消任务且重启不自启', () async {
    final main = File('${library.path}/newDownload.json');
    final tmp = File('${library.path}/newDownload.json.tmp');
    await main.writeAsString(
      _snapshot(['cancelled-task', 'kept-task']),
      flush: true,
    );
    await tmp.writeAsString(_snapshot(['kept-task']), flush: true);

    await manager.init();

    expect(manager.downloading.map((item) => item.id), ['kept-task']);
    expect(manager.isDownloading, isFalse);
    expect(await tmp.exists(), isFalse);
    expect(await _savedIds(main), ['kept-task']);
    expect(_corruptBackups(library), isEmpty);
    await _expectNotAutoStarted(manager);
  });

  test('原快照损坏时保留原始字节备份并从有效 tmp 恢复任务，重启不自启', () async {
    final main = File('${library.path}/newDownload.json');
    final tmp = File('${library.path}/newDownload.json.tmp');
    final corrupt = <int>[0xff, 0xfe, 0x7b, 0x22, 0xc3, 0x28, 0x00, 0x01];
    await main.writeAsBytes(corrupt, flush: true);
    await tmp.writeAsString(_snapshot(['recovered-task']), flush: true);

    await manager.init();

    expect(manager.downloading.map((item) => item.id), ['recovered-task']);
    expect(manager.isDownloading, isFalse);
    expect(await tmp.exists(), isFalse);
    expect(await _savedIds(main), ['recovered-task']);
    final backups = _corruptBackups(library);
    expect(backups, hasLength(1));
    expect(await backups.single.readAsBytes(), corrupt);
    await _expectNotAutoStarted(manager);
  });

  test('原快照损坏且 tmp 截断时保留原备份、重建空队列并清理 tmp，重启不自启', () async {
    final main = File('${library.path}/newDownload.json');
    final tmp = File('${library.path}/newDownload.json.tmp');
    final corrupt = utf8.encode('{"downloading":[{"id":"broken"');
    await main.writeAsBytes(corrupt, flush: true);
    await tmp.writeAsString('{"downloading":[{"id":"partial"', flush: true);

    await manager.init();

    expect(manager.downloading, isEmpty);
    expect(manager.isDownloading, isFalse);
    expect(await tmp.exists(), isFalse);
    expect(await _savedIds(main), isEmpty);
    final backups = _corruptBackups(library);
    expect(backups, hasLength(1));
    expect(await backups.single.readAsBytes(), corrupt);
    await _expectNotAutoStarted(manager);
  });

  test('主快照完整但写入中断残留半截 tmp 时保留原队列并清理 tmp，重启不自启', () async {
    final main = File('${library.path}/newDownload.json');
    final tmp = File('${library.path}/newDownload.json.tmp');
    final original = _snapshot(['first-task', 'second-task']);
    await main.writeAsString(original, flush: true);
    await tmp.writeAsString('{"downloading":[{"id":"partial"', flush: true);

    await manager.init();

    expect(manager.downloading.map((item) => item.id), [
      'first-task',
      'second-task',
    ]);
    expect(manager.isDownloading, isFalse);
    expect(await tmp.exists(), isFalse);
    expect(await main.readAsString(), original);
    expect(_corruptBackups(library), isEmpty);
    await _expectNotAutoStarted(manager);
  });

  test('取消任务落盘后重启只恢复未取消任务，不复活且不自动开始', () async {
    final main = File('${library.path}/newDownload.json');
    final tmp = File('${library.path}/newDownload.json.tmp');
    await main.writeAsString(
      _snapshot(['cancel-me', 'stay-task']),
      flush: true,
    );

    await manager.init();
    expect(manager.downloading.map((item) => item.id), [
      'cancel-me',
      'stay-task',
    ]);

    manager.cancel('cancel-me');
    await manager.flushQueue();
    expect(manager.downloading.map((item) => item.id), ['stay-task']);
    expect(await tmp.exists(), isFalse);
    expect(await _savedIds(main), ['stay-task']);

    manager.dispose();
    await manager.init();

    expect(manager.downloading.map((item) => item.id), ['stay-task']);
    expect(await _savedIds(main), ['stay-task']);
    expect(await tmp.exists(), isFalse);
    await _expectNotAutoStarted(manager);
  });
}
