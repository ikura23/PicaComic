// 26121717 SLIM4 回归：普通评论与章节评论管理页的离线 UI 行为。
// 仅使用公开页面和临时目录夹具，不读取真实用户数据、不触发网络。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<Map<String, dynamic>> _comments(int count, String prefix) {
  return List.generate(count, (i) {
    return <String, dynamic>{
      'userName': '$prefix-user-$i',
      'content': '$prefix-comment-$i',
      'time': '2025-01-01 12:0$i',
    };
  });
}

void _writeComicFixture({
  required String sourceKey,
  required String comicId,
  required String comicName,
  required DateTime savedAt,
  required int commentCount,
}) {
  var dir = Directory('${App.dataPath}/comic_comments/${sourceKey}_$comicId');
  dir.createSync(recursive: true);
  var data = <String, dynamic>{
    'sourceKey': sourceKey,
    'comicId': comicId,
    'comicName': comicName,
    'savedAt': savedAt.toIso8601String(),
    'comments': _comments(commentCount, comicId),
  };
  File('${dir.path}/comments.json').writeAsStringSync(jsonEncode(data));
}

void _writeChapterFixture({
  required String sourceKey,
  required String comicId,
  required String epId,
  required String comicName,
  required String chapterTitle,
  required DateTime savedAt,
  required int commentCount,
}) {
  var dir = Directory('${App.dataPath}/chapter_comments/${sourceKey}_$comicId');
  dir.createSync(recursive: true);
  var data = <String, dynamic>{
    'sourceKey': sourceKey,
    'comicId': comicId,
    'epId': epId,
    'comicName': comicName,
    'chapterTitle': chapterTitle,
    'savedAt': savedAt.toIso8601String(),
    'isLocked': false,
    'comments': _comments(commentCount, epId),
  };
  File('${dir.path}/$epId.json').writeAsStringSync(jsonEncode(data));
}

File _comicJson(String sourceKey, String comicId) =>
    File('${App.dataPath}/comic_comments/${sourceKey}_$comicId/comments.json');

Directory _chapterDir(String sourceKey, String comicId) =>
    Directory('${App.dataPath}/chapter_comments/${sourceKey}_$comicId');

Future<void> _pumpPage(WidgetTester tester, Widget page) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: MediaQuery(
        data: const MediaQueryData(size: Size(390, 844)),
        child: page,
      ),
    ),
  );
  for (var i = 0; i < 1500; i++) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
  await tester.pump();
  expect(find.byType(CircularProgressIndicator), findsNothing);
}

Future<void> _disposePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 300; i++) {
    if (done()) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pump();
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  void clearFixtures() {
    for (var name in ['comic_comments', 'chapter_comments']) {
      var dir = Directory('${temp.path}/$name');
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    }
  }

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('pica-slim4-comments-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    appdata.settings[50] = 'cn';
    appdata.settings[103] = '0';
  });

  setUp(clearFixtures);

  tearDownAll(() async {
    await appdata.flushPendingSettingsWrite();
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('普通评论管理页', () {
    testWidgets('分页按保存时间倒序，搜索漫画名/ID并回到第一页，无结果提示', (tester) async {
      for (var i = 0; i < 21; i++) {
        _writeComicFixture(
          sourceKey: 'picacg',
          comicId: i == 5 ? 'cid-needle' : 'cid-$i',
          comicName: i == 5
              ? 'Needle Comic'
              : 'Comic ${i.toString().padLeft(2, '0')}',
          savedAt: DateTime(2025, 1, i + 1),
          commentCount: i == 5 ? 2 : 1,
        );
      }

      await _pumpPage(tester, const ComicCommentsManagerPage());
      expect(tester.takeException(), isNull);
      expect(find.text('已保存的普通评论'), findsOneWidget);
      expect(find.textContaining('共 21 / 21 个漫画, 22 / 22 条评论'), findsOneWidget);
      expect(find.text('页面 1 / 2'), findsWidgets);
      expect(find.text('Comic 20'), findsOneWidget);

      await tester.tap(find.text('前进').first);
      await tester.pump();
      expect(find.text('页面 2 / 2'), findsWidgets);
      expect(find.text('Comic 00'), findsOneWidget);
      expect(find.text('Comic 20'), findsNothing);

      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pump();
      expect(find.textContaining('共 1 / 21 个漫画, 2 / 22 条评论'), findsOneWidget);
      expect(find.text('页面 1 / 1'), findsWidgets);
      expect(find.text('Needle Comic'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'CID-NEEDLE');
      await tester.pump();
      expect(find.textContaining('共 1 / 21 个漫画, 2 / 22 条评论'), findsOneWidget);
      expect(find.text('Needle Comic'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '不存在的关键词');
      await tester.pump();
      expect(find.text('没有匹配的搜索结果'), findsOneWidget);
      expect(find.text('页面 1 / 1'), findsNothing);

      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(find.textContaining('共 21 / 21 个漫画, 22 / 22 条评论'), findsOneWidget);
      expect(find.text('页面 1 / 2'), findsWidgets);
      expect(find.text('Comic 20'), findsOneWidget);
      await _disposePage(tester);
    });

    testWidgets('单条与全部删除取消后保留数据，确认框文案保持普通评论模型', (tester) async {
      _writeComicFixture(
        sourceKey: 'picacg',
        comicId: 'cancel-comic',
        comicName: '取消测试漫画',
        savedAt: DateTime(2025, 1, 2),
        commentCount: 2,
      );

      await _pumpPage(tester, const ComicCommentsManagerPage());
      expect(find.text('取消测试漫画'), findsOneWidget);
      expect(find.textContaining('picacg · 2条评论'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.delete).first);
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsOneWidget);
      expect(
        find.text('确定要删除《取消测试漫画》的 2 条评论吗？'),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsNothing);
      expect(find.text('取消测试漫画'), findsOneWidget);
      expect(_comicJson('picacg', 'cancel-comic').existsSync(), isTrue);

      await tester.tap(find.byIcon(Icons.delete_forever));
      await tester.pumpAndSettle();
      expect(find.text('确认删除全部'), findsOneWidget);
      expect(
        find.text('确定要删除所有已保存的普通评论吗？此操作不可恢复。'),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('确认删除全部'), findsNothing);
      expect(find.text('取消测试漫画'), findsOneWidget);
      expect(_comicJson('picacg', 'cancel-comic').existsSync(), isTrue);
      await _disposePage(tester);
    });

    testWidgets('无数据时显示普通评论空状态且不显示搜索与删除全部', (tester) async {
      await _pumpPage(tester, const ComicCommentsManagerPage());
      expect(find.byIcon(Icons.folder_open), findsOneWidget);
      expect(find.text('暂无已保存的评论'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byIcon(Icons.delete_forever), findsNothing);
      await _disposePage(tester);
    });
  });

  group('章节评论管理页', () {
    testWidgets('按漫画分组分页，搜索可命中章节名与章节ID并保持章节汇总差异', (tester) async {
      for (var i = 0; i < 21; i++) {
        _writeChapterFixture(
          sourceKey: 'picacg',
          comicId: 'mc-$i',
          epId: i == 3 ? 'ep-needle' : 'ep-$i',
          comicName: 'Chapter Comic ${i.toString().padLeft(2, '0')}',
          chapterTitle: i == 3 ? 'Needle Chapter' : 'Chapter Title $i',
          savedAt: DateTime(2025, 1, i + 1),
          commentCount: 1,
        );
      }

      await _pumpPage(tester, const ChapterCommentsManagerPage());
      expect(tester.takeException(), isNull);
      expect(find.text('已保存的章节评论'), findsOneWidget);
      expect(find.textContaining('共 21 / 21 个漫画, 21 / 21 个章节'), findsOneWidget);
      expect(find.text('页面 1 / 2'), findsWidgets);
      expect(find.text('Chapter Comic 20'), findsOneWidget);

      await tester.tap(find.text('前进').first);
      await tester.pump();
      expect(find.text('页面 2 / 2'), findsWidgets);
      expect(find.text('Chapter Comic 00'), findsOneWidget);
      expect(find.text('Chapter Comic 20'), findsNothing);

      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pump();
      expect(find.textContaining('共 1 / 21 个漫画, 1 / 21 个章节'), findsOneWidget);
      expect(find.text('页面 1 / 1'), findsWidgets);
      expect(find.text('Chapter Comic 03'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'EP-NEEDLE');
      await tester.pump();
      expect(find.textContaining('共 1 / 21 个漫画, 1 / 21 个章节'), findsOneWidget);
      expect(find.text('Chapter Comic 03'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '不存在的关键词');
      await tester.pump();
      expect(find.text('没有匹配的搜索结果'), findsOneWidget);
      expect(find.text('页面 1 / 1'), findsNothing);

      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(find.textContaining('共 21 / 21 个漫画, 21 / 21 个章节'), findsOneWidget);
      expect(find.text('页面 1 / 2'), findsWidgets);
      expect(find.text('Chapter Comic 20'), findsOneWidget);
      await _disposePage(tester);
    });

    testWidgets('漫画分组单条与全部删除取消后保留章节数据，确认框文案保持章节模型', (tester) async {
      _writeChapterFixture(
        sourceKey: 'picacg',
        comicId: 'cancel-comic',
        epId: 'ep-1',
        comicName: '章节取消测试漫画',
        chapterTitle: '第 1 章',
        savedAt: DateTime(2025, 1, 2),
        commentCount: 1,
      );
      _writeChapterFixture(
        sourceKey: 'picacg',
        comicId: 'cancel-comic',
        epId: 'ep-2',
        comicName: '章节取消测试漫画',
        chapterTitle: '第 2 章',
        savedAt: DateTime(2025, 1, 3),
        commentCount: 1,
      );

      await _pumpPage(tester, const ChapterCommentsManagerPage());
      expect(find.textContaining('共 1 / 1 个漫画, 2 / 2 个章节'), findsOneWidget);
      expect(find.text('章节取消测试漫画'), findsOneWidget);
      expect(find.text('picacg · 2个章节'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.delete).first);
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsOneWidget);
      expect(
        find.text('确定要删除《章节取消测试漫画》及其所有 2 个章节的评论吗？'),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsNothing);
      expect(find.text('章节取消测试漫画'), findsOneWidget);
      expect(_chapterDir('picacg', 'cancel-comic').existsSync(), isTrue);
      expect(
        File('${_chapterDir('picacg', 'cancel-comic').path}/ep-1.json')
            .existsSync(),
        isTrue,
      );

      await tester.tap(find.byIcon(Icons.delete_forever));
      await tester.pumpAndSettle();
      expect(find.text('确认删除全部'), findsOneWidget);
      expect(
        find.text('确定要删除所有已保存的章节评论吗？此操作不可恢复。'),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('确认删除全部'), findsNothing);
      expect(find.text('章节取消测试漫画'), findsOneWidget);
      expect(_chapterDir('picacg', 'cancel-comic').existsSync(), isTrue);
      await _disposePage(tester);
    });

    testWidgets('无数据时显示章节评论空状态且不显示搜索与删除全部', (tester) async {
      await _pumpPage(tester, const ChapterCommentsManagerPage());
      expect(find.byIcon(Icons.folder_open), findsOneWidget);
      expect(find.text('暂无已保存的评论'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byIcon(Icons.delete_forever), findsNothing);
      await _disposePage(tester);
    });
  });

  group('全部删除隔离', () {
    testWidgets('确认删除全部普通评论后章节评论数据与页面不受影响', (tester) async {
      _writeComicFixture(
        sourceKey: 'picacg',
        comicId: 'isolated-comic',
        comicName: '隔离普通漫画',
        savedAt: DateTime(2025, 1, 2),
        commentCount: 2,
      );
      _writeChapterFixture(
        sourceKey: 'picacg',
        comicId: 'isolated-comic',
        epId: 'ep-keep',
        comicName: '隔离章节漫画',
        chapterTitle: '保留的章节',
        savedAt: DateTime(2025, 1, 3),
        commentCount: 1,
      );

      await _pumpPage(tester, const ComicCommentsManagerPage());
      expect(find.text('隔离普通漫画'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.delete_forever));
      await tester.pumpAndSettle();
      expect(find.text('确认删除全部'), findsOneWidget);
      await tester.tap(find.text('全部删除'));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('暂无已保存的评论').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(_comicJson('picacg', 'isolated-comic').existsSync(), isFalse);

      var chapterFile =
          File('${_chapterDir('picacg', 'isolated-comic').path}/ep-keep.json');
      expect(chapterFile.existsSync(), isTrue);
      var chapterData =
          jsonDecode(chapterFile.readAsStringSync()) as Map<String, dynamic>;
      expect(chapterData['comicName'], '隔离章节漫画');
      expect((chapterData['comments'] as List).length, 1);
      await _disposePage(tester);

      await _pumpPage(tester, const ChapterCommentsManagerPage());
      expect(find.text('隔离章节漫画'), findsOneWidget);
      expect(find.textContaining('共 1 / 1 个漫画, 1 / 1 个章节'), findsOneWidget);
      await _disposePage(tester);
    });

    testWidgets('确认删除全部章节评论后普通评论数据与页面不受影响', (tester) async {
      _writeComicFixture(
        sourceKey: 'picacg',
        comicId: 'isolated-comic',
        comicName: '隔离普通漫画',
        savedAt: DateTime(2025, 1, 2),
        commentCount: 2,
      );
      _writeChapterFixture(
        sourceKey: 'picacg',
        comicId: 'isolated-comic',
        epId: 'ep-remove',
        comicName: '隔离章节漫画',
        chapterTitle: '删除的章节',
        savedAt: DateTime(2025, 1, 3),
        commentCount: 1,
      );

      await _pumpPage(tester, const ChapterCommentsManagerPage());
      expect(find.text('隔离章节漫画'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.delete_forever));
      await tester.pumpAndSettle();
      expect(find.text('确认删除全部'), findsOneWidget);
      await tester.tap(find.text('全部删除'));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('暂无已保存的评论').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(_chapterDir('picacg', 'isolated-comic').existsSync(), isFalse);

      var comicFile = _comicJson('picacg', 'isolated-comic');
      expect(comicFile.existsSync(), isTrue);
      var comicData =
          jsonDecode(comicFile.readAsStringSync()) as Map<String, dynamic>;
      expect(comicData['comicName'], '隔离普通漫画');
      expect((comicData['comments'] as List).length, 2);
      await _disposePage(tester);

      await _pumpPage(tester, const ComicCommentsManagerPage());
      expect(find.text('隔离普通漫画'), findsOneWidget);
      expect(find.textContaining('共 1 / 1 个漫画, 2 / 2 条评论'), findsOneWidget);
      await _disposePage(tester);
    });
  });
}
