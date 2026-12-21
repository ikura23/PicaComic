// Batch B 全仓审计高危修复专项回归测试（B1-B13）：
// B1/B4: 阅读器双页模式 activePhotoViewController 精确映射与空列表安全；
// B8: MyLogInterceptor.onRequest 不覆写调用方显式设置的超时；
// B10: buildSafeUpdateFileName 对固定资产名拼入版本号防跨版本拼坏 .part；
// B12: CookieJarSql 空域不崩、不扩域泄漏、RFC 路径边界、Secure 仅 HTTPS、损坏重建清 WAL；
// B13: ArchiveCacheManager 宽限期保护新鲜 .part 并清理超时孤儿 .part；便携流式解压正常提取。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as archive;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/settings/update_progress.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyReadingData extends ReadingData {
  @override
  String get id => 'batch_b_empty';

  @override
  String get downloadId => 'batch_b_empty';

  @override
  ComicType get type => ComicType.other;

  @override
  FavoriteType get favoriteType => FavoriteType.picacg;

  @override
  String get title => 'Batch B Empty';

  @override
  String get sourceKey => 'local';

  @override
  bool get hasEp => false;

  @override
  Map<String, String>? get eps => null;

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async =>
      const Res(<String>[]);

  @override
  Stream<DownloadProgress> loadImageNetwork(int ep, int page, String url) =>
      const Stream.empty();
}

class _FakeRedirectAdapter implements HttpClientAdapter {
  _FakeRedirectAdapter(this.responses);

  final List<ResponseBody> responses;
  final List<RequestOptions> captured = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    captured.add(options.copyWith(
      headers: Map<String, dynamic>.from(options.headers),
      queryParameters: Map<String, dynamic>.from(options.queryParameters),
    ));
    final idx = captured.length - 1;
    return idx < responses.length
        ? responses[idx]
        : ResponseBody.fromString('ok', 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('batch_b_audit_');
    final dataDir = Directory(p.join(root.path, 'data'))
      ..createSync(recursive: true);
    final cacheDir = Directory(p.join(root.path, 'cache'))
      ..createSync(recursive: true);
    App.dataPath = dataDir.path;
    App.cachePath = cacheDir.path;
  });

  tearDownAll(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('B1/B4：阅读器控制器精确映射与空列表防崩溃', () {
    test('双页模式 activePhotoViewController 精准定位当前屏且空列表/无控制器时不崩', () {
      final prevMethod = appdata.settings[9];
      final prevImplicit1 = appdata.implicitData[1];
      addTearDown(() {
        appdata.settings[9] = prevMethod;
        appdata.implicitData[1] = prevImplicit1;
      });
      appdata.settings[9] = '5'; // ReadingMethod.twoPage
      appdata.implicitData[1] = '0'; // 无首屏单页

      final logic = ComicReadingPageLogic(
        1,
        _EmptyReadingData(),
        1,
        () {},
      );
      addTearDown(logic.disposeResources);

      // 空 urls 时安全返回 null，jumpToPage / jumpToNextPage / jumpToLastPage 均不抛 RangeError
      expect(logic.activePhotoViewController, isNull);
      expect(() => logic.jumpToPage(1), returnsNormally);
      expect(() => logic.jumpToNextPage(), returnsNormally);
      expect(() => logic.jumpToLastPage(), returnsNormally);

      // 4 页在双页模式（无首屏单页）下共 2 屏：viewIndex 1 对应第 1-2 页，viewIndex 2 对应第 3-4 页
      logic.urls = ['p1', 'p2', 'p3', 'p4'];
      final ctrl1 = PhotoViewController();
      final ctrl2 = PhotoViewController();
      logic.photoViewControllers[1] = ctrl1;
      logic.photoViewControllers[2] = ctrl2;

      logic.index = 3; // 第 3 页应映射到屏 2，而非找 photoViewControllers[3] 触发 NPE
      expect(identical(logic.activePhotoViewController, ctrl2), isTrue);
    });
  });

  group('B8：MyLogInterceptor 不覆写调用方显式超时', () {
    test('显式超时保留原值，未设置超时时默认填充 15 秒', () {
      final interceptor = MyLogInterceptor();

      final custom = RequestOptions(
        path: 'https://example.com/big.apk',
        connectTimeout: const Duration(seconds: 45),
        receiveTimeout: const Duration(seconds: 90),
        sendTimeout: const Duration(seconds: 60),
      );
      interceptor.onRequest(custom, RequestInterceptorHandler());
      expect(custom.connectTimeout, equals(const Duration(seconds: 45)));
      expect(custom.receiveTimeout, equals(const Duration(seconds: 90)));
      expect(custom.sendTimeout, equals(const Duration(seconds: 60)));

      final defaults = RequestOptions(path: 'https://example.com/api');
      interceptor.onRequest(defaults, RequestInterceptorHandler());
      expect(defaults.connectTimeout, equals(const Duration(seconds: 15)));
      expect(defaults.receiveTimeout, equals(const Duration(seconds: 15)));
      expect(defaults.sendTimeout, equals(const Duration(seconds: 15)));
    });
  });

  group('B9：MyHttpAdapter 手动重定向跨源清除凭据且清空旧 queryParameters', () {
    test('HTTPS 降级同主机 HTTP 或跨端口均清除 Cookie/Authorization 且不拼接旧参数', () async {
      final prevSni = appdata.settings[58];
      addTearDown(() => appdata.settings[58] = prevSni);
      appdata.settings[58] = '1';

      final ruleFile = File(p.join(App.dataPath, 'rule.json'));
      ruleFile.writeAsStringSync(jsonEncode({
        'sni': ['redir.example.com'],
        'rule': {'redir.example.com': '127.0.0.1'},
      }));

      final fake = _FakeRedirectAdapter([
        ResponseBody.fromString('', 302, headers: {
          'location': ['http://redir.example.com/final?keep=1'],
        }),
        ResponseBody.fromString('done', 200),
      ]);
      final adapter = AppHttpAdapter(false)..adapter = fake;

      final req = RequestOptions(
        path: 'https://redir.example.com/start',
        queryParameters: {'secret_token': 'abc'},
        headers: {
          'Cookie': 'sid=topsecret',
          'Authorization': 'Bearer tok',
        },
      );
      final res = await adapter.fetchOnce(req, null, null);
      expect(res.statusCode, equals(200));
      expect(fake.captured, hasLength(2));

      final second = fake.captured[1];
      expect(second.headers.keys.map((e) => e.toLowerCase()),
          isNot(contains('cookie')));
      expect(second.headers.keys.map((e) => e.toLowerCase()),
          isNot(contains('authorization')));
      expect(second.queryParameters, isEmpty);
      expect(second.uri.toString(), equals('http://127.0.0.1/final?keep=1'));
    });
  });

  group('B10：更新落盘路径按版本隔离防跨版本拼接坏 .part', () {
    test('固定资产名按版本分目录落盘，跨版本及特殊字符版本号互不冲突', () async {
      final tempRoot = Directory(p.join(root.path, 'update_tmp'))
        ..createSync(recursive: true);
      final p1 = await resolveUpdateStoragePath(
        'https://example.com/releases/app-arm64-v8a-release.apk',
        '5.2.1',
        tempDirectoryProvider: () async => tempRoot,
      );
      final p2 = await resolveUpdateStoragePath(
        'https://example.com/releases/app-arm64-v8a-release.apk',
        '5.2.2',
        tempDirectoryProvider: () async => tempRoot,
      );
      final p3 = await resolveUpdateStoragePath(
        'https://example.com/releases/app-arm64-v8a-release.apk',
        '5.2.1+a',
        tempDirectoryProvider: () async => tempRoot,
      );
      final p4 = await resolveUpdateStoragePath(
        'https://example.com/releases/app-arm64-v8a-release.apk',
        '5.2.1/a',
        tempDirectoryProvider: () async => tempRoot,
      );
      expect(p1, isNot(equals(p2)));
      expect(p3, isNot(equals(p4)));
      expect(p1, contains('${Platform.pathSeparator}5.2.1${Platform.pathSeparator}'));
      expect(p2, contains('${Platform.pathSeparator}5.2.2${Platform.pathSeparator}'));
      expect(p.basename(p1), equals('app-arm64-v8a-release.apk'));
      expect(p.basename(p2), equals('app-arm64-v8a-release.apk'));
    });
  });

  group('B12：CookieJarSql 域/路径/Secure 与损坏重建安全', () {
    test('不扩域泄漏、RFC 路径边界不误匹配、Secure 仅限 HTTPS、损坏清理 WAL 重建', () async {
      final dbPath = p.join(root.path, 'cookies_b12.db');
      File(dbPath).writeAsStringSync('not a sqlite db');
      File('$dbPath-wal').writeAsStringSync('stale wal');
      File('$dbPath-shm').writeAsStringSync('stale shm');

      final jar = CookieJarSql(dbPath);
      await jar.init();
      expect(File('$dbPath-wal').existsSync(), isFalse);
      expect(File('$dbPath-shm').existsSync(), isFalse);

      // 先种一个父域 Cookie，再在子域种 Host-only 同名 Cookie，不得被扩域到兄弟子域
      final parentCookie = Cookie('sid', 'parent_val')..domain = '.example.com';
      await jar.saveFromResponse(
        Uri.parse('https://a.example.com/app'),
        [parentCookie],
      );
      final hostOnlyCookie = Cookie('sid', 'a_only');
      await jar.saveFromResponse(
        Uri.parse('https://a.example.com/app'),
        [hostOnlyCookie],
      );

      final siblingHeader = await jar.loadForRequestCookieHeader(
        Uri.parse('https://b.example.com/app'),
      );
      expect(siblingHeader, equals('sid=parent_val'));

      // 路径边界：/app 不得匹配 /apple，应匹配 /app/list
      final pathCookie = Cookie('p', '1')..path = '/app';
      await jar.saveFromResponse(
        Uri.parse('https://path-test.org/app'),
        [pathCookie],
      );
      expect(
        await jar.loadForRequest(Uri.parse('https://path-test.org/apple')),
        isEmpty,
      );
      expect(
        await jar.loadForRequest(Uri.parse('https://path-test.org/app/list')),
        hasLength(1),
      );

      // Secure Cookie 不得在明文 HTTP 下发送
      final secureCookie = Cookie('sec', 'secret')..secure = true;
      await jar.saveFromResponse(
        Uri.parse('https://sec-test.org/'),
        [secureCookie],
      );
      expect(
        await jar.loadForRequest(Uri.parse('http://sec-test.org/')),
        isEmpty,
      );
      expect(
        await jar.loadForRequest(Uri.parse('https://sec-test.org/')),
        hasLength(1),
      );
      // 跨站非法 Domain 与公共后缀注入必须被拒绝
      final evilCross = Cookie('x', 'bad')..domain = 'victim.org';
      final evilTld = Cookie('y', 'bad')..domain = '.com';
      await jar.saveFromResponse(
        Uri.parse('https://attacker.net/'),
        [evilCross, evilTld],
      );
      expect(
        await jar.loadForRequest(Uri.parse('https://victim.org/')),
        isEmpty,
      );
      expect(
        await jar.loadForRequest(Uri.parse('https://any.com/')),
        isEmpty,
      );
    });
  });

  group('B13：便携流式解压与 .part 宽限期保护', () {
    test('流式探测与提取单页正常，且宽限期内活跃 .part 不被后台清理误删', () async {
      final zipPath = p.join(root.path, 'stream_sample.cbz');
      final ar = archive.Archive();
      final pageBytes = List<int>.generate(128, (i) => i);
      ar.addFile(archive.ArchiveFile('001.jpg', pageBytes.length, pageBytes));
      File(zipPath).writeAsBytesSync(archive.ZipEncoder().encode(ar)!);

      final probe = probeLocalComicArchiveSync(
        zipPath,
        usePortableDecoder: true,
      );
      expect(probe, isNotNull);
      expect(probe!.totalPages, equals(1));

      final outFile = p.join(root.path, 'extracted', '001.jpg');
      final extracted = await extractSingleArchiveEntry(
        archivePath: zipPath,
        entryName: '001.jpg',
        destinationFilePath: outFile,
        usePortableDecoder: true,
      );
      expect(extracted.readAsBytesSync(), equals(pageBytes));

      // 宽限期测试：新鲜 .part 保留，超过宽限期的旧 .part 删除
      final pagesDir = Directory(p.join(root.path, 'grace_pages'))
        ..createSync(recursive: true);
      final coversDir = Directory(p.join(root.path, 'grace_covers'))
        ..createSync(recursive: true);
      final freshPart = File(p.join(pagesDir.path, 'fresh.part'))
        ..writeAsBytesSync([1, 2, 3]);
      final oldPart = File(p.join(pagesDir.path, 'old.part'))
        ..writeAsBytesSync([4, 5, 6]);
      oldPart.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 20)),
      );

      final manager = ArchiveCacheManager(
        pagesDir: pagesDir.path,
        coversDir: coversDir.path,
      );
      await manager.cleanup(partGracePeriod: const Duration(minutes: 10));
      expect(freshPart.existsSync(), isTrue);
      expect(oldPart.existsSync(), isFalse);
    });
  });
}
