import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart' as archive;
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/image_translation/rate_limiter.dart';
import 'package:pica_comic/foundation/platform_utils.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_main_network.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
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

  /// 是否已实际补全了作者、简介或标签等详情信息（区别于仅记录了 sourceKey 壳子）。
  bool get hasRichDetails =>
      author.isNotEmpty || summary.isNotEmpty || tags.isNotEmpty;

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

/// 去除 EhViewer 下载文件夹/文件常见的前导数字编号前缀（如 `3456789-漫画标题` → `漫画标题`）。
///
/// 覆盖 `gid-token`、括号编号、`#` 编号、数字 + 分隔符、4 位及以上数字接左括号、
/// 5 位及以上数字 + 空白/直接接非数字等格式，并通过循环剥离支持多层组合（最多 4 层）。
/// 纯数字名称原样返回，避免把纯数字文件夹裁空；4 位数字仅在明确分隔符或左括号前才剥离，
/// 防止误伤 `1984 George Orwell`、`2024年度精选`、`12 标题`、`2.5次元的诱惑` 这类正常标题。
String stripLeadingNumericId(String rawName) {
  final trimmed = rawName.trim();
  if (trimmed.isEmpty) return trimmed;

  // 各格式的前导编号模式，顺序由具体到宽松，逐轮循环剥离
  final patterns = <RegExp>[
    // EhViewer gid-token 前缀：`1234567-abcdef0123-标题`、`1234567-abcdef0123[汉化组]标题`
    RegExp(
      r'^\s*\d{4,}\s*[-_]\s*[0-9a-fA-F]{6,12}(?![0-9a-fA-F])\s*[-_.:：—–、|｜~～·,，/\s]*',
    ),
    // 括号/方括号包裹编号：`[01] 标题`、`[123] 标题`、`【01】标题`、`[1234567-abcdef0123] 标题`
    RegExp(
      r'^\s*[\[\(【（]\s*(?:#?\d{1,}|\d{4,}\s*[-_]\s*[0-9a-fA-F]{6,12})\s*[\]\)】）]\s*[-_.:：—–、|｜~～·,，/\s]*',
    ),
    // `#` 编号前缀：`#123 标题`、`#123456标题`
    RegExp(r'^\s*#\d+\s*[-_.:：—–、|｜~～·,，/\s]*'),
    // 1~3 位数字 + 明确分隔符：`01_标题`、`123-标题`、`123. 标题`（`\.(?!\d)` 保护 `2.5次元的诱惑`）
    RegExp(r'^\s*\d{1,3}\s*(?:[-_:：—–、|｜~～·,，]|\.(?!\d))\s*'),
    // 4 位及以上数字 + 明确分隔符：`1234567-标题`、`1234567|标题`、`1234567·标题`
    RegExp(r'^\s*\d{4,}\s*[-_.:：—–、|｜~～·,，]\s*'),
    // 4 位及以上数字直接接左括号：`123456[汉化组]标题`、`1234【全彩】标题`（不伤 `2024年度精选`）
    RegExp(r'^\s*\d{4,}\s*(?=[\[【\(（])'),
    // 5 位及以上数字 + 空白或直接接非数字：`1234567 标题`、`1234567标题`（纯数字时回退保护）
    RegExp(r'^\s*\d{5,}(?:\s+|(?=[^\d\s]))'),
  ];

  var current = trimmed;
  for (var round = 0; round < 4; round++) {
    var changed = false;
    for (final pattern in patterns) {
      final next = current.replaceFirst(pattern, '').trim();
      if (next != current && next.isNotEmpty) {
        current = next;
        changed = true;
      }
    }
    if (!changed) break;
  }
  return current.isNotEmpty ? current : trimmed;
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
    var out = stripLeadingNumericId(s);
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

/// 从 `.ehviewer` 原始字节解析 E-Hentai GID 与 10 位 token。
/// 同时兼容新版 EhViewer CBOR 二进制 `SpiderInfo` 与旧版纯文本格式。
({String gid, String token})? parseEhViewerInfoBytes(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  final fromCbor = _parseEhViewerCborBytes(bytes);
  if (fromCbor != null) return fromCbor;
  final text = utf8.decode(bytes, allowMalformed: true);
  return parseEhViewerInfoText(text);
}

/// 轻量纯 Dart CBOR 解码，专门提取 EhViewer `SpiderInfo` 中的 `gid` 与 `token`。
({String gid, String token})? _parseEhViewerCborBytes(Uint8List bytes) {
  try {
    final reader = _SimpleCborReader(bytes);
    final decoded = reader.readValue();
    if (decoded is Map) {
      final rawGid = decoded['gid'];
      final rawToken = decoded['token'];
      final gidStr = rawGid is int && rawGid > 0
          ? rawGid.toString()
          : (rawGid is String && RegExp(r'^\d{5,}$').hasMatch(rawGid.trim())
              ? rawGid.trim()
              : null);
      final tokenStr = rawToken is String
          ? rawToken.trim().toLowerCase()
          : null;
      if (gidStr != null &&
          tokenStr != null &&
          RegExp(r'^[0-9a-f]{10}$').hasMatch(tokenStr)) {
        return (gid: gidStr, token: tokenStr);
      }
    }
  } catch (_) {
    // 非标准 CBOR 或截断流，继续走后续兜底
  }

  // 兜底：部分 CBOR 文件末尾被截断但头部已有 `gid` 与 `token` 键值，直接按字节序列安全扫描
  try {
    String? gidStr;
    String? tokenStr;
    // 查找 CBOR 文本键 "gid" (0x63 0x67 0x69 0x64)
    for (int i = 0; i <= bytes.length - 5; i++) {
      if (bytes[i] == 0x63 &&
          bytes[i + 1] == 0x67 &&
          bytes[i + 2] == 0x69 &&
          bytes[i + 3] == 0x64) {
        final r = _SimpleCborReader(bytes, offset: i + 4);
        final v = r.readValue();
        if (v is int && v >= 10000) {
          gidStr = v.toString();
          break;
        }
      }
    }
    // 查找 CBOR 文本键 "token" (0x65 0x74 0x6F 0x6B 0x65 0x6E)
    for (int i = 0; i <= bytes.length - 17; i++) {
      if (bytes[i] == 0x65 &&
          bytes[i + 1] == 0x74 &&
          bytes[i + 2] == 0x6F &&
          bytes[i + 3] == 0x6B &&
          bytes[i + 4] == 0x65 &&
          bytes[i + 5] == 0x6E) {
        final r = _SimpleCborReader(bytes, offset: i + 6);
        final v = r.readValue();
        if (v is String && RegExp(r'^[0-9a-fA-F]{10}$').hasMatch(v)) {
          tokenStr = v.toLowerCase();
          break;
        }
      }
    }
    if (gidStr != null && tokenStr != null) {
      return (gid: gidStr, token: tokenStr);
    }
  } catch (_) {}

  return null;
}

class _SimpleCborReader {
  _SimpleCborReader(this.data, {this.offset = 0});

  final Uint8List data;
  int offset;

  dynamic readValue() {
    if (offset >= data.length) {
      throw const FormatException('Unexpected end of CBOR data');
    }
    final initial = data[offset++];
    final major = initial >> 5;
    final additional = initial & 0x1F;

    switch (major) {
      case 0: // 无符号整数
        return _readLength(additional);
      case 1: // 负整数
        return -1 - _readLength(additional);
      case 2: // 字节串
        if (additional == 31) {
          final chunks = <int>[];
          while (offset < data.length && data[offset] != 0xFF) {
            final chunk = readValue();
            if (chunk is List<int>) chunks.addAll(chunk);
          }
          if (offset < data.length) offset++;
          return Uint8List.fromList(chunks);
        }
        final len = _readLength(additional);
        final slice = data.sublist(offset, offset + len);
        offset += len;
        return slice;
      case 3: // UTF-8 字符串
        if (additional == 31) {
          final sb = StringBuffer();
          while (offset < data.length && data[offset] != 0xFF) {
            final chunk = readValue();
            if (chunk is String) sb.write(chunk);
          }
          if (offset < data.length) offset++;
          return sb.toString();
        }
        final len = _readLength(additional);
        final str = utf8.decode(
          data.sublist(offset, offset + len),
          allowMalformed: true,
        );
        offset += len;
        return str;
      case 4: // 数组
        final list = <dynamic>[];
        if (additional == 31) {
          while (offset < data.length && data[offset] != 0xFF) {
            list.add(readValue());
          }
          if (offset < data.length) offset++;
        } else {
          final len = _readLength(additional);
          for (int i = 0; i < len; i++) {
            list.add(readValue());
          }
        }
        return list;
      case 5: // Map
        final map = <dynamic, dynamic>{};
        if (additional == 31) {
          while (offset < data.length && data[offset] != 0xFF) {
            final k = readValue();
            final v = readValue();
            map[k] = v;
          }
          if (offset < data.length) offset++;
        } else {
          final len = _readLength(additional);
          for (int i = 0; i < len; i++) {
            final k = readValue();
            final v = readValue();
            map[k] = v;
          }
        }
        return map;
      case 6: // 语义标签
        _readLength(additional);
        return readValue();
      case 7: // 简单值/浮点
        if (additional == 20) return false;
        if (additional == 21) return true;
        if (additional == 22 || additional == 23) return null;
        if (additional == 24) {
          offset += 1;
          return null;
        }
        if (additional == 25) {
          offset += 2;
          return 0.0;
        }
        if (additional == 26) {
          offset += 4;
          return 0.0;
        }
        if (additional == 27) {
          offset += 8;
          return 0.0;
        }
        return null;
      default:
        return null;
    }
  }

  int _readLength(int additional) {
    if (additional < 24) return additional;
    if (additional == 24) {
      return data[offset++];
    }
    if (additional == 25) {
      final v = (data[offset] << 8) | data[offset + 1];
      offset += 2;
      return v;
    }
    if (additional == 26) {
      final v = (data[offset] << 24) |
          (data[offset + 1] << 16) |
          (data[offset + 2] << 8) |
          data[offset + 3];
      offset += 4;
      return v;
    }
    if (additional == 27) {
      int v = 0;
      for (int i = 0; i < 8; i++) {
        v = (v << 8) | data[offset + i];
      }
      offset += 8;
      return v;
    }
    throw FormatException('Unsupported CBOR additional info: $additional');
  }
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

  Uint8List? readBytesEntry(String targetEntryName) {
    if (usePortableDecoder || PlatformUtils.isOhos) {
      final input = archive.InputFileStream(archivePath);
      try {
        final decoded = archive.ZipDecoder().decodeBuffer(input);
        for (final item in decoded) {
          if (item.isFile && item.name == targetEntryName) {
            return Uint8List.fromList(item.content as List<int>);
          }
        }
      } finally {
        input.close();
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
          return tmp.readAsBytesSync();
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

  String? readTextEntry(String targetEntryName) {
    final bytes = readBytesEntry(targetEntryName);
    if (bytes == null) return null;
    return utf8.decode(bytes, allowMalformed: true);
  }

  try {
    if (usePortableDecoder || PlatformUtils.isOhos) {
      final input = archive.InputFileStream(archivePath);
      try {
        final decoded = archive.ZipDecoder().decodeBuffer(input);
        for (final entry in decoded) {
          if (!entry.isFile || entry.name.isEmpty) continue;
          allFileEntries.add(entry.name);
        }
      } finally {
        input.close();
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
      final rawBytes = readBytesEntry(ehViewerEntry);
      if (rawBytes != null) {
        ehHint = parseEhViewerInfoBytes(rawBytes);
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

  final fileTitle = stripLeadingNumericId(p.basenameWithoutExtension(archivePath));
  final displayTitle = (comicInfo != null && comicInfo.title.isNotEmpty)
      ? stripLeadingNumericId(comicInfo.title)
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

final _archiveGate = ConcurrencyGate((_) => 2);

final Map<String, Future<File>> _inflightExtractions = <String, Future<File>>{};

String _extractionDestinationKey(String destinationFilePath) {
  final normalized = p.normalize(p.absolute(destinationFilePath.trim()));
  return Platform.isWindows || Platform.isMacOS
      ? normalized.toLowerCase()
      : normalized;
}

/// 按需从 `.cbz`/`.zip` 提取单个条目到指定目标文件（先写临时 `.part` 再原子重命名，防并发读到半截文件）。
Future<File> extractSingleArchiveEntry({
  required String archivePath,
  required String entryName,
  required String destinationFilePath,
  bool usePortableDecoder = false,
}) {
  // 以目标文件规范路径做单飞合并：同一页的重复请求（包括进入 Isolate 前）
  // 共享同一个提取 Future，避免多个任务同时重命名同一目标而互相失败或覆盖缓存。
  final key = _extractionDestinationKey(destinationFilePath);
  final pending = _inflightExtractions[key];
  if (pending != null) return pending;

  final completer = Completer<File>();
  final future = completer.future;
  _inflightExtractions[key] = future;

  _extractSingleArchiveEntryTask(
    archivePath: archivePath,
    entryName: entryName,
    destinationFilePath: destinationFilePath,
    usePortableDecoder: usePortableDecoder,
  ).then(
    (file) {
      if (identical(_inflightExtractions[key], future)) {
        _inflightExtractions.remove(key);
      }
      if (!completer.isCompleted) {
        completer.complete(file);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (identical(_inflightExtractions[key], future)) {
        _inflightExtractions.remove(key);
      }
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  return future;
}

Future<File> _extractSingleArchiveEntryTask({
  required String archivePath,
  required String entryName,
  required String destinationFilePath,
  required bool usePortableDecoder,
}) async {
  final dest = File(destinationFilePath);
  if (await dest.exists() && await dest.length() > 0) return dest;
  final portable = usePortableDecoder || PlatformUtils.isOhos;
  await _archiveGate.acquire('pages');
  try {
    return await Isolate.run(() => _extractEntry(
          archivePath: archivePath,
          entryName: entryName,
          destinationFilePath: destinationFilePath,
          usePortableDecoder: portable,
        ));
  } finally {
    _archiveGate.release('pages');
  }
}

/// 当前正在提取写入中的 `.part` 路径集合，防止并发缓存清理误删活跃提取临时文件。
final Set<String> _activeArchivePartPaths = <String>{};

Future<File> _extractEntry({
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
  final normalizedPartPath = p.normalize(partFile.path).toLowerCase();
  _activeArchivePartPaths.add(normalizedPartPath);

  try {
    if (usePortableDecoder || PlatformUtils.isOhos) {
      final input = archive.InputFileStream(archivePath);
      try {
        final decoded = archive.ZipDecoder().decodeBuffer(input);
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
      } finally {
        input.close();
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
    if (partFile.lengthSync() == 0) throw const FormatException('压缩包内图片为空');
    try {
      partFile.renameSync(destFile.path);
    } on FileSystemException {
      // 若其他任务/外部发布者已发布有效目标缓存，则复用且不删除已发布文件；
      // 目标仍不存在或为空时保留真实错误，由外层清理临时文件并允许重试。
      var hasPublishedCache = false;
      try {
        hasPublishedCache =
            destFile.existsSync() && destFile.lengthSync() > 0;
      } catch (_) {}
      if (hasPublishedCache) {
        if (partFile.existsSync()) {
          try {
            partFile.deleteSync();
          } catch (_) {}
        }
        return destFile;
      }
      rethrow;
    }
    return destFile;
  } catch (_) {
    if (partFile.existsSync()) {
      try {
        partFile.deleteSync();
      } catch (_) {}
    }
    rethrow;
  } finally {
    _activeArchivePartPaths.remove(normalizedPartPath);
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
    await _flush();
  }

  /// 仅移除单条元数据记录，绝不触碰磁盘上的漫画原件。
  Future<bool> remove(String comicPath) async {
    await ensureLoaded();
    final key = _keyFor(comicPath);
    if (_map.remove(key) == null) return false;
    await _flush();
    return true;
  }

  /// 移除位于 [directoryPath] 之下（含其自身）的所有元数据记录，绝不触碰磁盘原件。
  Future<int> removeUnderDirectory(String directoryPath) async {
    await ensureLoaded();
    final trimmed = directoryPath.trim();
    if (trimmed.isEmpty) return 0;
    final normalizedRoot = p.normalize(p.absolute(trimmed));
    final sep = Platform.pathSeparator;
    final prefix = normalizedRoot.endsWith(sep)
        ? normalizedRoot
        : '$normalizedRoot$sep';
    final lowerRoot = normalizedRoot.toLowerCase();
    final lowerPrefix = prefix.toLowerCase();
    final keysToRemove = <String>[];
    for (final key in _map.keys) {
      final normalizedKey = p.normalize(p.absolute(key)).toLowerCase();
      if (normalizedKey == lowerRoot || normalizedKey.startsWith(lowerPrefix)) {
        keysToRemove.add(key);
      }
    }
    if (keysToRemove.isEmpty) return 0;
    for (final key in keysToRemove) {
      _map.remove(key);
    }
    await _flush();
    return keysToRemove.length;
  }

  Future<void> _flush() async {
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
    final stat = File(archivePath).statSync();
    final hash = md5
        .convert(utf8.encode('$archivePath::${stat.modified.microsecondsSinceEpoch}::${stat.size}::$entryName'))
        .toString();
    final ext = p.extension(entryName).toLowerCase();
    final safeExt = kLocalArchiveImageExtensions.contains(ext) ? ext : '.jpg';
    return '${App.cachePath}${Platform.pathSeparator}$bucket${Platform.pathSeparator}$hash$safeExt';
  }
}

/// 三级智能认源与联网元数据补全服务（同时打通内置源原生网络接口与外部 JS 源）。
class LocalComicSourceEnricher {
  /// 根据 sourceKey 与 comicId 联网拉取完整作品元数据（优先外部 JS 源，其次内置源原生接口）。
  static Future<LocalComicMetadata?> fetchMetadataFromSource({
    required String sourceKey,
    required String comicId,
    String fallbackUrl = '',
  }) async {
    final source = ComicSource.find(sourceKey);
    if (source?.loadComicInfo != null) {
      try {
        final res = await source!.loadComicInfo!(comicId)
            .timeout(const Duration(seconds: 15));
        if (!res.error) {
          return _fromComicInfoData(
            res.data,
            sourceKey: source.key,
            comicId: comicId,
            fallbackUrl: fallbackUrl,
          );
        }
      } catch (e) {
        LogManager.addLog(
          LogLevel.warning,
          'LocalArchive',
          'JS source fetch failed for $sourceKey:$comicId: $e',
        );
      }
    }

    // 内置源（ehentai/jm/picacg/nhentai/htmanga/hitomi）未配置 loadComicInfo，直接走原生网络层
    try {
      switch (sourceKey) {
        case 'ehentai':
          return await _fetchEhentaiMetadata(comicId, fallbackUrl: fallbackUrl);
        case 'jm':
          return await _fetchJmMetadata(comicId, fallbackUrl: fallbackUrl);
        case 'nhentai':
          return await _fetchNhentaiMetadata(comicId, fallbackUrl: fallbackUrl);
        case 'htmanga':
          return await _fetchHtmangaMetadata(comicId, fallbackUrl: fallbackUrl);
        case 'hitomi':
          return await _fetchHitomiMetadata(comicId, fallbackUrl: fallbackUrl);
        case 'picacg':
          return await _fetchPicacgMetadata(comicId, fallbackUrl: fallbackUrl);
      }
    } catch (e) {
      LogManager.addLog(
        LogLevel.warning,
        'LocalArchive',
        'Built-in source fetch failed for $sourceKey:$comicId: $e',
      );
    }
    return null;
  }

  static Future<LocalComicMetadata?> _fetchEhentaiMetadata(
    String comicId, {
    required String fallbackUrl,
  }) async {
    var targetUrl = comicId.trim();
    if (!targetUrl.startsWith('http')) {
      targetUrl = fallbackUrl.trim();
    }
    if (targetUrl.isEmpty) return null;

    var res = await EhNetwork()
        .getGalleryInfo(targetUrl, false)
        .timeout(const Duration(seconds: 15));
    // 若 e-hentai 失败（常见于里站里本）且用户已配置 exhentai 域名，自动切到 exhentai 重试
    if (res.error && targetUrl.contains('e-hentai.org')) {
      final exUrl = targetUrl.replaceFirst('e-hentai.org', 'exhentai.org');
      final exRes = await EhNetwork()
          .getGalleryInfo(exUrl, false)
          .timeout(const Duration(seconds: 15));
      if (!exRes.error) {
        res = exRes;
        targetUrl = exUrl;
      }
    }
    if (res.error) return null;
    final g = res.data;

    final artists = <String>[
      ...(g.tags['artist'] ?? const []),
      ...(g.tags['group'] ?? const []),
    ].where((e) => e.trim().isNotEmpty).toList();
    final author = artists.isNotEmpty
        ? artists.take(4).join(', ')
        : g.uploader.trim();

    final flatTags = <String>[];
    for (final entry in g.tags.entries) {
      final ns = entry.key.trim();
      for (final tag in entry.value) {
        final t = tag.trim();
        if (t.isEmpty) continue;
        flatTags.add(ns.isEmpty ? t : '$ns:$t');
      }
    }

    final preferredTitle = (g.subTitle != null && g.subTitle!.trim().isNotEmpty)
        ? g.subTitle!.trim()
        : g.title.trim();

    return LocalComicMetadata(
      title: stripLeadingNumericId(
        preferredTitle.isNotEmpty ? preferredTitle : g.title.trim(),
      ),
      author: author,
      summary: [
        if (g.type.trim().isNotEmpty) '分类：${g.type.trim()}',
        if (g.time.trim().isNotEmpty) '时间：${g.time.trim()}',
        if (g.title.trim().isNotEmpty && g.title.trim() != preferredTitle)
          g.title.trim(),
      ].join(' · '),
      tags: flatTags,
      sourceKey: 'ehentai',
      comicId: targetUrl,
      sourceUrl: g.link.isNotEmpty ? g.link : targetUrl,
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  static Future<LocalComicMetadata?> _fetchJmMetadata(
    String comicId, {
    required String fallbackUrl,
  }) async {
    final res = await JmNetwork()
        .getComicInfo(comicId)
        .timeout(const Duration(seconds: 15));
    if (res.error) return null;
    final info = res.data;
    return LocalComicMetadata(
      title: stripLeadingNumericId(info.name.trim()),
      author: info.author.where((e) => e.trim().isNotEmpty).join(', '),
      summary: info.description.trim(),
      tags: info.tags.where((e) => e.trim().isNotEmpty).toList(),
      sourceKey: 'jm',
      comicId: info.id.isNotEmpty ? info.id : comicId,
      sourceUrl: fallbackUrl.isNotEmpty
          ? fallbackUrl
          : 'https://18comic.vip/album/$comicId',
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  static Future<LocalComicMetadata?> _fetchNhentaiMetadata(
    String comicId, {
    required String fallbackUrl,
  }) async {
    final res = await NhentaiNetwork()
        .getComicInfo(comicId)
        .timeout(const Duration(seconds: 15));
    if (res.error) return null;
    final c = res.data;
    final artists = <String>[
      ...(c.tags['artist'] ?? const []),
      ...(c.tags['Artists'] ?? const []),
      ...(c.tags['group'] ?? const []),
      ...(c.tags['Groups'] ?? const []),
    ].where((e) => e.trim().isNotEmpty).toList();

    final flatTags = <String>[];
    for (final entry in c.tags.entries) {
      final ns = entry.key.trim().toLowerCase();
      for (final tag in entry.value) {
        final t = tag.trim();
        if (t.isEmpty) continue;
        flatTags.add(ns.isEmpty ? t : '$ns:$t');
      }
    }
    return LocalComicMetadata(
      title: stripLeadingNumericId(c.title.trim()),
      author: artists.take(4).join(', '),
      summary: c.subTitle.trim(),
      tags: flatTags,
      sourceKey: 'nhentai',
      comicId: c.id.isNotEmpty ? c.id : comicId,
      sourceUrl:
          fallbackUrl.isNotEmpty ? fallbackUrl : 'https://nhentai.net/g/$comicId/',
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  static Future<LocalComicMetadata?> _fetchHtmangaMetadata(
    String comicId, {
    required String fallbackUrl,
  }) async {
    final res = await HtmangaNetwork()
        .getComicInfo(comicId)
        .timeout(const Duration(seconds: 15));
    if (res.error) return null;
    final info = res.data;
    return LocalComicMetadata(
      title: stripLeadingNumericId(info.name.trim()),
      author: info.uploader.trim(),
      summary: info.description.trim(),
      tags: [
        if (info.category.trim().isNotEmpty) info.category.trim(),
        ...info.tags.keys.where((e) => e.trim().isNotEmpty),
      ],
      sourceKey: 'htmanga',
      comicId: info.id.isNotEmpty ? info.id : comicId,
      sourceUrl: fallbackUrl.isNotEmpty
          ? fallbackUrl
          : 'https://www.wnacg.com/photos-index-aid-$comicId.html',
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  static Future<LocalComicMetadata?> _fetchHitomiMetadata(
    String comicId, {
    required String fallbackUrl,
  }) async {
    final res = await HiNetwork()
        .getComicInfo(comicId)
        .timeout(const Duration(seconds: 15));
    if (res.error) return null;
    final info = res.data;
    final artists = <String>[
      ...(info.artists ?? const []),
      ...info.group,
    ].where((e) => e.trim().isNotEmpty).toList();
    return LocalComicMetadata(
      title: stripLeadingNumericId(info.name.trim()),
      author: artists.take(4).join(', '),
      summary: [
        if (info.type.trim().isNotEmpty) info.type.trim(),
        if (info.lang.trim().isNotEmpty) info.lang.trim(),
      ].join(' · '),
      tags: info.tags.map((e) => e.name.trim()).where((e) => e.isNotEmpty).toList(),
      sourceKey: 'hitomi',
      comicId: info.id.isNotEmpty ? info.id : comicId,
      sourceUrl: fallbackUrl,
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  static Future<LocalComicMetadata?> _fetchPicacgMetadata(
    String comicId, {
    required String fallbackUrl,
  }) async {
    final res = await PicacgNetwork()
        .getComicInfo(comicId)
        .timeout(const Duration(seconds: 15));
    if (res.error) return null;
    final info = res.data;
    return LocalComicMetadata(
      title: stripLeadingNumericId(info.title.trim()),
      author: info.author.trim(),
      summary: info.description.trim(),
      tags: [
        ...info.categories.where((e) => e.trim().isNotEmpty),
        ...info.tags.where((e) => e.trim().isNotEmpty),
      ],
      sourceKey: 'picacg',
      comicId: info.id.isNotEmpty ? info.id : comicId,
      sourceUrl: fallbackUrl,
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 合并本地已有元数据与新的匹配结果，默认保留用户原有的标题、作者、简介和标签。
  ///
  /// - [preferExistingDetails] 为 `true` 时用于自动补全：已有非空字段优先，仅补缺；
  /// - 为 `false` 时用于用户手动点选候选：新来源的作者/简介/标签可更新，
  ///   但用户本地原件派生的标题（`sourceKey` 为空）仍优先保留，避免覆盖原有信息。
  static LocalComicMetadata mergeMetadata({
    LocalComicMetadata? existing,
    required LocalComicMetadata incoming,
    bool preferExistingDetails = true,
  }) {
    if (existing == null) return incoming;
    final sourceConflict = _hasSourceIdentityConflict(
      existing: existing,
      sourceKey: incoming.sourceKey,
      comicId: incoming.comicId,
    );
    // 自动补全遇到来源/编号冲突时整体保留原元数据，避免把另一部作品的
    // 作者、简介或标签混入已有来源身份。
    if (preferExistingDetails && sourceConflict) {
      return existing;
    }
    final existingTitle = existing.title.trim();
    final incomingTitle = incoming.title.trim();
    String title;
    if (existingTitle.isNotEmpty && existing.sourceKey.isEmpty) {
      title = existing.title;
    } else if (preferExistingDetails && existingTitle.isNotEmpty) {
      title = existing.title;
    } else if (incomingTitle.isNotEmpty) {
      title = incoming.title;
    } else {
      title = existing.title;
    }

    String pick(String oldValue, String newValue) {
      if (preferExistingDetails) {
        return oldValue.trim().isNotEmpty ? oldValue : newValue;
      }
      return newValue.trim().isNotEmpty ? newValue : oldValue;
    }

    final author = pick(existing.author, incoming.author);
    final summary = pick(existing.summary, incoming.summary);
    String pickIdentity(String oldValue, String newValue) {
      if (preferExistingDetails) {
        return oldValue.trim().isNotEmpty ? oldValue : newValue;
      }
      return newValue.trim().isNotEmpty ? newValue : oldValue;
    }
    final mergedTags = <String>[];
    void addTag(String value) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty && !mergedTags.contains(trimmed)) {
        mergedTags.add(trimmed);
      }
    }

    if (preferExistingDetails) {
      for (final tag in existing.tags) {
        addTag(tag);
      }
      for (final tag in incoming.tags) {
        addTag(tag);
      }
    } else {
      for (final tag in incoming.tags) {
        addTag(tag);
      }
      for (final tag in existing.tags) {
        addTag(tag);
      }
    }

    return LocalComicMetadata(
      title: title,
      author: author,
      summary: summary,
      tags: mergedTags,
      sourceKey: pickIdentity(existing.sourceKey, incoming.sourceKey),
      comicId: pickIdentity(existing.comicId, incoming.comicId),
      sourceUrl: pickIdentity(existing.sourceUrl, incoming.sourceUrl),
      matchedAt: incoming.matchedAt > 0 ? incoming.matchedAt : existing.matchedAt,
    );
  }

  /// 判断已有元数据与即将使用的来源身份是否冲突。
  ///
  /// 自动补全只允许补缺，不得把用户已有来源/编号静默替换成另一个作品；
  /// 用户手动点选候选时才允许显式切换来源身份。
  static bool _hasSourceIdentityConflict({
    required LocalComicMetadata? existing,
    required String sourceKey,
    String comicId = '',
  }) {
    if (existing == null) return false;
    final oldSource = existing.sourceKey.trim();
    final newSource = sourceKey.trim();
    if (oldSource.isNotEmpty &&
        newSource.isNotEmpty &&
        oldSource != newSource) {
      return true;
    }
    final oldId = existing.comicId.trim();
    final newId = comicId.trim();
    if (oldId.isNotEmpty && newId.isNotEmpty && oldId != newId) {
      return true;
    }
    return false;
  }

  /// 尝试根据本地提示（ComicInfo / .ehviewer / 文件名编号）自动精准识别漫画源并拉取完整元数据。
  static Future<LocalComicMetadata?> tryAutoEnrich({
    required String comicPath,
    required String rawTitle,
    ComicInfoMetadata? comicInfo,
    ({String gid, String token})? ehViewerHint,
  }) async {
    await LocalComicMetadataStore.instance.ensureLoaded();
    final existing = LocalComicMetadataStore.instance.getSync(comicPath);
    final cleanTitle = stripLeadingNumericId(rawTitle);
    final cleanComicInfoTitle = comicInfo != null && comicInfo.title.isNotEmpty
        ? stripLeadingNumericId(comicInfo.title)
        : '';
    // 先保留本地解析到的 ComicInfo 元数据作为保底
    final localFallback = comicInfo != null
        ? LocalComicMetadata(
            title: cleanComicInfoTitle.isNotEmpty
                ? cleanComicInfoTitle
                : cleanTitle,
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
      // 已有来源/编号与本次精准识别冲突时，自动补全直接保留原元数据，
      // 绝不静默换源或覆盖用户已确认的来源身份。
      if (_hasSourceIdentityConflict(
        existing: existing,
        sourceKey: detected.sourceKey,
        comicId: detected.comicId,
      )) {
        return existing;
      }
      final fetched = await fetchMetadataFromSource(
        sourceKey: detected.sourceKey,
        comicId: detected.comicId,
        fallbackUrl: detected.sourceUrl,
      );
      if (fetched != null && fetched.hasRichDetails) {
        final merged = mergeMetadata(
          existing: existing,
          incoming: fetched,
          preferExistingDetails: true,
        );
        await LocalComicMetadataStore.instance.save(comicPath, merged);
        return merged;
      }
      // 联网未取到详情时，若有本地 ComicInfo 有效内容则保存并返回；否则仅返回带来源标记的保底对象（hasRichDetails == false）
      final partial = LocalComicMetadata(
        title: localFallback?.title.isNotEmpty == true
            ? localFallback!.title
            : cleanTitle,
        author: localFallback?.author ?? '',
        summary: localFallback?.summary ?? '',
        tags: localFallback?.tags ?? const [],
        sourceKey: detected.sourceKey,
        comicId: detected.comicId,
        sourceUrl: detected.sourceUrl,
        matchedAt: DateTime.now().millisecondsSinceEpoch,
      );
      if (partial.hasRichDetails) {
        final merged = mergeMetadata(
          existing: existing,
          incoming: partial,
          preferExistingDetails: true,
        );
        await LocalComicMetadataStore.instance.save(comicPath, merged);
        return merged;
      }
      if (existing != null && existing.hasRichDetails) return existing;
      return partial;
    }

    if (localFallback != null && localFallback.hasRichDetails) {
      final merged = mergeMetadata(
        existing: existing,
        incoming: localFallback,
        preferExistingDetails: true,
      );
      await LocalComicMetadataStore.instance.save(comicPath, merged);
      return merged;
    }
    if (existing != null && existing.hasRichDetails) return existing;
    return null;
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
          ).timeout(const Duration(seconds: 12));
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
    bool preferExistingDetails = false,
  }) async {
    await LocalComicMetadataStore.instance.ensureLoaded();
    final existing = LocalComicMetadataStore.instance.getSync(comicPath);
    final fetched = await fetchMetadataFromSource(
      sourceKey: candidate.sourceKey,
      comicId: candidate.comic.id,
    );
    if (fetched != null && fetched.hasRichDetails) {
      final merged = mergeMetadata(
        existing: existing,
        incoming: fetched,
        preferExistingDetails: preferExistingDetails,
      );
      await LocalComicMetadataStore.instance.save(comicPath, merged);
      return merged;
    }

    final basic = LocalComicMetadata(
      title: stripLeadingNumericId(candidate.comic.title),
      author: candidate.comic.subTitle,
      summary: candidate.comic.description,
      tags: candidate.comic.tags,
      sourceKey: candidate.sourceKey,
      comicId: candidate.comic.id,
      matchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final merged = mergeMetadata(
      existing: existing,
      incoming: basic,
      preferExistingDetails: preferExistingDetails,
    );
    await LocalComicMetadataStore.instance.save(comicPath, merged);
    return merged;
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
      title: stripLeadingNumericId(info.title),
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

/// 本地压缩包缓存（`local_archive_pages` / `local_archive_covers`）容量与残留清理管理器。
///
/// - `local_archive_pages`：默认容量上限 512 MB、最大文件数 2000，按 `mtime` 作为 LRU 时间戳，
///   写入/命中时刷新 `mtime`，超限时按 `mtime` 升序淘汰最旧文件；
/// - `local_archive_covers`：默认 30 天过期 + 128 MB 容量上限；
/// - 两个目录都会清理残留的 `*.part` 临时文件；
/// - 通过 [cleanupThrottled] 做节流，避免高频触发全目录扫描。
class ArchiveCacheManager {
  ArchiveCacheManager({
    String? pagesDir,
    String? coversDir,
    this.maxPagesBytes = 512 * 1024 * 1024,
    this.maxPagesFiles = 2000,
    this.maxCoversBytes = 128 * 1024 * 1024,
    this.coversMaxAge = const Duration(days: 30),
    this.throttleInterval = const Duration(minutes: 10),
  })  : pagesDir = pagesDir ??
            '${App.cachePath}${Platform.pathSeparator}local_archive_pages',
        coversDir = coversDir ??
            '${App.cachePath}${Platform.pathSeparator}local_archive_covers';

  static final ArchiveCacheManager instance = ArchiveCacheManager();

  final String pagesDir;
  final String coversDir;
  final int maxPagesBytes;
  final int maxPagesFiles;
  final int maxCoversBytes;
  final Duration coversMaxAge;
  final Duration throttleInterval;

  DateTime? _lastCleanupAt;

  /// 刷新缓存文件 `mtime`，作为 LRU 时间戳（写入/命中时调用）。
  void touch(String filePath) {
    try {
      final file = File(filePath);
      if (file.existsSync()) {
        file.setLastModifiedSync(DateTime.now());
      }
    } catch (_) {
      // 文件可能已被清理或正在使用，忽略刷新失败。
    }
  }

  /// 节流清理入口：距上次清理不足 [throttleInterval] 时直接跳过。
  Future<void> cleanupThrottled() async {
    final now = DateTime.now();
    final last = _lastCleanupAt;
    if (last != null && now.difference(last) < throttleInterval) {
      return;
    }
    _lastCleanupAt = now;
    await cleanup();
  }

  /// 完整清理：删除 `*.part` 残留、过期封面并按容量/数量上限淘汰最旧文件。
  /// [partGracePeriod] 非零时跳过宽限期内刚修改的 `.part` 文件；正在提取的活跃 `.part` 始终跳过。
  Future<void> cleanup({Duration partGracePeriod = Duration.zero}) async {
    await _cleanupPartFiles(pagesDir, gracePeriod: partGracePeriod);
    await _cleanupPartFiles(coversDir, gracePeriod: partGracePeriod);
    await _enforceCoversLimit();
    await _enforcePagesLimit();
  }

  Future<void> _cleanupPartFiles(
    String dirPath, {
    Duration gracePeriod = Duration.zero,
  }) async {
    final dir = Directory(dirPath);
    final cutoff =
        gracePeriod > Duration.zero ? DateTime.now().subtract(gracePeriod) : null;
    try {
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!entity.path.toLowerCase().endsWith('.part')) continue;
        final normalized = p.normalize(entity.path).toLowerCase();
        if (_activeArchivePartPaths.contains(normalized)) continue;
        try {
          if (cutoff != null) {
            final stat = await entity.stat();
            if (!stat.modified.isBefore(cutoff)) continue;
          }
          await entity.delete();
        } on FileSystemException {
          // 文件可能正被写入或已删除。
        }
      }
    } on FileSystemException {
      // 目录不可访问时跳过。
    }
  }

  Future<void> _enforceCoversLimit() async {
    final entries = await _collectFiles(coversDir);
    if (entries.isEmpty) return;
    final cutoff = DateTime.now().subtract(coversMaxAge);

    var totalBytes = 0;
    final survivors = <_CacheFileEntry>[];
    for (final entry in entries) {
      if (entry.modified.isBefore(cutoff)) {
        await _tryDelete(entry.file);
        continue;
      }
      totalBytes += entry.size;
      survivors.add(entry);
    }

    if (totalBytes <= maxCoversBytes) return;
    survivors.sort((a, b) => a.modified.compareTo(b.modified));
    var remaining = totalBytes;
    for (final entry in survivors) {
      if (remaining <= maxCoversBytes) break;
      await _tryDelete(entry.file);
      remaining -= entry.size;
    }
  }

  Future<void> _enforcePagesLimit() async {
    final entries = await _collectFiles(pagesDir);
    if (entries.isEmpty) return;
    entries.sort((a, b) => a.modified.compareTo(b.modified));

    var totalBytes = entries.fold<int>(0, (acc, e) => acc + e.size);
    var totalFiles = entries.length;
    if (totalBytes <= maxPagesBytes && totalFiles <= maxPagesFiles) return;

    for (final entry in entries) {
      if (totalBytes <= maxPagesBytes && totalFiles <= maxPagesFiles) break;
      await _tryDelete(entry.file);
      totalBytes -= entry.size;
      totalFiles -= 1;
    }
  }

  Future<List<_CacheFileEntry>> _collectFiles(String dirPath) async {
    final dir = Directory(dirPath);
    final result = <_CacheFileEntry>[];
    try {
      if (!await dir.exists()) return result;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          final stat = await entity.stat();
          result.add(
            _CacheFileEntry(
              file: entity,
              size: stat.size,
              modified: stat.modified,
            ),
          );
        } on FileSystemException {
          // 单个文件 stat 失败时跳过。
        }
      }
    } on FileSystemException {
      // 目录不可访问时返回已收集的结果。
    }
    return result;
  }

  Future<void> _tryDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // 文件可能正在使用或已被系统清除。
    }
  }
}

class _CacheFileEntry {
  const _CacheFileEntry({
    required this.file,
    required this.size,
    required this.modified,
  });

  final File file;
  final int size;
  final DateTime modified;
}

/// 规范化路径（尽量解析符号链接，失败时退化为绝对规范化路径）。
String _resolveRealPathForSafety(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return '';
  try {
    final file = File(trimmed);
    if (file.existsSync()) {
      return p.normalize(file.resolveSymbolicLinksSync());
    }
  } catch (_) {
    // 符号链接解析失败时继续走目录/规范化路径兜底。
  }
  try {
    final dir = Directory(trimmed);
    if (dir.existsSync()) {
      return p.normalize(dir.resolveSymbolicLinksSync());
    }
  } catch (_) {
    // 继续走纯路径规范化兜底。
  }
  try {
    return p.normalize(p.absolute(trimmed));
  } catch (_) {
    return p.normalize(trimmed);
  }
}

/// 防绕过的托管路径安全判定：仅当 [targetPath] 严格位于 [managedRootPath] 内部时返回 `true`。
///
/// 会同时检查规范化路径与符号链接解析后的真实路径，杜绝 `..` 穿越与符号链接逃逸；
/// 永远不会把 [managedRootPath] 本身或任何外部路径判为托管路径。
bool isManagedLocalCopyPath(String targetPath, String managedRootPath) {
  final rootRaw = managedRootPath.trim();
  final targetRaw = targetPath.trim();
  if (rootRaw.isEmpty || targetRaw.isEmpty) return false;

  final sep = Platform.pathSeparator;
  final caseInsensitive = Platform.isWindows || Platform.isMacOS;

  String fold(String value) => caseInsensitive ? value.toLowerCase() : value;

  bool strictlyInside(String root, String target) {
    final foldedRoot = fold(root);
    final foldedTarget = fold(target);
    if (foldedTarget == foldedRoot) return false;
    final prefix =
        foldedRoot.endsWith(sep) ? foldedRoot : '$foldedRoot$sep';
    if (!foldedTarget.startsWith(prefix)) return false;
    // 目标不能等于前缀本身（即不能是 root 目录自身）。
    final remainder = foldedTarget.substring(prefix.length);
    return remainder.isNotEmpty && remainder != sep;
  }

  final normalizedRoot = p.normalize(p.absolute(rootRaw));
  final normalizedTarget = p.normalize(p.absolute(targetRaw));
  if (!strictlyInside(normalizedRoot, normalizedTarget)) return false;

  final realRoot = _resolveRealPathForSafety(rootRaw);
  final realTarget = _resolveRealPathForSafety(targetRaw);
  if (realRoot.isEmpty || realTarget.isEmpty) return false;
  return strictlyInside(realRoot, realTarget);
}

/// 仅清理 [LocalComicMetadataStore] 中的记录，100% 不触碰磁盘上的漫画原件。
Future<void> removeLocalRecordOnly(String comicPath) async {
  try {
    await LocalComicMetadataStore.instance.remove(comicPath);
    await LocalComicMetadataStore.instance.removeUnderDirectory(comicPath);
  } catch (e, s) {
    LogManager.addLog(
      LogLevel.warning,
      'LocalArchive',
      'Failed to remove local metadata record for $comicPath: $e\n$s',
    );
  }
}

/// 安全删除托管本地副本：先经 [isManagedLocalCopyPath] 校验，未通过直接抛出 [StateError]；
/// 通过后才删除磁盘上的托管副本并清理对应元数据记录。
Future<bool> deleteManagedLocalCopy({
  required String targetPath,
  required String managedRootPath,
}) async {
  if (!isManagedLocalCopyPath(targetPath, managedRootPath)) {
    LogManager.addLog(
      LogLevel.error,
      'LocalArchive',
      'Refused to delete non-managed path: $targetPath (root: $managedRootPath)',
    );
    throw StateError(
      'Refused to delete non-managed local copy path: $targetPath',
    );
  }

  final trimmed = targetPath.trim();
  final file = File(trimmed);
  final dir = Directory(trimmed);
  var deleted = false;
  try {
    if (file.existsSync()) {
      await file.delete();
      deleted = true;
    } else if (dir.existsSync()) {
      await dir.delete(recursive: true);
      deleted = true;
    }
  } on FileSystemException catch (e) {
    LogManager.addLog(
      LogLevel.warning,
      'LocalArchive',
      'Failed to delete managed local copy $trimmed: $e',
    );
  }

  await removeLocalRecordOnly(trimmed);
  return deleted;
}
