import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/download_location_prompt.dart';

void main() {
  test('only an unused default library can prompt', () {
    bool prompt({
      String path = '',
      int count = 0,
      bool queued = false,
      bool available = true,
    }) => needsDownloadChoice(
      path: path,
      count: count,
      queued: queued,
      available: available,
    );
    expect(prompt(), isTrue);
    expect(prompt(path: '/library'), isFalse);
    expect(prompt(count: 1), isFalse);
    expect(prompt(queued: true), isFalse);
    expect(prompt(available: false), isFalse);
  });

  testWidgets('cancel, private, and public choices are distinct', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    for (final option in {
      '取消': null,
      '使用私有目录': false,
      '选择公共目录': true,
    }.entries) {
      final choice = showDownloadChoice(tester.element(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      expect(find.textContaining('卸载应用'), findsOneWidget);
      await tester.tap(find.text(option.key));
      await tester.pumpAndSettle();
      expect(await choice, option.value);
    }
  });
}
