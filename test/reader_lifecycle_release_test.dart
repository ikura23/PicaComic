import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

import 'support/slim_fixtures_native_texture.dart';

class _FakeReadingData extends Fake implements ReadingData {}

class _ReaderLifecycleHost extends StatefulWidget {
  const _ReaderLifecycleHost({required this.logic});

  final ComicReadingPageLogic logic;

  @override
  State<_ReaderLifecycleHost> createState() => _ReaderLifecycleHostState();
}

class _ReaderLifecycleHostState extends State<_ReaderLifecycleHost> {
  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        for (var i = 0; i < 3; i++)
          Positioned(
            left: i * 70.0,
            top: 0,
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/reader_lifecycle/page_$i.gif',
              width: 60,
              height: 60,
              viewportWindow: widget.logic.animatedViewportNotifier,
              pageIndex: i,
            ),
          ),
      ],
    );
  }

  @override
  void dispose() {
    widget.logic.disposeResources();
    widget.logic.dispose();
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, null);
    NativeAnimatedTextureBridge.resetForTest();
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
  });

  testWidgets('多动图共享视口退出：全部原生纹理释放一次且不残留监听', (tester) async {
    final savedSettings = List<String>.of(appdata.settings);
    addTearDown(() => appdata.settings = savedSettings);
    appdata.settings[9] = '1';
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);

    var nextId = 100;
    final open = <int>{};
    final disposed = <int>[];
    var updateCount = 0;
    final messenger = TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      NativeAnimatedTextureBridge.channel,
      (MethodCall call) async {
        switch (call.method) {
          case 'create':
            final id = nextId++;
            open.add(id);
            return textureResult(
              textureId: id,
              width: 60,
              height: 60,
              decodeWidth: 120,
              decodeHeight: 120,
            );
          case 'update':
            updateCount++;
            return null;
          case 'dispose':
            final id = (call.arguments as Map)['textureId'] as int;
            disposed.add(id);
            open.remove(id);
            return null;
          default:
            return null;
        }
      },
    );

    final logic = ComicReadingPageLogic(1, _FakeReadingData(), 1, () {});
    logic.urls = ['page0', 'page1', 'page2'];
    logic.animatedViewportNotifier.value = const AnimatedViewportWindow(
      playingPages: <int>{0, 1},
      residentPages: <int>{0, 1, 2},
    );
    addTearDown(() {
      logic.disposeResources();
      logic.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(home: _ReaderLifecycleHost(logic: logic)),
    );
    await tester.pump();
    await tester.pump();
    expect(open, hasLength(3), reason: '多张动图应同时驻留原生纹理');
    expect(find.byType(Texture), findsNWidgets(3));

    // 退出阅读器：子树卸载后由宿主的 dispose 释放逻辑资源。
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    expect(open, isEmpty, reason: '退出后所有动图原生纹理都应释放');
    expect(disposed, hasLength(3), reason: '每张纹理只应销毁一次');
    expect(disposed.toSet(), {100, 101, 102});
    expect(tester.takeException(), isNull);

    final updateAfterExit = updateCount;
    AnimatedPlaybackSpeedController.instance.setSpeed(2.0);
    animatedPlaybackActive.value = false;
    await tester.pump();
    expect(updateCount, updateAfterExit, reason: '退出后不得残留倍速/播放监听');
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('退出后晚到微任务、索引写入、内存压力与重复释放均安全', (tester) async {
    final savedSettings = List<String>.of(appdata.settings);
    addTearDown(() => appdata.settings = savedSettings);
    appdata.settings[9] = '1';
    appdata.settings[33] = '1';

    final logic = ComicReadingPageLogic(1, _FakeReadingData(), 1, () {});
    logic.urls = ['page0', 'page1', 'page2'];
    // 退出前已排队：页面切换微任务、旧 PageController 延迟释放、自动翻页计时等待。
    logic.jumpByDeviceType(2);
    logic.replacePageController(2);
    logic.runningAutoPageTurning = true;
    logic.autoPageTurning();

    logic.disposeResources();
    logic.dispose();

    await tester.pump(const Duration(milliseconds: 150));

    expect(tester.takeException(), isNull, reason: '晚到微任务不得操作已释放控制器');

    expect(() {
      logic.index = 2;
      logic.syncAnimatedViewport();
      logic.refresh_();
      logic.jumpToNextPage();
      logic.jumpToLastPage();
      logic.jumpToNextChapter();
      logic.jumpToChapter(2);
      logic.change();
    }, returnsNormally);
    expect(logic.index, 1, reason: '退出后的迟到页码更新应被忽略');

    ReaderMemoryPressureBus.instance.notifyMemoryPressure();
    expect(tester.takeException(), isNull, reason: '退出后不得仍被内存压力总线持有');

    logic.disposeResources();
    await tester.pump();
    expect(tester.takeException(), isNull, reason: '重复释放资源应保持幂等');
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
