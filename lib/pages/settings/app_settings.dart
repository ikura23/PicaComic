part of pica_settings;

void findUpdate(BuildContext context) {
  AutoUpdater().manualCheckForUpdates();
}

class ProxyController extends StateController {
  bool value = appdata.settings[8] == "0";
  late var controller =
      TextEditingController(text: value ? "" : appdata.settings[8]);
}

void setProxy(BuildContext context) {
  if (App.isFluent) {
    fluent.showDialog(
      context: context,
      builder: (dialogContext) {
        return StateBuilder(
            init: ProxyController(),
            builder: (controller) {
              return fluent.ContentDialog(
                title: Text("设置代理".tl),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    fluent.ListTile(
                      title: Text("使用系统代理".tl),
                      trailing: fluent.ToggleSwitch(
                        checked: controller.value,
                        onChanged: (value) {
                          if (value == true) {
                            controller.controller.text = "";
                          }
                          controller.value = !controller.value;
                          controller.update();
                        },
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
                      onPressed: () {
                        if (controller.value) {
                          appdata.settings[8] = "0";
                          appdata.writeData();
                          setNetworkProxy();
                          App.globalBack();
                        } else {
                          appdata.settings[8] = controller.controller.text;
                          appdata.writeData();
                          setNetworkProxy();
                          App.globalBack();
                        }
                      },
                      child: Text("确认".tl)),
                  fluent.Button(
                    onPressed: () => App.globalBack(),
                    child: Text("取消".tl),
                  )
                ],
              );
            });
      });
    return;
  }
  showDialog(
      context: context,
      builder: (dialogContext) {
        return StateBuilder(
            init: ProxyController(),
            builder: (controller) {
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
                      onChanged: (value) {
                        if (value == true) {
                          controller.controller.text = "";
                        }
                        controller.value = !controller.value;
                        controller.update();
                      },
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
                        onPressed: () {
                          if (controller.value) {
                            appdata.settings[8] = "0";
                            appdata.writeData();
                            setNetworkProxy();
                            App.globalBack();
                          } else {
                            appdata.settings[8] = controller.controller.text;
                            appdata.writeData();
                            setNetworkProxy();
                            App.globalBack();
                          }
                        },
                        child: Text("确认".tl)),
                  )
                ],
              );
            });
      });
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
  String current = appdata.settings[22];

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
  bool transform = true;

  @override
  Widget build(BuildContext context) {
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
                        child: Text("如需还原之前的下载, 将路径填写为下载数据的位置, 并取消勾选转移数据".tl),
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
            onPressed: () async {
              if (controller.text == appdata.settings[22]) return;
              var directory = Directory(controller.text);
              if (directory.existsSync() || controller.text == "") {
                if (transform) {
                  showToast(message: "正在复制文件".tl);
                  await Future.delayed(const Duration(milliseconds: 200));
                }
                var res = await downloadManager.updatePath(controller.text,
                    transform: transform);
                if (res == "ok") {
                  hideAllMessages();
                  if (context.mounted) {
                    context.pop();
                  }
                  showToast(message: "更新成功".tl);
                  appdata.updateSettings();
                } else {
                  showToast(message: res);
                }
              } else {
                showToast(message: "目录不存在".tl);
              }
            },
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
                            child: Text("如需还原之前的下载, 将路径填写为下载数据的位置, 并取消勾选转移数据".tl),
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
                              child: Text("如需还原之前的下载, 将路径填写为下载数据的位置, 并取消勾选转移数据".tl),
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
              if (controller.text == appdata.settings[22]) return;
              var directory = Directory(controller.text);
              if (directory.existsSync() || controller.text == "") {
                if (transform) {
                  showToast(message: "正在复制文件".tl);
                  await Future.delayed(const Duration(milliseconds: 200));
                }
                var res = await downloadManager.updatePath(controller.text,
                    transform: transform);
                if (res == "ok") {
                  hideAllMessages();
                  if (context.mounted) {
                    context.pop();
                  }
                  showToast(message: "更新成功".tl);
                  appdata.updateSettings();
                } else {
                  showToast(message: res);
                }
              } else {
                showToast(message: "目录不存在".tl);
              }
            } else {
              if (appdata.settings[22] != current) {
                if (transform) {
                  showToast(message: "正在复制文件".tl);
                  await Future.delayed(const Duration(milliseconds: 200));
                }
                var res = await downloadManager.updatePath(current,
                    transform: transform);
                if (res == "ok") {
                  App.globalBack();
                  showToast(message: "更新成功".tl);
                  appdata.updateSettings();
                } else {
                  showToast(message: res);
                }
              } else {
                App.globalBack();
              }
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

void exportDataSetting(BuildContext context) {
  void export(bool includeDownloads) async {
    var dialog = showLoadingDialog(context, allowCancel: false);
    var res = await runExportData(includeDownloads);
    if (context.mounted) {
      if (res) {
        dialog.close();
        showToast(message: "成功导出".tl);
      } else {
        dialog.close();
        showToast(message: "导出失败".tl);
      }
    }
  }

  if (App.isFluent) {
    fluent.showDialog(
        context: context,
        builder: (context) => fluent.ContentDialog(
              title: Text("导出用户数据".tl),
              content: Text("将导出设置, 账号, 历史记录, 下载内容, 本地收藏, 本地漫画文件夹, 漫画评论, 章节评论等数据".tl),
              actions: [
                fluent.Button(
                    onPressed: () => App.globalBack(), child: Text("取消".tl)),
                fluent.Button(
                    onPressed: () {
                      App.globalBack();
                      export(false);
                    },
                    child: Text("导出不含下载的数据".tl)),
                fluent.FilledButton(
                    onPressed: () {
                      App.globalBack();
                      export(true);
                    },
                    child: Text("导出所有数据".tl))
              ],
            ));
    return;
  }

  showDialog(
      context: context,
      builder: (context) => ContentDialog(
            title: "导出用户数据".tl,
            content: Text("将导出设置, 账号, 历史记录, 下载内容, 本地收藏, 本地漫画文件夹, 漫画评论, 章节评论等数据".tl).paddingHorizontal(16).paddingVertical(8),
            actions: [
              Button.text(
                  onPressed: () {
                    App.globalBack();
                    export(false);
                  },
                  child: Text("导出不含下载的数据".tl)),
              Button.filled(
                  onPressed: () {
                    App.globalBack();
                    export(true);
                  },
                  child: Text("导出所有数据".tl))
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
  String get config => _data.settings[45];

  @override
  set config(String value) => _data.settings[45] = value;

  @override
  String get version => _data.settings[46];

  @override
  set version(String value) => _data.settings[46] = value;

  @override
  String get disableSync => _data.settings[100];

  @override
  set disableSync(String value) => _data.settings[100] = value;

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

void syncDataSettings(BuildContext context) {
  var configs = ["", "", "", ""];
  if (appdata.settings[45] != "") {
    final parts = appdata.settings[45].split(';');
    if (parts.length >= 4) configs = parts;
  }
  String url = configs[0];
  String username = configs[1];
  String pwd = configs[2];
  String path = configs[3];
  String disableSync = appdata.settings[100];
  bool autoSync = appdata.autoSyncEnabled;
  bool upload = true;
  bool isTesting = false;
  final submitter = WebDavSettingsSubmitter(
    backend: AppdataWebDavSettingsBackend(),
    upload: (config) => Webdav.uploadData(config),
    download: (config) => Webdav.downloadData(config),
  );

  if (App.isFluent) {
    fluent.showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => fluent.ContentDialog(
          title: const Text("Webdav"),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                fluent.TextBox(
                    onChanged: (s) => url = s,
                    controller: TextEditingController(text: url),
                    placeholder: "A valid WebDav directory URL",
                    prefix: const Padding(
                      padding: EdgeInsets.only(left: 8.0),
                      child: Text("URL"),
                    )),
                const SizedBox(height: 8),
                fluent.TextBox(
                    onChanged: (s) => username = s,
                    controller: TextEditingController(text: username),
                    prefix: Padding(
                      padding: const EdgeInsets.only(left: 8.0),
                      child: Text("用户名".tl),
                    )),
                const SizedBox(height: 8),
                fluent.TextBox(
                    onChanged: (s) => pwd = s,
                    controller: TextEditingController(text: pwd),
                    obscureText: true,
                    prefix: Padding(
                      padding: const EdgeInsets.only(left: 8.0),
                      child: Text("密码".tl),
                    )),
                const SizedBox(height: 8),
                fluent.TextBox(
                    onChanged: (s) => path = s,
                    controller: TextEditingController(text: path),
                    prefix: Padding(
                      padding: const EdgeInsets.only(left: 8.0),
                      child: Text("储存路径".tl),
                    ),
                    placeholder: "请确保路径存在".tl),
                const SizedBox(height: 8),
                fluent.TextBox(
                    onChanged: (s) => disableSync = s,
                    controller: TextEditingController(text: disableSync),
                    prefix: Padding(
                      padding: const EdgeInsets.only(left: 8.0),
                      child: Text("跳过同步字段(可选)".tl),
                    ),
                    placeholder: "field0, field1, field2, ...",
                    suffix: IconButton(
                      icon: const Icon(Icons.help_outline, size: 16),
                      onPressed: () {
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
                      },
                    )),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(Icons.sync, size: 20),
                    const SizedBox(width: 8),
                    Text("自动同步数据".tl),
                    const Spacer(),
                    fluent.ToggleSwitch(
                      checked: autoSync,
                      onChanged: (v) {
                        setState(() {
                          autoSync = v;
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text("操作:".tl),
                    const SizedBox(width: 8),
                    fluent.RadioButton(
                        checked: upload,
                        content: Text("上传数据".tl),
                        onChanged: (i) => setState(() => upload = true)),
                    const SizedBox(width: 16),
                    fluent.RadioButton(
                        checked: !upload,
                        content: Text("下载数据".tl),
                        onChanged: (i) => setState(() => upload = false)),
                  ],
                ),
                const SizedBox(height: 8),
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  child: autoSync
                      ? Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: fluent.FluentTheme.of(context)
                                .accentColor
                                .lightest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.info_outline, size: 20),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text("操作成功后，应用将自动与服务器同步数据。".tl),
                              ),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.info_outline, size: 20),
                      const SizedBox(width: 4),
                      if (configs.length == 4)
                        Text("将URL留空以禁用同步".tl)
                      else
                        Text("已禁用".tl)
                    ],
                  ),
                )
              ],
            ),
          ),
          actions: [
            fluent.FilledButton(
              onPressed: isTesting
                  ? null
                  : () => _submitWebDavSettings(
                        dialogContext: context,
                        setTesting: (value) =>
                            setState(() => isTesting = value),
                        submitter: submitter,
                        request: WebDavSettingsRequest(
                          url: url,
                          username: username,
                          password: pwd,
                          path: path,
                          disableSync: disableSync,
                          autoSync: autoSync,
                          upload: upload,
                        ),
                      ),
              child: isTesting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ))
                  : Text("继续".tl),
            ),
            fluent.Button(
              onPressed: () {
                submitter.cancel();
                App.globalBack();
              },
              child: Text("取消".tl),
            )
          ],
        ).paddingHorizontal(12),
      ),
    ).whenComplete(submitter.cancel);
    return;
  }

  showDialog(
    context: context,
    useSafeArea: false,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => ContentDialog(
        title: "Webdav",
        content: SingleChildScrollView(
          child: Column(
            children: [
              TextField(
                  onChanged: (s) => url = s,
                  controller: TextEditingController(text: url),
                  decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      label: const Text("URL"),
                      hintText: "A valid WebDav directory URL".tl)),
              const SizedBox(height: 8),
              TextField(
                  onChanged: (s) => username = s,
                  controller: TextEditingController(text: username),
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    label: Text("用户名".tl),
                  )),
              const SizedBox(height: 8),
              TextField(
                  onChanged: (s) => pwd = s,
                  controller: TextEditingController(text: pwd),
                  obscureText: true,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    label: Text("密码".tl),
                  )),
              const SizedBox(height: 8),
              TextField(
                  onChanged: (s) => path = s,
                  controller: TextEditingController(text: path),
                  decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      label: Text("储存路径".tl),
                      hintText: "请确保路径存在".tl)),
              const SizedBox(height: 8),
              TextField(
                  onChanged: (s) => disableSync = s,
                  controller: TextEditingController(text: disableSync),
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    label: Text("跳过同步字段(可选)".tl),
                    hintText: "field0, field1, field2, ...",
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.help_outline),
                      onPressed: () {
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
                      },
                    ),
                  )),
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Icons.sync),
                title: Text("自动同步数据".tl),
                contentPadding: EdgeInsets.zero,
                trailing: AdaptiveSwitch(
                  value: autoSync,
                  onChanged: (v) {
                    setState(() {
                      autoSync = v;
                    });
                  },
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<bool>(
                groupValue: upload,
                onChanged: (value) => setState(() => upload = value!),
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
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                child: autoSync
                    ? Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.info_outline, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text("操作成功后，应用将自动与服务器同步数据。".tl),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              const SizedBox(height: 8),
              Center(
                child: FilledButton(
                  onPressed: isTesting
                      ? null
                      : () => _submitWebDavSettings(
                            dialogContext: context,
                            setTesting: (value) =>
                                setState(() => isTesting = value),
                            submitter: submitter,
                            request: WebDavSettingsRequest(
                              url: url,
                              username: username,
                              password: pwd,
                              path: path,
                              disableSync: disableSync,
                              autoSync: autoSync,
                              upload: upload,
                            ),
                          ),
                  child: isTesting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ))
                      : Text("继续".tl),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 10, 0, 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.info_outline, size: 20),
                    const SizedBox(width: 4),
                    if (configs.length == 4)
                      Text("将URL留空以禁用同步".tl)
                    else
                      Text("已禁用".tl)
                  ],
                ),
              )
            ],
          ).paddingHorizontal(12),
        ),
      ),
    ),
  ).whenComplete(submitter.cancel);
}

void setCacheLimit() {
  int size = appdata.appSettings.cacheLimit;
  const minSize = 16;
  bool isValid = true;
  final FocusNode focusNode = FocusNode();
  final TextEditingController controller =
      TextEditingController(text: size.toString());
  if (App.isFluent) {
    fluent.showDialog(
      context: App.globalContext!,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          focusNode.requestFocus();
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
                    onChanged: (s) {
                      size = int.tryParse(s) ?? 500;
                      setState(() {
                        isValid = size < minSize ? false : true;
                      });
                    },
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
                child: Text("确认".tl),
                onPressed: () {
                  if (size < minSize) {
                    setState(() {
                      isValid = false;
                    });
                    return;
                  } else {
                    appdata.appSettings.cacheLimit = size;
                    appdata.writeData();
                    CacheManager().setLimitSize(size);
                    App.globalBack();
                  }
                },
              ),
            ],
          );
        },
      ),
    );
    return;
  }
  showDialog(
    context: App.globalContext!,
    useSafeArea: false,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        focusNode.requestFocus();
        return ContentDialog(
          title: "设置缓存限制".tl,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                focusNode: focusNode,
                controller: controller,
                keyboardType: TextInputType.number,
                onChanged: (s) {
                  size = int.tryParse(s) ?? 500;
                  setState(() {
                    isValid = size < minSize ? false : true;
                  });
                },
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
              child: Text("确认".tl),
              onPressed: () {
                if (size < minSize) {
                  setState(() {
                    isValid = false;
                  });
                  return;
                } else {
                  appdata.appSettings.cacheLimit = size;
                  appdata.writeData();
                  CacheManager().setLimitSize(size);
                  App.globalBack();
                }
              },
            ),
          ],
        );
      },
    ),
  );
}
