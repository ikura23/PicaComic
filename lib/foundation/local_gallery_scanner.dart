import 'dart:io';

import 'package:flutter/foundation.dart' show compute;
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/local_archive_service.dart';

/// 本地画廊扫描支持的图片扩展名（与阅读页保持一致）。
const Set<String> kLocalGalleryImageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.jpe',
  '.avif',
};

/// 单个本地画廊的章节扫描结果。
class LocalGalleryChapterScan {
  const LocalGalleryChapterScan({
    required this.id,
    required this.title,
    required this.path,
    required this.pageCount,
    this.archiveEntryNames = const [],
  });

  final String id;
  final String title;
  final String path;
  final int pageCount;
  final List<String> archiveEntryNames;
}

/// 单个本地画廊（目录或压缩包）的扫描结果。
class LocalGalleryComicScan {
  const LocalGalleryComicScan({
    required this.title,
    required this.path,
    required this.modifiedAt,
    required this.chapters,
    required this.isArchive,
    this.coverImagePath,
    this.probedArchive,
  });

  final String title;
  final String path;
  final DateTime modifiedAt;
  final List<LocalGalleryChapterScan> chapters;
  final bool isArchive;
  final String? coverImagePath;
  final ProbedLocalArchive? probedArchive;

  int get totalPages =>
      chapters.fold<int>(0, (count, chapter) => count + chapter.pageCount);
}

/// 扫描整个目录时只启动一个后台任务。入口是顶层函数，参数里没有控制器或 UI。
typedef _ScanRequest = ({String path, bool portable});

Future<List<LocalGalleryComicScan>> scanLocalGalleryFolder(
  String folderPath, {
  bool usePortableDecoder = false,
}) => compute(_scanFolder, (path: folderPath, portable: usePortableDecoder));

Future<LocalGalleryComicScan?> scanLocalGalleryArchive(
  String archivePath, {
  bool usePortableDecoder = false,
}) => compute(_scanArchive, (path: archivePath, portable: usePortableDecoder));

Future<LocalGalleryComicScan?> scanLocalGalleryDirectory(String path) =>
    compute(_reopenDirectory, path);

LocalGalleryComicScan? _scanArchive(_ScanRequest request) {
  final path = request.path;
  try {
    final archive = probeLocalComicArchiveSync(
      path,
      usePortableDecoder: request.portable,
    );
    if (archive == null) return null;
    return LocalGalleryComicScan(
      title: stripLeadingNumericId(archive.displayTitle),
      path: path,
      modifiedAt: File(path).statSync().modified,
      isArchive: true,
      probedArchive: archive,
      chapters: [
        for (final ch in archive.chapters)
          LocalGalleryChapterScan(
            id: ch.id,
            title: ch.title,
            path: path,
            pageCount: ch.entryNames.length,
            archiveEntryNames: ch.entryNames,
          ),
      ],
    );
  } on Exception {
    // 损坏的单个压缩包不应阻止相邻目录或压缩包被识别。
    return null;
  }
}

bool isLocalGalleryImage(String path) {
  final name = p.basename(path);
  return !name.startsWith('.') &&
      kLocalGalleryImageExtensions.contains(p.extension(name).toLowerCase());
}

/// 同一套过滤与排序规则用于扫描、封面和阅读。
List<File> listLocalGalleryImages(Directory dir) =>
    dir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => isLocalGalleryImage(f.path))
        .toList()
      ..sort((a, b) => naturalComparePaths(a.path, b.path));

class _Folder {
  _Folder(this.path) {
    for (final entry in Directory(path).listSync(followLinks: false)) {
      final name = p.basename(entry.path);
      if (entry is File &&
          (name == '.ehviewer' || name.toLowerCase() == 'comicinfo.xml')) {
        hasMetadata = true;
      }
      if (name.startsWith('.') || name == '__MACOSX') continue;
      if (entry is Directory) {
        subdirs.add(entry.path);
      } else if (entry is File) {
        if (isLocalGalleryImage(entry.path)) {
          images.add(entry.path);
          if (p.basenameWithoutExtension(name).toLowerCase() == 'cover') {
            cover = entry.path;
          }
        } else if (isSupportedLocalArchivePath(entry.path)) {
          archives.add(entry.path);
        }
      }
    }
    images.sort(naturalComparePaths);
    subdirs.sort(naturalComparePaths);
  }

  final String path;
  final images = <String>[];
  final subdirs = <String>[];
  final archives = <String>[];
  bool hasMetadata = false;
  String? cover;

  List<_Folder> children() {
    final result = <_Folder>[];
    for (final subdir in subdirs) {
      try {
        result.add(_Folder(subdir));
      } on FileSystemException {
        // 子目录在扫描时被移走或无权限，继续读取其他目录。
        continue;
      }
    }
    return result;
  }

  LocalGalleryComicScan asComic(List<_Folder> chapters) {
    final main = chapters.isEmpty;
    final pages = main ? [this] : chapters;
    return LocalGalleryComicScan(
      title: stripLeadingNumericId(p.basename(path)),
      path: path,
      modifiedAt: Directory(path).statSync().modified,
      isArchive: false,
      coverImagePath:
          cover ??
          images.firstOrNull ??
          pages.first.cover ??
          pages.first.images.first,
      chapters: [
        for (final dir in pages)
          LocalGalleryChapterScan(
            id: main ? 'main' : p.basename(dir.path),
            title: main ? 'Main' : p.basename(dir.path),
            path: dir.path,
            pageCount: dir.images.length,
          ),
      ],
    );
  }
}

// 历史记录已经确定书的路径，保留旧目录的章节归属。
LocalGalleryComicScan? _reopenDirectory(String path) {
  if (!Directory(path).existsSync()) return null;
  final folder = _Folder(path);
  final chapters = folder.children().where((d) => d.images.isNotEmpty).toList();
  if (chapters.isEmpty && folder.images.isEmpty) return null;
  return folder.asComic(chapters);
}

List<LocalGalleryComicScan> _scanFolder(_ScanRequest request) {
  final result = <LocalGalleryComicScan>[];
  void visit(_Folder folder, {bool alreadyGrouped = false}) {
    for (final path in folder.archives) {
      final comic = _scanArchive((path: path, portable: request.portable));
      if (comic != null) result.add(comic);
    }
    final children = folder.children();
    final withPages = children.where((d) => d.images.isNotEmpty).toList();
    // 子目录有独立元数据时，不能仅凭名字把几本书合并为章节。
    final grouped =
        !alreadyGrouped &&
        withPages.isNotEmpty &&
        !withPages.any((d) => d.hasMetadata) &&
        (folder.hasMetadata ||
            withPages.every(
              (d) => _isChapterDirectoryName(p.basename(d.path)),
            ));
    if (grouped) {
      result.add(folder.asComic(withPages));
    } else if (!alreadyGrouped &&
        folder.images.isNotEmpty &&
        (children.isEmpty ||
            folder.images.length > 1 ||
            folder.cover == null)) {
      result.add(folder.asComic(const []));
    }
    for (final child in children) {
      visit(child, alreadyGrouped: grouped && child.images.isNotEmpty);
    }
  }

  visit(_Folder(request.path));
  result.sort((a, b) => naturalComparePaths(a.path, b.path));
  return result;
}

bool _isChapterDirectoryName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return false;
  if (RegExp(r'^\d{1,3}$').hasMatch(trimmed)) return true;
  if (RegExp(
    r'^(?:ch|chap|chapter|ep|episode|vol|volume|part|p)\s*[-_.]?\s*\d+',
    caseSensitive: false,
  ).hasMatch(trimmed)) {
    return true;
  }
  if (RegExp(
    r'^(?:第\s*)?(?:\d+|[零一二三四五六七八九十百千两]+)\s*(?:话|話|章|回|卷|集|部|篇|节|節)',
  ).hasMatch(trimmed)) {
    return true;
  }
  if (RegExp(
    r'^(?:番外|特别篇|特別篇|后记|後記|extra|special|side\s*story|bonus|omake)',
    caseSensitive: false,
  ).hasMatch(trimmed)) {
    return true;
  }
  if (RegExp(r'^(?:上|中|下|前|后|後|序|终|終)(?:卷|篇|章|话|話|集|部)?$').hasMatch(trimmed)) {
    return true;
  }
  return false;
}

/// 自然数字序比较路径，保证 `2.jpg` 排在 `10.jpg` 前。
int naturalComparePaths(String a, String b) {
  final aa = a.toLowerCase();
  final bb = b.toLowerCase();
  var ia = 0;
  var ib = 0;

  while (ia < aa.length && ib < bb.length) {
    final ca = aa.codeUnitAt(ia);
    final cb = bb.codeUnitAt(ib);
    final isDigitA = ca >= 48 && ca <= 57;
    final isDigitB = cb >= 48 && cb <= 57;

    if (isDigitA && isDigitB) {
      var enda = ia;
      var endb = ib;
      while (enda < aa.length) {
        final code = aa.codeUnitAt(enda);
        if (code < 48 || code > 57) break;
        enda++;
      }
      while (endb < bb.length) {
        final code = bb.codeUnitAt(endb);
        if (code < 48 || code > 57) break;
        endb++;
      }
      final na = int.tryParse(aa.substring(ia, enda)) ?? 0;
      final nb = int.tryParse(bb.substring(ib, endb)) ?? 0;
      if (na != nb) {
        return na.compareTo(nb);
      }
      ia = enda;
      ib = endb;
      continue;
    }

    if (ca != cb) {
      return ca.compareTo(cb);
    }
    ia++;
    ib++;
  }

  return aa.length.compareTo(bb.length);
}
