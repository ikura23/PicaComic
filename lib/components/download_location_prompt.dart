import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart' show showToast;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/utils/native_migration_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _choiceKey = 'download.privateDirectoryAccepted.v1';
bool _choosing = false;

bool needsDownloadChoice({
  required String path,
  required int count,
  required bool queued,
  required bool available,
}) => path.isEmpty && count == 0 && !queued && available;

bool _newLibrary() => needsDownloadChoice(
  path: appdata.appSettings.downloadPath,
  count: downloadManager.total,
  queued: downloadManager.downloading.isNotEmpty,
  available: downloadManager.downloadDbAvailable,
);

Future<bool?> showDownloadChoice(BuildContext context) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    scrollable: true,
    title: const Text('选择下载位置'),
    content: const Text(
      '建议在公共存储中新建一个空文件夹，方便日后备份和换机。需要授予文件访问权限，其他有权限的应用也能读取这些漫画。\n\n'
      '应用私有目录通常无法用文件管理器打开，卸载应用时下载的漫画也会被删除。以后可在设置中更改下载目录。',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('使用私有目录'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('选择公共目录'),
      ),
    ],
  ),
);

/// Only run for user-initiated downloads, never for queue restoration.
Future<bool> prepareDownloadLocation() async {
  if (downloadManager.pendingTransferTarget != null) {
    showToast(message: '请先在设置中完成上次下载目录转移');
    return false;
  }
  if (!App.isAndroid) return true;
  if (_choosing) return false;
  if (!_newLibrary()) return true;
  _choosing = true;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_choiceKey) == true) return true;
    final context = App.globalContext;
    if (context == null || !context.mounted) return false;
    final shared = await showDownloadChoice(context);
    if (shared == null) return false;
    if (!shared) {
      await prefs.setBool(_choiceKey, true);
      return true;
    }
    if (!await _requestSharedAccess()) {
      showToast(message: '未获得文件访问权限，本次下载已取消');
      return false;
    }
    const channel = MethodChannel('ezvenera/directory');
    final path = await channel.invokeMethod<String>('pickDirectory');
    if (path == null || path.trim().isEmpty) return false;
    if (!await Directory(path).list(followLinks: false).isEmpty) {
      showToast(message: '请选择专用于下载的空文件夹');
      return false;
    }
    // Recheck after returning from Android's picker.
    if (!_newLibrary()) return false;
    final result = await downloadManager.updatePath(path, transform: false);
    if (result != 'ok') {
      showToast(message: result);
      return false;
    }
    await appdata.updateSettings();
    await appdata.flushPendingSettingsWrite();
    return true;
  } catch (_) {
    showToast(message: '无法设置下载目录，请重试或在设置中指定目录');
    return false;
  } finally {
    _choosing = false;
  }
}

// Android 11+ launches Settings and returns false before the user can grant
// access. Recheck once on resume without opening Settings a second time.
Future<bool> _requestSharedAccess() async {
  final left = Completer<bool>();
  final resumed = Completer<bool>();
  final listener = AppLifecycleListener(
    onInactive: () {
      if (!left.isCompleted) left.complete(true);
    },
    onResume: () {
      if (left.isCompleted && !resumed.isCompleted) resumed.complete(true);
    },
  );
  try {
    if (await NativeMigrationBridge.ensureStorageAccess()) return true;
    if (!await left.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () => false,
    )) {
      return false;
    }
    if (!await resumed.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () => false,
    )) {
      return false;
    }
    const settings = MethodChannel('pica_comic/settings');
    return await settings.invokeMethod<bool>('files_check') ?? false;
  } finally {
    listener.dispose();
  }
}
