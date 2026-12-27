import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/comic_details_cache.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/local_add_comic.dart';
import 'package:pica_comic/utils/translations.dart';

class HistoryReaderLaunchPage extends StatefulWidget {
  const HistoryReaderLaunchPage({
    super.key,
    required this.type,
    required this.target,
    required this.ep,
    required this.page,
  });

  final int type;
  final String target;
  final int ep;
  final int page;

  @override
  State<HistoryReaderLaunchPage> createState() =>
      _HistoryReaderLaunchPageState();
}

class _HistoryReaderLaunchPageState extends State<HistoryReaderLaunchPage> {
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_open());
      }
    });
  }

  Future<void> _open() async {
    final page = await buildHistoryReaderPage(
      type: widget.type,
      target: widget.target,
      ep: widget.ep,
      page: widget.page,
    );
    if (!mounted) {
      return;
    }
    if (page == null) {
      final navigator = Navigator.of(context);
      if (navigator.canPop()) {
        navigator.pop();
      } else {
        setState(() {
          _failed = true;
        });
      }
      return;
    }
    final routeName = page is ComicPage ? '/ComicPage' : '/ComicReadingPage';
    Navigator.of(context).pushReplacement(
      AppPageRoute(
        builder: (_) => page,
        settings: RouteSettings(name: routeName),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline_rounded, size: 44),
                const SizedBox(height: 12),
                Text('无法打开这条历史记录'.tl, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _failed = false;
                    });
                    unawaited(_open());
                  },
                  child: Text('重试'.tl),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text('正在打开阅读记录'.tl),
          ],
        ),
      ),
    );
  }
}

Future<Widget?> buildHistoryReaderPage({
  required int type,
  required String target,
  required int ep,
  required int page,
}) async {
  if (target.isEmpty) {
    showToast(message: '历史记录无效'.tl);
    return null;
  }

  final history = HistoryManager().findSync(target);
  final historyType = HistoryType(type);

  if (type == "local-folder".hashCode ||
      (history != null && isLocalHistoryEntry(history))) {
    try {
      final comic = await LocalLibraryController.instance.loadComicByPath(
        target,
      );
      if (comic == null) {
        showToast(message: '本地漫画不存在或无法读取'.tl);
        return null;
      }
      final readEp = ep > 0 ? ep : ((history?.ep ?? 0) > 0 ? history!.ep : 1);
      final readPage = page > 0 ? page : (history?.page ?? 0);
      return ComicReadingPage(
        comic.isArchive
            ? LocalArchiveReadingData(comic)
            : LocalFolderReadingData(comic),
        readPage,
        readEp,
      );
    } catch (error) {
      showToast(message: '${'打开失败'.tl}: $error');
      return null;
    }
  }

  final readEp = ep > 0 ? ep : (history?.ep ?? 1);
  final readPage = page > 0 ? page : (history?.page ?? 1);

  try {
    final source = historyType.comicSource;
    if (source == null) {
      showToast(message: '请先添加对应漫画源'.tl);
      return null;
    }
    if (source.isBuiltIn) {
      // 内置源不支持通用 loadComicInfo/loadComicPages，转到详情页继续阅读。
      return ComicPage(
        sourceKey: source.key,
        id: target,
        cover: history?.cover,
      );
    }
    if (source.loadComicInfo == null || source.loadComicPages == null) {
      showToast(message: '漫画源不支持阅读'.tl);
      return null;
    }
    ComicInfoData? cached;
    try {
      cached = ComicDetailsCache().find(source.key, target);
    } catch (_) {
      // A missing or unavailable cache must not prevent online reading.
    }
    final ComicInfoData comic;
    if (cached != null &&
        cached.sourceKey == source.key &&
        cached.comicId == target &&
        (cached.chapters?.length ?? 1) >= readEp &&
        (cached.chapters == null || source.key == 'ehentai')) {
      comic = cached;
    } else {
      final res = await source.loadComicInfo!(target);
      if (res.error) {
        showToast(message: res.errorMessageWithoutNull);
        return null;
      }
      comic = res.data;
      try {
        ComicDetailsCache().update(source.key, target, comic);
      } catch (_) {
        // Best effort only.
      }
    }
    return ComicReadingPage(
      CustomReadingData(
        target,
        comic.title,
        source,
        comic.chapters,
        historySubTitle: comic.subTitle ?? '',
        historyCover: comic.cover,
      ),
      readPage,
      readEp,
    );
  } catch (error) {
    showToast(message: '${'打开失败'.tl}: $error');
    return null;
  }
}

Future<bool> openHistoryReader({
  required int type,
  required String target,
  required int ep,
  required int page,
}) async {
  final readerPage = await buildHistoryReaderPage(
    type: type,
    target: target,
    ep: ep,
    page: page,
  );
  if (readerPage == null) {
    return false;
  }
  App.globalTo(() => readerPage);
  return true;
}
