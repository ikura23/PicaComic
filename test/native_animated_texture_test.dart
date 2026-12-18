// 原生动图纹理桥接与 Widget 的离线单元测试。
//
// 全部用例通过 mock MethodChannel 完成，不依赖 Android 原生层，可直接在
// `flutter test` 中离线运行。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';

/// 记录一次桥接调用，便于断言协议参数。
class _RecordedCall {
  _RecordedCall(this.method, this.arguments);

  final String method;
  final Object? arguments;

  Map<String, dynamic> get args => (arguments as Map).cast<String, dynamic>();
}

/// 安装 mock 方法通道处理器，并返回调用记录列表。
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

/// 默认的原生纹理创建结果。
Map<String, dynamic> _textureResult({
  int textureId = 7,
  int width = 100,
  int height = 200,
  int decodeWidth = 200,
  int decodeHeight = 400,
}) {
  return <String, dynamic>{
    'textureId': textureId,
    'width': width,
    'height': height,
    'decodeWidth': decodeWidth,
    'decodeHeight': decodeHeight,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    // 每个用例结束后恢复全局状态，避免用例之间互相污染。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, null);
    NativeAnimatedTextureBridge.resetForTest();
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
  });

  group('原生纹理桥接协议', () {
    test('isSupported / create / update / dispose / disposeAll 参数与返回值正确', () async {
      final calls = _installHandler((call) async {
        switch (call.method) {
          case 'isSupported':
            return true;
          case 'create':
            return _textureResult();
          default:
            return null;
        }
      });

      // 1. 能力探测：通道往返与缓存态
      final supported =
          await NativeAnimatedTextureBridge.channel.invokeMethod<bool>(
        'isSupported',
      );
      expect(supported, isTrue);
      expect(calls.first.method, 'isSupported');

      // 桥接层的公开 API 在测试宿主（非 Android）上通过 override 模拟支持态。
      NativeAnimatedTextureBridge.debugOverrideSupported = true;
      expect(await NativeAnimatedTextureBridge.isSupported(), isTrue);
      expect(NativeAnimatedTextureBridge.isSupportedSync, isTrue);
      NativeAnimatedTextureBridge.debugOverrideSupported = null;

      // 2. 创建纹理：loopMode 必须序列化为枚举名
      final handle = await NativeAnimatedTextureBridge.create(
        filePath: '/tmp/comic/1.gif',
        maxDimension: 1600,
        speed: 1.5,
        loopMode: AnimatedLoopMode.once,
        playing: true,
      );
      expect(handle, isNotNull);
      expect(handle!.textureId, 7);
      expect(handle.width, 100);
      expect(handle.height, 200);
      expect(handle.decodeWidth, 200);
      expect(handle.decodeHeight, 400);

      final createCall = calls.firstWhere((c) => c.method == 'create');
      expect(createCall.args['filePath'], '/tmp/comic/1.gif');
      expect(createCall.args['maxDimension'], 1600);
      expect(createCall.args['speed'], 1.5);
      expect(createCall.args['loopMode'], 'once');
      expect(createCall.args['loopMode'], AnimatedLoopMode.once.name);
      expect(createCall.args['playing'], isTrue);

      // 3. 更新播放状态与倍速
      await NativeAnimatedTextureBridge.update(
        7,
        playing: false,
        speed: 2.0,
        loopMode: AnimatedLoopMode.infinite,
      );
      final updateCall = calls.firstWhere((c) => c.method == 'update');
      expect(updateCall.args['textureId'], 7);
      expect(updateCall.args['playing'], isFalse);
      expect(updateCall.args['speed'], 2.0);
      expect(updateCall.args['loopMode'], 'infinite');

      // 4. 销毁单个纹理
      await NativeAnimatedTextureBridge.dispose(7);
      final disposeCall = calls.firstWhere((c) => c.method == 'dispose');
      expect(disposeCall.args['textureId'], 7);

      // 5. 销毁全部纹理
      await NativeAnimatedTextureBridge.disposeAll();
      expect(calls.where((c) => c.method == 'disposeAll'), hasLength(1));
    });

    test('原生不支持 / 返回 null / 抛 MissingPluginException 时优雅降级', () async {
      // 场景一：原生明确返回不支持。
      NativeAnimatedTextureBridge.debugOverrideSupported = false;
      expect(await NativeAnimatedTextureBridge.isSupported(), isFalse);
      expect(NativeAnimatedTextureBridge.isSupportedSync, isFalse);
      NativeAnimatedTextureBridge.resetForTest();

      // 场景二：create 返回 null，尺寸字段非法也返回 null。
      _installHandler((call) async {
        switch (call.method) {
          case 'isSupported':
            return false;
          case 'create':
            return null;
          default:
            return null;
        }
      });

      expect(await NativeAnimatedTextureBridge.isSupported(), isFalse);
      expect(
        await NativeAnimatedTextureBridge.create(
          filePath: '/tmp/a.gif',
          maxDimension: 1024,
          speed: 1.0,
          loopMode: AnimatedLoopMode.infinite,
          playing: true,
        ),
        isNull,
      );

      // 场景三：原生侧抛异常时不得向上冒泡。
      _installHandler((call) async {
        throw MissingPluginException('原生实现缺失');
      });

      NativeAnimatedTextureBridge.resetForTest();
      expect(await NativeAnimatedTextureBridge.isSupported(), isFalse);
      expect(
        await NativeAnimatedTextureBridge.create(
          filePath: '/tmp/b.gif',
          maxDimension: 1024,
          speed: 1.0,
          loopMode: AnimatedLoopMode.infinite,
          playing: true,
        ),
        isNull,
      );
      await expectLater(
        NativeAnimatedTextureBridge.update(1, playing: true),
        completes,
      );
      await expectLater(
        NativeAnimatedTextureBridge.dispose(1),
        completes,
      );
      await expectLater(
        NativeAnimatedTextureBridge.disposeAll(),
        completes,
      );
    });
  });

  group('NativeAnimatedImageWidget', () {
    testWidgets('挂载后创建纹理、回调尺寸并渲染 Texture', (tester) async {
      final calls = _installHandler((call) async {
        switch (call.method) {
          case 'create':
            return _textureResult(textureId: 42, width: 120, height: 240);
          default:
            return null;
        }
      });

      Size? resolved;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/2.gif',
              width: 200,
              height: 300,
              onSizeResolved: (size) => resolved = size,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(calls.any((c) => c.method == 'create'), isTrue);
      expect(resolved, const Size(120, 240));

      final texture = tester.widget<Texture>(find.byType(Texture));
      expect(texture.textureId, 42);
      expect(find.byType(NativeAnimatedImageWidget), findsOneWidget);
    });

    testWidgets('倍速与播放状态变化实时同步到原生', (tester) async {
      final calls = _installHandler((call) async {
        switch (call.method) {
          case 'create':
            return _textureResult(textureId: 9);
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/3.webp',
              width: 200,
              height: 200,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);

      Iterable<Map<String, dynamic>> updates() =>
          calls.where((c) => c.method == 'update').map((c) => c.args);

      // 倍速切换到 2.0
      AnimatedPlaybackSpeedController.instance.setSpeed(2.0);
      await tester.pump();
      expect(updates().last['speed'], 2.0);

      // 暂停播放
      animatedPlaybackActive.value = false;
      await tester.pump();
      expect(updates().last['playing'], isFalse);

      // 恢复播放
      animatedPlaybackActive.value = true;
      await tester.pump();
      expect(updates().last['playing'], isTrue);
      expect(updates().last['textureId'], 9);
    });

    testWidgets('创建失败触发 onFallback，销毁时释放纹理且不残留监听', (tester) async {
      var fallbackCount = 0;
      // 通过可变开关控制 create 的返回值，保证调用记录始终落在同一个列表里。
      Map<String, dynamic>? createResult;
      final calls = _installHandler((call) async {
        switch (call.method) {
          case 'create':
            return createResult;
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/4.gif',
              width: 200,
              height: 200,
              onFallback: () => fallbackCount++,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(fallbackCount, 1);
      expect(find.byType(Texture), findsNothing);

      // 换一个可成功创建的纹理，验证卸载时必定调用 dispose(textureId)。
      createResult = _textureResult(textureId: 88);
      await tester.pumpWidget(
        const MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/5.gif',
              width: 200,
              height: 200,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);

      final beforeUnmount = calls.where((c) => c.method == 'dispose').length;

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      final afterUnmount = calls.where((c) => c.method == 'dispose').toList();
      expect(afterUnmount.length, greaterThan(beforeUnmount));
      expect(afterUnmount.last.args['textureId'], 88);

      // 卸载后再改倍速 / 播放状态，不应再产生 update 调用（监听器已移除）。
      final updateCountAfterUnmount =
          calls.where((c) => c.method == 'update').length;
      AnimatedPlaybackSpeedController.instance.setSpeed(2.5);
      animatedPlaybackActive.value = false;
      await tester.pump();
      expect(
        calls.where((c) => c.method == 'update').length,
        updateCountAfterUnmount,
      );
    });

    testWidgets('视口窗口精确控制：可见页全播、紧邻待命页暂停、远页立即释放', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [2, 3, 4], totalPages: 10),
      );
      addTearDown(window.dispose);

      // 屏幕同时可见 2/3/4，上下各预留 1 页 -> resident 为 1..5
      expect(window.value.playingPages, {2, 3, 4});
      expect(window.value.residentPages, {1, 2, 3, 4, 5});

      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: 55);
        }
        return null;
      });

      // 挂载处于紧邻待命位置（第 5 页）：应创建纹理但 playing 为 false
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page5.webp',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 5,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create').last.args['playing'], isFalse);

      // 滑动进入屏幕可见区（第 5 页可见）：应立刻切为 playing: true
      window.value = AnimatedViewportWindow.fromVisible(const [4, 5], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isTrue);

      // 继续滑远（屏幕可见 8/9，第 5 页滑出驻留窗 7..9）：应立刻 dispose 释放纹理
      window.value = AnimatedViewportWindow.fromVisible(const [8, 9], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose').last.args['textureId'], 55);
      expect(find.byType(Texture), findsNothing);
    });

    testWidgets('视口信息暂时清空时保持播放，明确离开预加载范围才释放', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [2], totalPages: 10),
      );
      addTearDown(window.dispose);
      var nextId = 70;
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: nextId++);
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page2.gif',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 2,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      final firstId = tester.widget<Texture>(find.byType(Texture)).textureId;

      window.value = const AnimatedViewportWindow(
        playingPages: <int>{},
        residentPages: <int>{},
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isTrue);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, firstId);

      window.value = AnimatedViewportWindow.fromVisible(const [6], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose').single.args['textureId'], firstId);
      expect(find.byType(Texture), findsNothing);

      window.value = AnimatedViewportWindow.fromVisible(const [2], totalPages: 10);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, isNot(firstId));
    });

    testWidgets('初始视口未上报时可直接播放，同步页码后沿用同一纹理', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        const AnimatedViewportWindow(
          playingPages: <int>{},
          residentPages: <int>{},
        ),
      );
      addTearDown(window.dispose);
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: 11, width: 120, height: 240);
        }
        return null;
      });

      // GitHub 版允许视口上报前先显示首帧。
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page0.gif',
              width: 200,
              height: 300,
              viewportWindow: window,
              pageIndex: 0,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create').single.args['playing'], isTrue);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 11);

      window.value =
          AnimatedViewportWindow.fromVisible(const [0], totalPages: 5);
      await tester.pump();
      await tester.pump();

      final createCalls = calls.where((c) => c.method == 'create').toList();
      expect(createCalls, hasLength(1));
      expect(createCalls.single.args['playing'], isTrue);
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 11);
    });

    testWidgets('短时翻页离开再回来只暂停并恢复，不释放也不重建', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [1], totalPages: 10),
      );
      addTearDown(window.dispose);
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: 21);
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page1.gif',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(find.byType(Texture), findsOneWidget);

      // 翻到下一页：第 1 页仍在驻留窗口内但不可见，只应暂停。
      window.value =
          AnimatedViewportWindow.fromVisible(const [2], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isFalse);
      expect(calls.where((c) => c.method == 'update').last.args['textureId'], 21);
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 21);

      // 短暂离开后翻回来：恢复播放，不重建。
      await tester.pump(const Duration(seconds: 10));
      window.value =
          AnimatedViewportWindow.fromVisible(const [1], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isTrue);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 21);
    });

    testWidgets('紧邻页离屏超过 30 秒保留暂停的纹理，返回即恢复', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [1], totalPages: 10),
      );
      addTearDown(window.dispose);
      var nextId = 30;
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: nextId++);
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page1.gif',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 30);

      window.value =
          AnimatedViewportWindow.fromVisible(const [2], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 30);

      await tester.pump(const Duration(seconds: 60));
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isFalse);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 30);

      window.value = AnimatedViewportWindow.fromVisible(const [1], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isTrue);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 30);
    });

    testWidgets('非可见驻留页在驻留窗口收缩（内存压力）时立即释放且不延迟', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [2, 3, 4], totalPages: 10),
      );
      addTearDown(window.dispose);
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: 40);
        }
        return null;
      });

      // 第 5 页处于紧邻预加载位（驻留但不可见），创建后保持暂停。
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page5.webp',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 5,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create').last.args['playing'], isFalse);
      expect(find.byType(Texture), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      // 模拟内存压力：阅读器将 residentPages 收缩为仅 playingPages。
      window.value = AnimatedViewportWindow(
        playingPages: window.value.playingPages,
        residentPages: window.value.playingPages,
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose').last.args['textureId'], 40);
      expect(find.byType(Texture), findsNothing);

      // 已被释放，之后不应再产生重复释放或重建。
      final disposeCount = calls.where((c) => c.method == 'dispose').length;
      await tester.pump(const Duration(seconds: 35));
      expect(calls.where((c) => c.method == 'dispose'), hasLength(disposeCount));
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
    });

    testWidgets('暂停期间销毁只释放一次，不产生延迟回调或泄漏', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [2, 3, 4], totalPages: 10),
      );
      addTearDown(window.dispose);
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: 50);
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page5.webp',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 5,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);

      await tester.pump(const Duration(seconds: 10));
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      final disposeCalls = calls.where((c) => c.method == 'dispose').toList();
      expect(disposeCalls, hasLength(1));
      expect(disposeCalls.single.args['textureId'], 50);
      final updateCount = calls.where((c) => c.method == 'update').length;

      // 组件已销毁，不得再次 dispose 或产生 update。
      await tester.pump(const Duration(seconds: 35));
      expect(calls.where((c) => c.method == 'dispose'), hasLength(1));
      expect(calls.where((c) => c.method == 'update'), hasLength(updateCount));
    });

    testWidgets('前后台切换仅恢复可见页，邻页在后台和恢复时持续暂停', (tester) async {
      final window = ValueNotifier<AnimatedViewportWindow>(
        AnimatedViewportWindow.fromVisible(const [1], totalPages: 10),
      );
      addTearDown(window.dispose);
      var nextId = 60;
      final calls = _installHandler((call) async {
        if (call.method == 'create') {
          return _textureResult(textureId: nextId++);
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: NativeAnimatedImageWidget(
              filePath: '/tmp/comic/page1.gif',
              width: 200,
              height: 200,
              viewportWindow: window,
              pageIndex: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));

      // 可见页切后台：仅暂停，不释放；回前台恢复播放且不重建。
      animatedPlaybackActive.value = false;
      await tester.pump();
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isFalse);
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(find.byType(Texture), findsOneWidget);

      animatedPlaybackActive.value = true;
      await tester.pump();
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isTrue);
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);

      // 翻到下一页使第 1 页进入非可见驻留态。
      window.value =
          AnimatedViewportWindow.fromVisible(const [2], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);

      animatedPlaybackActive.value = false;
      await tester.pump(const Duration(seconds: 60));
      animatedPlaybackActive.value = true;
      await tester.pump();
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isFalse);
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 60);

      window.value = AnimatedViewportWindow.fromVisible(const [1], totalPages: 10);
      await tester.pump();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'update').last.args['playing'], isTrue);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 60);
    });
  });
}
