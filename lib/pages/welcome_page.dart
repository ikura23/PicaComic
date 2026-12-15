import 'dart:convert';
import 'dart:io';
//import 'package:file_picker_ohos/file_picker_ohos.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/migration_dialog.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/pages/main_page.dart';
import 'package:pica_comic/utils/native_migration_bridge.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/translations.dart';
import '../utils/font_manager.dart';
import '../utils/android_first_use_manager.dart';
import 'settings/settings_page.dart';

import '../main.dart';
import 'accounts_page.dart';

class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key});

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  var controller = PageController();

  int page = 0;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.colorScheme.surfaceContainerLow,
      child: SafeArea(
          child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900, maxHeight: 500),
          child: Material(
            color: context.brightness == Brightness.light
                ? Colors.white
                : Colors.black,
            elevation: 1,
            borderRadius: BorderRadius.circular(16),
            child: SizedBox.expand(
              child: PageView(
                controller: controller,
                onPageChanged: (i) {
                  page = i;
                },
                physics: const NeverScrollableScrollPhysics(),
                children: const [
                  _AppIcon(),
                  _ImportBackup(),
                  _AppInfo(),
                  _AppAppearance(),
                  _ComicsDisplaySettings(),
                  _ReadingSettings(),
                  _ComicSource(),
                  _More(),
                ],
              ),
            ),
          ),
        ).toCenter(),
      )),
    );
  }

  void next() {
    controller.animateToPage((controller.page! + 1).round(),
        duration: const Duration(milliseconds: 200), curve: Curves.ease);
  }

  void jumpToPage(int targetPage) {
    controller.animateToPage(targetPage,
        duration: const Duration(milliseconds: 220), curve: Curves.ease);
  }

  void back() {
    controller.animateToPage((controller.page! - 1).round(),
        duration: const Duration(milliseconds: 200), curve: Curves.ease);
  }
}

mixin class _WelcomePageComponents {
  Widget buildTitle(String title) {
    return Text(title, style: ts.s28).paddingVertical(16);
  }

  Widget buildBottom(BuildContext context, int page, [bool canNext = true]) {
    var state = context.findAncestorStateOfType<_WelcomePageState>()!;
    return Row(
      children: [
        if (page != 0)
          Button.text(
              padding: const EdgeInsets.fromLTRB(12, 6, 24, 6),
              onPressed: state.back,
              child: Row(
                children: [
                  const Icon(Icons.arrow_left),
                  const SizedBox(
                    width: 4,
                  ),
                  Text("返回".tl)
                ],
              )),
        const Spacer(),
        if (page != 7)
          Button.filled(
              padding: const EdgeInsets.fromLTRB(24, 6, 12, 6),
              onPressed: state.next,
              disabled: !canNext,
              child: Row(
                children: [
                  Text("继续".tl),
                  const SizedBox(
                    width: 4,
                  ),
                  const Icon(Icons.arrow_right),
                ],
              ))
        else
          Button.filled(
              padding: const EdgeInsets.fromLTRB(24, 6, 12, 6),
              onPressed: () async {

                bool reloadSuccess = true;
                try {
                  await ComicSource.reload();
                } catch (e, s) {
                  reloadSuccess = false;
                  LogManager.addLog(LogLevel.error, "WelcomePage",
                      "Failed to reload comic sources: $e\n$s");
                }
                if (!context.mounted) return;
                appdata.firstUse[3] = "1";
                appdata.writeFirstUse();
                App.off(context, () => const MainPage());
                if (!reloadSuccess) {
                  context.showMessage(
                      message: "刷新漫画源失败，部分功能可能异常，请查看日志。");

                }
              },
              disabled: !canNext,
              child: Row(
                children: [
                  Text("完成".tl),
                  const SizedBox(
                    width: 4,
                  ),
                  const Icon(Icons.check),
                ],
              ))
      ],
    ).paddingVertical(12);
  }

  Widget buildView({required List<Widget> children}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ).paddingHorizontal(24);
  }
}

class _AppIcon extends StatefulWidget {
  const _AppIcon();

  @override
  State<_AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<_AppIcon> with _WelcomePageComponents {
  List<InstalledOldApp> _installedOldApps = const [];

  @override
  void initState() {
    super.initState();
    _detectOldApps();
  }

  Future<void> _detectOldApps() async {
    final apps = await NativeMigrationBridge.detectInstalledOldApps();
    if (!mounted) return;
    setState(() => _installedOldApps = apps);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.findAncestorStateOfType<_WelcomePageState>()!;
    final hasOld = _installedOldApps.isNotEmpty;
    return buildView(
      children: [
        buildTitle("欢迎使用 Pica Comic".tl),
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 8),
                Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    image: const DecorationImage(
                      image: AssetImage("images/app_icon_no_bg.png"),
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  "你之前用过其他版本的 PicaComic 吗？".tl,
                  textAlign: TextAlign.center,
                  style: context.width > 500
                      ? ts.s20.withHeight(1.4)
                      : ts.s18.withHeight(1.4),
                ),
                const SizedBox(height: 8),
                Text(
                  "本版本使用独立包名，可与旧版并存安装；把收藏、历史、账号和漫画源搬过来确认无误后再卸载旧版即可。"
                      .tl,
                  textAlign: TextAlign.center,
                  style: ts.s12.withColor(context.colorScheme.outline),
                ),
                if (hasOld) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: context.colorScheme.primaryContainer
                          .withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          size: 18,
                          color: context.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            "已检测到本机旧版：${_installedOldApps.first.displayLabel}",
                            style: ts.s12
                                .withColor(context.colorScheme.onPrimaryContainer),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.center,
                  children: [
                    Button.filled(
                      onPressed: () => state.jumpToPage(1),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.drive_file_move_outlined),
                          const SizedBox(width: 8),
                          Text(
                            hasOld ? "用过旧版，一键搬家".tl : "我有旧版数据，去迁移".tl,
                          ),
                        ],
                      ),
                    ),
                    Button.outlined(
                      onPressed: () => state.jumpToPage(2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.rocket_launch_outlined),
                          const SizedBox(width: 8),
                          Text("我是新用户，直接开始".tl),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

class _ImportBackup extends StatefulWidget {
  const _ImportBackup();

  @override
  State<_ImportBackup> createState() => _ImportBackupState();
}

class _ImportBackupState extends State<_ImportBackup>
    with _WelcomePageComponents, WidgetsBindingObserver {
  bool _isImporting = false;
  bool _waitingReturnFromOldApp = false;
  DateTime? _launchedOldAppAt;
  List<InstalledOldApp> _installedOldApps = const [];
  File? _detectedRecentBackup;
  String? _statusHint;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initDetection();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _initDetection() async {
    final apps = await NativeMigrationBridge.detectInstalledOldApps();
    final recent = await scanRecentBackupFiles(
      maxAge: const Duration(days: 7),
    );
    if (!mounted) return;
    setState(() {
      _installedOldApps = apps;
      _detectedRecentBackup = recent.isNotEmpty ? recent.first : null;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _waitingReturnFromOldApp &&
        !_isImporting) {
      _waitingReturnFromOldApp = false;
      _scanAndPromptAfterReturn();
    }
  }

  Future<void> _scanAndPromptAfterReturn() async {
    // 稍微等待系统文件系统把 SAF 写出的 .picadata 刷盘完成
    await Future.delayed(const Duration(milliseconds: 600));
    if (!mounted || _isImporting) return;
    final after = _launchedOldAppAt?.subtract(const Duration(minutes: 2));
    final files = await scanRecentBackupFiles(
      modifiedAfter: after,
      maxAge: const Duration(hours: 24),
    );
    if (!mounted) return;
    if (files.isEmpty) {
      setState(() {
        _statusHint =
            '未自动扫到刚导出的文件（可能未授存储权限或保存在自定义目录），请点击下方「手动选择本地备份」或直接从文件管理器分享给本 App。';
      });
      return;
    }
    final latest = files.first;
    setState(() {
      _detectedRecentBackup = latest;
      _statusHint = '已自动检测到最新备份：${latest.uri.pathSegments.last}';
    });
    await _importLocalBackup(presetFilePath: latest.path);
  }

  Future<void> _launchOldAppForExport() async {
    if (_installedOldApps.isEmpty) return;
    final target = _installedOldApps.first;
    // 提前温柔尝试申请存储读取权限，方便切回后自动扫出 Download/ 下刚保存的备份；拒绝也能走手动/分享
    await NativeMigrationBridge.ensureStorageAccess();
    if (!mounted) return;
    final ok = await NativeMigrationBridge.launchOldApp(target.packageName);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _waitingReturnFromOldApp = true;
        _launchedOldAppAt = DateTime.now();
        _statusHint =
            '已打开旧版！请在旧版点「设置 → 导出用户数据（不含下载更快）→ 保存」，然后切回本 App 即可自动识别导入。';
      });
    } else {
      showToast(message: '未能自动打开旧版，请手动切换去旧版导出后再回来。'.tl);
    }
  }

  Future<void> _manualScanDownloads() async {
    await NativeMigrationBridge.ensureStorageAccess();
    final files = await scanRecentBackupFiles(
      maxAge: const Duration(days: 30),
    );
    if (!mounted) return;
    if (files.isEmpty) {
      setState(() {
        _detectedRecentBackup = null;
        _statusHint = '下载目录暂未扫到 .picadata 文件，请点击「手动选择本地备份」。';
      });
      return;
    }
    setState(() {
      _detectedRecentBackup = files.first;
      _statusHint = '已扫到最新备份：${files.first.uri.pathSegments.last}';
    });
    await _importLocalBackup(presetFilePath: files.first.path);
  }

  Future<void> _finishMigration() async {
    appdata.firstUse[3] = "1";
    await appdata.writeData();
    if (App.isAndroid) {
      AndroidFirstUseManager.instance.setFirstUse3("1");
    }
    try {
      await ComicSource.reload();
    } catch (e, s) {
      LogManager.addLog(
        LogLevel.error,
        "WelcomePage",
        "Failed to reload comic sources after migration: $e\n$s",
      );
    }
    MyApp.updater?.call();
    if (mounted) {
      App.off(context, () => const MainPage());
    }
  }

  Future<void> _importLocalBackup({String? presetFilePath}) async {
    if (_isImporting) return;
    setState(() => _isImporting = true);
    try {
      final result = await runGuidedBackupMigration(
        context,
        filePath: presetFilePath,
      );
      if (!mounted) return;
      if (result != null && result.success) {
        await _finishMigration();
        return;
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _importFromWebDav() async {
    if (_isImporting) return;
    setState(() => _isImporting = true);
    try {
      final result = await showWebDavMigrationDialog(context);
      if (!mounted) return;
      if (result != null && result.success) {
        await _finishMigration();
        return;
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasOld = _installedOldApps.isNotEmpty;
    return buildView(
      children: [
        buildTitle("傻瓜式一键搬家".tl),
        Expanded(
          child: _isImporting
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 16),
                      Text("正在无损迁移...".tl),
                    ],
                  ),
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hasOld) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: context.colorScheme.primaryContainer
                                .withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "推荐：从旧版一键导出并自动识别".tl,
                                style: ts.s14.withColor(
                                  context.colorScheme.onPrimaryContainer,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                "1. 点下方按钮打开旧版（${_installedOldApps.first.displayLabel}）\n"
                                "2. 在旧版点「设置 → 导出用户数据（不含下载更快）→ 保存」\n"
                                "3. 切回本 App，自动弹出体检确认卡一键搬完！"
                                    .tl,
                                style: ts.s12.withHeight(1.5),
                              ),
                              const SizedBox(height: 10),
                              Button.filled(
                                onPressed: _launchOldAppForExport,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.open_in_new),
                                    const SizedBox(width: 8),
                                    Text("① 一键打开旧版去导出".tl),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_detectedRecentBackup != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: context.colorScheme.secondaryContainer
                                .withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.auto_awesome, size: 20),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  "发现已有备份：${_detectedRecentBackup!.uri.pathSegments.last}",
                                  style: ts.s12,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Button.filled(
                                onPressed: () => _importLocalBackup(
                                  presetFilePath: _detectedRecentBackup!.path,
                                ),
                                child: Text("直接导入".tl),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_statusHint != null) ...[
                        Text(
                          _statusHint!,
                          style: ts.s12.withColor(context.colorScheme.primary),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          Button.filled(
                            onPressed: () => _importLocalBackup(),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.file_open),
                                const SizedBox(width: 6),
                                Text("手动选择本地备份".tl),
                              ],
                            ),
                          ),
                          Button.outlined(
                            onPressed: _importFromWebDav,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.cloud_download_outlined),
                                const SizedBox(width: 6),
                                Text("从 WebDAV 恢复".tl),
                              ],
                            ),
                          ),
                          Button.text(
                            onPressed: _manualScanDownloads,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.refresh),
                                const SizedBox(width: 4),
                                Text("扫描下载目录".tl),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        "提示：也可以在文件管理器/微信/QQ 中直接点击 .picadata 备份，选“用 Pica Comic 打开”或“分享给 Pica Comic”直接导入。"
                            .tl,
                        style: ts.s12.withColor(context.colorScheme.outline),
                      ),
                    ],
                  ),
                ),
        ),
        buildBottom(context, 1),
      ],
    );
  }
}

class _AppInfo extends StatefulWidget {
  const _AppInfo();

  @override
  State<_AppInfo> createState() => _AppInfoState();
}

class _AppInfoState extends State<_AppInfo> with _WelcomePageComponents {
  bool agree = false;

  @override
  Widget build(BuildContext context) {
    var style = context.width > 500
        ? ts.s16.withHeight(2)
        : ts.s14.withHeight(1.6);
    return buildView(
      children: [
        buildTitle("使用须知".tl),
        Text(
          buildInfo(),
          style: style,
        ),
        const SizedBox(
          height: 16,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text(
              "我已阅读并知晓".tl,
              style: ts.withColor(context.colorScheme.primary),
            ),
            Checkbox(
                value: agree,
                onChanged: (b) {
                  setState(() {
                    agree = b ?? false;
                  });
                })
          ],
        ),
        const Spacer(),
        buildBottom(context, 2, agree)
      ],
    );
  }

  String buildInfo() {
    var content = '';
    content += "感谢使用本软件, 请注意:".tl;
    content += '\n';
    content += "本App的开发目的仅为学习交流与个人兴趣, 显示的任何内容均来自网络, 与开发者无关".tl;
    content += '\n';
    content += "如果在使用中发现问题, 请先确认是否为自己的设备问题, 然后再进行反馈".tl;
    content += '\n';
    content += "开发者不对能否解决问题负责".tl;
    return content;
  }
}

class _AppAppearance extends StatefulWidget {
  const _AppAppearance();

  @override
  State<_AppAppearance> createState() => _AppAppearanceState();
}

class _AppAppearanceState extends State<_AppAppearance>
    with _WelcomePageComponents {
  @override
  Widget build(BuildContext context) {
    return buildView(
      children: [
        buildTitle("设置App外观".tl),
        SelectSettingWithAppdata(
          icon: const Icon(Icons.color_lens),
          title: "主题选择".tl,
          options: const [
            "dynamic",
            "red",
            "pink",
            "purple",
            "indigo",
            "blue",
            "cyan",
            "teal",
            "green",
            "lime",
            "yellow",
            "amber",
            "orange",
          ],
          settingsIndex: 27,
          onChanged: () {
            MyApp.updater?.call();
          },
        ),
        SelectSettingWithAppdata(
          icon: const Icon(Icons.dark_mode),
          title: "深色模式".tl,
          options: ["跟随系统".tl, "禁用".tl, "启用".tl],
          settingsIndex: 32,
          onChanged: () {
            MyApp.updater?.call();
          },
        ),
        if (appdata.settings[32] == "0" || appdata.settings[32] == "2")
          SelectSettingWithAppdata(
            icon: const Icon(Icons.remove_red_eye),
            title: "纯黑色模式".tl,
            options: ["禁用".tl, "启用".tl],
            settingsIndex: 84,
            onChanged: () {
              MyApp.updater?.call();
            },
          ),
        SelectSetting(
          leading: const Icon(Icons.crop_square),
          title: "漫画块显示模式".tl,
          values: ["详细".tl, "简略".tl],
          initialValue: appdata.appSettings.comicTileDisplayType,
          onChanged: (i) {
            appdata.appSettings.comicTileDisplayType = i;
            appdata.updateSettings();
            MyApp.updater?.call();
          },
        ),
        const Spacer(),
        buildBottom(context, 3)
      ],
    );
  }
}

class _ComicsDisplaySettings extends StatefulWidget {
  const _ComicsDisplaySettings();

  @override
  State<_ComicsDisplaySettings> createState() => _ComicsDisplaySettingsState();
}

class _ComicsDisplaySettingsState extends State<_ComicsDisplaySettings>
    with _WelcomePageComponents {
  @override
  Widget build(BuildContext context) {
    return buildView(
      children: [
        buildTitle("漫画列表显示方式".tl),
        RadioListTile<int>(
            title: Text("连续模式".tl),
            value: 0,
            groupValue: appdata.appSettings.comicsListDisplayType,
            onChanged: (s) {
              setState(() {
                appdata.appSettings.comicsListDisplayType = s!;
              });
              appdata.updateSettings();
            }),
        Text("滑动到底部时自动加载下一页并追加到页面末尾".tl).paddingHorizontal(16),
        const SizedBox(
          height: 16,
        ),
        RadioListTile<int>(
            title: Text("分页模式".tl),
            value: 1,
            groupValue: appdata.appSettings.comicsListDisplayType,
            onChanged: (s) {
              setState(() {
                appdata.appSettings.comicsListDisplayType = s!;
              });
              appdata.updateSettings();
            }),
        Text("需要手动切换页面".tl).paddingHorizontal(16),
        const Spacer(),
        buildBottom(context, 4)
      ],
    );
  }
}

class _ReadingSettings extends StatelessWidget with _WelcomePageComponents {
  const _ReadingSettings();

  @override
  Widget build(BuildContext context) {
    return buildView(
      children: [
        buildTitle("阅读设置".tl),
        const Expanded(
          child: SingleChildScrollView(
            child: ReadingSettings(false),
          ),
        ),
        buildBottom(context, 5)
      ],
    );
  }
}

class _ComicSource extends StatefulWidget {
  const _ComicSource();

  @override
  State<_ComicSource> createState() => _ComicSourceState();
}

class _ComicSourceState extends State<_ComicSource>
    with _WelcomePageComponents {
  String? _busyKey;

  Future<void> add(String key) async {
    if (_busyKey != null || ComicSource.find(key) != null) return;
    setState(() => _busyKey = key);
    final loading = showLoadingDialog(
      context,
      barrierDismissible: false,
      allowCancel: false,
    );
    try {
      final repository = kComicSourceRepositoryUrl;
      final response = await logDio().get<String>(
        '${repository}index.json',
        options: Options(responseType: ResponseType.plain),
      );
      final entries = jsonDecode(response.data!) as List;
      final entry = entries.firstWhereOrNull((item) => item['key'] == key);
      if (entry == null) {
        throw '未找到漫画源: $key';
      }
      String url;
      final configuredUrl = entry['url']?.toString();
      if (configuredUrl != null && configuredUrl.isURL) {
        url = resolveComicSourceUrl(configuredUrl);
      } else {
        final fileName = entry['fileName']?.toString();
        if (fileName == null || fileName.isEmpty) {
          throw '漫画源缺少下载地址: $key';
        }
        url = Uri.parse(repository).resolve(fileName).toString();
      }
      final script = await logDio().get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      if (!mounted || ComicSource.find(key) != null) return;
      final source = await ComicSourceParser().createAndParse(
        script.data!,
        Uri.parse(url).pathSegments.last,
      );
      // createAndParse() 内部调用 parse() 已按 key 注册完毕，此处重复追加会导致同 key 重复
      appdata.appSettings.explorePages = {
        ...appdata.appSettings.explorePages,
        ...source.explorePages.map((page) => page.title),
      }.toList();
      if (source.categoryData != null) {
        appdata.appSettings.categoryPages = {
          ...appdata.appSettings.categoryPages,
          source.categoryData!.key,
        }.toList();
      }
      if (source.favoriteData != null) {
        appdata.appSettings.networkFavorites = {
          ...appdata.appSettings.networkFavorites,
          source.favoriteData!.key,
        }.toList();
      }
      await appdata.updateSettings();
    } catch (e) {
      showToast(message: e.toString());
    } finally {
      loading.close();
      if (mounted) setState(() => _busyKey = null);
    }
  }

  void delete(ComicSource source) {
    if (_busyKey != null) return;
    showConfirmDialog(
      context: context,
      title: '删除'.tl,
      content: "要删除漫画源 '${source.name}' 吗?".tl,
      btnColor: context.colorScheme.error,
      onConfirm: () async {
        if (!mounted || _busyKey != null) return;
        setState(() => _busyKey = source.key);
        try {
          final file = File(source.filePath);
          if (await file.exists()) {
            await file.delete();
          }
          ComicSource.sources.remove(source);
          final exploreTitles = ComicSource.sources
              .expand((item) => item.explorePages)
              .map((page) => page.title)
              .toSet();
          final categoryKeys =
              ComicSource.sources.map((item) => item.categoryData?.key).toSet();
          final favoriteKeys =
              ComicSource.sources.map((item) => item.favoriteData?.key).toSet();
          appdata.appSettings.explorePages = appdata.appSettings.explorePages
              .where(exploreTitles.contains)
              .toList();
          appdata.appSettings.categoryPages = appdata.appSettings.categoryPages
              .where(categoryKeys.contains)
              .toList();
          appdata.appSettings.networkFavorites = appdata.appSettings.networkFavorites
              .where(favoriteKeys.contains)
              .toList();
          await appdata.updateSettings();
        } catch (e) {
          showToast(message: e.toString());
        } finally {
          if (mounted) setState(() => _busyKey = null);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return buildView(
      children: [
        buildTitle("漫画源".tl),
        Expanded(
          child: ListView.builder(
            itemCount: builtInSources.length,
            itemBuilder: (context, index) {
              var key = builtInSources[index];
              final installed = ComicSource.sources.firstWhereOrNull(
                (source) => source.key == key && !source.isBuiltIn,
              );
              return ListTile(
                title: Text(
                    ComicSource.builtIn.firstWhere((e) => e.key == key).name),
                trailing: FilledButton(
                  style: installed == null
                      ? null
                      : FilledButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                        ),
                  onPressed: _busyKey != null
                      ? null
                      : () {
                          if (installed == null) {
                            add(key);
                          } else {
                            delete(installed);
                          }
                        },
                  child: Text(
                    _busyKey == key
                        ? (installed == null ? '添加中'.tl : '删除中'.tl)
                        : (installed == null ? '添加'.tl : '删除'.tl),
                  ),
                ).fixHeight(32),
              );
            },
          ),
        ),
        buildBottom(context, 6, _busyKey == null)
      ],
    );
  }
}

class _More extends StatelessWidget with _WelcomePageComponents {
  const _More();

  @override
  Widget build(BuildContext context) {
    return buildView(
      children: [
        buildTitle("更多".tl),
        ListTile(
          leading: const Icon(
            Icons.account_circle,
          ),
          title: Text("登录账号".tl),
          onTap: () => showPopUpWidget(context, const AccountsPage()),
          trailing: const Icon(Icons.arrow_right),
        ),


          ListTile(
            leading: const Icon(Icons.font_download),
            title: Text("字体".tl),
            trailing: Select(
              initialValue: (() {
                while (appdata.settings.length <= 95) {
                  appdata.settings.add("");
                }
                var font = appdata.settings[95];
                if (font.isEmpty) return 0;
                var index = FontManager().availableFonts.indexOf(font);
                return index == -1 ? 0 : index + 1;
              })(),
              values: ["Default"] + FontManager().availableFonts,
              onChange: (i) {
                while (appdata.settings.length <= 95) {
                  appdata.settings.add("");
                }
                if (i == 0) {
                  appdata.settings[95] = "";
                } else {
                  appdata.settings[95] = FontManager().availableFonts[i - 1];
                }
                appdata.updateSettings();
                MyApp.updater?.call();
              },
              width: 140,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.add_circle_outline),
            title: Text("导入字体".tl),
            onTap: () async {
              try {
                FilePickerResult? result = await FilePicker.platform.pickFiles(
                  type: FileType.custom,
                  allowedExtensions: const ['ttf', 'otf'],
                  withData: true,
                  allowMultiple: false,
                );
                // 如果第一次因路径问题失败，再尝试一次不带后缀过滤
                if (result == null) {
                  try {
                    result = await FilePicker.platform.pickFiles(
                      withData: true,
                      allowMultiple: false,
                    );
                  } on PlatformException {
                    // ignore and fall through
                  }
                }
                if (result == null || result.files.isEmpty) return;
                final file = result.files.single;
                final lowerName = file.name.toLowerCase();
                if (!(lowerName.endsWith('.ttf') || lowerName.endsWith('.otf'))) {
                  if (context.mounted) {
                    context.showMessage(message: "仅支持 .ttf / .otf 字体文件".tl);
                  }
                  return;
                }
                String tempPath = file.path ?? '';
                if ((tempPath.isEmpty || !File(tempPath).existsSync()) &&
                    file.bytes != null &&
                    file.bytes!.isNotEmpty) {
                  final tmp = File(
                      '${App.dataPath}/fonts/tmp_${DateTime.now().millisecondsSinceEpoch}_${file.name}');
                  tmp.createSync(recursive: true);
                  tmp.writeAsBytesSync(file.bytes!, flush: true);
                  tempPath = tmp.path;
                }
                final name = await FontManager().addFont(tempPath);
                if (name != null) {
                  MyApp.updater?.call();
                }
              } on PlatformException catch (e) {
                if (e.code == 'unknown_activity' || e.code == 'unknown_activity_error') {
                  return;
                }
                if (context.mounted) {
                  context.showMessage(message: "导入字体失败: ${e.code}".tl);
                }
              }
            },
          ),

        ListTile(
          leading: const Icon(
            Icons.settings,
          ),
          title: Text("更多设置".tl),
          onTap: SettingsPage.open,
          trailing: const Icon(Icons.arrow_right),
        ),
        const Spacer(),
        buildBottom(context, 7)
      ],
    );
  }
}
