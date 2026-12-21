import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/components.dart' show OverlayWidget;
import 'package:pica_comic/components/page_number_dialog.dart';

Future<BuildContext> _pumpHost(WidgetTester tester) async {
  late BuildContext hostContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true),
      builder: (context, child) => OverlayWidget(child!),
      home: Builder(
        builder: (context) {
          hostContext = context;
          return const Scaffold(body: SizedBox());
        },
      ),
    ),
  );
  return hostContext;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;

  setUp(() {
    originalLanguage = appdata.settings[50];
    appdata.settings[50] = 'cn';
  });

  tearDown(() {
    appdata.settings[50] = originalLanguage;
  });

  testWidgets('页码弹窗保留当前页预填、数字过滤并返回合法页码', (tester) async {
    final context = await _pumpHost(tester);
    final future = showPageNumberDialog(context, 5, initialPage: 3);
    await tester.pumpAndSettle();

    expect(find.text('输入页码'), findsOneWidget);
    expect(find.text('页码'), findsOneWidget);
    expect(find.text('确认'), findsOneWidget);

    final fieldFinder = find.byType(TextField);
    final field = tester.widget<TextField>(fieldFinder);
    expect(field.controller?.text, '3');
    expect(field.keyboardType, TextInputType.number);
    expect(field.inputFormatters, hasLength(1));
    expect(
      field.inputFormatters!.single,
      isA<FilteringTextInputFormatter>(),
    );
    expect(field.decoration?.labelText, '页码');
    expect(field.decoration?.hintText, '1-5');

    final contentPadding = tester.widget<Padding>(
      find.ancestor(of: fieldFinder, matching: find.byType(Padding)).first,
    );
    expect(
      contentPadding.padding,
      const EdgeInsets.symmetric(horizontal: 16),
    );

    await tester.enterText(fieldFinder, 'a12b');
    await tester.pump();
    expect(field.controller?.text, '12');

    await tester.enterText(fieldFinder, '5');
    await tester.pump();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(await future, 5);
  });

  testWidgets('合法边界值1与最大页均原样返回', (tester) async {
    final context = await _pumpHost(tester);
    for (final page in [1, 5]) {
      final future = showPageNumberDialog(context, 5, initialPage: 3);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '$page');
      await tester.pump();
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(await future, page);
    }
  });

  testWidgets('空值、0和越界值提示页码无效并保留弹窗，关闭返回 null', (tester) async {
    final context = await _pumpHost(tester);
    final future = showPageNumberDialog(context, 5, initialPage: 2);
    await tester.pumpAndSettle();

    var completed = false;
    int? result;
    future.then((value) {
      completed = true;
      result = value;
    });

    for (final input in ['', '0', '6']) {
      await tester.enterText(find.byType(TextField), input);
      await tester.pump();
      await tester.tap(find.text('确认'));
      await tester.pump();
      expect(completed, isFalse, reason: '非法输入 "$input" 不应关闭弹窗');
      expect(find.text('页码无效'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('页码无效'), findsNothing);
    }

    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(result, isNull);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('每次打开都按当前页重新预填，取消后可再次打开', (tester) async {
    final context = await _pumpHost(tester);
    final first = showPageNumberDialog(context, 9, initialPage: 2);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '2');
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(await first, isNull);

    final second = showPageNumberDialog(context, 9, initialPage: 7);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '7');
    await tester.enterText(find.byType(TextField), '9');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(await second, 9);
  });

  testWidgets('未传初始页时输入框为空', (tester) async {
    final context = await _pumpHost(tester);
    final future = showPageNumberDialog(context, 3);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, isEmpty);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(await future, isNull);
  });
}
