import 'dart:io';

import 'package:flutter/services.dart';

/// 手机上检测到的旧版 PicaComic 应用信息。
class InstalledOldApp {
  const InstalledOldApp({
    required this.packageName,
    required this.appName,
    required this.versionName,
  });

  final String packageName;
  final String appName;
  final String versionName;

  String get displayLabel =>
      versionName.isNotEmpty ? '$appName (v$versionName)' : appName;
}

/// Android 原生迁移通道封装：
/// - 检测并一键拉起手机上已安装的旧版 PicaComic；
/// - 申请公共目录读取权限以支持“切回自动扫出最新备份”；
/// - 监听通过系统“用 Pica Comic 打开 / 分享”传入的 `.picadata` 备份文件。
class NativeMigrationBridge {
  NativeMigrationBridge._();

  static const _channel = MethodChannel('pica_comic/migration');
  static const _directoryChannel = MethodChannel('ezvenera/directory');

  static void Function(String path)? _incomingBackupHandler;
  static bool _listenerInitialized = false;

  /// 检测当前设备上已安装的旧版 PicaComic（非 Android 平台返回空列表）。
  static Future<List<InstalledOldApp>> detectInstalledOldApps() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectInstalledOldApps',
      );
      if (raw == null) return const [];
      return raw.whereType<Map>().map((item) {
        return InstalledOldApp(
          packageName: item['packageName']?.toString() ?? '',
          appName: item['appName']?.toString() ?? 'PicaComic 旧版',
          versionName: item['versionName']?.toString() ?? '',
        );
      }).where((e) => e.packageName.isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 一键拉起已安装的旧版 PicaComic，方便用户导出 `.picadata` 备份。
  static Future<bool> launchOldApp(String packageName) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'launchApp',
        {'packageName': packageName},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// 申请公共下载目录读取权限（用于切回自动识别最新 `.picadata` 备份）。
  static Future<bool> ensureStorageAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      final granted = await _directoryChannel.invokeMethod<bool>(
        'ensureStorageAccess',
      );
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  /// 监听外部“用其他应用打开 / 分享给 Pica Comic”传入的 `.picadata` 备份文件。
  static Future<void> listenIncomingBackups(
    void Function(String filePath) onBackupReceived,
  ) async {
    _incomingBackupHandler = onBackupReceived;
    if (!Platform.isAndroid) return;
    if (!_listenerInitialized) {
      _listenerInitialized = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onIncomingBackup') {
          final path = call.arguments as String?;
          if (path != null && path.isNotEmpty) {
            _incomingBackupHandler?.call(path);
          }
        }
      });
    }
    try {
      final pending =
          await _channel.invokeMethod<String>('getPendingIncomingBackup');
      if (pending != null && pending.isNotEmpty) {
        _incomingBackupHandler?.call(pending);
      }
    } catch (_) {}
  }
}
