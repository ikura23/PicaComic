import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

final _gif = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
);

Directory _createBuildTemp(String prefix) {
  final build = Directory('build');
  if (!build.existsSync()) build.createSync(recursive: true);
  return build.createTempSync(prefix);
}

Map<String, dynamic> _favoriteMap(String id, {String? directory}) {
  final task = FavoriteDownloading(
    FavoriteItem(
      target: 'book',
      name: 'test',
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
  map['directory'] = directory;
  return map;
}

Map<String, dynamic> _legacyInfo({required String id, required String name}) => {
      'comicSize': 1.0,
      'downloadedEps': [0],
      'chapters': null,
      'id': id,
      'name': name,
      'subTitle': '',
      'tags': <String>[],
      'categories': <String>[],
      'sourceKey': 'test',
      'sourceName': 'Test',
      'cover': '',
      'comicId': 'abc',
      'subId': null,
    };

Future<File> _writeLegacyDir(
  Directory library,
  String directoryName,
  Map<String, dynamic> info,
) async {
  final dir = Directory('${library.path}/$directoryName');
  await dir.create(recursive: true);
  final page = File('${dir.path}/0.jpg');
  await page.writeAsBytes(_gif);
  final infoFile = File('${dir.path}/info.json');
  await infoFile.writeAsString(jsonEncode(info));
  return infoFile;
}

void _createDownloadTable(Directory library) {
  final db = sqlite3.open('${library.path}/download.db');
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
  } finally {
    db.dispose();
  }
}

List<File> _infoFiles(Directory library) => library
    .listSync(recursive: true)
    .whereType<File>()
    .where((file) => file.path.endsWith('info.json'))
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DownloadManager();
  late Directory temp;
  late Directory appRoot;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    appRoot = _createBuildTemp('pica-safety-queue-app-');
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
    temp = _createBuildTemp('pica-safety-queue-');
  });

  tearDown(() async {
    await manager.flushQueue();
    manager.dispose();
    manager.downloading.clear();
    manager.isDownloading = false;
    manager.setPathHealth(DownloadPathHealth.ready);
    appdata.settings[22] = '';
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('损坏快照中的越界下载目录被隔离，合法任务保留且不自动开始', () async {
    final lib = Directory('${temp.path}/library');
    await lib.create(recursive: true);
    appdata.settings[22] = lib.path;
    final good = _favoriteMap('good', directory: 'safe_dir');
    final queue = <Map<String, dynamic>>[
      good,
      _favoriteMap('evil-parent', directory: '..'),
      _favoriteMap('evil-nested', directory: '../outside'),
      _favoriteMap('evil-slash', directory: 'a/b'),
      _favoriteMap('evil-empty', directory: ''),
    ];
    final raw = jsonEncode({'downloading': queue});
    final queueFile = File('${lib.path}/newDownload.json');
    await queueFile.writeAsString(raw);

    await manager.init();

    expect(manager.downloading.map((item) => item.id), ['good']);
    expect(manager.downloading.single.directory, 'safe_dir');
    expect(manager.isDownloading, isFalse);
    final backups = lib
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.corrupt'))
        .toList();
    expect(backups, hasLength(1));
    expect(await backups.single.readAsString(), raw);
    final rewritten = jsonDecode(await queueFile.readAsString())
        as Map<String, dynamic>;
    final kept = (rewritten['downloading'] as List)
        .map((item) => (item as Map)['id'])
        .toList();
    expect(kept, ['good']);
  });

  test('旧版 info.json 迁移在书库打开失败时保留元数据与页面，恢复后正常入库且不改名', () async {
    final lib = Directory('${temp.path}/legacy_library');
    await lib.create(recursive: true);
    final info = _legacyInfo(id: 'legacy-dir', name: 'Legacy Comic');
    final infoFile = await _writeLegacyDir(lib, 'legacy-dir', info);
    // 用同名目录占用数据库路径，模拟书库暂时无法打开。
    final blockedDb = Directory('${lib.path}/download.db');
    await blockedDb.create(recursive: true);
    appdata.settings[22] = lib.path;

    await manager.init();

    expect(manager.isExists('legacy-dir'), isFalse);
    expect(await infoFile.exists(), isTrue);
    expect(jsonDecode(await infoFile.readAsString()), info);
    expect(File('${lib.path}/$legacyDownloadMigrationMarker').existsSync(),
        isTrue);
    final pages = lib
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('0.jpg'))
        .toList();
    expect(pages, hasLength(1));
    expect(await pages.single.readAsBytes(), _gif);

    await blockedDb.delete();
    manager.dispose();
    await manager.init();

    expect(manager.isExists('legacy-dir'), isTrue);
    final restored = await manager.getComicOrNull('legacy-dir');
    expect(restored?.name, 'Legacy Comic');
    expect(manager.getDirectory('legacy-dir'), 'legacy-dir');
    expect(Directory('${lib.path}/Legacy Comic').existsSync(), isFalse);
    final migratedPage = File('${lib.path}/legacy-dir/0.jpg');
    expect(await migratedPage.exists(), isTrue);
    expect(await migratedPage.readAsBytes(), _gif);
    expect(_infoFiles(lib), isEmpty);
    expect(File('${lib.path}/$legacyDownloadMigrationMarker').existsSync(),
        isFalse);
  });

  test('事务提交失败时整批回滚并保留标记，重启后重试成功清理元数据', () async {
    final lib = Directory('${temp.path}/legacy_rollback');
    await lib.create(recursive: true);
    final firstInfo = await _writeLegacyDir(
      lib,
      'first-dir',
      _legacyInfo(id: 'first-id', name: 'First Comic'),
    );
    final secondInfo = await _writeLegacyDir(
      lib,
      'second-dir',
      _legacyInfo(id: 'second-id', name: 'Second Comic'),
    );
    _createDownloadTable(lib);
    final db = sqlite3.open('${lib.path}/download.db');
    try {
      db.execute('''
        create trigger fail_second before insert on download
        when NEW.id = 'second-id'
        begin
          select raise(abort, 'simulated failure');
        end
      ''');
    } finally {
      db.dispose();
    }
    final marker = File('${lib.path}/$legacyDownloadMigrationMarker');
    await marker.writeAsString('1');
    appdata.settings[22] = lib.path;

    await manager.init();

    expect(manager.isExists('first-id'), isFalse);
    expect(manager.isExists('second-id'), isFalse);
    expect(await firstInfo.exists(), isTrue);
    expect(await secondInfo.exists(), isTrue);
    expect(await marker.exists(), isTrue);
    expect(File('${lib.path}/first-dir/0.jpg').existsSync(), isTrue);
    expect(File('${lib.path}/second-dir/0.jpg').existsSync(), isTrue);
    final checkDb = sqlite3.open('${lib.path}/download.db');
    try {
      // 解析失败由数据库触发；此处直接确认事务已回滚且没有半条记录。
      expect(checkDb.select('select count(*) as c from download').single['c'], 0);
      checkDb.execute('drop trigger fail_second');
    } finally {
      checkDb.dispose();
    }

    manager.dispose();
    await manager.init();

    expect(manager.isExists('first-id'), isTrue);
    expect(manager.isExists('second-id'), isTrue);
    expect(manager.getDirectory('first-id'), 'first-dir');
    expect(manager.getDirectory('second-id'), 'second-dir');
    expect(await firstInfo.exists(), isFalse);
    expect(await secondInfo.exists(), isFalse);
    expect(await marker.exists(), isFalse);
    final finalDb = sqlite3.open('${lib.path}/download.db');
    try {
      expect(finalDb.select('select count(*) as c from download').single['c'], 2);
    } finally {
      finalDb.dispose();
    }
    expect(await File('${lib.path}/first-dir/0.jpg').readAsBytes(), _gif);
    expect(await File('${lib.path}/second-dir/0.jpg').readAsBytes(), _gif);
  });

  test('恢复中断迁移时单条损坏只跳过自身并保留其元数据', () async {
    final lib = Directory('${temp.path}/legacy_corrupt');
    await lib.create(recursive: true);
    final goodInfo = await _writeLegacyDir(
      lib,
      'good-dir',
      _legacyInfo(id: 'good-id', name: 'Good Comic'),
    );
    final corruptDir = Directory('${lib.path}/corrupt-dir');
    await corruptDir.create(recursive: true);
    final corruptInfo = File('${corruptDir.path}/info.json');
    await corruptInfo.writeAsString('{not valid json');
    final ordinaryDir = Directory('${lib.path}/ordinary-dir');
    await ordinaryDir.create(recursive: true);
    await File('${ordinaryDir.path}/0.jpg').writeAsBytes(_gif);
    _createDownloadTable(lib);
    final marker = File('${lib.path}/$legacyDownloadMigrationMarker');
    await marker.writeAsString('1');
    appdata.settings[22] = lib.path;

    await manager.init();

    expect(manager.isExists('good-id'), isTrue);
    expect(manager.getDirectory('good-id'), 'good-dir');
    expect(await goodInfo.exists(), isFalse);
    expect(await corruptInfo.exists(), isTrue);
    expect(await marker.exists(), isFalse);
    expect(File('${ordinaryDir.path}/0.jpg').existsSync(), isTrue);
    final checkDb = sqlite3.open('${lib.path}/download.db');
    try {
      final ids = checkDb
          .select('select id from download')
          .map((row) => row['id'])
          .toList();
      expect(ids, ['good-id']);
    } finally {
      checkDb.dispose();
    }
  });

  test('普通已有书库不扫描 info.json，不复活已删除记录', () async {
    final lib = Directory('${temp.path}/existing_library');
    await lib.create(recursive: true);
    appdata.settings[22] = lib.path;
    await manager.init();
    expect(File('${lib.path}/download.db').existsSync(), isTrue);
    manager.dispose();

    final orphanInfo = await _writeLegacyDir(
      lib,
      'orphan-dir',
      _legacyInfo(id: 'orphan-id', name: 'Orphan Comic'),
    );
    expect(File('${lib.path}/$legacyDownloadMigrationMarker').existsSync(),
        isFalse);

    await manager.init();

    expect(manager.isExists('orphan-id'), isFalse);
    expect(await orphanInfo.exists(), isTrue);
    expect(File('${lib.path}/orphan-dir/0.jpg').existsSync(), isTrue);
    expect(File('${lib.path}/$legacyDownloadMigrationMarker').existsSync(),
        isFalse);
    final checkDb = sqlite3.open('${lib.path}/download.db');
    try {
      expect(checkDb.select('select count(*) as c from download').single['c'], 0);
    } finally {
      checkDb.dispose();
    }
  });
}
