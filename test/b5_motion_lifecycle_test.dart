// B5 动图生命周期与后台内存专项回归测试。
//
// 覆盖：
// 1. NativeAnimatedImageWidget 的 _activeCreateToken 并发去重与离屏/销毁竞态；
// 2. ComicImage 切换图片时解绑旧 ImageStream、释放旧帧、不沿用旧比例；
// 3. 低内存广播触发阅读器收缩视口并立即释放非可见动图纹理。

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

class _FakeReadingData extends Fake implements ReadingData {}

Map<String, dynamic> _texturePayload(int textureId) {
  return <String, dynamic>{
    'textureId': textureId,
    'width': 100,
    'height': 200,
    'decodeWidth': 200,
    'decodeHeight': 400,
  };
}

class _RecordedCall {
  _RecordedCall(this.method, this.arguments);

  final String method;
  final Object? arguments;

  Map<String, dynamic> get args => (arguments as Map).cast<String, dynamic>();
}

List<_RecordedCall> _installHandler(
  Future<Object?> Function(MethodCall call) handler,
) {
  final calls = <_RecordedCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, (
        MethodCall call,
      ) async {
        calls.add(_RecordedCall(call.method, call.arguments));
        return handler(call);
      });
  return calls;
}

/// 受控 ImageStreamCompleter：记录监听器增减与销毁，并允许测试主动推帧。
class _TrackingCompleter extends ImageStreamCompleter {
  int added = 0;
  int removed = 0;
  int disposed = 0;

  int get activeListeners => added - removed;

  void push(ui.Image image) {
    setImage(ImageInfo(image: image, scale: 1.0));
  }

  @override
  void addListener(ImageStreamListener listener) {
    added++;
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    removed++;
    super.removeListener(listener);
  }

  @override
  void onDisposed() {
    disposed++;
    super.onDisposed();
  }
}

/// 绕过 ImageCache 的测试提供者：每次 resolve 默认生成新的受控流，
/// 以便精确断言 ComicImage 自己挂载/解绑监听器的行为。
class _StreamProvider extends ImageProvider<_StreamProvider> {
  _StreamProvider(this.id);

  final String id;
  final List<_TrackingCompleter> completers = <_TrackingCompleter>[];

  @override
  Future<_StreamProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_StreamProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _StreamProvider key,
    ImageDecoderCallback decode,
  ) {
    throw UnimplementedError('测试提供者通过 resolve 直接返回受控流');
  }

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    _StreamProvider key,
    ImageErrorListener handleError,
  ) {
    final completer = _TrackingCompleter();
    completers.add(completer);
    stream.setCompleter(completer);
  }

  @override
  bool operator ==(Object other) => other is _StreamProvider && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, null);
    NativeAnimatedTextureBridge.resetForTest();
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
    ComicImage.clear();
  });

  group('NativeAnimatedImageWidget 在途创建竞态', () {
    testWidgets('create 在途时重复视口通知只发起一次创建，完成后只保留一个纹理', (tester) async {
      final createCompleter = Completer<Map<String, dynamic>?>();
      final calls = _installHandler((call) {
        if (call.method == 'create') {
          return createCompleter.future;
        }
        return Future<Object?>.value(null);
      });
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [1], totalPages: 10),
      );
      addTearDown(window.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/motion/page1.gif',
              width: 100,
              height: 200,
              viewportWindow: window,
              pageIndex: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));

      // 仍包含第 1 页的视口变化：handle 尚未建立，但存在在途 create，不得重复创建。
      window.value =
          AnimatedViewportWindow.fromVisible(const [1, 2], totalPages: 10);
      await tester.pump();
      window.value =
          AnimatedViewportWindow.fromVisible(const [1], totalPages: 10);
      await tester.pump();
      expect(
        calls.where((c) => c.method == 'create'),
        hasLength(1),
        reason: '同一页 create 在途期间不得重复创建原生解码会话',
      );

      createCompleter.complete(_texturePayload(101));
      await tester.pump();
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 101);
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose'), hasLength(1));
      expect(calls.where((c) => c.method == 'dispose').single.args['textureId'], 101);
      expect(tester.takeException(), isNull);
    });

    testWidgets('create 在途切换文件路径：旧结果晚到仅销毁一次，新路径正常显示', (tester) async {
      final completers = <String, Completer<Map<String, dynamic>?>>{};
      final calls = _installHandler((call) {
        if (call.method == 'create') {
          final path = (call.arguments as Map)['filePath'] as String;
          final completer = Completer<Map<String, dynamic>?>();
          completers[path] = completer;
          return completer.future;
        }
        return Future<Object?>.value(null);
      });

      Widget build(String path) {
        return MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: path,
              width: 100,
              height: 200,
            ),
          ),
        );
      }

      await tester.pumpWidget(build('/tmp/motion/old.gif'));
      await tester.pump();
      expect(completers.keys, ['/tmp/motion/old.gif']);

      await tester.pumpWidget(build('/tmp/motion/new.gif'));
      await tester.pump();
      expect(completers.keys, ['/tmp/motion/old.gif', '/tmp/motion/new.gif']);

      // 旧路径结果晚到：必须立即销毁，不得覆盖新页。
      completers['/tmp/motion/old.gif']!.complete(_texturePayload(201));
      await tester.pump();
      await tester.pump();
      expect(
        calls.where((c) => c.method == 'dispose').map((c) => c.args['textureId']),
        [201],
      );
      expect(find.byType(Texture), findsNothing);

      completers['/tmp/motion/new.gif']!.complete(_texturePayload(202));
      await tester.pump();
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 202);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      final disposed = calls
          .where((c) => c.method == 'dispose')
          .map((c) => c.args['textureId'])
          .toList();
      expect(disposed, [201, 202]);
      expect(disposed.toSet(), {201, 202});
      expect(tester.takeException(), isNull);
    });

    testWidgets('离屏与销毁时在途 create 晚到：结果被回收且不抛异常', (tester) async {
      final createCompleter = Completer<Map<String, dynamic>?>();
      final calls = _installHandler((call) {
        if (call.method == 'create') {
          return createCompleter.future;
        }
        return Future<Object?>.value(null);
      });
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [2], totalPages: 10),
      );
      addTearDown(window.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/motion/page2.gif',
              width: 100,
              height: 200,
              viewportWindow: window,
              pageIndex: 2,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));

      // 先滑出驻留窗口（作废在途创建），随后组件销毁。
      window.value =
          AnimatedViewportWindow.fromVisible(const [8], totalPages: 10);
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      createCompleter.complete(_texturePayload(301));
      await tester.pump();
      await tester.pump();
      final disposed = calls
          .where((c) => c.method == 'dispose')
          .map((c) => c.args['textureId'])
          .toList();
      expect(disposed, [301]);
      expect(find.byType(Texture), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('快速离屏再返回：并发创建结果均被回收，仅最新纹理驻留', (tester) async {
      final createCompleters = <Completer<Map<String, dynamic>?>>[];
      final calls = _installHandler((call) {
        if (call.method == 'create') {
          final completer = Completer<Map<String, dynamic>?>();
          createCompleters.add(completer);
          return completer.future;
        }
        return Future<Object?>.value(null);
      });
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [3], totalPages: 10),
      );
      addTearDown(window.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/motion/page3.gif',
              width: 100,
              height: 200,
              viewportWindow: window,
              pageIndex: 3,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(createCompleters, hasLength(1));

      // 离屏作废旧请求，立即返回又发起新请求，两者并发在途。
      window.value =
          AnimatedViewportWindow.fromVisible(const [9], totalPages: 10);
      await tester.pump();
      window.value =
          AnimatedViewportWindow.fromVisible(const [3], totalPages: 10);
      await tester.pump();
      expect(createCompleters, hasLength(2));

      // 新请求先完成，旧请求后完成：旧纹理必须被销毁。
      createCompleters[1].complete(_texturePayload(402));
      await tester.pump();
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 402);

      createCompleters[0].complete(_texturePayload(401));
      await tester.pump();
      await tester.pump();
      expect(
        calls.where((c) => c.method == 'dispose').map((c) => c.args['textureId']),
        [401],
      );
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 402);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      final disposed = calls
          .where((c) => c.method == 'dispose')
          .map((c) => c.args['textureId'])
          .toList();
      expect(disposed, [401, 402]);
      expect(disposed.toSet().length, disposed.length);
      expect(tester.takeException(), isNull);
    });

    testWidgets('create 失败回退后令牌被清理，后续仍可重建而不卡死', (tester) async {
      var createCount = 0;
      var fallbackCount = 0;
      final calls = _installHandler((call) {
        if (call.method == 'create') {
          createCount++;
          if (createCount == 1) {
            return Future<Object?>.value(null);
          }
          return Future<Object?>.value(_texturePayload(501));
        }
        return Future<Object?>.value(null);
      });
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [4], totalPages: 10),
      );
      addTearDown(window.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/motion/page4.gif',
              width: 100,
              height: 200,
              viewportWindow: window,
              pageIndex: 4,
              onFallback: () => fallbackCount++,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(fallbackCount, 1);
      expect(find.byType(Texture), findsNothing);

      // 失败后再次触发视口同步应允许重新创建（令牌未卡在旧请求上）。
      window.value =
          AnimatedViewportWindow.fromVisible(const [4, 5], totalPages: 10);
      await tester.pump();
      await tester.pump();
      expect(createCount, 2);
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 501);
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose').single.args['textureId'], 501);
      expect(tester.takeException(), isNull);
    });
  });

  group('ComicImage 切换图片解绑旧流', () {
    testWidgets('切换提供者先解绑旧流并释放旧帧，新图按自身比例布局', (tester) async {
      final imageA = (await tester.runAsync(
        () => createTestImage(width: 100, height: 100),
      ))!;
      final imageB = (await tester.runAsync(
        () => createTestImage(width: 200, height: 100),
      ))!;
      addTearDown(imageA.dispose);
      addTearDown(imageB.dispose);

      final providerA = _StreamProvider('A');
      final providerB = _StreamProvider('B');

      Widget build(ImageProvider provider) {
        return MaterialApp(
          home: SingleChildScrollView(
            child: Center(
              child: ComicImage(
                image: provider,
                width: 200,
                fit: BoxFit.contain,
                alignment: Alignment.center,
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(build(providerA));
      await tester.pump();
      final completerA = providerA.completers.single;
      expect(completerA.added, 1);
      expect(completerA.removed, 0);

      completerA.push(imageA.clone());
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(tester.widget<RawImage>(find.byType(RawImage)).height, 200);

      await tester.pumpWidget(build(providerB));
      await tester.pump();
      expect(completerA.removed, 1, reason: '切换图片必须先移除旧流监听');
      expect(completerA.activeListeners, 0);
      expect(completerA.disposed, 1, reason: '旧流失去最后监听后应被销毁');
      expect(find.byType(RawImage), findsNothing, reason: '旧帧应被清空，不得跨页复用');

      final completerB = providerB.completers.single;
      expect(completerB.added, 1);
      expect(completerB.removed, 0);

      completerB.push(imageB.clone());
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(tester.widget<RawImage>(find.byType(RawImage)).height, 100);

      // 旧流已彻底销毁，无法再向当前页面推送过期帧。
      expect(
        () => completerA.push(imageA),
        throwsA(isA<StateError>()),
      );
      await tester.pump();
      expect(tester.widget<RawImage>(find.byType(RawImage)).height, 100);
      expect(completerA.removed, 1);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(completerB.removed, 1);
      expect(completerB.activeListeners, 0);
    });

    testWidgets('连续切换 40 个提供者：旧流监听全部解绑并销毁，无累积泄漏', (tester) async {
      final providers = List<_StreamProvider>.generate(
        40,
        (i) => _StreamProvider('page-$i'),
      );

      Widget build(ImageProvider provider) {
        return MaterialApp(
          home: SingleChildScrollView(
            child: Center(
              child: ComicImage(
                image: provider,
                width: 120,
                fit: BoxFit.contain,
              ),
            ),
          ),
        );
      }

      for (var i = 0; i < providers.length; i++) {
        await tester.pumpWidget(build(providers[i]));
        await tester.pump();
        final current = providers[i].completers.single;
        expect(current.added, 1, reason: '第 $i 页应只挂载一个监听器');
        expect(current.removed, 0);
        if (i > 0) {
          final previous = providers[i - 1].completers.single;
          expect(previous.removed, 1, reason: '第 ${i - 1} 页旧监听必须解绑');
          expect(previous.activeListeners, 0);
          expect(previous.disposed, 1, reason: '第 ${i - 1} 页旧流应被销毁');
        }
      }

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      final last = providers.last.completers.single;
      expect(last.removed, 1);
      expect(last.disposed, 1);
      expect(tester.takeException(), isNull);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('TickerMode 关闭保留流句柄，恢复后复用同一流且不重复监听', (tester) async {
      final completer = _TrackingCompleter();
      // 让 provider 始终返回同一个流。
      final reuseProvider = _ReusingProvider('ticker', completer);

      Widget build(bool enabled) {
        return MaterialApp(
          home: TickerMode(
            enabled: enabled,
            child: SingleChildScrollView(
              child: Center(
                child: ComicImage(
                  image: reuseProvider,
                  width: 120,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(build(true));
      await tester.pump();
      expect(completer.added, 1);
      expect(completer.removed, 0);

      // TickerMode 关闭：解绑监听但通过 keepAlive 句柄保留流，不得销毁。
      await tester.pumpWidget(build(false));
      await tester.pump();
      expect(completer.removed, 1);
      expect(completer.disposed, 0);

      // 恢复：重新监听同一流，不重复挂载。
      await tester.pumpWidget(build(true));
      await tester.pump();
      expect(completer.added, 2);
      expect(completer.activeListeners, 1);
      expect(completer.disposed, 0);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(completer.removed, 2);
      expect(completer.activeListeners, 0);
      expect(completer.disposed, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('低内存压力联动动图纹理释放', () {
    testWidgets('低内存广播收缩驻留窗口：邻页纹理立即释放且压力期内不重建', (tester) async {
      final savedSettings = List<String>.of(appdata.settings);
      addTearDown(() => appdata.settings = savedSettings);
      appdata.settings[9] = '1';

      var nextId = 100;
      final open = <int>{};
      final disposed = <int>[];
      var createCount = 0;
      final messenger = TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        NativeAnimatedTextureBridge.channel,
        (MethodCall call) async {
          switch (call.method) {
            case 'create':
              createCount++;
              final id = nextId++;
              open.add(id);
              return _texturePayload(id);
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
        playingPages: <int>{0},
        residentPages: <int>{0, 1, 2},
      );
      addTearDown(() {
        logic.disposeResources();
        logic.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              for (var i = 0; i < 3; i++)
                Positioned(
                  left: i * 70.0,
                  top: 0,
                  child: NativeAnimatedImageWidget(
                    filePath: '/tmp/motion/lowmem/page_$i.gif',
                    width: 60,
                    height: 60,
                    viewportWindow: logic.animatedViewportNotifier,
                    pageIndex: i,
                  ),
                ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(open, hasLength(3));
      expect(find.byType(Texture), findsNWidgets(3));

      ReaderMemoryPressureBus.instance.notifyMemoryPressure();
      await tester.pump();
      await tester.pump();

      expect(open, hasLength(1), reason: '低内存压力下只保留当前可见页纹理');
      expect(open.single, 100);
      expect(disposed, hasLength(2));
      expect(disposed.toSet(), {101, 102});
      expect(find.byType(Texture), findsOneWidget);

      // 压力窗口内再次同步视口，不得立刻把刚释放的邻页重建回来。
      logic.syncAnimatedViewport();
      await tester.pump();
      await tester.pump();
      expect(createCount, 3, reason: '压力期内不应重建邻页纹理');
      expect(open, hasLength(1));

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(open, isEmpty);
      expect(disposed.toSet(), {100, 101, 102});
      expect(disposed.length, 3);
      expect(tester.takeException(), isNull);
    });
  });
}

/// 始终复用同一 ImageStream 的提供者，用于 TickerMode 保持/恢复测试。
class _ReusingProvider extends ImageProvider<_ReusingProvider> {
  _ReusingProvider(this.id, this.completer);

  final String id;
  final _TrackingCompleter completer;

  @override
  Future<_ReusingProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_ReusingProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _ReusingProvider key,
    ImageDecoderCallback decode,
  ) {
    return completer;
  }

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    _ReusingProvider key,
    ImageErrorListener handleError,
  ) {
    stream.setCompleter(completer);
  }

  @override
  bool operator ==(Object other) => other is _ReusingProvider && other.id == id;

  @override
  int get hashCode => id.hashCode;
}
