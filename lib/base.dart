import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/notification.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'foundation/def.dart';
import 'foundation/global_setting_accessors.dart';
export 'foundation/def.dart';
export 'foundation/global_setting_accessors.dart';

String get pathSep => Platform.pathSeparator;

var downloadManager = DownloadManager();

/// 阅读器高频设置下标常量，避免在各处硬编码索引。
class ReaderSettingKeys {
  static const int flipPageWithClick = 0;
  static const int showButtonsInReader = 4;
  static const int useVolumeKeyChangePage = 7;
  static const int readingMethod = 9;
  static const int keepScreenOn = 14;
  static const int reduceBrightnessInDarkMode = 18;
  static const int preloadPageCount = 28;
  static const int autoPageTurnInterval = 33;
  static const int tapPageTurnRange = 40;
  static const int imageBoxFit = 41;
  static const int limitImageWidth = 43;
  static const int doubleTapZoom = 49;
  static const int reverseTapPageTurn = 70;
  static const int fixedScreenOrientation = 76;
  static const int showChapterComments = 92;
  static const int alwaysShowStatusBar = 95;
  static const int showClockAndBattery = 98;
  static const int showChapterCommentsAtEnd = 99;
  static const int verticalAlignMode = 113;
  static const int tapBothSidesNextPage = 114;
  static const int tapPageTurnAnimation = 115;
}

class Appdata {
  static String normalizeDownloadSort(String value) {
    final order = int.tryParse(value.isEmpty ? '' : value[0]) ?? 0;
    final ascending = value.length > 1 && value[1] == '1';
    return '${order <= 3 ? order : 0}${ascending ? 1 : 0}';
  }

  ///搜索历史
  List<String> searchHistory = [];
  Set<String> favoriteTags = {};

  ///历史记录管理器, 可以通过factory构造函数访问, 也可以通过这里访问
  var history = HistoryManager();

  ///设置
  static const List<String> _defaultSettings = [
    "1", //0 点击屏幕左右区域翻页
    "dd", //1 排序方式
    "1", //2 启动时检查更新
    "0", //3 Api请求地址, 为0时表示使用哔咔官方Api, 为1表示使用转发服务器
    "1", //4 宽屏时显示前进后退关闭按钮
    "1", //5 是否显示头像框
    "1", //6 启动时签到
    "1", //7 使用音量键翻页
    "0", //8 代理设置, 0代表使用系统代理
    "4", //9 翻页方式: 1从左向右,2从右向左,3从上至下,4从上至下(连续)
    "0", //10 是否第一次使用
    "0", //11 收藏夹浏览方式, 0为正常浏览, 1为分页浏览
    "0", //12 阻止屏幕截图
    "0", //13 需要生物识别
    "1", //14 阅读器中保持屏幕常亮
    "1", //15 Jm自动选择域名
    "0", //16 Jm分类漫画排序模式, 值为 ComicsOrder 的索引
    "0", //17 Jm分流
    "0", //18 夜间模式降低图片亮度
    "0", //19 Jm搜索漫画排序模式, 值为 ComicsOrder 的索引
    "0", //20 Eh画廊站点, 1表示e-hentai, 2表示exhentai
    "111111", //21 启用的漫画源
    "", //22 下载目录, 仅Windows端, 为空表示使用App数据目录
    "0", //23 初始页面,
    "0", //24 当前页面状态（用于恢复应用状态）
    "0", //25 漫画列表显示模式
    "00", //26 已下载页面排序模式: 时间, 漫画名, 作者名, 大小
    "0", //27 颜色
    "2", //28 预加载页数
    "0", //29 eh优先加载原图
    "1", //30 picacg收藏夹新到旧
    "https://www.wnacg.com", //31 绅士漫画域名
    "0", //32  深色模式: 0-跟随系统, 1-禁用, 2-启用
    "5", //33 自动翻页时间
    "1000", //34 缓存数量限制
    "500", //35 缓存大小限制
    "1", //36 翻页动画
    "0", //37 禁漫图片分流
    "0", //38 高刷新率
    "0", //39 nhentai搜索排序
    "25", //40 点按翻页识别范围(0-50),
    "0", //41 阅读器图片布局方式, 0-contain, 1-fitWidth, 2-fitHeight
    "0", //42 禁漫收藏夹排序模式, 0-最新收藏, 1-最新更新
    "1", //43 限制图片宽度
    "0,1.0", //44 comic display type
    "", //45 webdav
    "0", //46 webdav version
    "0", //47 eh warning
    "https://nhentai.net", //48 nhentai domain (deprecated)
    "1", //49 阅读器中双击放缩
    "", //50 language, empty=system
    "", //51 默认收藏夹
    "1", //52 favorites
    "0", //53 本地收藏添加位置(尾/首)
    "0", //54 阅读后移动本地收藏(否/尾/首)
    "0", //55 长按缩放(已停用，保留槽位兼容旧配置)
    "https://18comic.vip", //56 jm domain
    "1", //57 show page info in reader
    "0", //58 hosts
    "012345678", //59 explore page(废弃)
    "0", //60 action when local favorite is tapped
    "0", //61 check link in clipboard
    "10000", //62 漫画信息页面工具栏: "快速收藏".tl, "复制标题".tl, "复制链接".tl, "分享".tl, "搜索相似".tl
    "0", //63 初始搜索目标
    "0", //64 启用侧边翻页
    "0", //65 本地收藏显示数量
    "0", //66 缩略图布局: 覆盖, 容纳
    "picacg,ehentai,jm,htmanga,nhentai", //67 分类页面
    "picacg,ehentai,jm,htmanga,nhentai", //68 收藏页面
    "0", //69 自动添加语言筛选
    "0", //70 反转点按识别
    "1", // 71 关联网络收藏夹后每次刷新拉取几页
    "1", //72 漫画块显示收藏状态
    "0", //73 漫画块显示阅读位置
    "1.0", //74 图片收藏大小
    "", //75 eh profile
    "0", //76 阅读器内固定屏幕方向: 0-禁用, 1-横屏, 2-竖屏
    "picacg,Eh主页,Eh热门,禁漫主页,禁漫最新,hitomi,绅士漫画,nhentai", //77 探索页面
    "0", //78 已下载的eh漫画优先显示副标题
    "6", //79 下载并行
    "1", //80 启动时检查自定义漫画源的更新
    "1", //81 使用深色背景
    "000000", //82 内置漫画源启用状态,
    "1", //83 完全隐藏屏蔽的作品
    "0", //84 纯黑色模式
    "www.cdntwice.org,www.cdnsha.org,www.cdnaspa.cc,www.cdnntr.cc", //85 jm api domains
    "https://cdn-msp.jmapiproxy3.cc", //86 jm image url
    "gold-usergeneratedcontent.net", //87 hitomi cdn url
    "0", //88
    "2.0.11", //89 jm app version
    "0", //90
    "0", //91 Fluent UI
    "1", //92 显示章节评论
    "0", //93 在搜索列表中隐藏已阅读项目
    "100", //94 已读项目隐藏阈值
    "0", //95 阅读器中始终显示状态栏
    "0", //96 主页历史记录样式, 0-封面, 1-文本
    "0", //97 多标签或门搜索(实验性)
    "0", //98 在阅读器中显示时间和电量信息
    "0", //99 章节末尾显示评论
    "", //100 webdav disableSyncFields
    "0", //101
    "0", //102 下载时保存章节评论
    "0", //103 液态玻璃底部导航栏
    "0", //104 下载漫画时保存普通评论
    "0", //105 使用 Codeberg 代替 GitHub
    "0", //106 忽略证书错误
    "0", //107 阅读器图像增强
    "0.5", //108 阅读器锐化强度
    "0.0", //109 阅读器清晰度
    "0.0", //110 阅读器对比度
    "0.0", //111 阅读器色彩鲜艳度
    "0", //112 记录所有网络请求日志
    "0", //113 阅读器画面垂直对齐: 0-居中, 1-靠上贴边, 2-靠下贴边
    "0", //114 点按翻页左右点击均向下一页: 0-关, 1-开
    "1", //115 点按翻页动效（EhViewer 丝滑缓动风格）: 1-开, 0-关
    "1", //116 自动识别剪贴板 JM 车牌号（默认开启）
    "", //117 自定义全局字体家族名（独立槽位，与 95 阅读器状态栏解耦）
  ];

  /// 迁移旧版与 `settings[95]`（阅读器状态栏开关）撞车的自定义字体名到独立槽位 `117`。
  /// [padOnlyWhenMigrating] 为 `true` 时，仅在确实发现旧字体时才补齐长度，避免拉长旧备份数组。
  static bool migrateLegacyFontSetting(
    List<String> targetSettings, {
    bool padOnlyWhenMigrating = false,
  }) {
    if (!padOnlyWhenMigrating) {
      while (targetSettings.length < _defaultSettings.length) {
        targetSettings.add(_defaultSettingAt(targetSettings.length));
      }
    }
    if (targetSettings.length <= ReaderSettingKeys.alwaysShowStatusBar) {
      return false;
    }
    final legacySlot = targetSettings[ReaderSettingKeys.alwaysShowStatusBar];
    final isLegacyCustomFont =
        legacySlot.isNotEmpty && legacySlot != '0' && legacySlot != '1';
    if (!isLegacyCustomFont) return false;
    while (targetSettings.length < _defaultSettings.length) {
      targetSettings.add(_defaultSettingAt(targetSettings.length));
    }
    if (GlobalSettingAccessors.fontFamily.read(targetSettings).isEmpty) {
      GlobalSettingAccessors.fontFamily.write(targetSettings, legacySlot);
    }
    targetSettings[ReaderSettingKeys.alwaysShowStatusBar] = '0';
    return true;
  }

  List<String> settings = List<String>.of(_defaultSettings);

  /// 旧设置中损坏/非字符串槽位的安全兜底：已知下标用原默认值，未知尾部用 "0"。
  static String _defaultSettingAt(int index) =>
      index >= 0 && index < _defaultSettings.length
          ? _defaultSettings[index]
          : "0";

  /// 逐项降级旧设置/备份设置列表，保留每个合法字符串值、下标、顺序与未知尾部。
  List<String> _decodeSettingsList(List<dynamic> raw, String source) {
    final result = <String>[];
    final degradedIndexes = <int>[];
    for (var i = 0; i < raw.length; i++) {
      final value = raw[i];
      if (value is String) {
        result.add(value);
      } else {
        result.add(_defaultSettingAt(i));
        degradedIndexes.add(i);
      }
    }
    if (degradedIndexes.isNotEmpty) {
      LogManager.addLog(
          LogLevel.warning,
          "Appdata.$source",
          "Degraded ${degradedIndexes.length} non-string settings at indexes "
          "$degradedIndexes");
    }
    return result;
  }

  /// 隐式数据, 用于存储一些不需要用户设置的数据, 此数据通常为某些组件的状态, 此设置不应当被同步
  List<String> implicitData = [
    "1;;", //收藏夹状态
    "0", // 双页模式下第一页显示单页
    "0", // 点击关闭按钮时不显示提示
    webUA, // UA
    "title", // 图片收藏排序方式
    "timeAsc", // 按时间升序
    "timeDesc", // 按时间降序
    "maxFavorites", // 按收藏数量
    "favoritesCompareComicPages", // 收藏数比上总页数
    "all", // 图片收藏时间筛选
    "lastWeek", // 最近一周
    "lastMonth", // 最近一个月
    "lastHalfYear", // 最近半年
    "lastYear", // 最近一年
    "0", // 图片收藏数量筛选
    "1", //15 webdav autoSync
    "", //16 收藏更新页数，空值兼容以前与自动同步共用的设置
  ];

  bool get autoSyncEnabled => implicitData[15] == '1';

  int get favoriteUpdatePages {
    final saved = int.tryParse(implicitData[16]);
    final legacy = int.tryParse(implicitData[15]) ?? 1;
    return saved ?? (legacy > 0 ? legacy : 1);
  }

  void setAutoSync(bool enabled) {
    implicitData[16] = favoriteUpdatePages.toString();
    implicitData[15] = enabled ? '1' : '0';
  }

  /// Dynamic image-translation settings. Kept separate from the legacy
  /// numeric lists so existing settings files remain backward compatible.
  Map<String, dynamic> translationSettings = {};
  Map<String, dynamic> translationImplicitData = {};

  static const _translationReaderSettingsKey = 'readerSettings';

  dynamic getTranslationReaderSetting(
      String? comicId, String? sourceKey, String name) {
    if (comicId != null && sourceKey != null) {
      var all = translationSettings[_translationReaderSettingsKey];
      if (all is Map) {
        var values = all['$comicId@$sourceKey'];
        if (values is Map && values.containsKey(name)) {
          return values[name];
        }
      }
    }
    return translationSettings[name];
  }

  dynamic getDeviceTranslationReaderSetting(String name) {
    return translationSettings[name];
  }

  void setTranslationReaderSetting(
      String? comicId, String? sourceKey, String name, dynamic value) {
    if (comicId == null || sourceKey == null) {
      if (value == null) {
        translationSettings.remove(name);
      } else {
        translationSettings[name] = value;
      }
    } else {
      var all = Map<String, dynamic>.from(
          translationSettings[_translationReaderSettingsKey] as Map? ?? {});
      var key = '$comicId@$sourceKey';
      var values = Map<String, dynamic>.from(all[key] as Map? ?? {});
      if (value == null) {
        values.remove(name);
      } else {
        values[name] = value;
      }
      if (values.isEmpty) {
        all.remove(key);
      } else {
        all[key] = values;
      }
      translationSettings[_translationReaderSettingsKey] = all;
    }
    saveData();
  }

  Future<void> writeFavoriteTags() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/favoriteTags.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(favoriteTags.join('\n'));
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeFavoriteTags",
            "Failed to write favorite tags: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("favoriteTags", favoriteTags.toList());
    }
  }

  Future<void> readFavoriteTags() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/favoriteTags.txt");
          if (await file.exists()) {
            var data = (await file.readAsString()).split('\n');
            favoriteTags = data.toSet();
          } else {
            await writeFavoriteTags();
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readFavoriteTags",
            "Failed to read favorite tags: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      favoriteTags = (s.getStringList("favoriteTags") ?? []).toSet();
    }
  }

  Future<int?> readLastCheckUpdate() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/lastCheckUpdate.txt");
          if (await file.exists()) {
            var content = await file.readAsString();
            return int.tryParse(content);
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readLastCheckUpdate",
            "Failed to read lastCheckUpdate: $e");
      }
      return null;
    } else {
      var s = await SharedPreferences.getInstance();
      return s.getInt("lastCheckUpdate");
    }
  }

  void writeLastCheckUpdate(int time) async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/lastCheckUpdate.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(time.toString());
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeLastCheckUpdate",
            "Failed to write lastCheckUpdate: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setInt("lastCheckUpdate", time);
    }
  }

  Future<int?> readLastComicSourceCheck() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/lastComicSourceCheck.txt");
          if (await file.exists()) {
            var content = await file.readAsString();
            return int.tryParse(content);
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readLastComicSourceCheck",
            "Failed to read lastComicSourceCheck: $e");
      }
      return null;
    } else {
      var s = await SharedPreferences.getInstance();
      return s.getInt("lastComicSourceCheck");
    }
  }

  void writeLastComicSourceCheck(int time) async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/lastComicSourceCheck.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(time.toString());
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeLastComicSourceCheck",
            "Failed to write lastComicSourceCheck: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setInt("lastComicSourceCheck", time);
    }
  }

  /// 保序去重合并搜索历史：去除空白项，重复项保留最新出现的位置。
  static List<String> mergeSearchHistory(
    Iterable<String> existing,
    Iterable<String> incoming,
  ) {
    final merged = <String>[];
    for (final item in existing) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty) merged.add(trimmed);
    }
    for (final item in incoming) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty) merged.add(trimmed);
    }
    final result = <String>[];
    final seen = <String>{};
    for (var i = merged.length - 1; i >= 0; i--) {
      final item = merged[i];
      if (seen.add(item)) result.add(item);
    }
    return result.reversed.toList();
  }

  Future<void> writeSearchHistory() async {
    final data = searchHistory
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/searchHistory.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(data.join('\n'));
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeSearchHistory",
            "Failed to write search history: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("search", data);
    }
  }

  Future<void> readSearchHistory() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/searchHistory.txt");
          if (await file.exists()) {
            var data = (await file.readAsString())
                .split('\n')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList();
            searchHistory = data;
          } else {
            await writeSearchHistory();
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readSearchHistory",
            "Failed to read search history: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      searchHistory = (s.getStringList("search") ?? [])
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
  }

  Future<Map<String, dynamic>> _readTranslationMap(String fileName) async {
    try {
      var file = File('${App.dataPath}/$fileName');
      if (!file.existsSync()) return {};
      var decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      LogManager.addLog(LogLevel.warning, 'Appdata._readTranslationMap',
          '$fileName contains invalid data format');
    } catch (e) {
      LogManager.addLog(LogLevel.error, 'Appdata._readTranslationMap',
          'Failed to read $fileName: $e');
    }
    return {};
  }

  Future<void> _writeTranslationMap(
      String fileName, Map<String, dynamic> values) async {
    try {
      await File('${App.dataPath}/$fileName').writeAsString(jsonEncode(values));
    } catch (e) {
      LogManager.addLog(LogLevel.error, 'Appdata._writeTranslationMap',
          'Failed to write $fileName: $e');
    }
  }

  Future<void> saveData([bool syncData = true]) => updateSettings(syncData);

  Future<void> writeImplicitData() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/implicitData.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(implicitData.join('\n'));
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeImplicitData",
            "Failed to write implicit data: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("implicitData", implicitData);
    }
    await _writeTranslationMap(
        'image_translation_implicit_data.json', translationImplicitData);
  }

  Future<void> readImplicitData() async {
    translationImplicitData =
        await _readTranslationMap('image_translation_implicit_data.json');
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/implicitData.txt");
          if (await file.exists()) {
            var data = (await file.readAsString()).split('\n');
            while (implicitData.length < data.length) {
              implicitData.add("");
            }
            for (int i = 0; i < data.length && i < implicitData.length; i++) {
              implicitData[i] = data[i];
            }
          } else {
            await writeImplicitData();
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readImplicitData",
            "Failed to read implicit data: $e");
      }
    } else {
      try {
        var s = await SharedPreferences.getInstance();
        var data = s.getStringList("implicitData");
        if (data == null) {
          writeImplicitData();
          return;
        }

        // 确保implicitData数组有足够的元素
        while (implicitData.length < data.length) {
          implicitData.add("");
        }

        // 安全复制数据
        for (int i = 0; i < data.length && i < implicitData.length; i++) {
          implicitData[i] = data[i];
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readImplicitData",
            "Failed to read implicit data: $e");
      }
    }
  }

  Future<void> writeBlockingKeyword() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/blockingKeyword.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(blockingKeyword.join('\n'));
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeBlockingKeyword",
            "Failed to write blocking keyword: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("blockingKeyword", blockingKeyword);
    }
  }

  Future<void> readBlockingKeyword() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/blockingKeyword.txt");
          if (await file.exists()) {
            var data = (await file.readAsString()).split('\n');
            if (data.length == 1 && data[0].isEmpty) {
              data.clear();
            }
            blockingKeyword = data;
          } else {
            await writeBlockingKeyword();
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readBlockingKeyword",
            "Failed to read blocking keyword: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      blockingKeyword = s.getStringList("blockingKeyword") ?? [];
    }
  }

  Future<void> writeJmBlockingKeyword() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/jmBlockingKeyword.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(jmBlockingKeyword.join('\n'));
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeJmBlockingKeyword",
            "Failed to write jm blocking keyword: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("jmBlockingKeyword", jmBlockingKeyword);
    }
  }

  Future<void> readJmBlockingKeyword() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/jmBlockingKeyword.txt");
          if (await file.exists()) {
            var data = (await file.readAsString()).split('\n');
            if (data.length == 1 && data[0].isEmpty) {
              data.clear();
            }
            jmBlockingKeyword = data;
          } else {
            await writeJmBlockingKeyword();
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readJmBlockingKeyword",
            "Failed to read jm blocking keyword: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      jmBlockingKeyword = s.getStringList("jmBlockingKeyword") ?? [];
    }
  }

  Future<void> writeBlockedCommentWords() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/blockedCommentWords.txt");
          if (!await file.exists()) {
            await file.create();
          }
          await file.writeAsString(blockedCommentWords.join('\n'));
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.writeBlockedCommentWords",
            "Failed to write blocked comment words: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("blockedCommentWords", blockedCommentWords);
    }
  }

  Future<void> readBlockedCommentWords() async {
    if (Platform.isAndroid) {
      try {
        var externalDirectory = await getExternalStorageDirectory();
        if (externalDirectory != null) {
          var file = File("${externalDirectory.path}/blockedCommentWords.txt");
          if (await file.exists()) {
            var data = (await file.readAsString()).split('\n');
            if (data.length == 1 && data[0].isEmpty) {
              data.clear();
            }
            blockedCommentWords = data;
          } else {
            await writeBlockedCommentWords();
          }
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readBlockedCommentWords",
            "Failed to read blocked comment words: $e");
      }
    } else {
      var s = await SharedPreferences.getInstance();
      blockedCommentWords = s.getStringList("blockedCommentWords") ?? [];
    }
  }

  ///屏蔽的关键词
  List<String> blockingKeyword = [];

  ///禁漫天堂专用屏蔽关键词
  List<String> jmBlockingKeyword = [];

  ///评论屏蔽词
  List<String> blockedCommentWords = [];

  ///是否第一次使用的判定, 用于显示提示
  List<String> firstUse = [
    "0", //屏蔽关键词1
    "0", //屏蔽关键词2(已废弃)
    "0", //漫画详情页
    "0", //是否进入过app
    "0", //显示本地收藏夹的管理提示
  ];

  ///阅读器设置
  List<String> readerSetting = [
    "1", //屏蔽关键词1
    "1", //屏蔽关键词2(已废弃)
    "1", //漫画详情页
    "0", //是否进入过app
    "1", //显示本地收藏夹的管理提示
  ];

  int getSearchMode() {
    var modes = ["dd", "da", "ld", "vd"];
    return modes.indexOf(settings[1]);
  }

  void setSearchMode(int mode) async {
    var modes = ["dd", "da", "ld", "vd"];
    settings[1] = modes[mode];
    updateSettings();
  }

  Future<void> readSettings() async {
    translationSettings =
        await _readTranslationMap('image_translation_settings.json');
    try {
      var settingsFile = File("${App.dataPath}/settings");

      List<String> st;

      if (settingsFile.existsSync()) {
        try {
          var json = jsonDecode(await settingsFile.readAsString());
          if (json is List) {
            st = _decodeSettingsList(json, "readSettings");
          } else {
            st = [];
            LogManager.addLog(LogLevel.warning, "Appdata.readSettings",
                "Settings file contains invalid data format");
          }
        } catch (e) {
          LogManager.addLog(LogLevel.error, "Appdata.readSettings",
              "Failed to read settings file: $e");
          st = [];
        }
      } else {
        st = [];
      }

      for (int i = 0; i < st.length; i++) {
        if (i < settings.length) {
          settings[i] = st[i];
        } else {
          settings.add(st[i]);
        }
      }

      while (settings.length < 91) {
        settings.add("0");
      }

      settings[26] = normalizeDownloadSort(settings[26]);
      final migratedLegacyFont = migrateLegacyFontSetting(settings);

      if (settings[10].isEmpty) {
        settings[10] = "0";
      }

      if (settings[13].isEmpty) {
        settings[13] = "0";
      }

      // 内置漫画源强制禁用并持久化, 确保旧版本读取同一设置文件时也是禁用状态
      if (settings[82] != "000000") {
        settings[82] = "000000";
        await updateSettings(false);
      } else if (migratedLegacyFont) {
        await updateSettings(false);
      }
    } catch (e) {
      LogManager.addLog(LogLevel.error, "Appdata.readSettings",
          "Critical error in readSettings: $e");
    }
  }

  /// 设置写盘串行队列：合并短时间内的连续写盘请求，避免并发写同一文件。
  Future<void> _settingsWriteQueue = Future<void>.value();
  Timer? _settingsWriteDebounce;
  bool _settingsWritePending = false;
  bool _settingsWriteSyncData = false;

  /// 立即把防抖队列中挂起的设置写入磁盘。
  Future<void> flushPendingSettingsWrite() async {
    _settingsWriteDebounce?.cancel();
    _settingsWriteDebounce = null;
    if (!_settingsWritePending) {
      return _settingsWriteQueue;
    }
    final syncData = _settingsWriteSyncData;
    _settingsWritePending = false;
    _settingsWriteSyncData = false;
    _enqueueSettingsWrite(syncData);
    return _settingsWriteQueue;
  }

  void _enqueueSettingsWrite(bool syncData) {
    _settingsWriteQueue = _settingsWriteQueue.then((_) async {
      try {
        final settingsFile = File("${App.dataPath}/settings");
        await settingsFile.writeAsString(jsonEncode(settings));
        await _writeTranslationMap(
            'image_translation_settings.json', translationSettings);
        if (syncData) {
          Webdav.scheduleAutoUpload();
        }
      } catch (e) {
        LogManager.addLog(LogLevel.error, 'Appdata.updateSettings',
            'Failed to write settings: $e');
      }
    });
  }

  Future<void> updateSettings([bool syncData = true]) async {
    _settingsWriteSyncData = _settingsWriteSyncData || syncData;
    _settingsWritePending = true;
    _settingsWriteDebounce?.cancel();
    _settingsWriteDebounce = Timer(const Duration(milliseconds: 200), () {
      _settingsWriteDebounce = null;
      if (!_settingsWritePending) {
        return;
      }
      final sync = _settingsWriteSyncData;
      _settingsWritePending = false;
      _settingsWriteSyncData = false;
      _enqueueSettingsWrite(sync);
    });
  }

  Future<void> writeFirstUse() async {
    var s = await SharedPreferences.getInstance();
    await s.setStringList("firstUse", firstUse);
  }

  void writeHistory() {}

  Future<void> writeData([bool sync = true]) async {
    await writeImplicitData();
    await updateSettings(sync);
    await flushPendingSettingsWrite();
    if (!App.isAndroid) {
      var s = await SharedPreferences.getInstance();
      await s.setStringList("firstUse", firstUse);
    }
  }

  Future<bool> readData() async {
    try {
      await readSettings();

      await readFavoriteTags();

      await readSearchHistory();

      await readBlockingKeyword();

      await readJmBlockingKeyword();

      await readBlockedCommentWords();

      if (!App.isAndroid) {
        var s = await SharedPreferences.getInstance();
        var firstUseData = s.getStringList("firstUse");
        if (firstUseData != null) {
          for (int i = 0; i < firstUseData.length && i < firstUse.length; i++) {
            firstUse[i] = firstUseData[i];
          }
        }
      }

      try {
        await readImplicitData();
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readData",
            "Failed to read implicit data: $e");
        writeImplicitData();
      }

      try {
        await readComicSpecificSettings();
      } catch (e) {
        LogManager.addLog(LogLevel.error, "Appdata.readData",
            "Failed to read comic specific settings: $e");
      }

      while (settings.length < 91) {
        settings.add("0");
      }

      return firstUse.length > 3 ? firstUse[3] == "1" : false;
    } catch (e) {
      LogManager.addLog(
          LogLevel.error, "Appdata.readData", "Failed to read app data: $e");
      await _resetToDefaults();
      return false;
    }
  }

  /// 重置应用数据为默认值
  Future<void> _resetToDefaults() async {
    try {
      LogManager.addLog(LogLevel.info, "Appdata._resetToDefaults",
          "Resetting app data to defaults");

      // 重置所有数据为默认值
      searchHistory = [];
      favoriteTags = {};
      blockingKeyword = [];
      jmBlockingKeyword = [];

      // 确保firstUse有默认值
      while (firstUse.length < 5) {
        firstUse.add("0");
      }

      // 不强制设置firstUse[3]为"1"，保持默认值，确保全新安装可以显示开始界面

      // 重置隐式数据
      translationSettings = {};
      translationImplicitData = {};
      await writeImplicitData();

      // 保存重置后的数据
      await writeData();

      LogManager.addLog(LogLevel.info, "Appdata._resetToDefaults",
          "Successfully reset app data");
    } catch (e) {
      LogManager.addLog(LogLevel.error, "Appdata._resetToDefaults",
          "Failed to reset app data: $e");
    }
  }

  Map<String, dynamic> toJson() => {
        "settings": settings,
        "firstUse": firstUse,
        "blockingKeywords": blockingKeyword,
        "favoriteTags": favoriteTags.toList(),
        "jmBlockingKeyword": jmBlockingKeyword,
        "blockedCommentWords": blockedCommentWords,
        "searchHistory": searchHistory,
        "comicSpecificSettings": _comicSpecificSettings,
        "translationSettings": translationSettings,
        "translationImplicitData": translationImplicitData,
      };

  /// 解析 `settings[100]` 中声明的跳过同步字段索引集合（兼容逗号/空白分隔）。
  Set<int> parseDisableSyncIndexes([String? raw, int? effectiveLength]) {
    final source =
        raw ?? (settings.length > 100 ? settings[100] : '');
    final limit = effectiveLength ?? settings.length;
    final result = <int>{};
    for (final part in source.split(RegExp(r'[,;\s]+'))) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) continue;
      final index = int.tryParse(trimmed);
      if (index != null && index >= 0 && index < limit) {
        result.add(index);
      }
    }
    return result;
  }

  Future<bool> readDataFromJson(Map<String, dynamic> json, {bool keepSyncConfig = false}) async {
    try {
      final rawSettings = json["settings"];
      if (rawSettings is! List) {
        throw const FormatException('设置格式不正确');
      }
      final newSettings = _decodeSettingsList(rawSettings, "readDataFromJson");
      // Older backups may contain only settings. Parse before changing live data.
      final rawFirstUse = json["firstUse"] ?? const [];
      if (rawFirstUse is! List) {
        throw const FormatException('首次使用记录格式不正确');
      }
      final newFirstUse = List<String>.from(rawFirstUse);
      final incomingComics = json['comicSpecificSettings'];
      if (incomingComics is Map && incomingComics.values.any((v) => v is! Map)) {
        throw const FormatException('单本漫画设置格式不正确');
      }
      var downloadPath =
          settings.length > 22 ? settings[22] : _defaultSettingAt(22);
      var authRequired =
          settings.length > 13 ? settings[13] : _defaultSettingAt(13);
      final syncConfig =
          settings.length > 45 ? settings[45] : _defaultSettingAt(45);
      // 合并前先迁移旧备份中存放在 95 槽位的自定义字体，避免被本机 117 掩盖而静默丢失。
      migrateLegacyFontSetting(newSettings, padOnlyWhenMigrating: true);
      final mergeLength = settings.length > newSettings.length
          ? settings.length
          : newSettings.length;
      // 解析本机/备份声明的跳过同步字段，导入时保留本机原值不覆盖
      final disabledFields = <int>{
        ...parseDisableSyncIndexes(
          settings.length > 100 ? settings[100] : '',
          mergeLength,
        ),
        ...parseDisableSyncIndexes(
          newSettings.length > 100 ? newSettings[100] : '',
          mergeLength,
        ),
      };
      final localSettings = List<String>.of(settings);
      for (var i = 0; i < mergeLength; i++) {
        final String next;
        if (disabledFields.contains(i)) {
          next = i < localSettings.length
              ? localSettings[i]
              : _defaultSettingAt(i);
        } else if (i < newSettings.length) {
          next = newSettings[i];
        } else {
          next = i < localSettings.length
              ? localSettings[i]
              : _defaultSettingAt(i);
        }
        if (i < settings.length) {
          settings[i] = next;
        } else {
          settings.add(next);
        }
      }
      while (settings.length < _defaultSettings.length) {
        settings.add(_defaultSettingAt(settings.length));
      }
      migrateLegacyFontSetting(settings);
      settings[26] = normalizeDownloadSort(settings[26]);
      settings[22] = downloadPath;
      settings[13] = authRequired;
      if (keepSyncConfig) settings[45] = syncConfig;
      for (var i = 0; i < firstUse.length && i < newFirstUse.length; i++) {
        firstUse[i] = newFirstUse[i];
      }
      if (json["history"] != null) {
        await history.readDataFromJson(json["history"]);
      }
      // merge data（兼容旧版备份缺少新增字段的情况，避免 List<dynamic> + List<String> 类型异常）
      blockingKeyword = <String>{
        if (json["blockingKeywords"] is List)
          ...(json["blockingKeywords"] as List).map((e) => e.toString()),
        ...blockingKeyword,
      }.toList();
      favoriteTags = <String>{
        if (json["favoriteTags"] is List)
          ...(json["favoriteTags"] as List).map((e) => e.toString()),
        ...favoriteTags,
      };
      if (json["jmBlockingKeyword"] is List) {
        jmBlockingKeyword = <String>{
          ...(json["jmBlockingKeyword"] as List).map((e) => e.toString()),
          ...jmBlockingKeyword,
        }.toList();
      }
      if (json["blockedCommentWords"] is List) {
        blockedCommentWords = <String>{
          ...(json["blockedCommentWords"] as List).map((e) => e.toString()),
          ...blockedCommentWords,
        }.toList();
      }
      // 兼容新旧备份键名（searchHistory / search），保序去重合并，
      // 绝不用空列表清空本机已有搜索历史
      final incomingSearchHistory = <String>[
        if (json["searchHistory"] is List)
          ...(json["searchHistory"] as List).map((e) => e.toString()),
        if (json["search"] is List)
          ...(json["search"] as List).map((e) => e.toString()),
      ];
      searchHistory = mergeSearchHistory(searchHistory, incomingSearchHistory);
      if (json['comicSpecificSettings'] is Map) {
        _comicSpecificSettings = Map<String, Map<String, dynamic>>.from(
          (json['comicSpecificSettings'] as Map).map(
            (k, v) => MapEntry(
              k.toString(),
              Map<String, dynamic>.from(v as Map),
            ),
          ),
        );
      } else {
        await readComicSpecificSettings();
      }
      if (json['translationSettings'] is Map) {
        translationSettings =
            Map<String, dynamic>.from(json['translationSettings'] as Map);
      }
      if (json['translationImplicitData'] is Map) {
        translationImplicitData =
            Map<String, dynamic>.from(json['translationImplicitData'] as Map);
      }
      await writeData(false);
      // 修复 Android 端导入后屏蔽关键词与收藏标签未落盘的 Bug
      await writeBlockingKeyword();
      await writeFavoriteTags();
      await writeJmBlockingKeyword();
      await writeBlockedCommentWords();
      await writeSearchHistory();
      await _saveComicSpecificSettings();
      return true;
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Appdata.readDataFromJson",
          "error reading appdata$e\n$s");
      return false;
    }
  }

  final appSettings = _Settings();

  /// 漫画特定阅读设置
  Map<String, Map<String, dynamic>> _comicSpecificSettings = {};

  /// 导出备份时读取漫画特定设置的只读副本。
  Map<String, dynamic> get comicSpecificSettings =>
      {for (final e in _comicSpecificSettings.entries) e.key: e.value};

  bool isComicSpecificSettingsEnabled(String comicId, String sourceKey) {
    return _comicSpecificSettings["$comicId@$sourceKey"]
                ?.containsKey("enabled") ==
            true &&
        _comicSpecificSettings["$comicId@$sourceKey"]!["enabled"] == true;
  }

  void setEnabledComicSpecificSettings(
    String comicId,
    String sourceKey,
    bool enabled,
  ) {
    var key = "$comicId@$sourceKey";
    _comicSpecificSettings.putIfAbsent(key, () => {});
    _comicSpecificSettings[key]!["enabled"] = enabled;
    _saveComicSpecificSettings();
  }

  /// 安全读取全局设置，长度不足时自动补齐，避免旧配置越界。
  String _readGlobalSetting(int index, {String fill = "0"}) {
    final list = settings;
    while (list.length <= index) {
      list.add(fill);
    }
    return list[index];
  }

  /// 安全写入全局设置，长度不足时自动补齐，避免旧配置越界。
  void _writeGlobalSetting(int index, String value, {String fill = "0"}) {
    final list = settings;
    while (list.length <= index) {
      list.add(fill);
    }
    list[index] = value;
  }

  /// 漫画源级覆盖在 `_comicSpecificSettings` 中使用的键名。
  static String _sourceOverrideKey(String sourceKey) => "@$sourceKey";

  /// 获取生效中的阅读设置，严格按「单本 → 漫画源 → 全局」依次回退。
  String getEffectiveReaderSetting(
      String? comicId, String? sourceKey, int index) {
    final hasComic = comicId != null && comicId.isNotEmpty;
    final hasSource = sourceKey != null && sourceKey.isNotEmpty;
    if (hasComic &&
        hasSource &&
        isComicSpecificSettingsEnabled(comicId, sourceKey)) {
      final value =
          _comicSpecificSettings["$comicId@$sourceKey"]?[index.toString()];
      if (value != null) {
        return value.toString();
      }
    }
    if (hasSource) {
      final sourceEntry = _comicSpecificSettings[_sourceOverrideKey(sourceKey)];
      final value = sourceEntry?[index.toString()];
      if (value != null) {
        return value.toString();
      }
    }
    return _readGlobalSetting(index);
  }

  /// 获取阅读设置，与 [getEffectiveReaderSetting] 共享实现，兼容旧调用方。
  String getReaderSetting(
      String? comicId, String? sourceKey, int settingIndex) {
    return getEffectiveReaderSetting(comicId, sourceKey, settingIndex);
  }

  /// 写入生效中的阅读设置：
  /// 传入 comicId 时仅写单本覆盖，不覆写全局；否则传入 sourceKey 时写源级覆盖；
  /// 两者都为空时才写入全局设置。
  void setEffectiveReaderSetting({
    String? comicId,
    String? sourceKey,
    required int index,
    required String value,
  }) {
    final hasComic = comicId != null && comicId.isNotEmpty;
    final hasSource = sourceKey != null && sourceKey.isNotEmpty;
    if (hasComic) {
      final key = "$comicId@${sourceKey ?? ''}";
      final existed = _comicSpecificSettings.containsKey(key);
      final entry = _comicSpecificSettings.putIfAbsent(key, () => {});
      if (!existed && entry["enabled"] == null) {
        // 直接写入单本覆盖时同步启用单本设置，避免写入后无法被读取到
        entry["enabled"] = true;
      }
      entry[index.toString()] = value;
      _saveComicSpecificSettings();
      return;
    }
    if (hasSource) {
      final key = _sourceOverrideKey(sourceKey);
      final entry = _comicSpecificSettings.putIfAbsent(key, () => {});
      entry[index.toString()] = value;
      _saveComicSpecificSettings();
      return;
    }
    _writeGlobalSetting(index, value);
  }

  /// 设置阅读设置，如果 comicId 不为 null 且启用了漫画特定设置，则保存到漫画特定设置，否则保存到全局设置
  void setReaderSetting(
      String? comicId, String? sourceKey, int settingIndex, String value) {
    if (comicId != null &&
        sourceKey != null &&
        isComicSpecificSettingsEnabled(comicId, sourceKey)) {
      setEffectiveReaderSetting(
        comicId: comicId,
        sourceKey: sourceKey,
        index: settingIndex,
        value: value,
      );
    } else {
      _writeGlobalSetting(settingIndex, value);
    }
  }

  Future<void> _saveComicSpecificSettings() async {
    var file = File("${App.dataPath}/comic_specific_settings.json");
    await file.writeAsString(jsonEncode(_comicSpecificSettings));
  }

  Future<void> readComicSpecificSettings() async {
    try {
      var file = File("${App.dataPath}/comic_specific_settings.json");
      if (file.existsSync()) {
        var json = jsonDecode(await file.readAsString());
        if (json is Map) {
          _comicSpecificSettings = Map<String, Map<String, dynamic>>.from(
            json.map((k, v) => MapEntry(k, Map<String, dynamic>.from(v))),
          );
        }
      }
    } catch (e) {
      LogManager.addLog(LogLevel.error, "Appdata.readComicSpecificSettings",
          "Failed to read comic specific settings: $e");
    }
  }
}

var appdata = Appdata();
var notifications = Notifications();

/// clear all data
Future<void> clearAppdata() async {
  var s = await SharedPreferences.getInstance();
  await s.clear();
  for (var name in [
    'settings',
    'image_translation_settings.json',
    'image_translation_implicit_data.json',
  ]) {
    var file = File('${App.dataPath}/$name');
    if (await file.exists()) {
      await file.delete();
    }
  }
  appdata.history.clearHistory();
  appdata = Appdata();
  await appdata.readData();
  await eraseCache();
  await JmNetwork().cookieJar.deleteAll();
  await LocalFavoritesManager().clearAll();
}

class _Settings {
  /// 按旧索引默认补齐值读取设置；复用 Appdata 的统一补齐逻辑。
  String _read(int index, {String fill = "0"}) =>
      appdata._readGlobalSetting(index, fill: fill);

  /// 按旧索引默认补齐值写入设置；复用 Appdata 的统一补齐逻辑。
  void _write(int index, String value, {String fill = "0"}) =>
      appdata._writeGlobalSetting(index, value, fill: fill);

  /// 复用既有具名访问器携带的索引与补齐值，保持旧设置列表格式。
  String _readAccessor(GlobalSettingAccessor accessor) =>
      _read(accessor.index, fill: accessor.fill);

  void _writeAccessor(GlobalSettingAccessor accessor, String value) =>
      _write(accessor.index, value, fill: accessor.fill);

  bool _readAccessorBool(GlobalSettingAccessor accessor) =>
      _readAccessor(accessor) == "1";

  void _writeAccessorBool(GlobalSettingAccessor accessor, bool value) =>
      _writeAccessor(accessor, value ? "1" : "0");

  /// Theme color, index of [colors] (lib/foundation/def.dart)
  int get theme => int.parse(_readAccessor(GlobalSettingAccessors.theme));

  set theme(int value) =>
      _writeAccessor(GlobalSettingAccessors.theme, value.toString());

  /// Dark Mode, 0/1/2 (system/disabled/enable)
  int get darkMode => int.parse(_readAccessor(GlobalSettingAccessors.darkMode));

  set darkMode(int value) =>
      _writeAccessor(GlobalSettingAccessors.darkMode, value.toString());

  /// 0/1 (detailed/brief)
  int get comicTileDisplayType =>
      int.parse(appdata.settings[44].split(',').first);

  set comicTileDisplayType(int v) {
    var values = appdata.settings[44].split(',');
    if (values.length != 2) {
      values = ['0', '1.0'];
    }
    values[0] = v.toString();
    appdata.settings[44] = values.join(',');
  }

  /// 0/1 (Continuous mode/Paging mode)
  int get comicsListDisplayType => int.tryParse(_read(25)) ?? 0;

  set comicsListDisplayType(int value) => _write(25, value.toString());

  /// build-in comic sources
  bool isComicSourceEnabled(String key) {
    var index = builtInSources.indexOf(key);
    if (index == -1) {
      throw "Not Found";
    }
    // Built-in sources remain disabled regardless of saved settings.
    return false;
  }

  void setComicSourceEnabled(String key, bool enabled) {
    var index = builtInSources.indexOf(key);
    if (index == -1) {
      throw "Not Found";
    }
    appdata.settings[82] = '000000';
    appdata.updateSettings(false);
  }

  List<String> get jmApiDomains => appdata.settings[85].split(',');

  set jmApiDomains(List<String> domains) {
    appdata.settings[85] = domains.join(',');
  }

  String get jmImgUrlIndex =>
      int.parse(appdata.settings[37]) < 4 ? appdata.settings[37] : "0";

  List<String> get explorePages => appdata.settings[77].split(',');

  set explorePages(List<String> pages) {
    appdata.settings[77] = pages.join(',');
  }

  List<String> get categoryPages => appdata.settings[67].split(',');

  set categoryPages(List<String> pages) {
    appdata.settings[67] = pages.join(',');
  }

  String get initialSearchTarget => appdata.settings[63];

  set initialSearchTarget(String value) {
    appdata.settings[63] = value;
  }

  bool get reduceBrightnessInDarkMode => appdata.settings[18] == "1";

  set reduceBrightnessInDarkMode(bool value) {
    appdata.settings[18] = value ? "1" : "0";
  }

  bool get showPageInfoInReader => appdata.settings[57] == "1";

  set showPageInfoInReader(bool value) {
    appdata.settings[57] = value ? "1" : "0";
  }

  bool get showButtonsInReader => appdata.settings[4] == "1";

  set showButtonsInReader(bool value) {
    appdata.settings[4] = value ? "1" : "0";
  }

  bool get flipPageWithClick => appdata.settings[0] == "1";

  set flipPageWithClick(bool value) {
    appdata.settings[0] = value ? "1" : "0";
  }

  bool get useDarkBackground => appdata.settings[81] == "1";

  set useDarkBackground(bool value) {
    appdata.settings[81] = value ? "1" : "0";
  }

  bool get fullyHideBlockedWorks => appdata.settings[83] == "1";

  set fullyHideBlockedWorks(bool value) {
    appdata.settings[83] = value ? "1" : "0";
  }

  /// cache size limit in MB
  int get cacheLimit => int.tryParse(appdata.settings[35]) ?? 500;

  set cacheLimit(int value) {
    appdata.settings[35] = value.toString();
  }

  List<String> get networkFavorites => appdata.settings[68].split(',');

  set networkFavorites(List<String> pages) {
    appdata.settings[68] = pages.join(',');
  }

  bool get hideReadInList =>
      appdata.settings.length > 93 && appdata.settings[93] == "1";

  set hideReadInList(bool value) => _write(93, value ? "1" : "0");

  int get hideReadThresholdInList {
    if (appdata.settings.length <= 94) return 100;
    final value = int.tryParse(appdata.settings[94]) ?? 100;
    return value.clamp(0, 100);
  }

  set hideReadThresholdInList(int value) =>
      _write(94, value.clamp(0, 100).toString());

  int get homePageHistoryDisplayType => int.tryParse(_read(96)) ?? 0;

  set homePageHistoryDisplayType(int value) =>
      _write(96, value == 1 ? "1" : "0");

  bool get enableClockAndBatteryInfoInReader => _read(98) == "1";

  set enableClockAndBatteryInfoInReader(bool value) =>
      _write(98, value ? "1" : "0");

  bool get showChapterCommentsAtEnd => _read(99) == "1";

  set showChapterCommentsAtEnd(bool value) =>
      _write(99, value ? "1" : "0");

  String get followUpdatesFolder => _read(101, fill: "");

  set followUpdatesFolder(String value) => _write(101, value, fill: "");

  bool get saveChapterCommentsOnDownload => _read(102) == "1";

  set saveChapterCommentsOnDownload(bool value) =>
      _write(102, value ? "1" : "0");

  bool get saveComicCommentsOnDownload => _read(104) == "1";

  set saveComicCommentsOnDownload(bool value) =>
      _write(104, value ? "1" : "0");

  /// 高刷新率策略，如 auto / 60 / 90 / 120
  String get refreshRateMode => _read(38);

  set refreshRateMode(String v) => _write(38, v);

  /// 液态玻璃底部导航栏
  bool get liquidGlassEnabled =>
      _readAccessorBool(GlobalSettingAccessors.liquidGlassNav);

  set liquidGlassEnabled(bool v) =>
      _writeAccessorBool(GlobalSettingAccessors.liquidGlassNav, v);

  /// Fluent UI
  bool get fluentUiEnabled =>
      _readAccessorBool(GlobalSettingAccessors.fluentUi);

  set fluentUiEnabled(bool v) =>
      _writeAccessorBool(GlobalSettingAccessors.fluentUi, v);

  /// 漫画块显示模式，格式为 "显示类型,缩放比例"
  String get comicDisplayMode => _read(44, fill: "0,1.0");

  set comicDisplayMode(String v) => _write(44, v, fill: "0,1.0");

  /// 漫画块显示收藏状态
  bool get showTileFavoriteBadge => _read(72) == "1";

  set showTileFavoriteBadge(bool v) => _write(72, v ? "1" : "0");

  /// 漫画块显示阅读位置
  bool get showTileHistoryBadge => _read(73) == "1";

  set showTileHistoryBadge(bool v) => _write(73, v ? "1" : "0");

  /// 已下载页面排序模式，如 "00"
  String get downloadSort =>
      Appdata.normalizeDownloadSort(_read(26, fill: "00"));

  set downloadSort(String v) =>
      _write(26, Appdata.normalizeDownloadSort(v), fill: "00");

  /// 下载目录，为空表示使用 App 数据目录
  String get downloadPath =>
      _readAccessor(GlobalSettingAccessors.downloadPath);

  set downloadPath(String v) =>
      _writeAccessor(GlobalSettingAccessors.downloadPath, v);

  /// 代理设置，"0" 表示使用系统代理
  String get proxy => _readAccessor(GlobalSettingAccessors.proxy);

  set proxy(String v) => _writeAccessor(GlobalSettingAccessors.proxy, v);

  /// 界面语言代码："", "cn", "tw", "en"
  String get languageCode =>
      GlobalSettingAccessors.language.read(appdata.settings);

  set languageCode(String v) =>
      GlobalSettingAccessors.language.write(appdata.settings, v);

  /// WebDAV 配置，保持旧版 `url;username;password;path` 字符串格式。
  String get webDavConfig =>
      GlobalSettingAccessors.webDavConfig.read(appdata.settings);

  set webDavConfig(String v) =>
      GlobalSettingAccessors.webDavConfig.write(appdata.settings, v);

  String get webDavVersion =>
      GlobalSettingAccessors.webDavVersion.read(appdata.settings);

  set webDavVersion(String v) =>
      GlobalSettingAccessors.webDavVersion.write(appdata.settings, v);

  String get disableSyncFields =>
      GlobalSettingAccessors.disableSyncFields.read(appdata.settings);

  set disableSyncFields(String v) =>
      GlobalSettingAccessors.disableSyncFields.write(appdata.settings, v);

  /// 自动添加语言筛选
  String get autoLanguageFilter => _read(69);

  set autoLanguageFilter(String v) => _write(69, v);

  /// 需要生物识别
  bool get biometricAuthEnabled =>
      _readAccessorBool(GlobalSettingAccessors.authRequired);

  set biometricAuthEnabled(bool v) =>
      _writeAccessorBool(GlobalSettingAccessors.authRequired, v);

  /// 自动识别剪贴板 JM 车牌号，未初始化或越界时默认开启
  bool get autoDetectClipboardJm {
    if (appdata.settings.length <= 116) return true;
    return appdata.settings[116] != "0";
  }

  set autoDetectClipboardJm(bool v) => _write(116, v ? "1" : "0");
}

class ChapterCommentsStorage {
  static String get _basePath => "${App.dataPath}/chapter_comments";

  static String _sanitize(String s) =>
      s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// 保存评论，包含漫画名和章节名，只在内容变化时保存
  static Future<bool> saveComments({
    required String sourceKey,
    required String comicId,
    required String epId,
    required List<Map<String, dynamic>> comments,
    String? comicName,
    String? chapterTitle,
  }) async {
    var dir =
        Directory("$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}");
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    var file = File("${dir.path}/${_sanitize(epId)}.json");

    // 检查现有文件内容
    if (await file.exists()) {
      try {
        var existingContent = await file.readAsString();
        var existingData = jsonDecode(existingContent) as Map<String, dynamic>;
        var existingComments = existingData['comments'] as List<dynamic>?;

        // 比较评论内容是否相同
        if (_commentsEqual(existingComments, comments)) {
          return false; // 内容相同，不需要保存
        }
      } catch (e) {
        // 读取失败时继续保存
      }
    }

    // 保留原有的锁定状态（如果存在）
    bool isLocked = false;
    if (await file.exists()) {
      try {
        var existingContent = await file.readAsString();
        var existingData = jsonDecode(existingContent) as Map<String, dynamic>;
        isLocked = existingData['isLocked'] == true;
      } catch (e) {
        // 忽略错误
      }
    }

    var data = {
      'sourceKey': sourceKey,
      'comicId': comicId,
      'epId': epId,
      'comicName': comicName,
      'chapterTitle': chapterTitle,
      'savedAt': DateTime.now().toIso8601String(),
      'isLocked': isLocked,
      'comments': comments,
    };

    await file.writeAsString(jsonEncode(data));
    return true; // 保存成功
  }

  /// 比较两个评论列表是否相等
  static bool _commentsEqual(List<dynamic>? a, List<Map<String, dynamic>> b) {
    if (a == null) return false;
    if (a.length != b.length) return false;

    for (var i = 0; i < a.length; i++) {
      var commentA = a[i] as Map<String, dynamic>;
      var commentB = b[i];

      // 比较关键字段
      if (commentA['id'] != commentB['id']) return false;
      if (commentA['content'] != commentB['content']) return false;
      if (commentA['userName'] != commentB['userName']) return false;
      if (commentA['time'] != commentB['time']) return false;
    }

    return true;
  }

  /// 加载评论，返回包含元数据的完整结构
  static Future<Map<String, dynamic>?> loadCommentsWithMeta(
      String sourceKey, String comicId, String epId) async {
    var file = File(
        "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/${_sanitize(epId)}.json");
    if (!await file.exists()) return null;
    try {
      var data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return data;
    } catch (e) {
      return null;
    }
  }

  /// 加载评论列表（仅用于兼容）
  static Future<List<Map<String, dynamic>>?> loadComments(
      String sourceKey, String comicId, String epId) async {
    var meta = await loadCommentsWithMeta(sourceKey, comicId, epId);
    if (meta == null) return null;
    var comments = meta['comments'];
    if (comments is List) {
      return comments.map((c) => Map<String, dynamic>.from(c as Map)).toList();
    }
    return null;
  }

  /// 获取所有保存的评论文件信息
  static Future<List<Map<String, dynamic>>> getAllSavedComments() async {
    var result = <Map<String, dynamic>>[];
    var baseDir = Directory(_basePath);
    if (!await baseDir.exists()) return result;

    await for (var entity in baseDir.list()) {
      if (entity is Directory) {
        await for (var file in entity.list()) {
          if (file is File && file.path.endsWith('.json')) {
            try {
              var content = await file.readAsString();
              var data = jsonDecode(content) as Map<String, dynamic>;

              // 计算文件大小
              var stat = await file.stat();
              data['fileSize'] = stat.size;
              data['filePath'] = file.path;

              result.add(data);
            } catch (e) {
              // 忽略无法解析的文件
            }
          }
        }
      }
    }

    // 按保存时间排序，最新的在前
    result.sort((a, b) {
      var aTime = a['savedAt'] ?? '';
      var bTime = b['savedAt'] ?? '';
      return bTime.toString().compareTo(aTime.toString());
    });

    return result;
  }

  /// 删除指定的评论文件
  static Future<bool> deleteComments(
      String sourceKey, String comicId, String epId) async {
    try {
      var file = File(
          "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/${_sanitize(epId)}.json");
      if (await file.exists()) {
        await file.delete();
        // 如果文件夹为空，删除文件夹
        var dir = Directory(
            "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}");
        var isEmpty = true;
        await for (var _ in dir.list()) {
          isEmpty = false;
          break;
        }
        if (isEmpty) {
          await dir.delete();
        }
        return true;
      }
      return false;
    } catch (e) {
      return false;
    }
  }

  /// 删除整个漫画的所有评论
  static Future<bool> deleteComicComments(
      String sourceKey, String comicId) async {
    try {
      var dir =
          Directory("$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}");
      if (await dir.exists()) {
        await dir.delete(recursive: true);
        return true;
      }
      return false;
    } catch (e) {
      return false;
    }
  }

  /// 切换章节的锁定状态
  static Future<bool> toggleLock(
      String sourceKey, String comicId, String epId) async {
    try {
      var file = File(
          "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/${_sanitize(epId)}.json");
      if (!await file.exists()) return false;

      var content = await file.readAsString();
      var data = jsonDecode(content) as Map<String, dynamic>;
      var currentLock = data['isLocked'] == true;
      data['isLocked'] = !currentLock;
      data['savedAt'] = DateTime.now().toIso8601String();

      await file.writeAsString(jsonEncode(data));
      return !currentLock; // 返回新的锁定状态
    } catch (e) {
      return false;
    }
  }

  /// 获取章节的锁定状态
  static Future<bool> isLocked(
      String sourceKey, String comicId, String epId) async {
    try {
      var file = File(
          "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/${_sanitize(epId)}.json");
      if (!await file.exists()) return false;

      var content = await file.readAsString();
      var data = jsonDecode(content) as Map<String, dynamic>;
      return data['isLocked'] == true;
    } catch (e) {
      return false;
    }
  }

  /// 更新单条评论
  static Future<bool> updateComment(
      String sourceKey,
      String comicId,
      String epId,
      String commentId,
      Map<String, dynamic> updatedComment) async {
    try {
      var file = File(
          "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/${_sanitize(epId)}.json");
      if (!await file.exists()) return false;

      var content = await file.readAsString();
      var data = jsonDecode(content) as Map<String, dynamic>;
      var comments = data['comments'] as List<dynamic>;

      var index = comments
          .indexWhere((c) => (c as Map<String, dynamic>)['id'] == commentId);
      if (index == -1) return false;

      comments[index] = updatedComment;
      data['savedAt'] = DateTime.now().toIso8601String();

      await file.writeAsString(jsonEncode(data));
      return true;
    } catch (e) {
      return false;
    }
  }

  /// 删除单条评论
  static Future<bool> deleteSingleComment(
      String sourceKey, String comicId, String epId, String commentId) async {
    try {
      var file = File(
          "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/${_sanitize(epId)}.json");
      if (!await file.exists()) return false;

      var content = await file.readAsString();
      var data = jsonDecode(content) as Map<String, dynamic>;
      var comments = data['comments'] as List<dynamic>;

      var index = comments
          .indexWhere((c) => (c as Map<String, dynamic>)['id'] == commentId);
      if (index == -1) return false;

      comments.removeAt(index);
      data['savedAt'] = DateTime.now().toIso8601String();

      await file.writeAsString(jsonEncode(data));
      return true;
    } catch (e) {
      return false;
    }
  }

  /// 获取统计信息
  static Future<Map<String, dynamic>> getStats() async {
    var totalComics = 0;
    var totalChapters = 0;
    var totalSize = 0;

    var baseDir = Directory(_basePath);
    if (!await baseDir.exists()) {
      return {
        'totalComics': 0,
        'totalChapters': 0,
        'totalSize': 0,
      };
    }

    await for (var entity in baseDir.list()) {
      if (entity is Directory) {
        totalComics++;
        await for (var file in entity.list()) {
          if (file is File) {
            totalChapters++;
            totalSize += await file.length();
          }
        }
      }
    }

    return {
      'totalComics': totalComics,
      'totalChapters': totalChapters,
      'totalSize': totalSize,
    };
  }
}

/// 漫画普通评论的本地存储, 只保存文字内容
class ComicCommentsStorage {
  static String get _basePath => "${App.dataPath}/comic_comments";

  static String _sanitize(String s) =>
      s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// 保存评论, 只保存文字内容, 仅在内容变化时写入
  static Future<bool> saveComments({
    required String sourceKey,
    required String comicId,
    required List<Map<String, dynamic>> comments,
    String? comicName,
  }) async {
    var dir =
        Directory("$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}");
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    var file = File("${dir.path}/comments.json");

    if (await file.exists()) {
      try {
        var existingContent = await file.readAsString();
        var existingData = jsonDecode(existingContent) as Map<String, dynamic>;
        var existingComments = existingData['comments'] as List<dynamic>?;
        if (_commentsEqual(existingComments, comments)) {
          return false;
        }
      } catch (e) {
        // 读取失败时继续保存
      }
    }

    var data = {
      'sourceKey': sourceKey,
      'comicId': comicId,
      'comicName': comicName,
      'savedAt': DateTime.now().toIso8601String(),
      'comments': comments,
    };

    await file.writeAsString(jsonEncode(data));
    return true;
  }

  static bool _commentsEqual(List<dynamic>? a, List<Map<String, dynamic>> b) {
    if (a == null) return false;
    if (a.length != b.length) return false;
    //  同样的内容判为相同, 避免多余写入
    String keyOf(Map m) =>
        "${m['userName'] ?? ''}\u0000${m['content'] ?? ''}\u0000${m['time'] ?? ''}";
    var counts = <String, int>{};
    for (var c in b) {
      counts[keyOf(c)] = (counts[keyOf(c)] ?? 0) + 1;
    }
    for (var c in a) {
      var k = keyOf(c as Map);
      var n = counts[k];
      if (n == null) return false;
      if (n == 1) {
        counts.remove(k);
      } else {
        counts[k] = n - 1;
      }
    }
    return counts.isEmpty;
  }

  /// 加载评论, 返回结构
  static Future<Map<String, dynamic>?> loadCommentsWithMeta(
      String sourceKey, String comicId) async {
    var file = File(
        "$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}/comments.json");
    if (!await file.exists()) return null;
    try {
      var data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return data;
    } catch (e) {
      return null;
    }
  }

  /// 加载评论列表
  static Future<List<Map<String, dynamic>>?> loadComments(
      String sourceKey, String comicId) async {
    var meta = await loadCommentsWithMeta(sourceKey, comicId);
    if (meta == null) return null;
    var comments = meta['comments'];
    if (comments is List) {
      return comments.map((c) => Map<String, dynamic>.from(c as Map)).toList();
    }
    return null;
  }

  /// 获取所有保存的漫画评论文件信息
  static Future<List<Map<String, dynamic>>> getAllSavedComments() async {
    var result = <Map<String, dynamic>>[];
    var baseDir = Directory(_basePath);
    if (!await baseDir.exists()) return result;

    await for (var entity in baseDir.list()) {
      if (entity is Directory) {
        await for (var file in entity.list()) {
          if (file is File && file.path.endsWith('.json')) {
            try {
              var content = await file.readAsString();
              var data = jsonDecode(content) as Map<String, dynamic>;
              var stat = await file.stat();
              data['fileSize'] = stat.size;
              data['filePath'] = file.path;
              result.add(data);
            } catch (e) {
              // 忽略无法解析的文件
            }
          }
        }
      }
    }

    result.sort((a, b) {
      var aTime = a['savedAt'] ?? '';
      var bTime = b['savedAt'] ?? '';
      return bTime.toString().compareTo(aTime.toString());
    });

    return result;
  }

  /// 删除指定漫画的所有评论
  static Future<bool> deleteComicComments(
      String sourceKey, String comicId) async {
    try {
      var dir =
          Directory("$_basePath/${_sanitize(sourceKey)}_${_sanitize(comicId)}");
      if (await dir.exists()) {
        await dir.delete(recursive: true);
        return true;
      }
      return false;
    } catch (e) {
      return false;
    }
  }

  /// 获取统计信息
  static Future<Map<String, dynamic>> getStats() async {
    var totalComics = 0;
    var totalComments = 0;
    var totalSize = 0;

    var baseDir = Directory(_basePath);
    if (!await baseDir.exists()) {
      return {
        'totalComics': 0,
        'totalComments': 0,
        'totalSize': 0,
      };
    }

    await for (var entity in baseDir.list()) {
      if (entity is Directory) {
        totalComics++;
        await for (var file in entity.list()) {
          if (file is File) {
            totalSize += await file.length();
            try {
              var data =
                  jsonDecode(await file.readAsString()) as Map<String, dynamic>;
              var comments = data['comments'];
              if (comments is List) {
                totalComments += comments.length;
              }
            } catch (e) {
              // 忽略
            }
          }
        }
      }
    }

    return {
      'totalComics': totalComics,
      'totalComments': totalComments,
      'totalSize': totalSize,
    };
  }
}
