import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// The journal lives outside both libraries. Never resume from instructions
/// supplied by an external download directory.
class LibraryTransfer {
  LibraryTransfer(
    this.source,
    this.target,
    this.journal, {
    this.forceCopy = false,
  });

  final Directory source, target;
  final File journal;
  final bool forceCopy;
  final List<File> originals = [];
  static const conflict = FileSystemException('目标目录已有同名文件，请选择空目录或取消转移数据');
  static const changed = FileSystemException('迁移文件已变化或缺失，已停止，请检查两个目录');

  static Future<FileSystemEntityType> _type(String path) =>
      FileSystemEntity.type(path, followLinks: false);

  static Future<String> _digest(File file) async =>
      (await sha256.bind(file.openRead()).single).toString();

  static Future<void> _verify(File src, File dst) async {
    if (await _type(dst.path) != FileSystemEntityType.file ||
        await src.length() != await dst.length() ||
        await _digest(src) != await _digest(dst)) {
      throw changed;
    }
  }

  // One scratch file per transfer. If the app died while writing it,
  // the original still exists. Never overwrite an existing destination.
  Future<void> _publish(File src, File dst) async {
    final part = File(p.join(_stage.path, 'pending'));
    final type = await _type(part.path);
    if (type == FileSystemEntityType.file) {
      await part.delete();
    } else if (type != FileSystemEntityType.notFound) {
      throw changed;
    }
    try {
      await src.copy(part.path);
      await _verify(src, part);
      if (await _type(dst.path) != FileSystemEntityType.notFound) {
        throw conflict;
      }
      await part.rename(dst.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
  }

  // Only remove verified files. A concurrent addition prevents the final
  // non-recursive directory removal and is never swept up by cleanup.
  Future<void> _copyBook(
    Directory src,
    Directory staged,
    void Function() onFile,
  ) async {
    if (await _type(staged.path) == FileSystemEntityType.notFound) {
      await staged.create();
    }
    if (await _type(staged.path) != FileSystemEntityType.directory) {
      throw changed;
    }
    final files = <File, FileStat>{};
    final dirs = <Directory>[];
    await for (final item in src.list(recursive: true, followLinks: false)) {
      final dest = p.join(staged.path, p.relative(item.path, from: src.path));
      final type = await _type(dest);
      if (item is Directory) {
        if (type == FileSystemEntityType.notFound) {
          await Directory(dest).create();
        } else if (type != FileSystemEntityType.directory) {
          throw changed;
        }
        dirs.add(item);
      } else if (item is File) {
        if (type == FileSystemEntityType.notFound) {
          await _publish(item, File(dest));
        } else {
          await _verify(item, File(dest));
        }
        files[item] = await item.stat();
        onFile();
      } else {
        throw const FileSystemException('下载目录包含链接，已停止转移');
      }
    }
    for (final file in files.keys) {
      final stat = await file.stat();
      if (stat.size != files[file]!.size ||
          stat.modified != files[file]!.modified ||
          await _type(
                p.join(staged.path, p.relative(file.path, from: src.path)),
              ) !=
              FileSystemEntityType.file) {
        throw changed;
      }
      await file.delete();
    }
    for (final dir in dirs.reversed) {
      await dir.delete();
    }
    await src.delete();
  }

  Future<void> run({void Function(int done, int total)? progress}) async {
    final from = await source.resolveSymbolicLinks();
    final to = await target.resolveSymbolicLinks();
    if (p.isWithin(from, journal.absolute.path) ||
        p.isWithin(to, journal.absolute.path)) {
      throw const FileSystemException('请使用独立的下载目录');
    }
    if (p.equals(from, to) || p.isWithin(from, to) || p.isWithin(to, from)) {
      throw const FileSystemException('新旧下载目录不能互相包含');
    }
    final names = <String>{};
    final resume = await journal.exists();
    late Directory stage;
    if (resume) {
      final plan = jsonDecode(await journal.readAsString());
      if (plan['from'] != from || plan['to'] != to) {
        throw const FileSystemException('已有未完成的转移，请先选择上次的目标目录继续');
      }
      final String token = plan['stage'];
      if (p.basename(token) != token || !token.startsWith('.pica-transfer-')) {
        throw changed;
      }
      stage = Directory(p.join(to, token));
      if (await _type(stage.path) != FileSystemEntityType.directory) {
        throw changed;
      }
      for (final String name in plan['books']) {
        if (p.basename(name) != name || name == '..' || name == '.') {
          throw changed;
        }
        names.add(name);
      }
    }
    await for (final item in source.list(followLinks: false)) {
      final name = p.basename(item.path);
      if (name == '.nomedia') continue;
      final exists =
          await _type(p.join(to, name)) != FileSystemEntityType.notFound;
      if (item is Directory) {
        if (exists) throw conflict;
        if (resume && !names.contains(name)) throw changed;
        names.add(name);
      } else if (item is File) {
        if (exists && !resume) throw conflict;
        originals.add(item);
      } else {
        throw const FileSystemException('下载目录包含链接，已停止转移');
      }
    }
    if (!resume) {
      stage = await target.createTemp('.pica-transfer-');
      final tmp = File('${journal.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'from': from,
          'to': to,
          'stage': p.basename(stage.path),
          'books': names.toList(),
        }),
        flush: true,
      );
      await tmp.rename(journal.path);
    }
    _stage = stage;
    final books = Directory(p.join(stage.path, 'books'));
    if (await _type(books.path) == FileSystemEntityType.notFound) {
      await books.create();
    }
    if (await _type(books.path) != FileSystemEntityType.directory) {
      throw changed;
    }
    int done = 0;
    final total = names.length + originals.length;
    progress?.call(0, total);
    for (final name in names) {
      final src = Directory(p.join(from, name));
      final dst = p.join(to, name);
      final staged = Directory(p.join(books.path, name));
      final sourceType = await _type(src.path);
      final stagedType = await _type(staged.path);
      if (sourceType == FileSystemEntityType.directory) {
        if (await _type(dst) != FileSystemEntityType.notFound) throw conflict;
        bool moved = false;
        if (!forceCopy && stagedType == FileSystemEntityType.notFound) {
          try {
            await src.rename(staged.path);
            moved = true;
          } on FileSystemException {
            // Cross-volume and Android emulated storage may reject rename.
          }
        }
        if (!moved) {
          await _copyBook(src, staged, () => progress?.call(done, total));
        }
      } else if (sourceType != FileSystemEntityType.notFound) {
        throw changed;
      }
      if (await _type(staged.path) == FileSystemEntityType.directory) {
        if (await _type(dst) != FileSystemEntityType.notFound) throw conflict;
        await staged.rename(dst);
      } else if (await _type(dst) != FileSystemEntityType.directory) {
        throw changed;
      }
      progress?.call(++done, total);
    }
    // Keep the original database and queue until the new library opens.
    for (final file in originals) {
      final name = p.basename(file.path);
      final dst = File(p.join(to, name));
      if (await _type(dst.path) == FileSystemEntityType.notFound) {
        await _publish(file, dst);
      } else {
        await _verify(file, dst);
      }
      progress?.call(++done, total);
    }
  }

  late Directory _stage;
  Future<void> finish() async {
    await journal.delete();
    await Directory(p.join(_stage.path, 'books')).delete();
    await _stage.delete();
    for (final file in originals) {
      // A concurrent change must never delete the last copy.
      await _verify(file, File(p.join(target.path, p.basename(file.path))));
      await file.delete();
    }
  }
}
