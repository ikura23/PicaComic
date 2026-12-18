// Release 521：应用级更新进度条与单任务控制器离线合成测试。
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/settings/update_progress.dart';

class _TransferCall {
  _TransferCall({
    required this.url,
    required this.filePath,
    required this.expectedHash,
    required this.expectedSize,
    required this.cancelToken,
    required this.onProgress,
  });

  final String url;
  final String filePath;
  final String expectedHash;
  final int expectedSize;
  final CancelToken cancelToken;
  final void Function(int received, int total) onProgress;
  final Completer<String> _completer = Completer<String>();

  Future<String> get future => _completer.future;

  void progress(int received, int total) => onProgress(received, total);

  void complete(String path) {
    if (!_completer.isCompleted) _completer.complete(path);
  }

  void fail(Object error) {
    if (!_completer.isCompleted) _completer.completeError(error);
  }
}

class _ControllableRunner {
  final List<_TransferCall> calls = [];

  Future<String> handle({
    required String url,
    required String filePath,
    required String expectedHash,
    required int expectedSize,
    required CancelToken cancelToken,
    required void Function(int received, int total) onProgress,
  }) {
    final call = _TransferCall(
      url: url,
      filePath: filePath,
      expectedHash: expectedHash,
      expectedSize: expectedSize,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    calls.add(call);
    return call.future;
  }
}

UpdateProgressController _newController(
  _ControllableRunner runner, {
  List<String>? resolvedPaths,
}) {
  return UpdateProgressController(
    transferRunner: runner.handle,
    storageResolver: (url, version) async {
      final safeName = buildSafeUpdateFileName(
        url,
        version,
        fallbackExtension: '.apk',
      );
      final path = '/synthetic/update_packages/$safeName';
      resolvedPaths?.add(path);
      return path;
    },
  );
}

Future<void> _flushAsync() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class _TestHomePage extends StatelessWidget {
  const _TestHomePage({required this.backgroundTaps});

  final ValueNotifier<int> backgroundTaps;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('更新界面测试')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ElevatedButton(
              key: const ValueKey('background-action'),
              onPressed: () {
                backgroundTaps.value++;
              },
              child: const Text('后台操作'),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              key: const ValueKey('go-next'),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(
                      body: Center(child: Text('second page')),
                    ),
                  ),
                );
              },
              child: const Text('下一路由'),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _pumpHost(
  WidgetTester tester,
  UpdateProgressController controller, {
  ValueNotifier<int>? backgroundTaps,
  Size size = const Size(360, 720),
  double textScale = 1.0,
  EdgeInsets? viewInsets,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final taps = backgroundTaps ?? ValueNotifier<int>(0);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            viewInsets: viewInsets ?? MediaQuery.of(context).viewInsets,
          ),
          child: UpdateProgressHost(
            controller: controller,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: _TestHomePage(backgroundTaps: taps),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('安全文件名移除路径穿越、非法字符与保留设备名', () {
    final name = buildSafeUpdateFileName(
      'https://example.com/../../evil%20name.apk?token=1',
      '5.2.1',
    );
    expect(name, 'evil_name.apk');
    expect(RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(name), isTrue);
    expect(name, isNot(contains('..')));
    expect(name, isNot(contains('/')));
    expect(name, isNot(contains('\\')));

    final reserved = buildSafeUpdateFileName(
      'https://example.com/CON.apk',
      '5.2.1',
    );
    expect(reserved, 'update_CON.apk');

    final fallback = buildSafeUpdateFileName(
      'https://example.com/',
      'v5.2.1',
      fallbackExtension: '.apk',
    );
    expect(fallback, 'PicaComic-v5.2.1.apk');

    final longName = buildSafeUpdateFileName(
      'https://example.com/${'a' * 200}.apk',
      '5.2.1',
    );
    expect(longName.length, lessThanOrEqualTo(120));
    expect(longName.endsWith('.apk'), isTrue);
  });

  test('错误提示映射与字节格式化', () {
    expect(
      describeUpdateTransferError(Exception('Permission denied')),
      contains('权限'),
    );
    expect(
      describeUpdateTransferError(Exception('No space left on device')),
      contains('磁盘'),
    );
    expect(
      describeUpdateTransferError(Exception('Network connection reset')),
      contains('网络'),
    );
    expect(
      describeUpdateTransferError(Exception('文件完整性验证失败')),
      contains('完整性'),
    );
    expect(formatUpdateBytes(0), '0 B');
    expect(formatUpdateBytes(512), '512 B');
    expect(formatUpdateBytes(1024), '1.0 KB');
    expect(formatUpdateBytes(1024 * 1024), '1.0 MB');
  });

  test('单任务控制器阻止重复启动、上报进度并校验完成路径', () async {
    final runner = _ControllableRunner();
    final resolvedPaths = <String>[];
    final controller = _newController(runner, resolvedPaths: resolvedPaths);
    var installPath = '';

    bool start() => controller.startUpdate(
          url: 'https://example.com/PicaComic-5.2.1.apk',
          version: '5.2.1',
          expectedHash: 'expected-sha',
          expectedSize: 1024,
          onInstall: (path) async {
            installPath = path;
          },
        );

    expect(start(), isTrue);
    expect(controller.isBusy, isTrue);
    expect(controller.task!.status, UpdateTaskStatus.downloading);
    // 运行中再次点击不会启动第二个任务。
    expect(start(), isFalse);
    await _flushAsync();

    expect(runner.calls, hasLength(1));
    expect(resolvedPaths, hasLength(1));
    expect(resolvedPaths.single, startsWith('/synthetic/update_packages/'));
    expect(resolvedPaths.single, endsWith('PicaComic-5.2.1.apk'));
    expect(runner.calls.single.filePath, resolvedPaths.single);
    expect(runner.calls.single.expectedHash, 'expected-sha');
    expect(runner.calls.single.expectedSize, 1024);

    runner.calls.single.progress(256, 1024);
    expect(controller.task!.progress, 0.25);
    expect(controller.task!.percent, 25.0);

    runner.calls.single.complete('/synthetic/update_packages/verified.apk');
    await _flushAsync();
    expect(controller.task!.status, UpdateTaskStatus.completed);
    expect(
      controller.task!.filePath,
      '/synthetic/update_packages/verified.apk',
    );
    expect(controller.task!.progress, 1.0);

    await controller.installCurrent();
    expect(installPath, '/synthetic/update_packages/verified.apk');

    controller.dismissUpdate();
    expect(controller.task, isNull);
    controller.dispose();
  });

  test('取消会触发 CancelToken，重试后可完成并安装', () async {
    final runner = _ControllableRunner();
    final controller = _newController(runner);
    var installedPath = '';

    expect(
      controller.startUpdate(
        url: 'https://example.com/PicaComic.apk',
        version: '5.2.1',
        expectedHash: '',
        expectedSize: 0,
        onInstall: (path) async {
          installedPath = path;
        },
      ),
      isTrue,
    );
    await _flushAsync();
    expect(runner.calls, hasLength(1));
    expect(runner.calls.single.expectedSize, 0);
    expect(controller.task!.progress, isNull);

    controller.cancelUpdate();
    expect(runner.calls.single.cancelToken.isCancelled, isTrue);
    expect(controller.task!.cancelRequested, isTrue);
    runner.calls.single.fail(
      DioException(
        requestOptions: RequestOptions(path: 'synthetic'),
        type: DioExceptionType.cancel,
      ),
    );
    await _flushAsync();
    expect(controller.task!.status, UpdateTaskStatus.canceled);
    expect(controller.isBusy, isFalse);

    expect(controller.retryUpdate(), isTrue);
    await _flushAsync();
    expect(runner.calls, hasLength(2));
    expect(runner.calls.last.url, 'https://example.com/PicaComic.apk');
    runner.calls.last.complete('/synthetic/update_packages/PicaComic.apk');
    await _flushAsync();
    expect(controller.task!.status, UpdateTaskStatus.completed);

    await controller.installCurrent();
    expect(installedPath, '/synthetic/update_packages/PicaComic.apk');
    controller.dispose();
  });

  test('失败提示友好文案，重试保留原任务信息', () async {
    final runner = _ControllableRunner();
    final controller = _newController(runner);
    controller.startUpdate(
      url: 'https://example.com/PicaComic.apk',
      version: '5.2.1',
      expectedHash: 'sha',
      expectedSize: 0,
      onInstall: (_) async {},
    );
    await _flushAsync();
    runner.calls.single.progress(512, 0);
    expect(controller.task!.progress, isNull);

    runner.calls.single.fail(Exception('SocketException: Network unreachable'));
    await _flushAsync();
    expect(controller.task!.status, UpdateTaskStatus.failed);
    expect(controller.task!.errorMessage, contains('网络'));
    expect(controller.task!.errorDetail, contains('SocketException'));

    expect(controller.retryUpdate(), isTrue);
    await _flushAsync();
    expect(runner.calls, hasLength(2));
    expect(runner.calls.last.expectedHash, 'sha');
    runner.calls.last.complete('/synthetic/update_packages/PicaComic.apk');
    await _flushAsync();
    expect(controller.task!.status, UpdateTaskStatus.completed);
    controller.dismissUpdate();
    controller.dispose();
  });

  testWidgets('进度条可收起、跨路由持续、不抢焦点且不遮挡其余界面', (tester) async {
    final runner = _ControllableRunner();
    final controller = _newController(runner);
    final backgroundTaps = ValueNotifier<int>(0);
    addTearDown(backgroundTaps.dispose);
    var installPath = '';

    await _pumpHost(
      tester,
      controller,
      backgroundTaps: backgroundTaps,
    );
    expect(find.byKey(const ValueKey('update-progress-panel')), findsNothing);

    expect(
      controller.startUpdate(
        url: 'https://example.com/PicaComic-5.2.1.apk',
        version: '5.2.1',
        expectedHash: 'sha',
        expectedSize: 1024,
        onInstall: (path) async {
          installPath = path;
        },
        onReveal: (_) async {},
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('update-progress-panel')), findsOneWidget);
    expect(find.text('正在下载更新'), findsOneWidget);
    expect(find.text('版本 5.2.1'), findsOneWidget);

    final focusWidget = tester.widget<Focus>(
      find.byKey(const ValueKey('update-progress-focus')),
    );
    expect(focusWidget.canRequestFocus, isFalse);

    runner.calls.single.progress(512, 1024);
    await tester.pump();
    expect(find.text('50.0%'), findsOneWidget);

    // 进度条只占底部区域，背景按钮仍可点击。
    await tester.tap(find.byKey(const ValueKey('background-action')));
    await tester.pump();
    expect(backgroundTaps.value, 1);

    // 收起后只保留紧凑摘要与展开按钮。
    await tester.tap(find.byKey(const ValueKey('update-collapse')));
    await tester.pump();
    expect(find.byKey(const ValueKey('update-progress-details')), findsNothing);
    expect(find.textContaining('正在下载更新 50.0%'), findsOneWidget);

    // 切换路由后任务与进度条仍在。
    await tester.tap(find.byKey(const ValueKey('go-next')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('second page'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-progress-panel')), findsOneWidget);
    expect(controller.isBusy, isTrue);

    // 展开后取消，引擎取消错误到达后显示已取消与重试。
    await tester.tap(find.byKey(const ValueKey('update-collapse')));
    await tester.pump();
    expect(find.byKey(const ValueKey('update-progress-details')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-cancel')));
    await tester.pump();
    expect(runner.calls.single.cancelToken.isCancelled, isTrue);
    expect(find.text('取消中...'), findsOneWidget);

    runner.calls.single.fail(
      DioException(
        requestOptions: RequestOptions(path: 'synthetic'),
        type: DioExceptionType.cancel,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('已取消'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-retry')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-retry')));
    await tester.pump();
    await tester.pump();
    expect(runner.calls, hasLength(2));

    runner.calls.last.complete('/synthetic/update_packages/verified.apk');
    await tester.pump();
    await tester.pump();
    expect(find.text('下载完成'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-install')), findsOneWidget);
    expect(find.byKey(const ValueKey('update-reveal')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pump();
    expect(installPath, '/synthetic/update_packages/verified.apk');

    // 稍后安装可收起并清除已完成任务条。
    await tester.tap(find.byKey(const ValueKey('update-later')));
    await tester.pump();
    expect(controller.task, isNull);
    controller.dispose();
  });

  testWidgets('窄屏大字号下失败重试界面不溢出', (tester) async {
    final runner = _ControllableRunner();
    final controller = _newController(runner);
    await _pumpHost(
      tester,
      controller,
      size: const Size(320, 640),
      textScale: 1.6,
    );

    expect(
      controller.startUpdate(
        url: 'https://example.com/very-long-update-package-name-for-test.apk',
        version: '5.2.1-very-long-version-label',
        expectedHash: 'sha',
        expectedSize: 2048,
        onInstall: (_) async {},
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pump();
    runner.calls.single.fail(Exception('Network unreachable'));
    await tester.pump();
    await tester.pump();

    expect(find.text('下载失败'), findsOneWidget);
    expect(find.textContaining('网络连接错误'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-retry')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('update-retry')));
    await tester.pump();
    await tester.pump();
    expect(runner.calls, hasLength(2));
    runner.calls.last.complete('/synthetic/update_packages/ok.apk');
    await tester.pump();
    await tester.pump();
    expect(find.text('下载完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
    controller.dismissUpdate();
    controller.dispose();
  });

  testWidgets('默认折叠态：实际点击展开收起不取消，完成后可直接安装', (tester) async {
    final runner = _ControllableRunner();
    final controller = _newController(runner);
    final backgroundTaps = ValueNotifier<int>(0);
    addTearDown(backgroundTaps.dispose);
    var installPath = '';

    await _pumpHost(
      tester,
      controller,
      backgroundTaps: backgroundTaps,
    );

    expect(
      controller.startUpdate(
        url: 'https://example.com/PicaComic-5.2.1.apk',
        version: '5.2.1',
        expectedHash: 'sha',
        expectedSize: 1024,
        onInstall: (path) async {
          installPath = path;
        },
        onReveal: (_) async {},
        collapsed: true,
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('update-progress-panel')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('update-progress-details')),
      findsNothing,
    );
    expect(find.textContaining('正在下载更新 0.0%'), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
    final expandSemantics = tester
        .widgetList<Semantics>(
          find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.label == '展开',
          ),
        )
        .toList();
    expect(expandSemantics, isNotEmpty);

    runner.calls.single.progress(512, 1024);
    await tester.pump();
    expect(find.textContaining('正在下载更新 50.0%'), findsOneWidget);

    final panelRect = tester.getRect(
      find.byKey(const ValueKey('update-progress-panel')),
    );
    expect(panelRect.right, lessThanOrEqualTo(360));
    expect(panelRect.bottom, lessThan(720));
    await tester.tap(find.byKey(const ValueKey('background-action')));
    await tester.pump();
    expect(backgroundTaps.value, 1);

    await tester.tap(find.byKey(const ValueKey('update-collapse')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('update-progress-details')),
      findsOneWidget,
    );
    expect(find.text('50.0%'), findsOneWidget);
    expect(runner.calls.single.cancelToken.isCancelled, isFalse);
    expect(controller.isBusy, isTrue);
    expect(find.byKey(const ValueKey('update-cancel')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-collapse')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('update-progress-details')),
      findsNothing,
    );
    expect(runner.calls.single.cancelToken.isCancelled, isFalse);
    expect(controller.isBusy, isTrue);

    await tester.tap(find.byKey(const ValueKey('go-next')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('second page'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-progress-panel')), findsOneWidget);
    expect(find.textContaining('正在下载更新 50.0%'), findsOneWidget);

    runner.calls.single.complete('/synthetic/update_packages/verified.apk');
    await tester.pump();
    await tester.pump();
    expect(find.text('下载完成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('update-install-compact')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('update-install-compact')));
    await tester.pump();
    expect(installPath, '/synthetic/update_packages/verified.apk');
    expect(tester.takeException(), isNull);

    controller.dismissUpdate();
    controller.dispose();
  });

  testWidgets('横屏窄高与键盘弹出时详情可滚动且不溢出、不遮挡键盘', (tester) async {
    final runner = _ControllableRunner();
    final controller = _newController(runner);
    await _pumpHost(
      tester,
      controller,
      size: const Size(640, 300),
      textScale: 1.4,
      viewInsets: const EdgeInsets.only(bottom: 120),
    );

    expect(
      controller.startUpdate(
        url: 'https://example.com/PicaComic-5.2.1.apk',
        version: '5.2.1',
        expectedHash: 'sha',
        expectedSize: 4096,
        onInstall: (_) async {},
        collapsed: true,
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('update-progress-panel')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-collapse')));
    await tester.pump();
    await tester.pump();
    runner.calls.single.progress(2048, 4096);
    runner.calls.single.fail(
      Exception('Network unreachable: '
          'a very long synthetic diagnostic detail for narrow landscape layout'),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('下载失败'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('update-progress-details-scroll')),
      findsOneWidget,
    );
    final failedRect = tester.getRect(
      find.byKey(const ValueKey('update-progress-panel')),
    );
    expect(failedRect.bottom, lessThanOrEqualTo(300 - 120));
    expect(tester.takeException(), isNull);

    final scrollFinder =
        find.byKey(const ValueKey('update-progress-details-scroll'));
    await tester.drag(scrollFinder, const Offset(0, -160));
    await tester.pump();
    expect(tester.takeException(), isNull);

    expect(controller.retryUpdate(), isTrue);
    await tester.pump();
    await tester.pump();
    expect(runner.calls, hasLength(2));
    runner.calls.last.complete('/synthetic/update_packages/ok.apk');
    await tester.pump();
    await tester.pump();
    expect(find.text('下载完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
    controller.dismissUpdate();
    controller.dispose();
  });
}
