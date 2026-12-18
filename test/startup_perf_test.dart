import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/init.dart';

String _section(String source, String startMarker, String endMarker) {
  final start = source.indexOf(startMarker);
  expect(start, greaterThanOrEqualTo(0), reason: '未找到 $startMarker');
  final end = source.indexOf(endMarker, start + startMarker.length);
  expect(end, greaterThan(start), reason: '未找到 $endMarker');
  return source.substring(start, end);
}

void main() {
  test('旧状态栏开关不能触发首帧字体扫描', () {
    for (final value in ['', '0', '1']) {
      expect(isCustomFontName(value), isFalse);
    }
    expect(isCustomFontName('Noto Sans'), isTrue);
  });
  group('延后启动任务调度', () {
    test('按顺序执行并隔离单个失败，后续任务继续完成', () async {
      final events = <String>[];
      final errors = <Object>[];

      await runDeferredStartupTasks(
        [
          () async {
            events.add('first');
          },
          () {
            events.add('sync-throw');
            throw StateError('boom');
          },
          () async {
            await Future<void>.delayed(Duration.zero);
            events.add('last');
          },
        ],
        onError: (error, stack) {
          errors.add(error);
          events.add('caught:$error');
        },
      );

      expect(events, [
        'first',
        'sync-throw',
        'caught:Bad state: boom',
        'last',
      ]);
      expect(errors, hasLength(1));
    });

    test('重复调度只构建并执行一次', () async {
      var builds = 0;
      var runs = 0;
      final coordinator = DeferredStartupCoordinator();

      Future<void> buildAndSchedule() {
        return coordinator.schedule(() {
          builds++;
          return [
            () async {
              runs++;
            },
          ];
        });
      }

      final first = buildAndSchedule();
      final second = buildAndSchedule();
      expect(identical(first, second), isTrue);
      expect(coordinator.isScheduled, isTrue);
      await Future.wait([first, second]);

      expect(builds, 1);
      expect(runs, 1);
    });

    test('异步异常同样被捕获且不会向调用方抛出', () async {
      final errors = <Object>[];
      var completedAfterError = false;

      await DeferredStartupCoordinator(
        onError: (error, stack) => errors.add(error),
      ).schedule(() => [
            () => Future<void>.error(StateError('async-boom')),
            () async {
              completedAfterError = true;
            },
          ]);

      expect(errors, hasLength(1));
      expect(errors.single.toString(), contains('async-boom'));
      expect(completedAfterError, isTrue);
    });
  });

  group('启动路径约束', () {
    late String initSource;
    late String mainSource;

    setUpAll(() {
      initSource = File('lib/init.dart').readAsStringSync();
      mainSource = File('lib/main.dart').readAsStringSync();
    });

    test('首帧前保留账号、离线库、源与翻译关键初始化', () {
      final initBody = _section(
        initSource,
        'Future<void> init() async',
        'bool _hasConfiguredCustomFont()',
      );

      expect(initBody, contains('await appdata.readData()'));
      expect(initBody, contains('await _checkOldData()'));
      expect(initBody, contains('await JsEngine().init()'));
      expect(initBody, contains('await ComicSource.init()'));
      expect(initBody, contains('downloadManager.init()'));
      expect('NhentaiNetwork().init()'.allMatches(initSource), hasLength(1));
      expect(initBody.indexOf('NhentaiNetwork().logged'),
          greaterThan(initBody.indexOf('NhentaiNetwork().init()')));
      expect(initBody, contains('LocalFavoritesManager().init()'));
      expect(initBody, contains('HistoryManager().init()'));
      expect(initBody, contains('TranslationStore().init()'));
      expect(initBody, contains('AppTranslation.init()'));
      expect(initBody, contains('OpenCC.init()'));
      expect(initBody, contains('await AndroidFirstUseManager.instance.init()'));
      expect(
        initBody,
        contains('await AndroidFirstUseManager.instance.migrateFromSharedPreferences()'),
      );
    });

    test('非关键任务移出首帧路径并进入单次延后队列', () {
      final initBody = _section(
        initSource,
        'Future<void> init() async',
        'bool _hasConfiguredCustomFont()',
      );
      final deferredBody = _section(
        initSource,
        'Future<void> initDeferred()',
        'Future<void> _checkOldData() async',
      );

      expect(initBody, isNot(contains('startClearCache()')));
      expect(initBody, isNot(contains('AutoUpdater.cleanupResidualApks()')));
      expect(initBody, isNot(contains('FollowUpdatesService.initChecker()')));
      expect(
        initBody,
        isNot(contains('PreTranslationTaskManager.instance.resumePendingTasks()')),
      );
      expect(initBody, isNot(contains('await FontManager().init()')));

      expect(deferredBody, contains('_deferredStartupCoordinator.schedule'));
      expect(deferredBody, contains('FollowUpdatesService.initChecker()'));
      expect(
        deferredBody,
        contains('PreTranslationTaskManager.instance.resumePendingTasks()'),
      );
      expect(deferredBody, contains('_cleanupLegacyData'));
      expect(deferredBody, contains('AutoUpdater.cleanupResidualApks'));
      expect(deferredBody, contains('_initializeFonts'));
      expect(deferredBody, contains('startClearCache'));
    });

    test('旧数据清理拆分后仍保留账号迁移', () {
      final oldDataBody = _section(
        initSource,
        'Future<void> _checkOldData() async',
        'Future<void> _cleanupLegacyData() async',
      );
      final legacyBody = _section(
        initSource,
        'Future<void> _cleanupLegacyData() async',
        'Future<void> _checkAccountData() async',
      );

      expect(oldDataBody, contains('await _checkAccountData()'));
      expect(oldDataBody, isNot(contains('/comic_source/cookies/')));
      expect(oldDataBody, isNot(contains('/cachedNetwork')));
      expect(legacyBody, isNot(contains('/cookies')));
      expect(legacyBody, isNot(contains('eh_cookies')));
      expect(legacyBody, contains('/cachedNetwork'));
    });

    test('runApp 为首帧让路，延后初始化与着色器预加载挂在首帧回调', () {
      final mainBody = _section(
        mainSource,
        'void main(List<String> args)',
        'class _CustomScrollBehavior',
      );
      final runAppIndex = mainBody.indexOf('runApp(MyApp(');
      final postFrameIndex = mainBody.indexOf('addPostFrameCallback');
      final deferredStartIndex = mainBody.indexOf('unawaited(_runDeferredStartup())');

      expect(runAppIndex, greaterThanOrEqualTo(0));
      expect(postFrameIndex, greaterThan(runAppIndex));
      expect(deferredStartIndex, greaterThan(postFrameIndex));
      expect(mainBody, contains('Future<void> _runDeferredStartup() async'));
      expect(mainBody, contains("_runGuardedStartupTask('Deferred startup', initDeferred)"));
      expect(mainBody, contains('ImageEnhanceShader.instance.preload()'));

      final preloadIndex = mainSource.indexOf('ImageEnhanceShader.instance.preload()');
      final runAppIndexInFile = mainSource.indexOf('runApp(MyApp(');
      expect(preloadIndex, greaterThan(runAppIndexInFile));
    });

    test('液态玻璃预编译仅在用户开启时执行', () {
      final mainBody = _section(
        mainSource,
        'void main(List<String> args)',
        'class _CustomScrollBehavior',
      );

      expect(mainBody, isNot(contains('await LiquidGlassWidgets.initialize()')));
      expect(mainBody, contains("appdata.settings.length > 103"));
      expect(mainBody, contains("appdata.settings[103] == '1'"));
      expect(mainBody, contains('LiquidGlassWidgets.initialize()'));
      expect(mainBody, contains("'Liquid Glass prewarm'"));
    });

    test('FlutterError 处理器在初始化前安装', () {
      final mainBody = _section(
        mainSource,
        'void main(List<String> args)',
        'class _CustomScrollBehavior',
      );
      final errorHandlerIndex = mainBody.indexOf('FlutterError.onError');
      final initIndex = mainBody.indexOf('await init();');

      expect(errorHandlerIndex, greaterThanOrEqualTo(0));
      expect(initIndex, greaterThan(errorHandlerIndex));
    });
  });
}
