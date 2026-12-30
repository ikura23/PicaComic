import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'local_gallery_scanner.dart';

/// Ignore covers, unfinished files and links in shared storage.
List<File> recoveredPages(Directory dir) {
  if (FileSystemEntity.typeSync(dir.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return [];
  }
  final pages = <int, File>{};
  for (final file in dir.listSync(followLinks: false).whereType<File>()) {
    if (!isLocalGalleryImage(file.path)) continue;
    final index = int.tryParse(p.basenameWithoutExtension(file.path));
    if (index == null || index < 0 || file.lengthSync() == 0) continue;
    pages.putIfAbsent(index, () => file);
  }
  return [for (final i in pages.keys.toList()..sort()) pages[i]!];
}

Future<List<LocalGalleryComicScan>> scanLostDownloads(
  String root, {
  required Set<String> exclude,
  Set<String>? only,
}) => Isolate.run(() => _scan(root, exclude, only));

List<LocalGalleryComicScan> _scan(
  String root,
  Set<String> exclude,
  Set<String>? only,
) {
  final books = <LocalGalleryComicScan>[];
  for (final dir in Directory(
    root,
  ).listSync(followLinks: false).whereType<Directory>()) {
    final name = p.basename(dir.path);
    if (name.startsWith('.') ||
        exclude.contains(name) ||
        (only != null && !only.contains(name))) {
      continue;
    }
    try {
      final chapters = <LocalGalleryChapterScan>[];
      String? first;
      void add(Directory folder, String id) {
        final files = recoveredPages(folder);
        if (files.isEmpty) return;
        first ??= files.first.path;
        chapters.add(
          LocalGalleryChapterScan(
            id: id,
            title: id == 'main' ? '正文' : '第 $id 话',
            path: folder.path,
            pageCount: files.length,
          ),
        );
      }

      add(dir, 'main');
      final folders =
          dir
              .listSync(followLinks: false)
              .whereType<Directory>()
              .where((d) => RegExp(r'^\d+$').hasMatch(p.basename(d.path)))
              .toList()
            ..sort((a, b) => naturalComparePaths(a.path, b.path));
      for (final sub in folders) {
        add(sub, p.basename(sub.path));
      }
      if (chapters.isEmpty) continue;
      books.add(
        LocalGalleryComicScan(
          title: name,
          path: dir.path,
          modifiedAt: dir.statSync().modified,
          isArchive: false,
          coverImagePath: first,
          chapters: chapters,
        ),
      );
    } on FileSystemException {
      continue;
    }
  }
  return books..sort((a, b) => naturalComparePaths(a.path, b.path));
}

/// The allow-list is app-private. Never replace a damaged download.db.
class RecoveryIndex {
  RecoveryIndex(String appPath, String root)
    : file = File(
        p.join(
          appPath,
          'recovered-${sha256.convert(utf8.encode(p.normalize(p.absolute(root))))}.json',
        ),
      );
  final File file;

  Future<Set<String>> read() async {
    if (!await file.exists()) return {};
    return (jsonDecode(await file.readAsString()) as List)
        .cast<String>()
        .toSet();
  }

  Future<void> update({
    Set<String> add = const {},
    Set<String> remove = const {},
  }) async {
    final names = (await read())
      ..addAll(add)
      ..removeAll(remove);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(names.toList()), flush: true);
    await tmp.rename(file.path);
  }
}
