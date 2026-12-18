import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:pica_comic/foundation/animated_image_accelerator.dart';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/comic_details_cache.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/appdata_rollback_state.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/platform_utils.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/utils/comic_info_xml.dart';
import 'package:pica_comic/utils/io_extensions.dart';
import 'package:pica_comic/utils/zip_utils.dart';

import '../foundation/app.dart';

Future<double> getFolderSize(Directory path) async {
  double total = 0;
  for (var f in path.listSync(recursive: true)) {
    if (FileSystemEntity.typeSync(f.path) == FileSystemEntityType.file) {
      total += File(f.path).lengthSync() / 1024 / 1024;
    }
  }
  return total;
}

Future<bool> exportComic(String id, String name,
    [List<String>? epNames,
    String extension = 'zip',
    String? comicInfoXml]) async {
  try {
    name = sanitizeFileName(name, maxLength: 251);
    var data = ExportComicData(
      id,
      downloadManager.path!,
      name,
      epNames,
      downloadManager.getDirectory(id),
      extension: extension,
      comicInfoXml: comicInfoXml,
    );
    var res = await compute(runningExportComic, data);
    if (!res) {
      return false;
    }

    final fileNameWithExt = '$name.$extension';
    final localOutPath = '${data.path}$pathSep$fileNameWithExt';
    if (PlatformUtils.isOhos) {
      await FilePicker.platform.saveFile(
        fileName: fileNameWithExt,
        type: FileType.any,
        bytes: await File(localOutPath).readAsBytes(),
      );
    } else if (App.isMobile) {
      var params = SaveFileDialogParams(sourceFilePath: localOutPath);
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final FileSaveLocation? result =
          await getSaveLocation(suggestedName: fileNameWithExt);

      if (result != null) {
        final String mimeType = extension == 'cbz'
            ? 'application/vnd.comicbook+zip'
            : 'application/zip';
        final XFile textFile = XFile(localOutPath, mimeType: mimeType);
        await textFile.saveTo(result.path);
      }
    }

    var file = File(localOutPath);
    if (file.existsSync()) {
      file.delete();
    }
    return true;
  } catch (e) {
    return false;
  }
}

/// 导出为标准 `.cbz` 漫画压缩包，并在根目录写入 `ComicInfo.xml` 元数据（适配 Komga / Kavita / LANraragi）。
Future<bool> exportComicAsCbz(DownloadedItem item) {
  final xml = ComicInfoMetadata(
    title: item.name,
    author: item.subTitle,
    tags: item.tags,
  ).toXmlString();
  return exportComic(item.id, item.name, item.eps, 'cbz', xml);
}

Future<bool> exportComics(List<DownloadedItem> comics) async {
  try {
    var exportDatas = <ExportComicData>[];
    for (var comic in comics) {
      var id = comic.id;
      var name = sanitizeFileName(comic.name);
      var path = downloadManager.path;
      var epNames = comic.eps;
      exportDatas.add(ExportComicData(
        id,
        path!,
        name,
        epNames,
        downloadManager.getDirectory(id),
      ));
    }
    await Isolate.run(() => runningExportComics(exportDatas));
    if (PlatformUtils.isOhos) {
      await FilePicker.platform.saveFile(
        fileName: 'comics.zip',
        type: FileType.any,
        bytes: await File('${downloadManager.path}/comics.zip').readAsBytes(),
      );
    } else if (App.isMobile) {
      var params = SaveFileDialogParams(
          sourceFilePath: '${downloadManager.path}/comics.zip');
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final FileSaveLocation? result =
          await getSaveLocation(suggestedName: 'comics.zip');

      if (result != null) {
        const String mimeType = 'application/zip';
        final XFile textFile =
            XFile('${downloadManager.path}/comics.zip', mimeType: mimeType);
        await textFile.saveTo(result.path);
      }
    }
    var file = File('${downloadManager.path}/comics.zip');
    if (file.existsSync()) {
      file.delete();
    }
    return true;
  } catch (e) {
    return false;
  }
}

Future<bool> exportPdf(String pdfPath) async {
  try {
    if (PlatformUtils.isOhos) {
      await FilePicker.platform.saveFile(
        fileName: File(pdfPath).name,
        type: FileType.any,
        bytes: await File(pdfPath).readAsBytes(),
      );
    } else if (App.isMobile) {
      var params = SaveFileDialogParams(sourceFilePath: pdfPath);
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final FileSaveLocation? result = await getSaveLocation(
        suggestedName: File(pdfPath).name,
        acceptedTypeGroups: [
          const XTypeGroup(label: 'pdf', extensions: ['pdf']),
        ],
      );

      if (result != null) {
        const String mimeType = 'application/pdf';
        final XFile textFile = XFile(pdfPath, mimeType: mimeType);
        await textFile.saveTo(result.path);
      }
    }
    if (File(pdfPath).existsSync()) {
      File(pdfPath).delete();
    }
    return true;
  } catch (e) {
    return false;
  }
}

class ExportComicData {
  String id;
  String path;
  String name;
  String directory;
  List<String>? epNames;
  String extension;
  String? comicInfoXml;

  ExportComicData(
    this.id,
    this.path,
    this.name,
    this.epNames,
    this.directory, {
    this.extension = 'zip',
    this.comicInfoXml,
  });
}

/// Keep each chapter's name local to its recursion level. Covers at the root
/// must not inherit the name of the last directory visited.
Future<void> _addComicFiles(ZipArchiveWriter zip, ExportComicData data,
    {required String prefix}) async {
  Future<void> walk(Directory dir, String folder, bool chapterLevel) async {
    final entries = await dir.list(followLinks: false).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final used = <String>{};
    for (final entry in entries) {
      if (entry is Directory) {
        final number = chapterLevel ? int.tryParse(entry.name) : null;
        final title = number != null && number > 0
            ? data.epNames?.elementAtOrNull(number - 1) ?? 'Chapter $number'
            : entry.name;
        final base = sanitizeFileName(title);
        var name = base;
        var suffix = 2;
        while (!used.add(name)) {
          name = '$base (${suffix++})';
        }
        await walk(entry, '$folder$name/', false);
      } else if (entry is File &&
          !entry.name.endsWith('.part') && !entry.name.endsWith('.tmp')) {
        await zip.addFile('$folder${entry.name}', entry.path);
      }
    }
  }
  await walk(Directory(p.join(data.path, data.directory)), prefix, true);
}

Future<bool> runningExportComic(ExportComicData data) =>
    _exportComics([data], single: true);

Future<bool> runningExportComics(List<ExportComicData> datas) =>
    _exportComics(datas, single: false);

Future<bool> _exportComics(List<ExportComicData> datas,
    {required bool single}) async {
  if (datas.isEmpty) return false;
  Directory? stage;
  try {
    final first = datas.first;
    final name = single ? '${first.name}.${first.extension}' : 'comics.zip';
    stage = await Directory(first.path).createTemp('.comic-export-');
    final output = File(p.join(stage.path, 'archive.zip'));
    final zip = createZipWriter(output.path);
    try {
      if (single && first.comicInfoXml?.isNotEmpty == true) {
        final xml = File(p.join(stage.path, 'ComicInfo.xml'));
        await xml.writeAsString(first.comicInfoXml!);
        await zip.addFile('ComicInfo.xml', xml.path);
      }
      final names = <String>{};
      for (final data in datas) {
        final base = sanitizeFileName(data.name);
        var label = base;
        var suffix = 2;
        while (!names.add(label)) {
          label = '$base (${suffix++})';
        }
        final cbz = single && data.extension.toLowerCase() == 'cbz';
        await _addComicFiles(zip, data, prefix: cbz ? '' : '$label/');
      }
    } finally {
      await zip.close();
    }
    await output.rename(p.join(first.path, name));
    return true;
  } catch (error, stack) {
    LogManager.addLog(LogLevel.error, '导出漫画', '$error\n$stack');
    return false;
  } finally {
    if (stage != null) {
      try {
        await stage.delete(recursive: true);
      } on FileSystemException catch (error) {
        LogManager.addLog(LogLevel.warning, '清理导出临时文件', '$error');
      }
    }
  }
}

Future<void> eraseCache() async {
  return CacheManager().clear();
}

/// Complete every child before the caller may remove the source. Never
/// follow links out of a book folder or copy the library into itself.
Future<void> copyDirectory(Directory source, Directory destination) async {
  final from = await source.resolveSymbolicLinks();
  final target = p.normalize(destination.absolute.path);
  void checkOverlap(String to) {
    if (p.equals(from, to) || p.isWithin(from, to) || p.isWithin(to, from)) {
      throw const FileSystemException('新旧下载目录不能互相包含');
    }
  }
  checkOverlap(target);
  await destination.create(recursive: true);
  checkOverlap(await destination.resolveSymbolicLinks());

  Future<void> copyContents(Directory dir, Directory output) async {
    await for (final entry in dir.list(followLinks: false)) {
      final dest = p.join(output.path, p.basename(entry.path));
      if (entry is File) {
        await entry.copy(dest);
      } else if (entry is Directory) {
        final child = await Directory(dest).create();
        await copyContents(entry, child);
      } else {
        throw const FileSystemException('下载目录包含无法搬移的链接，已保留原文件');
      }
    }
  }

  await copyContents(source, destination);
}

/// 跨分区安全移动源目录内容到目标目录（EXDEV 跨挂载点时自动降级为 copy + delete）。
Future<void> moveDirectory(Directory source, Directory destination) async {
  try {
    await safeMoveDirectory(source, destination);
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    rethrow;
  }
}

/// 检查下载目录是否可用，异常时保留用户配置并更新下载路径健康状态
Future<void> checkDownloadPath() async {
  var path = appdata.settings[22];
  if (PlatformUtils.isOhos) {
    // OHOS 分支同样不得清空用户配置，避免丢失外置目录设置
    return;
  }
  if (path.isEmpty) {
    DownloadManager().setPathHealth(DownloadPathHealth.ready);
    return;
  }
  final configured = path;
  var directory = Directory(path);
  if (!directory.existsSync()) {
    // 目录缺失时保留 appdata.settings[22] 原值，仅标记健康状态并记录日志
    DownloadManager()
        .setPathHealth(DownloadPathHealth.missing, customPath: configured);
    LogManager.addLog(LogLevel.warning, "IO",
        "下载目录不存在，已保留原配置并暂用默认目录: $configured");
    return;
  }
  final probe = File(
      "${directory.path}$pathSep.write_probe_${DateTime.now().microsecondsSinceEpoch}");
  try {
    probe.writeAsStringSync("", flush: true);
    DownloadManager().setPathHealth(DownloadPathHealth.ready);
  } catch (e) {
    // 目录存在但无法写入时保留用户配置，标记权限异常并记录日志
    DownloadManager().setPathHealth(DownloadPathHealth.permissionDenied,
        customPath: configured);
    LogManager.addLog(LogLevel.warning, "IO",
        "下载目录无写入权限，已保留原配置并暂用默认目录: $configured ($e)");
  } finally {
    try {
      if (probe.existsSync()) {
        probe.deleteSync();
      }
    } catch (_) {}
  }
}

Future<String?> writeBackupArchive(
  String path,
  String appdataString,
  String? downloadPath,
  String outPath, {
  bool portable = false,
}) async {
  final files = <String, File>{};
  final stage = await Directory(path).createTemp('backup_export_');
  File? tempOutput;
  void addEntry(String name, String source) {
    final normalized = name.replaceAll('\\', '/');
    if (files.containsKey(normalized)) throw const FormatException('备份条目重复');
    final original = File(source);
    if (original.absolute.path == File(outPath).absolute.path) return;
    if (normalized.startsWith('download/')) {
      files[normalized] = original;
    } else {
      final frozen = File('${stage.path}/payload/$normalized');
      frozen.parent.createSync(recursive: true);
      files[normalized] = original.copySync(frozen.path);
    }
  }

  try {
    await File(outPath).parent.create(recursive: true);
    // 每次导出使用独立随机临时文件名，绝不按前缀扫描目录删除其它文件。
    final random = Random();
    File? uniqueTemp;
    for (var attempt = 0; attempt < 8; attempt++) {
      final candidate = File(
        '$outPath.part-${DateTime.now().microsecondsSinceEpoch}-$pid-'
        '${random.nextInt(0x7fffffff).toRadixString(36)}',
      );
      if (!candidate.existsSync()) {
        uniqueTemp = candidate;
        break;
      }
    }
    if (uniqueTemp == null) {
      throw FileSystemException('无法创建唯一备份临时文件', outPath);
    }
    final tempFile = uniqueTemp;
    tempOutput = tempFile;
    void addDirectoryToZip(Directory directory, String zipPath) {
      for (final entry in directory.listSync(followLinks: false)) {
        if (entry is File) {
          if (zipPath == 'download' || zipPath.startsWith('download/')) {
            final name = entry.name;
            if (name.endsWith('.part') || name.endsWith('.tmp') ||
                name.endsWith('.db-wal') || name.endsWith('.db-shm')) {
              continue;
            }
          }
          addEntry('$zipPath/${entry.name}', entry.path);
        } else if (entry is Directory) {
          addDirectoryToZip(entry, '$zipPath/${entry.name}');
        }
      }
    }

    void addOptionalDirectoryWithMarker(String name) {
      final directory = Directory("$path$pathSep$name");
      final marker = File("${stage.path}/$name.marker");
      if (directory.existsSync()) {
        marker.writeAsStringSync("");
        addEntry(marker.name, marker.path);
        addDirectoryToZip(directory, name);
      }
    }

    var filePath = "${stage.path}${pathSep}appdata";
    var file = File(filePath);
    if (file.existsSync()) {
      file.deleteSync();
    }
    file.createSync();
    file.writeAsStringSync(appdataString);
    addEntry(file.uri.pathSegments.last, file.path);
    var localFavorite = File("$path${pathSep}local_favorite.db");
    var history = File("$path${pathSep}history.db");
    var translationStore = File("$path${pathSep}image_translation.db");
    var detailsCache = File("$path${pathSep}details_cache.db");
    var localComicFolders = File("$path${pathSep}local_comic_folders.json");
    var localAddComicUi = File("$path${pathSep}local_add_comic_ui.json");
    var localAddComic = Directory("$path${pathSep}local_add_comic");
    var localAddComicMarker = File("${stage.path}/local_add_comic.marker");
    if (!localFavorite.existsSync()) {
      localFavorite.createSync();
    }
    if (!history.existsSync()) {
      history.createSync();
    }
    if (!localComicFolders.existsSync()) {
      localComicFolders.createSync();
      localComicFolders.writeAsStringSync("[]");
    }
    if (!localAddComicUi.existsSync()) {
      localAddComicUi.createSync();
      localAddComicUi.writeAsStringSync("{}");
    }
    addEntry(localFavorite.name, localFavorite.path.replaceAll("\\", "/"));
    addEntry(history.name, history.path);
    if (translationStore.existsSync()) {
      addEntry(translationStore.name, translationStore.path);
    }
    if (detailsCache.existsSync()) {
      addEntry(detailsCache.name, detailsCache.path);
    }
    addEntry(localComicFolders.name, localComicFolders.path);
    addEntry(localAddComicUi.name, localAddComicUi.path);
    final cookiesDb = File("$path/cookies.db");
    if (cookiesDb.existsSync()) {
      addEntry('cookies.db', cookiesDb.path);
    }
    final comicSpecificSettings =
        File("$path${pathSep}comic_specific_settings.json");
    if (comicSpecificSettings.existsSync()) {
      addEntry('comic_specific_settings.json', comicSpecificSettings.path);
    }
    final comicSourceDir = Directory("$path/comic_source");
    if (comicSourceDir.existsSync()) {
      await for (var entry in comicSourceDir.list(followLinks: false)) {
        if (entry is File) {
          addEntry('comic_source/${entry.name}', entry.path);
        }
      }
    }
    if (localAddComic.existsSync()) {
      localAddComicMarker.writeAsStringSync("");
      addEntry(localAddComicMarker.name, localAddComicMarker.path);
      addDirectoryToZip(localAddComic, 'local_add_comic');
    }
    addOptionalDirectoryWithMarker('chapter_comments');
    addOptionalDirectoryWithMarker('comic_comments');
    if (downloadPath != null) {
      addDirectoryToZip(Directory(downloadPath), 'download');
    }
    final manifest = File('${stage.path}/$backupManifestName');
    await manifest.writeAsString(
      jsonEncode(await buildBackupManifest(files)),
      flush: true,
    );
    final encode = createPortableZipWriter(tempFile.path, portable: portable);
    try {
      for (final entry in files.entries) {
        await encode.addFile(entry.key, entry.value.path);
      }
      await encode.addFile(backupManifestName, manifest.path);
    } finally {
      await encode.close();
    }
    await tempFile.rename(outPath);
    return null;
  } catch (e) {
    // 只清理本次调用自己创建的临时文件；同目录下同前缀兄弟文件、
    // 其它并发导出的临时包以及旧备份都必须原样保留。
    final ownTemp = tempOutput;
    tempOutput = null;
    try {
      if (ownTemp != null && ownTemp.existsSync()) {
        ownTemp.deleteSync();
      }
    } catch (error) {
      try {
        LogManager.addLog(LogLevel.warning, '清理备份临时文件', '$error');
      } catch (_) {}
    }
    return e.toString();
  } finally {
    try {
      await stage.delete(recursive: true);
    } on FileSystemException catch (error) {
      LogManager.addLog(LogLevel.warning, '清理备份临时文件', '$error');
    }
  }
}

/// Backups share database snapshots and a staging folder. A failed operation
/// must not prevent the next backup from running.
class BackupQueue {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final next = _tail.then((_) => operation());
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
}

final _backups = BackupQueue();

Future<void> _flushBackupData() async {
  await appdata.flushPendingSettingsWrite();
  await HistoryManager().prepareForBackup();
  await LocalFavoritesManager().flushPendingWrites();
  await DatabaseGateway.instance.runExclusive(() async {});
}

Future<String> exportDataToFile(bool includeDownload, String outPath,
        {int? syncVersion}) =>
    _backups.run(() => _exportDataToFile(includeDownload, outPath,
        syncVersion: syncVersion));

Future<String> _exportDataToFile(
  bool includeDownload,
  String outPath, {
  int? syncVersion,
}) async {
  var path = App.dataPath;
  try {
    await _flushBackupData();
    if (includeDownload) await DownloadManager().flushQueue();
    // 导出前确保搜索历史已加载，避免内存中尚未读取导致备份缺失历史搜索
    if (appdata.searchHistory.isEmpty) {
      await appdata.readSearchHistory();
    }
    final payload = appdata.toJson();
    payload['backupFormat'] = 1;
    payload['animatedLoopMode'] =
        AnimatedPlaybackSpeedController.instance.loopMode.name;
    payload['animatedPlaybackSpeed'] =
        AnimatedPlaybackSpeedController.instance.speed;
    // 确保漫画特定设置随备份导出（兼容旧版备份中缺少该字段）
    payload['comicSpecificSettings'] =
        jsonDecode(jsonEncode(appdata.comicSpecificSettings));
    if (syncVersion != null) {
      payload['settings'] = List<String>.of(appdata.settings)
        ..[46] = '$syncVersion';
    }
    final appdataString = jsonEncode(payload);
    var downloadPath = includeDownload ? DownloadManager().path : null;
    // 导出前对全部核心 SQLite 数据库执行 WAL checkpoint，确保最新写入完整落入主 .db 文件。
    for (final dbName in const [
      'local_favorite.db',
      'history.db',
      'cookies.db',
      'image_translation.db',
      'details_cache.db',
      'download.db',
    ]) {
      if (dbName == 'download.db' && downloadPath == null) continue;
      final dbRoot = dbName == 'download.db' ? downloadPath! : path;
      final dbPath = "$dbRoot$pathSep$dbName";
      if (File(dbPath).existsSync()) {
        try {
          await DatabaseGateway.instance.isolateOp(dbPath, (db) {
            final result = db.select('PRAGMA wal_checkpoint(TRUNCATE);');
            if (result.first.values.first != 0) throw StateError('数据库忙，稍后重试');
          });
        } catch (e, s) {
          Log.warning('Export Data', 'Failed to checkpoint $dbName: $e\n$s');
          if (dbName == 'history.db' || dbName == 'local_favorite.db' ||
            dbName == 'download.db') {
            rethrow;
          }
        }
      }
    }
    final destination = File(outPath);
    await destination.parent.create(recursive: true);
    final staging = await destination.parent.createTemp('picadata-');
    try {
      final output = File('${staging.path}/backup.picadata');
      var res = await compute<List<String?>, String?>(
        (message) => writeBackupArchive(
          message[0]!,
          message[1]!,
          message[2],
          message[3]!,
        ),
        [path, appdataString, downloadPath, output.path],
      );
      if (res != null) throw Exception(res);
      await output.rename(outPath);
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException catch (error) {
        LogManager.addLog(LogLevel.warning, '清理导出临时目录', '$error');
      }
    }
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    rethrow;
  }
  return outPath;
}

Future<bool> runExportData(bool includeDownload) async {
  try {
    var outPath = '${App.cachePath}/userdata.picadata';
    if (App.isDesktop) {
      final FileSaveLocation? result =
          await getSaveLocation(suggestedName: 'userData.picadata');
      if (result == null) {
        return true;
      }
      outPath = result.path;
    }
    await exportDataToFile(includeDownload, outPath);

    var dialog = showLoadingDialog(
      App.globalContext!,
      barrierDismissible: false,
      allowCancel: false,
    );

    if (PlatformUtils.isOhos) {
      await downloadManager.init();
      var downloadPath = downloadManager.path;
      if (downloadPath == null || downloadPath.isEmpty) {
        throw Exception("Download directory unavailable");
      }
      var targetFile = File("$downloadPath/userData.picadata");
      if (await targetFile.exists()) {
        final timestamp = DateTime.now().millisecondsSinceEpoch;
        targetFile = File("$downloadPath/userData_$timestamp.picadata");
      }
      await File(outPath).copy(targetFile.path);
      await File(outPath).delete();
    } else if (App.isMobile) {
      var params = SaveFileDialogParams(sourceFilePath: outPath);
      await FlutterFileDialog.saveFile(params: params);
      File(outPath).delete();
    }

    dialog.close();
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    return false;
  }
  return true;
}

/// 跨平台选择备份文件（Android/iOS 避免自定义后缀 MIME 过滤导致 .picadata 变灰选不中）。
Future<String?> pickBackupFilePath() async {
  final supportPath = (await getApplicationSupportDirectory()).path;
  if (PlatformUtils.isOhos) {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: true,
      );
      if (result != null && result.files.isNotEmpty) {
        final picked = result.files.first;
        var pickedPath = picked.path;
        if ((pickedPath == null || pickedPath.isEmpty) &&
            picked.bytes != null &&
            picked.bytes!.isNotEmpty) {
          final temp = File(
            '$supportPath${pathSep}picked_${DateTime.now().millisecondsSinceEpoch}.picadata',
          );
          temp.writeAsBytesSync(picked.bytes!);
          pickedPath = temp.path;
        }
        return pickedPath;
      }
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "pickBackupFilePath", "OHOS picker failed: $e\n$s");
    }
    return null;
  }

  if (App.isMobile) {
    try {
      final picked = await FlutterFileDialog.pickFile(
        params: const OpenFileDialogParams(),
      );
      if (picked != null && picked.isNotEmpty) {
        return picked;
      }
    } catch (e, s) {
      LogManager.addLog(LogLevel.warning, "pickBackupFilePath",
          "FlutterFileDialog failed, fallback to FilePicker: $e\n$s");
    }
    // 兜底使用无后缀限制的 FilePicker，避免任何机型因为 .picadata MIME 未注册而变灰
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: true,
      );
      if (result != null && result.files.isNotEmpty) {
        final picked = result.files.first;
        if (picked.path != null && picked.path!.isNotEmpty) {
          return picked.path;
        }
        if (picked.bytes != null && picked.bytes!.isNotEmpty) {
          final temp = File(
            '$supportPath${pathSep}picked_${DateTime.now().millisecondsSinceEpoch}.picadata',
          );
          temp.writeAsBytesSync(picked.bytes!);
          return temp.path;
        }
      }
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "pickBackupFilePath",
          "Fallback FilePicker failed: $e\n$s");
    }
    return null;
  }

  const XTypeGroup typeGroup = XTypeGroup(
    label: 'PicaComic Backup',
    extensions: ['picadata', 'zip'],
  );
  final XFile? file =
      await openFile(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
  return file?.path;
}

/// 事务级零损导入备份文件：支持预检、导入前本机快照回滚、WAL 副文件清理、跨分区安全移动与外置下载目录零拷贝挂载。
Future<MigrationImportResult> importBackupFileSafe(
  String filePath, {
  bool checkTimestamp = false,
  bool linkExternalDownloadPath = false,
  bool keepSyncConfig = false,
}) => _backups.run(() => _importBackupFile(
    filePath,
    checkTimestamp: checkTimestamp,
    linkExternalDownloadPath: linkExternalDownloadPath,
    keepSyncConfig: keepSyncConfig,
  ));

Future<MigrationImportResult> _importBackupFile(
  String filePath, {
  bool checkTimestamp = false,
  bool linkExternalDownloadPath = false,
  bool keepSyncConfig = false,
}) async {
  final path = (await getApplicationSupportDirectory()).path;
  final inspection = await inspectBackupFile(filePath);
  if (!inspection.isValid) {
    final msg = inspection.errorMessage ?? '备份文件无效或已损坏。';
    LogManager.addLog(LogLevel.error, "importData", "$msg (路径: $filePath)");
    return MigrationImportResult(
      success: false,
      errorMessage: msg,
      inspection: inspection,
    );
  }

  // 仅当显式要求时间戳防回退（如 WebDAV 自动同步）时才比对版本时间。
  final currentVersion = int.tryParse(appdata.settings[46]) ?? 0;
  final backupVersion = inspection.backupTimestamp ?? 1;
  if (checkTimestamp && backupVersion <= currentVersion) {
    LogManager.addLog(
      LogLevel.info,
      "Appdata",
      "The data file version is $backupVersion, while the app data version is "
          "$currentVersion. Stop importing data.",
    );
    return MigrationImportResult(
      success: true,
      skippedByTimestamp: true,
      inspection: inspection,
    );
  }

  final manager = DownloadManager();
  final resumeId = manager.isDownloading ? manager.downloading.firstOrNull?.id : null;
  try {
    await _flushBackupData();
    await manager.saveAndClose();
  } catch (error, stack) {
    Log.warning('importData', '保存当前数据失败：$error\n$stack');
    return MigrationImportResult(
      success: false,
      errorMessage: '当前数据尚未保存完成，请稍后重试。',
      inspection: inspection,
    );
  }
  for (final dbName in const [
    'local_favorite.db',
    'history.db',
    'cookies.db',
    'details_cache.db',
    'image_translation.db',
    'download.db',
  ]) {
    checkpointSqliteFileSync('$path$pathSep$dbName');
  }
  SingleInstanceCookieJar.instance?.dispose();
  ComicDetailsCache.closeExistingForMaintenance();

  MigrationRollbackSnapshot? snapshot;
  AppdataRollbackState? appdataRollback;
  final currentDownloadPath = manager.path ?? '$path${pathSep}download';
  final downloadImport = DownloadImport(Directory(currentDownloadPath));
  var rollbackFailed = false;
  String? linkedExternalPath;
  List<String> quarantinedFiles = const [];
  String data = '';
  final tempDirPath = '$path${pathSep}dataTemp';
  try {
    snapshot = MigrationRollbackSnapshot.create(path);
    appdataRollback = AppdataRollbackState.capture(appdata);
    final tempDir = Directory(tempDirPath);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }

    final importComputation = await compute<List<String>, ({String data, List<String> quarantined})>(
      (args) async {
        final basePath = args[0];
        final backupPath = args[1];
        final extractRoot = '$basePath/dataTemp';

        await extractZipFile(backupPath, extractRoot);
        _flattenExtractedRoot(extractRoot);
        final verifyResult = await verifyBackupDirectory(Directory(extractRoot));
        final quarantined = List<String>.from(verifyResult.quarantinedFiles);

        const knownDirectories = {
          "comic_source",
          "download",
          "local_add_comic",
          "chapter_comments",
          "comic_comments",
          "corrupted_quarantine",
        };
        for (final item in Directory(extractRoot).listSync()) {
          if (item is Directory) {
            if (!knownDirectories.contains(item.name) &&
                !Directory('$extractRoot/download').existsSync()) {
              item.renameSync('$extractRoot/download');
            }
          }
        }

        final appdataFile = File('$extractRoot/appdata');
        if (!appdataFile.existsSync()) {
          throw Exception("未找到 appdata 配置文件，压缩包结构不完整。");
        }
        final jsonStr = appdataFile.readAsStringSync();

        final legacyFavorite = File('$extractRoot/localFavorite');
        if (legacyFavorite.existsSync()) {
          legacyFavorite.copySync('$basePath/localFavorite');
        } else {
          final localFavoriteDb = File('$extractRoot/local_favorite.db');
          if (localFavoriteDb.existsSync() && localFavoriteDb.lengthSync() > 0) {
            cleanupSqliteSidecars('$basePath/local_favorite_temp.db');
            localFavoriteDb.copySync('$basePath/local_favorite_temp.db');
          }
        }

        final historyDb = File('$extractRoot/history.db');
        if (historyDb.existsSync() && historyDb.lengthSync() > 0) {
          cleanupSqliteSidecars('$basePath/history_temp.db');
          historyDb.copySync('$basePath/history_temp.db');
        }

        final detailsCache = File('$extractRoot/details_cache.db');
        if (detailsCache.existsSync() && detailsCache.lengthSync() > 0) {
          cleanupSqliteSidecars('$basePath/details_cache.db');
          detailsCache.copySync('$basePath/details_cache.db');
        }

        final localComicFolders = File('$extractRoot/local_comic_folders.json');
        if (localComicFolders.existsSync()) {
          localComicFolders.copySync('$basePath/local_comic_folders.json');
        }

        final localAddComicUi = File('$extractRoot/local_add_comic_ui.json');
        if (localAddComicUi.existsSync()) {
          localAddComicUi.copySync('$basePath/local_add_comic_ui.json');
        }

        final comicSource = Directory('$extractRoot/comic_source');
        if (comicSource.existsSync()) {
          final targetComicSource = Directory('$basePath/comic_source');
          if (targetComicSource.existsSync()) {
            targetComicSource.deleteSync(recursive: true);
          }
          await safeMoveDirectory(comicSource, targetComicSource);
        }

        final cookies = File('$extractRoot/cookies.db');
        if (cookies.existsSync() && cookies.lengthSync() > 0) {
          cleanupSqliteSidecars('$basePath/cookies.db');
          cookies.copySync('$basePath/cookies.db');
        }

        final localAddComicMarker = File('$extractRoot/local_add_comic.marker');
        final localAddComicData = Directory('$extractRoot/local_add_comic');
        if (localAddComicMarker.existsSync() || localAddComicData.existsSync()) {
          final currentLocalAddComic = Directory('$basePath/local_add_comic');
          if (currentLocalAddComic.existsSync()) {
            currentLocalAddComic.deleteSync(recursive: true);
          }
          currentLocalAddComic.createSync(recursive: true);
          if (localAddComicData.existsSync()) {
            await safeMoveDirectory(localAddComicData, currentLocalAddComic);
          }
        }

        for (final directoryName in const ['chapter_comments', 'comic_comments']) {
          final marker = File('$extractRoot/$directoryName.marker');
          final backupDirectory = Directory('$extractRoot/$directoryName');
          if (marker.existsSync() || backupDirectory.existsSync()) {
            final currentDirectory = Directory('$basePath/$directoryName');
            if (currentDirectory.existsSync()) {
              currentDirectory.deleteSync(recursive: true);
            }
            currentDirectory.createSync(recursive: true);
            if (backupDirectory.existsSync()) {
              await safeMoveDirectory(backupDirectory, currentDirectory);
            }
          }
        }

        return (data: jsonStr, quarantined: quarantined);
      },
      [
        path,
        filePath,
      ],
    );
    data = importComputation.data;
    quarantinedFiles = importComputation.quarantined;
    await downloadImport.apply(Directory('$tempDirPath/download'));

    final translationStoreFile = File('$tempDirPath${pathSep}image_translation.db');
    if (await translationStoreFile.exists()) {
      try {
        if (!TranslationStore().isInitialized) {
          await TranslationStore().init();
        }
        await TranslationStore().mergeFrom(translationStoreFile.path);
      } catch (e, s) {
        // 非核心附属翻译库损坏：记入隔离清单，不阻断核心数据恢复
        Log.warning('importData', 'translation store merge failed: $e\n$s');
        quarantinedFiles = [...quarantinedFiles, 'image_translation.db'];
      }
    }

    final json = const JsonDecoder().convert(data) as Map<String, dynamic>;
    final dataReadRes = await appdata.readDataFromJson(
      json,
      keepSyncConfig: keepSyncConfig,
    );
    if (!dataReadRes) {
      throw Exception('解析 appdata 设置数据失败，已自动回滚原数据。');
    }

    // 若备份包内附带了 searchHistory.txt，自动读取并合并补导历史搜索记录
    final backupSearchHistoryFile =
        File('$tempDirPath${pathSep}searchHistory.txt');
    if (backupSearchHistoryFile.existsSync()) {
      try {
        final rawSearchHistory = await backupSearchHistoryFile.readAsString();
        await importSearchHistoryFromText(rawSearchHistory);
      } catch (e, s) {
        Log.warning('importData', 'searchHistory.txt merge failed: $e\n$s');
      }
    }

    await ComicSource.reload(resetBuiltInData: true);
    SingleInstanceCookieJar.instance?.init();
    await DownloadManager().init();
    await LocalFavoritesManager().readData();
    LocalFavoritesManager().updateUI();
    await HistoryManager().tryUpdateDb();

    // 若用户勾选了复用旧版外部下载目录，则零拷贝原位挂载。
    if (linkExternalDownloadPath &&
        inspection.externalDownloadPathUsable &&
        inspection.detectedExternalDownloadPath != null) {
      final extPath = inspection.detectedExternalDownloadPath!;
      final res = await DownloadManager().updatePath(extPath, transform: false);
      if (res == 'ok') {
        appdata.settings[22] = extPath;
        await appdata.updateSettings();
        linkedExternalPath = extPath;
      }
    }

    final loop = AnimatedLoopMode.values
        .where((mode) => mode.name == json['animatedLoopMode'])
        .firstOrNull;
    if (loop != null) {
      AnimatedPlaybackSpeedController.instance.setLoopMode(loop);
    }
    final savedSpeed = json['animatedPlaybackSpeed'];
    if (savedSpeed is num && kAnimatedSpeedOptions.contains(savedSpeed)) {
      AnimatedPlaybackSpeedController.instance.setSpeed(savedSpeed.toDouble());
    }
    return MigrationImportResult(
      success: true,
      inspection: inspection,
      linkedExternalDownloadPath: linkedExternalPath,
      needsOnlineSourceHint: inspection.needsOnlineSourceHint,
      quarantinedFiles: quarantinedFiles,
    );
  } catch (e, s) {
    appdata.settings[46] = currentVersion.toString();
    Log.error("importData", "$e\n$s");
    manager.dispose();
    try {
      await downloadImport.rollback();
    } catch (error, stack) {
      rollbackFailed = true;
      Log.error('importData.downloadRollback', '$error\n$stack');
    }
    try {
      await appdata.flushPendingSettingsWrite();
      if (snapshot != null) {
        snapshot.restore();
        if (appdataRollback != null) {
          await appdataRollback.restore(appdata);
        }
        await appdata.readData();
        await HistoryManager().updateCache();
      }
    } catch (restoreErr, restoreStack) {
      rollbackFailed = true;
      Log.error("importData.rollback", "$restoreErr\n$restoreStack");
    }
    await ComicSource.reload(resetBuiltInData: true);
    SingleInstanceCookieJar.instance?.init();
    await DownloadManager().init();
    return MigrationImportResult(
      success: false,
      errorMessage: rollbackFailed
          ? '导入失败，自动还原未完成。请保留回滚快照并暂停同步。'
          : '导入失败，请检查备份文件与剩余空间。',
      inspection: inspection,
      quarantinedFiles: quarantinedFiles,
    );
  } finally {
    if (!rollbackFailed) {
      snapshot?.dispose();
      try {
        await downloadImport.dispose();
      } on FileSystemException catch (error) {
        Log.warning('importData', '旧下载临时文件清理失败：$error');
      }
    }
    if (!rollbackFailed && resumeId != null &&
        manager.downloading.firstOrNull?.id == resumeId && !manager.isDownloading) {
      manager.start();
    }
    final tempDir = Directory(tempDirPath);
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

/// 兼容旧调用方的导入入口。
/// [checkTimestamp] 仅在 WebDAV 自动同步等防回退场景传 `true`，手动/欢迎页导入默认不拦截旧时间戳。
Future<bool> importData([String? filePath, bool? checkTimestamp]) async {
  var targetPath = filePath;
  if (targetPath == null) {
    targetPath = await pickBackupFilePath();
    if (targetPath == null) {
      LogManager.addLog(LogLevel.error, "importData", "filePath is null");
      return false;
    }
  }
  final result = await importBackupFileSafe(
    targetPath,
    checkTimestamp: checkTimestamp ?? false,
  );
  return result.success;
}

/// 解析 `searchHistory.txt` 文本内容：按行拆分、trim 并过滤空串，去重保序。
List<String> parseSearchHistoryText(String rawText) {
  final entries = <String>[];
  for (final line in rawText.split(RegExp(r'\r?\n'))) {
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) entries.add(trimmed);
  }
  final result = <String>[];
  final seen = <String>{};
  for (var i = entries.length - 1; i >= 0; i--) {
    if (seen.add(entries[i])) result.add(entries[i]);
  }
  return result.reversed.toList();
}

/// 将文本形式的历史搜索合并进本机搜索历史并落盘，返回新增条数。
Future<int> importSearchHistoryFromText(String rawText) async {
  final incoming = parseSearchHistoryText(rawText);
  if (incoming.isEmpty) return 0;
  final existing = appdata.searchHistory.toSet();
  final merged = Appdata.mergeSearchHistory(appdata.searchHistory, incoming);
  appdata.searchHistory = merged;
  final added = merged.where((e) => !existing.contains(e)).length;
  await appdata.writeSearchHistory();
  return added;
}

void saveLog(String log) async {
  var path = (await getTemporaryDirectory()).path;
  var file = File("$path${pathSep}logs.txt");
  file.writeAsStringSync(log);
  if (PlatformUtils.isOhos) {
    await FilePicker.platform.saveFile(
      fileName: "logs.txt",
      type: FileType.any,
      bytes: await file.readAsBytes(),
    );
  } else if (App.isMobile) {
    var params =
        SaveFileDialogParams(sourceFilePath: "$path${pathSep}logs.txt");
    await FlutterFileDialog.saveFile(params: params);
  } else {
    final String? directoryPath = await getDirectoryPath();
    if (directoryPath != null) {
      await file.copy("$directoryPath${pathSep}logs.txt");
    }
  }
}

Future<void> exportStringDataAsFile(String data, String fileName) async {
  if (PlatformUtils.isOhos) {
    final Uint8List fileData =
        Uint8List.fromList(const Utf8Encoder().convert(data));
    await FilePicker.platform.saveFile(
      fileName: fileName,
      type: FileType.any,
      bytes: fileData,
    );
  } else if (App.isMobile) {
    var cachePath = (await getApplicationCacheDirectory()).path;
    var file = File("$cachePath$pathSep$fileName");
    if (!file.existsSync()) {
      file.createSync();
    }
    file.writeAsStringSync(data);
    var params = SaveFileDialogParams(sourceFilePath: file.path);
    await FlutterFileDialog.saveFile(params: params);
  } else {
    final FileSaveLocation? result =
        await getSaveLocation(suggestedName: fileName);
    if (result == null) {
      return;
    }

    final Uint8List fileData =
        Uint8List.fromList(const Utf8Encoder().convert(data));
    const String mimeType = 'text/plain';
    final XFile textFile =
        XFile.fromData(fileData, mimeType: mimeType, name: fileName);
    await textFile.saveTo(result.path);
  }
}

Future<String?> getDataFromUserSelectedFile(List<String> extensions) async {
  if (PlatformUtils.isOhos) {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: extensions,
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) {
        return null;
      }
      final picked = result.files.first;
      final path = picked.path;
      if (path != null && path.isNotEmpty) {
        return File(path).readAsStringSync();
      }
      final bytes = picked.bytes;
      if (bytes != null && bytes.isNotEmpty) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "getDataFromUserSelectedFile",
          "OHOS file picker failed: $e\n$s");
    }
    return null;
  }

  String? filePath;
  if (App.isMobile) {
    var params = const OpenFileDialogParams();
    filePath = await FlutterFileDialog.pickFile(params: params);
  } else {
    XTypeGroup typeGroup = XTypeGroup(label: 'data', extensions: extensions);
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[typeGroup],
    );
    filePath = file?.path;
  }
  if (filePath == null) {
    return null;
  }
  return File(filePath).readAsStringSync();
}

void _flattenExtractedRoot(String dataTempPath) {
  final tempDir = Directory(dataTempPath);
  if (!tempDir.existsSync()) {
    return;
  }
  const appdataName = 'appdata';
  final appdataFile = File('$dataTempPath$pathSep$appdataName');
  if (appdataFile.existsSync()) {
    return;
  }
  final nestedAppdata = tempDir
      .listSync(recursive: true)
      .whereType<File>()
      .firstWhere(
          (file) =>
              file.name == appdataName && file.parent.path != dataTempPath,
          orElse: () => File(''));
  if (nestedAppdata.path.isEmpty) {
    return;
  }
  final nestedDir = nestedAppdata.parent;
  _moveDirectoryContentsToRoot(nestedDir, tempDir);
}

void _moveDirectoryContentsToRoot(Directory source, Directory targetRoot) {
  if (source.path == targetRoot.path) {
    return;
  }
  for (final entity in source.listSync()) {
    final targetPath = "${targetRoot.path}$pathSep${entity.name}";
    final targetType = FileSystemEntity.typeSync(targetPath);
    if (targetType == FileSystemEntityType.directory) {
      Directory(targetPath).deleteSync(recursive: true);
    } else if (targetType == FileSystemEntityType.file) {
      File(targetPath).deleteSync();
    }
    entity.renameSync(targetPath);
  }
  if (source.existsSync()) {
    source.deleteSync(recursive: true);
  }
}

extension FileExtension on File {
  String get name => uri.pathSegments.last;
}

String bytesLengthToReadableSize(int size) {
  if (size < 1024) {
    return "$size B";
  } else if (size < 1024 * 1024) {
    return "${(size / 1024).toStringAsFixed(2)} KB";
  } else if (size < 1024 * 1024 * 1024) {
    return "${(size / 1024 / 1024).toStringAsFixed(2)} MB";
  } else {
    return "${(size / 1024 / 1024 / 1024).toStringAsFixed(2)} GB";
  }
}
