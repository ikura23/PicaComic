// 5.2.1 收藏系统瘦身后的行为回归：共享标签编辑主体。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/favorites/local_favorites.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('标签编辑主体支持加号新增、回车新增、空输入忽略与删除', (tester) async {
    final tags = <String>['纯爱'];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FavoriteTagsEditor(tags: tags),
        ),
      ),
    );
    expect(find.text('纯爱'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '动作');
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(tags, ['纯爱', '动作']);
    expect(find.text('动作'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      isEmpty,
    );

    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(tags, ['纯爱', '动作']);

    await tester.enterText(find.byType(TextField), '动作');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    // 保留原入口语义：允许重复标签，直接修改传入的原列表。
    expect(tags, ['纯爱', '动作', '动作']);

    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pump();
    expect(tags, ['动作', '动作']);
    expect(find.text('纯爱'), findsNothing);
  });

  testWidgets('标签编辑主体在空标签列表时可正常新增', (tester) async {
    final tags = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FavoriteTagsEditor(tags: tags, horizontalPadding: 36),
        ),
      ),
    );
    expect(find.byIcon(Icons.close), findsNothing);
    await tester.enterText(find.byType(TextField), '标签');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(tags, ['标签']);
    expect(find.text('标签'), findsOneWidget);
  });
}
