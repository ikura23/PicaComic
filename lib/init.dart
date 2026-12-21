import 'dart:async';
import 'dart:io' as io;

import 'package:app_links/app_links.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_translation/pre_translation_tasks.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/pages/follow_updates_page.dart';
import 'package:pica_comic/pages/settings/app_updater.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/http_proxy.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/picacg_network/models.dart';
import 'package:pica_comic/utils/app_links.dart';
import 'package:pica_comic/utils/background_service.dart';
import 'package:pica_comic/utils/cache_auto_clear.dart';
import 'package:pica_comic/utils/io_extensions.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/ohos_device_info.dart';
import 'package:pica_comic/utils/opencc.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:pica_comic/utils/android_first_use_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:workmanager/workmanager.dart';

import 'base.dart';
import 'foundation/comic_source/built_in/ehentai.dart';
import 'foundation/comic_source/built_in/ht_manga.dart';
import 'foundation/comic_source/built_in/jm.dart';
import 'foundation/comic_source/built_in/nhentai.dart';
import 'foundation/comic_source/built_in/picacg.dart';
import 'foundation/app.dart';
import 'foundation/ohos_path_provider.dart';
import 'foundation/ohos_shared_preferences_store.dart';
import 'foundation/ohos_sqlite.dart';
import 'foundation/platform_utils.dart';
import 'network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/utils/font_manager.dart';

Future<void> init() async {
  try {
    OhosPathProvider.registerIfNeeded();
    configureOhosSqlite();
    await App.init();
    await OhosDeviceInfoBridge.initialize();
    if (PlatformUtils.isOhos) {
      SharedPreferencesStorePlatform.instance =
          OhosSharedPreferencesStore("${App.dataPath}/shared_prefs.json");
    }
    // 日志统一落盘至应用私有目录，避免写入公开外置存储引发隐私风险
    io.File? logFile = io.File("${App.dataPath}/log.txt");
    if (App.isIOS) {
      logFile = null;
    }
    LogManager.rotateLogFile(logFile);
    LogManager.addLog(LogLevel.info, "App Status", "Start initialization.");

    // 安全读取应用数据
    try {
      var dataReadSuccess = await appdata.readData();
      if (!dataReadSuccess) {
        LogManager.addLog(LogLevel.warning, "Init",
            "Failed to read some app data, using defaults");
      }
    } catch (e) {
      LogManager.addLog(
          LogLevel.error, "Init", "Critical error reading app data: $e");
      // 尝试重新初始化应用数据
      try {
        appdata = Appdata();
        await appdata.readData();
      } catch (e2) {
        LogManager.addLog(
            LogLevel.error, "Init", "Failed to reinitialize app data: $e2");
      }
    }
    Log.syncVerboseNetwork(
      appdata.settings.length > 112 && appdata.settings[112] == "1",
    );
    // 自定义字体可能影响首帧排版，仅在确实配置时提前扫描；默认字体延后加载。
    if (_hasConfiguredCustomFont()) {
      await _initializeFonts();
    }

    SingleInstanceCookieJar("${App.dataPath}/cookies.db");
    HttpProxyServer.createConfigFile();
    if (appdata.settings[58] == "1") {
      HttpProxyServer.startServer();
    }
    if (App.isAndroid) {
      final appLinks = AppLinks();
      appLinks.allUriLinkStream.listen((uri) async {
        while (App.mainNavigatorKey == null) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        handleAppLinks(uri);
      });
    }
    if (supportsWorkmanager) {
      Workmanager().initialize(
        onStart,
      );
    }
    await checkDownloadPath();
    await _checkOldData();

    // 初始化Android平台的firstUse管理器
    if (App.isAndroid) {
      await AndroidFirstUseManager.instance.init();
      await AndroidFirstUseManager.instance.migrateFromSharedPreferences();
    }

    await JsEngine().init();

    try {
      await ComicSource.init();
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Init", "ComicSource init failed!\n$e$s");
    }

    await Future.wait([
      downloadManager.init(),
      NhentaiNetwork().init(),
      JmNetwork().init(),
      LocalFavoritesManager().init(),
      HistoryManager().init(),
      TranslationStore().init(),
      AppTranslation.init(),
      OpenCC.init(),
    ]);
    // 登录状态依赖异步 Cookie 加载，复用上方已完成的初始化。
    if (NhentaiNetwork().logged && nhentai.data['account'] != 'ok') {
      try {
        nhentai.data['account'] = 'ok';
        await nhentai.saveData();
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, 'Init', 'NH account migration failed: $e\n$s');
      }
    }
    CacheManager().setLimitSize(appdata.appSettings.cacheLimit);
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "Init", "App initialization failed!\n$e$s");

    // 尝试基本初始化，确保应用可以启动
    try {
      appdata = Appdata();
      await appdata.readData();
      LogManager.addLog(
          LogLevel.info, "Init", "Basic initialization completed");
    } catch (e2, s2) {
      LogManager.addLog(
          LogLevel.error, "Init", "Basic initialization failed!\n$e2$s2");
    }
  }
}

bool _hasConfiguredCustomFont() =>
    isCustomFontName(GlobalSettingAccessors.fontFamily.read(appdata.settings));

// 部分旧版将状态栏开关写在同一索引，不能当作字体名。
bool isCustomFontName(String value) =>
    value.isNotEmpty && value != '0' && value != '1';

bool _fontManagerInitialized = false;

Future<void> _initializeFonts() async {
  if (_fontManagerInitialized) return;
  _fontManagerInitialized = true;
  try {
    await FontManager().init();
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "FontManager", "Startup font scan failed!\n$e\n$s");
  }
}

typedef DeferredStartupTask = FutureOr<void> Function();

/// 顺序执行首帧之后可安全推迟的初始化任务；单个任务失败不会中断其余任务。
Future<void> runDeferredStartupTasks(
  Iterable<DeferredStartupTask> tasks, {
  void Function(Object error, StackTrace stack)? onError,
}) async {
  for (final task in tasks) {
    try {
      await task();
    } catch (error, stack) {
      onError?.call(error, stack);
    }
  }
}

/// 保证同一进程内只调度一次延后初始化，避免重复打开数据库或重复加载资源。
class DeferredStartupCoordinator {
  DeferredStartupCoordinator({this.onError});

  final void Function(Object error, StackTrace stack)? onError;
  Future<void>? _pending;

  bool get isScheduled => _pending != null;

  Future<void> schedule(Iterable<DeferredStartupTask> Function() buildTasks) {
    return _pending ??= runDeferredStartupTasks(
      buildTasks(),
      onError: onError,
    );
  }
}

final _deferredStartupCoordinator = DeferredStartupCoordinator(
  onError: (error, stack) {
    LogManager.addLog(
      LogLevel.error,
      "Init",
      "Deferred startup task failed!\n$error\n$stack",
    );
  },
);

/// 仅执行不参与首帧展示、且不阻塞账号/离线库/漫画源可用性的初始化。
Future<void> initDeferred() {
  return _deferredStartupCoordinator.schedule(() => [
        () async {
          FollowUpdatesService.initChecker();
        },
        () async {
          PreTranslationTaskManager.instance.resumePendingTasks();
        },
        _cleanupLegacyData,
        AutoUpdater.cleanupResidualApks,
        _initializeFonts,
        startClearCache,
      ]);
}

Future<void> _checkOldData() async {
  try {
    if (int.parse(appdata.settings[17]) >= 4) {
      appdata.settings[17] = '0';
    }
    if (int.parse(appdata.settings[40]) > 40) {
      appdata.settings[40] = '40';
    }
    // 只在设置项58未设置时强制关闭DNS覆写（默认关闭，用户可自行开启）
    if (appdata.settings[58].isEmpty || appdata.settings[58] == '') {
      appdata.settings[58] = '0'; // 强制关闭DNS覆写，用户之后可以自行打开开关
      appdata.writeData(); // 保存设置以确保持久化
    }
    // 禁用iOS原生底部导航栏（设置项90），已移除该开关
    if (appdata.settings.length > 90 && appdata.settings[90] == "1") {
      appdata.settings[90] = "0";
      appdata.writeData();
    }
    appdata.blockingKeyword.removeWhere((value) => value.isEmpty);

    await _checkAccountData();
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "Init", "Check old data failed!\n$e$s");
  }
}

Future<void> _cleanupLegacyData() async {
  try {
    // 仅清理废弃缓存。旧登录目录不属于缓存，不能在后台直接删除。
    if (io.File("${App.dataPath}/cache.json").existsSync()) {
      io.File("${App.dataPath}/cache.json").deleteIgnoreError();
    }
    if (io.Directory("${App.cachePath}/imageCache").existsSync()) {
      io.Directory("${App.cachePath}/imageCache")
          .deleteIgnoreError(recursive: true);
    }
    if (io.Directory("${App.cachePath}/cachedNetwork").existsSync()) {
      io.Directory("${App.cachePath}/cachedNetwork")
          .deleteIgnoreError(recursive: true);
    }
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "Init", "Clean legacy data failed!\n$e$s");
  }
}

Future<void> _checkAccountData() async {
  var s = await SharedPreferences.getInstance();
  if (s.getString('picacgAccount') != null) {
    var account = s.getString('picacgAccount');
    var pwd = s.getString('picacgPassword');
    var token = s.getString('token');
    picacg.data['account'] = [account, pwd];
    picacg.data['token'] = token;
    picacg.data['user'] = Profile(
      s.getString("userId") ?? "",
      s.getString("userAvatar") ?? '',
      s.getString("userEmail") ?? "",
      s.getInt("userExp") ?? 0,
      s.getInt("userLevel") ?? 0,
      s.getString("userName") ?? "",
      s.getString("userTitle") ?? "",
      false,
      '',
      '',
    ).toJson();
    picacg.data['appChannel'] = s.getString("appChannel") ?? "3";
    picacg.data['imageQuality'] = s.getString('image') ?? "original";
    await picacg.saveData();
    await s.remove('picacgAccount');
  }
  if (s.getString("jmName") != null) {
    var account = s.getString('jmName');
    var pwd = s.getString('jmPwd');
    jm.data['account'] = [account, pwd];
    jm.data['name'] = account;
    await s.remove("jmName");
    await jm.saveData();
  }
  if (s.getString("ehAccount") != null) {
    ehentai.data['account'] = 'ok';
    ehentai.data['name'] = s.getString("ehAccount")!;
    await s.remove("ehAccount");
    await ehentai.saveData();
  }
  if (s.getString('htName') != null) {
    var account = s.getString('htName');
    var pwd = s.getString('htPwd');
    htManga.data['account'] = [account, pwd];
    htManga.data['name'] = account;
    await s.remove('htName');
    await htManga.saveData();
  }
}
