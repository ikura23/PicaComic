part of pica_settings;

void findUpdate(BuildContext context) {
  AutoUpdater().manualCheckForUpdates();
}

class ProxyController extends StateController {
  bool value = appdata.appSettings.proxy == "0";
  late var controller =
      TextEditingController(text: value ? "" : appdata.appSettings.proxy);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
}

void setProxy(BuildContext context) {
  if (App.isFluent) {
    fluent.showDialog(
      context: context,
      builder: (_) => const _ProxySettingDialog(fluent: true),
    );
    return;
  }
  showDialog(
    context: context,
    builder: (_) => const _ProxySettingDialog(fluent: false),
  );
}

/// 代理设置弹窗。控制器由 State 持有，弹窗路由因 MediaQuery/主题等外部状态
/// 重建时复用同一实例，并在路由卸载（退场动画结束）后释放。
class _ProxySettingDialog extends StatefulWidget {
  const _ProxySettingDialog({required this.fluent});

  final bool fluent;

  @override
  State<_ProxySettingDialog> createState() => _ProxySettingDialogState();
}

class _ProxySettingDialogState extends State<_ProxySettingDialog> {
  final ProxyController controller = ProxyController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _toggle(bool value) {
    setState(() {
      if (value) {
        controller.controller.text = "";
      }
      controller.value = value;
    });
  }

  void _confirm() {
    if (controller.value) {
      appdata.appSettings.proxy = "0";
      appdata.writeData();
      setNetworkProxy();
      App.globalBack();
    } else {
      appdata.appSettings.proxy = controller.controller.text;
      appdata.writeData();
      setNetworkProxy();
      App.globalBack();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.fluent) {
      return fluent.ContentDialog(
        title: Text("设置代理".tl),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            fluent.ListTile(
              title: Text("使用系统代理".tl),
              trailing: fluent.ToggleSwitch(
                checked: controller.value,
                onChanged: _toggle,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
              child: fluent.TextBox(
                readOnly: controller.value,
                controller: controller.controller,
                placeholder: controller.value
                    ? "使用系统代理时无法手动设置".tl
                    : "设置代理, 例如127.0.0.1:7890".tl,
              ),
            ),
            if (!controller.value)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 15, 10),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 20,
                    ),
                    Text("  ${"留空表示禁用网络代理".tl}")
                  ],
                ),
              ),
          ],
        ),
        actions: [
          fluent.FilledButton(
            onPressed: _confirm,
            child: Text("确认".tl),
          ),
          fluent.Button(
            onPressed: () => App.globalBack(),
            child: Text("取消".tl),
          )
        ],
      );
    }
    return SimpleDialog(
      title: Text("设置代理".tl),
      children: [
        const SizedBox(
          width: 400,
        ),
        ListTile(
          title: Text("使用系统代理".tl),
          trailing: AdaptiveSwitch(
            value: controller.value,
            onChanged: _toggle,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
          child: TextField(
            readOnly: controller.value,
            controller: controller.controller,
            decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: controller.value
                    ? "使用系统代理时无法手动设置".tl
                    : "设置代理, 例如127.0.0.1:7890".tl),
          ),
        ),
        if (!controller.value)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 15, 10),
            child: Row(
              children: [
                const Icon(
                  Icons.info_outline,
                  size: 20,
                ),
                Text("  ${"留空表示禁用网络代理".tl}")
              ],
            ),
          ),
        Center(
          child: FilledButton(
            onPressed: _confirm,
            child: Text("确认".tl),
          ),
        )
      ],
    );
  }
}

void setDownloadFolder() async {
  if (DownloadManager().downloading.isNotEmpty) {
    showToast(message: "请在下载任务完成后进行操作".tl);
    return;
  }

  if (App.isAndroid) {
    var directories = await getExternalStorageDirectories();
    var paths = List<String>.generate(
        directories?.length ?? 0, (index) => directories?[index].path ?? "");
    var havePermission = await const MethodChannel("pica_comic/settings")
        .invokeMethod("files_check");
    showDialog(
        context: App.globalContext!,
        builder: (context) => SetDownloadFolderDialog(
              paths: paths,
              haveManageFilesPermission: havePermission,
            ));
  } else {
    showDialog(
        context: App.globalContext!,
        builder: (context) => const SetDownloadFolderDialog());
  }
}

class SetDownloadFolderDialog extends StatefulWidget {
  const SetDownloadFolderDialog(
      {this.paths, this.haveManageFilesPermission = false, Key? key})
      : super(key: key);
  final List<String>? paths;
  final bool haveManageFilesPermission;

  @override
  State<SetDownloadFolderDialog> createState() =>
      _SetDownloadFolderDialogState();
}

class _SetDownloadFolderDialogState extends State<SetDownloadFolderDialog> {
  final controller = TextEditingController();
  String current = appdata.appSettings.downloadPath;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
  String? _transferStatus;
  double? _fraction;
  int? _free;
  int _lastItem = -1;
  int _pagesDone = 0;
  final _clock = Stopwatch();
  String? _pending;

  @override
  void initState() {
    super.initState();
    _pending = downloadManager.pendingTransferTarget;
    if (_pending != null) {
      final isDefault = _pending == '${App.dataPath}${Platform.pathSeparator}download';
      controller.text = current = isDefault ? '' : _pending!;
    }
  }

  void _progress(String path, int done, int total) async {
    if (!mounted || !_submitting) return;
    _pagesDone = _lastItem == done ? _pagesDone + 1 : 0;
    _lastItem = done;
    if (_clock.isRunning && _clock.elapsedMilliseconds < 300 && done != total) return;
    _clock..reset()..start();
    setState(() {
      _fraction = total == 0 ? null : done / total;
      _transferStatus = done == total
          ? '正在启用新书库'
          : '正在转移下载目录 · $done / $total 项'
            '${_pagesDone == 0 ? "" : "\n本项已校验 $_pagesDone 个文件"}';
    });
    if (!App.isAndroid) return;
    try {
      final bytes = await const MethodChannel('pica_comic/settings')
          .invokeMethod<int>('downloadFreeBytes', path.isEmpty ? App.dataPath : path);
      if (mounted && _submitting) setState(() => _free = bytes);
    } on PlatformException {
      // Space reporting is optional.
    } on MissingPluginException {
      // Older native hosts.
    }
  }

  bool transform = true;
  bool _submitting = false;

  /// 弹窗路由是否仍为当前路由；退场动画期间 State 可能仍挂载，不能用 mounted
  /// 单独判断是否还应执行弹栈。
  bool get _isDialogActive {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  void _popDialogIfActive() {
    if (_isDialogActive) {
      Navigator.of(context).pop();
    }
  }

  /// 提交目录切换：在提交瞬间锁定目标路径与转移选项，同一实例只允许一次在途
  /// 提交。延时或异步期间弹窗已退出时不再读取已释放控制器或弹出下层页面；
  /// 切换成功后仍持久化设置。
  Future<void> _submitDownloadPath(
    String targetPath,
    bool transformData, {
    bool closeIfUnchanged = false,
    bool requireExistingPath = false,
  }) async {
    if (_submitting) return;
    _submitting = true;
    try {
      if (targetPath == appdata.appSettings.downloadPath) {
        if (closeIfUnchanged) {
          _popDialogIfActive();
        }
        return;
      }
      if (requireExistingPath &&
          targetPath != "" &&
          !Directory(targetPath).existsSync()) {
        showToast(message: "目录不存在".tl);
        return;
      }
      if (transformData) {
        showToast(message: "正在检查下载目录".tl);
        await Future.delayed(const Duration(milliseconds: 200));
        if (!_isDialogActive) return;
        setState(() => _transferStatus = '正在检查下载目录');
      }
      final res = await downloadManager.updatePath(targetPath,
          transform: transformData,
          progress: (done, total) => _progress(targetPath, done, total));
      if (res == "ok") {
        appdata.updateSettings();
        hideAllMessages();
        _popDialogIfActive();
        showToast(message: "更新成功".tl);
      } else {
        showToast(message: res);
      }
    } finally {
      _submitting = false;
      if (mounted) {
        setState(() {
          _transferStatus = null;
          _fraction = null;
          _free = null;
          _lastItem = -1;
          _pending = downloadManager.pendingTransferTarget;
        });
      }
    }
  }

  Future<void> _submitControllerPath() => _submitDownloadPath(
        controller.text,
        transform,
        requireExistingPath: true,
      );

  @override
  Widget build(BuildContext context) {
    if (_transferStatus != null) {
      return PopScope(
        canPop: false,
        child: ContentDialog(
          dismissible: false,
          title: '转移数据',
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_transferStatus!),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _fraction),
              if (_free != null)
                Text('目标可用空间 ${(_free! / 1073741824).toStringAsFixed(2)} GB'),
              const SizedBox(height: 12),
              const Text('请保持应用打开。若意外中断，保留两处文件，重新选择相同目标继续转移。'),
            ]),
          ),
        ),
      );
    }
    final hint = _pending == null
        ? '建议使用独立的公共目录。跨盘转移需留出单本漫画的空间。复用已有书库请取消勾选转移数据。'
        : '上次转移未完成，请保留两处文件，勾选转移数据并继续转移到 $_pending';
    if (App.isFluent) {
      return fluent.ContentDialog(
        title: Text("设置下载目录".tl),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
                child: fluent.InfoLabel(
                  label: "路径".tl,
                  child: fluent.TextBox(
                    controller: controller,
                    placeholder: "为空表示使用App数据目录".tl,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 0, 0, 8),
                child: fluent.Checkbox(
                  checked: transform,
                  onChanged: (b) => setState(() {
                    transform = b!;
                  }),
                  content: Text("转移数据".tl),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 18,
                    ),
                    const SizedBox(
                      width: 4,
                    ),
                    Expanded(
                      child: SizedBox(
                        child: Text(hint),
                      ),
                    )
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                child: Text("${"现在的路径为".tl}: ${DownloadManager().path}"),
              )
            ],
          ),
        ),
        actions: [
          fluent.Button(
            onPressed: () => Navigator.pop(context),
            child: Text("取消".tl),
          ),
          fluent.FilledButton(
            onPressed: _submitControllerPath,
            child: Text("提交".tl),
          ),
        ],
      );
    }
    return ContentDialog(
      title: "设置下载目录".tl,
      content: SizedBox(
        width: 400,
        child: (App.isDesktop || widget.haveManageFilesPermission)
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
                    child: TextField(
                      controller: controller,
                      decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          labelText: "路径".tl,
                          suffixIcon: App.isAndroid ? IconButton(
                            tooltip: '选择下载目录',
                            icon: const Icon(Icons.folder_open),
                            onPressed: () async {
                              try {
                                final path = await const MethodChannel('ezvenera/directory')
                                    .invokeMethod<String>('pickDirectory');
                                if (_isDialogActive && !_submitting && path != null && path.isNotEmpty) {
                                  controller.text = path;
                                }
                              } on PlatformException {
                                showToast(message: '无法选择目录，请检查存储权限');
                              }
                            },
                          ) : null,
                          hintText: "为空表示使用App数据目录".tl),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 0, 0, 8),
                    child: CheckboxListTile(
                      value: transform,
                      onChanged: (b) => setState(() {
                        transform = b!;
                      }),
                      title: Text("转移数据".tl),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.info_outline,
                          size: 18,
                        ),
                        const SizedBox(
                          width: 4,
                        ),
                        Expanded(
                          child: SizedBox(
                            child: Text(hint),
                          ),
                        )
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                    child: Text("${"现在的路径为".tl}: ${DownloadManager().path}"),
                  )
                ],
              )
            : RadioGroup<String>(
              groupValue: current,
              onChanged: (value) => setState(() => current = value!),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<String>(
                        title: Text("App数据目录".tl),
                        value: ""),
                    for (int i = 0; i < widget.paths!.length; i++)
                      RadioListTile<String>(
                          title: Text(widget.paths![i]),
                          value: widget.paths![i]),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: ListTile(
                        title: Text("允许储存权限".tl),
                        subtitle: Text("需要储存权限以选取任意目录".tl),
                        onTap: () {
                          const MethodChannel("pica_comic/settings")
                              .invokeMethod("files");
                          App.globalBack();
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: CheckboxListTile(
                        value: transform,
                        onChanged: (b) => setState(() {
                          transform = b!;
                        }),
                        title: Text("转移数据".tl),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.info_outline,
                            size: 18,
                          ),
                          const SizedBox(
                            width: 2,
                          ),
                          Expanded(
                            child: SizedBox(
                              child: Text(hint),
                            ),
                          )
                        ],
                      ),
                    ),
                  ],
                ),
            ),
      ),
      actions: [
        FilledButton(
          onPressed: () async {
            if (App.isDesktop || widget.haveManageFilesPermission) {
              await _submitControllerPath();
            } else {
              await _submitDownloadPath(current, transform,
                  closeIfUnchanged: true);
            }
          },
          child: Text("确认".tl),
        ),
      ],
    );
  }
}

void setExplorePages(BuildContext context) {
  showPopUpWidget(App.globalContext!, const SetExplorePages());
}

class SetExplorePages extends StatefulWidget {
  const SetExplorePages({Key? key}) : super(key: key);

  @override
  State<SetExplorePages> createState() => _SetExplorePagesState();
}

class _SetExplorePagesState extends State<SetExplorePages> {
  @override
  void dispose() {
    appdata.updateSettings();
    Future.microtask(() {
      MyApp.updater?.call();
    });
    scrollController.dispose();
    super.dispose();
  }

  Widget buildItem(String i) {
    if(App.isFluent){
      Widget removeButton = Padding(
        padding: const EdgeInsets.only(right: 8),
        child: fluent.IconButton(
            onPressed: () {
              setState(() {
                var config = appdata.appSettings.explorePages;
                config.remove(i);
                appdata.appSettings.explorePages = config;
              });
            },
            icon: const Icon(fluent.FluentIcons.delete)),
      );

      return fluent.ListTile(
        title: Text(i.tl),
        key: Key(i),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            removeButton,
            const Icon(fluent.FluentIcons.drag_object),
          ],
        ),
      );
    }
    Widget removeButton = Padding(
      padding: const EdgeInsets.only(right: 8),
      child: IconButton(
          onPressed: () {
            setState(() {
              var config = appdata.appSettings.explorePages;
              config.remove(i);
              appdata.appSettings.explorePages = config;
            });
          },
          icon: const Icon(Icons.delete)),
    );

    return ListTile(
      title: Text(i.tl),
      key: Key(i),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          removeButton,
          const Icon(Icons.drag_handle),
        ],
      ),
    );
  }

  Widget buildNotShowPageSelector(String i, BuildContext context) {
    if(App.isFluent){
      var widget = fluent.ListTile(title: Text(i.tl), key: Key(i));
      return InkWell(
        child: widget,
        onTap: () {
          App.back(context);
          setState(() {
            appdata.appSettings.explorePages = appdata.appSettings.explorePages
              ..add(i);
          });
        },
      );
    }
    var widget = ListTile(title: Text(i.tl), key: Key(i));
    return InkWell(
      child: widget,
      onTap: () {
        App.back(context);
        setState(() {
          appdata.appSettings.explorePages = appdata.appSettings.explorePages
            ..add(i);
        });
      },
    );
  }

  var reorderWidgetKey = UniqueKey();
  var scrollController = ScrollController();
  final _key = GlobalKey();

  @override
  Widget build(BuildContext context) {
    var notShowPages = <String>[];
    var allPages = <String>[];
    for (var source in ComicSource.sources) {
      for (var page in source.explorePages) {
        allPages.add(page.title);
      }
    }
    for (var i in allPages) {
      if (!appdata.appSettings.explorePages.contains(i)) {
        notShowPages.add(i);
      }
    }

    var tiles =
        appdata.appSettings.explorePages.map((e) => buildItem(e)).toList();

    var view = ReorderableBuilder(
      key: reorderWidgetKey,
      scrollController: scrollController,
      longPressDelay: App.isDesktop
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 500),
      dragChildBoxDecoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        boxShadow: const [
          BoxShadow(
              color: Colors.black12,
              blurRadius: 5,
              offset: Offset(0, 2),
              spreadRadius: 2)
        ],
      ),
      onReorder: (reorderFunc) {
        setState(() {
          appdata.appSettings.explorePages =
              List.from(reorderFunc(appdata.appSettings.explorePages));
        });
      },
      children: tiles,
      builder: (children) {
        return GridView(
          key: _key,
          controller: scrollController,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 1,
            mainAxisExtent: 48,
          ),
          children: children,
        );
      },
    );
    return PopUpWidgetScaffold(
      title: "探索页面".tl,
      tailing: [
        if (notShowPages.isNotEmpty)
          IconButton(
            onPressed: () {
              if (App.isFluent) {
                fluent.showDialog(
                  context: context,
                  builder: (context) {
                    return fluent.ContentDialog(
                      title: const Text("Add"),
                      content: SizedBox(
                        height: 300,
                        child: ListView(
                          children: notShowPages
                              .map((e) => buildNotShowPageSelector(e, context))
                              .toList(),
                        ),
                      ),
                      actions: [
                        fluent.Button(
                          onPressed: () => App.back(context),
                          child: Text("取消".tl),
                        )
                      ],
                    );
                  },
                );
                return;
              }
              showDialog(
                context: context,
                builder: (context) {
                  return SimpleDialog(
                    title: const Text("Add"),
                    children: notShowPages
                        .map((e) => buildNotShowPageSelector(e, context))
                        .toList(),
                  );
                },
              );
            },
            icon: const Icon(Icons.add),
          )
      ],
      body: view,
    );
  }
}

void clearUserData(BuildContext context) {
  if (App.isFluent) {
    fluent.showDialog(
      context: context,
      builder: (context) => fluent.ContentDialog(
        title: Text("警告".tl),
        content: Text("此操作无法撤销, 是否继续?".tl),
        actions: [
          fluent.Button(
              onPressed: () => App.globalBack(), child: Text("取消".tl)),
          fluent.FilledButton(
              onPressed: () async {
                await clearAppdata();
                App.offAll(() => const WelcomePage());
                MyApp.updater?.call();
              },
              child: Text("继续".tl)),
        ],
      ),
    );
    return;
  }
  showDialog(
      context: context,
      builder: (context) => ContentDialog(
            title: "警告".tl,
            content: Text("此操作无法撤销, 是否继续?".tl).paddingHorizontal(16).paddingVertical(8),
            actions: [
              Button.filled(
                  onPressed: () async {
                    await clearAppdata();
                    App.offAll(() => const WelcomePage());
                    MyApp.updater?.call();
                  },
                  child: Text("继续".tl)),
            ],
          ));
}

bool _exportRunning = false;

void exportDataSetting(BuildContext context) {
  void export(bool includeDownloads) async {
    if (_exportRunning) {
      showToast(message: '上次导出仍在处理，请稍候'.tl);
      return;
    }
    _exportRunning = true;
    final status = ValueNotifier<String>('正在整理资料');
    final job = BackupJob((message) => status.value = message);
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (_, text, _) => ContentDialog(
            title: '导出用户数据'.tl,
            dismissible: false,
            content: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 14),
                Text(text),
              ]),
            ),
            actions: [
              if (!job.cancelled && text != '正在保存备份')
                TextButton(onPressed: () {
                  job.cancel();
                  status.value = '正在取消并清理临时文件';
                }, child: Text('取消'.tl)),
            ],
          ),
        ),
      ),
    );
    navigator.push(route);
    try {
      final ok = await runExportData(includeDownloads, job: job);
      showToast(message: ok ? '成功导出'.tl : job.cancelled ? '已取消导出'.tl : job.failure ?? '导出失败'.tl);
    } finally {
      if (route.isActive) navigator.removeRoute(route);
      route.completed.whenComplete(status.dispose);
      _exportRunning = false;
    }
  }

  if (App.isFluent) {
    fluent.showDialog(
        context: context,
        builder: (context) => fluent.ContentDialog(
              title: Text("导出用户数据".tl),
              content: Text("仅导出资料包含账号、设置、历史、收藏、漫画源和评论。本地漫画只保留书库记录，迁移后可能需重新关联。选择「资料和下载」还会打包下载目录中的文件。".tl),
              actions: [
                fluent.Button(
                    onPressed: () => App.globalBack(), child: Text("取消".tl)),
                fluent.Button(
                    onPressed: () {
                      App.globalBack();
                      export(true);
                    },
                    child: Text("资料和下载".tl)),
                fluent.FilledButton(
                    onPressed: () {
                      App.globalBack();
                      export(false);
                    },
                    child: Text("仅导出资料".tl))
              ],
            ));
    return;
  }

  showDialog(
      context: context,
      builder: (context) => ContentDialog(
            title: "导出用户数据".tl,
            content: Text("仅导出资料包含账号、设置、历史、收藏、漫画源和评论。本地漫画只保留书库记录，迁移后可能需重新关联。选择「资料和下载」还会打包下载目录中的文件。".tl).paddingHorizontal(16).paddingVertical(8),
            actions: [
              Button.text(
                  onPressed: () {
                    App.globalBack();
                    export(true);
                  },
                  child: Text("资料和下载".tl)),
              Button.filled(
                  onPressed: () {
                    App.globalBack();
                    export(false);
                  },
                  child: Text("仅导出资料".tl))
            ],
          ));
}

void importDataSetting(BuildContext context) {
  showDialog(
    context: context,
    builder: (dialogContext) => ContentDialog(
      title: "导入 / 迁移用户数据".tl,
      content: Text(
        "${"支持从原版 PicaComic / Pacalini / ccbkv 无损导入设置、账号、历史记录、本地收藏、漫画源与下载数据。".tl}\n"
        "${"导入前将自动体检预览数据清单，并创建本机回滚快照以防意外丢失。".tl}",
      ).paddingHorizontal(16).paddingVertical(8),
      actions: [
        Button.text(
          onPressed: () async {
            Navigator.of(dialogContext).pop();
            final res = await showWebDavMigrationDialog(context);
            if (res != null && res.success) {
              MyApp.updater?.call();
              showToast(message: "成功从 WebDAV 迁移数据".tl);
            }
          },
          child: Text("从 WebDAV 恢复".tl),
        ),
        Button.filled(
          onPressed: () async {
            Navigator.of(dialogContext).pop();
            final res = await runGuidedBackupMigration(context);
            if (res != null && res.success) {
              MyApp.updater?.call();
              showToast(message: "成功导入".tl);
            }
          },
          child: Text("选择本地备份".tl),
        ),
      ],
    ),
  );
}

/// WebDAV 设置提交请求。字段保持旧版拼接格式，不做额外裁剪以免改变已有配置。
class WebDavSettingsRequest {
  const WebDavSettingsRequest({
    required this.url,
    required this.username,
    required this.password,
    required this.path,
    required this.disableSync,
    required this.autoSync,
    required this.upload,
  });

  final String url;
  final String username;
  final String password;
  final String path;
  final String disableSync;
  final bool autoSync;
  final bool upload;

  String get config => '$url;$username;$password;$path';

  bool get shouldDisable => url.trim().isEmpty;
}

class _WebDavSettingsSnapshot {
  const _WebDavSettingsSnapshot({
    required this.config,
    required this.version,
    required this.disableSync,
    required this.autoSync,
  });

  final String config;
  final String version;
  final String disableSync;
  final bool autoSync;
}

abstract class WebDavSettingsBackend {
  String get config;
  set config(String value);

  String get version;
  set version(String value);

  String get disableSync;
  set disableSync(String value);

  bool get autoSync;
  set autoSync(bool value);

  Future<void> save({bool syncData = true});

  Future<void> flush();
}

class AppdataWebDavSettingsBackend implements WebDavSettingsBackend {
  AppdataWebDavSettingsBackend([Appdata? data]) : _data = data ?? appdata;

  final Appdata _data;

  @override
  String get config => _data.appSettings.webDavConfig;

  @override
  set config(String value) => _data.appSettings.webDavConfig = value;

  @override
  String get version => _data.appSettings.webDavVersion;

  @override
  set version(String value) => _data.appSettings.webDavVersion = value;

  @override
  String get disableSync => _data.appSettings.disableSyncFields;

  @override
  set disableSync(String value) => _data.appSettings.disableSyncFields = value;

  @override
  bool get autoSync => _data.autoSyncEnabled;

  @override
  set autoSync(bool value) => _data.setAutoSync(value);

  @override
  Future<void> save({bool syncData = true}) async {
    await _data.updateSettings(syncData);
    await _data.writeImplicitData();
  }

  @override
  Future<void> flush() => _data.flushPendingSettingsWrite();
}

enum WebDavSubmitResult {
  disabled,
  saved,
  success,
  failure,
  cancelled,
  ignored,
}

/// Fluent 与 Material 两套 WebDAV 设置界面共用的提交状态机。
///
/// 提交前先记录旧配置快照；测试失败或取消时回滚内存与落盘配置，只有测试成功
/// 后才提交新配置并开启自动同步。同一实例同时只允许一个提交任务。
class WebDavSettingsSubmitter {
  WebDavSettingsSubmitter({
    required this.backend,
    required this.upload,
    required this.download,
  });

  final WebDavSettingsBackend backend;
  final Future<bool> Function(String config) upload;
  final Future<bool> Function(String config) download;

  bool _submitting = false;
  bool _cancelRequested = false;
  int _generation = 0;
  int? _activeToken;
  _WebDavSettingsSnapshot? _activeSnapshot;

  bool get isSubmitting => _submitting;

  _WebDavSettingsSnapshot _capture() => _WebDavSettingsSnapshot(
        config: backend.config,
        version: backend.version,
        disableSync: backend.disableSync,
        autoSync: backend.autoSync,
      );

  void _restore(_WebDavSettingsSnapshot snapshot) {
    backend.config = snapshot.config;
    backend.version = snapshot.version;
    backend.disableSync = snapshot.disableSync;
    backend.autoSync = snapshot.autoSync;
  }

  Future<void> _persist({required bool syncData}) async {
    await backend.save(syncData: syncData);
    await backend.flush();
  }

  Future<void> _restoreAndPersist(_WebDavSettingsSnapshot snapshot) async {
    _restore(snapshot);
    try {
      await _persist(syncData: false);
    } catch (_) {
      // 回滚时落盘失败不应掩盖原本的失败/取消结果。
    }
  }

  void _applyCandidate(
    WebDavSettingsRequest request,
    _WebDavSettingsSnapshot snapshot,
  ) {
    if (snapshot.config != request.config) {
      backend.version = '0';
    }
    backend.config = request.config;
    backend.disableSync = request.disableSync;
    backend.autoSync = false;
  }

  Future<WebDavSubmitResult> submit(WebDavSettingsRequest request) async {
    if (_submitting) return WebDavSubmitResult.ignored;
    final token = ++_generation;
    _activeToken = token;
    _cancelRequested = false;
    _submitting = true;
    final snapshot = _capture();
    _activeSnapshot = snapshot;
    try {
      if (request.shouldDisable) {
        backend.config = ';;;';
        backend.version = '0';
        backend.autoSync = false;
        await _persist(syncData: true);
        if (token != _generation) {
          await _restoreAndPersist(snapshot);
          return WebDavSubmitResult.cancelled;
        }
        return WebDavSubmitResult.disabled;
      }

      _applyCandidate(request, snapshot);
      if (!request.autoSync) {
        await _persist(syncData: false);
        if (token != _generation) {
          await _restoreAndPersist(snapshot);
          return WebDavSubmitResult.cancelled;
        }
        return WebDavSubmitResult.saved;
      }

      bool ok;
      try {
        ok = request.upload
            ? await upload(request.config)
            : await download(request.config);
      } catch (_) {
        ok = false;
      }

      if (token != _generation) {
        await _restoreAndPersist(snapshot);
        return WebDavSubmitResult.cancelled;
      }
      if (!ok) {
        await _restoreAndPersist(snapshot);
        return WebDavSubmitResult.failure;
      }

      // Webdav 操作成功后可能已写入新版本号，这里保留版本号并提交配置。
      backend.config = request.config;
      backend.disableSync = request.disableSync;
      backend.autoSync = true;
      await _persist(syncData: false);
      if (token != _generation) {
        await _restoreAndPersist(snapshot);
        return WebDavSubmitResult.cancelled;
      }
      return WebDavSubmitResult.success;
    } catch (_) {
      await _restoreAndPersist(snapshot);
      return token != _generation
          ? WebDavSubmitResult.cancelled
          : WebDavSubmitResult.failure;
    } finally {
      if (_activeToken == token) {
        _activeToken = null;
        _activeSnapshot = null;
        _submitting = false;
      }
    }
  }

  /// 关闭对话框或点击取消时调用；在途请求完成后不会提交配置或开启自动同步。
  void cancel() {
    if (!_submitting || _cancelRequested) return;
    _cancelRequested = true;
    _generation++;
    final snapshot = _activeSnapshot;
    if (snapshot != null) {
      _restore(snapshot);
      _persist(syncData: false).catchError((_) {});
    }
  }
}

Future<void> _submitWebDavSettings({
  required BuildContext dialogContext,
  required void Function(bool testing) setTesting,
  required WebDavSettingsSubmitter submitter,
  required WebDavSettingsRequest request,
}) async {
  if (submitter.isSubmitting) return;
  setTesting(true);
  final result = await submitter.submit(request);
  if (!dialogContext.mounted) return;
  if (result == WebDavSubmitResult.failure) {
    setTesting(false);
    showToast(message: '同步失败，请检查网络和云端备份后重试');
  } else if (result == WebDavSubmitResult.disabled ||
      result == WebDavSubmitResult.saved ||
      result == WebDavSubmitResult.success) {
    App.globalBack();
  } else if (result == WebDavSubmitResult.cancelled) {
    setTesting(false);
  }
}

/// WebDAV 设置表单的双平台共享状态与请求构造。
class WebDavSettingsFormController {
  WebDavSettingsFormController({
    required this.submitter,
    String webDavConfig = '',
    String disableSync = '',
    this.autoSync = false,
    this.upload = true,
  }) {
    final configs = _parseWebDavConfig(webDavConfig);
    _hasWebDavConfig = configs.length == 4;
    urlController.text = configs[0];
    usernameController.text = configs[1];
    passwordController.text = configs[2];
    pathController.text = configs[3];
    disableSyncController.text = disableSync;
  }

  final WebDavSettingsSubmitter submitter;
  final urlController = TextEditingController();
  final usernameController = TextEditingController();
  final passwordController = TextEditingController();
  final pathController = TextEditingController();
  final disableSyncController = TextEditingController();
  late final bool _hasWebDavConfig;
  bool autoSync;
  bool upload;
  bool _cancelCalled = false;

  /// 旧版有效配置必须正好由四段组成；多段内容仍按旧版逻辑保留输入但显示“已禁用”。
  bool get hasWebDavConfig => _hasWebDavConfig;

  WebDavSettingsRequest toRequest() => WebDavSettingsRequest(
        url: urlController.text,
        username: usernameController.text,
        password: passwordController.text,
        path: pathController.text,
        disableSync: disableSyncController.text,
        autoSync: autoSync,
        upload: upload,
      );

  /// 关闭弹窗、取消按钮和提交结束共用；同一次弹窗生命周期只通知一次。
  void cancel() {
    if (_cancelCalled) return;
    _cancelCalled = true;
    submitter.cancel();
  }

  void cancelAndBack() {
    cancel();
    App.globalBack();
  }

  void dispose() {
    urlController.dispose();
    usernameController.dispose();
    passwordController.dispose();
    pathController.dispose();
    disableSyncController.dispose();
  }
}

List<String> _parseWebDavConfig(String raw) {
  var configs = ["", "", "", ""];
  if (raw != "") {
    final parts = raw.split(';');
    if (parts.length >= 4) configs = parts;
  }
  return configs;
}

void _showWebDavDisableSyncFieldsHelp(BuildContext context) {
  showDialog(
    context: context,
    builder: (_) => AlertDialog(
      title: Text("跳过同步字段".tl),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("同步数据时跳过某些设置字段，这意味着这些字段不会被上传/覆盖。".tl),
        ],
      ),
    ),
  );
}

Widget _buildWebDavSubmitButtonChild(bool isTesting) => isTesting
    ? const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
      )
    : Text("继续".tl);

Widget _buildWebDavAutoSyncHint(bool autoSync, Color backgroundColor) =>
    AnimatedSize(
      duration: const Duration(milliseconds: 200),
      child: autoSync
          ? Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: backgroundColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, size: 20),
                  const SizedBox(width: 8),
                  Expanded(child: Text("操作成功后，应用将自动与服务器同步数据。".tl)),
                ],
              ),
            )
          : const SizedBox.shrink(),
    );

Widget _buildWebDavConfigStatusHint({
  required bool hasWebDavConfig,
  required EdgeInsets padding,
}) {
  return Padding(
    padding: padding,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.info_outline, size: 20),
        const SizedBox(width: 4),
        Text((hasWebDavConfig ? "将URL留空以禁用同步" : "已禁用").tl),
      ],
    ),
  );
}

Widget _buildWebDavSettingsDialog(
  BuildContext context,
  StateSetter setState,
  WebDavSettingsFormController form,
  bool isTesting,
  VoidCallback onSubmit,
) {
  final fluentUi = App.isFluent;
  final fields = <(TextEditingController, String, String?, bool)>[
    (
      form.urlController,
      "URL",
      fluentUi
          ? "A valid WebDav directory URL"
          : "A valid WebDav directory URL".tl,
      false,
    ),
    (form.usernameController, "用户名".tl, null, false),
    (form.passwordController, "密码".tl, null, true),
    (form.pathController, "储存路径".tl, "请确保路径存在".tl, false),
    (
      form.disableSyncController,
      "跳过同步字段(可选)".tl,
      "field0, field1, field2, ...",
      false,
    ),
  ];
  final content = SingleChildScrollView(
    child: Column(
      mainAxisSize: fluentUi ? MainAxisSize.min : MainAxisSize.max,
      children: [
        for (final (controller, label, placeholder, obscureText) in fields) ...[
          if (fluentUi)
            fluent.TextBox(
              controller: controller,
              obscureText: obscureText,
              placeholder: placeholder,
              prefix: Padding(
                padding: const EdgeInsets.only(left: 8.0),
                child: Text(label),
              ),
              suffix: identical(controller, form.disableSyncController)
                  ? IconButton(
                      icon: const Icon(Icons.help_outline, size: 16),
                      onPressed: () =>
                          _showWebDavDisableSyncFieldsHelp(context),
                    )
                  : null,
            )
          else
            TextField(
              controller: controller,
              obscureText: obscureText,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                label: Text(label),
                hintText: placeholder,
                suffixIcon: identical(controller, form.disableSyncController)
                    ? IconButton(
                        icon: const Icon(Icons.help_outline),
                        onPressed: () =>
                            _showWebDavDisableSyncFieldsHelp(context),
                      )
                    : null,
              ),
            ),
          const SizedBox(height: 8),
        ],
        if (fluentUi)
          Row(
            children: [
              const Icon(Icons.sync, size: 20),
              const SizedBox(width: 8),
              Text("自动同步数据".tl),
              const Spacer(),
              fluent.ToggleSwitch(
                checked: form.autoSync,
                onChanged: (value) =>
                    setState(() => form.autoSync = value),
              ),
            ],
          )
        else
          ListTile(
            leading: const Icon(Icons.sync),
            title: Text("自动同步数据".tl),
            contentPadding: EdgeInsets.zero,
            trailing: AdaptiveSwitch(
              value: form.autoSync,
              onChanged: (value) =>
                  setState(() => form.autoSync = value),
            ),
          ),
        const SizedBox(height: 8),
        if (fluentUi)
          Row(
            children: [
              Text("操作:".tl),
              const SizedBox(width: 8),
              fluent.RadioButton(
                checked: form.upload,
                content: Text("上传数据".tl),
                onChanged: (i) => setState(() => form.upload = true),
              ),
              const SizedBox(width: 16),
              fluent.RadioButton(
                checked: !form.upload,
                content: Text("下载数据".tl),
                onChanged: (i) => setState(() => form.upload = false),
              ),
            ],
          )
        else
          RadioGroup<bool>(
            groupValue: form.upload,
            onChanged: (value) => setState(() => form.upload = value!),
            child: Row(
              children: [
                Text("操作:".tl),
                const Radio<bool>(value: true),
                Text("上传数据".tl),
                const Radio<bool>(value: false),
                Text("下载数据".tl),
              ],
            ),
          ),
        const SizedBox(height: 8),
        _buildWebDavAutoSyncHint(
          form.autoSync,
          fluentUi
              ? fluent.FluentTheme.of(context).accentColor.lightest
              : Theme.of(context).colorScheme.primaryContainer,
        ),
        const SizedBox(height: 8),
        if (!fluentUi) ...[
          Center(
            child: FilledButton(
              onPressed: isTesting ? null : onSubmit,
              child: _buildWebDavSubmitButtonChild(isTesting),
            ),
          ),
        ],
        _buildWebDavConfigStatusHint(
          hasWebDavConfig: form.hasWebDavConfig,
          padding: fluentUi
              ? const EdgeInsets.fromLTRB(0, 4, 0, 4)
              : const EdgeInsets.fromLTRB(0, 10, 0, 10),
        ),
      ],
    ),
  );
  if (!fluentUi) {
    return ContentDialog(title: "Webdav", content: content).paddingHorizontal(12);
  }
  return fluent.ContentDialog(
    title: const Text("Webdav"),
    content: content,
    actions: [
      fluent.FilledButton(
        onPressed: isTesting ? null : onSubmit,
        child: _buildWebDavSubmitButtonChild(isTesting),
      ),
      fluent.Button(
        onPressed: () => form.cancelAndBack(),
        child: Text("取消".tl),
      ),
    ],
  ).paddingHorizontal(12);
}

class _WebDavSettingsDialog extends StatefulWidget {
  const _WebDavSettingsDialog({required this.form});

  final WebDavSettingsFormController form;

  @override
  State<_WebDavSettingsDialog> createState() => _WebDavSettingsDialogState();
}

class _WebDavSettingsDialogState extends State<_WebDavSettingsDialog> {
  bool _isTesting = false;

  WebDavSettingsFormController get form => widget.form;

  Future<void> _submit() async {
    if (_isTesting) return;
    await _submitWebDavSettings(
      dialogContext: context,
      setTesting: (testing) {
        if (mounted) setState(() => _isTesting = testing);
      },
      submitter: form.submitter,
      request: form.toRequest(),
    );
  }

  @override
  void dispose() {
    form.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _buildWebDavSettingsDialog(
      context,
      setState,
      form,
      _isTesting,
      _submit,
    );
  }
}

/// 打开 WebDAV 设置弹窗；Fluent/Material 仅替换外层控件，状态与提交逻辑共用。
void showWebDavSettingsDialog(
  BuildContext context,
  WebDavSettingsFormController form,
) {
  if (App.isFluent) {
    fluent.showDialog(
      context: context,
      builder: (_) => _WebDavSettingsDialog(form: form),
    ).whenComplete(form.cancel);
    return;
  }
  showDialog(
    context: context,
    useSafeArea: false,
    builder: (_) => _WebDavSettingsDialog(form: form),
  ).whenComplete(form.cancel);
}

void syncDataSettings(BuildContext context) {
  final form = WebDavSettingsFormController(
    submitter: WebDavSettingsSubmitter(
      backend: AppdataWebDavSettingsBackend(),
      upload: (config) => Webdav.uploadData(config),
      download: (config) => Webdav.downloadData(config),
    ),
    webDavConfig: appdata.appSettings.webDavConfig,
    disableSync: appdata.appSettings.disableSyncFields,
    autoSync: appdata.autoSyncEnabled,
  );
  showWebDavSettingsDialog(context, form);
}

void setCacheLimit() {
  if (App.isFluent) {
    fluent.showDialog(
      context: App.globalContext!,
      builder: (_) => const _CacheLimitDialog(fluent: true),
    );
    return;
  }
  showDialog(
    context: App.globalContext!,
    useSafeArea: false,
    builder: (_) => const _CacheLimitDialog(fluent: false),
  );
}

/// 缓存限制弹窗。输入控制器与焦点节点由 State 持有，退场动画结束、
/// 路由真正卸载后才释放，避免弹窗重建泄漏或在动画期间提前释放。
class _CacheLimitDialog extends StatefulWidget {
  const _CacheLimitDialog({required this.fluent});

  final bool fluent;

  @override
  State<_CacheLimitDialog> createState() => _CacheLimitDialogState();
}

class _CacheLimitDialogState extends State<_CacheLimitDialog> {
  static const int minSize = 16;
  late int size;
  bool isValid = true;
  late final FocusNode focusNode;
  late final TextEditingController controller;

  @override
  void initState() {
    super.initState();
    size = appdata.appSettings.cacheLimit;
    focusNode = FocusNode();
    controller = TextEditingController(text: size.toString());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    focusNode.dispose();
    controller.dispose();
    super.dispose();
  }

  void _onChanged(String s) {
    size = int.tryParse(s) ?? 500;
    setState(() {
      isValid = size >= minSize;
    });
  }

  void _confirm() {
    if (size < minSize) {
      setState(() {
        isValid = false;
      });
      return;
    }
    appdata.appSettings.cacheLimit = size;
    appdata.writeData();
    CacheManager().setLimitSize(size);
    App.globalBack();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.fluent) {
      return fluent.ContentDialog(
        title: Text("设置缓存限制".tl),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            fluent.InfoLabel(
              label: "缓存大小".tl,
              child: fluent.TextBox(
                focusNode: focusNode,
                controller: controller,
                keyboardType: TextInputType.number,
                onChanged: _onChanged,
                suffix: const Text("MB"),
                placeholder: isValid ? null : "${"不能小于".tl} $minSize MB",
                foregroundDecoration: isValid
                    ? null
                    : WidgetStatePropertyAll(BoxDecoration(
                        border: Border.all(color: Colors.red),
                      )),
              ),
            ).paddingHorizontal(16),
          ],
        ),
        actions: [
          fluent.Button(
            onPressed: () => App.globalBack(),
            child: Text("取消".tl),
          ),
          fluent.FilledButton(
            onPressed: _confirm,
            child: Text("确认".tl),
          ),
        ],
      );
    }
    return ContentDialog(
      title: "设置缓存限制".tl,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            focusNode: focusNode,
            controller: controller,
            keyboardType: TextInputType.number,
            onChanged: _onChanged,
            decoration: InputDecoration(
              border: OutlineInputBorder(
                borderSide:
                    BorderSide(color: isValid ? Colors.grey : Colors.red),
              ),
              suffix: const Text("MB"),
              errorText: isValid ? null : "${"不能小于".tl} $minSize MB",
            ),
          ).paddingHorizontal(16),
        ],
      ),
      actions: [
        Button.filled(
          onPressed: _confirm,
          child: Text("确认".tl),
        ),
      ],
    );
  }
}
