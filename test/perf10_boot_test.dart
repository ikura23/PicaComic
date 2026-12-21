// 第十批启动路径修复回归（仅合成数据）：
// 1. App.init 并行解析缓存目录与数据目录，等待两个路径都成功后再赋值；
// 2. 并发/重复调用共享同一 Future，不重复请求平台目录；
// 3. 初始化成功后再次调用不重取、不抛 LateInitializationError；
// 4. 使用 Completer 门闩验证并行与去重，不依赖硬耗时断言。
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pica_comic/foundation/app.dart';

import 'support/slim_fixtures_io.dart';

class _GatedPathProvider extends PathProviderPlatform {
  _GatedPathProvider({required this.cachePath, required this.supportPath});

  final String cachePath;
  final String supportPath;

  final Completer<String?> cacheGate = Completer<String?>();
  final Completer<String?> supportGate = Completer<String?>();
  int cacheCalls = 0;
  int supportCalls = 0;

  @override
  Future<String?> getApplicationCachePath() {
    cacheCalls++;
    return cacheGate.future;
  }

  @override
  Future<String?> getApplicationSupportPath() {
    supportCalls++;
    return supportGate.future;
  }
}

Future<void> _flushMicrotasks() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.microtask(() {});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final originalProvider = PathProviderPlatform.instance;

  test('App.init 并行解析、共享 Future、双路径就绪后赋值且成功后不重取', () async {
    final tempRoot = createBuildTemp('pica_boot_fix_');
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });
    final cacheDir = Directory('${tempRoot.path}${Platform.pathSeparator}cache')
      ..createSync(recursive: true);
    final supportDir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}support',
    )..createSync(recursive: true);

    final fake = _GatedPathProvider(
      cachePath: cacheDir.path,
      supportPath: supportDir.path,
    );
    PathProviderPlatform.instance = fake;
    final watch = Stopwatch()..start();

    final first = App.init();
    final second = App.init();
    final third = App.init();

    expect(identical(first, second), isTrue);
    expect(identical(first, third), isTrue);
    expect(fake.cacheCalls, 1);
    expect(fake.supportCalls, 1);
    expect(fake.cacheCalls, 1, reason: '缓存目录尚未返回时，支持目录请求也应已并发发起');
    expect(fake.supportCalls, 1);

    // 只放行数据目录，缓存目录仍被门闩挡住：
    // 此时两个路径未全部成功，不应提前赋值。
    fake.supportGate.complete(supportDir.path);
    await _flushMicrotasks();
    expect(
      () => App.cachePath,
      throwsA(
        isA<Error>().having(
          (e) => e.toString(),
          'message',
          contains('LateInitializationError'),
        ),
      ),
    );
    expect(
      () => App.dataPath,
      throwsA(
        isA<Error>().having(
          (e) => e.toString(),
          'message',
          contains('LateInitializationError'),
        ),
      ),
    );
    expect(fake.cacheCalls, 1);
    expect(fake.supportCalls, 1);

    var firstCompleted = false;
    first.then((_) {
      firstCompleted = true;
    });
    await _flushMicrotasks();
    expect(firstCompleted, isFalse);

    fake.cacheGate.complete(cacheDir.path);
    await Future.wait([first, second, third]);
    watch.stop();

    expect(App.cachePath, cacheDir.path);
    expect(App.dataPath, supportDir.path);
    expect(fake.cacheCalls, 1);
    expect(fake.supportCalls, 1);

    final afterSuccess = App.init();
    await afterSuccess;
    final afterSuccessAgain = App.init();
    await afterSuccessAgain;
    expect(identical(afterSuccess, afterSuccessAgain), isTrue);
    expect(fake.cacheCalls, 1);
    expect(fake.supportCalls, 1);
    expect(App.cachePath, cacheDir.path);
    expect(App.dataPath, supportDir.path);

    debugPrint(
      '[perf10-boot] scale=1 real App.init; sharedCalls=3; '
      'cacheCalls=${fake.cacheCalls}; supportCalls=${fake.supportCalls}; '
      'elapsedMs=${(watch.elapsedMicroseconds / 1000).toStringAsFixed(2)}; '
      'cachePath=${App.cachePath}; dataPath=${App.dataPath}',
    );
  });

  test('App.init 源码证据：保留路径回退与失败后允许重试', () {
    final source = File('lib/foundation/app.dart').readAsStringSync();
    expect(source, contains('static late final String cachePath;'));
    expect(source, contains('static late final String dataPath;'));
    expect(source, contains('Future.wait<String>'));
    expect(source, contains('_initFuture = null;'));
    expect(source, contains('return Directory.systemTemp.path;'));
    expect(source, contains('pica_comic_data'));
  });
}
