// 5.2.1 收藏与分页接管回归：对话框预填与控制器生命周期。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/pages/favorites/local_favorites.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> savedSettings;

  setUp(() {
    savedSettings = List<String>.of(appdata.settings);
    if (appdata.settings.length > 103) {
      appdata.settings[103] = '0';
    }
  });

  tearDown(() {
    appdata.settings = savedSettings;
  });

  testWidgets('重命名对话框保留旧名称预填并在卸载时释放控制器', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: RenameFolderDialog('旧收藏夹')),
      ),
    );
    await tester.pump();
    expect(find.text('重命名'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '旧收藏夹');

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox())),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('创建收藏夹对话框保留标签、导入入口与提交按钮', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: CreateFolderDialog()),
      ),
    );
    await tester.pump();
    expect(find.text('创建收藏夹'), findsOneWidget);
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('从文件导入'), findsOneWidget);
    expect(find.text('从网络导入'), findsOneWidget);
    expect(find.text('提交'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, isEmpty);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox())),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
