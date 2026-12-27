import 'dart:io';
import 'package:path/path.dart' as p;

/// Only run on Android before starting any new export. Older builds staged
/// snapshots under files/ and partial ZIPs under cache/ in separate folders.
Future<int> cleanInterruptedExports(String data, String cache) async {
  var removed = 0;
  for (final root in [data, cache]) {
    final dir = Directory(root);
    if (!await dir.exists()) continue;
    await for (final item in dir.list(followLinks: false)) {
      if (item is! Directory) continue;
      final name = p.basename(item.path);
      final snapshot =
          root == data &&
          RegExp(r'^backup_export_[a-zA-Z0-9]{6}$').hasMatch(name);
      final staging =
          root == cache && RegExp(r'^picadata-[a-zA-Z0-9]{6}$').hasMatch(name);
      final manual =
          root == cache &&
          RegExp(r'^manual_backup_[a-zA-Z0-9]{6}$').hasMatch(name);
      if (!snapshot && !staging && !manual) continue;
      try {
        final children = await item.list(followLinks: false).toList();
        if (children.any((e) => e is Link)) continue;
        final names = children.map((e) => p.basename(e.path)).toSet();
        if (snapshot) {
          const known = {
            'appdata',
            'payload',
            'local_add_comic.marker',
            'comic_comments.marker',
            'chapter_comments.marker',
            'picadata-manifest.json',
          };
          if (names.difference(known).isNotEmpty ||
              !names.containsAll(['appdata', 'payload'])) {
            continue;
          }
          final payload = p.join(item.path, 'payload');
          if (await FileSystemEntity.type(payload, followLinks: false) !=
                  FileSystemEntityType.directory ||
              !await File(p.join(payload, 'appdata')).exists() ||
              !await File(p.join(payload, 'history.db')).exists() ||
              !await File(p.join(payload, 'local_favorite.db')).exists()) {
            continue;
          }
        } else if (staging) {
          if (children.any(
            (e) =>
                e is! File ||
                !RegExp(
                  r'^(cancel|backup\.picadata\.part-\d+-\d+-[a-z0-9]+)$',
                ).hasMatch(p.basename(e.path)),
          )) {
            continue;
          }
        } else {
          if (children.length != 1 ||
              children.single is! Directory ||
              !RegExp(r'^picadata-[a-zA-Z0-9]{6}$').hasMatch(names.single)) {
            continue;
          }
          // Never discard a completed archive that may still be handed off.
          if (await File(
            p.join(children.single.path, 'backup.picadata'),
          ).exists()) {
            continue;
          }
          final partial = await (children.single as Directory)
              .list(followLinks: false)
              .toList();
          if (partial.any(
            (e) =>
                e is Link ||
                !RegExp(
                  r'^(cancel|backup\.picadata\.part-\d+-\d+-[a-z0-9]+|backup_export_[a-zA-Z0-9]{6})$',
                ).hasMatch(p.basename(e.path)),
          )) {
            continue;
          }
        }
        await item.delete(recursive: true);
        removed++;
      } on FileSystemException {
        continue;
      }
    }
  }
  return removed;
}
