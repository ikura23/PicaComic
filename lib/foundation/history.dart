import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/platform_utils.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/network/jm_network/jm_image.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/pages/local_add_comic.dart' show isLocalHistoryEntry;
import 'package:pica_comic/utils/android_widget.dart';
import 'package:pica_comic/utils/ohos_widget.dart';
import 'package:sqlite3/sqlite3.dart';

part "image_favorites.dart";

abstract mixin class HistoryMixin {
  String get title;

  String? get subTitle;

  String get cover;

  String get target;

  Object? get maxPage => null;

  /// 可选标签列表（用于新写入的历史记录支持按标签模糊搜索）。
  List<String> get historyTags => const [];

  HistoryType get historyType;
}

final class HistoryType {
  static HistoryType get picacg => const HistoryType(0);

  static HistoryType get ehentai => const HistoryType(1);

  static HistoryType get jmComic => const HistoryType(2);

  static HistoryType get hitomi => const HistoryType(3);

  static HistoryType get htmanga => const HistoryType(4);

  static HistoryType get nhentai => const HistoryType(5);

  final int value;

  String get name {
    if (value >= 0 && value <= 5) {
      return ["picacg", "ehentai", "jm", "hitomi", "htmanga", "nhentai"][value];
    } else {
      return ComicSource.fromIntKey(value)?.name ?? "Unknown";
    }
  }

  const HistoryType(this.value);

  @override
  bool operator ==(Object other) =>
      other is HistoryType && other.value == value;

  @override
  int get hashCode => value.hashCode;

  ComicSource? get comicSource {
    if (value >= 0 && value <= 5) {
      return ComicSource.find(name);
    } else {
      return ComicSource.fromIntKey(value);
    }
  }
}

base class History extends LinkedListEntry<History> {
  HistoryType type;

  DateTime time;

  String title;

  String subtitle;

  String cover;

  /// 标记为0表示没有阅读位置记录
  int ep;

  int page;

  /// 条漫连续模式下的页内精确滚动位置（首可见项 itemLeadingEdge 的对齐比例），
  /// 0.0 表示未记录（回到该页顶部）。仅对连续滚动模式有意义。
  double scrollOffset;

  String target;

  Set<int> readEpisode;

  int? maxPage;

  List<String> tags;

  History(this.type, this.time, this.title, this.subtitle, this.cover, this.ep,
      this.page, this.target,
      [Set<int>? readEpisode, this.maxPage, List<String>? tags,
      this.scrollOffset = 0.0])
      : readEpisode =
            readEpisode == null ? <int>{} : Set<int>.from(readEpisode),
        tags = tags == null ? <String>[] : List<String>.from(tags);

  History.fromModel(
      {required HistoryMixin model,
      required this.ep,
      required this.page,
      Set<int>? readEpisode,
      DateTime? time,
      this.scrollOffset = 0.0})
      : type = model.historyType,
        title = model.title,
        subtitle = model.subTitle ?? '',
        cover = model.cover,
        target = model.target,
        time = time ?? DateTime.now(),
        readEpisode =
            readEpisode == null ? <int>{} : Set<int>.from(readEpisode),
        tags = List<String>.from(model.historyTags);

  Map<String, dynamic> toMap() => {
        "type": type.value,
        "time": time.millisecondsSinceEpoch,
        "title": title,
        "subtitle": subtitle,
        "cover": cover,
        "ep": ep,
        "page": page,
        "target": target,
        "readEpisode": readEpisode.toList(),
        "max_page": maxPage,
        "tags": tags,
        "scroll_offset": scrollOffset,
      };

  History.fromMap(Map<String, dynamic> map)
      : type = HistoryType(_parseStoredInt(map["type"])),
        time = _parseStoredTime(map["time"]),
        title = _parseStoredString(map["title"]),
        subtitle = _parseStoredString(map["subtitle"]),
        cover = _parseStoredString(map["cover"]),
        ep = _parseStoredInt(map["ep"]),
        page = _parseStoredPage(map["page"]),
        target = _parseStoredString(map["target"]),
        readEpisode = _parseStoredReadEpisode(map["readEpisode"]),
        maxPage = map["max_page"] == null
            ? null
            : _parseStoredInt(map["max_page"]),
        tags = _parseStoredTags(map["tags"]),
        scrollOffset = _parseStoredScrollOffset(map["scroll_offset"]);

  @override
  String toString() {
    return 'NewHistory{type: $type, time: $time, title: $title, subtitle: $subtitle, cover: $cover, ep: $ep, page: $page, target: $target}';
  }

  History.fromRow(Row row)
      : type = HistoryType(_parseStoredInt(row["type"])),
        time = _parseStoredTime(row["time"]),
        title = _parseStoredString(row["title"]),
        subtitle = _parseStoredString(row["subtitle"]),
        cover = _parseStoredString(row["cover"]),
        ep = _parseStoredInt(row["ep"]),
        page = _parseStoredPage(row["page"]),
        target = _parseStoredString(row["target"]),
        readEpisode = _parseStoredReadEpisode(row["readEpisode"]),
        maxPage = row["max_page"] == null
            ? null
            : _parseStoredInt(row["max_page"]),
        tags = _parseStoredTags(
          row.keys.contains("tags") ? row["tags"] : null,
        ),
        scrollOffset = _parseStoredScrollOffset(
          row.keys.contains("scroll_offset") ? row["scroll_offset"] : null,
        );

  static int _parseStoredInt(Object? raw) {
    if (raw is num && raw.isFinite) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 0;
    return 0;
  }

  /// 页码保留整数语义；旧备份中的小数字符串（如 "8.9"）安全截断为整数。
  static int _parseStoredPage(Object? raw) {
    if (raw is num) {
      return raw.isFinite ? raw.toInt() : 0;
    }
    if (raw is String) {
      final text = raw.trim();
      final asInt = int.tryParse(text);
      if (asInt != null) return asInt;
      final asDouble = double.tryParse(text);
      if (asDouble != null && asDouble.isFinite) return asDouble.toInt();
    }
    return 0;
  }

  static String _parseStoredString(Object? raw) {
    if (raw == null) return '';
    return raw.toString();
  }

  static DateTime _parseStoredTime(Object? raw) {
    int? ms;
    if (raw is num) {
      if (raw.isFinite) {
        try {
          ms = raw.toInt();
        } catch (_) {
          ms = null;
        }
      }
    } else if (raw is String) {
      ms = int.tryParse(raw.trim());
    }
    if (ms != null) {
      try {
        return DateTime.fromMillisecondsSinceEpoch(ms);
      } catch (_) {
        // SQLite 或旧备份中的损坏时间戳可能超出 DateTime 合法范围。
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// 兼容历史库里缺失或个别损坏的 readEpisode，跳过坏项而不是让整库加载失败。
  static Set<int> _parseStoredReadEpisode(Object? raw) {
    if (raw == null) return <int>{};
    final values = <int>{};
    if (raw is Iterable) {
      for (final item in raw) {
        if (item is num) {
          if (item.isFinite) values.add(item.toInt());
        } else {
          final parsed = int.tryParse(item.toString().trim());
          if (parsed != null) values.add(parsed);
        }
      }
      return values;
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return values;
    for (final part in text.split(',')) {
      final parsed = int.tryParse(part.trim());
      if (parsed != null) values.add(parsed);
    }
    return values;
  }

  /// 兼容解析页内滚动偏移：缺失/非法值一律回落为 0.0，并钳制到合法区间。
  static double _parseStoredScrollOffset(Object? raw) {
    double? value;
    if (raw is num) {
      value = raw.toDouble();
    } else if (raw is String) {
      value = double.tryParse(raw.trim());
    }
    if (value == null || !value.isFinite) {
      return 0.0;
    }
    return value.clamp(-10.0, 1.0).toDouble();
  }

  static List<String> _parseStoredTags(Object? raw) {
    if (raw == null) return <String>[];
    if (raw is List) {
      return raw
          .where((e) => e != null)
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return <String>[];
    if (text.startsWith('[')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is List) {
          return decoded
              .where((e) => e != null)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList();
        }
      } catch (_) {}
    }
    return text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  static Future<History> findOrCreate(
    HistoryMixin model, {
    int ep = 0,
    int page = 0,
  }) async {
    var history = await HistoryManager().find(model.target);
    if (history != null) {
      // 本地漫画存量洗白：老记录标题带前导数字时，用新传入的清洗标题同步更新内存与数据库。
      if (isLocalHistoryEntry(history)) {
        final nextTitle = stripLeadingNumericId(model.title);
        if (nextTitle.isNotEmpty && nextTitle != history.title) {
          history.title = nextTitle;
          await HistoryManager().updateHistoryTitle(history);
        }
      }
      return history;
    }
    history = History.fromModel(model: model, ep: ep, page: page);
    HistoryManager().addHistory(history);
    return history;
  }

  static Future<History> createIfNull(
      History? history, HistoryMixin model) async {
    if (history != null) {
      return history;
    }
    history = History.fromModel(model: model, ep: 0, page: 0);
    HistoryManager().addHistory(history);
    return history;
  }
}

class HistoryManager {
  static HistoryManager? cache;

  HistoryManager.create();

  factory HistoryManager() =>
      cache == null ? (cache = HistoryManager.create()) : cache!;

  late final String _dbPath = "${App.dataPath}/history.db";
  bool _dbAvailable = false;
  bool _dbWarningIssued = false;
  Timer? _ohosWidgetSyncDebounce;
  Timer? _readHistoryDebounce;
  final Map<String, History> _pendingReadHistory = {};
  bool _pendingReadHistoryUpdateMePage = false;
  Future<void>? _activeFlush;
  int _retryDelay = 1;
  int _lastReadMs = 0;
  final Map<String, String> _ohosWidgetCoverDataCache = {};
  Map<String, History> _historyCache = {};

  bool _ensureDbAvailable() {
    if (_dbAvailable) {
      return true;
    }
    if (!_dbWarningIssued) {
      _dbWarningIssued = true;
      LogManager.addLog(LogLevel.warning, "HistoryManager",
          "History database is unavailable on this platform. Functions that rely on it will be no-ops.");
    }
    return false;
  }

  int get length => _historyCache.length;

  Future<void> tryUpdateDb() async {
    final file = File("${App.dataPath}/history_temp.db");
    if (!await file.exists()) {
      LogManager.addLog(
          LogLevel.info, "HistoryManager.tryUpdateDb", "db file not exist");
      return;
    }
    try {
      var images = <ImageFavorite>[];
      if (_ensureDbAvailable()) {
        final merged = await DatabaseGateway.instance
            .isolateOp<({SyncMergeStats stats, List<ImageFavorite> images})>(
          _dbPath,
          (localDb) {
            final remoteDb = sqlite3.open(file.path, mode: OpenMode.readOnly);
            final extractedImages = <ImageFavorite>[];
            try {
              final tables = remoteDb
                  .select("SELECT name FROM sqlite_master WHERE type='table';")
                  .map((row) => row["name"] as String)
                  .toSet();
              if (tables.contains("image_favorites")) {
                for (final e
                    in remoteDb.select("select * from image_favorites;")) {
                  try {
                    final rawOther = e["other"];
                    final other = rawOther is String && rawOther.isNotEmpty
                        ? jsonDecode(rawOther)
                        : <String, dynamic>{};
                    extractedImages.add(ImageFavorite(
                      e["id"],
                      e["cover"],
                      e["title"],
                      e["ep"],
                      e["page"],
                      other is Map
                          ? Map<String, dynamic>.from(other)
                          : <String, dynamic>{},
                    ));
                  } catch (_) {
                    // 跳过单条损坏的旧版图片收藏，避免阻断整体历史迁移。
                  }
                }
              }
              final stats = mergeHistoryDatabase(localDb, remoteDb);
              return (stats: stats, images: extractedImages);
            } finally {
              remoteDb.dispose();
            }
          },
        );
        images = merged.images;
        await updateCache();
        _notifyMePageHistory();
        _scheduleOhosWidgetHistorySync();
        LogManager.addLog(
          LogLevel.info,
          "HistoryManager",
          "merged history incrementally: ${merged.stats}",
        );
      }

      var skips = 0;
      await ImageFavoriteManager.init();
      for (final image in images) {
        if (ImageFavoriteManager.exist(image.id, image.ep, image.page)) {
          skips++;
        } else {
          await ImageFavoriteManager.add(image);
        }
      }
      LogManager.addLog(LogLevel.info, "HistoryManager",
          "merge favorite images, skipped $skips, added ${images.length - skips}");
    } finally {
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<void> init() async {
    try {
      await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
        db.execute("""
          create table if not exists history  (
            target text primary key,
            title text,
            subtitle text,
            cover text,
            time int,
            type int,
            ep int,
            page int,
            readEpisode text,
            max_page int
          );
        """);
        final res = db.select("PRAGMA table_info(history);");
        if (res.every((row) => row["name"] != "max_page")) {
          db.execute("alter table history add column max_page int;");
        }
        if (res.every((row) => row["name"] != "tags")) {
          db.execute("alter table history add column tags text;");
        }
        if (res.every((row) => row["name"] != "scroll_offset")) {
          db.execute(
              "alter table history add column scroll_offset REAL DEFAULT 0;");
        }
        ensureHistoryTombstoneTable(db);
      });
      _dbAvailable = true;
      await updateCache();
    } catch (e, s) {
      _dbAvailable = false;
      LogManager.addLog(LogLevel.error, "HistoryManager",
          "Failed to open history database: $e\n$s");
      return;
    }

    // 迁移早期版本的数据
    final file = File("${App.dataPath}/history.json");
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          await readDataFromJson(decoded);
          await file.delete();
        } else {
          LogManager.addLog(LogLevel.warning, "HistoryManager",
              "Skipped invalid legacy history.json: expected a list");
        }
      } catch (e) {
        LogManager.addLog(
            LogLevel.warning, "HistoryManager", "Skipped legacy history.json: $e");
      }
    }

    await ImageFavoriteManager.init();
    unawaited(syncOhosWidgetHistory());
  }

  Future<void> readDataFromJson(List<dynamic> json) async {
    var history = LinkedList<History>();
    for (var h in json) {
      if (h is! Map) continue;
      try {
        history.add(History.fromMap(Map<String, dynamic>.from(h)));
      } catch (e) {
        LogManager.addLog(
            LogLevel.warning, "HistoryManager", "Skipped bad legacy history entry: $e");
      }
    }
    // do not clear previous history
    for (var element in history) {
      if (findSync(element.target) == null) await addHistory(element);
    }
    await vacuum();
    unawaited(syncOhosWidgetHistory());
  }

  void saveData() async {
    Webdav.scheduleAutoUpload();
  }

  /// 历史记录的展示标题：本地漫画历史会清洗前导编号，在线漫画历史原样返回。
  String formatHistoryDisplayTitle(History item) {
    if (isLocalHistoryEntry(item)) {
      return stripLeadingNumericId(item.title);
    }
    return item.title;
  }

  /// 仅回写指定历史记录的标题，用于本地漫画存量老记录的前导数字洗白。
  Future<void> updateHistoryTitle(History history) async {
    if (!_ensureDbAvailable()) {
      return;
    }
    await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      db.execute(
        "update history set title = ? where target == ?;",
        [history.title, history.target],
      );
    });
    _historyCache[history.target] = history;
    _notifyMePageHistory();
    _scheduleOhosWidgetHistorySync();
    saveData();
  }

  /// 查询当前历史删除墓碑数量，供防空库误上传保护使用。
  Future<int> getTombstoneCount() async {
    if (!_ensureDbAvailable()) return 0;
    try {
      return await DatabaseGateway.instance.isolateOp<int>(_dbPath, (db) {
        ensureHistoryTombstoneTable(db);
        return (db.select('SELECT COUNT(*) AS c FROM history_tombstones;').first['c'] as num?)?.toInt() ?? 0;
      });
    } catch (_) {
      return 0;
    }
  }

  /// add history. if exists, update time.
  ///
  /// This function would be called when user start reading.
  Future<void> addHistory(History newItem) async {
    if (!_ensureDbAvailable()) {
      return;
    }
    final item = newItem.toMap();
    final now = DateTime.now().millisecondsSinceEpoch;
    await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      ensureHistoryTombstoneTable(db);
      db.execute('BEGIN TRANSACTION');
      try {
        final encodedTags =
            (item['tags'] is List && (item['tags'] as List).isNotEmpty)
                ? jsonEncode(item['tags'])
                : '';
        final res = db.select(
          "select * from history where target == ?;",
          [item['target']],
        );
        if (res.isEmpty) {
          db.execute("""
            insert into history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page, tags, scroll_offset)
            values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
          """, [
            item['target'],
            item['title'],
            item['subtitle'],
            item['cover'],
            item['time'],
            item['type'],
            item['ep'],
            item['page'],
            (item['readEpisode'] as List).join(','),
            item['max_page'],
            encodedTags,
            item['scroll_offset'],
          ]);
        } else {
          final existingSub = (res.first['subtitle'] ?? '').toString();
          final newSub = (item['subtitle'] ?? '').toString();
          final existingTags = res.first.keys.contains('tags')
              ? (res.first['tags'] ?? '').toString()
              : '';
          final nextSub = existingSub.isEmpty && newSub.isNotEmpty
              ? newSub
              : existingSub;
          final nextTags = existingTags.isEmpty && encodedTags.isNotEmpty
              ? encodedTags
              : existingTags;
          // 本地历史存量洗白：同 target 的旧记录标题与新清洗标题不一致时同步更新
          final existingTitle = (res.first['title'] ?? '').toString();
          final newTitle = (item['title'] ?? '').toString();
          final nextTitle = isLocalHistoryEntry(newItem) &&
                  newTitle.isNotEmpty &&
                  existingTitle != newTitle
              ? newTitle
              : existingTitle;
          db.execute(
            "update history set time = ?, subtitle = ?, tags = ?, title = ? where target == ?;",
            [now, nextSub, nextTags, nextTitle, item['target']],
          );
        }
        db.execute(
            "delete from history_tombstones where target == ?;", [item['target']]);
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    });
    saveData();
    await updateCache();
    _notifyMePageHistory();
    _scheduleOhosWidgetHistorySync();
  }

  void _notifyMePageHistory() {
    scheduleMicrotask(() {
      StateController.findOrNull(tag: "me_page_history")?.update();
    });
  }

  ///退出阅读器时调用此函数, 修改阅读位置
  ///
  /// 翻页会高频触发本方法，因此只立即更新内存缓存供界面反映，并做 1000ms
  /// 防抖合并写盘；退出阅读器或切后台时调用 [flushPendingReadHistory] 立即落盘。
  Future<void> saveReadHistory(History history,
      [bool updateMePage = true]) async {
    if (!_ensureDbAvailable()) {
      return;
    }
    // Keep the newest title first without rebuilding the whole cache on every page.
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastReadMs = now > _lastReadMs ? now : _lastReadMs + 1;
    history.time = DateTime.fromMillisecondsSinceEpoch(_lastReadMs);
    if (_historyCache.keys.firstOrNull != history.target) {
      _historyCache.remove(history.target);
      _historyCache = {history.target: history, ..._historyCache};
    } else {
      _historyCache[history.target] = history;
    }
    _pendingReadHistory.remove(history.target);
    _pendingReadHistory[history.target] = history;
    _pendingReadHistoryUpdateMePage =
        _pendingReadHistoryUpdateMePage || updateMePage;
    if (updateMePage) {
      _notifyMePageHistory();
    }
    // Bound the time at risk even when the reader turns pages continuously.
    _scheduleFlush(const Duration(seconds: 1));
  }

  void _scheduleFlush(Duration delay) {
    _readHistoryDebounce ??= Timer(delay, () {
      _readHistoryDebounce = null;
      unawaited(flushPendingReadHistory());
    });
  }

  /// Do not build a backup from an older page when the write failed.
  Future<void> prepareForBackup() async {
    await flushPendingReadHistory();
    if (_pendingReadHistory.isNotEmpty) {
      throw StateError('阅读进度尚未写入，请稍后重试');
    }
  }

  /// Concurrent callers wait for the same write, including newer queued changes.
  Future<void> flushPendingReadHistory() {
    _readHistoryDebounce?.cancel();
    _readHistoryDebounce = null;
    if (_activeFlush != null) return _activeFlush!;
    if (_pendingReadHistory.isEmpty || !_ensureDbAvailable()) {
      return Future.value();
    }
    return _activeFlush = _flushBatches().whenComplete(() => _activeFlush = null);
  }

  Future<void> _flushBatches() async {
    while (_pendingReadHistory.isNotEmpty) {
      final pending = Map.of(_pendingReadHistory);
      // Snapshot mutable reading positions before waiting for SQLite.
      final rows = pending.values.map((h) => (
        h.target, h.time.millisecondsSinceEpoch, h.ep, h.page,
        h.readEpisode.join(','), h.maxPage, h.scrollOffset,
      )).toList(growable: false);
      try {
        await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
          db.execute('BEGIN TRANSACTION');
          try {
            for (final row in rows) {
              db.execute("""
                update history
                set time = ?, ep = ?, page = ?, readEpisode = ?, max_page = ?, scroll_offset = ?
                where target == ?;
              """, [row.$2, row.$3, row.$4, row.$5, row.$6, row.$7, row.$1]);
            }
            db.execute('COMMIT');
          } catch (_) {
            db.execute('ROLLBACK');
            rethrow;
          }
        });
      } catch (e, stack) {
        LogManager.addLog(LogLevel.error, "阅读进度", "$e\n$stack");
        if (_pendingReadHistory.isNotEmpty) {
          _scheduleFlush(Duration(seconds: _retryDelay));
          _retryDelay = (_retryDelay * 2).clamp(1, 30);
        }
        return;
      }
      _retryDelay = 1;
      for (final row in rows) {
        final current = _pendingReadHistory[row.$1];
        if (current?.time.millisecondsSinceEpoch == row.$2) {
          _pendingReadHistory.remove(row.$1);
        }
      }
    }
    if (_pendingReadHistoryUpdateMePage) _notifyMePageHistory();
    _pendingReadHistoryUpdateMePage = false;
    saveData();
    _scheduleOhosWidgetHistorySync();
  }

  /// 批量将指定章节标记为已读或未读，并持久化与触发防抖同步。
  Future<History> setEpisodesRead(
    HistoryMixin model,
    Iterable<int> episodes,
    bool isRead,
  ) async {
    final history = await History.findOrCreate(model);
    if (isRead) {
      history.readEpisode.addAll(episodes);
    } else {
      history.readEpisode.removeAll(episodes);
    }
    await saveReadHistory(history);
    return history;
  }

  Future<void> clearHistory() async {
    final previousPending = Map<String, History>.of(_pendingReadHistory);
    final previousUpdateMePage = _pendingReadHistoryUpdateMePage;
    _pendingReadHistory.clear();
    _pendingReadHistoryUpdateMePage = false;
    _readHistoryDebounce?.cancel();
    _readHistoryDebounce = null;
    if (!_ensureDbAvailable()) {
      _historyCache = {};
      _notifyMePageHistory();
      return;
    }
    final previousCache = _historyCache;
    _historyCache = {};
    _notifyMePageHistory();
    final deletedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
        ensureHistoryTombstoneTable(db);
        db.execute('BEGIN TRANSACTION;');
        try {
          final targets = db
              .select('select target from history;')
              .map((r) => r['target'].toString())
              .toList();
          final stmt = db.prepare(
            'insert or replace into history_tombstones (target, deleted_at) values (?, ?);',
          );
          try {
            for (final target in targets) {
              stmt.execute([target, deletedAt]);
            }
          } finally {
            stmt.dispose();
          }
          db.execute("delete from history;");
          db.execute('COMMIT;');
        } catch (_) {
          db.execute('ROLLBACK;');
          rethrow;
        }
      });
    } catch (e, stack) {
      LogManager.addLog(LogLevel.error, "HistoryManager",
          "Failed to clear history: $e\n$stack");
      _historyCache = {...previousCache, ..._historyCache};
      for (final entry in previousPending.entries) {
        _pendingReadHistory.putIfAbsent(entry.key, () => entry.value);
      }
      if (previousUpdateMePage) _pendingReadHistoryUpdateMePage = true;
      if (_pendingReadHistory.isNotEmpty) {
        _scheduleFlush(const Duration(seconds: 1));
      }
      _notifyMePageHistory();
      return;
    }
    saveData();
    await updateCache();
    _notifyMePageHistory();
    _scheduleOhosWidgetHistorySync();
  }

  Future<void> remove(String id) async {
    final pendingBeforeRemove = _pendingReadHistory.remove(id);
    if (!_ensureDbAvailable()) {
      _historyCache.remove(id);
      _notifyMePageHistory();
      return;
    }
    final removed = _historyCache.remove(id);
    if (removed != null) {
      _notifyMePageHistory();
    }
    final deletedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
        ensureHistoryTombstoneTable(db);
        db.execute('BEGIN TRANSACTION');
        try {
          db.execute("delete from history where target == ?;", [id]);
          db.execute(
            "insert or replace into history_tombstones (target, deleted_at) values (?, ?);",
            [id, deletedAt],
          );
          db.execute('COMMIT');
        } catch (_) {
          db.execute('ROLLBACK');
          rethrow;
        }
      });
    } catch (e, stack) {
      LogManager.addLog(LogLevel.error, "HistoryManager",
          "Failed to remove history $id: $e\n$stack");
      if (removed != null && !_historyCache.containsKey(id)) {
        _historyCache = {id: removed, ..._historyCache};
      }
      if (pendingBeforeRemove != null && !_pendingReadHistory.containsKey(id)) {
        _pendingReadHistory[id] = pendingBeforeRemove;
        _pendingReadHistoryUpdateMePage = true;
        _scheduleFlush(const Duration(seconds: 1));
      }
      _notifyMePageHistory();
      return;
    }
    saveData();
    await updateCache();
    _notifyMePageHistory();
    _scheduleOhosWidgetHistorySync();
  }

  void _scheduleOhosWidgetHistorySync() {
    if (!PlatformUtils.isOhos && !App.isAndroid) {
      return;
    }
    _ohosWidgetSyncDebounce?.cancel();
    _ohosWidgetSyncDebounce = Timer(const Duration(milliseconds: 800), () {
      unawaited(syncOhosWidgetHistory());
    });
  }

  Future<void> syncOhosWidgetHistory() async {
    if (!_ensureDbAvailable()) {
      await OhosWidgetService.instance.updateHistorySnapshot([]);
      return;
    }
    final histories = getRecent().take(6).toList();
    final existingCovers = await _readOhosWidgetCoverSnapshotCache();
    final covers = await Future.wait(
      histories.map(
        (history) => _buildOhosWidgetCoverData(history).timeout(
          const Duration(seconds: 6),
          onTimeout: () => '',
        ),
      ),
    );
    final items =
        List<Map<String, Object?>>.generate(histories.length, (index) {
      final history = histories[index];
      final fallbackCover = existingCovers[_ohosWidgetCoverCacheKey(history)];
      return <String, Object?>{
        "title": formatHistoryDisplayTitle(history),
        "subtitle": history.subtitle,
        "cover": covers[index].isNotEmpty ? covers[index] : fallbackCover ?? '',
        "source": history.type.name,
        "progress": _formatOhosWidgetProgress(history),
        "time": _formatOhosWidgetTime(history.time),
        "target": history.target,
        "type": history.type.value,
        "ep": history.ep,
        "page": history.page,
      };
    });
    if (PlatformUtils.isOhos) {
      try {
        final snapshotFile =
            File("${App.dataPath}/widget_history_snapshot.json");
        snapshotFile.writeAsStringSync(_asciiJsonEncode(items));
      } catch (error, stack) {
        LogManager.addLog(
          LogLevel.error,
          "HistoryManager",
          "Failed to write OHOS widget history snapshot: $error\n$stack",
        );
      }
    }
    await OhosWidgetService.instance.updateHistorySnapshot(items);
    await AndroidWidgetService.instance.updateHistorySnapshot(items);
  }

  String _resolveOhosWidgetCoverUrl(History history) {
    if (history.cover.isNotEmpty) {
      return history.cover;
    }
    if (history.type == HistoryType.jmComic) {
      return getJmCoverUrl(history.target);
    }
    return '';
  }

  Future<String> _buildOhosWidgetCoverData(History history) async {
    if (!PlatformUtils.isOhos && !App.isAndroid) {
      return '';
    }
    final coverUrl = _resolveOhosWidgetCoverUrl(history);
    final sourceKey = history.type.comicSource?.key;
    if (coverUrl.isEmpty) {
      return '';
    }
    final cacheKey = _ohosWidgetCoverCacheKey(history);
    final cached = _ohosWidgetCoverDataCache[cacheKey];
    if (cached != null) {
      return cached;
    }
    try {
      DownloadProgress? finishedProgress;
      final stream = sourceKey == null
          ? ImageManager().getImage(coverUrl)
          : sourceKey == 'ehentai'
              ? await _getEhentaiWidgetCoverStream(coverUrl)
              : ImageManager().getCustomThumbnail(coverUrl, sourceKey);
      await for (final progress in stream) {
        if (progress.finished) {
          finishedProgress = progress;
        }
      }
      final imageBytes = finishedProgress?.data ??
          await finishedProgress?.getFile().readAsBytes();
      if (imageBytes == null || imageBytes.isEmpty) {
        return '';
      }
      final dataUri = await compute(_encodeOhosWidgetCoverDataUri, imageBytes);
      if (dataUri.isNotEmpty) {
        _ohosWidgetCoverDataCache[cacheKey] = dataUri;
      }
      return dataUri;
    } catch (error, stack) {
      LogManager.addLog(
        LogLevel.warning,
        "HistoryManager",
        "Failed to prepare OHOS widget cover: $coverUrl\n$error\n$stack",
      );
      return '';
    }
  }

  Future<Stream<DownloadProgress>> _getEhentaiWidgetCoverStream(
      String coverUrl) async {
    await EhNetwork().getCookies(false, coverUrl);
    return ImageManager().getImage(
      '$coverUrl#widget_cover',
      {
        'Cookie': EhNetwork().cookiesStr,
        'User-Agent': webUA,
        'Referer': EhNetwork().ehBaseUrl,
      },
    );
  }

  String _ohosWidgetCoverCacheKey(History history) =>
      '${history.type.value}:${history.target}';

  /// 异步读取组件封面快照缓存，避免在翻页主线程调用 `existsSync`/`readAsStringSync`。
  Future<Map<String, String>> _readOhosWidgetCoverSnapshotCache() async {
    if (!PlatformUtils.isOhos && !App.isAndroid) {
      return const {};
    }
    try {
      final snapshotFile = File("${App.dataPath}/widget_history_snapshot.json");
      if (!await snapshotFile.exists()) {
        return const {};
      }
      final parsed = jsonDecode(await snapshotFile.readAsString());
      if (parsed is! List) {
        return const {};
      }
      final covers = <String, String>{};
      for (final item in parsed) {
        if (item is! Map) {
          continue;
        }
        final target = item['target'];
        final type = item['type'];
        final cover = item['cover'];
        if (target is String &&
            target.isNotEmpty &&
            type is num &&
            cover is String &&
            cover.isNotEmpty) {
          covers['${type.toInt()}:$target'] = cover;
        }
      }
      _ohosWidgetCoverDataCache.addAll(covers);
      return covers;
    } catch (_) {
      return const {};
    }
  }

  String _asciiJsonEncode(Object? value) {
    final json = jsonEncode(value);
    final buffer = StringBuffer();
    for (final rune in json.runes) {
      if (rune <= 0x7f) {
        buffer.writeCharCode(rune);
      } else if (rune <= 0xffff) {
        buffer.write(r"\u");
        buffer.write(rune.toRadixString(16).padLeft(4, "0"));
      } else {
        final code = rune - 0x10000;
        final high = 0xd800 + (code >> 10);
        final low = 0xdc00 + (code & 0x3ff);
        buffer
          ..write(r"\u")
          ..write(high.toRadixString(16).padLeft(4, "0"))
          ..write(r"\u")
          ..write(low.toRadixString(16).padLeft(4, "0"));
      }
    }
    return buffer.toString();
  }

  String _formatOhosWidgetProgress(History history) {
    final page = history.page <= 0 ? 1 : history.page;
    final ep = history.ep <= 0 ? 1 : history.ep;
    if (history.maxPage != null && history.maxPage! > 0) {
      return "第$ep话 · $page/${history.maxPage}页";
    }
    return "第$ep话 · 第$page页";
  }

  String _formatOhosWidgetTime(DateTime time) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(time.year, time.month, time.day);
    final days = today.difference(date).inDays;
    if (days <= 0) {
      return "今天";
    }
    if (days == 1) {
      return "昨天";
    }
    if (days < 7) {
      return "$days天前";
    }
    return "${time.month}/${time.day}";
  }

  Future<History?> find(String target) async {
    return findSync(target);
  }

  Future<void> updateCache() async {
    if (!_ensureDbAvailable()) {
      _historyCache = {};
      return;
    }
    final histories = await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      final result = <History>[];
      for (final element in db.select("select * from history order by time DESC;")) {
        try {
          result.add(History.fromRow(element));
        } catch (_) {
          // 单条损坏记录不应导致整个历史库不可用。
        }
      }
      return result;
    });
    // A database refresh must not roll back progress still waiting for its write.
    _historyCache = {
      for (final h in _pendingReadHistory.values.toList().reversed) h.target: h,
      for (final h in histories)
        if (!_pendingReadHistory.containsKey(h.target)) h.target: h,
    };
  }

  History? findSync(String target) => _historyCache[target];

  List<History> getAll() => _historyCache.values.toList();

  Future<void> vacuum() async {
    if (!_ensureDbAvailable()) {
      return;
    }
    await DatabaseGateway.instance.isolateOp(_dbPath, (db) {
      db.execute("vacuum;");
    });
  }

  /// 获取最近一周的阅读数据, 用于生成图表, List中的元素是当天阅读的漫画数量
  List<int> getWeekData(int days) {
    final start = DateTime.now().add(Duration(days: 1 - days));
    final histories = _historyCache.values
        .where((history) => history.time.isAfter(start))
        .toList()
      ..sort((a, b) => a.time.compareTo(b.time));
    final data = List<int>.filled(days, 0);
    for (final history in histories) {
      final index = DateTime.now().difference(history.time).inDays;
      if (index >= 0 && index < data.length) {
        data[index]++;
      }
    }
    return data.reversed.toList();
  }

  /// 获取最近阅读的漫画
  List<History> getRecent() => _historyCache.values.take(20).toList();

  /// 获取历史记录的数量
  int count() => _historyCache.length;

  /// Get plain search keyword from a keyword that may be polluted.
  static String getPlainSearchKeyword(String keyword) {
    // remove language filter
    // final languagePattern = RegExp(r'\s*language:\w+');
    // var result = keyword.replaceAll(languagePattern, '').trim();
    var result = keyword;

    // remove jm blocking keywords
    if (appdata.jmBlockingKeyword.isNotEmpty) {
      var words = result.trim().split(' ').where((s) => s.isNotEmpty);
      var userWords = <String>[];
      var jmBlockingSet = appdata.jmBlockingKeyword.toSet();
      for (var word in words) {
        if (word.startsWith('-') && jmBlockingSet.contains(word.substring(1))) {
          // is a blocking keyword, skip it
        } else {
          userWords.add(word);
        }
      }
      result = userWords.join(' ');
    }

    return result;
  }

  /// Add search history
  static void addSearchHistory(String keyword) {
    if (keyword.trim().isEmpty) return;

    if (appdata.searchHistory.contains(keyword)) {
      appdata.searchHistory.remove(keyword);
    }
    appdata.searchHistory.add(keyword);
    appdata.writeSearchHistory();
    appdata.writeHistory();
  }
}

String _encodeOhosWidgetCoverDataUri(Uint8List bytes) {
  final decoded = image.decodeImage(bytes);
  if (decoded == null) {
    return '';
  }
  final oriented = image.bakeOrientation(decoded);
  const targetWidth = 90;
  const targetHeight = 120;
  final scale = max(
    targetWidth / oriented.width,
    targetHeight / oriented.height,
  );
  final resized = image.copyResize(
    oriented,
    width: (oriented.width * scale).ceil(),
    height: (oriented.height * scale).ceil(),
    interpolation: image.Interpolation.average,
  );
  final cropped = image.copyCrop(
    resized,
    x: max(0, (resized.width - targetWidth) ~/ 2),
    y: max(0, (resized.height - targetHeight) ~/ 2),
    width: targetWidth,
    height: targetHeight,
  );
  final encoded = image.encodeJpg(cropped, quality: 68);
  return 'data:image/jpeg;base64,${base64Encode(encoded)}';
}
