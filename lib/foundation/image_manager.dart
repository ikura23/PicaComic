import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:html/parser.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/image_loader/image_recombine.dart';
import 'package:pica_comic/foundation/image_loader/script_image.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/eh_network/get_gallery_id.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_models.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/file_type.dart';

import '../base.dart';
import '../network/eh_network/eh_main_network.dart';
import '../network/hitomi_network/image.dart';
import '../network/jm_network/headers.dart';
import '../network/jm_network/jm_photo.dart';
import '../network/res.dart';

class BadRequestException {
  final String message;

  const BadRequestException(this.message);

  @override
  String toString() => message;
}

class ImageManager {
  static ImageManager? cache;

  ///用于标记正在加载的项目, 避免出现多个异步函数加载同一张图片
  static Map<String, DownloadProgress> loadingItems = {};

  /// Image cache manager for reader and download manager
  factory ImageManager() => cache ??= ImageManager._create();

  static bool get haveTask => loadingItems.isNotEmpty;

  static void clearTasks() {
    loadingItems.clear();
  }

  ImageManager._create();

  final dio = logDio(BaseOptions())
    ..interceptors.addAll([
      CookieManagerSql(SingleInstanceCookieJar.instance!),
      CloudflareInterceptor(),
    ]);

  int ehgtLoading = 0;

  /// 获取图片, 适用于没有任何限制的图片链接
  Stream<DownloadProgress> getImage(final String url,
      [Map<String, String>? headers]) async* {
    await wait(url);
    loadingItems[url] = DownloadProgress(0, 1, url, "");
    CachingFile? caching;
    var countedEhgt = false;

    try {
      final key = url;
      var cache = await CacheManager().findCache(key);
      if (cache != null) {
        yield DownloadProgress(
            1, 1, url, cache, null, CacheManager().getType(key));
        loadingItems.remove(url);
        return;
      }

      final cachingFile = await CacheManager().openWrite(key);
      caching = cachingFile;
      final savePath = cachingFile.file.path;
      yield DownloadProgress(0, 100, url, savePath);
      headers = headers ?? {};
      headers["User-Agent"] ??= webUA;
      headers["Connection"] = "Keep-Alive";
      var realUrl = url;
      if (url.contains("s.exhentai.org")) {
        // s.exhentai.org 有严格的加载限制
        realUrl = url.replaceFirst("s.exhentai.org", "ehgt.org");
      }
      if (realUrl.contains("ehgt.org")) {
        if (ehgtLoading < 3) {
          ehgtLoading++;
          countedEhgt = true;
          await Future.delayed(const Duration(milliseconds: 10));
        } else {
          while (ehgtLoading > 2) {
            await Future.delayed(const Duration(milliseconds: 200));
          }
          ehgtLoading++;
          countedEhgt = true;
        }
      }
      var dioRes = await dio.get<ResponseBody>(realUrl,
          options:
              Options(responseType: ResponseType.stream, headers: headers));
      if (dioRes.data == null) {
        throw Exception("Empty Data");
      }
      final imageData = BytesBuilder();
      int? expectedBytes;
      try {
        expectedBytes =
            int.parse(dioRes.data!.headers["Content-Length"]![0]) + 1;
      } catch (e) {
        //忽略
      }
      await for (var res in dioRes.data!.stream) {
        imageData.add(res);
        await cachingFile.writeBytes(res);
        var progress = DownloadProgress(imageData.length,
            (expectedBytes ?? imageData.length + 1), url, savePath);
        yield progress;
        loadingItems[url] = progress;
      }
      await cachingFile.close();
      var ext = getExt(dioRes);
      CacheManager().setType(key, ext);
      var length = imageData.length;
      yield DownloadProgress(
        length,
        length,
        url,
        savePath,
        imageData.takeBytes(),
        ext,
      );
    } catch (e, s) {
      caching?.cancel();
      log("$e\n$s", "Network", LogLevel.error);
      if (e is DioException && e.type == DioExceptionType.badResponse) {
        var statusCode = e.response?.statusCode;
        if (statusCode != null && statusCode >= 400 && statusCode < 500) {
          throw BadRequestException(e.message.toString());
        }
      }
      rethrow;
    } finally {
      if (countedEhgt) {
        ehgtLoading--;
      }
      // Also runs when the listener cancels: drop the partial file.
      caching?.cancel();
      loadingItems.remove(url);
    }
  }

  Stream<DownloadProgress> getEhImageNew(
      final Gallery gallery, final int page) async* {
    final galleryLink = gallery.link;
    final cacheKey = "$galleryLink$page";
    final gid = getGalleryId(galleryLink);

    // check whether this image is loading
    await wait(cacheKey);
    loadingItems[cacheKey] = DownloadProgress(0, 1, cacheKey, "");

    CachingFile? caching;

    try {
      final key = cacheKey;
      var cache = await CacheManager().findCache(key);
      if (cache != null) {
        yield DownloadProgress(
            1, 1, key, cache, null, CacheManager().getType(key));
        loadingItems.remove(key);
        return;
      }

      final cachingFile = await CacheManager().openWrite(key);
      caching = cachingFile;
      final savePath = cachingFile.file.path;
      yield DownloadProgress(0, 100, key, savePath);

      final options = BaseOptions(
          followRedirects: true,
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 20),
          headers: {"user-agent": webUA, "cookie": EhNetwork().cookiesStr});

      var dio = logDio(options);

      // Get imgKey
      final readerLink =
          (await EhNetwork().getReaderLink(galleryLink, page)).data;

      Future<void> getShowKey() async {
        while (gallery.auth!["showKey"] == "loading") {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        if (gallery.auth!["showKey"] != null ||
            gallery.auth!["mpvKey"] != null) {
          return;
        }
        gallery.auth!["showKey"] = "loading";
        try {
          var res = await EhNetwork().request(readerLink);

          var html = parse(res.data);
          var script = html
              .querySelectorAll("script")
              .firstWhereOrNull((element) => element.text.contains("showkey"));
          if (script != null) {
            var match = RegExp(r'showkey="(.*?)"').firstMatch(script.text);
            final showKey = match!.group(1)!;
            gallery.auth!["showKey"] = showKey;
          } else {
            final script = html
                .querySelectorAll("script")
                .firstWhereOrNull((element) => element.text.contains("mpvkey"))
                ?.text;
            if (script == null) {
              throw Exception("Failed to get showKey or mpvkey");
            }
            var mpvKey = script
                .split(";")
                .firstWhere((element) => element.contains("mpvkey"));
            gallery.auth!["mpvKey"] = mpvKey.removeAllBlank
                .replaceFirst("varmpvkey=", "")
                .replaceAll('"', "");
            var imageListScript = script
                .split(";")
                .firstWhere((element) => element.contains("imagelist"))
                .removeAllBlank
                .replaceFirst("varimagelist=", "");
            gallery.auth!["imgKey"] =
                jsonDecode(imageListScript).map((e) => e["k"]).join(",");
            gallery.auth!.remove("showKey");
          }
        } catch (e) {
          gallery.auth!.remove("showKey");
          rethrow;
        }
      }

      await getShowKey();
      assert(
          gallery.auth?["showKey"] != null || gallery.auth?["mpvKey"] != null);

      yield DownloadProgress(0, 100, cacheKey, savePath);

      Response<ResponseBody>? res;

      var imgKey = readerLink.split('/')[4];

      int totalBytes = 0;
      final data = BytesBuilder();

      if (gallery.auth?["mpvKey"] != null) {
        Future<(String image, String nl)> getImageFromApi([String? nl]) async {
          Res<String>? apiRes = await EhNetwork().apiRequest({
            "gid": int.parse(gid),
            "imgkey": gallery.auth!["imgKey"]!.split(',')[page - 1],
            "method": "imagedispatch",
            "page": page,
            "mpvkey": gallery.auth!["mpvKey"],
            if (nl != null) "nl": nl
          });
          var apiJson = const JsonDecoder().convert(apiRes.data);
          return (apiJson["i"].toString(), apiJson["s"].toString());
        }

        var (image, nl) = await getImageFromApi();
        int retryTimes = 0;
        while (res == null) {
          try {
            if (image == "") {
              throw "empty url";
            }
            res = await dio.get<ResponseBody>(image,
                options: Options(responseType: ResponseType.stream));
            if (res.data!.headers["Content-Type"]?[0] ==
                    "text/html; charset=UTF-8" ||
                res.data!.headers["content-type"]?[0] ==
                    "text/html; charset=UTF-8") {
              throw ImageExceedError();
            }
          } catch (e) {
            retryTimes++;
            if (retryTimes == 4) {
              throw "Failed to load image.\nMaximum number of retries reached.";
            }
            (image, nl) = await getImageFromApi(nl);
          }
        }
      } else {
        Future<(String, String, String?)> getImageFromApi() async {
          // get image url through api
          Res<String>? apiRes = await EhNetwork().apiRequest({
            "gid": int.parse(gid),
            "imgkey": imgKey,
            "method": "showpage",
            "page": page,
            "showkey": gallery.auth!["showKey"]
          });

          if (apiRes.error && apiRes.errorMessage!.contains("handshake")) {
            throw "Failed to make api request.\n"
                "This may be due to too frequent requests.\n"
                "Try to wait for some time and retry.";
          }

          var apiJson = const JsonDecoder().convert(apiRes.data);

          var i6 = apiJson["i6"] as String;

          RegExp regex = RegExp(r"nl\('(.+?)'\)");
          var nl = regex.firstMatch(i6)?.group(1);

          var originImage = i6.split("<a href=\"").last.split("\">").first;

          var image = apiJson["i3"] as String;

          image = image.substring(
              image.indexOf("src=\"") + 5, image.indexOf("\" style"));

          return (image, originImage, nl);
        }

        Future<(String, String, String?)> getImageFromHtml() async {
          var res = await EhNetwork().request(readerLink);
          if (res.error) {
            throw res.errorMessage ?? "error";
          } else {
            var document = parse(res.data);
            var image =
                document.querySelector("div#i3 > a > img")?.attributes["src"];
            var nl = document
                .querySelector("div#i6 > div > a#loadfail")
                ?.attributes["onclick"]
                ?.split('\'')
                .firstWhereOrNull((element) => element.contains('-'));
            var originImage = document
                    .querySelectorAll("div#i6 > div > a")
                    .firstWhereOrNull(
                        (element) => element.text.contains("original"))
                    ?.attributes["href"] ??
                "";
            return (image ?? "", originImage, nl);
          }
        }

        String image, originImage;
        String? nl;

        try {
          (image, originImage, nl) = await getImageFromApi();
        } catch (e) {
          (image, originImage, nl) = await getImageFromHtml();
        }

        if (image.contains("509.gif")) {
          throw ImageExceedError();
        }

        if (appdata.settings[29] == "1" && originImage.isURL) {
          image = originImage;
        }

        int retryTimes = 0;
        var currentBytes = 0;

        while (true) {
          try {
            data.clear();
            cachingFile.reset();
            if (image == "") {
              throw "empty url";
            }
            res = await dio.get<ResponseBody>(image,
                options: Options(responseType: ResponseType.stream));
            if (res.data!.headers["Content-Type"]?[0] ==
                    "text/html; charset=UTF-8" ||
                res.data!.headers["content-type"]?[0] ==
                    "text/html; charset=UTF-8") {
              throw ImageExceedError();
            }
            var stream = res.data!.stream;
            int? expectedBytes;
            try {
              expectedBytes =
                  int.parse(res.data!.headers["Content-Length"]![0]);
            } catch (e) {
              try {
                expectedBytes =
                    int.parse(res.data!.headers["content-length"]![0]);
              } catch (_) {}
            }

            await for (var b in stream) {
              await cachingFile.writeBytes(b);
              currentBytes += b.length;
              data.add(b);
              var progress = DownloadProgress(
                currentBytes,
                expectedBytes != null ? expectedBytes + 1 : currentBytes + 1,
                cacheKey,
                savePath,
              );
              yield progress;
              loadingItems[cacheKey] = progress;
            }
            totalBytes = currentBytes;
            break;
          } catch (e) {
            retryTimes++;
            if (retryTimes == 4) {
              throw "Failed to load image.\nMaximum number of retries reached.";
            }
            if (nl == null) {
              rethrow;
            }
            var (newImage, newNl) = await EhNetwork().getImageLinkWithNL(
                getGalleryId(galleryLink), imgKey, page, nl);
            image = newImage;
            if (kDebugMode) {
              print("Get new image: $image, new nl $newNl");
            }
            if (newNl != null) {
              nl = newNl;
            }
          }
        }
      }

      await cachingFile.close();
      var bytes = data.takeBytes();
      var ext = detectFileType(bytes).ext.replaceFirst(('.'), '');
      CacheManager().setType(key, ext);
      yield DownloadProgress(
        totalBytes,
        totalBytes,
        cacheKey,
        savePath,
        bytes,
        ext,
      );
    } catch (e, s) {
      caching?.cancel();
      LogManager.addLog(LogLevel.error, "Network", "$e\n$s");
      if (e is DioException && e.type == DioExceptionType.badResponse) {
        var statusCode = e.response?.statusCode;
        if (statusCode != null && statusCode >= 400 && statusCode < 500) {
          throw BadRequestException(e.message.toString());
        }
      }
      rethrow;
    } finally {
      // Also runs when the listener cancels: drop the partial file.
      caching?.cancel();
      loadingItems.remove(cacheKey);
    }
  }

  ///为Hitomi设计的图片加载函数
  ///
  /// 使用hash标识图片
  Stream<DownloadProgress> getHitomiImage(
      HitomiFile image, String galleryId) async* {
    await wait(image.hash);
    loadingItems[image.hash] = DownloadProgress(0, 1, image.hash, "");
    CachingFile? caching;

    try {
      final key = image.hash;
      var cache = await CacheManager().findCache(key);
      if (cache != null) {
        yield DownloadProgress(
            1, 1, key, cache, null, CacheManager().getType(key));
        loadingItems.remove(key);
        return;
      }

      final cachingFile = await CacheManager().openWrite(key);
      caching = cachingFile;
      final savePath = cachingFile.file.path;
      yield DownloadProgress(0, 100, key, savePath);

      final gg = GG();
      var url = await gg.urlFromUrlFromHash(galleryId, image, 'webp', null);
      int l;
      for (l = url.length - 1; l >= 0; l--) {
        if (url[l] == '.') {
          break;
        }
      }
      var dio = logDio();
      dio.options.headers = {
        "User-Agent": webUA,
        "Referer": "https://hitomi.la/reader/$galleryId.html"
      };

      var res = await dio.get<ResponseBody>(url,
          options: Options(responseType: ResponseType.stream));
      var stream = res.data!.stream;
      int? expectedBytes;
      try {
        expectedBytes = int.parse(res.data!.headers["Content-Length"]![0]);
      } catch (e) {
        try {
          expectedBytes = int.parse(res.data!.headers["content-length"]![0]);
        } catch (e) {
          //忽视
        }
      }
      var currentBytes = 0;
      final data = BytesBuilder();
      await for (var b in stream) {
        data.add(b);
        await cachingFile.writeBytes(b);
        currentBytes += b.length;
        var progress = DownloadProgress(
            currentBytes, (expectedBytes ?? currentBytes + 1), url, savePath);
        yield progress;
        loadingItems[image.hash] = progress;
      }
      await cachingFile.close();
      var ext = getExt(res);
      CacheManager().setType(key, ext);
      yield DownloadProgress(
          currentBytes, currentBytes, url, savePath, data.takeBytes(), ext);
    } catch (e) {
      caching?.cancel();
      if (e is DioException && e.type == DioExceptionType.badResponse) {
        var statusCode = e.response?.statusCode;
        if (statusCode != null && statusCode >= 400 && statusCode < 500) {
          throw BadRequestException(e.message.toString());
        }
      }
      rethrow;
    } finally {
      // Also runs when the listener cancels: drop the partial file.
      caching?.cancel();
      loadingItems.remove(image.hash);
    }
  }

  ///获取禁漫图片, 如果缓存中没有, 则尝试下载
  ///
  /// 下载前先按需向 [SourceHealthManager] 确认 JM 优选通道与图床，
  /// 下载失败或图床抽风时自动轮换图床重试，并兼容原有缓存 / 分片反混淆 / 流式进度。
  Stream<DownloadProgress> getJmImage(String url, Map<String, String>? headers,
      {required String epsId,
      required String scrambleId,
      required String bookId}) async* {
    final key = jmPhotoCacheKey(url, epsId);
    await wait(key);
    loadingItems[key] = DownloadProgress(0, 1, url, "");
    CachingFile? caching;

    try {
      var cache = await CacheManager().findCache(key);
      if (cache != null) {
        yield DownloadProgress(1, 1, url, cache);
        return;
      }

      final cachingFile = await CacheManager().openWrite(key);
      caching = cachingFile;
      final savePath = cachingFile.file.path;
      yield DownloadProgress(0, 1, url, savePath);

      var dio = logDio();

      // 首次下载前按需确认 JM 优选结论，失败时静默降级，不阻断图片下载
      await _ensureJmReadySilently();

      // 图床重试上限：优先图床失败后按 SourceHealthManager 的图床池轮换重试
      const jmHostRetryTimes = 3;
      final received = BytesBuilder();
      String? ext;
      Stream<List<int>>? stream;
      var tryCount = 0;
      while (stream == null) {
        // 优先使用 SourceHealthManager 优选图床，本次失败后才轮换避免死循环
        final targetUrl = tryCount == 0
            ? SourceHealthManager.instance.rewriteJmUrlIfNeeded(url)
            : url;
        final failedHost = _jmHostOf(targetUrl);
        try {
          var res = await dio.get<ResponseBody>(targetUrl,
              options: Options(
                  responseType: ResponseType.stream,
                  headers: headers ?? getImgHeaders()));
          final resStream = res.data?.stream;
          if (resStream == null) {
            throw Exception("Empty Data");
          }
          ext ??= getExt(res);
          stream = resStream;
        } catch (e) {
          tryCount++;
          // 下载失败时通知 SourceHealthManager 轮换 JM 图床，避免继续请求抽风图床
          final rotated = tryCount >= jmHostRetryTimes
              ? null
              : SourceHealthManager.instance
                  .rotateJmImageHostOnFailure(failedHost);
          LogManager.addLog(
            LogLevel.warning,
            "ImageManager",
            "禁漫图片下载失败($tryCount/$jmHostRetryTimes): $targetUrl"
                "${rotated == null ? '' : '，已切换图床: $rotated'}\n$e",
          );
          if (tryCount >= jmHostRetryTimes) {
            rethrow;
          }
          received.clear();
        }
      }
      await for (var b in stream) {
        //不直接写入文件, 因为需要对图片进行重组, 处理完成后再写入
        received.add(b);
        //构建虚假的进度条, 因为无法获取jm文件大小
        var total = max(1 << 20, received.length + 1);
        var progress = DownloadProgress(received.length, total, url, savePath);
        yield progress;
        loadingItems[key] = progress;
      }
      var bytes = received.takeBytes();
      var progress = DownloadProgress(
        bytes.length,
        (bytes.length / 0.75).toInt(),
        url,
        savePath,
      );
      yield progress;
      loadingItems[key] = progress;
      if (!isJmGif(url)) {
        bytes = await JmRecombine.recombineImage(
            bytes, epsId, scrambleId, bookId);
      }
      await cachingFile.writeBytes(bytes);
      await cachingFile.close();
      CacheManager().setType(key, ext);
      progress = DownloadProgress(
        bytes.length,
        bytes.length,
        url,
        savePath,
        bytes,
        ext,
      );
      yield progress;
    } catch (e) {
      caching?.cancel();
      if (e is DioException && e.type == DioExceptionType.badResponse) {
        var statusCode = e.response?.statusCode;
        if (statusCode != null && statusCode >= 400 && statusCode < 500) {
          throw BadRequestException(e.message.toString());
        }
      }
      rethrow;
    } finally {
      // Also runs when the listener cancels: drop the partial file.
      caching?.cancel();
      loadingItems.remove(key);
    }
  }

  Stream<DownloadProgress> getCustomImage(
      String url, String comicId, String epId, String sourceKey) async* {
    final source = ComicSource.find(sourceKey) ??
        (throw "Unknown Comic Source $sourceKey");
    final config = source.getImageLoadingConfig == null
        ? <String, dynamic>{}
        : await source.getImageLoadingConfig!(url, comicId, epId);
    final callbacksToFree = Set<JSInvokable>.identity();
    void rememberCallbacks(dynamic cfg) {
      if (cfg is! Map) return;
      for (final key in const ['onResponse', 'onLoadFailed']) {
        final callback = cfg[key];
        if (callback is JSInvokable) {
          callbacksToFree.add(callback);
        }
      }
    }

    rememberCallbacks(config);
    String? cacheKey;
    CachingFile? caching;

    try {
      final script = config['modifyImage'];
      if (script != null && script is! String) {
        throw 'Invalid Config: onImageLoad.modifyImage must be a string';
      }
      var key = "$sourceKey$comicId$epId$url";
      if (script != null) {
        // Do not reuse images cached before script processing was supported.
        key += ':modifyImage:${md5.convert(utf8.encode(script as String))}';
      }
      final currentCacheKey = key;
      cacheKey = currentCacheKey;
      await wait(currentCacheKey);
      loadingItems[currentCacheKey] = DownloadProgress(0, 1, currentCacheKey, "");
      var cache = await CacheManager().findCache(currentCacheKey);
      if (cache != null) {
        yield DownloadProgress(
            1,
            1,
            currentCacheKey,
            cache,
            null,
            CacheManager().getType(currentCacheKey));
        return;
      }
      caching = await CacheManager().openWrite(currentCacheKey);
      final savePath = caching.file.path;

      final rawReqUrl = (config['url'] ?? url).toString();
      final reqUrl = sourceKey == 'jm'
          ? SourceHealthManager.instance.rewriteJmUrlIfNeeded(rawReqUrl)
          : rawReqUrl;

      bool isFallbackEligible(Object error) {
        if (error is! DioException) return false;
        switch (error.type) {
          case DioExceptionType.connectionError:
          case DioExceptionType.connectionTimeout:
          case DioExceptionType.sendTimeout:
          case DioExceptionType.transformTimeout:
          case DioExceptionType.receiveTimeout:
            return true;
          case DioExceptionType.badResponse:
            final code = error.response?.statusCode;
            return code == 404 || (code != null && code >= 500 && code <= 599);
          case DioExceptionType.unknown:
            return error.error is SocketException;
          case DioExceptionType.cancel:
          case DioExceptionType.badCertificate:
            return false;
        }
      }

      Map<String, dynamic> buildFallbackHeaders(
          dynamic rawHeaders, String targetUrl) {
        final result = <String, dynamic>{};
        if (rawHeaders is Map) {
          for (final entry in rawHeaders.entries) {
            if (entry.key == null) continue;
            result[entry.key.toString()] = entry.value;
          }
        }
        if (Uri.parse(reqUrl).origin != Uri.parse(targetUrl).origin) {
          const allowed = {'referer', 'user-agent', 'accept', 'accept-language'};
          result.removeWhere((key, _) => !allowed.contains(key.toLowerCase()));
        }
        if (result.isEmpty) {
          result['user-agent'] = webUA;
        }
        return result;
      }

      late Response<ResponseBody> res;
      try {
        res = await dio.request<ResponseBody>(reqUrl,
            data: config['data'],
            options: Options(
                method: config['method'] ?? 'GET',
                headers: config['headers'] ?? {'user-agent': webUA},
                responseType: ResponseType.stream));
      } catch (e, s) {
        final fallbackCallback = config['onLoadFailed'];
        if (!isFallbackEligible(e) || fallbackCallback is! JSInvokable) {
          rethrow;
        }
        // Keep the lock and empty cache file while resolving a fallback.
        dynamic fallbackConfig;
        try {
          fallbackConfig = fallbackCallback(const []);
          if (fallbackConfig is Future) {
            fallbackConfig = await fallbackConfig;
          }
        } catch (_) {
          log("Image onLoadFailed callback failed", "Network",
              LogLevel.warning);
          Error.throwWithStackTrace(e, s);
        }
        rememberCallbacks(fallbackConfig);

        Map<String, dynamic>? replacement;
        if (fallbackConfig is Map) {
          try {
            replacement = Map<String, dynamic>.from(fallbackConfig);
          } catch (_) {
            replacement = null;
          }
        }
        final replacementUrl = replacement?['url'];
        final trimmedUrl =
            replacementUrl is String ? replacementUrl.trim() : null;
        final fallbackUri =
            trimmedUrl == null ? null : Uri.tryParse(trimmedUrl);
        final failedUri = Uri.tryParse(reqUrl.trim());
        final isValidUrl = replacement != null &&
            trimmedUrl != null &&
            trimmedUrl.isNotEmpty &&
            fallbackUri != null &&
            (fallbackUri.scheme == 'http' || fallbackUri.scheme == 'https') &&
            fallbackUri.host.isNotEmpty &&
            fallbackUri.userInfo.isEmpty &&
            trimmedUrl != reqUrl.trim() &&
            (failedUri == null || fallbackUri != failedUri);
        if (!isValidUrl) {
          log("Image onLoadFailed returned invalid replacement URL",
              "Network", LogLevel.warning);
          Error.throwWithStackTrace(e, s);
        }

        final replacementConfig = replacement;
        final fallbackUrl = sourceKey == 'jm'
            ? SourceHealthManager.instance
                .rewriteJmUrlIfNeeded(trimmedUrl)
            : trimmedUrl;
        if (fallbackUrl.trim() == reqUrl.trim()) {
          log("Image onLoadFailed replacement URL did not change", "Network",
              LogLevel.warning);
          Error.throwWithStackTrace(e, s);
        }
        final fallbackMethod = replacementConfig['method'] is String
            ? replacementConfig['method'] as String
            : 'GET';
        final fallbackHeaders =
            buildFallbackHeaders(replacementConfig['headers'], fallbackUrl);

        res = await dio.request<ResponseBody>(fallbackUrl,
            data: replacementConfig['data'],
            options: Options(
                method: fallbackMethod,
                headers: fallbackHeaders,
                responseType: ResponseType.stream));
      }

      final imageData = BytesBuilder();

      int? expectedBytes = res.data!.contentLength;
      if (expectedBytes == -1) {
        expectedBytes = null;
      }

      bool shouldModifyData = config['onResponse'] != null || script != null;

      await for (var data in res.data!.stream) {
        if (!shouldModifyData) {
          await caching.writeBytes(data);
        }
        imageData.add(data);
        // 需要脚本拼图（如 JM 反混淆）时，把下载阶段映射到 0~85%，拼图完成后再跃升 100%，避免圆圈假满干等
        final reportedTotal = shouldModifyData
            ? max(
                expectedBytes != null ? (expectedBytes * 1.18).ceil() : 0,
                (imageData.length * 1.18).ceil() + 1,
              )
            : (expectedBytes ?? imageData.length + 1);
        var progress = DownloadProgress(
          imageData.length,
          reportedTotal,
          url,
          savePath,
        );
        yield progress;
        loadingItems[currentCacheKey] = progress;
      }

      Uint8List? result;

      if (shouldModifyData) {
        var data = imageData.toBytes();
        imageData.clear();
        if (config['onResponse'] != null) {
          final callback = config['onResponse'] as JSInvokable;
          dynamic response = callback([data]);
          if (response is Future) response = await response;
          if (response is! Uint8List) {
            throw "Invalid Config: onImageLoad.onResponse return invalid type\n"
                "Expected: Uint8List(ArrayBuffer)\n"
                "Got: ${response.runtimeType}";
          }
          data = response;
        }
        if (script != null) {
          data = await modifyImageWithScript(data, script as String);
        }
        result = data;
        await caching.writeBytes(data);
      }

      var ext = script != null
          ? ((result != null &&
                  result.length >= 2 &&
                  result[0] == 0xFF &&
                  result[1] == 0xD8)
              ? 'jpg'
              : 'png')
          : getExt(res);
      await caching.close();
      CacheManager().setType(currentCacheKey, ext);
      var length = result?.length ?? imageData.length;
      yield DownloadProgress(
        length,
        length,
        url,
        savePath,
        result ?? imageData.takeBytes(),
        ext,
      );
    } catch (e) {
      await caching?.cancel();
      if (e is DioException && e.type == DioExceptionType.badResponse) {
        var statusCode = e.response?.statusCode;
        if (statusCode != null && statusCode >= 400 && statusCode < 500) {
          throw BadRequestException(e.message.toString());
        }
      }
      rethrow;
    } finally {
      // Also runs when the listener cancels: drop the partial file.
      await caching?.cancel();
      for (final callback in callbacksToFree) {
        try {
          callback.free();
        } catch (_) {
          // Ignore double-free/closed-runtime errors during cleanup.
        }
      }
      if (cacheKey != null) {
        loadingItems.remove(cacheKey);
      }
    }
  }

  Future<void> wait(String cacheKey) {
    int timeout = 50;
    return Future.doWhile(() async {
      await Future.delayed(const Duration(milliseconds: 300));
      timeout--;
      if (timeout == 0) {
        loadingItems.remove(cacheKey);
        return false;
      }
      return loadingItems[cacheKey] != null;
    });
  }

  Stream<DownloadProgress> getCustomThumbnail(String url, String sourceKey,
      [Map<String, String>? headers]) async* {
    var cacheKey = "$sourceKey$url";
    await wait(cacheKey);
    loadingItems[cacheKey] = DownloadProgress(0, 1, cacheKey, "");

    var cache = await CacheManager().findCache(cacheKey);
    if (cache != null) {
      yield DownloadProgress(1, 1, cacheKey, cache);
      loadingItems.remove(cacheKey);
      return;
    }

    CachingFile? caching;

    var source = ComicSource.find(sourceKey) ??
        (throw "Unknown Comic Source $sourceKey");

    try {
      Map<String, dynamic> config;

      if (source.getThumbnailLoadingConfig == null) {
        config = {};
      } else {
        config = await source.getThumbnailLoadingConfig!(url);
      }

      config['headers'] ??= headers;

      caching = await CacheManager().openWrite(cacheKey);
      final savePath = caching.file.path;

      final rawReqUrl = (config['url'] ?? url).toString();
      final reqUrl = sourceKey == 'jm'
          ? SourceHealthManager.instance.rewriteJmUrlIfNeeded(rawReqUrl)
          : rawReqUrl;

      var res = await dio.request<ResponseBody>(reqUrl,
          data: config['data'],
          options: Options(
              method: config['method'] ?? 'GET',
              headers: config['headers'] ?? {'user-agent': webUA},
              responseType: ResponseType.stream));

      final imageData = BytesBuilder();

      int? expectedBytes = res.data!.contentLength;
      if (expectedBytes == -1) {
        expectedBytes = null;
      }

      bool shouldModifyData = config['onResponse'] != null;

      await for (var data in res.data!.stream) {
        if (!shouldModifyData) {
          await caching.writeBytes(data);
        }
        imageData.add(data);
        var progress = DownloadProgress(imageData.length,
            expectedBytes ?? (imageData.length + 1), url, savePath);
        yield progress;
        loadingItems[cacheKey] = progress;
      }

      Uint8List? result;

      if (shouldModifyData) {
        var data = (config['onResponse'] as JSInvokable)(imageData.toBytes());
        imageData.clear();
        if (data is! Uint8List) {
          throw "Invalid Config: onImageLoad.onResponse return invalid type\n"
              "Expected: Uint8List(ArrayBuffer)\n"
              "Got: ${data.runtimeType}";
        }
        result = data;
        await caching.writeBytes(data);
      }

      await caching.close();
      yield DownloadProgress(
          1, 1, url, savePath, result ?? imageData.takeBytes());
    } catch (e) {
      Log.error("Network", "Failed to load a image:\nUrl:$url\nError:$e");
      caching?.cancel();
      if (e is DioException && e.type == DioExceptionType.badResponse) {
        var statusCode = e.response?.statusCode;
        if (statusCode != null && statusCode >= 400 && statusCode < 500) {
          throw BadRequestException(e.message.toString());
        }
      }
      rethrow;
    } finally {
      // Also runs when the listener cancels: drop the partial file.
      caching?.cancel();
      loadingItems.remove(cacheKey);
    }
  }

  Future<File?> getFile(String key) async {
    var cache = await CacheManager().findCache(key);
    if (cache != null) {
      return File(cache);
    }
    return null;
  }

  Future<void> clear() async {
    await CacheManager().clear();
  }

  Future<bool> find(String key) async {
    return await CacheManager().findCache(key) != null;
  }

  Future<void> deleteReaderPage(String key, {required bool modified}) async {
    await CacheManager().delete(key);
    if (modified) await CacheManager().deleteByPrefix('$key:modifyImage:');
  }

  Future<void> delete(String key) async {
    await CacheManager().delete(key);
  }

  /// 按需确认禁漫优选通道 / 图床；任何异常仅记录告警，绝不影响图片下载主流程。
  Future<void> _ensureJmReadySilently() async {
    try {
      await SourceHealthManager.instance.ensureJmReadyOnDemand();
    } catch (e) {
      LogManager.addLog(
        LogLevel.warning,
        "ImageManager",
        "禁漫按需选优失败，继续使用当前配置下载: $e",
      );
    }
  }

  /// 提取 URL 的主机名（小写），解析失败返回空串。
  String _jmHostOf(String rawUrl) {
    final host = Uri.tryParse(rawUrl)?.host.toLowerCase() ?? "";
    return host.trim();
  }

  String? getExt(Response res) {
    String? ext;
    var url = res.realUri.toString();
    var contentType =
        (res.headers["Content-Type"] ?? res.headers["content-type"])?[0];
    if (contentType != null) {
      ext = switch (contentType) {
        "image/jpeg" => "jpg",
        "image/png" => "png",
        "image/gif" => "gif",
        "image/webp" => "webp",
        _ => null
      };
    }
    ext ??= url.split('.').last;
    if (!["jpg", "jpeg", "png", "gif", "webp"].contains(ext)) {
      ext = "jpg";
      LogManager.addLog(
          LogLevel.warning,
          "ImageManager",
          "Unknown image extension: \n"
              "Content-Type: $contentType\n"
              "URL: $url");
    }
    return ext;
  }
}

class DownloadProgress {
  final int _currentBytes;
  final int _expectedBytes;
  final String url;
  final String savePath;
  final Uint8List? data;
  final String? ext;

  int get currentBytes => _currentBytes;

  int get expectedBytes => _expectedBytes;

  bool get finished => _currentBytes == _expectedBytes;

  const DownloadProgress(
      this._currentBytes, this._expectedBytes, this.url, this.savePath,
      [this.data, this.ext]);

  File getFile() => File(savePath);
}

class ImageExceedError extends Error {
  @override
  String toString() => "Maximum image loading limit reached.";
}
