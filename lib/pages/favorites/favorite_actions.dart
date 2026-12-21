part of 'favorites_page.dart';

/// Open a dialog to create a new favorite folder.
Future<void> newFolder() async {
  return showDialog(
      context: App.globalContext!,
      builder: (context) => const _NewFolderDialog());
}

class _NewFolderDialog extends StatefulWidget {
  const _NewFolderDialog();

  @override
  State<_NewFolderDialog> createState() => _NewFolderDialogState();
}

class _NewFolderDialogState extends State<_NewFolderDialog> {
  final controller = TextEditingController();
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "新建收藏夹".tl,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: controller,
            decoration: InputDecoration(
              hintText: "名称".tl,
              errorText: error,
            ),
            onChanged: (s) {
              if (error != null) {
                setState(() {
                  error = null;
                });
              }
            },
          ),
        ],
      ).paddingHorizontal(16),
      actions: [
        TextButton(
          child: Text("从文件导入".tl),
          onPressed: () async {
            var data = await getDataFromUserSelectedFile(["json"]);
            if (!context.mounted) return;
            if (data == null) return;
            try {
              var (err, msg) = LocalFavoritesManager().loadFolderData(data);
              if (err) {
                showToast(message: msg);
                return;
              }
            } catch (e) {
              showToast(message: "导入失败".tl);
              return;
            }
            Navigator.of(context).pop();
          },
        ).paddingRight(4),
        TextButton(
          child: Text("从网络导入".tl),
          onPressed: () async {
            Navigator.of(context).pop();
            await Future.delayed(const Duration(milliseconds: 200));
            networkToLocal();
          },
        ).paddingRight(4),
        FilledButton(
          onPressed: () {
            var e = validateFolderName(controller.text);
            if (e != null) {
              setState(() {
                error = e;
              });
            } else {
              try {
                LocalFavoritesManager().createFolder(controller.text);
                Navigator.of(context).pop();
              } catch (e) {
                setState(() {
                  error = e.toString();
                });
              }
            }
          },
          child: Text("创建".tl),
        ),
      ],
    );
  }
}

String? validateFolderName(String newFolderName) {
  var folders = LocalFavoritesManager().folderNames;
  if (newFolderName.isEmpty) {
    return "Folder name cannot be empty".tl;
  } else if (newFolderName.contains('"')) {
    return "文件夹名称不能包含英文双引号".tl;
  } else if (newFolderName.length > 50) {
    return "Folder name is too long".tl;
  } else if (folders.contains(newFolderName)) {
    return "Folder already exists".tl;
  }
  return null;
}

Future<void> sortFolders({VoidCallback? onReorder}) async {
  var folders = LocalFavoritesManager().folderNames;

  await showDialog(
    context: App.globalContext!,
    builder: (context) {
      return StatefulBuilder(builder: (context, setState) {
        return AlertDialog(
          title: Row(
            children: [
              Text("排序".tl),
              const Spacer(),
              Tooltip(
                message: "帮助".tl,
                child: IconButton(
                  icon: const Icon(Icons.help_outline),
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: Text("重新排序".tl),
                        content: Text("长按并拖动以重新排序。".tl),
                        actions: [
                          FilledButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: Text("确定".tl),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          contentPadding: EdgeInsets.zero,
          content: SizedBox(
            width: 300,
            height: 400,
            child: ReorderableListView.builder(
              padding: EdgeInsets.zero,
              onReorderItem: (oldIndex, newIndex) {
                setState(() {
                  var item = folders.removeAt(oldIndex);
                  folders.insert(newIndex, item);
                });
                // 立即保存排序結果
                LocalFavoritesManager().updateOrder(
                  {for (var i = 0; i < folders.length; i++) folders[i]: i},
                );
                // 通知外部更新UI
                onReorder?.call();
              },
              itemCount: folders.length,
              itemBuilder: (context, index) {
                return ReorderableDelayedDragStartListener(
                  key: ValueKey(folders[index]),
                  index: index,
                  child: Container(
                    width: double.infinity,
                    color: Colors.transparent,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(folders[index]),
                        ),
                        const Icon(Icons.drag_handle),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
              },
              child: Text("取消".tl),
            ),
            FilledButton(
              onPressed: () {
                Navigator.of(context).pop();
              },
              child: Text("确认".tl),
            ),
          ],
        );
      });
    },
  );
}

Future<void> importNetworkFolder(
  String source,
  int updatePageNum,
  String? folder,
  String? folderID,
) async {
  var comicSource = ComicSource.find(source);
  if (comicSource == null || comicSource.isBuiltIn) {
    showToast(message: "请先添加对应漫画源".tl);
    return;
  }
  if (comicSource.favoriteData == null) {
    showToast(message: "漫画源不支持网络收藏".tl);
    return;
  }
  if (folder != null && folder.isEmpty) {
    folder = null;
  }
  var resultName = folder ?? comicSource.name;
  var exists = LocalFavoritesManager().folderNames.contains(resultName);
  if (exists) {
    // Check if linked to same network folder
    var syncs = LocalFavoritesManager().folderSync;
    var existingSync = syncs.firstWhereOrNull(
      (s) => s.folderName == resultName && s.key == source,
    );
    if (existingSync == null || 
        existingSync.syncDataObj['folderId'] != folderID) {
      showToast(message: "Folder already exists".tl);
      return;
    }
  }
  if (!exists) {
    LocalFavoritesManager().createFolder(resultName);
    LocalFavoritesManager().insertFolderSync(
      FolderSync(resultName, source, jsonEncode({'folderId': folderID ?? ''})),
    );
  }
  
  var current = 0;
  int receivedComics = 0;
  int requestCount = 0;
  var isFinished = false;
  List<FavoriteItem> comics = [];
  String? next;
  
  Future<void> fetchNext() async {
    var retry = 3;
    while (updatePageNum > requestCount && !isFinished) {
      try {
        if (comicSource.favoriteData?.loadComic != null) {
          next ??= '1';
          var page = int.parse(next!);
          var res = await comicSource.favoriteData!.loadComic(page, folderID);
          var count = 0;
          receivedComics += res.data.length;
          for (var c in res.data) {
            if (!LocalFavoritesManager().comicExists(
                resultName, c.id, comicSource.key.hashCode)) {
              count++;
              comics.add(FavoriteItem(
                target: c.id,
                name: c.title,
                coverPath: c.cover,
                type: FavoriteType(comicSource.key.hashCode),
                author: c.subTitle,
                tags: c.tags,
              ));
            }
          }
          requestCount++;
          current += count;
          if (res.data.isEmpty || res.subData == page) {
            isFinished = true;
            next = null;
          } else {
            next = (page + 1).toString();
          }
        } else {
          throw "Unsupported source";
        }
        return;
      } catch (e) {
        retry--;
        if (retry == 0) {
          rethrow;
        }
        continue;
      }
    }
    isFinished = true;
  }

  bool isCanceled = false;
  String? errorMsg;
  bool isErrored() => errorMsg != null;

  void Function()? updateDialog;
  void Function()? closeDialog;

  showDialog(
    context: App.globalContext!,
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setState) {
          updateDialog = () => setState(() {});
          closeDialog = () => Navigator.pop(context);
          return ContentDialog(
            title: isFinished
                ? "Finished".tl
                : isErrored()
                    ? "Error".tl
                    : "Importing".tl,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: isFinished ? 1 : null,
                ),
                const SizedBox(height: 4),
                Text("Imported @a comics, loaded @b pages, received @c comics"
                    .tlParams({
                  "a": current.toString(),
                  "b": requestCount.toString(),
                  "c": receivedComics.toString(),
                })),
                const SizedBox(height: 4),
                if (isErrored()) Text("Error: $errorMsg"),
              ],
            ).paddingHorizontal(16),
            actions: [
              Button.filled(
                color: (isFinished || isErrored())
                    ? null
                    : Theme.of(context).colorScheme.error,
                onPressed: () {
                  isCanceled = true;
                  Navigator.of(context).pop();
                },
                child: (isFinished || isErrored())
                    ? Text("OK".tl)
                    : Text("Cancel".tl),
              ),
            ],
          );
        },
      );
    },
  ).then((_) {
    isCanceled = true;
  });

  while (!isFinished && !isCanceled) {
    try {
      await fetchNext();
      updateDialog?.call();
    } catch (e) {
      errorMsg = e.toString();
      updateDialog?.call();
      break;
    }
  }
  try {
    for (var c in comics) {
      LocalFavoritesManager().addComic(resultName, c);
    }
    await Future.delayed(const Duration(milliseconds: 500));
    closeDialog?.call();
  } catch (e, stackTrace) {
    LogManager.addLog(LogLevel.error, "Import", "$e\n$stackTrace");
  }
}
