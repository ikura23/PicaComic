part of 'comic_reading_page.dart';

void showSettings(BuildContext context) {
  showSideBar(context, const ReadingSettings(), width: 400);
}

class ReadingSettings extends StatefulWidget {
  const ReadingSettings({Key? key}) : super(key: key);

  @override
  State<ReadingSettings> createState() => _ReadingSettingsState();
}

class _ComicSwitchSetting extends StatelessWidget {
  final String title;
  final int settingIndex;
  final String? comicId;
  final String? sourceKey;
  final VoidCallback? onChanged;

  const _ComicSwitchSetting({
    required this.title,
    required this.settingIndex,
    this.comicId,
    this.sourceKey,
    this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      title: Text(title),
      value: appdata.getReaderSetting(comicId, sourceKey, settingIndex) == "1",
      onChanged: (b) {
        appdata.setReaderSetting(
            comicId, sourceKey, settingIndex, b ? "1" : "0");
        appdata.updateSettings();
        onChanged?.call();
      },
    );
  }
}

class _ReadingSettingsState extends State<ReadingSettings> {
  bool pageChangeValue = appdata.settings[0] == "1";
  bool useVolumeKeyChangePage = appdata.settings[7] == "1";
  bool keepScreenOn = appdata.settings[14] == "1";
  bool lowBrightness = appdata.settings[18] == "1";
  var value = int.parse(appdata.settings[9]);
  int i = 0;

  void setValue(int newValue) {
    App.globalBack();
    value = newValue;
    appdata.settings[9] = value.toString();
    appdata.writeData();
    var logic = StateController.find<ComicReadingPageLogic>();
    logic.tools = false;
    logic.showSettings = false;
    logic.index = 1;
    logic.pageController = logic._createPageController(1);
    logic.clearPhotoViewControllers();
    logic.update();
  }

  String _activeProviderSubtitle() {
    var active = LlmProviderStore.active;
    if (active == null) return 'Not configured'.tl;
    var label = active.name.isNotEmpty
        ? active.name
        : active.isPublicFree
            ? 'Google Translate (no key)'.tl
            : active.url.isNotEmpty
                ? active.url
                : 'Unnamed provider'.tl;
    var count = LlmProviderStore.providers.length;
    if (count > 1) {
      label +=
          ' (${'@count configured'.tlParams({'count': count.toString()})})';
    }
    return label;
  }

  Future<void> _openTranslationSettings(ComicReadingPageLogic logic) async {
    var data = logic.data;
    var chapterId = data.hasEp
        ? data.eps?.keys.elementAtOrNull(logic.order - 1) ?? '0'
        : '0';
    await context.to(
      () => Material(
        child: AiTranslationSettingsPage(
          comicId: data.id,
          comicSource: data.sourceKey,
          chapterId: chapterId,
          onChanged: (_) => logic.refreshTranslatedImages(),
        ),
      ),
    );
    logic.refreshTranslatedImages();
    if (mounted) setState(() {});
  }

  void _updateImageEnhance(ComicReadingPageLogic logic) {
    appdata.updateSettings();
    logic.update();
    if (mounted) setState(() {});
  }

  Widget _imageEnhanceSlider(
    String title,
    int settingsIndex,
    double max,
    double fallback,
    ComicReadingPageLogic logic,
  ) {
    final value = (double.tryParse(appdata.settings[settingsIndex]) ?? fallback)
        .clamp(0.0, max)
        .toDouble();
    return ListTile(
      title: Text(title),
      subtitle: Slider(
        min: 0,
        max: max,
        divisions: (max * 10).round(),
        value: value,
        onChanged: (value) {
          appdata.settings[settingsIndex] = value.toStringAsFixed(1);
          _updateImageEnhance(logic);
        },
      ),
      trailing: SizedBox(
        width: 36,
        child: Text(value.toStringAsFixed(1)),
      ),
    );
  }

  ImageInfo? _snapshotCurrentPageImage(ComicReadingPageLogic logic) {
    if (!mounted) return null;
    final readerBox = App.globalContext?.findRenderObject();
    if (readerBox is! RenderBox || !readerBox.hasSize) return null;
    final center = readerBox.localToGlobal(readerBox.size.center(Offset.zero));
    ImageInfo? best;
    var bestDistance = double.infinity;
    for (final state in logic.imageStates.whereType<_ComicImageState>()) {
      final info = state._imageInfo;
      if (info == null || !state.mounted) continue;
      final box = state.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      if (!rect.isFinite || rect.isEmpty) continue;
      final distance =
          rect.contains(center) ? 0.0 : (rect.center - center).distance;
      if (distance < bestDistance) {
        bestDistance = distance;
        best = info;
      }
    }
    return best?.clone();
  }

  @override
  Widget build(BuildContext context) {
    var logic = StateController.find<ComicReadingPageLogic>();

    return Scaffold(
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        reverseDuration: const Duration(milliseconds: 0),
        switchInCurve: Curves.ease,
        transitionBuilder: (Widget child, Animation<double> animation) {
          Tween<Offset> tween;
          if (i == 0) {
            tween = Tween<Offset>(
                begin: const Offset(-0.1, 0), end: const Offset(0, 0));
          } else {
            tween = Tween<Offset>(
                begin: const Offset(0.1, 0), end: const Offset(0, 0));
          }
          return SlideTransition(
            position: tween.animate(animation),
            child: child,
          );
        },
        child: KeyedSubtree(
          key: Key(i.toString()),
          child: i == 0
              ? _buildMainSettings(context, logic)
              : i == 1
                  ? _buildReadingModeSettings(context)
                  : _buildProxySettings(context),
        ),
      ),
    );
  }

  /// 主设置页面 - venera 风格
  Widget _buildMainSettings(BuildContext context, ComicReadingPageLogic logic) {
    var comicId = logic.data.id;
    var sourceKey = logic.data.sourceKey;
    var isEnabledSpecificSettings =
        appdata.isComicSpecificSettingsEnabled(comicId, sourceKey);

    return CustomScrollView(
      slivers: [
        // AppBar
        SliverAppBar(
          pinned: true,
          title: Text("阅读设置".tl),
        ),
        // 漫画特定设置
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("启用此漫画特定设置".tl),
            value: isEnabledSpecificSettings,
            onChanged: (b) {
              setState(() {
                appdata.setEnabledComicSpecificSettings(comicId, sourceKey, b);
              });
            },
          ),
        ),
        if (isEnabledSpecificSettings)
          SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                onPressed: () {
                  setState(() {
                    // 清除当前漫画的特定设置
                    appdata.setEnabledComicSpecificSettings(
                        comicId, sourceKey, false);
                  });
                },
                child: Text("清除该漫画的特殊阅读设置".tl),
              ),
            ),
          ),
        const SliverToBoxAdapter(child: Divider()),
        SliverToBoxAdapter(
          child: ListTile(
            title: Text('AI 翻译'.tl),
            subtitle: Text(_activeProviderSubtitle()),
            trailing: TextButton(
              onPressed: () => _openTranslationSettings(logic),
              child: Text('管理'.tl),
            ),
            onTap: () => _openTranslationSettings(logic),
          ),
        ),
        // 阅读模式
        SliverToBoxAdapter(
          child: ListTile(
            leading: const Icon(Icons.chrome_reader_mode),
            title: Text("阅读模式".tl),
            trailing: Select(
              width: 148,
              initialValue: int.parse(appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    9,
                  )) -
                  1,
              values: [
                "从左至右".tl,
                "从右至左".tl,
                "从上至下".tl,
                "从上至下(连续)".tl,
                "双页".tl,
                "双页(反向)".tl
              ],
              onChange: (i) {
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  9,
                  (i + 1).toString(),
                );
                appdata.updateSettings();
                setValue(i + 1);
              },
            ),
          ),
        ),
        // 画面对齐方式（置顶展示，所有模式均可用：条漫连续模式控制翻页对齐与居中留白，单/双页控制垂直对齐）
        SliverToBoxAdapter(
          child: ListTile(
            leading: const Icon(Icons.vertical_align_center_outlined),
            title: Text("画面对齐方式".tl),
            subtitle: Text("居中或紧贴屏幕上/下边缘".tl),
            trailing: Select(
              width: 132,
              initialValue: int.tryParse(appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    113,
                  )) ??
                  0,
              values: ["居中".tl, "靠上贴边".tl, "靠下贴边".tl],
              onChange: (int i) {
                while (appdata.settings.length <= 113) {
                  appdata.settings.add("0");
                }
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  113,
                  i.toString(),
                );
                appdata.updateSettings();
                logic.update();
                setState(() {});
              },
            ),
          ),
        ),
        // 动图播放倍速（仅作用于 GIF / WebP 动图，静态漫画零影响）
        SliverToBoxAdapter(
          child: ValueListenableBuilder<double>(
            valueListenable:
                AnimatedPlaybackSpeedController.instance.speedNotifier,
            builder: (context, currentSpeed, _) {
              final currentIdx = kAnimatedSpeedOptions.indexWhere(
                (s) => (s - currentSpeed).abs() < 0.01,
              );
              return ListTile(
                leading: const Icon(Icons.speed_rounded),
                title: const Text("动图播放倍速"),
                subtitle: const Text("实时调节 GIF / WebP 动图速度，静图不受影响"),
                trailing: Select(
                  width: 112,
                  initialValue: currentIdx >= 0 ? currentIdx : 3,
                  values: [
                    for (final s in kAnimatedSpeedOptions)
                      formatAnimatedSpeedLabel(s),
                  ],
                  onChange: (int idx) {
                    if (idx >= 0 && idx < kAnimatedSpeedOptions.length) {
                      AnimatedPlaybackSpeedController.instance
                          .setSpeed(kAnimatedSpeedOptions[idx]);
                    }
                  },
                ),
              );
            },
          ),
        ),
        // 首页显示单张图片（双页模式）
        if (appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  9,
                ) ==
                "5" ||
            appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  9,
                ) ==
                "6")
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("首页显示单张图片".tl),
              value: appdata.implicitData[1] == '1',
              onChanged: (b) {
                appdata.implicitData[1] = b ? '1' : '0';
                appdata.writeData();
                setState(() {});
                logic.update();
              },
            ),
          ),
        // 显示章节评论
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("显示章节评论".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  92,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                while (appdata.settings.length <= 92) {
                  appdata.settings.add("1");
                }
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  92,
                  b ? "1" : "0",
                );
                if (!b) {
                  while (appdata.settings.length <= 99) {
                    appdata.settings.add("0");
                  }
                  appdata.setReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    99,
                    "0",
                  );
                }
              });
              appdata.updateSettings();
              try {
                StateController.find<ComicReadingPageLogic>().update();
              } catch (_) {}
            },
          ),
        ),
        if (appdata.settings.length > 92 ? appdata.settings[92] == "1" : true)
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("章节末尾显示评论".tl),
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
                try {
                  StateController.find<ComicReadingPageLogic>().update();
                } catch (_) {}
              },
            ),
          ),
        // 点按翻页

        if (App.isMobile)
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("在阅读器中显示时间和电量信息".tl),
              value: appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    98,
                  ) ==
                  "1",
              onChanged: (b) {
                setState(() {
                  while (appdata.settings.length <= 98) {
                    appdata.settings.add("0");
                  }
                  appdata.setReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    98,
                    b ? "1" : "0",
                  );
                });
                appdata.updateSettings();
              },
            ),
          ),
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("宽屏时显示控制按钮".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  4,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  4,
                  b ? "1" : "0",
                );
              });
              appdata.updateSettings();
              try {
                StateController.find<ComicReadingPageLogic>().update();
              } catch (_) {}
            },
          ),
        ),

        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              "图片处理 / 增强".tl,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("图像增强".tl),
            subtitle: Text("锐化模糊图片，并在渲染时调整清晰度".tl),
            value:
                appdata.settings[ImageEnhanceShader.enabledSettingIndex] == "1",
            onChanged: (value) {
              appdata.settings[ImageEnhanceShader.enabledSettingIndex] =
                  value ? "1" : "0";
              _updateImageEnhance(logic);
            },
          ),
        ),
        if (appdata.settings[ImageEnhanceShader.enabledSettingIndex] ==
            "1") ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: ImageEnhancePreview(
                pageImage: () => _snapshotCurrentPageImage(logic),
                settingsVersion: Object.hash(
                  appdata.settings[ImageEnhanceShader.strengthSettingIndex],
                  appdata.settings[ImageEnhanceShader.claritySettingIndex],
                  appdata.settings[ImageEnhanceShader.contrastSettingIndex],
                  appdata.settings[ImageEnhanceShader.vibranceSettingIndex],
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: _imageEnhanceSlider(
              "锐化强度".tl,
              ImageEnhanceShader.strengthSettingIndex,
              ImageEnhanceShader.maxStrength,
              0.5,
              logic,
            ),
          ),
          SliverToBoxAdapter(
            child: _imageEnhanceSlider(
              "清晰度".tl,
              ImageEnhanceShader.claritySettingIndex,
              1.0,
              0.0,
              logic,
            ),
          ),
          SliverToBoxAdapter(
            child: _imageEnhanceSlider(
              "对比度".tl,
              ImageEnhanceShader.contrastSettingIndex,
              1.0,
              0.0,
              logic,
            ),
          ),
          SliverToBoxAdapter(
            child: _imageEnhanceSlider(
              "色彩鲜艳度".tl,
              ImageEnhanceShader.vibranceSettingIndex,
              1.0,
              0.0,
              logic,
            ),
          ),
        ],

        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("点按翻页".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  0,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  0,
                  b ? "1" : "0",
                );
                pageChangeValue = b;
              });
              appdata.writeData();
            },
          ),
        ),
        // 点按翻页识别范围
        if (appdata.getReaderSetting(
              isEnabledSpecificSettings ? comicId : null,
              isEnabledSpecificSettings ? sourceKey : null,
              0,
            ) ==
            "1")
          SliverToBoxAdapter(
            child: ListTile(
              leading: const SizedBox(width: 40),
              title: Text("点按翻页识别范围".tl),
              subtitle: Slider(
                max: 40,
                min: 0,
                divisions: 40,
                value: int.parse(appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  40,
                )).toDouble(),
                onChanged: (v) {
                  if (v == 0) return;
                  appdata.setReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    40,
                    v.toInt().toString(),
                  );
                  appdata.updateSettings();
                  setState(() {});
                },
              ),
              trailing: SizedBox(
                width: 40,
                child: Text(
                  "${appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    40,
                  )}%",
                  style: const TextStyle(fontSize: 14),
                ),
              ),
            ),
          ),
        // 点按翻页动效（默认开启，可关闭恢复瞬切）
        if (appdata.getReaderSetting(
              isEnabledSpecificSettings ? comicId : null,
              isEnabledSpecificSettings ? sourceKey : null,
              0,
            ) ==
            "1") ...[
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("点按翻页动效".tl),
              subtitle: Text("丝滑缓动翻页，关闭后立即瞬切".tl),
              value: appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    115,
                  ) !=
                  "0",
              onChanged: (b) => setState(() {
                while (appdata.settings.length <= 115) {
                  appdata.settings.add("1");
                }
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  115,
                  b ? "1" : "0",
                );
                appdata.updateSettings();
              }),
            ),
          ),
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("左右点击均向下一页".tl),
              subtitle: Text("单手点屏幕左边或右边都翻下一页".tl),
              value: appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    114,
                  ) ==
                  "1",
              onChanged: (b) => setState(() {
                while (appdata.settings.length <= 114) {
                  appdata.settings.add("0");
                }
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  114,
                  b ? "1" : "0",
                );
                appdata.updateSettings();
              }),
            ),
          ),
        ],
        // 反转点按翻页
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("反转点按翻页".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  70,
                ) ==
                "1",
            onChanged: (b) => setState(() {
              appdata.setReaderSetting(
                isEnabledSpecificSettings ? comicId : null,
                isEnabledSpecificSettings ? sourceKey : null,
                70,
                b ? "1" : "0",
              );
              appdata.updateSettings();
            }),
          ),
        ),
        // 使用音量键翻页
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("使用音量键翻页".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  7,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  7,
                  b ? "1" : "0",
                );
                useVolumeKeyChangePage = b;
              });
              appdata.writeData();
              logic.update();
            },
          ),
        ),
        // 自动翻页时间间隔
        SliverToBoxAdapter(
          child: ListTile(
            leading: const Icon(Icons.timer_sharp),
            title: Text("自动翻页时间间隔".tl),
            subtitle: Slider(
              max: 20,
              min: 0,
              divisions: 20,
              value: int.parse(appdata.getReaderSetting(
                isEnabledSpecificSettings ? comicId : null,
                isEnabledSpecificSettings ? sourceKey : null,
                33,
              )).toDouble(),
              onChanged: (v) {
                if (v == 0) return;
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  33,
                  v.toInt().toString(),
                );
                appdata.updateSettings();
                setState(() {});
              },
            ),
            trailing: SizedBox(
              width: 40,
              child: Text(
                "${appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  33,
                )}s",
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ),
        ),
        // 保持屏幕常亮
        if (App.isAndroid)
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("保持屏幕常亮".tl),
              value: appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    14,
                  ) ==
                  "1",
              onChanged: (b) {
                b ? setKeepScreenOn() : cancelKeepScreenOn();
                setState(() {
                  appdata.setReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    14,
                    b ? "1" : "0",
                  );
                  keepScreenOn = b;
                });
                appdata.writeData();
              },
            ),
          ),
        // 深色模式下降低图片亮度
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("深色模式下降低图片亮度".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  18,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  18,
                  b ? "1" : "0",
                );
                lowBrightness = b;
              });
              appdata.writeData();
              logic.update();
            },
          ),
        ),
        // 固定屏幕方向
        if (App.isAndroid)
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.screen_lock_rotation),
              title: Text("固定屏幕方向".tl),
              trailing: Select(
                initialValue: int.parse(appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  76,
                )),
                values: [
                  "禁用".tl,
                  "横屏".tl,
                  "竖屏".tl,
                ],
                onChange: (int i) {
                  appdata.setReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    76,
                    i.toString(),
                  );
                  logic.update();
                  appdata.updateSettings();
                  if (i == 1) {
                    SystemChrome.setPreferredOrientations([
                      DeviceOrientation.landscapeLeft,
                      DeviceOrientation.landscapeRight
                    ]);
                  } else if (i == 2) {
                    SystemChrome.setPreferredOrientations([
                      DeviceOrientation.portraitUp,
                      DeviceOrientation.portraitDown,
                    ]);
                  } else if (App.isMobile) {
                    SystemChrome.setPreferredOrientations(
                        DeviceOrientation.values);
                  }
                  setState(() {});
                },
              ),
            ),
          ),
        // 图片缩放
        if (logic.readingMethod != ReadingMethod.topToBottomContinuously)
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.fit_screen_outlined),
              title: Text("图片缩放".tl),
              trailing: Select(
                initialValue: int.parse(appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  41,
                )),
                values: ["容纳".tl, "适应宽度".tl, "适应高度".tl],
                onChange: (int i) {
                  appdata.setReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    41,
                    i.toString(),
                  );
                  appdata.updateSettings();
                  logic.photoViewController.resetWithNewBoxFit(switch (i) {
                    0 => BoxFit.contain,
                    1 => BoxFit.fitWidth,
                    2 => BoxFit.fitHeight,
                    _ => BoxFit.contain,
                  });
                },
              ),
            ),
          ),
        // 双击缩放
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("双击缩放".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  49,
                ) ==
                "1",
            onChanged: (value) {
              appdata.setReaderSetting(
                isEnabledSpecificSettings ? comicId : null,
                isEnabledSpecificSettings ? sourceKey : null,
                49,
                value ? "1" : "0",
              );
              logic.update();
              appdata.updateSettings();
              setState(() {});
            },
          ),
        ),
        // 限制图片最大显示宽度
        if (logic.readingMethod == ReadingMethod.topToBottomContinuously)
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("限制图片最大显示宽度".tl),
              value: appdata.getReaderSetting(
                    isEnabledSpecificSettings ? comicId : null,
                    isEnabledSpecificSettings ? sourceKey : null,
                    43,
                  ) ==
                  "1",
              onChanged: (b) => setState(() {
                appdata.setReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  43,
                  b ? "1" : "0",
                );
                appdata.updateSettings();
                Future.microtask(() => logic.update());
              }),
            ),
          ),
        // 显示页面信息
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("显示页面信息".tl),
            value: appdata.getReaderSetting(
                  isEnabledSpecificSettings ? comicId : null,
                  isEnabledSpecificSettings ? sourceKey : null,
                  57,
                ) ==
                "1",
            onChanged: (b) => setState(() {
              appdata.setReaderSetting(
                isEnabledSpecificSettings ? comicId : null,
                isEnabledSpecificSettings ? sourceKey : null,
                57,
                b ? "1" : "0",
              );
              appdata.updateSettings();
              Future.microtask(() => logic.update());
            }),
          ),
        ),
        // 护眼降亮遮罩（0%–70% 连续可调，不绑定系统深色模式，实时生效）
        SliverToBoxAdapter(
          child: Builder(
            builder: (context) {
              final raw = appdata.settings.length > 18
                  ? appdata.settings[18].trim()
                  : "0";
              final dimPercent = (raw.isEmpty || raw == "0")
                  ? 0
                  : (raw == "1" ? 20 : (int.tryParse(raw) ?? 0).clamp(0, 70));
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.brightness_4_outlined, size: 20),
                        const SizedBox(width: 12),
                        const Expanded(child: Text("护眼降亮遮罩")),
                        Text(
                          dimPercent == 0 ? "关闭" : "$dimPercent%",
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                    Slider(
                      value: dimPercent.toDouble(),
                      min: 0,
                      max: 70,
                      divisions: 14,
                      label: dimPercent == 0 ? "关闭" : "$dimPercent%",
                      onChanged: (v) {
                        final rounded = (v / 5).round() * 5;
                        appdata.settings[18] = rounded.toString();
                        setState(() {});
                        logic.update();
                      },
                      onChangeEnd: (_) {
                        appdata.updateSettings();
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        const SliverToBoxAdapter(child: Divider()),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              "图片处理 / 增强".tl,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ),
        // 一键重载本章失败/全部图片（原地保持当前页码）
        if (!logic.data.downloaded)
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.refresh_rounded),
              title: const Text("重载本章图片"),
              subtitle: const Text("清除本章缓存并重新加载裂图，保持当前页码"),
              onTap: () {
                Navigator.of(context).pop();
                logic.reloadCurrentChapterImages();
                showToast(message: "正在重新加载本章图片");
              },
            ),
          ),
        // 设置分流与画质（兼容内置源类型与外部 JS 源 sourceKey）
        if (!logic.data.downloaded &&
            (logic.data.type == ReadingType.picacg ||
                logic.data.type == ReadingType.jm ||
                logic.data.type == ReadingType.ehentai ||
                const {'picacg', 'jm', 'ehentai'}
                    .contains(logic.data.sourceKey)))
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.account_tree_sharp),
              title: Text("设置分流".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => setState(() => i = 2),
            ),
          ),
        // 底部安全区域
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.of(context).padding.bottom),
        ),
      ],
    );
  }

  /// 阅读模式设置页面
  Widget _buildReadingModeSettings(BuildContext context) {
    var options = [
      "从左至右".tl,
      "从右至左".tl,
      "从上至下".tl,
      "从上至下(连续)".tl,
      "双页".tl,
      "双页(反向)".tl
    ];

    return CustomScrollView(
      slivers: [
        // AppBar with back button
        SliverAppBar(
          pinned: true,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() => i = 0),
          ),
          title: Text("阅读模式".tl),
        ),
        // 阅读模式选项
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => ListTile(
              trailing: Radio<int>(
                value: index + 1,
                groupValue: value,
                onChanged: (i) => setValue(i!),
              ),
              title: Text(options[index]),
              onTap: () => setValue(index + 1),
            ),
            childCount: 6,
          ),
        ),
        // 底部安全区域
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.of(context).padding.bottom),
        ),
      ],
    );
  }

  /// 分流与画质设置页面（按当前漫画源动态展示真实可用切换项）
  Widget _buildProxySettings(BuildContext context) {
    final logic = StateController.find<ComicReadingPageLogic>();
    final srcKey = logic.data.sourceKey;
    final isJm = logic.data.type == ReadingType.jm || srcKey == 'jm';
    final isPicacg =
        logic.data.type == ReadingType.picacg || srcKey == 'picacg';
    final isEh =
        logic.data.type == ReadingType.ehentai || srcKey == 'ehentai';

    return CustomScrollView(
      slivers: [
        SliverAppBar(
          pinned: true,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() => i = 0),
          ),
          title: Text("设置分流".tl),
        ),
        if (isJm) ...[
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: const Text("禁漫接口分流"),
              trailing: Select(
                initialValue:
                    (int.tryParse(appdata.settings[17]) ?? 0).clamp(0, 3),
                values: const ["自动", "分流 1", "分流 2", "分流 3"],
                onChange: (idx) {
                  appdata.settings[17] = idx.toString();
                  appdata.updateSettings();
                  setState(() {});
                },
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text("禁漫图片分流"),
              trailing: Select(
                initialValue:
                    (int.tryParse(appdata.settings[37]) ?? 0).clamp(0, 4),
                values: const ["自动", "图床 1", "图床 2", "图床 3", "图床 4"],
                onChange: (idx) {
                  appdata.settings[37] = idx.toString();
                  appdata.updateSettings();
                  setState(() {});
                },
              ),
            ),
          ),
        ],
        if (isPicacg)
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.hub_outlined),
              title: const Text("哔咔接口线路"),
              trailing: Select(
                initialValue: appdata.settings[3] == "1" ? 1 : 0,
                values: const ["官方直连", "转发线路"],
                onChange: (idx) {
                  appdata.settings[3] = idx.toString();
                  appdata.updateSettings();
                  setState(() {});
                },
              ),
            ),
          ),
        if (isEh) ...[
          SliverToBoxAdapter(
            child: SwitchListTile(
              secondary: const Icon(Icons.hd_outlined),
              title: const Text("优先加载原图"),
              value: appdata.settings[29] == "1",
              onChanged: (v) {
                appdata.settings[29] = v ? "1" : "0";
                appdata.updateSettings();
                setState(() {});
              },
            ),
          ),
          SliverToBoxAdapter(
            child: ListTile(
              leading: const Icon(Icons.public),
              title: const Text("E 站画廊域名"),
              trailing: Select(
                initialValue: appdata.settings[20] == "2" ? 1 : 0,
                values: const ["e-hentai.org", "exhentai.org"],
                onChange: (idx) {
                  appdata.settings[20] = idx == 1 ? "2" : "1";
                  appdata.updateSettings();
                  setState(() {});
                },
              ),
            ),
          ),
        ],
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      logic.reloadCurrentChapterImages();
                      showToast(message: "正在按新分流重载本章");
                    },
                    child: const Text("应用并重载本章"),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      logic.refresh_();
                    },
                    child: Text("重启阅读器".tl),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.of(context).padding.bottom),
        ),
      ],
    );
  }
}
