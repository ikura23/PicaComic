// 第十批缓存与页面资源释放回归：
// 1. 设置页代理/缓存限制弹窗在路由重建时复用控制器，退场动画结束后才释放；
// 2. 缓存管理在合成临时数据上的写入、前缀删除与容量淘汰行为；
// 全部使用合成数据与临时目录，不读取用户数据、不联网，结束后清理。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/components.dart' show AdaptiveSwitch;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

class _TextControllerTracker {
  final Set<Object> created = <Object>{};
  final Set<Object> disposed = <Object>{};
  bool _attached = false;

  void attach() {
    if (!kFlutterMemoryAllocationsEnabled) return;
    FlutterMemoryAllocations.instance.addListener(_onEvent);
    _attached = true;
  }

  void detach() {
    if (_attached) {
      FlutterMemoryAllocations.instance.removeListener(_onEvent);
      _attached = false;
    }
  }

  void reset() {
    created.clear();
    disposed.clear();
  }

  void _onEvent(ObjectEvent event) {
    final object = event.object;
    if (object is! TextEditingController) return;
    if (event is ObjectCreated) {
      created.add(object);
    } else if (event is ObjectDisposed) {
      disposed.add(object);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> originalSettings;

  setUp(() {
    originalSettings = List<String>.from(appdata.settings);
    appdata.settings[50] = 'cn';
    appdata.settings[91] = '0';
  });

  tearDown(() {
    appdata.settings = originalSettings;
  });

  testWidgets('代理弹窗路由重建复用同一输入控制器，退场动画结束后释放', (tester) async {
    final tracker = _TextControllerTracker()..attach();
    addTearDown(tracker.detach);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => setProxy(context),
                child: const Text('open-proxy'),
              ),
            ),
          ),
        ),
      ),
    );
    tracker.reset();

    await tester.tap(find.text('open-proxy'));
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    expect(fieldFinder, findsOneWidget);
    final controller = tester.widget<TextField>(fieldFinder).controller!;

    final route = ModalRoute.of(tester.element(fieldFinder))!;
    for (var i = 0; i < 12; i++) {
      route.changedExternalState();
      await tester.pump();
    }
    expect(
      tracker.created,
      {controller},
      reason: '路由因外部状态重建时不应重复创建输入控制器',
    );
    expect(
      identical(tester.widget<TextField>(fieldFinder).controller, controller),
      isTrue,
    );

    final switchFinder = find.byType(AdaptiveSwitch);
    expect(switchFinder, findsOneWidget);
    final before = tester.widget<TextField>(fieldFinder).readOnly;
    await tester.tap(switchFinder);
    await tester.pump();
    expect(tester.widget<TextField>(fieldFinder).readOnly, !before);

    Navigator.of(tester.element(fieldFinder)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      () => controller.addListener(() {}),
      returnsNormally,
      reason: '退场动画尚未结束时不应提前释放输入控制器',
    );
    await tester.pumpAndSettle();
    expect(
      () => controller.addListener(() {}),
      throwsFlutterError,
      reason: '弹窗路由卸载后应释放输入控制器',
    );
    expect(tracker.disposed, contains(controller));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('缓存限制弹窗退场动画结束后释放输入控制器与焦点节点', (tester) async {
    final tracker = _TextControllerTracker()..attach();
    addTearDown(tracker.detach);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(body: SizedBox()),
      ),
    );
    tracker.reset();

    setCacheLimit();
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    expect(fieldFinder, findsOneWidget);
    final textField = tester.widget<TextField>(fieldFinder);
    final controller = textField.controller!;
    final focusNode = textField.focusNode!;

    final route = ModalRoute.of(tester.element(fieldFinder))!;
    for (var i = 0; i < 12; i++) {
      route.changedExternalState();
      await tester.pump();
    }
    expect(tracker.created, {controller}, reason: '弹窗路由重建不应重复创建输入控制器');

    await tester.enterText(fieldFinder, '42');
    await tester.pump();
    expect(controller.text, '42');

    Navigator.of(tester.element(fieldFinder)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      () => controller.addListener(() {}),
      returnsNormally,
      reason: '退场动画尚未结束时不应提前释放输入控制器',
    );
    expect(
      () => focusNode.addListener(() {}),
      returnsNormally,
      reason: '退场动画尚未结束时不应提前释放焦点节点',
    );
    await tester.pumpAndSettle();
    expect(
      () => controller.addListener(() {}),
      throwsFlutterError,
      reason: '弹窗路由卸载后应释放输入控制器',
    );
    expect(
      () => focusNode.addListener(() {}),
      throwsFlutterError,
      reason: '弹窗路由卸载后应释放焦点节点',
    );
    expect(tracker.disposed, contains(controller));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('缓存管理器在合成数据上完成写入、前缀删除与容量淘汰', () async {
    final root = await Directory.systemTemp.createTemp('pica-perf10-cache-');
    final stopwatch = Stopwatch()..start();
    try {
      final cacheDir = Directory('${root.path}/cache')..createSync();
      final manager = CacheManager.createForTest(
        cacheDir.path,
        '${root.path}/cache.db',
      );
      await manager.checkCache();

      const entries = 32;
      final data = Uint8List.fromList(List<int>.filled(256, 7));
      for (var i = 0; i < entries; i++) {
        await manager.writeCache('page-$i', data);
      }
      final writeMs = stopwatch.elapsedMilliseconds;
      expect(manager.currentSize, entries * data.length);
      expect(await manager.findCache('page-1'), isNotNull);

      await manager.writeCache(
        'page-0',
        Uint8List.fromList(List<int>.filled(128, 3)),
      );
      expect(manager.currentSize, (entries - 1) * 256 + 128);

      final removed = await manager.deleteByPrefix('page-1');
      expect(removed, 11);
      expect(await manager.findCache('page-1'), isNull);
      expect(await manager.findCache('page-0'), isNotNull);

      manager.setLimitSize(0);
      await manager.checkCache();
      expect(manager.currentSize, 0);
      expect(await manager.findCache('page-0'), isNull);

      // ignore: avoid_print
      print(
        '[perf10] cache entries=$entries bytes=${entries * 256} '
        'writeMs=$writeMs totalMs=${stopwatch.elapsedMilliseconds}',
      );
    } finally {
      CacheManager.instance = null;
      try {
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      } catch (_) {}
    }
  });
}
