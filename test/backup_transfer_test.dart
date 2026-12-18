import 'dart:async';
import 'package:sqlite3/sqlite3.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/zip_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late String root;
  final manager = DownloadManager();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('reader-transfer-');
    root = temp.path;
    App.dataPath = App.cachePath = root;
  });
  tearDownAll(() async => temp.delete(recursive: true));
  var number = 0;
  setUp(() async {
    appdata.settings[22] = '$root/original${++number}';
    await manager.init();
  });
  tearDown(() async {
    await manager.flushQueue();
    manager.dispose();
  });

  test('导入中止时还原同名页、队列和数据库，只撤销本次新增项', () async {
    final library = Directory(manager.path!);
    final input = await Directory('$root/unpacked').create();
    final original = {
      'existing/0.jpg': 'old',
      'newDownload.json': '{"downloading":[]}',
      'download.db-wal': 'wal',
    };
    for (final e in original.entries) {
      final file = File('${library.path}/${e.key}');
      await file.parent.create(recursive: true);
      await file.writeAsString(e.value);
    }
    final change = DownloadImport(library);
    for (final name in [
      'existing/0.jpg',
      'existing/1.jpg',
      'added/2.jpg',
      'newDownload.json',
      'download.db',
    ]) {
      final file = File('${input.path}/$name');
      await file.parent.create(recursive: true);
      await file.writeAsString('replacement');
    }
    await change.apply(input);
    final unrelated = await File(
      '${library.path}/added/other.jpg',
    ).writeAsString('new');
    expect(
      await File('${library.path}/existing/0.jpg').readAsString(),
      'replacement',
    );
    await change.rollback();
    await change.dispose();
    for (final e in original.entries) {
      expect(await File('${library.path}/${e.key}').readAsString(), e.value);
    }
    expect(await File('${library.path}/existing/1.jpg').exists(), isFalse);
    expect(await File('${library.path}/added/2.jpg').exists(), isFalse);
    expect(await unrelated.readAsString(), 'new');
  });
  test('导入和导出按顺序进行，失败后可继续', () async {
    final queue = BackupQueue();
    final wait = Completer<void>();
    final events = <String>[];
    final first = queue.run<void>(() async {
      events.add('start');
      await wait.future;
      events.add('end');
      throw const FormatException();
    });
    final second = queue.run(() async => events.add('next'));
    final failed = expectLater(first, throwsFormatException);
    await Future<void>.delayed(Duration.zero);
    expect(events, ['start']);
    wait.complete();
    await failed;
    await second;
    expect(events, ['start', 'end', 'next']);
  });

  test('目录切换立即生效，关闭再打开仍读取新书库', () async {
    final original = manager.path;
    final target = '$root/new';
    expect(await manager.updatePath(target, transform: false), 'ok');
    expect(manager.path, target);
    expect(appdata.settings[22], target);
    manager.dispose();
    await manager.init();
    expect(manager.path, target);
    expect(File('$original/newDownload.json').existsSync(), isTrue);
  });

  test('整本复制后再移除原文件，子目录冲突和嵌套路径保留原书库', () async {
    final source = manager.path!;
    final book = await Directory('$source/series/vol').create(recursive: true);
    final page = await File('${book.path}/0.jpg').writeAsString('page');
    expect(await manager.updatePath('$source/new'), isNot('ok'));
    await Directory('$root/target/series').create(recursive: true);
    final existing = await File(
      '$root/target/series/1.jpg',
    ).writeAsString('saved');
    expect(await manager.updatePath('$root/target'), isNot('ok'));
    expect(await existing.readAsString(), 'saved');
    expect(await page.readAsString(), 'page');
    expect(manager.path, source);
    expect(await manager.updatePath('$root/final'), 'ok');
    expect(await File('$root/final/series/vol/0.jpg').readAsString(), 'page');
    expect(await page.exists(), isFalse);
  });

  test('复制子目录失败时异常返回给调用者', () async {
    final source = await Directory('$root/book/a/b').create(recursive: true);
    final file = await File('${source.path}/chapter').writeAsString('file');
    await Directory('$root/out/a/b/chapter').create(recursive: true);
    await expectLater(
      copyDirectory(Directory('$root/book'), Directory('$root/out')),
      throwsA(isA<FileSystemException>()),
    );
    expect(await file.readAsString(), 'file');
  });

  test('旧版设置可以不含首次使用记录，损坏字段不改变当前设置', () async {
    final settings = List.of(appdata.settings);
    final firstUse = List.of(appdata.firstUse);
    expect(await appdata.readDataFromJson({'settings': settings}), isTrue);
    expect(appdata.firstUse, firstUse);
    final previous = List.of(appdata.settings);
    settings[0] = 'different';
    expect(
      await appdata.readDataFromJson({'settings': settings, 'firstUse': false}),
      isFalse,
    );
    expect(appdata.settings, previous);
  });

  test('翻页后立刻备份能读回最后一页，临时文件不打包', () async {
    final db = HistoryManager();
    await db.init();
    final book = History(
      HistoryType.picacg,
      DateTime.now(),
      '测试',
      '',
      '',
      1,
      1,
      'book',
      {1},
      50,
    );
    await db.addHistory(book);
    book.page = 37;
    await db.saveReadHistory(book, false);
    await File('${manager.path}/0.jpg.part').writeAsString('partial');
    await File('${manager.path}/1.jpg').writeAsString('page');
    final path = await exportDataToFile(true, '$root/test.picadata');
    final out = '$root/restore';
    await extractZipFile(path, out);
    expect(await File('$out/download/0.jpg.part').exists(), isFalse);
    expect(await File('$out/download/1.jpg').readAsString(), 'page');
    expect(
      (jsonDecode(await File('$out/appdata').readAsString())
          as Map)['backupFormat'],
      1,
    );
    final restored = sqlite3.open('$out/history.db', mode: OpenMode.readOnly);
    try {
      expect(
        restored.select('SELECT page FROM history WHERE target = ?', [
          'book',
        ]).single['page'],
        37,
      );
    } finally {
      restored.dispose();
    }
  });
  test('导出同名章节时内容各自保留，封面仍在根目录', () async {
    for (final ep in ['1', '2']) {
      await Directory('$root/comic/$ep').create(recursive: true);
      await File('$root/comic/$ep/0.jpg').writeAsString(ep);
    }
    await File('$root/comic/cover.jpg').writeAsString('cover');
    final item = ExportComicData(
      'book',
      root,
      'demo',
      ['extra', 'extra'],
      'comic',
      extension: 'cbz',
      comicInfoXml: '<ComicInfo/>',
    );
    expect(await runningExportComic(item), isTrue);
    await extractZipFile('$root/demo.cbz', '$root/books');
    for (final entry in {
      'cover.jpg': 'cover',
      'extra/0.jpg': '1',
      'extra (2)/0.jpg': '2',
      'ComicInfo.xml': '<ComicInfo/>',
    }.entries) {
      expect(
        await File('$root/books/${entry.key}').readAsString(),
        entry.value,
      );
    }
  });
}
