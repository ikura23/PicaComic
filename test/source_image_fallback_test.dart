import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_qjs/flutter_qjs.dart' show JSInvokable;
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/cookie_jar.dart';

final _imageBytes = Uint8List.fromList([1, 2, 3, 4, 5, 6]);

class _FakeJsInvokable implements JSInvokable {
  _FakeJsInvokable(this.onCall);

  final FutureOr<dynamic> Function(List<dynamic> args) onCall;
  int callCount = 0;
  int freeCount = 0;
  final List<List<dynamic>> receivedArgs = [];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #call) {
      callCount++;
      final args = invocation.positionalArguments.isEmpty
          ? const <dynamic>[]
          : (invocation.positionalArguments.first as List).cast<dynamic>();
      receivedArgs.add(args);
      return onCall(args);
    }
    if (invocation.memberName == #free) {
      freeCount++;
      return null;
    }
    return super.noSuchMethod(invocation);
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _okResponse(List<int> bytes) {
  return ResponseBody(
    Stream<Uint8List>.value(Uint8List.fromList(bytes)),
    200,
    headers: {
      Headers.contentTypeHeader: ['image/jpeg'],
      Headers.contentLengthHeader: ['${bytes.length}'],
    },
  );
}

ResponseBody _statusResponse(int statusCode) {
  return ResponseBody(
    Stream<Uint8List>.value(Uint8List.fromList(const [])),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['text/plain'],
      Headers.contentLengthHeader: ['0'],
    },
  );
}

Never _throwDio(
  RequestOptions options,
  DioExceptionType type, {
  int? statusCode,
}) {
  throw DioException(
    requestOptions: options,
    type: type,
    response: statusCode == null
        ? null
        : Response<dynamic>(
            requestOptions: options,
            statusCode: statusCode,
          ),
  );
}

String? _header(RequestOptions options, String name) {
  for (final entry in options.headers.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) {
      return entry.value?.toString();
    }
  }
  return null;
}

Future<List<File>> _cacheFiles(String cacheDir) async {
  final dir = Directory(cacheDir);
  if (!await dir.exists()) return const [];
  return dir
      .list(recursive: true)
      .where((entity) => entity is File)
      .cast<File>()
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  int caseIndex = 0;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-image-fallback-');
    try {
      App.dataPath = root.path;
    } catch (_) {}
    try {
      App.cachePath = root.path;
    } catch (_) {}
  });

  tearDownAll(() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    try {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    } catch (_) {}
  });

  late Directory caseDir;
  late String cacheDir;

  setUp(() async {
    caseIndex = (caseIndex) + 1;
    caseDir = Directory('${root.path}/case_$caseIndex');
    await caseDir.create(recursive: true);
    cacheDir = '${caseDir.path}/cache';
    CacheManager.createForTest(cacheDir, '${caseDir.path}/cache.db');
    SingleInstanceCookieJar.instance = null;
    SingleInstanceCookieJar('${caseDir.path}/cookies.db');
    ImageManager.cache = null;
    ImageManager.loadingItems.clear();
  });

  tearDown(() {
    ImageManager.loadingItems.clear();
    ImageManager.cache = null;
  });

  String registerSource(
    String sourceKey,
    Future<Map<String, dynamic>> Function(
      String url,
      String comicId,
      String epId,
    ) loader,
  ) {
    final saved = List<ComicSource>.from(ComicSource.sources);
    addTearDown(() {
      ComicSource.sources
        ..clear()
        ..addAll(saved);
    });
    ComicSource.registerOrReplaceSource(
      ComicSource.named(
        name: '离线图片回退测试',
        key: sourceKey,
        filePath: '/tmp/source-image-fallback.js',
        getImageLoadingConfig: loader,
      ),
    );
    return sourceKey;
  }

  ImageManager managerWith(_FakeAdapter adapter) {
    final manager = ImageManager();
    manager.dio.httpClientAdapter = adapter;
    return manager;
  }

  test('404 触发同步 onLoadFailed 替代请求，保留原 onResponse、缓存键并释放全部回调', () async {
    const sourceKey = 'fallback-sync-source';
    const comicId = 'comic-1';
    const epId = 'ep-1';
    const originalUrl = 'https://old.example/old.jpg';
    const fallbackUrl = 'https://new.example/new.jpg';
    final expectedBytes = Uint8List.fromList(_imageBytes.reversed.toList());

    final nestedOnLoadFailed =
        _FakeJsInvokable((_) => {'url': 'https://third.example/x.jpg'});
    final nestedOnResponse =
        _FakeJsInvokable((args) => args.first as Uint8List);
    final onLoadFailed = _FakeJsInvokable((_) => {
          'url': fallbackUrl,
          'headers': {'referer': 'https://new.example/'},
          'onLoadFailed': nestedOnLoadFailed,
          'onResponse': nestedOnResponse,
        });
    final onResponse = _FakeJsInvokable((args) {
      final data = args.first as Uint8List;
      return Uint8List.fromList(data.reversed.toList());
    });

    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'method': 'POST',
        'data': 'old-body',
        'headers': {
          'referer': 'https://old.example/',
          'authorization': 'Bearer old-secret',
          'cookie': 'sid=old-cookie',
          'x-old-header': 'old-value',
        },
        'onResponse': onResponse,
        'onLoadFailed': onLoadFailed,
      },
    );

    final adapter = _FakeAdapter((options) async {
      if (options.uri.toString() == originalUrl) {
        _throwDio(options, DioExceptionType.badResponse, statusCode: 404);
      }
      if (options.uri.toString() == fallbackUrl) {
        return _okResponse(_imageBytes);
      }
      _throwDio(options, DioExceptionType.badResponse, statusCode: 500);
    });

    final events = await managerWith(adapter)
        .getCustomImage(originalUrl, comicId, epId, sourceKey)
        .toList();

    expect(adapter.requests, hasLength(2));
    expect(adapter.requests.first.uri.toString(), originalUrl);
    expect(adapter.requests.first.method, 'POST');
    expect(_header(adapter.requests.first, 'authorization'),
        'Bearer old-secret');

    final fallbackRequest = adapter.requests.last;
    expect(fallbackRequest.uri.toString(), fallbackUrl);
    expect(fallbackRequest.method, 'GET');
    expect(_header(fallbackRequest, 'referer'), 'https://new.example/');
    expect(_header(fallbackRequest, 'authorization'), isNull);
    expect(_header(fallbackRequest, 'cookie'), isNull);
    expect(_header(fallbackRequest, 'x-old-header'), isNull);

    expect(onLoadFailed.callCount, 1);
    expect(onLoadFailed.receivedArgs.single, isEmpty);
    expect(onLoadFailed.freeCount, 1);
    expect(nestedOnLoadFailed.callCount, 0);
    expect(nestedOnLoadFailed.freeCount, 1);
    expect(nestedOnResponse.callCount, 0);
    expect(nestedOnResponse.freeCount, 1);
    expect(onResponse.callCount, 1);
    expect(onResponse.freeCount, 1);
    expect(events.last.finished, isTrue);
    expect(events.last.data, expectedBytes);
    expect(events.last.ext, 'jpg');
    expect(ImageManager.loadingItems, isEmpty);

    const cacheKey = '$sourceKey$comicId$epId$originalUrl';
    final cachedPath = await CacheManager().findCache(cacheKey);
    expect(cachedPath, isNotNull);
    expect(await File(cachedPath!).readAsBytes(), expectedBytes);
    expect(CacheManager().getType(cacheKey), 'jpg');
  });

  test('500 支持异步 onLoadFailed，替代边界可重试一次且不递归', () async {
    const sourceKey = 'fallback-async-source';
    const comicId = 'comic-2';
    const epId = 'ep-2';
    const originalUrl = 'https://old.example/500.jpg';
    const fallbackUrl = 'https://new.example/ok.jpg';

    final nested = _FakeJsInvokable((_) => {
          'url': 'https://third.example/never.jpg',
        });
    final onLoadFailed = _FakeJsInvokable((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return {
        'url': fallbackUrl,
        'onLoadFailed': nested,
      };
    });
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onLoadFailed': onLoadFailed,
      },
    );
    final adapter = _FakeAdapter((options) async {
      if (options.uri.toString() == originalUrl) {
        _throwDio(options, DioExceptionType.badResponse, statusCode: 500);
      }
      return _okResponse(_imageBytes);
    });

    final events = await managerWith(adapter)
        .getCustomImage(originalUrl, comicId, epId, sourceKey)
        .toList();

    expect(adapter.requests, hasLength(2));
    expect(adapter.requests.last.uri.toString(), fallbackUrl);
    expect(onLoadFailed.callCount, 1);
    expect(onLoadFailed.freeCount, 1);
    expect(nested.callCount, 0);
    expect(nested.freeCount, 1);
    expect(events.last.data, _imageBytes);
    expect(ImageManager.loadingItems, isEmpty);
  });

  test('连接超时触发替代，替代也失败时只回调一次且清理 partial 与 loadingItems', () async {
    const sourceKey = 'fallback-fail-source';
    const comicId = 'comic-3';
    const epId = 'ep-3';
    const originalUrl = 'https://old.example/timeout.jpg';
    const fallbackUrl = 'https://new.example/also-500.jpg';

    final nested = _FakeJsInvokable((_) => {
          'url': 'https://third.example/never.jpg',
        });
    final onLoadFailed = _FakeJsInvokable((_) => {
          'url': fallbackUrl,
          'onLoadFailed': nested,
        });
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onLoadFailed': onLoadFailed,
      },
    );
    final adapter = _FakeAdapter((options) async {
      if (options.uri.toString() == originalUrl) {
        _throwDio(options, DioExceptionType.connectionTimeout);
      }
      _throwDio(options, DioExceptionType.badResponse, statusCode: 502);
    });

    await expectLater(
      managerWith(adapter)
          .getCustomImage(originalUrl, comicId, epId, sourceKey)
          .toList(),
      throwsA(isA<DioException>()),
    );

    expect(adapter.requests, hasLength(2));
    expect(adapter.requests.last.uri.toString(), fallbackUrl);
    expect(onLoadFailed.callCount, 1);
    expect(onLoadFailed.freeCount, 1);
    expect(nested.callCount, 0);
    expect(nested.freeCount, 1);
    expect(ImageManager.loadingItems, isEmpty);
    expect(await CacheManager().findCache('$sourceKey$comicId$epId$originalUrl'),
        isNull);
    expect(await _cacheFiles(cacheDir), isEmpty);
  });

  test('非法或相同替代 URL 不发起第二次请求并保留原失败', () async {
    final cases = <Map<String, dynamic>?>[
      null,
      {'url': 'https://old.example/invalid1.jpg'},
      {'url': 'https://user:pw@new.example/a.jpg'},
      {'url': 'ftp://new.example/a.jpg'},
      {'url': '/relative/a.jpg'},
      {'url': 'https:///missing-host.jpg'},
      {'url': ''},
      {'url': 'not a url'},
    ];

    for (var i = 0; i < cases.length; i++) {
      final sourceKey = 'fallback-invalid-$i';
      final originalUrl = 'https://old.example/invalid$i.jpg';
      final onLoadFailed = _FakeJsInvokable((_) => cases[i]);
      registerSource(
        sourceKey,
        (url, comicId, epId) async => {
          'url': originalUrl,
          'onLoadFailed': onLoadFailed,
        },
      );
      final adapter = _FakeAdapter((options) async {
        _throwDio(options, DioExceptionType.badResponse, statusCode: 404);
      });

      await expectLater(
        managerWith(adapter)
            .getCustomImage(originalUrl, 'comic-invalid', 'ep', sourceKey)
            .toList(),
        throwsA(isA<BadRequestException>()),
      );

      expect(adapter.requests, hasLength(1), reason: 'case $i');
      expect(onLoadFailed.callCount, 1, reason: 'case $i');
      expect(onLoadFailed.freeCount, 1, reason: 'case $i');
      expect(ImageManager.loadingItems, isEmpty, reason: 'case $i');
      expect(await _cacheFiles(cacheDir), isEmpty, reason: 'case $i');
    }
  });

  test('403 权限失败不触发 onLoadFailed 且释放回调', () async {
    const sourceKey = 'fallback-403-source';
    const originalUrl = 'https://old.example/forbidden.jpg';
    final onLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/ok.jpg',
        });
    final onResponse = _FakeJsInvokable((args) => args.first as Uint8List);
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onLoadFailed': onLoadFailed,
        'onResponse': onResponse,
      },
    );
    final adapter = _FakeAdapter((options) async {
      return _statusResponse(403);
    });

    await expectLater(
      managerWith(adapter)
          .getCustomImage(originalUrl, 'comic-403', 'ep', sourceKey)
          .toList(),
      throwsA(isA<BadRequestException>()),
    );

    expect(adapter.requests, hasLength(1));
    expect(onLoadFailed.callCount, 0);
    expect(onLoadFailed.freeCount, 1);
    expect(onResponse.callCount, 0);
    expect(onResponse.freeCount, 1);
    expect(ImageManager.loadingItems, isEmpty);
    expect(await _cacheFiles(cacheDir), isEmpty);
  });

  test('取消防守不触发 onLoadFailed 且释放回调', () async {
    const sourceKey = 'fallback-cancel-source';
    const originalUrl = 'https://old.example/cancel.jpg';
    final onLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/ok.jpg',
        });
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onLoadFailed': onLoadFailed,
      },
    );
    final adapter = _FakeAdapter((options) async {
      _throwDio(options, DioExceptionType.cancel);
    });

    await expectLater(
      managerWith(adapter)
          .getCustomImage(originalUrl, 'comic-cancel', 'ep', sourceKey)
          .toList(),
      throwsA(isA<DioException>()),
    );

    expect(adapter.requests, hasLength(1));
    expect(onLoadFailed.callCount, 0);
    expect(onLoadFailed.freeCount, 1);
    expect(ImageManager.loadingItems, isEmpty);
    expect(await _cacheFiles(cacheDir), isEmpty);
  });

  test('响应流中途失败不触发 onLoadFailed 且清理 partial', () async {
    const sourceKey = 'fallback-stream-source';
    const originalUrl = 'https://old.example/stream.jpg';
    final onLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/ok.jpg',
        });
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onLoadFailed': onLoadFailed,
      },
    );
    final adapter = _FakeAdapter((options) async {
      Stream<Uint8List> broken() async* {
        yield Uint8List.fromList([1, 2, 3]);
        throw Exception('stream interrupted');
      }

      return ResponseBody(
        broken(),
        200,
        headers: {
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    });

    await expectLater(
      managerWith(adapter)
          .getCustomImage(originalUrl, 'comic-stream', 'ep', sourceKey)
          .toList(),
      throwsA(isA<Exception>()),
    );

    expect(adapter.requests, hasLength(1));
    expect(onLoadFailed.callCount, 0);
    expect(onLoadFailed.freeCount, 1);
    expect(ImageManager.loadingItems, isEmpty);
    expect(await _cacheFiles(cacheDir), isEmpty);
  });

  test('缓存写失败不触发 onLoadFailed 且释放回调', () async {
    const sourceKey = 'fallback-cache-write-source';
    const originalUrl = 'https://old.example/cache-write.jpg';
    final onLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/ok.jpg',
        });
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onLoadFailed': onLoadFailed,
      },
    );
    final adapter = _FakeAdapter((options) async {
      return _okResponse(_imageBytes);
    });

    await Directory(cacheDir).delete(recursive: true);
    await File(cacheDir).writeAsString('not a directory');

    await expectLater(
      managerWith(adapter)
          .getCustomImage(originalUrl, 'comic-write', 'ep', sourceKey)
          .toList(),
      throwsA(anything),
    );

    expect(adapter.requests, isEmpty);
    expect(onLoadFailed.callCount, 0);
    expect(onLoadFailed.freeCount, 1);
    expect(ImageManager.loadingItems, isEmpty);
  });

  test('缓存命中与配置异常路径都会释放 onResponse 和 onLoadFailed', () async {
    const sourceKey = 'fallback-cache-hit-source';
    const comicId = 'comic-hit';
    const epId = 'ep-hit';
    const originalUrl = 'https://old.example/cached.jpg';

    var activeOnLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/unused.jpg',
        });
    var activeOnResponse =
        _FakeJsInvokable((args) => args.first as Uint8List);
    registerSource(
      sourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'onResponse': activeOnResponse,
        'onLoadFailed': activeOnLoadFailed,
      },
    );
    final adapter = _FakeAdapter((options) async {
        return _okResponse(_imageBytes);
    });
    final manager = managerWith(adapter);

    await manager
        .getCustomImage(originalUrl, comicId, epId, sourceKey)
        .toList();
    expect(adapter.requests, hasLength(1));
    expect(activeOnResponse.callCount, 1);
    expect(activeOnResponse.freeCount, 1);
    expect(activeOnLoadFailed.callCount, 0);
    expect(activeOnLoadFailed.freeCount, 1);

    final secondOnLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/unused.jpg',
        });
    final secondOnResponse =
        _FakeJsInvokable((args) => args.first as Uint8List);
    activeOnLoadFailed = secondOnLoadFailed;
    activeOnResponse = secondOnResponse;

    final cached = await manager
        .getCustomImage(originalUrl, comicId, epId, sourceKey)
        .toList();
    expect(adapter.requests, hasLength(1));
    expect(cached.single.finished, isTrue);
    expect(secondOnResponse.callCount, 0);
    expect(secondOnResponse.freeCount, 1);
    expect(secondOnLoadFailed.callCount, 0);
    expect(secondOnLoadFailed.freeCount, 1);

    const invalidScriptSourceKey = 'fallback-invalid-script-source';
    final invalidScriptOnLoadFailed = _FakeJsInvokable((_) => {
          'url': 'https://new.example/unused.jpg',
        });
    final invalidScriptOnResponse =
        _FakeJsInvokable((args) => args.first as Uint8List);
    registerSource(
      invalidScriptSourceKey,
      (url, comicId, epId) async => {
        'url': originalUrl,
        'modifyImage': 42,
        'onResponse': invalidScriptOnResponse,
        'onLoadFailed': invalidScriptOnLoadFailed,
      },
    );
    await expectLater(
      manager
          .getCustomImage(
            originalUrl,
            'comic-bad-script',
            'ep',
            invalidScriptSourceKey,
          )
          .toList(),
      throwsA(isA<String>()),
    );
    expect(invalidScriptOnResponse.freeCount, 1);
    expect(invalidScriptOnLoadFailed.freeCount, 1);
    expect(ImageManager.loadingItems, isEmpty);
  });
}
