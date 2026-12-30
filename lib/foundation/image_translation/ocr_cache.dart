import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pica_comic/foundation/cache_manager.dart';

import 'translation_types.dart';
import 'translation_worker.dart';

/// Temporary local recognition results, independent of the durable translated
/// text store and its sync/export path. Keep a single entry per page and scope.
class OcrCache {
  static const _prefix = 'ocr@';
  static const _maxBytes = 2 * 1024 * 1024;
  static int _generation = 0;
  static final _writes = <Future<void>>{};

  static Future<void> clear([String scope = '']) async {
    _generation++;
    // Let already-started writes commit before removing their rows.
    await Future.wait(_writes.toList());
    await CacheManager().deleteByPrefix('$_prefix$scope');
  }

  static Future<List<OcrBlock>> resolve({
    required String pageKey,
    required Uint8List image,
    required String sourceLang,
    required WorkerModelPaths paths,
    required Future<List<OcrBlock>> Function() recognize,
  }) async {
    final generation = _generation;
    final key = '$_prefix$pageKey';
    final String fingerprint;
    try {
      fingerprint = await _fingerprint(image, sourceLang, paths);
    } catch (_) {
      // A missing or unreadable model must not be masked by an old entry.
      return recognize();
    }
    try {
      final path = await CacheManager().findCache(key);
      if (path != null) {
        final file = File(path);
        if (await file.length() <= _maxBytes) {
          final data = jsonDecode(await file.readAsString());
          if (data['id'] == fingerprint && generation == _generation) {
            return (data['blocks'] as List).map((row) => _decode(row)).toList();
          }
        }
      }
    } catch (_) {
      // Corrupt or evicted cache: retry real OCR. Never log page text.
    }
    // Let worker errors propagate. A failed recognition is never a cache hit.
    final blocks = await recognize();
    if (blocks.isEmpty || generation != _generation) return blocks;
    try {
      final bytes = utf8.encode(
        jsonEncode({'id': fingerprint, 'blocks': blocks.map(_encode).toList()}),
      );
      if (bytes.length <= _maxBytes) {
        final write = CacheManager()
            .writeCache(key, bytes)
            .catchError((Object _) {});
        _writes.add(write);
        try {
          await write;
        } finally {
          _writes.remove(write);
        }
      }
    } catch (_) {
      // Low storage must not prevent the current translation.
    }
    return blocks;
  }

  // Hash the source off the UI isolate, without capturing any worker/session.
  // Bump the version when preprocessing or recognition semantics change.
  static Future<String> _fingerprint(
    Uint8List image,
    String sourceLang,
    WorkerModelPaths paths,
  ) => Isolate.run(() {
    final files = [
      paths.detector,
      ?paths.jaEncoder,
      ?paths.jaDecoder,
      ?paths.jaVocab,
      ...paths.recModels.values,
      ...paths.recDicts.values,
    ];
    final stamps = files.map((path) {
      final stat = File(path).statSync();
      if (stat.type != FileSystemEntityType.file) {
        throw StateError('Missing model');
      }
      return [path, stat.size, stat.modified.microsecondsSinceEpoch];
    }).toList();
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              1,
              sourceLang,
              paths.engines,
              paths.recModels,
              paths.recDicts,
              paths.recHeights,
              paths.recLanguages,
              stamps,
              sha256.convert(image).toString(),
            ]),
          ),
        )
        .toString();
  });

  // Share the renderer's validated geometry schema, including per-line masks.
  static Map<String, dynamic> _encode(OcrBlock b) => {
    ...TranslatedRegion(
      rect: b.rect,
      eraseRect: b.eraseRect,
      eraseRects: b.eraseRects,
      text: b.text,
      backgroundColor: b.backgroundColor,
      textColor: b.textColor,
      lineHeight: b.lineHeight,
    ).toJson(),
    'lang': b.language,
  };

  static OcrBlock _decode(Map<String, dynamic> json) {
    final r = TranslatedRegion.fromJson(json);
    return OcrBlock(
      rect: r.rect,
      eraseRect: r.eraseRect,
      eraseRects: r.eraseRects,
      text: r.text,
      language: json['lang'] as String,
      backgroundColor: r.backgroundColor,
      textColor: r.textColor,
      lineHeight: r.lineHeight,
    );
  }
}
