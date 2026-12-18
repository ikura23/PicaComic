import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/scrollable_list/scrollable_positioned_list.dart';

void main() {
  for (final wrap in [false, true]) {
    testWidgets('长列表跳转后仍能继续翻页 shrinkWrap=$wrap', (tester) async {
      final pages = ItemScrollController();
      final scroll = ScrollController();
      final positions = ItemPositionsListener.create();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScrollablePositionedList.builder(
              scrollController: scroll,
              itemScrollController: pages,
              itemPositionsListener: positions,
              itemCount: 1000,
              shrinkWrap: wrap,
              minCacheExtent: 350,
              itemBuilder: (_, i) => SizedBox(height: 200, child: Text('第$i页')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(scroll.positions, hasLength(1));
      pages.jumpTo(index: 500);
      await tester.pumpAndSettle();
      expect(find.text('第500页').hitTestable(), findsOneWidget);
      final move = pages.scrollTo(
        index: 812,
        duration: const Duration(milliseconds: 240),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await move;
      expect(scroll.positions, hasLength(1));
      expect(find.text('第812页').hitTestable(), findsOneWidget);
      scroll.jumpTo(scroll.offset + 220);
      await tester.pumpAndSettle();
      expect(find.text('第813页').hitTestable(), findsOneWidget);
      const duration = Duration(milliseconds: 240);
      final earlier = pages.scrollTo(index: 45, duration: duration);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final latest = pages.scrollTo(index: 275, duration: duration);
      await tester.pumpAndSettle();
      await Future.wait([earlier, latest]);
      expect(scroll.positions, hasLength(1));
      expect(find.text('第275页').hitTestable(), findsOneWidget);
      final leaving = pages.scrollTo(index: 13, duration: duration);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await leaving;
      expect(tester.takeException(), isNull);
      expect(scroll.hasClients, isFalse);
    });
  }
}
