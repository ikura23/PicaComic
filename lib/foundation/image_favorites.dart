part of "history.dart";

// 直接用history.db了, 没必要再加一个favorites.db

class ImageFavorite {
  /// unique id for the comic
  final String id;

  final String imagePath;

  final String title;

  final int ep;

  final int page;

  final Map<String, dynamic> otherInfo;

  const ImageFavorite(
      this.id, this.imagePath, this.title, this.ep, this.page, this.otherInfo);
}

class ImageFavoriteManager {
  static List<ImageFavorite> _cache = [];

  static String get _dbPath => HistoryManager()._dbPath;

  static bool get _available => HistoryManager()._ensureDbAvailable();

  /// 检查表image_favorites是否存在, 不存在则创建
  static Future<void> init() async {
    if (!_available) {
      _cache = [];
      return;
    }
    await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      ensureImageFavoriteTable(db);
    });
    _cache = await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      final items = <ImageFavorite>[];
      for (final row in db.select("select * from image_favorites;")) {
        final item = _tryImageFavoriteFromRow(row);
        if (item != null) {
          items.add(item);
        }
      }
      return items;
    });
  }

  static Future<void> add(ImageFavorite favorite) async {
    if (!_available) {
      return;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      ensureImageFavoriteTable(db);
      db.execute("BEGIN TRANSACTION;");
      try {
        final addedAt = prepareImageFavoriteReaddTimestamp(
            db, favorite.id, favorite.ep, favorite.page, nowMs);
        db.execute("""
          insert or replace into image_favorites
            (id, title, cover, ep, page, other, added_at)
          values(?, ?, ?, ?, ?, ?, ?);
        """, [
          favorite.id,
          favorite.title,
          favorite.imagePath,
          favorite.ep,
          favorite.page,
          jsonEncode(favorite.otherInfo),
          addedAt,
        ]);
        db.execute("COMMIT;");
      } catch (_) {
        db.execute("ROLLBACK;");
        rethrow;
      }
    });
    _cache.removeWhere((item) =>
        item.id == favorite.id &&
        item.ep == favorite.ep &&
        item.page == favorite.page);
    _cache.add(favorite);
    Webdav.scheduleAutoUpload();
    Future.microtask(
        () => StateController.findOrNull(tag: "me_page")?.update());
  }

  static List<ImageFavorite> getAll() => List.of(_cache);

  /// 根据关键词搜索图片收藏
  static List<ImageFavorite> search(String keyword) {
    if (keyword.isEmpty) return getAll();
    final lowerKeyword = keyword.toLowerCase();
    return _cache
        .where((favorite) =>
            favorite.title.toLowerCase().contains(lowerKeyword) ||
            favorite.id.toLowerCase().contains(lowerKeyword))
        .toList();
  }

  /// 按漫画ID分组获取图片收藏
  static Map<String, List<ImageFavorite>> getGroupedByComic() {
    final grouped = <String, List<ImageFavorite>>{};
    for (final favorite in _cache) {
      grouped.putIfAbsent(favorite.id, () => []).add(favorite);
    }
    return grouped;
  }

  /// 批量删除图片收藏
  static Future<void> deleteMultiple(Iterable<ImageFavorite> favorites) async {
    if (!_available) {
      return;
    }
    final items = favorites.toList();
    if (items.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      ensureImageFavoriteTable(db);
      db.execute("BEGIN TRANSACTION;");
      try {
        for (final favorite in items) {
          final deletedAt = nextImageFavoriteDeleteTimestamp(
            db,
            favorite.id,
            favorite.ep,
            favorite.page,
            nowMs,
          );
          db.execute("""
            delete from image_favorites
            where id = ? and ep = ? and page = ?;
          """, [favorite.id, favorite.ep, favorite.page]);
          db.execute("""
            insert or replace into image_favorite_tombstones (id, ep, page, deleted_at)
            values (?, ?, ?, ?);
          """, [favorite.id, favorite.ep, favorite.page, deletedAt]);
        }
        db.execute("COMMIT;");
      } catch (_) {
        db.execute("ROLLBACK;");
        rethrow;
      }
    });
    final removed = items
        .map((favorite) => (favorite.id, favorite.ep, favorite.page))
        .toSet();
    _cache.removeWhere((favorite) =>
        removed.contains((favorite.id, favorite.ep, favorite.page)));
    // 走统一防抖与 429 退避，避免绕过限流直调上传接口
    Webdav.scheduleAutoUpload();
    Future.microtask(
        () => StateController.findOrNull(tag: "me_page")?.update());
  }

  static Future<void> delete(ImageFavorite favorite) {
    return deleteMultiple([favorite]);
  }

  static bool exist(String id, int ep, int page) {
    return _cache.any((favorite) =>
        favorite.id == id && favorite.ep == ep && favorite.page == page);
  }

  static int get length => _cache.length;
}

Map<String, dynamic> _parseImageFavoriteOther(Object? raw) {
  if (raw is Map) {
    return Map<String, dynamic>.from(raw);
  }
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
  }
  return <String, dynamic>{};
}

ImageFavorite? _tryImageFavoriteFromRow(Row row) {
  try {
    final id = row["id"];
    final cover = row["cover"];
    final title = row["title"];
    final ep = row["ep"];
    final page = row["page"];
    if (id is! String ||
        cover is! String ||
        title is! String ||
        ep is! int ||
        page is! int) {
      return null;
    }
    return ImageFavorite(
      id,
      cover,
      title,
      ep,
      page,
      _parseImageFavoriteOther(row["other"]),
    );
  } catch (_) {
    return null;
  }
}
