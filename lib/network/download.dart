import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart' show showToast;
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_comments_helper.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/ohos_download_bridge.dart';
import 'package:pica_comic/foundation/ohos_path_provider.dart';
import 'package:pica_comic/foundation/platform_utils.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/eh_network/eh_download_model.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/eh_network/get_gallery_id.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_download_model.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_models.dart';
import 'package:pica_comic/network/htmanga_network/ht_download_model.dart';
import 'package:pica_comic/network/htmanga_network/models.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/network/nhentai_network/download.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/io_extensions.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/translations.dart';

import 'library_transfer.dart';
import 'nhentai_network/models.dart';
import 'picacg_network/models.dart';

typedef DownloadingCallback = void Function();

enum DownloadPathHealth { ready, missing, permissionDenied }

/// 旧版 info.json 迁移期间保留的待完成标记；只有存在该标记时，
/// 即使 download.db 已经创建也会继续完成旧记录迁移。
const legacyDownloadMigrationMarker = '.legacy-download-migration.pending';

class _QueueSaveSnapshot {
  const _QueueSaveSnapshot(this.path, this.data);

  final String path;
  final Map<String, dynamic> data;
}

class _QueueSnapshotRead {
  const _QueueSnapshotRead({
    required this.exists,
    required this.items,
    required this.bytes,
    required this.damaged,
  });

  final bool exists;
  final List<dynamic>? items;
  final List<int>? bytes;
  final bool damaged;
}

Future<_QueueSnapshotRead> _readQueueSnapshot(File file, String label) async {
  if (!await file.exists()) {
    return const _QueueSnapshotRead(
      exists: false,
      items: null,
      bytes: null,
      damaged: false,
    );
  }
  final bytes = await file.readAsBytes();
  String raw;
  var damaged = false;
  try {
    raw = utf8.decode(bytes);
  } catch (_) {
    // A crash during a non-atomic write can leave invalid UTF-8 bytes.
    // Keep the raw copy for inspection instead of failing manager startup.
    raw = utf8.decode(bytes, allowMalformed: true);
    damaged = true;
    LogManager.addLog(LogLevel.error, "下载队列", "$label编码损坏，已保留备份");
  }
  List<dynamic>? items;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['downloading'] is! List) {
      throw const FormatException('队列结构损坏');
    }
    items = decoded['downloading'] as List;
  } catch (e) {
    damaged = true;
    LogManager.addLog(LogLevel.error, "下载队列", "$label无法读取队列：$e");
  }
  return _QueueSnapshotRead(
    exists: true,
    items: items,
    bytes: bytes,
    damaged: damaged,
  );
}

Future<int> countDownloadedPages(Directory directory) async {
  final pages = <int>{};
  await for (final file in directory.list(followLinks: false)) {
    if (file is! File) continue;
    if (file.name.endsWith('.part') || file.name.endsWith('.tmp')) continue;
    final page = int.tryParse(file.name.split('.').first);
    if (page == null || page < 0) continue;
    try {
      // 跳过下载中断遗留的 0 字节坏文件。
      if (await file.length() == 0) continue;
    } catch (_) {
      continue;
    }
    pages.add(page);
  }
  return pages.length;
}

/// Share one directory scan across concurrent page requests. Only the requested
/// file is checked for size, not every image in a chapter on each cache miss.
class DownloadPageIndex {
  final _paths = <(String, int), File>{};
  final _scans = <String, Future<Map<int, File>>>{};

  Future<File> lookup(Directory folder, int index) async {
    final key = (folder.path, index);
    final cached = _paths.remove(key);
    if (cached != null && await _usable(cached)) {
      _remember(key, cached);
      return cached;
    }
    final scan = _scans.putIfAbsent(folder.path, () => _scan(folder)
        .whenComplete(() { _scans.remove(folder.path); }));
    final file = (await scan)[index];
    if (file != null && await _usable(file)) return file;
    _paths.remove(key);
    throw FileSystemException('找不到已下载的第${index + 1}页', folder.path);
  }

  void _remember((String, int) key, File file) {
    if (_paths.length >= 2000) _paths.remove(_paths.keys.first);
    _paths[key] = file;
  }

  Future<Map<int, File>> _scan(Directory folder) async {
    final found = <int, File>{};
    await for (final item in folder.list(followLinks: false)) {
      if (item is! File || item.name.endsWith('.part') || item.name.endsWith('.tmp')) continue;
      final page = int.tryParse(item.name.split('.').first);
      if (page == null || page < 0) continue;
      // A corrected download can have a different image extension.
      if (found.containsKey(page) && !await _usable(item)) continue;
      found[page] = item;
      _remember((folder.path, page), item);
    }
    return found;
  }

  Future<bool> _usable(File file) async {
    try {
      return await file.length() > 0;
    } on FileSystemException {
      return false;
    }
  }
}

class DownloadManager with _DownloadDb implements Listenable {
  static DownloadManager? cache;

  factory DownloadManager() => cache ?? (cache = DownloadManager._create());

  DownloadManager._create();

  ///下载目录
  @override
  String? path;

  ///下载目录健康状态
  DownloadPathHealth _pathHealth = DownloadPathHealth.ready;

  DownloadPathHealth get pathHealth => _pathHealth;

  ///用户配置的自定义下载目录（即使当前暂用默认目录也保留原值）
  String _configuredCustomPath = '';

  String get configuredCustomPath => _configuredCustomPath;

  void setPathHealth(DownloadPathHealth health, {String? customPath}) {
    _pathHealth = health;
    if (customPath != null) {
      _configuredCustomPath = customPath;
    }
    notifyListeners();
  }

  ///是否强制使用默认目录（同时保留 appdata.settings[22] 中的用户配置）
  bool _useDefaultPath = false;

  ///暂用默认目录继续工作，但不清空 appdata.settings[22] 中的自定义路径配置。
  Future<void> useDefaultPathKeepingConfig() async {
    final configured = appdata.settings[22];
    if (configured.isNotEmpty) {
      _configuredCustomPath = configured;
    }
    _useDefaultPath = true;
    await saveAndClose();
    await init();
    setPathHealth(DownloadPathHealth.ready, customPath: configured);
  }

  ///下载队列
  var downloading = Queue<DownloadingItem>();

  ///是否正在下载
  bool isDownloading = false;
  bool _finishing = false;
  DownloadingItem? _finishingTask;
  DownloadingItem? _canceledFinishingTask;

  ///是否出现了错误
  bool _error = false;

  ///是否出现了错误
  bool get error => _error;

  ///是否初始化
  bool _runInit = false;

  final List<VoidCallback> _listeners = [];

  @override
  void addListener(VoidCallback listener) {
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void notifyListeners() {
    for (final listener in _listeners.toList(growable: false)) {
      listener();
    }
  }

  ///获取下载目录
  Future<void> _getPath() async {
    final configured = appdata.settings[22];
    final useDefault = _useDefaultPath || configured.isEmpty;
    // checkDownloadPath 已判定自定义目录缺失或无权限时，保留用户配置并暂用默认目录，
    // 避免在失效的外置路径上重建空目录或让初始化整体失败。
    final configuredUnhealthy =
        !useDefault && _pathHealth != DownloadPathHealth.ready;
    if (useDefault || configuredUnhealthy) {
      path = await _resolveDefaultPath();
    } else {
      path = configured;
    }
    if (App.isIOS) {
      if (path!.startsWith('/var/mobile/Containers/Data/Application/')) {
        if (!Directory(path!).existsSync()) {
          path = await _resolveDefaultPath();
        }
      }
    }
    var dir = Directory(path!);
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    } catch (e) {
      if (useDefault || configuredUnhealthy) rethrow;
      // 自定义目录无法创建（被文件占用/权限不足）时保留配置并暂用默认目录。
      LogManager.addLog(LogLevel.warning, "IO",
          "下载目录不可用，已保留原配置并暂用默认目录: $configured ($e)");
      setPathHealth(DownloadPathHealth.missing, customPath: configured);
      path = await _resolveDefaultPath();
      dir = Directory(path!);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    }
    if (App.isAndroid) {
      var file = File("$path/.nomedia");
      if (!file.existsSync()) {
        await file.create();
      }
    }
  }

  ///解析默认下载目录（App 数据目录），OHOS 上会迁移旧版私有目录数据到公共目录。
  Future<String> _resolveDefaultPath() async {
    if (PlatformUtils.isOhos) {
      final legacyAppPath = await getApplicationSupportDirectory();
      final legacyPath = "${legacyAppPath.path}/download";
      final newPath = await OhosDownloadBridge.ensureDownloadDir() ??
          OhosPathProvider.sharedDownloadRoot;
      if (legacyPath != newPath) {
        final legacyDir = Directory(legacyPath);
        final newDir = Directory(newPath);
        final newDirIsEmpty = !newDir.existsSync() || newDir.listSync().isEmpty;
        if (legacyDir.existsSync() && newDirIsEmpty) {
          try {
            if (!newDir.existsSync()) {
              newDir.createSync(recursive: true);
            }
            await copyDirectory(legacyDir, newDir);
            await legacyDir.delete(recursive: true);
          } catch (e, s) {
            LogManager.addLog(LogLevel.error, "IO",
                "Failed to migrate OHOS downloads to public directory\n$e\n$s");
          }
        }
      }
      return newPath;
    }
    return "${App.dataPath}${pathSep}download";
  }

  bool _changingPath = false;

  bool get canRecoverBooks => !_changingPath && !_finishing &&
      path != null && pathHealth == DownloadPathHealth.ready &&
      pendingTransferTarget == null && downloading.isEmpty;

  Set<String> get reservedBookFolders => {
    for (final row in _downloadRecords.values)
      if (row['directory'] is String) sanitizeFileName(row['directory'] as String),
    for (final task in downloading)
      if (task.directory != null) task.directory!,
  };

  /// Stop the current transfer without treating maintenance as user cancellation.
  Future<void> saveAndClose() async {
    if (_finishing) throw StateError('正在保存下载记录，请稍后重试');
    final running = isDownloading;
    isDownloading = false;
    if (running) downloading.firstOrNull?.pause();
    try {
      await flushQueue();
      if (downloading.isNotEmpty) await _saveInfo();
    } catch (_) {
      if (running) start();
      rethrow;
    }
    dispose();
  }

  File get _transferJournal => File(p.join(App.dataPath, '.download-transfer.json'));

  String? get pendingTransferTarget {
    try {
      if (!_transferJournal.existsSync()) return null;
      final plan = jsonDecode(_transferJournal.readAsStringSync());
      return plan['to'] as String;
    } catch (_) {
      return null;
    }
  }

  Future<String> updatePath(String newPath, {bool transform = true,
      void Function(int done, int total)? progress}) async {
    if (_changingPath || _finishing) return '正在保存下载记录，请稍后重试';
    _changingPath = true;
    final previous = appdata.settings[22];
    final wasDefault = _useDefaultPath;
    final previousHealth = _pathHealth;
    final previousCustomPath = _configuredCustomPath;
    final running = isDownloading;
    final firstId = downloading.firstOrNull?.id;
    final source = path == null ? null : Directory(path!);
    var closed = false;
    try {
      final target = Directory(newPath.isEmpty ? await _resolveDefaultPath() : newPath);
      final same = source != null &&
          p.equals(p.normalize(source.absolute.path), p.normalize(target.absolute.path));
      if (same && !wasDefault) {
        appdata.settings[22] = newPath;
        _pathHealth = DownloadPathHealth.ready;
        _configuredCustomPath = newPath;
        notifyListeners();
        return 'ok';
      }
      if (source != null && transform && !same &&
          (p.isWithin(source.absolute.path, target.absolute.path) ||
              p.isWithin(target.absolute.path, source.absolute.path))) {
        return '新旧下载目录不能互相包含';
      }
      if (await _transferJournal.exists() && (!transform || same)) {
        throw const FileSystemException('请先完成上次下载目录转移');
      }
      await target.create(recursive: true);
      await saveAndClose();
      closed = true;
      LibraryTransfer? transfer;
      if (transform && !same && source != null) {
        transfer = LibraryTransfer(source, target, _transferJournal);
        await transfer.run(progress: progress);
      }
      _useDefaultPath = false;
      appdata.settings[22] = newPath;
      // 显式切换成功后必须清除旧的目录健康状态，否则 _getPath 会继续按旧状态
      // 回退默认目录，导致写入错误书库并在清理旧文件时误删数据。
      _pathHealth = DownloadPathHealth.ready;
      _configuredCustomPath = newPath;
      await init();
      if (!_ensureDownloadDb()) throw const FileSystemException('无法打开目标书库');
      if (path == null ||
          !p.equals(p.normalize(Directory(path!).absolute.path),
              p.normalize(target.absolute.path))) {
        throw const FileSystemException('无法启用目标下载目录');
      }
      if (transfer != null) {
        await appdata.updateSettings(false);
        await appdata.flushPendingSettingsWrite();
        final persisted = jsonDecode(await File(p.join(App.dataPath, 'settings')).readAsString());
        if (persisted[22] != newPath) throw const FileSystemException('保存下载目录失败');
        try {
          await transfer.finish();
        } on FileSystemException catch (e) {
          LogManager.addLog(LogLevel.warning, '下载目录', '旧文件未清理：$e');
        }
      }
      closed = false;
      notifyListeners();
      if (running && transform && firstId == downloading.firstOrNull?.id) start();
      return 'ok';
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, '下载目录', '$error\n$stack');
      appdata.settings[22] = previous;
      _useDefaultPath = wasDefault;
      _pathHealth = previousHealth;
      _configuredCustomPath = previousCustomPath;
      if (closed) {
        try {
          dispose();
          await init();
          if (running && firstId == downloading.firstOrNull?.id) start();
        } catch (restoreError, restoreStack) {
          LogManager.addLog(LogLevel.error, '下载目录',
              '恢复原下载目录失败：$restoreError\n$restoreStack');
        }
      }
      notifyListeners();
      if (_transferJournal.existsSync()) {
        return '转移未完成，部分文件可能已移至新目录。请保留两处文件，检查空间和权限后选择原目标继续转移';
      }
      return error is FileSystemException && error.osError == null
          ? error.message
          : '切换下载目录失败，已保留原文件，请检查目录权限和剩余空间';
    } finally {
      _changingPath = false;
    }
  }

  Future<void> _getInfo() async {
    final file = File("$path${pathSep}newDownload.json");
    final temp = File("${file.path}.tmp");
    final main = await _readQueueSnapshot(file, "队列文件");
    final pending = await _readQueueSnapshot(temp, "队列临时文件");
    // 未完成重命名的快照通常更新，但恢复或迁移可能留下过期临时文件。
    // 同一时间戳时按写入顺序优先采用已完整落盘的临时快照。
    final usePending = pending.items != null &&
        (main.items == null ||
            (!pending.damaged &&
                !(await temp.lastModified()).isBefore(await file.lastModified())));
    final source = usePending ? pending : main;
    var damaged = main.damaged || (usePending && pending.damaged);
    var entryDamaged = false;
    final existingIds = <String>{};
    if (source.items != null) {
      for (final item in source.items!) {
        try {
          final task =
              downloadingItemFromMap(item, _onFinish, _onError, _saveInfo);
          if (!existingIds.add(task.id)) {
            damaged = true;
            entryDamaged = true;
            LogManager.addLog(LogLevel.warning, "下载队列", "跳过重复任务：${task.id}");
            continue;
          }
          downloading.add(task);
        } catch (e) {
          damaged = true;
          entryDamaged = true;
          LogManager.addLog(LogLevel.warning, "下载队列", "跳过一条损坏的任务：$e");
        }
      }
    }
    final corruptBytes = main.damaged
        ? main.bytes
        : (entryDamaged || (usePending && pending.damaged))
            ? source.bytes
            : null;
    if (corruptBytes != null) {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      var backup = File('${file.path}.$stamp.corrupt');
      var suffix = 0;
      while (await backup.exists()) {
        backup = File('${file.path}.$stamp-${++suffix}.corrupt');
      }
      await backup.writeAsBytes(corruptBytes, flush: true);
    }
    if (usePending && !entryDamaged && !pending.damaged) {
      // 直接提交已验证的临时文件，避免重写期间再次中断而丢失它。
      await temp.rename(file.path);
    } else if (usePending || damaged || !main.exists) {
      await _saveInfo();
    }
    if (!usePending && await temp.exists()) {
      try {
        await temp.delete();
      } catch (e) {
        LogManager.addLog(LogLevel.warning, "下载队列", "无法清理临时队列文件：$e");
      }
    }
  }

  Future<void> _initDb() async {
    final rootPath = path!;
    final marker = File('$rootPath/$legacyDownloadMigrationMarker');
    final dbExists = File("$rootPath/download.db").existsSync();
    var migrationPending = await marker.exists();
    final shouldScanLegacy = migrationPending || !dbExists;
    final legacyEntries = <({List<Object?> row, File infoFile})>[];
    if (shouldScanLegacy) {
      final seenIds = <String>{};
      for (final entry in Directory(rootPath).listSync(followLinks: false)) {
        if (entry is! Directory) continue;
        final infoFile = File("${entry.path}/info.json");
        if (!infoFile.existsSync()) continue;
        try {
          final json = infoFile.readAsStringSync();
          final time = infoFile.lastModifiedSync();
          // 不重命名旧目录：保留原目录名作为目录字段，避免中断后 ID/目录映射丢失。
          final comic =
              _getComicFromJson(entry.name, json, time, entry.name);
          if (comic == null) continue;
          if (comic.id.isEmpty || !seenIds.add(comic.id)) {
            LogManager.addLog(LogLevel.warning, "IO",
                "跳过无效或重复的旧下载记录：${entry.name}");
            continue;
          }
          legacyEntries.add((
            row: <Object?>[
              comic.id,
              comic.name,
              comic.subTitle,
              time.millisecondsSinceEpoch,
              entry.name,
              comic.comicSize,
              jsonEncode(comic.toJson()),
            ],
            infoFile: infoFile,
          ));
        } catch (e, s) {
          // 单条损坏只跳过自身，保留其 info.json 供排查，不阻塞其它旧记录。
          LogManager.addLog(LogLevel.warning, "IO",
              "跳过损坏的旧下载记录：${entry.name}\n$e\n$s");
        }
      }
      if (legacyEntries.isNotEmpty && !migrationPending) {
        try {
          await marker.writeAsString('1', flush: true);
          migrationPending = true;
        } catch (e, s) {
          LogManager.addLog(LogLevel.error, "IO",
              "无法创建旧下载迁移标记，已保留旧数据等待下次重试：\n$e\n$s");
          _resetDownloadDb();
          return;
        }
      }
    }
    final rows = legacyEntries.map((entry) => entry.row).toList();
    try {
      await DatabaseGateway.instance.isolateOp(_downloadDbPath, (db) {
        db.execute('''
          create table if not exists download (
            id text primary key,
            title text,
            subtitle text,
            time int,
            directory text,
            size int,
            json text
          )
        ''');
        if (rows.isEmpty) return;
        db.execute('BEGIN TRANSACTION;');
        try {
          for (final row in rows) {
            // 重试只补缺失记录，不覆盖已存在或用户已编辑的记录。
            final existing = db.select(
                'select 1 from download where id = ? limit 1', [row[0]]);
            if (existing.isNotEmpty) continue;
            db.execute('''
              insert into download
              values (?,?,?,?,?,?,?)
            ''', row);
          }
          db.execute('COMMIT;');
        } catch (_) {
          db.execute('ROLLBACK;');
          rethrow;
        }
      });
      _downloadDbAvailable = true;
      await _reloadDownloadCache();
    } catch (e, s) {
      _resetDownloadDb();
      LogManager.addLog(LogLevel.error, "DownloadDb",
          "Failed to open download database: $e\n$s");
      return;
    }
    if (legacyEntries.isEmpty && !migrationPending) return;
    // 仅在事务提交并成功重载后清理旧元数据与迁移标记。
    for (final entry in legacyEntries) {
      try {
        if (await entry.infoFile.exists()) await entry.infoFile.delete();
      } catch (e) {
        LogManager.addLog(LogLevel.warning, "IO",
            "Failed to delete legacy download metadata: $e");
      }
    }
    try {
      if (await marker.exists()) await marker.delete();
    } catch (e) {
      LogManager.addLog(LogLevel.warning, "IO",
          "Failed to delete legacy download migration marker: $e");
    }
  }

  void dispose() {
    _runInit = false;
    if (isDownloading) downloading.firstOrNull?.pause();
    isDownloading = false;
    downloading.clear();
    _resetDownloadDb();
  }

  ///初始化下载管理器
  Future<void> init() async {
    if (_runInit) return;
    _runInit = true;
    try {
      await _getPath();
      await _getInfo();
      await _initDb();
      // A crash between persisting settings and clearing the journal leaves
      // a valid new library. Retire only the private marker, never user files.
      if (!_changingPath && _downloadDbAvailable && path != null &&
          _pathHealth == DownloadPathHealth.ready && pendingTransferTarget != null) {
        try {
          final actual = await Directory(path!).resolveSymbolicLinks();
          if (pendingTransferTarget == actual) await _transferJournal.delete();
        } on FileSystemException catch (e) {
          LogManager.addLog(LogLevel.warning, '下载目录', '保留转移记录：$e');
        }
      }
    } catch (_) {
      _runInit = false;
      downloading.clear();
      rethrow;
    }
  }

  /// 队列写盘状态：同一时刻只写一份，写入期间的多次保存合并为下一份最新快照。
  bool _saveLoopRunning = false;
  _QueueSaveSnapshot? _activeSaveSnapshot;
  _QueueSaveSnapshot? _pendingSaveSnapshot;
  Completer<void>? _activeSaveCompleter;
  Completer<void>? _pendingSaveCompleter;

  Future<void> flushQueue() async {
    final pending = _pendingSaveCompleter;
    final active = _activeSaveCompleter;
    if (pending != null) {
      await pending.future.then<void>((_) {}, onError: (Object _) {});
    } else if (active != null) {
      await active.future.then<void>((_) {}, onError: (Object _) {});
    }
  }

  ///储存当前的下载队列信息, 每完成一张图片的下载调用一次
  Future<void> _saveInfo() {
    notifyListeners();
    final savePath = path;
    if (savePath == null) {
      final failed = Completer<void>()..future.ignore();
      failed.completeError(StateError('下载目录尚未初始化'));
      return failed.future;
    }
    final _QueueSaveSnapshot snapshot;
    try {
      snapshot = _QueueSaveSnapshot(savePath, <String, dynamic>{
        "downloading": <Map<String, dynamic>>[
          for (final item in downloading) item.toMap(),
        ],
      });
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "IO",
          "Failed to snapshot download queue\n$e\n$s");
      final failed = Completer<void>()..future.ignore();
      failed.completeError(e, s);
      return failed.future;
    }
    if (_saveLoopRunning) {
      final pending = _pendingSaveCompleter;
      if (pending != null) {
        _pendingSaveSnapshot = snapshot;
        return pending.future;
      }
      final completer = Completer<void>()..future.ignore();
      _pendingSaveSnapshot = snapshot;
      _pendingSaveCompleter = completer;
      return completer.future;
    }
    _saveLoopRunning = true;
    final completer = Completer<void>()..future.ignore();
    _activeSaveSnapshot = snapshot;
    _activeSaveCompleter = completer;
    unawaited(_runSaveLoop());
    return completer.future;
  }

  Future<void> _runSaveLoop() async {
    try {
      while (true) {
        final snapshot = _activeSaveSnapshot!;
        final completer = _activeSaveCompleter!;
        try {
          await _writeInfoFile(snapshot);
          if (!completer.isCompleted) completer.complete();
        } catch (e, s) {
          if (!completer.isCompleted) completer.completeError(e, s);
        }
        final nextSnapshot = _pendingSaveSnapshot;
        if (nextSnapshot == null) break;
        _activeSaveSnapshot = nextSnapshot;
        _activeSaveCompleter = _pendingSaveCompleter;
        _pendingSaveSnapshot = null;
        _pendingSaveCompleter = null;
      }
    } finally {
      _activeSaveSnapshot = null;
      _activeSaveCompleter = null;
      _pendingSaveSnapshot = null;
      _pendingSaveCompleter = null;
      _saveLoopRunning = false;
    }
  }

  Future<void> _writeInfoFile(_QueueSaveSnapshot snapshot) async {
    final file = File("${snapshot.path}${pathSep}newDownload.json");
    final temp = File("${snapshot.path}${pathSep}newDownload.json.tmp");
    try {
      final dir = Directory(snapshot.path);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      await temp.writeAsString(const JsonEncoder().convert(snapshot.data),
          flush: true);
      await temp.rename(file.path);
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "IO",
          "Failed to save download queue\n$e\n$s");
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// move comic to first
  void moveToFirst(DownloadingItem item) {
    if (identical(downloading.firstOrNull, item)) {
      return;
    }
    pause();
    _removeTask(item);
    downloading.addFirst(item);
    start();
  }

  void _removeTask(DownloadingItem task) {
    downloading.removeWhere((item) => identical(item, task));
  }

  void _stopTask(DownloadingItem task) {
    try {
      final replaced = downloading
          .any((item) => !identical(item, task) && item.id == task.id);
      // Eh 归档任务的 stop 会直接删目录且不经过基类保护，改由 pause 保留新任务文件。
      if (replaced && task is EhDownloadingItem) {
        task.pause();
      } else {
        task.stop();
      }
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, '下载取消', '$error\n$stack');
    }
  }

  String generateId(String source, String id) {
    var comicSource = ComicSource.find(source);
    if (comicSource?.matchBriefIdReg != null) {
      id = RegExp(comicSource!.matchBriefIdReg!).firstMatch(id)!.group(1)!;
    }
    return switch (source) {
      'picacg' => id,
      'ehentai' => RegExp(r'/g/(\d+)/').firstMatch(id)?.group(1) ?? id,
      'jm' => 'jm${id.replaceFirst(RegExp(r'^jm'), '')}',
      'hitomi' =>
        'hitomi${RegExp(r'(\d+)\.html').firstMatch(id)?.group(1) ?? id}',
      'htmanga' => 'Ht$id',
      'nhentai' => 'nhentai${id.replaceFirst(RegExp(r'^(?:nhentai|nh)'), '')}',
      _ => "$source-$id",
    };
  }

  ///当一个下载任务完成时, 调用此函数
  void _onFinish() {
    unawaited(_finishHead());
  }

  /// 测试用入口：等待队首任务的入库提交边界完成。
  @visibleForTesting
  Future<void> finishHeadForTest() => _finishHead();

  /// 测试用钩子：注入取消入库后的数据库回滚实现或异常。
  @visibleForTesting
  Future<void> Function(String id, Map<String, Object?>? previousRecord)?
      restoreDownloadRecordForTest;

  /// 测试用钩子：拦截取消回滚失败的用户告警通知。
  @visibleForTesting
  void Function(String id, Object error)? onCancelRollbackFailureForTest;

  void _notifyCancelRollbackFailure(String id, Object error) {
    final hook = onCancelRollbackFailureForTest;
    if (hook != null) {
      hook(id, error);
      return;
    }
    try {
      showToast(message: '取消下载时回滚记录失败，请检查已下载列表'.tl);
    } catch (_) {}
  }

  Future<void> _finishHead() async {
    if (downloading.isEmpty || _finishing) return;
    _finishing = true;
    final task = downloading.first;
    _finishingTask = task;
    var restoreFailed = false;
    late final DownloadedItem downloadedItem;
    try {
      downloadedItem = await task.toDownloadedItem();
      if (!identical(downloading.firstOrNull, task)) return;
      if (!_ensureDownloadDb()) throw StateError('无法打开下载记录，已保留下载进度');
      final previousRecord = _snapshotDownloadRecord(downloadedItem.id);
      await _addToDb(downloadedItem, task.directory!);
      // 提交边界：数据库写入是异步的；若期间任务被取消或移出队首，
      // 必须回滚本次写入，避免留下指向已删除目录的幽灵记录。
      if (!identical(downloading.firstOrNull, task)) {
        try {
          final restoreHook = restoreDownloadRecordForTest;
          if (restoreHook != null) {
            await restoreHook(downloadedItem.id, previousRecord);
          } else {
            await _restoreDownloadRecord(downloadedItem.id, previousRecord);
          }
        } catch (error, stack) {
          restoreFailed = true;
          LogManager.addLog(
            LogLevel.error,
            '下载取消回滚',
            '取消任务 ${downloadedItem.id} 时回滚下载记录失败：$error\n$stack',
          );
          _notifyCancelRollbackFailure(downloadedItem.id, error);
        }
        return;
      }
      downloading.removeFirst();
      await _saveInfo();
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, '下载入库', '$error\n$stack');
      if (identical(downloading.firstOrNull, task)) _onError();
      return;
    } finally {
      _finishing = false;
      _finishingTask = null;
      final canceled = _canceledFinishingTask;
      _canceledFinishingTask = null;
      if (identical(canceled, task)) {
        if (restoreFailed) {
          // 数据库未能撤销新记录时保留磁盘目录，避免留下指向已删目录的幽灵记录。
          try {
            task.pause();
          } catch (error, stack) {
            LogManager.addLog(LogLevel.error, '下载取消', '$error\n$stack');
          }
          StateController.findOrNull<DownloadPageLogic>()?.refresh();
        } else {
          // 清理推迟到提交或回滚完成之后，避免先删文件再写库。
          _stopTask(task);
        }
      }
      // A cancellation or reorder during the database write must not stall the queue.
      if (isDownloading && !identical(downloading.firstOrNull, task)) {
        _advanceQueue();
      }
      notifyListeners();
    }
    StateController.findOrNull<DownloadPageLogic>()?.refresh();
    StateController.findOrNull(tag: "me_page_downloads")?.update();
    try {
      await task.saveChapterComments();
      if (appdata.settings.length > 104 && appdata.settings[104] == "1") {
        await ComicCommentsHelper.fetchAndSave(downloadedItem);
      }
    } catch (error) {
      LogManager.addLog(LogLevel.warning, '保存章节评论', error.toString());
    }
  }

  ///暂停下载
  void pause() {
    isDownloading = false;
    if (downloading.isEmpty) return;
    downloading.first.pause();
    unawaited(_saveInfo().catchError((Object _) {}));
  }

  ///出现错误时调用此函数
  void _onError() {
    pause();
    _error = true;
    notifications.sendNotification("下载出错".tl, "点击查看详情".tl);
    notifyListeners();
  }

  ///开始或继续下载
  void start() {
    _error = false;
    if (downloading.isEmpty) return;
    if (_finishing) {
      // 入库提交期间只记录运行意图，由 _finishHead 收尾后统一推进一次。
      isDownloading = true;
      return;
    }
    if (isDownloading) return;
    isDownloading = true;
    _advanceQueue();
  }

  /// 队首变化后统一推进：空队列结束进度，否则仅在运行态启动新队首。
  void _advanceQueue() {
    if (downloading.isEmpty) {
      isDownloading = false;
      notifications.endProgress();
    } else if (isDownloading && !_finishing) {
      downloading.first.start();
    }
  }

  ///取消指定的下载
  void cancel(String id) {
    final task = downloading.where((item) => item.id == id).firstOrNull;
    if (task == null) return;
    final wasFirst = identical(task, downloading.first);
    if (wasFirst) {
      _error = false;
    }
    if (_finishing && identical(task, _finishingTask)) {
      // 入库提交中（即使 moveToFirst 后已不在队首）：先移出队列并记下取消请求，
      // 由 _finishHead 在数据库写入完成后回滚记录，再统一停止任务并推进下一项。
      _canceledFinishingTask = task;
      _removeTask(task);
      if (wasFirst && downloading.isEmpty) {
        isDownloading = false;
        notifications.endProgress();
      }
      _saveInfo();
      return;
    }
    // 先按对象身份移出队列，让 stop 能识别同 id 新任务接替并保留共享目录。
    _removeTask(task);
    // 无论是否队首，手动取消都必须终止该任务自己的重试与过期回调。
    _stopTask(task);
    // 只有队首被移除时才可能为空或需要推进；队尾取消保留当前运行任务。
    if (wasFirst) {
      _advanceQueue();
    }
    _saveInfo();
  }

  Future<DownloadedItem?> getComicOrNull(String id) async {
    return _getComicWithDb(id);
  }

  /// 更新已下载漫画的章节列表
  void updateComic(DownloadedItem item) {
    unawaited(
        _addToDb(item, item.directory ?? getDirectory(item.id), item.time));
  }

  ///删除已下载的漫画
  Future<void> delete(List<String> ids) async {
    for (var id in ids) {
      final directory = getDirectory(id);
      await _deleteFromDb(id);
      var comic = Directory("$path/$directory");
      try {
        await comic.delete(recursive: true);
      } catch (e) {
        if (e is PathNotFoundException) {
          //忽略
        } else {
          rethrow;
        }
      }
    }
    notifyListeners();
    StateController.findOrNull(tag: "me_page_downloads")?.update();
  }

  /// return error message when error, or null if success.
  Future<String?> deleteEpisode(DownloadedItem comic, int ep) async {
    try {
      if (comic.downloadedEps.length == 1) {
        return "Delete Error: only one downloaded episode";
      }
      if (Directory("$path/${getDirectory(comic.id)}/${ep + 1}").existsSync()) {
        Directory("$path/${getDirectory(comic.id)}/${ep + 1}")
            .deleteSync(recursive: true);
      }
      var size = Directory("$path/${getDirectory(comic.id)}").getMBSizeSync();
      comic.downloadedEps.remove(ep);
      comic.comicSize = size;
      await _addToDb(
          comic, comic.directory ?? getDirectory(comic.id), comic.time);
      return null;
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "IO", "$e/n$s");
      return e.toString();
    }
  }

  /// 获取漫画章节的长度, 适用于有章节的漫画
  Future<int> getEpLength(String id, int ep) async {
    var directory = Directory("$path/${getDirectory(id)}/$ep");
    return countDownloadedPages(directory);
  }

  /// 获取漫画的长度, 适用于无章节的漫画
  Future<int> getComicLength(String id) async {
    var directory = Directory("$path/${getDirectory(id)}");
    return countDownloadedPages(directory);
  }

  ///获取图片, 对于无章节的漫画, ep参数为0
  File getImage(String id, int ep, int index) {
    String downloadPath;
    if (ep == 0) {
      downloadPath = "$path/${getDirectory(id)}/";
    } else {
      downloadPath = "$path/${getDirectory(id)}/$ep/";
    }
    for (var file in Directory(downloadPath).listSync()) {
      if (file.uri.pathSegments.last.replaceFirst(RegExp(r"\..+"), "") ==
          index.toString()) {
        return file as File;
      }
    }
    throw Exception("File not found");
  }

  final _pageIndex = DownloadPageIndex();

  Future<File> getImageAsync(String id, int ep, int index) async {
    String downloadPath;
    if (ep == 0) {
      downloadPath = "$path/${getDirectory(id)}/";
    } else {
      downloadPath = "$path/${getDirectory(id)}/$ep/";
    }
    return _pageIndex.lookup(Directory(downloadPath), index);
  }

  ///获取封面, 所有漫画源通用
  File getCover(String id) {
    return File("$path/${getDirectory(id)}/cover.jpg");
  }
}

DownloadingItem downloadingItemFromMap(
    Map<String, dynamic> map,
    void Function() whenFinish,
    void Function() whenError,
    Future<void> Function() updateInfo) {
  switch (map["type"]) {
    case 0:
      return _LegacyScriptDownloading(PicDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]));
    case 1:
      final task = EhDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
      return task.downloadType == 0 ? _LegacyScriptDownloading(task) : task;
    case 2:
      // 禁漫是内置源，没有可加载的脚本；直接恢复 JM 下载任务，
      // 避免被旧脚本包装器以“请先添加对应漫画源”直接停掉。
      return JmDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 3:
      return _LegacyScriptDownloading(HitomiDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]));
    case 4:
      return _LegacyScriptDownloading(DownloadingHtComic.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]));
    case 5:
      return _LegacyScriptDownloading(NhentaiDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]));
    case 6:
      if (map['archiveUrl'] is String) {
        return CustomArchiveDownloadingItem.fromMap(
            map, whenFinish, whenError, updateInfo, map['id']);
      }
      return CustomDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 7:
      return FavoriteDownloading.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    default:
      throw UnimplementedError();
  }
}

// Keep legacy IDs, directories and progress; only network loading uses scripts.
class _LegacyScriptDownloading extends DownloadingItem {
  _LegacyScriptDownloading(this._legacy)
      : super.fromMap(_legacy.toMap(), _legacy.onFinish, _legacy.onError,
            _legacy.updateInfo);

  DownloadingItem _legacy;
  ComicSource? _source;
  ComicInfoData? _info;
  final _chapterIds = <int, String?>{};
  int _generation = 0;

  String get sourceKey => type.name;

  String get comicId => switch (_legacy) {
        PicDownloadingItem item => item.comic.id,
        EhDownloadingItem item => item.gallery.link,
        JmDownloadingItem item => item.comic.id,
        HitomiDownloadingItem item => item.comic.id,
        DownloadingHtComic item => item.comic.id,
        NhentaiDownloadingItem item => item.comic.id,
        _ => throw StateError('Unsupported legacy download'),
      };

  @override
  String get title => _legacy.title;

  @override
  String get cover => _info?.cover ?? _legacy.cover;

  @override
  void start() async {
    final generation = ++_generation;
    // The manager sets its running flag after calling start().
    await Future<void>.value();
    if (generation != _generation) return;
    final source = ComicSource.find(sourceKey);
    if (source == null || source.isBuiltIn) {
      showToast(message: '${'请先添加对应漫画源'.tl}: $sourceKey');
      onError?.call();
      return;
    }
    super.start();
  }

  @override
  void pause() {
    _generation++;
    super.pause();
  }

  @override
  void stop() {
    _generation++;
    super.stop();
  }

  @override
  Future<void> onStart() async {
    final generation = _generation;
    final source = ComicSource.find(sourceKey);
    if (source == null || source.isBuiltIn) {
      throw '请先添加对应漫画源'.tl;
    }
    if (source.loadComicInfo == null || source.loadComicPages == null) {
      throw '漫画源不支持下载'.tl;
    }
    final res = await source.loadComicInfo!(comicId);
    if (generation != _generation) return;
    if (res.error) throw res.errorMessageWithoutNull;
    final info = res.data;
    final chapters = info.chapters?.allChapters;
    final oldMap = _legacy.toMap();
    final oldLinks = links;
    final slots = oldLinks?.keys.toList() ??
        (haveEps
            ? List<int>.from(oldMap['_downloadEps']).map((i) => i + 1).toList()
            : [0]);
    final refreshed = <int, List<String>>{};
    final ids = <int, String?>{};
    for (final slot in slots) {
      String? epId;
      if (haveEps) {
        if (_legacy case JmDownloadingItem item) {
          epId = item.comic.series[slot] ?? item.comic.id;
          if (chapters != null && !chapters.containsKey(epId)) {
            throw '旧下载章节与漫画源不匹配，已保留下载进度'.tl;
          }
        } else {
          epId = slot.toString();
          if (chapters == null || !chapters.containsKey(epId)) {
            throw '旧下载章节与漫画源不匹配，已保留下载进度'.tl;
          }
        }
      } else if (chapters != null) {
        if (chapters.length != 1) {
          throw '旧下载章节与漫画源不匹配，已保留下载进度'.tl;
        }
        epId = chapters.keys.single;
      }
      final pages = await source.loadComicPages!(comicId, epId);
      if (generation != _generation) return;
      if (pages.error) throw pages.errorMessageWithoutNull;
      // Existing page offsets must not silently point at a different page list.
      final hasProgress = downloadedPages > 0 ||
          (toBaseMap()['finishedTasks'] as List).isNotEmpty;
      if (oldLinks != null &&
          hasProgress &&
          oldLinks[slot]?.length != pages.data.length) {
        throw '漫画页数已变化，已保留旧下载文件和进度'.tl;
      }
      refreshed[slot] = pages.data;
      ids[slot] = epId;
    }
    if (!identical(source, ComicSource.find(sourceKey))) {
      throw '请先添加对应漫画源'.tl;
    }
    if (_legacy is PicDownloadingItem) {
      final titles =
          List.generate(chapters!.length, (i) => chapters[(i + 1).toString()]);
      if (titles.any((title) => title == null)) {
        throw '旧下载章节与漫画源不匹配，已保留下载进度'.tl;
      }
      _legacy = PicDownloadingItem.fromMap(
          {...oldMap, '_eps': titles.cast<String>()},
          onFinish!,
          onError!,
          updateInfo!,
          id);
    } else if (_legacy case JmDownloadingItem item) {
      if (item.comic.series.isEmpty) item.comic.series[1] = comicId;
    }
    _source = source;
    _info = info;
    _chapterIds
      ..clear()
      ..addAll(ids);
    links = refreshed;
    await super.onStart();
    await updateInfo?.call();
  }

  @override
  Future<Map<int, List<String>>> getLinks() async => links!;

  @override
  Future<Stream<DownloadProgress>> downloadImage(String link) async {
    if (!identical(_source, ComicSource.find(sourceKey))) {
      throw '请先添加对应漫画源'.tl;
    }
    final slot = links!.keys.elementAt(downloadingEp);
    return ImageManager()
        .getCustomImage(link, comicId, _chapterIds[slot] ?? comicId, sourceKey);
  }

  @override
  Future<void> downloadCover() async {
    final file = File('$path/cover.jpg');
    if (await hasCompleteImage(file)) return;
    DownloadProgress? result;
    await for (final progress
        in ImageManager().getCustomThumbnail(cover, sourceKey, headers)) {
      if (progress.finished) result = progress;
    }
    if (result == null) {
      throw StateError('Cover download did not complete');
    }
    final bytes = result.data ?? await result.getFile().readAsBytes();
    await writeDownloadedImage(file, bytes);
  }

  @override
  Map<String, dynamic> toMap() => {..._legacy.toMap(), ...toBaseMap()};

  @override
  Future<DownloadedItem> toDownloadedItem() async {
    _legacy.directory = directory;
    return await _legacy.toDownloadedItem();
  }
}

extension AddDownloadExt on DownloadManager {
  ///添加哔咔漫画下载
  void addPicDownload(ComicItem comic, List<int> downloadEps) {
    downloading.addLast(PicDownloadingItem(
        comic, downloadEps, _onFinish, _onError, _saveInfo, comic.id));
    _saveInfo();
    if (!isDownloading) start();
  }

  ///添加E-Hentai下载
  void addEhDownload(Gallery gallery, [int type = 0]) {
    final id = getGalleryId(gallery.link);
    downloading.addLast(
        EhDownloadingItem(gallery, _onFinish, _onError, _saveInfo, id, type));
    _saveInfo();
    if (!isDownloading) start();
  }

  ///添加禁漫下载
  void addJmDownload(JmComicInfo comic, List<int> downloadEps) {
    downloading.addLast(JmDownloadingItem(
        comic, downloadEps, _onFinish, _onError, _saveInfo, "jm${comic.id}"));
    _saveInfo();
    if (!isDownloading) start();
  }

  ///添加Hitomi下载
  void addHitomiDownload(HitomiComic comic, String cover, String link) {
    final id = "hitomi${comic.id}";
    downloading.addLast(HitomiDownloadingItem(
        comic, cover, link, _onFinish, _onError, _saveInfo, id));
    _saveInfo();
    if (!isDownloading) start();
  }

  ///添加绅士漫画下载
  void addHtDownload(HtComicInfo comic) {
    final id = "Ht${comic.id}";
    downloading
        .addLast(DownloadingHtComic(comic, _onFinish, _onError, _saveInfo, id));
    _saveInfo();
    if (!isDownloading) start();
  }

  void addNhentaiDownload(NhentaiComic comic) {
    final id = "nhentai${comic.id}";
    downloading.addLast(
        NhentaiDownloadingItem(comic, _onFinish, _onError, _saveInfo, id));
    _saveInfo();
    if (!isDownloading) start();
  }

  void addCustomDownload(ComicInfoData comic, List<int> downloadEps,
      {String? archiveUrl}) {
    var id = generateId(comic.sourceKey, comic.comicId);
    if (downloading.any((item) => item.id == id)) return;
    if (archiveUrl != null) {
      final uri = Uri.tryParse(archiveUrl);
      if (uri == null ||
          uri.host.isEmpty ||
          !const ['http', 'https'].contains(uri.scheme)) {
        throw ArgumentError('Invalid archive URL');
      }
      if (isExists(id) || downloading.any((item) => item.id == id)) return;
      downloading.addLast(CustomArchiveDownloadingItem(
          comic, archiveUrl, _onFinish, _onError, _saveInfo, id));
    } else {
      downloading.addLast(CustomDownloadingItem(
          comic, downloadEps, _onFinish, _onError, _saveInfo, id));
    }
    _saveInfo();
    if (!isDownloading) start();
  }

  void addFavoriteDownload(FavoriteItem comic) {
    final source = comic.type.comicSource;
    if (source.isBuiltIn) throw "Comic Source Not Found: ${source.key}";
    var id = generateId(source.key, comic.target);
    downloading.addLast(
        FavoriteDownloading(comic, _onFinish, _onError, _saveInfo, id));
    _saveInfo();
    if (!isDownloading) start();
  }
}

DownloadedItem? _getComicFromJson(String id, String json, DateTime time,
    [String? directory]) {
  DownloadedItem comic;
  try {
    final data = jsonDecode(json);
    if (data is Map &&
        data['sourceKey'] is String &&
        data['comicId'] is String) {
      comic = CustomDownloadedItem.fromJson(Map<String, dynamic>.from(data));
    } else if (id.contains('-')) {
      comic = CustomDownloadedItem.fromJson(data);
    } else if (id.startsWith("jm")) {
      comic = DownloadedJmComic.fromMap(jsonDecode(json));
    } else if (id.startsWith("hitomi")) {
      comic = DownloadedHitomiComic.fromMap(jsonDecode(json));
    } else if (id.startsWith("nhentai")) {
      comic = NhentaiDownloadedComic.fromJson(jsonDecode(json));
    } else if (id.startsWith("Ht")) {
      comic = DownloadedHtComic.fromJson(jsonDecode(json));
    } else if (id.isNum) {
      comic = DownloadedGallery.fromJson(jsonDecode(json));
    } else {
      comic = DownloadedComic.fromJson(jsonDecode(json));
    }
    comic.time = time;
    comic.directory = directory;
    return comic;
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "IO", "Failed to get a downloaded comic info:\n$e\n$s");
    return null;
  }
}

abstract mixin class _DownloadDb {
  String? get path;

  String get _downloadDbPath => "$path/download.db";

  bool _downloadDbAvailable = false;
  bool _downloadDbWarningShown = false;
  Map<String, Map<String, Object?>> _downloadRecords = {};

  static final _cache = <String, String>{};

  bool _ensureDownloadDb() {
    if (_downloadDbAvailable) {
      return true;
    }
    if (!_downloadDbWarningShown) {
      _downloadDbWarningShown = true;
      LogManager.addLog(LogLevel.warning, "DownloadDb",
          "Download database is unavailable. Some download features are disabled.");
    }
    return false;
  }

  void _resetDownloadDb() {
    _downloadDbAvailable = false;
    _downloadRecords = {};
    _cache.clear();
  }

  Future<void> _reloadDownloadCache() async {
    final rows =
        await DatabaseGateway.instance.isolateOp(_downloadDbPath, (db) {
      return db
          .select('''
        select id, title, subtitle, time, directory, size, json from download
      ''')
          .map((row) => <String, Object?>{
                'id': row['id'],
                'title': row['title'],
                'subtitle': row['subtitle'],
                'time': row['time'],
                'directory': row['directory'],
                'size': row['size'],
                'json': row['json'],
              })
          .toList();
    });
    _downloadRecords = {
      for (final row in rows) row['id'] as String: row,
    };
  }

  Future<void> _addToDb(DownloadedItem item, String directory,
      [DateTime? time]) async {
    if (!_ensureDownloadDb()) {
      return;
    }
    final record = <String, Object?>{
      'id': item.id,
      'title': item.name,
      'subtitle': item.subTitle,
      'time': (time ?? DateTime.now()).millisecondsSinceEpoch,
      'directory': directory,
      'size': item.comicSize,
      'json': jsonEncode(item.toJson()),
    };
    await DatabaseGateway.instance.isolateOp(_downloadDbPath, (db) {
      db.execute('''
        insert or replace into download
        values (?,?,?,?,?,?,?)
      ''', [
        record['id'],
        record['title'],
        record['subtitle'],
        record['time'],
        record['directory'],
        record['size'],
        record['json'],
      ]);
    });
    _downloadRecords[item.id] = record;
    _cache.remove(item.id);
  }

  Map<String, Object?>? _snapshotDownloadRecord(String id) {
    final record = _downloadRecords[id];
    return record == null ? null : Map<String, Object?>.of(record);
  }

  /// 仅撤销本次未提交的插入/替换，恢复写入前的记录（不存在则删除）。
  Future<void> _restoreDownloadRecord(
      String id, Map<String, Object?>? record) async {
    if (!_downloadDbAvailable) return;
    await DatabaseGateway.instance.isolateOp(_downloadDbPath, (db) {
      if (record == null) {
        db.execute('delete from download where id = ?', [id]);
      } else {
        db.execute('''
          insert or replace into download
          values (?,?,?,?,?,?,?)
        ''', [
          record['id'],
          record['title'],
          record['subtitle'],
          record['time'],
          record['directory'],
          record['size'],
          record['json'],
        ]);
      }
    });
    if (record == null) {
      _downloadRecords.remove(id);
    } else {
      _downloadRecords[id] = record;
    }
    _cache.remove(id);
  }

  /// 已提交到下载库的章节下标（从 0 开始），用于取消时保护既有章节目录。
  Set<int> committedDownloadedEps(String id) {
    return tryCommittedDownloadedEps(id) ?? const <int>{};
  }

  bool get downloadDbAvailable => _downloadDbAvailable;

  bool get downloadDbFileExists {
    final rootPath = path;
    return rootPath != null && File("$rootPath/download.db").existsSync();
  }

  bool hasDownloadRecord(String id) =>
      _downloadDbAvailable && _downloadRecords.containsKey(id);

  /// 已提交章节；记录不存在为空集，数据库不可用或记录解析失败返回 null。
  Set<int>? tryCommittedDownloadedEps(String id) {
    if (!_downloadDbAvailable) return null;
    final record = _downloadRecords[id];
    if (record == null) return const <int>{};
    try {
      final comic = _comicFromRecord(record);
      return comic?.downloadedEps.toSet();
    } catch (_) {
      return null;
    }
  }

  bool isExists(String id) {
    return _ensureDownloadDb() && _downloadRecords.containsKey(id);
  }

  Future<void> _deleteFromDb(String id) async {
    if (!_ensureDownloadDb()) {
      return;
    }
    await DatabaseGateway.instance.isolateOp(_downloadDbPath, (db) {
      db.execute('''
        delete from download
        where id = ?
      ''', [id]);
    });
    _downloadRecords.remove(id);
    _cache.remove(id);
  }

  DownloadedItem? _getComicWithDb(String id) {
    if (!_ensureDownloadDb()) {
      return null;
    }
    final record = _downloadRecords[id];
    return record == null ? null : _comicFromRecord(record);
  }

  DownloadedItem? _comicFromRecord(Map<String, Object?> record) {
    return _getComicFromJson(
      record['id'] as String,
      record['json'] as String,
      DateTime.fromMillisecondsSinceEpoch(record['time'] as int),
      record['directory'] as String?,
    );
  }

  int get total => _ensureDownloadDb() ? _downloadRecords.length : 0;

  /// order: time, title, subtitle, size
  List<DownloadedItem> getAll(
      [String order = 'time', String direction = 'desc']) {
    if (!_ensureDownloadDb()) {
      return [];
    }
    final records = _downloadRecords.values.toList();
    records.sort((a, b) {
      final result = switch (order) {
        'title' =>
          (a['title'] as String? ?? '').compareTo(b['title'] as String? ?? ''),
        'subtitle' => (a['subtitle'] as String? ?? '')
            .compareTo(b['subtitle'] as String? ?? ''),
        'size' => (a['size'] as num? ?? 0).compareTo(b['size'] as num? ?? 0),
        _ => (a['time'] as int).compareTo(b['time'] as int),
      };
      return direction == 'asc' ? result : -result;
    });
    return records
        .map(_comicFromRecord)
        .where((comic) => comic != null)
        .cast<DownloadedItem>()
        .toList();
  }

  String getDirectory(String id) {
    var directory = _cache[id];
    if (directory == null) {
      if (!_ensureDownloadDb()) {
        return _findAccurateDirectory(id);
      }
      final stored = _downloadRecords[id]?['directory'] as String?;
      if (stored == null) {
        throw Exception("Directory not found for id: $id");
      }
      directory = _findAccurateDirectory(stored);
      if (_cache.length > 50) {
        _cache.remove(_cache.keys.first);
      }
      _cache[id] = directory;
    }
    return directory;
  }

  String _findAccurateDirectory(String directory) {
    final sanitized = sanitizeFileName(directory);
    // 拒绝 "." / ".." 等会逃出下载根目录的名称，避免误删外置目录内容。
    if (sanitized == '.' || sanitized == '..') {
      throw const FileSystemException('非法的下载目录名');
    }
    return sanitized;
  }
}
