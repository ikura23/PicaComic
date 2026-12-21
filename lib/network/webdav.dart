import 'dart:async';
import 'dart:io' as io;
import 'dart:math';

import 'package:dio/dio.dart' show InterceptorsWrapper;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/foundation/webdav_premerge.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:webdav_client/webdav_client.dart';

import '../base.dart';

class _RemoteBackupListing {
  const _RemoteBackupListing({
    required this.remoteDir,
    required this.client,
    required this.names,
    required this.candidates,
  });

  final String remoteDir;
  final Client client;
  final List<String> names;
  final List<WebDavBackupCandidate> candidates;
}

class Webdav {
  static bool _isOperating = false;

  static String? _waitingAutoConfig;

  /// 导入/预合并期间抑制内部子模块反手触发二次上传。
  static bool suppressAutoUpload = false;

  static Timer? _autoUploadDebounce;

  static final SyncRateLimitBackoff _rateLimitBackoff = SyncRateLimitBackoff();

  static final WebDavConfigGuard _configGuard = WebDavConfigGuard();

  static int _lastSyncedFavCount = 0;
  static int _lastSyncedHistoryCount = 0;

  static const Duration _autoUploadDelay = Duration(seconds: 6);
  static const int _maxRemoteBackups = 5;

  static List<String>? _parseSyncConfig(String config) {
    final configs = config.split(';');
    if (configs.length != 4 || configs.elementAtOrNull(0) == '') {
      return null;
    }
    if (!configs[3].endsWith('/') && !configs[3].endsWith('\\')) {
      configs[3] += '/';
    }
    return configs;
  }

  static Future<void> _cleanupTempFile(String path) async {
    final tempFile = io.File(path);
    if (tempFile.existsSync()) tempFile.deleteSync();
  }

  static Future<_RemoteBackupListing> _readRemoteBackupListing(
    String config,
  ) async {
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
    client.setSendTimeout(30000);
    client.setReceiveTimeout(30000);
    final files = await client.readDir(remoteDir);
    final names = [
      for (final file in files)
        if (file.name != null && file.name!.isNotEmpty) file.name!,
    ];
    return _RemoteBackupListing(
      remoteDir: remoteDir,
      client: client,
      names: names,
      candidates: webDavBackupCandidates(names),
    );
  }

  static void _recordSyncedBaseline() {
    _lastSyncedFavCount = LocalFavoritesManager().totalComics;
    _lastSyncedHistoryCount = HistoryManager().length;
  }

  static void _discardStaleTasksOnConfigSwitch() {
    _autoUploadDebounce?.cancel();
    _autoUploadDebounce = null;
    _waitingAutoConfig = null;
    _rateLimitBackoff.recordSuccess();
  }

  static WebDavTaskConfigSnapshot _beginTask(
    String config, {
    required String savedConfigAtStart,
    required bool isManualExplicit,
  }) {
    final previous = _configGuard.lastConfig;
    // 每个操作只捕获自己启动时的已保存配置局部快照，不共享全生命周期基线。
    final task = _configGuard.captureTask(
      taskConfig: config,
      savedConfigAtStart: savedConfigAtStart,
      isManualExplicit: isManualExplicit,
    );
    if (previous != null && previous != config) {
      _discardStaleTasksOnConfigSwitch();
    }
    return task;
  }

  static bool _isTaskCurrent(WebDavTaskConfigSnapshot task) {
    // 旧任务只丢弃自己，绝不清理/取消新账号的待办或退避状态。
    return _configGuard.isStillCurrent(
      task,
      currentConfig: appdata.settings[45],
    );
  }

  /// 后台自动同步入口：带 6 秒防抖与 429 冷却退避，避免频繁写入触发网盘限流。
  static void scheduleAutoUpload() {
    if (suppressAutoUpload || !appdata.autoSyncEnabled) return;
    if (_parseSyncConfig(appdata.settings[45]) == null) return;
    final observedConfig = appdata.settings[45];
    _beginTask(
      observedConfig,
      savedConfigAtStart: observedConfig,
      isManualExplicit: false,
    );
    final delay = _rateLimitBackoff.nextUploadDelay(DateTime.now(), _autoUploadDelay);
    final scheduledConfig = observedConfig;
    _autoUploadDebounce?.cancel();
    _autoUploadDebounce = Timer(delay, () {
      _autoUploadDebounce = null;
      if (appdata.settings[45] != scheduledConfig) return;
      unawaited(uploadData());
    });
  }

  /// 预合并导入结果判定：仅当时间戳保护跳过且候选带合法版本号时，
  /// 转交旧版本定向合并入口；校验失败、合并失败、缺少版本号或配置切换
  /// 一律返回 false，由调用方中止上传。
  @visibleForTesting
  static Future<bool> resolveWebDavPreUploadImport({
    required MigrationImportResult result,
    required WebDavBackupCandidate candidate,
    required String path,
    required bool Function() stillCurrent,
    Future<bool> Function(
      String path,
      int expectedVersion,
      bool Function() stillCurrent,
    )? mergeOlder,
  }) async {
    if (!result.success) return false;
    if (!result.skippedByTimestamp) return true;
    final version = candidate.version;
    if (version == null) return false;
    if (!stillCurrent()) return false;
    final merged = await (mergeOlder ?? mergeOlderWebDavBackup)(
      path,
      version,
      stillCurrent,
    );
    return merged && stillCurrent();
  }

  /// Sync current data to webdav server. Return true if success.
  static Future<bool> uploadData([String? config]) async {
    final isManual = config != null;
    if (!isManual && (suppressAutoUpload || !appdata.autoSyncEnabled)) {
      return true;
    }
    if (!isManual && _rateLimitBackoff.isCoolingDown(DateTime.now())) {
      scheduleAutoUpload();
      return true;
    }
    final savedConfigAtStart = appdata.settings[45];
    final entryConfig = isManual ? config : savedConfigAtStart;
    if (!isManual && _waitingAutoConfig == entryConfig) {
      return true;
    }
    if (_isOperating) {
      if (!isManual) _waitingAutoConfig = entryConfig;
      while (_isOperating) {
        await Future.delayed(const Duration(milliseconds: 100));
        if (!isManual) {
          // 等待锁期间被新账号待办取代，或账号已切换：旧等待任务直接放弃。
          if (_waitingAutoConfig != entryConfig) return true;
          if (appdata.settings[45] != entryConfig) {
            _waitingAutoConfig = null;
            return true;
          }
        }
      }
      if (!isManual && _waitingAutoConfig != entryConfig) return true;
    }
    if (!isManual && _waitingAutoConfig == entryConfig) {
      _waitingAutoConfig = null;
    }
    _isOperating = true;
    io.File? uploadFile;

    try {
      if (!isManual && (suppressAutoUpload || !appdata.autoSyncEnabled)) return true;
      if (!isManual && _rateLimitBackoff.isCoolingDown(DateTime.now())) {
        scheduleAutoUpload();
        return true;
      }
      final effectiveConfig = config ?? appdata.settings[45];
      final configs = _parseSyncConfig(effectiveConfig);
      if (configs == null) return !isManual;
      final task = _beginTask(
        effectiveConfig,
        savedConfigAtStart: savedConfigAtStart,
        isManualExplicit: isManual,
      );
      bool stillCurrent() => _isTaskCurrent(task);
      if (!stillCurrent()) return false;

      // 空库防误覆盖保护：阻止新装机或异常空库在未拉取云端前静默清空远端备份
      final favCount = LocalFavoritesManager().totalComics;
      final histCount = HistoryManager().length;
      final favoriteTombstoneCount =
          await LocalFavoritesManager().getTombstoneCount();
      final historyTombstoneCount = await HistoryManager().getTombstoneCount();
      final tombCount = favoriteTombstoneCount + historyTombstoneCount;
      if (shouldBlockEmptyUpload(
        localFavoriteCount: favCount,
        localHistoryCount: histCount,
        lastSyncedFavoriteCount: _lastSyncedFavCount,
        lastSyncedHistoryCount: _lastSyncedHistoryCount,
        tombstoneCount: tombCount,
        favoriteTombstoneCount: favoriteTombstoneCount,
        historyTombstoneCount: historyTombstoneCount,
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
      client.setSendTimeout(60000);
      client.setReceiveTimeout(60000);
      final files = await client.readDir(configs[3]);
      if (!stillCurrent()) return false;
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

      // 云端最新版本与本机不一致（含本机版本因时钟/恢复而偏高）时只合并最新一份；
      // 手动上传遇到冲突直接终止，绝不隐式导入；任何读取/合并失败都禁止继续上传或清理远端。
      final localVersion = int.tryParse(appdata.settings[46]) ?? 0;
      final uploadPlan = planWebDavUpload(
        localVersion: localVersion,
        remoteFileNames: remoteFileNames,
        isManual: isManual,
      );
      if (uploadPlan.action == WebDavUploadAction.manualConflict) {
        showToast(message: uploadPlan.message ?? "云端版本不一致，请先下载合并，再上传");
        return false;
      }
      if (uploadPlan.action == WebDavUploadAction.mergeLatest) {
        final cachePath = (await getApplicationCacheDirectory()).path;
        final prevSuppress = suppressAutoUpload;
        suppressAutoUpload = true;
        late WebDavPreUploadMergeResult mergeOutcome;
        try {
          mergeOutcome = await executeWebDavPreUploadMerge(
            remoteFileNames: remoteFileNames,
            allocateTempPath: (candidate) async =>
                "$cachePath/picadata_premerge_${candidate.version ?? 'legacy'}",
            downloadCandidate: (candidate, path) async {
              await client.read2File("${configs[3]}${candidate.name}", path);
            },
            importCandidate: (path, candidate, checkTimestamp) async {
              if (!stillCurrent()) return false;
              final result = await importBackupFileSafe(
                path,
                checkTimestamp: checkTimestamp,
                keepSyncConfig: true,
              );
              final accepted = await resolveWebDavPreUploadImport(
                result: result,
                candidate: candidate,
                path: path,
                stillCurrent: stillCurrent,
              );
              if (!accepted) {
                LogManager.addLog(
                  LogLevel.warning,
                  "Sync",
                  "Pre-upload merge candidate ${candidate.name} was rejected "
                  "(skippedByTimestamp: ${result.skippedByTimestamp}); "
                  "aborting upload and remote cleanup.",
                );
                return false;
              }
              return true;
            },
            cleanupTemp: _cleanupTempFile,
            isStillCurrent: stillCurrent,
          );
        } finally {
          suppressAutoUpload = prevSuppress;
        }
        if (!mergeOutcome.success) {
          if (mergeOutcome.rateLimited) {
            final cooldown = _rateLimitBackoff.recordRateLimit(DateTime.now());
            LogManager.addLog(
              LogLevel.warning,
              "Sync",
              "Pre-upload merge rate limited (429), backing off for ${cooldown.inSeconds}s.",
            );
            if (!isManual) scheduleAutoUpload();
          }
          LogManager.addLog(
            LogLevel.warning,
            "Sync",
            "Pre-upload merge failed for latest remote backup, aborting upload and remote cleanup: ${mergeOutcome.error ?? ''}",
          );
          return false;
        }
        LogManager.addLog(
          LogLevel.info,
          "Sync",
          "Merged remote backup ${mergeOutcome.importedName} before uploading.",
        );
        if (!stillCurrent()) return false;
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
      if (!stillCurrent()) return false;
      // 导出期间另一设备可能已上传。留到下次合并，不抢写新版本。
      final latest = await client.readDir(configs[3]);
      if (!stillCurrent()) return false;
      if (hasNewerRemoteBackup(
        latest.map((f) => f.name ?? ''),
        maxRemoteVersion,
      )) {
        if (!isManual) scheduleAutoUpload();
        return false;
      }
      if (!isManual && (!appdata.autoSyncEnabled || appdata.settings[45] != effectiveConfig)) return false;
      if (!stillCurrent()) return false;
      client.c.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        if (options.method == 'PUT') options.headers['If-None-Match'] = '*';
        handler.next(options);
      }));
      await client.writeFromFile(localZip, "${configs[3]}$uploadName");
      if (!stillCurrent()) return false;
      appdata.settings[46] = newVersion.toString();
      await appdata.updateSettings(false);
      await appdata.flushPendingSettingsWrite();
      _rateLimitBackoff.recordSuccess();
      _recordSyncedBaseline();

      // 自动修剪多余旧备份，仅保留最近 _maxRemoteBackups 份，防止长期堆积
      final allNamesAfterUpload = <String>{...remoteFileNames, uploadName};
      final expired = selectExpiredBackupsToRemove(
        allNamesAfterUpload,
        keepCount: _maxRemoteBackups,
      );
      for (final oldName in expired) {
        if (!stillCurrent()) break;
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
        if (!isManual) scheduleAutoUpload();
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

  /// [selectedBackupName] 是用户明确选中的旧备份候选文件名；只有显式提供时
  /// 才允许定向恢复旧备份，自动下载与未指定候选的手动恢复只尝试最新一份。
  static Future<bool> downloadData([
    String? config,
    String? selectedBackupName,
  ]) async {
    final savedConfigAtStart = appdata.settings[45];
    final entryBaseConfig = config ?? savedConfigAtStart;
    while (_isOperating) {
      await Future.delayed(const Duration(milliseconds: 100));
      // 等待期间账号配置切换：旧等待任务直接放弃，交给新账号自己的任务。
      if (config == null && appdata.settings[45] != entryBaseConfig) return false;
    }
    _isOperating = true;
    final prevSuppress = suppressAutoUpload;
    suppressAutoUpload = true;
    final isManual = config != null || selectedBackupName != null;
    try {
      if (!isManual && _rateLimitBackoff.isCoolingDown(DateTime.now())) {
        return false;
      }
      final effectiveConfig = config ?? appdata.settings[45];
      final configs = _parseSyncConfig(effectiveConfig);
      if (configs == null) return !isManual;
      final task = _beginTask(
        effectiveConfig,
        savedConfigAtStart: savedConfigAtStart,
        isManualExplicit: isManual,
      );
      bool stillCurrent() => _isTaskCurrent(task);
      if (!stillCurrent()) return false;
      LogManager.addLog(LogLevel.info, "network", "Downloading Data");
      var client = newClient(
        configs[0],
        user: configs[1],
        password: configs[2],
        debug: false,
      );
      client.setConnectTimeout(8000);
      client.setSendTimeout(60000);
      client.setReceiveTimeout(60000);
      try {
        var files = await client.readDir(configs[3]);
        if (!stillCurrent()) return false;
        final remoteNames = <String>[];
        for (var file in files) {
          var name = file.name;
          if (name != null) remoteNames.add(name);
        }
        final localVersion = int.tryParse(appdata.settings[46]) ?? 0;
        final plan = planWebDavDownload(
          remoteFileNames: remoteNames,
          localVersion: localVersion,
          isManual: isManual,
          selectedBackupName: selectedBackupName,
        );
        if (plan.action == WebDavDownloadPlanAction.failure) {
          LogManager.addLog(
            LogLevel.warning,
            "Sync",
            plan.message ?? "No available remote backup.",
          );
          return false;
        }
        if (plan.action == WebDavDownloadPlanAction.noUpdate) {
          LogManager.addLog(LogLevel.info, "Sync",
              "No updated version of data.\nStop downloading data.");
          // 无更新不重置空库保护基线。
          return true;
        }
        final cachePath = (await getApplicationCacheDirectory()).path;
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final outcome = await executeWebDavDownloadAttempt(
          plan: plan,
          allocateTempPath: (candidate) async =>
              '$cachePath/picadata_${stamp}_${candidate.version ?? 'legacy'}.tmp',
          downloadCandidate: (candidate, path) async {
            await client.read2File("${configs[3]}${candidate.name}", path);
          },
          importCandidate: (path, candidate, checkTimestamp) async {
            if (!stillCurrent()) {
              return const WebDavImportOutcome(success: false);
            }
            final result = await importBackupFileSafe(
              path,
              checkTimestamp: checkTimestamp,
              keepSyncConfig: true,
            );
            return WebDavImportOutcome(
              success: result.success,
              skippedByTimestamp: result.skippedByTimestamp,
            );
          },
          cleanupTemp: _cleanupTempFile,
          isStillCurrent: stillCurrent,
        );
        if (outcome.rateLimited) {
          final cooldown = _rateLimitBackoff.recordRateLimit(DateTime.now());
          LogManager.addLog(
            LogLevel.warning,
            "Sync",
            "WebDAV download rate limited (429), backing off for ${cooldown.inSeconds}s.",
          );
          return false;
        }
        if (!outcome.success) {
          LogManager.addLog(
            LogLevel.error,
            "Sync",
            "Failed to download latest backup from webdav server: ${outcome.error ?? ''}",
          );
          return false;
        }
        if (outcome.imported) {
          _rateLimitBackoff.recordSuccess();
          _recordSyncedBaseline();
        } else if (outcome.skippedByTimestamp) {
          LogManager.addLog(
            LogLevel.info,
            "Sync",
            "Remote backup ${outcome.candidateName} skipped by version check; keeping local data.",
          );
        }
        return true;
      } catch (e, s) {
        if (isRateLimitError(e)) {
          final cooldown = _rateLimitBackoff.recordRateLimit(DateTime.now());
          LogManager.addLog(
            LogLevel.warning,
            "Sync",
            "WebDAV request rate limited (429), backing off for ${cooldown.inSeconds}s.",
          );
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

  /// 列出远端合法备份候选（版本降序，旧版 picadata 最后兜底），
  /// 供显式旧备份选择使用；不自动选择或导入任何候选。
  static Future<List<WebDavBackupCandidate>> listRemoteBackupCandidates(
    String config,
  ) async {
    final listing = await _readRemoteBackupListing(config);
    return listing.candidates;
  }

  /// 仅从 WebDAV 拉取最新备份到本地缓存路径，供欢迎页与设置页做“体检预览后再确认导入”。
  static Future<String> downloadLatestBackupToCache(
    String config, {
    String? selectedBackupName,
  }) async {
    final listing = await _readRemoteBackupListing(config);
    final candidates = listing.candidates;
    String? fileName;
    if (selectedBackupName != null) {
      for (final candidate in candidates) {
        if (candidate.name == selectedBackupName) {
          fileName = candidate.name;
          break;
        }
      }
      if (fileName == null) {
        throw Exception('未找到指定的远端备份：$selectedBackupName');
      }
    } else if (candidates.isNotEmpty) {
      fileName = candidates.first.name;
    }
    if (fileName == null) {
      // 兼容仅存在旧版无编号 picadata 的服务器。
      for (final name in listing.names) {
        if (name == 'picadata' || name.endsWith('.picadata')) {
          fileName = name;
          break;
        }
      }
    }
    if (fileName == null) {
      throw Exception('远端未找到可用备份文件。');
    }
    final cachePath = (await getApplicationCacheDirectory()).path;
    final outPath =
        '$cachePath/webdav_migrate_${DateTime.now().millisecondsSinceEpoch}.picadata';
    await listing.client.read2File('${listing.remoteDir}$fileName', outPath);
    return outPath;
  }

  static void syncData() async {
    if (!appdata.autoSyncEnabled) return;
    final syncConfig = appdata.settings[45];
    if (_parseSyncConfig(syncConfig) == null) return;
    final task = _beginTask(
      syncConfig,
      savedConfigAtStart: syncConfig,
      isManualExplicit: false,
    );
    bool stillCurrent() => _isTaskCurrent(task);
    final context = App.globalContext;
    if (context == null || !context.mounted) return;
    final controller = showLoadingDialog(
      context,
      barrierDismissible: false,
      allowCancel: true,
      message: "同步数据中".tl,
      cancelButtonText: "隐藏".tl,
    );
    var succeeded = false;
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        if (!appdata.autoSyncEnabled || !stillCurrent()) return;
        if (_rateLimitBackoff.isCoolingDown(DateTime.now())) break;
        if (await downloadData()) {
          succeeded = true;
          break;
        }
        if (!stillCurrent()) return;
        if (attempt < 2 && !_rateLimitBackoff.isCoolingDown(DateTime.now())) {
          await Future<void>.delayed(Duration(seconds: 1 << attempt));
          if (!stillCurrent()) return;
        }
      }
    } catch (error) {
      LogManager.addLog(LogLevel.warning, 'Sync', '同步失败：${error.runtimeType}');
    } finally {
      controller.close();
    }
    if (!succeeded && context.mounted) {
      showToast(
        message: "下载数据失败, 请检查网络后重试".tl,
        trailing: Button.icon(
          onPressed: syncData,
          icon: const Icon(Icons.refresh),
        ),
      );
    }
  }
}
