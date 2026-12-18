import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/account_restore.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/translations.dart';

/// 引导式本地备份迁移流程：
/// 选文件（可选） -> 毫秒级备份体检预览 -> 确认后带回滚快照无损导入 -> 返回详细结果。
Future<MigrationImportResult?> runGuidedBackupMigration(
  BuildContext context, {
  String? filePath,
  String? webDavConfigToSave,
}) async {
  var targetPath = filePath;
  if (targetPath == null) {
    targetPath = await pickBackupFilePath();
    if (targetPath == null || !context.mounted) {
      return null;
    }
  }

  final inspectDialog = showLoadingDialog(
    context,
    barrierDismissible: false,
    allowCancel: false,
    message: '正在体检备份文件...'.tl,
  );
  final inspection = await inspectBackupFile(targetPath);
  inspectDialog.close();
  if (!context.mounted) return null;

  if (!inspection.isValid) {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('无法识别备份文件'.tl),
        content: Text(inspection.errorMessage ?? '该备份文件无效或已损坏。'),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('知道了'.tl),
          ),
        ],
      ),
    );
    return MigrationImportResult(
      success: false,
      errorMessage: inspection.errorMessage,
      inspection: inspection,
    );
  }

  final confirmChoice = await _showInspectionConfirmDialog(context, inspection);
  if (confirmChoice == null || !context.mounted) {
    return null;
  }

  final importDialog = showLoadingDialog(
    context,
    barrierDismissible: false,
    allowCancel: false,
    message: '正在无损迁移数据...'.tl,
  );
  final result = await importBackupFileSafe(
    targetPath,
    checkTimestamp: false,
    linkExternalDownloadPath: confirmChoice.linkExternalDownload,
  );
  importDialog.close();
  if (!context.mounted) return result;

  if (result.success) {
    final importedSources = [
      for (final source in ComicSource.sources)
        if (result.inspection?.sourceDataKeys.contains(source.key) == true)
          source,
    ];
    for (final source in importedSources) {
      await source.markImportedAccountUnverified();
    }
    if (!context.mounted) return result;
    final progress = showLoadingDialog(
      context,
      barrierDismissible: false,
      allowCancel: false,
      message: '正在恢复已导入账号…'.tl,
    );
    final loginResults = await restoreAccounts([
      for (final source in importedSources)
        AccountRestoreTarget(
          key: source.key,
          name: source.name,
          account: source.data['account'],
          login: source.account?.allowReLogin == true
              ? source.account?.login
              : null,
          onPending: source.markImportedAccountUnverified,
          save: source.saveDataAfterLoginSuccess,
        ),
    ]).whenComplete(() => progress.close());
    if (webDavConfigToSave != null && webDavConfigToSave.isNotEmpty) {
      appdata.settings[45] = webDavConfigToSave;
      await appdata.updateSettings(false);
    }
    if (!context.mounted) return result;
    if (loginResults.attempted > 0 || loginResults.manualLogin.isNotEmpty) {
      final failedNames = loginResults.failed.join('、');
      final manualNames = loginResults.manualLogin.join('、');
      final messages = <String>[];
      if (loginResults.attempted > 0) {
        messages.add(
          loginResults.failed.isEmpty
              ? '已成功登录 ${loginResults.succeeded} 个已导入账号。'.tl
              : '自动登录成功 ${loginResults.succeeded} 个，失败 ${loginResults.failed.length} 个：$failedNames。'
                    .tl,
        );
      }
      if (loginResults.manualLogin.isNotEmpty) {
        messages.add('以下来源需要在账号管理中手动登录：$manualNames。'.tl);
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            loginResults.failed.isEmpty && loginResults.manualLogin.isEmpty
                ? '账号已恢复登录'.tl
                : '账号恢复结果'.tl,
          ),
          content: Text(messages.join('\n')),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('好的'.tl),
            ),
          ],
        ),
      );
    }
    if (!context.mounted) return result;
    if (result.needsOnlineSourceHint) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('迁移完成，请补装在线漫画源'.tl),
          content: const Text(
            '检测到该备份来自旧版 PicaComic，未包含在线漫画源脚本。\n'
            '你的收藏夹与阅读历史已完整导入，请在“更多 -> 漫画源”中一键添加对应在线源即可直接阅读。',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('好的'.tl),
            ),
          ],
        ),
      );
    }
  } else {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('导入失败'.tl),
        content: Text(result.errorMessage ?? '迁移过程中出现错误，已自动还原原有数据。'),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('确定'.tl),
          ),
        ],
      ),
    );
  }
  return result;
}

/// 欢迎页 / 设置页直通「从 WebDAV 一键云端迁移」弹窗。
Future<MigrationImportResult?> showWebDavMigrationDialog(
  BuildContext context,
) async {
  var existing = ['', '', '', ''];
  if (appdata.settings[45].isNotEmpty) {
    final parts = appdata.settings[45].split(';');
    for (var i = 0; i < 4 && i < parts.length; i++) {
      existing[i] = parts[i];
    }
  }

  final urlCtrl = TextEditingController(text: existing[0]);
  final userCtrl = TextEditingController(text: existing[1]);
  final passCtrl = TextEditingController(text: existing[2]);
  final pathCtrl = TextEditingController(
    text: existing[3].isEmpty ? '/PicaComic/' : existing[3],
  );

  final config = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('从 WebDAV 一键恢复'.tl),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '输入你在原版 PicaComic 中配置过的 WebDAV 信息，拉取最新备份并预览后再导入。',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'WebDAV 地址 (URL)',
                  hintText: '例如 https://dav.jianguoyun.com/dav/',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: userCtrl,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: '用户名'.tl,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: '密码 / 应用密码'.tl,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pathCtrl,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: '远端目录路径'.tl,
                  hintText: '/PicaComic/',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text('取消'.tl),
        ),
        FilledButton(
          onPressed: () {
            final u = urlCtrl.text.trim();
            final user = userCtrl.text.trim();
            final pass = passCtrl.text;
            final remote = pathCtrl.text.trim();
            if (u.isEmpty) {
              showToast(message: '请填写 WebDAV 地址'.tl);
              return;
            }
            Navigator.of(dialogContext).pop('$u;$user;$pass;$remote');
          },
          child: Text('拉取并预览'.tl),
        ),
      ],
    ),
  );

  urlCtrl.dispose();
  userCtrl.dispose();
  passCtrl.dispose();
  pathCtrl.dispose();

  if (config == null || !context.mounted) return null;

  final loading = showLoadingDialog(
    context,
    barrierDismissible: false,
    allowCancel: false,
    message: '正在从 WebDAV 下载最新备份...'.tl,
  );
  String downloadedPath;
  try {
    downloadedPath = await Webdav.downloadLatestBackupToCache(config);
  } catch (e) {
    loading.close();
    if (context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('WebDAV 拉取失败'.tl),
          content: Text('请检查服务器地址、账号密码与路径是否正确。\n错误详情：$e'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('知道了'.tl),
            ),
          ],
        ),
      );
    }
    return MigrationImportResult(success: false, errorMessage: '$e');
  }
  loading.close();
  if (!context.mounted) return null;

  return runGuidedBackupMigration(
    context,
    filePath: downloadedPath,
    webDavConfigToSave: config,
  );
}

class _ConfirmChoice {
  const _ConfirmChoice({required this.linkExternalDownload});
  final bool linkExternalDownload;
}

Future<_ConfirmChoice?> _showInspectionConfirmDialog(
  BuildContext context,
  BackupInspection info,
) {
  var linkExternal = info.externalDownloadPathUsable;
  return showDialog<_ConfirmChoice>(
    context: context,
    builder: (dialogContext) {
      // 记录本次弹窗内通过文件补导新增的历史搜索条数
      var importedSearchCount = 0;
      return StatefulBuilder(
        builder: (ctx, setState) {
          final tsText =
              info.backupTimestamp != null && info.backupTimestamp! > 1000000000
              ? DateTime.fromMillisecondsSinceEpoch(
                  info.backupTimestamp! * 1000,
                ).toLocal().toString().substring(0, 16)
              : '未记录';
          return AlertDialog(
            title: Text('备份体检报告'.tl),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _summaryRow(
                      ctx,
                      Icons.verified_outlined,
                      '备份来源',
                      info.sourceLabel,
                    ),
                    _summaryRow(
                      ctx,
                      Icons.schedule,
                      '备份时间 / 体积',
                      '$tsText · ${bytesLengthToReadableSize(info.fileSizeBytes)}',
                    ),
                    const Divider(height: 16),
                    _summaryRow(
                      ctx,
                      Icons.bookmark_border,
                      '本地收藏',
                      '${info.favoriteFolderCount} 个收藏夹，共 ${info.favoriteComicCount} 本',
                    ),
                    _summaryRow(
                      ctx,
                      Icons.history,
                      '阅读历史',
                      '${info.historyCount} 条${info.imageFavoriteCount > 0 ? '（含图片收藏 ${info.imageFavoriteCount} 张）' : ''}',
                    ),
                    _summaryRow(
                      ctx,
                      Icons.search,
                      '历史搜索',
                      '${info.searchHistoryCount + importedSearchCount} 条',
                    ),
                    if (info.searchHistoryCount == 0 && importedSearchCount == 0)
                      Padding(
                        padding: const EdgeInsets.only(left: 26, bottom: 4),
                        child: Text(
                          ('说明：旧版备份未包含历史搜索记录，收藏夹/阅读历史/设置将完整迁移；'
                                  '如需补导可点击下方导入 searchHistory.txt。')
                              .tl,
                          style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(ctx).colorScheme.outline,
                          ),
                        ),
                      ),
                    _summaryRow(
                      ctx,
                      Icons.extension_outlined,
                      '漫画源脚本',
                      info.comicSourceCount > 0
                          ? '${info.comicSourceCount} 个'
                          : '0 个（导入后可在漫画源页一键补装）',
                    ),
                    _summaryRow(
                      ctx,
                      Icons.cookie_outlined,
                      '账号登录态',
                      '${info.sourceDataKeys.length} 份来源数据，${info.hasCookies ? '含 Cookie' : '不含 Cookie'}',
                    ),
                    if (info.hasTranslationStore)
                      _summaryRow(
                        ctx,
                        Icons.translate,
                        'AI 图片翻译记录',
                        '已包含（将合并保留）',
                      ),
                    _summaryRow(
                      ctx,
                      Icons.download_done_outlined,
                      '备份内已下载漫画',
                      info.hasDownloadData
                          ? '${info.downloadFileCount} 个文件 (${bytesLengthToReadableSize(info.downloadBytes)})'
                          : '未打包在备份文件内',
                    ),
                    if (info.externalDownloadPathUsable &&
                        info.detectedExternalDownloadPath != null) ...[
                      const Divider(height: 16),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: linkExternal,
                        onChanged: (v) =>
                            setState(() => linkExternal = v ?? false),
                        title: const Text('直接复用旧版外部下载目录（零拷贝）'),
                        subtitle: Text(
                          '${info.detectedExternalDownloadPath!}'
                          '${info.externalDownloadHasDb ? '（已检测到 download.db）' : ''}',
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                      ),
                    ],
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          try {
                            final rawText = await getDataFromUserSelectedFile(
                              const ['txt'],
                            );
                            if (rawText == null) return;
                            final added =
                                await importSearchHistoryFromText(rawText);
                            final parsed =
                                parseSearchHistoryText(rawText).length;
                            setState(() => importedSearchCount += added);
                            showToast(
                              message: added > 0
                                  ? '已从文件补导历史搜索：新增 $added 条'.tl
                                  : parsed > 0
                                      ? '文件中的历史搜索均已存在，无新增'.tl
                                      : '所选文件中没有有效的历史搜索记录'.tl,
                            );
                          } catch (e) {
                            showToast(message: '读取历史搜索文件失败：$e');
                          }
                        },
                        icon: const Icon(Icons.file_open_outlined, size: 18),
                        label: Text('从文件补导历史搜索'.tl),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '安全保障：导入前会自动创建本机快照，若过程中出现异常将自动还原原有数据。',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('取消'.tl),
              ),
              FilledButton(
                onPressed: () => Navigator.of(
                  dialogContext,
                ).pop(_ConfirmChoice(linkExternalDownload: linkExternal)),
                child: Text('确认无损导入'.tl),
              ),
            ],
          );
        },
      );
    },
  );
}

Widget _summaryRow(
  BuildContext context,
  IconData icon,
  String label,
  String value,
) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        SizedBox(
          width: 108,
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        ),
        Expanded(
          child: Text(value, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    ),
  );
}
