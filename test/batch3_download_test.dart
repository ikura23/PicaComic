import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _FakeDownloadedItem extends DownloadedItem {
  _FakeDownloadedItem(this.type);

  @override
  final DownloadType type;

  @override
  String get id => 'fake';

  @override
  String get name => 'fake';

  @override
  List<String> get eps => const [];

  @override
  List<int> get downloadedEps => const [];

  @override
  String get subTitle => '';

  @override
  double? comicSize;

  @override
  List<String> get tags => const [];

  @override
  Map<String, dynamic> toJson() => {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late String root;
  final manager = DownloadManager();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('pica-batch3-download-');
    root = temp.path;
    App.dataPath = App.cachePath = root;
  });

  tearDownAll(() async {
    manager.dispose();
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  setUp(() async {
    await manager.flushQueue();
    manager.dispose();
    manager.downloading.clear();
    manager.isDownloading = false;
    manager.setPathHealth(DownloadPathHealth.ready);
    appdata.settings[22] = '';
  });

  tearDown(() async {
    await manager.flushQueue();
    manager.dispose();
    manager.setPathHealth(DownloadPathHealth.ready);
  });

  test('外置下载目录丢失时回退默认目录并保留配置，恢复后重新启用', () async {
    final external = Directory('$root/external_library');
    appdata.settings[22] = external.path;

    await checkDownloadPath();
    expect(manager.pathHealth, DownloadPathHealth.missing);
    expect(appdata.settings[22], external.path);

    // 启动初始化不得在失效路径上重建空目录，也不得抛出中断初始化。
    await manager.init();
    expect(manager.path, '$root${Platform.pathSeparator}download');
    expect(appdata.settings[22], external.path);
    expect(manager.pathHealth, DownloadPathHealth.missing);
    expect(await external.exists(), isFalse);

    // 用户恢复外置目录后，下一次健康检查与初始化重新使用原配置。
    await external.create(recursive: true);
    await checkDownloadPath();
    expect(manager.pathHealth, DownloadPathHealth.ready);
    manager.dispose();
    await manager.init();
    expect(manager.path, external.path);
  });

  test('失效自定义目录回退默认后显式切换新目录会真正启用并刷新健康状态', () async {
    final missing = Directory('$root/missing_old');
    final newLibrary = Directory('$root/new_library');
    final defaultLibrary = Directory('$root${Platform.pathSeparator}download');
    await newLibrary.create(recursive: true);
    await defaultLibrary.create(recursive: true);
    final keep = File('${defaultLibrary.path}/keep.txt');
    await keep.writeAsString('default-data');
    appdata.settings[22] = missing.path;
    addTearDown(() async {
      await manager.updatePath('', transform: false);
      await manager.flushQueue();
    });

    await checkDownloadPath();
    expect(manager.pathHealth, DownloadPathHealth.missing);
    expect(manager.configuredCustomPath, missing.path);
    await manager.init();
    expect(manager.path, defaultLibrary.path);

    final res = await manager.updatePath(newLibrary.path);
    expect(res, 'ok');
    expect(manager.path, newLibrary.path);
    expect(appdata.settings[22], newLibrary.path);
    expect(manager.pathHealth, DownloadPathHealth.ready);
    expect(manager.configuredCustomPath, newLibrary.path);
    expect(await File('${newLibrary.path}/keep.txt').readAsString(),
        'default-data');
    expect(File('${newLibrary.path}/download.db').existsSync(), isTrue);
    expect(await keep.exists(), isFalse);

    manager.dispose();
    await manager.init();
    expect(manager.path, newLibrary.path);
    expect(manager.pathHealth, DownloadPathHealth.ready);
  });

  test('失效目录回退默认时切换新目录失败会恢复原状态并保留默认库文件', () async {
    final missing = Directory('$root/missing_fail');
    final defaultLibrary = Directory('$root${Platform.pathSeparator}download');
    await defaultLibrary.create(recursive: true);
    final keep = File('${defaultLibrary.path}/keep_fail.txt');
    await keep.writeAsString('default');
    appdata.settings[22] = missing.path;
    addTearDown(() async {
      await manager.updatePath('', transform: false);
      await manager.flushQueue();
    });

    await checkDownloadPath();
    await manager.init();
    expect(manager.path, defaultLibrary.path);
    expect(manager.pathHealth, DownloadPathHealth.missing);
    expect(manager.configuredCustomPath, missing.path);

    final blocked = File('$root/blocked_target');
    await blocked.writeAsString('blocked');
    final res = await manager.updatePath(blocked.path, transform: false);
    expect(res, isNot('ok'));
    expect(manager.path, defaultLibrary.path);
    expect(appdata.settings[22], missing.path);
    expect(manager.pathHealth, DownloadPathHealth.missing);
    expect(manager.configuredCustomPath, missing.path);
    expect(await keep.readAsString(), 'default');
    expect(await blocked.readAsString(), 'blocked');
  });

  test('切换下载目录失败时恢复原目录、健康状态并保留旧文件', () async {
    final oldLibrary = Directory('$root/old_library_fail');
    await oldLibrary.create(recursive: true);
    final oldFile = File('${oldLibrary.path}/0.jpg');
    await oldFile.writeAsString('old-page');
    appdata.settings[22] = oldLibrary.path;
    addTearDown(() async {
      await manager.updatePath('', transform: false);
      await manager.flushQueue();
    });
    await checkDownloadPath();
    await manager.init();
    manager.setPathHealth(DownloadPathHealth.ready,
        customPath: oldLibrary.path);
    expect(manager.path, oldLibrary.path);

    final target = Directory('$root/target_conflict');
    await target.create(recursive: true);
    final conflict = File('${target.path}/0.jpg');
    await conflict.writeAsString('target-file');

    final res = await manager.updatePath(target.path, transform: true);
    expect(res, isNot('ok'));
    expect(manager.path, oldLibrary.path);
    expect(appdata.settings[22], oldLibrary.path);
    expect(manager.pathHealth, DownloadPathHealth.ready);
    expect(manager.configuredCustomPath, oldLibrary.path);
    expect(await oldFile.readAsString(), 'old-page');
    expect(await conflict.readAsString(), 'target-file');
    expect(File('${oldLibrary.path}/download.db').existsSync(), isTrue);
  });

  test('外置目录位置被普通文件占用时不中断初始化并保留该文件', () async {
    final blocked = File('$root/blocked_path');
    await blocked.writeAsString('sentinel');
    appdata.settings[22] = blocked.path;

    await checkDownloadPath();
    expect(manager.pathHealth, DownloadPathHealth.missing);

    await manager.init();
    expect(manager.path, '$root${Platform.pathSeparator}download');
    expect(appdata.settings[22], blocked.path);
    expect(await blocked.readAsString(), 'sentinel');
  });

  test('下载记录目录为 .. 时拒绝越界删除外部文件', () async {
    final library = Directory('$root/library');
    appdata.settings[22] = library.path;
    await manager.init();
    expect(File('${library.path}/download.db').existsSync(), isTrue);
    manager.dispose();

    final db = sqlite3.open('${library.path}/download.db');
    db.execute(
      'insert or replace into download values (?,?,?,?,?,?,?)',
      ['evil', 'evil', '', 0, '..', 0, '{}'],
    );
    db.dispose();

    final sentinel = File('$root/sentinel.txt');
    await sentinel.writeAsString('keep');
    await manager.init();

    expect(() => manager.getDirectory('evil'),
        throwsA(isA<FileSystemException>()));
    await expectLater(
      manager.delete(['evil']),
      throwsA(isA<FileSystemException>()),
    );
    expect(await sentinel.readAsString(), 'keep');
    expect(await library.exists(), isTrue);
  });

  test('DownloadType.favorite 已下载条目转收藏时安全跳过', () {
    final item = _FakeDownloadedItem(DownloadType.favorite);
    expect(downloadedItemToFavorite(item), isNull);
  });
}
