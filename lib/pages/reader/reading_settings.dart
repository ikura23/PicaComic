part of 'comic_reading_page.dart';

void showSettings(BuildContext context) {
  showSideBar(context, const ReadingSettings(), width: 400);
}

class ReadingSettings extends StatefulWidget {
  const ReadingSettings({Key? key}) : super(key: key);

  @override
  State<ReadingSettings> createState() => _ReadingSettingsState();
}

class _ReadingSettingsState extends State<ReadingSettings> {
  bool pageChangeValue = false;
  bool useVolumeKeyChangePage = false;
  bool keepScreenOn = false;
  bool lowBrightness = false;
  var value = 4;
  int i = 0;

  @override
  void initState() {
    super.initState();
    _syncFieldsFromSettings();
  }

  /// 从当前漫画的生效设置初始化界面字段，避免直接读取全局设置。
  void _syncFieldsFromSettings() {
    ComicReadingPageLogic? logic;
    try {
      logic = StateController.find<ComicReadingPageLogic>();
    } catch (_) {
      logic = null;
    }
    final comicId = logic?.data.id;
    final sourceKey = logic?.data.sourceKey;
    pageChangeValue = appdata.getEffectiveReaderSetting(
            comicId, sourceKey, ReaderSettingKeys.flipPageWithClick) ==
        "1";
    useVolumeKeyChangePage = appdata.getEffectiveReaderSetting(
            comicId, sourceKey, ReaderSettingKeys.useVolumeKeyChangePage) ==
        "1";
    keepScreenOn = appdata.getEffectiveReaderSetting(
            comicId, sourceKey, ReaderSettingKeys.keepScreenOn) ==
        "1";
    lowBrightness = appdata.getEffectiveReaderSetting(
            comicId, sourceKey, ReaderSettingKeys.reduceBrightnessInDarkMode) ==
        "1";
    value = int.tryParse(appdata.getEffectiveReaderSetting(
            comicId, sourceKey, ReaderSettingKeys.readingMethod)) ??
        4;
  }

  void setValue(int newValue) {
    App.globalBack();
    value = newValue;
    var logic = StateController.find<ComicReadingPageLogic>();
    final comicId = logic.data.id;
    final sourceKey = logic.data.sourceKey;
    final specific = appdata.isComicSpecificSettingsEnabled(comicId, sourceKey);
    // 单本设置启用时只写单本覆盖，避免污染全局 settings[9]。
    appdata.setEffectiveReaderSetting(
      comicId: specific ? comicId : null,
      sourceKey: specific ? sourceKey : null,
      index: ReaderSettingKeys.readingMethod,
      value: value.toString(),
    );
    appdata.updateSettings();
    logic.tools = false;
    logic.showSettings = false;
    // 切换阅读模式保留当前页码，只重建 PageController 到对应页，不再归 1。
    logic.replacePageController(logic.index);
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

  void _updateImageEnhance(ComicReadingPageLogic logic, {bool persist = false}) {
    if (persist) {
      appdata.updateSettings();
    }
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
          // 拖动中只更新 UI 内存状态，松手落盘，避免高频写盘。
          appdata.settings[settingsIndex] = value.toStringAsFixed(1);
          _updateImageEnhance(logic);
        },
        onChangeEnd: (value) {
          appdata.settings[settingsIndex] = value.toStringAsFixed(1);
          _updateImageEnhance(logic, persist: true);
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
    // 仅当启用单本设置时才传入漫画维度，否则回退到源级/全局，避免误写单本。
    var effectiveComicId = isEnabledSpecificSettings ? comicId : null;
    var effectiveSourceKey = isEnabledSpecificSettings ? sourceKey : null;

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
              initialValue: (int.tryParse(appdata.getEffectiveReaderSetting(
                          effectiveComicId,
                          effectiveSourceKey,
                          ReaderSettingKeys.readingMethod,
                        )) ??
                        1)
                  .clamp(1, 6) -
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
              initialValue: int.tryParse(appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.verticalAlignMode,
                  )) ??
                  0,
              values: ["居中".tl, "靠上贴边".tl, "靠下贴边".tl],
              onChange: (int i) {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.verticalAlignMode,
                  value: i.toString(),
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
        if (["5", "6"].contains(appdata.getEffectiveReaderSetting(
              effectiveComicId,
              effectiveSourceKey,
              ReaderSettingKeys.readingMethod,
            )))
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
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.showChapterComments,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.showChapterComments,
                  value: b ? "1" : "0",
                );
                if (!b) {
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.showChapterCommentsAtEnd,
                    value: "0",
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
        if (appdata.getEffectiveReaderSetting(
              effectiveComicId,
              effectiveSourceKey,
              ReaderSettingKeys.showChapterComments,
            ) ==
            "1")
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("章节末尾显示评论".tl),
              value: appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.showChapterCommentsAtEnd,
                  ) ==
                  "1",
              onChanged: (b) {
                setState(() {
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.showChapterCommentsAtEnd,
                    value: b ? "1" : "0",
                  );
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
              value: appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.showClockAndBattery,
                  ) ==
                  "1",
              onChanged: (b) {
                setState(() {
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.showClockAndBattery,
                    value: b ? "1" : "0",
                  );
                });
                appdata.updateSettings();
              },
            ),
          ),
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("宽屏时显示控制按钮".tl),
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.showButtonsInReader,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.showButtonsInReader,
                  value: b ? "1" : "0",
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
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.flipPageWithClick,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.flipPageWithClick,
                  value: b ? "1" : "0",
                );
                pageChangeValue = b;
              });
              appdata.updateSettings();
            },
          ),
        ),
        // 点按翻页识别范围
        if (appdata.getEffectiveReaderSetting(
              effectiveComicId,
              effectiveSourceKey,
              ReaderSettingKeys.flipPageWithClick,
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
                value: (int.tryParse(appdata.getEffectiveReaderSetting(
                          effectiveComicId,
                          effectiveSourceKey,
                          ReaderSettingKeys.tapPageTurnRange,
                        )) ??
                        25)
                    .clamp(0, 40)
                    .toDouble(),
                onChanged: (v) {
                  if (v == 0) return;
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.tapPageTurnRange,
                    value: v.toInt().toString(),
                  );
                  appdata.updateSettings();
                  setState(() {});
                },
              ),
              trailing: SizedBox(
                width: 40,
                child: Text(
                  "${appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.tapPageTurnRange,
                  )}%",
                  style: const TextStyle(fontSize: 14),
                ),
              ),
            ),
          ),
        // 点按翻页动效（默认开启，可关闭恢复瞬切）
        if (appdata.getEffectiveReaderSetting(
              effectiveComicId,
              effectiveSourceKey,
              ReaderSettingKeys.flipPageWithClick,
            ) ==
            "1") ...[
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("点按翻页动效".tl),
              subtitle: Text("丝滑缓动翻页，关闭后立即瞬切".tl),
              value: appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.tapPageTurnAnimation,
                  ) !=
                  "0",
              onChanged: (b) => setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.tapPageTurnAnimation,
                  value: b ? "1" : "0",
                );
                appdata.updateSettings();
              }),
            ),
          ),
          SliverToBoxAdapter(
            child: SwitchListTile(
              title: Text("左右点击均向下一页".tl),
              subtitle: Text("单手点屏幕左边或右边都翻下一页".tl),
              value: appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.tapBothSidesNextPage,
                  ) ==
                  "1",
              onChanged: (b) => setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.tapBothSidesNextPage,
                  value: b ? "1" : "0",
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
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.reverseTapPageTurn,
                ) ==
                "1",
            onChanged: (b) => setState(() {
              appdata.setEffectiveReaderSetting(
                comicId: effectiveComicId,
                sourceKey: effectiveSourceKey,
                index: ReaderSettingKeys.reverseTapPageTurn,
                value: b ? "1" : "0",
              );
              appdata.updateSettings();
            }),
          ),
        ),
        // 使用音量键翻页
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("使用音量键翻页".tl),
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.useVolumeKeyChangePage,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.useVolumeKeyChangePage,
                  value: b ? "1" : "0",
                );
                useVolumeKeyChangePage = b;
              });
              appdata.updateSettings();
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
              value: (int.tryParse(appdata.getEffectiveReaderSetting(
                        effectiveComicId,
                        effectiveSourceKey,
                        ReaderSettingKeys.autoPageTurnInterval,
                      )) ??
                      5)
                  .clamp(0, 20)
                  .toDouble(),
              onChanged: (v) {
                if (v == 0) return;
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.autoPageTurnInterval,
                  value: v.toInt().toString(),
                );
                appdata.updateSettings();
                setState(() {});
              },
            ),
            trailing: SizedBox(
              width: 40,
              child: Text(
                "${appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.autoPageTurnInterval,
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
              value: appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.keepScreenOn,
                  ) ==
                  "1",
              onChanged: (b) {
                b ? setKeepScreenOn() : cancelKeepScreenOn();
                setState(() {
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.keepScreenOn,
                    value: b ? "1" : "0",
                  );
                  keepScreenOn = b;
                });
                appdata.updateSettings();
              },
            ),
          ),
        // 深色模式下降低图片亮度
        SliverToBoxAdapter(
          child: SwitchListTile(
            title: Text("深色模式下降低图片亮度".tl),
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.reduceBrightnessInDarkMode,
                ) ==
                "1",
            onChanged: (b) {
              setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.reduceBrightnessInDarkMode,
                  value: b ? "1" : "0",
                );
                lowBrightness = b;
              });
              appdata.updateSettings();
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
                initialValue: (int.tryParse(appdata.getEffectiveReaderSetting(
                          effectiveComicId,
                          effectiveSourceKey,
                          ReaderSettingKeys.fixedScreenOrientation,
                        )) ??
                        0)
                    .clamp(0, 2),
                values: [
                  "禁用".tl,
                  "横屏".tl,
                  "竖屏".tl,
                ],
                onChange: (int i) {
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.fixedScreenOrientation,
                    value: i.toString(),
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
                initialValue: (int.tryParse(appdata.getEffectiveReaderSetting(
                          effectiveComicId,
                          effectiveSourceKey,
                          ReaderSettingKeys.imageBoxFit,
                        )) ??
                        0)
                    .clamp(0, 2),
                values: ["容纳".tl, "适应宽度".tl, "适应高度".tl],
                onChange: (int i) {
                  appdata.setEffectiveReaderSetting(
                    comicId: effectiveComicId,
                    sourceKey: effectiveSourceKey,
                    index: ReaderSettingKeys.imageBoxFit,
                    value: i.toString(),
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
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  ReaderSettingKeys.doubleTapZoom,
                ) ==
                "1",
            onChanged: (value) {
              appdata.setEffectiveReaderSetting(
                comicId: effectiveComicId,
                sourceKey: effectiveSourceKey,
                index: ReaderSettingKeys.doubleTapZoom,
                value: value ? "1" : "0",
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
              value: appdata.getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.limitImageWidth,
                  ) ==
                  "1",
              onChanged: (b) => setState(() {
                appdata.setEffectiveReaderSetting(
                  comicId: effectiveComicId,
                  sourceKey: effectiveSourceKey,
                  index: ReaderSettingKeys.limitImageWidth,
                  value: b ? "1" : "0",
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
            value: appdata.getEffectiveReaderSetting(
                  effectiveComicId,
                  effectiveSourceKey,
                  57,
                ) ==
                "1",
            onChanged: (b) => setState(() {
              appdata.setEffectiveReaderSetting(
                comicId: effectiveComicId,
                sourceKey: effectiveSourceKey,
                index: 57,
                value: b ? "1" : "0",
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
              final raw = appdata
                  .getEffectiveReaderSetting(
                    effectiveComicId,
                    effectiveSourceKey,
                    ReaderSettingKeys.reduceBrightnessInDarkMode,
                  )
                  .trim();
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
                        appdata.setEffectiveReaderSetting(
                          comicId: effectiveComicId,
                          sourceKey: effectiveSourceKey,
                          index: ReaderSettingKeys.reduceBrightnessInDarkMode,
                          value: rounded.toString(),
                        );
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

    return RadioGroup<int>(
      groupValue: value,
      onChanged: (index) => setValue(index!),
      child: CustomScrollView(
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
      ),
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
