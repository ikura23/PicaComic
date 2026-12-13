import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/platform_utils.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/utils/comic_info_xml.dart';
import 'package:zip_flutter/zip_flutter.dart' as zip_flutter;

/// 移植自 EhViewer 的合法本地压缩包扩展名。
const Set<String> kLocalArchiveExtensions = {'.cbz', '.zip'};

const Set<String> kLocalArchiveImageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.jpe',
  '.avif',
};

const Set<String> _kNonComicArchiveExtensions = {
  '.apk',
  '.exe',
  '.dll',
  '.so',
  '.jar',
  '.class',
  '.dex',
  '.pdf',
  '.docx',
  '.xlsx',
  '.pptx',
};

/// 本地漫画扩展元数据（持久化保存于应用数据目录 `local_comic_meta.json`）。
class LocalComicMetadata {
  const LocalComicMetadata({
    this.title = '',
    this.author = '',
    this.summary = '',
    this.tags = const [],
    this.sourceKey = '',
    this.comicId = '',
    this.sourceUrl = '',
    this.matchedAt = 0,
  });

  final String title;
  final String author;
  final String summary;
  final List<String> tags;
  final String sourceKey;
  final String comicId;
  final String sourceUrl;
  final int matchedAt;

  bool get hasSourceInfo =>
      author.isNotEmpty ||
      summary.isNotEmpty ||
      tags.isNotEmpty ||
      sourceKey.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'title': title,
        'author': author,
        'summary': summary,
        'tags': tags,
        'sourceKey': sourceKey,
        'comicId': comicId,
        'sourceUrl': sourceUrl,
        'matchedAt': matchedAt,
      };

  factory LocalComicMetadata.fromJson(Map<String, dynamic> json) {
    return LocalComicMetadata(
      title: json['title']?.toString() ?? '',
      author: json['author']?.toString() ?? '',
      summary: json['summary']?.toString() ?? '',
      tags: (json['tags'] is List)
          ? (json['tags'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      sourceKey: json['sourceKey']?.toString() ?? '',
      comicId: json['comicId']?.toString() ?? '',
      sourceUrl: json['sourceUrl']?.toString() ?? '',
      matchedAt: (json['matchedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 扫描单个 `.cbz`/`.zip` 压缩包得到的章节与条目结构（免整包解压）。
class ProbedArchiveChapter {
  const ProbedArchiveChapter({
    required this.id,
    required this.title,
    required this.entryNames,
  });

  final String id;
  final String title;
  final List<String> entryNames;
}

class ProbedLocalArchive {
  const ProbedLocalArchive({
    required this.archivePath,
    required this.displayTitle,
    required this.chapters,
    required this.coverEntryName,
    this.comicInfo,
    this.ehViewerHint,
  });

  final String archivePath;
  final String displayTitle;
  final List<ProbedArchiveChapter> chapters;
  final String coverEntryName;
  final ComicInfoMetadata? comicInfo;
  final ({String gid, String token})? ehViewerHint;

  int get totalPages =>
      chapters.fold<int>(0, (acc, ch) => acc + ch.entryNames.length);
}

/// 识别出的漫画源命中结果（用于精准拉取详情）。
class DetectedComicSourceRef {
  const DetectedComicSourceRef({
    required this.sourceKey,
    required this.comicId,
    this.sourceUrl = '',
  });

  final String sourceKey;
  final String comicId;
  final String sourceUrl;
}

/// 搜源候选项（用于无编号压缩包手动点选匹配）。
class LocalSourceMatchCandidate {
  const LocalSourceMatchCandidate({
    required this.sourceKey,
    required this.sourceName,
    required this.comic,
  });

  final String sourceKey;
  final String sourceName;
  final BaseComic comic;
}

bool isSupportedLocalArchivePath(String filePath) {
  final ext = p.extension(filePath).toLowerCase();
  return kLocalArchiveExtensions.contains(ext);
}

bool _isArchiveImageName(String entryName) {
  final normalized = entryName.replaceAll('\\', '/');
  if (normalized.isEmpty || normalized.endsWith('/')) return false;
  if (normalized.startsWith('__MACOSX/') ||
      normalized.contains('/__MACOSX/')) {
    return false;
  }
  final base = normalized.split('/').last;
  if (base.isEmpty ||
      base.startsWith('._') ||
      base.toLowerCase() == 'thumb.webp') {
    return false;
  }
  final ext = p.extension(base).toLowerCase();
  return kLocalArchiveImageExtensions.contains(ext);
}

/// 移植 EhViewer 清洗书名逻辑：去除前导编号与常见汉化组/展会方括号前缀，便于标题搜索匹配。
String cleanLocalComicTitleForSearch(String rawTitle) {
  var title = rawTitle.trim();
  for (final ext in kLocalArchiveExtensions) {
    if (title.toLowerCase().endsWith(ext)) {
      title = title.substring(0, title.length - ext.length).trim();
    }
  }
  String stripPrefixes(String s) {
    var out = s.trim();
    out = out.replaceFirst(RegExp(r'^\s*\d{4,}\s*[-_]\s*'), '');
    out = out.replaceFirst(
      RegExp(
        r'^\s*(?:jm|nh|eh|pica)\s*[-_#]?\s*\d+\s*[-_\s]*',
        caseSensitive: false,
      ),
      '',
    );
    return out.trim();
  }

  title = stripPrefixes(title);
  var cleaned = title
      .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
      .replaceAll(RegExp(r'【[^】]*】'), ' ')
      .replaceAll(RegExp(r'\([^)]*\)'), ' ')
      .replaceAll(RegExp(r'（[^）]*）'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  cleaned = stripPrefixes(cleaned);
  return cleaned.length >= 2 ? cleaned : title.trim();
}

/// 从 `.ehviewer` 文本解析 E-Hentai GID 与 10 位 token（移植 EhViewer `SpiderInfo` 规则）。
({String gid, String token})? parseEhViewerInfoText(String content) {
  final lines = content
      .split(RegExp(r'\r?\n'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  // EhViewer SpiderInfo 文本格式常见为 VERSION / startPage / gid / token ...
  for (int i = 0; i < lines.length - 1; i++) {
    if (RegExp(r'^\d{5,}$').hasMatch(lines[i]) &&
        RegExp(r'^[0-9a-fA-F]{10}$').hasMatch(lines[i + 1])) {
      return (gid: lines[i], token: lines[i + 1].toLowerCase());
    }
  }
  final urlMatch = RegExp(
    r'https?://(?:exhentai\.org|e-hentai\.org)/(?:g|mpv)/(\d+)/([0-9a-fA-F]{10})',
  ).firstMatch(content);
  if (urlMatch != null) {
    return (gid: urlMatch.group(1)!, token: urlMatch.group(2)!.toLowerCase());
  }
  return null;
}

/// 三级识别漏斗第 1/2 级：从 URL、ComicInfo、.ehviewer 或文件名精准识别 `(sourceKey, comicId)`。
DetectedComicSourceRef? detectComicSourceFromHints({
  required String fileNameOrTitle,
  ComicInfoMetadata? comicInfo,
  ({String gid, String token})? ehViewerHint,
}) {
  // 1. 优先读 .ehviewer 中的 gid + token
  if (ehViewerHint != null) {
    final url =
        'https://e-hentai.org/g/${ehViewerHint.gid}/${ehViewerHint.token}/';
    return DetectedComicSourceRef(
      sourceKey: 'ehentai',
      comicId: url,
      sourceUrl: url,
    );
  }

  // 2. 解析 ComicInfo.xml <Web> 链接
  final web = comicInfo?.web.trim() ?? '';
  if (web.isNotEmpty) {
    final fromUrl = detectComicSourceFromUrl(web);
    if (fromUrl != null) return fromUrl;
  }

  // 3. 解析文件名中的显式源标识
  final ehInName = RegExp(
    r'(?:eh|ex)?[-_\s]?(\d{5,})[-_/]([0-9a-fA-F]{10})(?:[^0-9a-fA-F]|$)',
    caseSensitive: false,
  ).firstMatch(fileNameOrTitle);
  if (ehInName != null) {
    final url =
        'https://e-hentai.org/g/${ehInName.group(1)}/${ehInName.group(2)!.toLowerCase()}/';
    return DetectedComicSourceRef(
      sourceKey: 'ehentai',
      comicId: url,
      sourceUrl: url,
    );
  }

  final jmMatch = RegExp(
    r'(?:^|[^a-zA-Z0-9])jm\s*[-_#]?\s*(\d{4,})(?:[^0-9]|$)',
    caseSensitive: false,
  ).firstMatch(fileNameOrTitle);
  if (jmMatch != null) {
    final id = jmMatch.group(1)!;
    return DetectedComicSourceRef(
      sourceKey: 'jm',
      comicId: id,
      sourceUrl: 'https://18comic.vip/album/$id',
    );
  }

  final nhMatch = RegExp(
    r'(?:^|[^a-zA-Z0-9])(?:nh|nhentai)\s*[-_#]?\s*(\d{4,})(?:[^0-9]|$)',
    caseSensitive: false,
  ).firstMatch(fileNameOrTitle);
  if (nhMatch != null) {
    final id = nhMatch.group(1)!;
    return DetectedComicSourceRef(
      sourceKey: 'nhentai',
      comicId: id,
      sourceUrl: 'https://nhentai.net/g/$id/',
    );
  }

  final wnacgMatch = RegExp(
    r'(?:^|[^a-zA-Z0-9])(?:wnacg|htmanga)\s*[-_#]?\s*(\d{4,})(?:[^0-9]|$)',
    caseSensitive: false,
  ).firstMatch(fileNameOrTitle);
  if (wnacgMatch != null) {
    final id = wnacgMatch.group(1)!;
    return DetectedComicSourceRef(
      sourceKey: 'htmanga',
      comicId: id,
      sourceUrl: 'https://www.wnacg.com/photos-index-aid-$id.html',
    );
  }

  return null;
}

/// 从常见漫画站 URL 提取 `(sourceKey, comicId)`。
DetectedComicSourceRef? detectComicSourceFromUrl(String rawUrl) {
  final url = rawUrl.trim();
  if (url.isEmpty) return null;

  final eh = RegExp(
    r'https?://(?:exhentai\.org|e-hentai\.org(?:/lofi)?)/(?:g|mpv)/(\d+)/([0-9a-fA-F]{10})',
  ).firstMatch(url);
  if (eh != null) {
    final normalized =
        'https://e-hentai.org/g/${eh.group(1)}/${eh.group(2)!.toLowerCase()}/';
    return DetectedComicSourceRef(
      sourceKey: 'ehentai',
      comicId: normalized,
      sourceUrl: url,
    );
  }

  final nh = RegExp(r'https?://[^/]*nhentai\.[^/]+/g/(\d+)').firstMatch(url);
  if (nh != null) {
    return DetectedComicSourceRef(
      sourceKey: 'nhentai',
      comicId: nh.group(1)!,
      sourceUrl: url,
    );
  }

  final hitomi = RegExp(
    r'https?://hitomi\.la/(?:galleries|doujinshi|manga|cg|gamecg|reader)/[^/\s]*?(\d+)\.html',
  ).firstMatch(url);
  if (hitomi != null) {
    return DetectedComicSourceRef(
      sourceKey: 'hitomi',
      comicId: hitomi.group(1)!,
      sourceUrl: url,
    );
  }

  final jm = RegExp(
    r'https?://[^/]*(?:18comic|jmcomic)[^/]*/(?:album|photo)/(\d+)',
    caseSensitive: false,
  ).firstMatch(url);
  if (jm != null) {
    return DetectedComicSourceRef(
      sourceKey: 'jm',
      comicId: jm.group(1)!,
      sourceUrl: url,
    );
  }

  final wnacg = RegExp(
    r'https?://[^/]*wnacg[^/]*/photos-(?:index|slide)-aid-(\d+)\.html',
    caseSensitive: false,
  ).firstMatch(url);
  if (wnacg != null) {
    return DetectedComicSourceRef(
      sourceKey: 'htmanga',
      comicId: wnacg.group(1)!,
      sourceUrl: url,
    );
  }

  return null;
}

/// 免解压扫描 `.cbz` / `.zip` 压缩包（支持纯 Dart `archive` 兜底，方便单测及跨平台）。
///
/// 移植 EhViewer 校验规则：
/// - 自动跳过 `__MACOSX/`、`._*`、`thumb.webp`；
/// - `.cbz` 或含 `ComicInfo.xml`/`.ehviewer` 有 `>= 1` 张图片即合法；
/// - 普通 `.zip` 排除非漫画可执行/文档包且需 `>= 3` 张图、图片占比 `>= 50%`；
/// - 按自然数字序排列图片，自动识别包内多章节子目录。
ProbedLocalArchive? probeLocalComicArchiveSync(
  String archivePath, {
  bool usePortableDecoder = false,
}) {
  final file = File(archivePath);
  if (!file.existsSync() || !isSupportedLocalArchivePath(archivePath)) {
    return null;
  }

  final isCbz = p.extension(archivePath).toLowerCase() == '.cbz';
  final allFileEntries = <String>[];
  String? comicInfoEntry;
  String? ehViewerEntry;

  String? readTextEntry(String targetEntryName) {
    if (usePortableDecoder || PlatformUtils.isOhos) {
      final bytes = file.readAsBytesSync();
      final decoded = archive.ZipDecoder().decodeBytes(bytes);
      for (final item in decoded) {
        if (item.isFile && item.name == targetEntryName) {
          return utf8.decode(item.content as List<int>, allowMalformed: true);
        }
      }
      return null;
    }
    final zip = zip_flutter.ZipFile.openRead(archivePath);
    File? tmp;
    try {
      for (int i = 0; i < zip.entriesCount; i++) {
        final entry = zip.getEntryByIndex(i);
        if (!entry.isDir && entry.name == targetEntryName) {
          tmp = File(
            '${Directory.systemTemp.path}/pica_meta_${DateTime.now().microsecondsSinceEpoch}.tmp',
          );
          entry.writeToFile(tmp.path);
          return utf8.decode(tmp.readAsBytesSync(), allowMalformed: true);
        }
      }
    } finally {
      zip.close();
      if (tmp != null && tmp.existsSync()) {
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
    }
    return null;
  }

  try {
    if (usePortableDecoder || PlatformUtils.isOhos) {
      final bytes = file.readAsBytesSync();
      final decoded = archive.ZipDecoder().decodeBytes(bytes);
      for (final entry in decoded) {
        if (!entry.isFile || entry.name.isEmpty) continue;
        allFileEntries.add(entry.name);
      }
    } else {
      final zip = zip_flutter.ZipFile.openRead(archivePath);
      try {
        for (int i = 0; i < zip.entriesCount; i++) {
          final entry = zip.getEntryByIndex(i);
          if (entry.isDir || entry.name.isEmpty) continue;
          allFileEntries.add(entry.name);
        }
      } finally {
        zip.close();
      }
    }
  } catch (e, s) {
    LogManager.addLog(
      LogLevel.warning,
      'LocalArchive',
      'Failed to probe archive $archivePath: $e\n$s',
    );
    return null;
  }

  final imageEntries = <String>[];
  int nonJunkCount = 0;
  for (final rawName in allFileEntries) {
    final norm = rawName.replaceAll('\\', '/');
    if (norm.startsWith('__MACOSX/') || norm.contains('/__MACOSX/')) continue;
    final base = norm.split('/').last;
    if (base.isEmpty || base.startsWith('._')) continue;

    final lowerBase = base.toLowerCase();
    if (lowerBase == 'comicinfo.xml' && comicInfoEntry == null) {
      comicInfoEntry = rawName;
    } else if (lowerBase == '.ehviewer' && ehViewerEntry == null) {
      ehViewerEntry = rawName;
    }

    final ext = p.extension(lowerBase);
    if (!isCbz && _kNonComicArchiveExtensions.contains(ext)) {
      return null;
    }
    nonJunkCount++;
    if (_isArchiveImageName(rawName)) {
      imageEntries.add(rawName);
    }
  }

  if (imageEntries.isEmpty) return null;
  final hasComicMeta = comicInfoEntry != null || ehViewerEntry != null;
  if (!isCbz && !hasComicMeta) {
    if (imageEntries.length < 3 || imageEntries.length * 2 < nonJunkCount) {
      return null;
    }
  }

  imageEntries.sort(compareNatural);

  // 解析包内元数据
  ComicInfoMetadata? comicInfo;
  if (comicInfoEntry != null) {
    try {
      final xmlText = readTextEntry(comicInfoEntry);
      if (xmlText != null) {
        comicInfo = ComicInfoMetadata.parseXmlString(xmlText);
      }
    } catch (_) {}
  }

  ({String gid, String token})? ehHint;
  if (ehViewerEntry != null) {
    try {
      final text = readTextEntry(ehViewerEntry);
      if (text != null) {
        ehHint = parseEhViewerInfoText(text);
      }
    } catch (_) {}
  }

  // 智能检测包内是否包含多个章节目录（去除共同单层外包目录后按直接父目录分组）
  final chapters = _groupArchiveEntriesIntoChapters(imageEntries);
  final coverEntry = imageEntries.firstWhere(
    (name) =>
        p.basenameWithoutExtension(name.replaceAll('\\', '/')).toLowerCase() ==
        'cover',
    orElse: () => imageEntries.first,
  );

  final fileTitle = p.basenameWithoutExtension(archivePath);
  final displayTitle = (comicInfo != null && comicInfo.title.isNotEmpty)
      ? comicInfo.title
      : fileTitle;

  return ProbedLocalArchive(
    archivePath: archivePath,
    displayTitle: displayTitle,
    chapters: chapters,
    coverEntryName: coverEntry,
    comicInfo: comicInfo,
    ehViewerHint: ehHint,
  );
}

List<ProbedArchiveChapter> _groupArchiveEntriesIntoChapters(
  List<String> sortedImageEntries,
) {
  final normalizedList = sortedImageEntries
      .map((e) => (raw: e, norm: e.replaceAll('\\', '/')))
      .toList();

  // 检查是否所有文件都在同一个顶层外包文件夹下（例如 "ComicName/Ch1/01.jpg"）
  final topDirs = normalizedList
      .map((e) => e.norm.contains('/') ? e.norm.split('/').first : '')
      .toSet();
  final stripTop = topDirs.length == 1 && topDirs.first.isNotEmpty;

  final grouped = <String, List<String>>{};
  for (final item in normalizedList) {
    var rel = item.norm;
    if (stripTop) {
      rel = rel.substring(topDirs.first.length + 1);
    }
    final slashIdx = rel.lastIndexOf('/');
    final dirKey = slashIdx > 0 ? rel.substring(0, slashIdx) : '';
    grouped.putIfAbsent(dirKey, () => []).add(item.raw);
  }

  // 若只有一个目录或根目录混杂，合并为单卷 Main
  if (grouped.length <= 1) {
    return [
      ProbedArchiveChapter(
        id: 'main',
        title: 'Main',
        entryNames: sortedImageEntries,
      ),
    ];
  }

  final sortedKeys = grouped.keys.toList()..sort(compareNatural);
  return [
    for (final k in sortedKeys)
      ProbedArchiveChapter(
        id: k.isEmpty ? 'root' : k,
        title: k.isEmpty ? 'Main' : k.split('/').last,
        entryNames: grouped[k]!,
      ),
  ];
}

/// 按需从 `.cbz`/`.zip` 提取单个条目到指定目标文件（先写临时 `.part` 再原子重命名，防并发读到半截文件）。
Future<File> extractSingleArchiveEntry({
  required String archivePath,
  required String entryName,
  required String destinationFilePath,
  bool usePortableDecoder = false,
}) async {
  final destFile = File(destinationFilePath);
  if (destFile.existsSync() && destFile.lengthSync() > 0) {
    return destFile;
  }
  destFile.parent.createSync(recursive: true);
  final partFile = File(
    '$destinationFilePath.${DateTime.now().microsecondsSinceEpoch}.part',
  );

  try {
    if (usePortableDecoder || PlatformUtils.isOhos) {
      final bytes = await File(archivePath).readAsBytes();
      final decoded = archive.ZipDecoder().decodeBytes(bytes);
      bool found = false;
      for (final item in decoded) {
        if (item.isFile && item.name == entryName) {
          await partFile.writeAsBytes(item.content as List<int>, flush: true);
          found = true;
          break;
        }
      }
      if (!found) {
        throw Exception('Archive entry not found: $entryName');
      }
    } else {
      final zip = zip_flutter.ZipFile.openRead(archivePath);
      try {
        bool found = false;
        for (int i = 0; i < zip.entriesCount; i++) {
          final entry = zip.getEntryByIndex(i);
          if (!entry.isDir && entry.name == entryName) {
            entry.writeToFile(partFile.path);
            found = true;
            break;
          }
        }
        if (!found) {
          throw Exception('Archive entry not found: $entryName');
        }
      } finally {
        zip.close();
      }
    }

    if (destFile.existsSync() && destFile.lengthSync() > 0) {
      if (partFile.existsSync()) {
        partFile.deleteSync();
      }
      return destFile;
    }
    try {
      partFile.renameSync(destFile.path);
    } on FileSystemException {
      partFile.copySync(destFile.path);
      if (partFile.existsSync()) {
        partFile.deleteSync();
      }
    }
    return destFile;
  } catch (_) {
    if (partFile.existsSync()) {
      try {
        partFile.deleteSync();
      } catch (_) {}
    }
    rethrow;
  }
}

/// 本地漫画扩展元数据持久化存储（`App.dataPath/local_comic_meta.json`）。
class LocalComicMetadataStore {
  LocalComicMetadataStore._();

  static final LocalComicMetadataStore instance = LocalComicMetadataStore._();

  bool _loaded = false;
  final Map<String, LocalComicMetadata> _map = {};

  File get _storeFile =>
      File('${App.dataPath}${Platform.pathSeparator}local_comic_meta.json');

  String _keyFor(String comicPath) => comicPath.trim().toLowerCase();

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (_storeFile.existsSync()) {
        final raw = jsonDecode(await _storeFile.readAsString());
        if (raw is Map) {
          for (final entry in raw.entries) {
            if (entry.value is Map) {
              _map[entry.key.toString()] = LocalComicMetadata.fromJson(
                Map<String, dynamic>.from(entry.value as Map),
              );
            }
          }
        }
      }
    } catch (_) {}
  }

  LocalComicMetadata? getSync(String comicPath) => _map[_keyFor(comicPath)];

  Future<void> save(String comicPath, LocalComicMetadata meta) async {
    await ensureLoaded();
    _map[_keyFor(comicPath)] = meta;
    try {
      _storeFile.parent.createSync(recursive: true);
      await _storeFile.writeAsString(
        jsonEncode({
          for (final e in _map.entries) e.key: e.value.toJson(),
        }),
      );
    } catch (_) {}
  }

  /// 为压缩包封面或单页计算稳定的本地缓存文件路径。
  static String buildArchiveCachePath({
    required String bucket,
    required String archivePath,
    required String entryName,
  }) {
    final hash = md5
        .convert(utf8.encode('$archivePath::$entryName'))
        .toString();
    final ext = p.extension(entryName).toLowerCase();
    final safeExt = kLocalArchiveImageExtensions.contains(ext) ? ext : '.jpg';
    return '${App.cachePath}${Platform.pathSeparator}$bucket${Platform.pathSeparator}$hash$safeExt';
  }
}

/// 三级智能认源与联网元数据补全服务（统一面向已启用 JS 源 `ComicSource.sources`）。
class LocalComicSourceEnricher {
  /// 尝试根据本地提示（ComicInfo / .ehviewer / 文件名编号）自动精准识别漫画源并拉取完整元数据。
  static Future<LocalComicMetadata?> tryAutoEnrich({
    required String comicPath,
    required String rawTitle,
    ComicInfoMetadata? comicInfo,
    ({String gid, String token})? ehViewerHint,
  }) async {
    // 先保留本地解析到的 ComicInfo 元数据作为保底
    final localFallback = comicInfo != null
        ? LocalComicMetadata(
            title: comicInfo.title.isNotEmpty ? comicInfo.title : rawTitle,
            author: comicInfo.author,
            summary: comicInfo.summary,
            tags: comicInfo.tags,
            sourceUrl: comicInfo.web,
            matchedAt: DateTime.now().millisecondsSinceEpoch,
          )
        : null;

    final detected = detectComicSourceFromHints(
      fileNameOrTitle: p.basename(comicPath),
      comicInfo: comicInfo,
      ehViewerHint: ehViewerHint,
    );

    if (detected != null) {
      final source = ComicSource.find(detected.sourceKey);
      if (source?.loadComicInfo != null) {
        try {
          final res = await source!.loadComicInfo!(detected.comicId);
          if (!res.error) {
            final enriched = _fromComicInfoData(
              res.data,
              sourceKey: source.key,
              comicId: detected.comicId,
              fallbackUrl: detected.sourceUrl,
            );
            await LocalComicMetadataStore.instance.save(comicPath, enriched);
            return enriched;
          }
        } catch (e) {
          LogManager.addLog(
            LogLevel.warning,
            'LocalArchive',
            'Auto enrich failed for ${detected.sourceKey}:${detected.comicId}: $e',
          );
        }
      }
      // 即使当前未装对应 JS 源或离线，也把识别到的 sourceKey/URL 与本地 ComicInfo 保存下来
      final partial = LocalComicMetadata(
        title: localFallback?.title.isNotEmpty == true
            ? localFallback!.title
            : rawTitle,
        author: localFallback?.author ?? '',
        summary: localFallback?.summary ?? '',
        tags: localFallback?.tags ?? const [],
        sourceKey: detected.sourceKey,
        comicId: detected.comicId,
        sourceUrl: detected.sourceUrl,
        matchedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await LocalComicMetadataStore.instance.save(comicPath, partial);
      return partial;
    }

    if (localFallback != null) {
      await LocalComicMetadataStore.instance.save(comicPath, localFallback);
    }
    return localFallback;
  }

  /// 第 3 级：清洗书名并向所有已启用且支持搜索的漫画源并行检索候选列表，供用户点选补全。
  static Future<List<LocalSourceMatchCandidate>> searchCandidates(
    String rawTitle,
  ) async {
    final keyword = cleanLocalComicTitleForSearch(rawTitle);
    if (keyword.isEmpty) return const [];

    final searchableSources = ComicSource.sources
        .where((s) => s.searchPageData?.loadPage != null)
        .toList();
    if (searchableSources.isEmpty) return const [];

    final results = <LocalSourceMatchCandidate>[];
    await Future.wait(
      searchableSources.map((source) async {
        try {
          final options = <String>[
            for (final opt in source.searchPageData?.searchOptions ?? const [])
              opt.defaultValue,
          ];
          final res = await source.searchPageData!.loadPage!(
            keyword,
            1,
            options,
          ).timeout(const Duration(seconds: 8));
          if (!res.error) {
            for (final comic in res.data.take(4)) {
              results.add(
                LocalSourceMatchCandidate(
                  sourceKey: source.key,
                  sourceName: source.name,
                  comic: comic,
                ),
              );
            }
          }
        } catch (_) {
          // 单个漫画源超时或异常不影响其他源返回候选
        }
      }),
    );
    return results;
  }

  /// 用户点选候选项后，拉取完整详情并落盘写入本地元数据。
  static Future<LocalComicMetadata?> applyCandidate({
    required String comicPath,
    required LocalSourceMatchCandidate candidate,
  }) async {
    final source = ComicSource.find(candidate.sourceKey);
    if (source?.loadComicInfo != null) {
      try {
        final res = await source!.loadComicInfo!(candidate.comic.id);
        if (!res.error) {
          final meta = _fromComicInfoData(
            res.data,
            sourceKey: source.key,
            comicId: candidate.comic.id,
            fallbackUrl: res.data.url ?? '',
          );
          await LocalComicMetadataStore.instance.save(comicPath, meta);
          return meta;
        }
      } catch (_) {}
    }

    final basic = LocalComicMetadata(
      title: candidate.comic.title,
      author: candidate.comic.subTitle,
      summary: candidate.comic.description,
      tags: candidate.comic.tags,
      sourceKey: candidate.sourceKey,
      comicId: candidate.comic.id,
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await LocalComicMetadataStore.instance.save(comicPath, basic);
    return basic;
  }

  static LocalComicMetadata _fromComicInfoData(
    ComicInfoData info, {
    required String sourceKey,
    required String comicId,
    required String fallbackUrl,
  }) {
    final flatTags = <String>[];
    for (final entry in info.tags.entries) {
      final ns = entry.key.trim();
      for (final tag in entry.value) {
        final t = tag.trim();
        if (t.isEmpty) continue;
        flatTags.add(ns.isEmpty ? t : '$ns:$t');
      }
    }
    return LocalComicMetadata(
      title: info.title,
      author: info.subTitle ?? '',
      summary: info.description ?? '',
      tags: flatTags,
      sourceKey: sourceKey,
      comicId: comicId,
      sourceUrl: (info.url != null && info.url!.isNotEmpty)
          ? info.url!
          : fallbackUrl,
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}
