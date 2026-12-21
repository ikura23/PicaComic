part of pica_settings;

class ReadingSettings extends StatefulWidget {
  const ReadingSettings(this.popUp, {super.key});

  final bool popUp;

  @override
  State<ReadingSettings> createState() => _ReadingSettingsState();
}

class _ReadingSettingsState extends State<ReadingSettings> {
  bool keepScreenOn = appdata.settings[14] == "1";
  bool lowBrightness = appdata.settings[18] == "1";
  bool pageChangeValue = appdata.settings[0] == "1";
  bool showThreeButton = appdata.settings[4] == "1";
  bool useVolumeKeyChangePage = appdata.settings[7] == "1";

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 分组一：阅读与翻页（阅读方向、点按、自动翻页与预加载）
        SettingsTitle("阅读与翻页".tl),
        SelectSetting(
          leading: const Icon(Icons.chrome_reader_mode),
          title: "阅读模式".tl,
          initialValue: int.parse(appdata.settings[9]) - 1,
          values: [
            "从左至右".tl,
            "从右至左".tl,
            "从上至下".tl,
            "从上至下(连续)".tl,
            "双页".tl,
            "双页(反向)".tl
          ],
          onChanged: (i) {
            appdata.settings[9] = (i + 1).toString();
            appdata.updateSettings();
          },
        ),
        SelectSetting(
          leading: const Icon(Icons.vertical_align_center_outlined),
          title: "画面对齐方式".tl,
          initialValue: appdata.settings.length > 113
              ? (int.tryParse(appdata.settings[113]) ?? 0)
              : 0,
          values: [
            "居中".tl,
            "靠上贴边".tl,
            "靠下贴边".tl,
          ],
          onChanged: (i) {
            while (appdata.settings.length <= 113) {
              appdata.settings.add("0");
            }
            appdata.settings[113] = i.toString();
            appdata.updateSettings();
          },
        ),
        SwitchSetting(
          title: "点按翻页".tl,
          settingsIndex: 0,
          icon: const Icon(Icons.touch_app_outlined),
        ),
        SwitchSetting(
          title: "点按翻页动效".tl,
          subTitle: "丝滑缓动翻页，关闭后瞬切".tl,
          settingsIndex: 115,
          icon: const Icon(Icons.animation_outlined),
        ),
        SwitchSetting(
          title: "左右点击均向下一页".tl,
          subTitle: "单手点左或点右都向下翻页".tl,
          settingsIndex: 114,
          icon: const Icon(Icons.touch_app),
        ),
        SwitchSetting(
          title: "反转点按翻页".tl,
          settingsIndex: 70,
          icon: const Icon(Icons.swap_horiz),
        ),
        if (App.isAndroid)
          SwitchSetting(
            title: "使用音量键翻页".tl,
            settingsIndex: 7,
            icon: const Icon(Icons.volume_mute),
          ),
        ListTile(
          leading: const Icon(Icons.timer_sharp),
          subtitle: SizedBox(
            height: 25,
            child: Stack(
              children: [
                Positioned(
                    top: 0,
                    bottom: 0,
                    left: -20,
                    right: 0,
                    child: Slider(
                      max: 20,
                      min: 0,
                      divisions: 20,
                      value: int.parse(appdata.settings[33]).toDouble(),
                      overlayColor: WidgetStateColor.resolveWith(
                          (states) => Colors.transparent),
                      onChanged: (v) {
                        if (v == 0) return;
                        appdata.settings[33] = v.toInt().toString();
                        appdata.updateSettings();
                        setState(() {});
                      },
                    ))
              ],
            ),
          ),
          trailing: SizedBox(
            width: 40,
            child: Text(
              "${appdata.settings[33]}s",
              style: const TextStyle(fontSize: 14),
            ),
          ),
          title: Text("自动翻页时间间隔".tl),
        ),
        SwitchSetting(
          title: "宽屏时显示控制按钮".tl,
          settingsIndex: 4,
          icon: const Icon(Icons.control_camera),
        ),
        SelectSetting(
          leading: const Icon(Icons.image_outlined),
          title: "图片预加载".tl,
          initialValue: ["0", "1", "2", "3", "4", "5", "10", "15"]
              .indexOf(appdata.settings[28]),
          values: const ["0", "1", "2", "3", "4", "5", "10", "15"],
          onChanged: (i) {
            appdata.settings[28] =
                ["0", "1", "2", "3", "4", "5", "10", "15"][i];
            appdata.updateSettings();
          },
        ),
        SwitchSetting(
          title: "双击缩放".tl,
          settingsIndex: 49,
          icon: const Icon(Icons.zoom_out_map),
        ),
        SwitchSetting(
          title: "显示页面信息".tl,
          settingsIndex: 57,
          icon: const Icon(Icons.insert_drive_file_outlined),
        ),

        // 分组二：画面与动图（屏幕、状态栏、深色背景与动图播放）
        SettingsTitle("画面与动图".tl),
        if (App.isAndroid)
          SwitchSetting(
            title: "保持屏幕常亮".tl,
            settingsIndex: 14,
            icon: const Icon(Icons.screenshot_outlined),
          ),
        SwitchSetting(
          title: "深色模式下降低图片亮度".tl,
          settingsIndex: 18,
          icon: const Icon(Icons.brightness_4),
        ),
        if (App.isAndroid)
          SelectSetting(
            leading: const Icon(Icons.screen_lock_rotation),
            title: "固定屏幕方向".tl,
            initialValue: int.parse(appdata.settings[76]),
            values: [
              "禁用".tl,
              "横屏".tl,
              "竖屏".tl,
            ],
            onChanged: (i) {
              appdata.settings[76] = i.toString();
              appdata.updateSettings();
            },
          ),
        if (App.isMobile)
          ListTile(
            leading: const Icon(Icons.signal_cellular_alt),
            title: Text("始终显示状态栏".tl),
            trailing: AdaptiveSwitch(
              value:
                  appdata.settings.length > 95 && appdata.settings[95] == "1",
              onChanged: (b) {
                setState(() {
                  while (appdata.settings.length <= 95) {
                    appdata.settings.add("0");
                  }
                  appdata.settings[95] = b ? "1" : "0";
                });
                appdata.updateSettings();
              },
            ),
          ),
        if (App.isMobile)
          SwitchSetting(
            title: "在阅读器中显示时间和电量信息".tl,
            settingsIndex: 98,
            icon: const Icon(Icons.battery_std),
          ),
        SwitchSetting(
          title: "使用深色背景".tl,
          settingsIndex: 81,
          icon: const Icon(Icons.dark_mode),
        ),
        ValueListenableBuilder<double>(
          valueListenable: AnimatedPlaybackSpeedController.instance.speedNotifier,
          builder: (context, speed, _) => SelectSetting(
            leading: const Icon(Icons.speed_rounded),
            title: '动图播放倍速',
            initialValue: kAnimatedSpeedOptions.indexOf(speed),
            values: kAnimatedSpeedOptions.map(formatAnimatedSpeedLabel).toList(),
            onChanged: (i) => AnimatedPlaybackSpeedController.instance
                .setSpeed(kAnimatedSpeedOptions[i]),
          ),
        ),
        SelectSetting(
          leading: const Icon(Icons.repeat),
          title: '动图循环方式（重新加载生效）',
          initialValue: AnimatedPlaybackSpeedController.instance.loopMode.index,
          values: const ['无限循环', '遵循文件', '仅播放一次'],
          onChanged: (i) => AnimatedPlaybackSpeedController.instance
              .setLoopMode(AnimatedLoopMode.values[i]),
        ),

        // 分组三：阅读评论（章节评论与普通评论的显示、保存与管理）
        SettingsTitle("阅读评论".tl),
        ListTile(
          leading: const Icon(Icons.comment),
          title: Text("显示章节评论".tl),
          trailing: AdaptiveSwitch(
            value: appdata.settings.length > 92
                ? appdata.settings[92] == "1"
                : true,
            onChanged: (b) {
              setState(() {
                while (appdata.settings.length <= 92) {
                  appdata.settings.add("1");
                }
                appdata.settings[92] = b ? "1" : "0";
                if (!b) {
                  while (appdata.settings.length <= 99) {
                    appdata.settings.add("0");
                  }
                  appdata.settings[99] = "0";
                }
              });
              appdata.updateSettings();
            },
          ),
        ),
        if (appdata.settings.length > 92 ? appdata.settings[92] == "1" : true)
          ListTile(
            leading: const Icon(Icons.comment_bank),
            title: Text("章节末尾显示评论".tl),
            trailing: AdaptiveSwitch(
              value: appdata.settings.length > 99
                  ? appdata.settings[99] == "1"
                  : false,
              onChanged: (b) {
                setState(() {
                  while (appdata.settings.length <= 99) {
                    appdata.settings.add("0");
                  }
                  appdata.settings[99] = b ? "1" : "0";
                });
                appdata.updateSettings();
              },
            ),
          ),
        ListTile(
          leading: const Icon(Icons.save),
          title: Text("下载时保存章节评论".tl),
          subtitle: Text("断网时也可查看已保存的章节评论".tl),
          trailing: AdaptiveSwitch(
            value: appdata.settings.length > 102
                ? appdata.settings[102] == "1"
                : false,
            onChanged: (b) {
              setState(() {
                while (appdata.settings.length <= 102) {
                  appdata.settings.add("0");
                }
                appdata.settings[102] = b ? "1" : "0";
              });
              appdata.updateSettings();
            },
          ),
        ),
        ListTile(
          leading: const Icon(Icons.folder),
          title: Text("管理已保存的章节评论".tl),
          subtitle: Text("查看或删除已保存的评论文件".tl),
          onTap: () {
            context.to(() => const ChapterCommentsManagerPage());
          },
        ),
        ListTile(
          leading: const Icon(Icons.comment_bank),
          title: Text("下载漫画时保存普通评论".tl),
          subtitle: Text("断网时也可查看已保存的漫画评论, 联网时会自动更新".tl),
          trailing: AdaptiveSwitch(
            value: appdata.settings.length > 104
                ? appdata.settings[104] == "1"
                : false,
            onChanged: (b) {
              setState(() {
                while (appdata.settings.length <= 104) {
                  appdata.settings.add("0");
                }
                appdata.settings[104] = b ? "1" : "0";
              });
              appdata.updateSettings();
            },
          ),
        ),
        ListTile(
          leading: const Icon(Icons.comment_bank),
          title: Text("管理已保存的普通评论".tl),
          subtitle: Text("查看或删除已下载漫画的评论".tl),
          onTap: () {
            context.to(() => const ComicCommentsManagerPage());
          },
        ),

        // 分组四：图像增强（自带分组标题）
        const ImageEnhanceSettings(showTitle: true),
        Padding(
            padding:
                EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom))
      ],
    );
  }
}

class ImageEnhanceSettings extends StatefulWidget {
  const ImageEnhanceSettings({super.key, this.showTitle = false});

  final bool showTitle;

  @override
  State<ImageEnhanceSettings> createState() => _ImageEnhanceSettingsState();
}

class ImageEnhanceSliderSpec {
  const ImageEnhanceSliderSpec({
    required this.titleKey,
    required this.settingsIndex,
    required this.max,
    required this.fallback,
  });

  final String titleKey;
  final int settingsIndex;
  final double max;
  final double fallback;
}

const imageEnhanceSliderSpecs = [
  ImageEnhanceSliderSpec(
    titleKey: "锐化强度",
    settingsIndex: ImageEnhanceShader.strengthSettingIndex,
    max: ImageEnhanceShader.maxStrength,
    fallback: 0.5,
  ),
  ImageEnhanceSliderSpec(
    titleKey: "清晰度",
    settingsIndex: ImageEnhanceShader.claritySettingIndex,
    max: 1.0,
    fallback: 0.0,
  ),
  ImageEnhanceSliderSpec(
    titleKey: "对比度",
    settingsIndex: ImageEnhanceShader.contrastSettingIndex,
    max: 1.0,
    fallback: 0.0,
  ),
  ImageEnhanceSliderSpec(
    titleKey: "色彩鲜艳度",
    settingsIndex: ImageEnhanceShader.vibranceSettingIndex,
    max: 1.0,
    fallback: 0.0,
  ),
];

double imageEnhanceSliderValue(
  String? raw,
  double max,
  double fallback,
) {
  return (double.tryParse(raw ?? '') ?? fallback)
      .clamp(0.0, max)
      .toDouble();
}

int imageEnhancePreviewVersion(List<String> settings) {
  return Object.hash(
    settings[ImageEnhanceShader.strengthSettingIndex],
    settings[ImageEnhanceShader.claritySettingIndex],
    settings[ImageEnhanceShader.contrastSettingIndex],
    settings[ImageEnhanceShader.vibranceSettingIndex],
  );
}

const imageEnhancePreviewPadding = EdgeInsets.fromLTRB(16, 4, 16, 8);

/// Shared enhancement slider. It only updates memory on drag; callers decide
/// when to persist via [onChangeEnd] (reader) or [onChanged] (global page).
class ImageEnhanceSliderTile extends StatelessWidget {
  const ImageEnhanceSliderTile({
    super.key,
    required this.title,
    required this.settingsIndex,
    required this.max,
    required this.fallback,
    this.leading,
    this.onChanged,
    this.onChangeEnd,
  });

  final String title;
  final int settingsIndex;
  final double max;
  final double fallback;
  final Widget? leading;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final value = imageEnhanceSliderValue(
      appdata.settings[settingsIndex],
      max,
      fallback,
    );
    return ListTile(
      leading: leading,
      title: Text(title),
      subtitle: Slider(
        min: 0,
        max: max,
        divisions: (max * 10).round(),
        value: value,
        onChanged: (value) {
          appdata.settings[settingsIndex] = value.toStringAsFixed(1);
          onChanged?.call(value);
        },
        onChangeEnd: onChangeEnd == null
            ? null
            : (value) {
                appdata.settings[settingsIndex] = value.toStringAsFixed(1);
                onChangeEnd!(value);
              },
      ),
      trailing: SizedBox(
        width: 36,
        child: Text(value.toStringAsFixed(1)),
      ),
    );
  }
}

class _ImageEnhanceSettingsState extends State<ImageEnhanceSettings> {
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showTitle) SettingsTitle("图片处理 / 增强".tl),
        ListTile(
          leading: const Icon(Icons.auto_fix_high),
          title: Text("图像增强".tl),
          subtitle: Text("锐化模糊图片，并在渲染时调整清晰度".tl),
          trailing: AdaptiveSwitch(
            value:
                appdata.settings[ImageEnhanceShader.enabledSettingIndex] == "1",
            onChanged: (value) {
              setState(() {
                appdata.settings[ImageEnhanceShader.enabledSettingIndex] =
                    value ? "1" : "0";
              });
              appdata.updateSettings();
            },
          ),
        ),
        if (appdata.settings[ImageEnhanceShader.enabledSettingIndex] ==
            "1") ...[
          Padding(
            padding: imageEnhancePreviewPadding,
            child: ImageEnhancePreview(
              settingsVersion: imageEnhancePreviewVersion(appdata.settings),
            ),
          ),
          for (final spec in imageEnhanceSliderSpecs)
            ImageEnhanceSliderTile(
              leading: const SizedBox(width: 40),
              title: spec.titleKey.tl,
              settingsIndex: spec.settingsIndex,
              max: spec.max,
              fallback: spec.fallback,
              onChanged: (_) {
                setState(() {});
                appdata.updateSettings();
              },
            ),
        ],
      ],
    );
  }
}
