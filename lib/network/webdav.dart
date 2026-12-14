import 'dart:async';
import 'dart:io' as io;
import 'dart:math';

import 'package:dio/dio.dart' show InterceptorsWrapper;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:webdav_client/webdav_client.dart';

import '../base.dart';

Future<bool> _retryZone(Future<bool> Function() fn) async {
  int time = 1;
  while (time < 1 << 3) {
    var res = await fn();
    if (res) {
      return true;
    }
    await Future.delayed(Duration(seconds: time));
    time *= 2;
  }
  return false;
}

class Webdav {
  static bool _isOperating = false;

  static bool _haveWaitingTask = false;

  /// 导入/预合并期间抑制内部子模块反手触发二次上传。
  static bool suppressAutoUpload = false;

  static Timer? _autoUploadDebounce;

  static final SyncRateLimitBackoff _rateLimitBackoff = SyncRateLimitBackoff();

  static int _lastSyncedFavCount = 0;
  static int _lastSyncedHistoryCount = 0;

  static const Duration _autoUploadDelay = Duration(seconds: 6);
  static const int _maxRemoteBackups = 5;

  static void _recordSyncedBaseline() {
    _lastSyncedFavCount = LocalFavoritesManager().totalComics;
    _lastSyncedHistoryCount = HistoryManager().length;
  }

  /// 后台自动同步入口：带 6 秒防抖与 429 冷却退避，避免频繁写入触发网盘限流。
  static void scheduleAutoUpload() {
    if (suppressAutoUpload || !appdata.autoSyncEnabled) return;
    final configs = appdata.settings[45].split(';');
    if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
      return;
    }
    if (_rateLimitBackoff.isCoolingDown(DateTime.now())) {
      LogManager.addLog(
        LogLevel.warning,
        "Sync",
        "WebDAV is cooling down after 429 rate limit until ${_rateLimitBackoff.cooldownUntil}",
      );
      return;
    }
    _autoUploadDebounce?.cancel();
    _autoUploadDebounce = Timer(_autoUploadDelay, () {
      unawaited(uploadData());
    });
  }

  /// Sync current data to webdav server. Return true if success.
  static Future<bool> uploadData([String? config]) async {
    final isManual = config != null;
    if (!isManual && (suppressAutoUpload || !appdata.autoSyncEnabled)) {
      return true;
    }
    if (!isManual && _rateLimitBackoff.isCoolingDown(DateTime.now())) {
      return true;
    }
    if (!isManual && _haveWaitingTask) {
      return true;
    }
    if (_isOperating) {
      if (!isManual) _haveWaitingTask = true;
      while (_isOperating) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }
    if (!isManual) _haveWaitingTask = false;
    _isOperating = true;
    io.File? uploadFile;

    try {
      if (!isManual && !appdata.autoSyncEnabled) return true;
      final effectiveConfig = config ?? appdata.settings[45];
      var configs = effectiveConfig.split(';');
      if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
        return !isManual;
      }
      if (!configs[3].endsWith('/') && !configs[3].endsWith('\\')) {
        configs[3] += '/';
      }

      // 空库防误覆盖保护：阻止新装机或异常空库在未拉取云端前静默清空远端备份
      final favCount = LocalFavoritesManager().totalComics;
      final histCount = HistoryManager().length;
      final tombCount = await LocalFavoritesManager().getTombstoneCount() +
          await HistoryManager().getTombstoneCount();
      if (shouldBlockEmptyUpload(
        localFavoriteCount: favCount,
        localHistoryCount: histCount,
        lastSyncedFavoriteCount: _lastSyncedFavCount,
        lastSyncedHistoryCount: _lastSyncedHistoryCount,
        tombstoneCount: tombCount,
        isManualForce: isManual,
      )) {
        LogManager.addLog(
          LogLevel.warning,
          "Sync",
          "Blocked silent WebDAV upload because local favorites & history are empty without tombstones.",
        );
        return true;
      }

      LogManager.addLog(LogLevel.info, "network", "Uploading Data");
      var client = newClient(
        configs[0],
        user: configs[1],
        password: configs[2],
        debug: false,
      );
      client.setHeaders({'content-type': 'text/plain'});

      client.setConnectTimeout(8000);
      final files = await client.readDir(configs[3]);
      final remoteFileNames = <String>[];
      int? maxRemoteVersion;
      for (final file in files) {
        final name = file.name;
        if (name == null || name.isEmpty) continue;
        remoteFileNames.add(name);
        final stem = backupVersion(name);
        if (stem != null) {
          maxRemoteVersion = max(maxRemoteVersion ?? 0, stem);
        }
      }

      // 云端有较新备份时先合并，失败时禁止继续上传。
      final localVersion = int.tryParse(appdata.settings[46]) ?? 0;
      if (maxRemoteVersion != null && maxRemoteVersion > localVersion) {
        if (isManual) {
          // 手动上传不应悄悄导入云端设置。先请用户明确选择下载。
          showToast(message: "云端有更新，请先下载合并，再上传");
          return false;
        }
        final cachePath = (await getApplicationCacheDirectory()).path;
        final mergeDownloadPath = "$cachePath/picadata_premerge";
        final prevSuppress = suppressAutoUpload;
        suppressAutoUpload = true;
        try {
          await client.read2File(
            "${configs[3]}$maxRemoteVersion.picadata",
            mergeDownloadPath,
          );
          final mergeOk = (await importBackupFileSafe(mergeDownloadPath, keepSyncConfig: true)).success;
          if (!mergeOk) {
            LogManager.addLog(
              LogLevel.warning,
              "Sync",
              "Pre-upload merge returned false ($maxRemoteVersion > $localVersion), aborting upload to prevent overwrite.",
            );
            return false;
          }
          LogManager.addLog(
            LogLevel.info,
            "Sync",
            "Merged newer remote backup ($maxRemoteVersion > $localVersion) before uploading.",
          );
        } catch (e, s) {
          LogManager.addLog(
            LogLevel.warning,
            "Sync",
            "Upload aborted after pre-merge error: $e\n$s",
          );
          rethrow;
        } finally {
          suppressAutoUpload = prevSuppress;
          final tempMergeFile = io.File(mergeDownloadPath);
          if (tempMergeFile.existsSync()) {
            try {
              tempMergeFile.deleteSync();
            } catch (_) {}
          }
        }
      }

      final newVersion = nextBackupVersion(
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
        localVersion,
        maxRemoteVersion,
      );
      final uploadName = "$newVersion.picadata";
      uploadFile = io.File("${App.cachePath}/webdav_upload.picadata");
      final localZip = await exportDataToFile(
        false,
        uploadFile.path,
        syncVersion: newVersion,
      );
      // 导出期间另一设备可能已上传。留到下次合并，不抢写新版本。
      final latest = await client.readDir(configs[3]);
      if (latest.any((f) => (backupVersion(f.name ?? '') ?? -1) >
          (maxRemoteVersion ?? -1))) {
        if (!isManual) scheduleAutoUpload();
        return false;
      }
      if (!isManual && (!appdata.autoSyncEnabled || appdata.settings[45] != effectiveConfig)) return false;
      client.c.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        if (options.method == 'PUT') options.headers['If-None-Match'] = '*';
        handler.next(options);
      }));
      await client.writeFromFile(localZip, "${configs[3]}$uploadName");
      appdata.settings[46] = newVersion.toString();
      await appdata.updateSettings(false);
      _rateLimitBackoff.recordSuccess();
      _recordSyncedBaseline();

      // 自动修剪多余旧备份，仅保留最近 _maxRemoteBackups 份，防止长期堆积
      final allNamesAfterUpload = <String>{...remoteFileNames, uploadName};
      final expired = selectExpiredBackupsToRemove(
        allNamesAfterUpload,
        keepCount: _maxRemoteBackups,
      );
      for (final oldName in expired) {
        try {
          await client.remove("${configs[3]}$oldName");
        } catch (_) {
          // 清理单份旧备份失败不影响本次同步结果
        }
      }
      return true;
    } catch (e, s) {
      if (isRateLimitError(e)) {
        final cooldown = _rateLimitBackoff.recordRateLimit(DateTime.now());
        LogManager.addLog(
          LogLevel.warning,
          "Sync",
          "WebDAV rate limited (429), backing off for ${cooldown.inSeconds}s.",
        );
      } else {
        LogManager.addLog(LogLevel.error, "Sync",
            "Failed to upload data to webdav server.\n$e\n$s");
      }
      return false;
    } finally {
      try {
        await uploadFile?.delete();
      } on io.FileSystemException {
        // Temporary file may already have been removed.
      }
      _isOperating = false;
    }
  }

  static Future<bool> downloadData([String? config]) async {
    while (_isOperating) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    _isOperating = true;
    final prevSuppress = suppressAutoUpload;
    suppressAutoUpload = true;
    bool force = config != null;
    try {
      config ??= appdata.settings[45];
      var configs = config.split(';');
      if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
        return !force;
      }
      if (!configs[3].endsWith('/') && !configs[3].endsWith('\\')) {
        configs[3] += '/';
      }
      LogManager.addLog(LogLevel.info, "network", "Downloading Data");
      var client = newClient(
        configs[0],
        user: configs[1],
        password: configs[2],
        debug: false,
      );
      client.setConnectTimeout(8000);
      try {
        var files = await client.readDir(configs[3]);
        int? maxVersion;
        for (var file in files) {
          var name = file.name;
          if (name != null) {
            final version = backupVersion(name);
            if (version != null) {
              maxVersion = max(maxVersion ?? 0, version);
            }
          }
        }

        if (!force && maxVersion.toString() == appdata.settings[46]) {
          LogManager.addLog(LogLevel.info, "Sync",
              "No updated version of data.\nStop downloading data.");
          _recordSyncedBaseline();
          return true;
        }

        final fileName =
            maxVersion != null ? "$maxVersion.picadata" : "picadata";

        var cachePath = (await getApplicationCacheDirectory()).path;
        await client.read2File("${configs[3]}$fileName", "$cachePath/picadata");
        final res = (await importBackupFileSafe("$cachePath/picadata",
            checkTimestamp: !force, keepSyncConfig: true)).success;
        if (res) {
          _rateLimitBackoff.recordSuccess();
          _recordSyncedBaseline();
        }
        return res;
      } catch (e, s) {
        if (isRateLimitError(e)) {
          _rateLimitBackoff.recordRateLimit(DateTime.now());
        }
        LogManager.addLog(LogLevel.error, "Sync",
            "Failed to download data from webdav server.\n$e\n$s");
        return false;
      }
    } finally {
      suppressAutoUpload = prevSuppress;
      _isOperating = false;
    }
  }

  /// 仅从 WebDAV 拉取最新备份到本地缓存路径，供欢迎页与设置页做“体检预览后再确认导入”。
  static Future<String> downloadLatestBackupToCache(String config) async {
    final configs = config.split(';');
    if (configs.length != 4 || configs[0].trim().isEmpty) {
      throw Exception('请完整填写 WebDAV 服务器地址、用户名、密码与远端路径。');
    }
    var remoteDir = configs[3].trim();
    if (remoteDir.isEmpty) {
      remoteDir = '/';
    }
    if (!remoteDir.endsWith('/') && !remoteDir.endsWith('\\')) {
      remoteDir += '/';
    }
    final client = newClient(
      configs[0].trim(),
      user: configs[1].trim(),
      password: configs[2],
      debug: false,
    );
    client.setConnectTimeout(10000);
    final files = await client.readDir(remoteDir);
    int? maxVersion;
    String? fallbackPicadata;
    for (final file in files) {
      final name = file.name;
      if (name == null || name.isEmpty) continue;
      final version = backupVersion(name);
      if (version != null) {
        maxVersion = max(maxVersion ?? 0, version);
      } else if (name.endsWith('.picadata') || name == 'picadata') {
        fallbackPicadata = name;
      }
    }
    final fileName = maxVersion != null
        ? '$maxVersion.picadata'
        : (fallbackPicadata ?? 'picadata');
    final cachePath = (await getApplicationCacheDirectory()).path;
    final outPath =
        '$cachePath/webdav_migrate_${DateTime.now().millisecondsSinceEpoch}.picadata';
    await client.read2File('$remoteDir$fileName', outPath);
    return outPath;
  }

  static void syncData() async {
    if (!appdata.autoSyncEnabled) return;
    var configs = appdata.settings[45].split(';');
    if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
      return;
    }
    var controller = showLoadingDialog(
      App.globalContext!,
      barrierDismissible: false,
      allowCancel: true,
      message: "同步数据中".tl,
      cancelButtonText: "隐藏".tl,
    );
    var res = await _retryZone(Webdav.downloadData);
    await Future.delayed(const Duration(milliseconds: 50));
    if (!res) {
      controller.close();
      appdata.setAutoSync(false);
      await appdata.writeImplicitData();
      showToast(
        message: "下载数据失败, 已禁用同步".tl,
        trailing: Button.icon(
          onPressed: () {
            appdata.setAutoSync(true);
            unawaited(appdata.writeImplicitData());
            syncData();
          },
          icon: const Icon(Icons.refresh),
        ),
      );
    } else {
      controller.close();
    }
  }
}
