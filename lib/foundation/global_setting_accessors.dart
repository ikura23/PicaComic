/// 常用全局设置的具名入口。
///
/// 仅封装旧版 `appdata.settings` 的字符串列表访问，索引、默认值和补齐值
/// 保持不变，以兼容已有设置文件与备份。
class GlobalSettingAccessor {
  const GlobalSettingAccessor(
    this.index, {
    required this.fallback,
    this.fill = '0',
  });

  final int index;
  final String fallback;
  final String fill;

  String read(List<String> settings) =>
      index < settings.length ? settings[index] : fallback;

  void write(List<String> settings, String value) {
    while (settings.length <= index) {
      settings.add(fill);
    }
    settings[index] = value;
  }
}

/// 非漫画源全局设置的具名访问器表。
class GlobalSettingAccessors {
  static const proxy =
      GlobalSettingAccessor(8, fallback: '0', fill: '0');
  static const authRequired =
      GlobalSettingAccessor(13, fallback: '0', fill: '0');
  static const downloadPath =
      GlobalSettingAccessor(22, fallback: '', fill: '');
  static const theme = GlobalSettingAccessor(27, fallback: '0', fill: '0');
  static const darkMode =
      GlobalSettingAccessor(32, fallback: '0', fill: '0');
  static const webDavConfig =
      GlobalSettingAccessor(45, fallback: '', fill: '');
  static const webDavVersion =
      GlobalSettingAccessor(46, fallback: '0', fill: '0');
  static const language =
      GlobalSettingAccessor(50, fallback: '', fill: '');
  static const fluentUi =
      GlobalSettingAccessor(91, fallback: '0', fill: '0');
  static const disableSyncFields =
      GlobalSettingAccessor(100, fallback: '', fill: '');
  static const liquidGlassNav =
      GlobalSettingAccessor(103, fallback: '0', fill: '0');
  /// 自定义全局字体家族名（独立槽位 117，与 95 阅读器状态栏解耦）。
  static const fontFamily =
      GlobalSettingAccessor(117, fallback: '', fill: '');

  /// 所有具名全局设置访问器，用于单测核查下标互不冲突。
  static const List<GlobalSettingAccessor> all = [
    proxy,
    authRequired,
    downloadPath,
    theme,
    darkMode,
    webDavConfig,
    webDavVersion,
    language,
    fluentUi,
    disableSyncFields,
    liquidGlassNav,
    fontFamily,
  ];
}
