part of 'comic_reading_page.dart';

/// Loads a page through PicaComic's original image stream, then resolves its
/// translated variant. The original bytes are shown while translation runs.
class TranslatedImageProvider
    extends BaseImageProvider<TranslatedImageProvider> {
  TranslatedImageProvider(
    this.streamBuilder,
    this.imageKey,
    this.sourceKey,
    this.cid,
    this.eid,
    this.page,
    this.translationKey,
    this.legacyTranslationKey,
    this.translationConfig,
    this.translated, {
    this.translationRevision = 0,
    this.comicTitle = '',
    this.comicCover = '',
    this.chapterTitle = '',
  });

  final Stream<DownloadProgress> Function() streamBuilder;
  final String imageKey;
  final String sourceKey;
  final String cid;
  final String eid;
  final int page;
  final String translationKey;
  final String legacyTranslationKey;
  final TranslationConfig translationConfig;
  final bool translated;
  final int translationRevision;
  final String comicTitle;
  final String comicCover;
  final String chapterTitle;

  final Set<int> _recordedCacheWidths = <int>{};

  /// 记录外层静态限宽使用的 `cacheWidth`，用于译文完成后同步驱逐 ResizeImage 缓存。
  void recordCacheWidth(int width) {
    if (width > 0 && _recordedCacheWidths.length < 8) {
      _recordedCacheWidths.add(width);
    }
  }

  Iterable<int> get recordedCacheWidths => _recordedCacheWidths;

  Future<Uint8List> loadOriginal({
    void Function(ImageChunkEvent)? onChunk,
  }) async {
    DownloadProgress? finishProgress;
    await for (var progress in streamBuilder()) {
      if (progress.currentBytes == progress.expectedBytes) {
        finishProgress = progress;
      }
      onChunk?.call(ImageChunkEvent(
        cumulativeBytesLoaded: progress.currentBytes,
        expectedTotalBytes: progress.expectedBytes,
      ));
    }
    if (finishProgress == null) {
      throw StateError('Empty image response');
    }
    return finishProgress.data ?? await finishProgress.getFile().readAsBytes();
  }

  @override
  Future<Uint8List> load(StreamController<ImageChunkEvent> chunkEvents) async {
    var imageBytes = await loadOriginal(onChunk: chunkEvents.add);
    var service = ImageTranslationService.instance;
    var translatedFile =
        await service.findTranslated(translationKey, translationConfig.mode);
    if (translatedFile != null) {
      service.markTranslated(translationKey, translationConfig.mode);
      return translatedFile.readAsBytes();
    }

    var chapter = ImageTranslationService.chapterIdentity(
      cid: cid,
      sourceKey: sourceKey,
      eid: eid,
      config: translationConfig,
      comicTitle: comicTitle,
      comicCover: comicCover,
      chapterTitle: chapterTitle,
    );
    var rendered = await service.renderStoredPage(
      translationKey,
      imageBytes,
      translationConfig.mode,
      chapter: chapter,
      legacyCacheKey: legacyTranslationKey,
    );
    if (rendered != null) {
      return rendered;
    }

    if (ImageTranslationService.isReadyForLang(translationConfig.sourceLang)) {
      service.schedule(
        translationKey,
        cid,
        sourceKey,
        imageBytes,
        translationConfig,
        () => evictTranslatedProvider(this),
        chapter: chapter,
        legacyCacheKey: legacyTranslationKey,
      );
    }
    return imageBytes;
  }

  @override
  Future<TranslatedImageProvider> obtainKey(ImageConfiguration configuration) {
    return Future.value(this);
  }

  @override
  String get key => '$imageKey@$translationKey#${translationConfig.mode.token}'
      '@tr:$translated:$translationRevision';
}

/// 译文完成后驱逐旧 Provider 及其外层 ResizeImage 缓存条目。
///
/// 阅读器静态限宽会用 ResizeImage 包裹 Provider，Flutter 图片缓存键是
/// ResizeImageKey，单独驱逐内层 Provider 不会命中，旧原图条目会滞留在缓存里。
void evictTranslatedProvider(TranslatedImageProvider provider) {
  scheduleMicrotask(() {
    final cache = PaintingBinding.instance.imageCache;
    cache.evict(provider);
    for (final width in provider.recordedCacheWidths) {
      unawaited(ResizeImage(provider, width: width).evict());
    }
  });
}
