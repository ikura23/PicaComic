import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:sqlite3/sqlite3.dart';

const _createCookiesTableSql = '''
  CREATE TABLE IF NOT EXISTS cookies (
    name TEXT NOT NULL,
    value TEXT NOT NULL,
    domain TEXT NOT NULL,
    path TEXT,
    expires INTEGER,
    secure INTEGER,
    httpOnly INTEGER,
    PRIMARY KEY (name, domain, path)
  );
''';

class CookieJarSql {
  final String path;

  late final Future<void> _ready;
  Future<void>? _initFuture;

  CookieJarSql(this.path) {
    _ready = init();
  }

  Future<void> init() => _initFuture ??= _initInternal();

  Future<void> _initInternal() async {
    try {
      await DatabaseGateway.instance.isolateOp(path, (db) {
        db.execute(_createCookiesTableSql);
      });
    } on SqliteException catch (e) {
      if (e.extendedResultCode != 26 &&
          e.message.contains('file is not a database') != true) {
        rethrow;
      }
      for (final suffix in const ['', '-wal', '-shm', '-journal']) {
        final broken = File('$path$suffix');
        try {
          if (await broken.exists()) {
            await broken.delete();
          }
        } on PathNotFoundException {
          // 已被并发清理时忽略
        }
      }
      await DatabaseGateway.instance.isolateOp(path, (db) {
        db.execute(_createCookiesTableSql);
      });
    }
  }

  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) async {
    await _ready;
    final uriString = uri.toString();
    final items = [
      for (final cookie in cookies)
        <String, dynamic>{
          'name': cookie.name,
          'value': cookie.value,
          'domain': cookie.domain,
          'path': cookie.path,
          'expires': cookie.expires?.millisecondsSinceEpoch,
          'secure': cookie.secure,
          'httpOnly': cookie.httpOnly,
        },
    ];
    await DatabaseGateway.instance.isolateOp(path, (db) {
      _saveFromResponse(db, Uri.parse(uriString), [
        for (final item in items)
          Cookie(item['name'] as String, item['value'] as String)
            ..domain = item['domain'] as String?
            ..path = item['path'] as String?
            ..expires = item['expires'] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(item['expires'] as int)
            ..secure = item['secure'] as bool
            ..httpOnly = item['httpOnly'] as bool,
      ]);
    });
  }

  Future<List<Cookie>> loadForRequest(Uri uri) async {
    await _ready;
    final uriString = uri.toString();
    return DatabaseGateway.instance.isolateOp(path, (db) {
      return _loadForRequest(db, Uri.parse(uriString));
    });
  }

  Future<void> saveFromResponseCookieHeader(
      Uri uri, List<String> cookieHeader) {
    final cookies = cookieHeader.map(Cookie.fromSetCookieValue).toList();
    return saveFromResponse(uri, cookies);
  }

  Future<String> loadForRequestCookieHeader(Uri uri) async {
    final cookies = await loadForRequest(uri);
    final map = <String, Cookie>{};
    for (final cookie in cookies) {
      if (map.containsKey(cookie.name)) {
        final curDomain = cookie.domain ?? '';
        final prevDomain = map[cookie.name]?.domain ?? '';
        final curHostOnly = curDomain.isNotEmpty && curDomain[0] != '.';
        final prevDomainWide = prevDomain.isNotEmpty && prevDomain[0] == '.';
        if (curHostOnly && prevDomainWide) {
          map[cookie.name] = cookie;
        } else if (curDomain.length > prevDomain.length) {
          map[cookie.name] = cookie;
        }
      } else {
        map[cookie.name] = cookie;
      }
    }
    return map.entries
        .map((cookie) => '${cookie.value.name}=${cookie.value.value}')
        .join('; ');
  }

  Future<void> delete(Uri uri, String name) async {
    await _ready;
    final domains = _getAcceptedDomains(uri.host);
    final uriPath = uri.path;
    await DatabaseGateway.instance.isolateOp(path, (db) {
      for (final domain in domains) {
        db.execute('''
          DELETE FROM cookies
          WHERE name = ? AND domain = ? AND path = ?;
        ''', [name, domain, uriPath]);
      }
    });
  }

  Future<void> deleteUri(Uri uri) async {
    await _ready;
    final domains = _getAcceptedDomains(uri.host);
    await DatabaseGateway.instance.isolateOp(path, (db) {
      for (final domain in domains) {
        db.execute('DELETE FROM cookies WHERE domain = ?;', [domain]);
      }
    });
  }

  Future<void> deleteAll() async {
    await _ready;
    await DatabaseGateway.instance.isolateOp(path, (db) {
      db.execute('DELETE FROM cookies;');
    });
  }

  void dispose() {
    // 数据库连接由各次后台任务自行关闭。
  }
}

/// 校验并规范化 Cookie Domain，拒绝跨站无关域、公共顶级后缀或非法 IP 父域注入。
String? _resolveCookieDomain(String? rawDomain, String requestHost) {
  final host = requestHost.trim().toLowerCase();
  if (host.isEmpty) {
    return null;
  }
  if (rawDomain == null || rawDomain.trim().isEmpty) {
    return host;
  }
  final normalized = rawDomain.trim().toLowerCase();
  final hasLeadingDot = normalized.startsWith('.');
  final bare = hasLeadingDot ? normalized.substring(1) : normalized;
  if (bare.isEmpty || bare.endsWith('.') || bare.contains('..')) {
    return null;
  }
  final hostIsIp = InternetAddress.tryParse(host) != null;
  final bareIsIp = InternetAddress.tryParse(bare) != null;
  if (bare == host) {
    if (hasLeadingDot && !hostIsIp && bare.contains('.')) {
      return '.$bare';
    }
    return bare;
  }
  // 跨主机父域 Cookie：禁止 IP 与单段顶级后缀（如 .com），且必须是当前 host 的真后缀父域。
  if (hostIsIp || bareIsIp || !bare.contains('.')) {
    return null;
  }
  if (host.endsWith('.$bare')) {
    return '.$bare';
  }
  return null;
}

void _saveFromResponse(Database db, Uri uri, List<Cookie> cookies) {
  db.execute('BEGIN TRANSACTION;');
  try {
    for (final cookie in cookies) {
      // 校验 Domain 归属，既不借用已有父域扩域，也拒绝恶意站点向无关域或公共后缀注入 Cookie。
      final effectiveDomain = _resolveCookieDomain(cookie.domain, uri.host);
      if (effectiveDomain == null) {
        continue;
      }
      db.execute('''
        INSERT OR REPLACE INTO cookies (name, value, domain, path, expires, secure, httpOnly)
        VALUES (?, ?, ?, ?, ?, ?, ?);
      ''', [
        cookie.name,
        cookie.value,
        effectiveDomain,
        cookie.path ?? '/',
        cookie.expires?.millisecondsSinceEpoch,
        cookie.secure ? 1 : 0,
        cookie.httpOnly ? 1 : 0,
      ]);
    }
    db.execute('COMMIT;');
  } catch (_) {
    db.execute('ROLLBACK;');
    rethrow;
  }
}

List<Cookie> _loadForRequest(Database db, Uri uri) {
  final cookies = <Cookie>[];
  for (final domain in _getAcceptedDomains(uri.host)) {
    cookies.addAll(_loadWithDomain(db, domain));
  }

  final now = DateTime.now();
  final expired = cookies
      .where(
          (cookie) => cookie.expires != null && cookie.expires!.isBefore(now))
      .toList();
  for (final cookie in expired) {
    db.execute('''
      DELETE FROM cookies
      WHERE name = ? AND domain = ? AND path = ?;
    ''', [cookie.name, cookie.domain, cookie.path]);
  }

  final isHttps = uri.scheme.toLowerCase() == 'https';
  return cookies
      .where((cookie) =>
          !expired.contains(cookie) &&
          (!cookie.secure || isHttps) &&
          _checkPathMatch(uri, cookie.path))
      .toList();
}

List<Cookie> _loadWithDomain(Database db, String domain) {
  final rows = db.select('''
    SELECT name, value, domain, path, expires, secure, httpOnly
    FROM cookies
    WHERE domain = ?;
  ''', [domain]);
  return rows
      .map((row) => Cookie(row['name'] as String, row['value'] as String)
        ..domain = row['domain'] as String
        ..path = row['path'] as String
        ..expires = row['expires'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(row['expires'] as int)
        ..secure = row['secure'] == 1
        ..httpOnly = row['httpOnly'] == 1)
      .toList();
}

List<String> _getAcceptedDomains(String host) {
  final normalized = host.trim().toLowerCase();
  final acceptedDomains = <String>[normalized];
  final hostParts = normalized.split('.');
  for (var i = 0; i < hostParts.length - 1; i++) {
    acceptedDomains.add('.${hostParts.sublist(i).join('.')}');
  }
  return acceptedDomains;
}

bool _checkPathMatch(Uri uri, String? cookiePath) {
  if (cookiePath == null || cookiePath.isEmpty || cookiePath == '/') {
    return true;
  }
  final reqPath = uri.path.isEmpty ? '/' : uri.path;
  if (reqPath == cookiePath) {
    return true;
  }
  if (!reqPath.startsWith(cookiePath)) {
    return false;
  }
  return cookiePath.endsWith('/') || reqPath[cookiePath.length] == '/';
}

class SingleInstanceCookieJar extends CookieJarSql {
  factory SingleInstanceCookieJar(String path) =>
      instance ??= SingleInstanceCookieJar._create(path);

  SingleInstanceCookieJar._create(super.path);

  static SingleInstanceCookieJar? instance;
}

class CookieManagerSql extends Interceptor {
  final CookieJarSql cookieJar;

  CookieManagerSql(this.cookieJar);

  @override
  Future<void> onRequest(
      RequestOptions options, RequestInterceptorHandler handler) async {
    final cookies = await cookieJar.loadForRequestCookieHeader(options.uri);
    if (cookies.isNotEmpty) {
      options.headers['cookie'] = cookies;
    }
    handler.next(options);
  }

  @override
  Future<void> onResponse(
      Response response, ResponseInterceptorHandler handler) async {
    await cookieJar.saveFromResponseCookieHeader(
        response.requestOptions.uri, response.headers['set-cookie'] ?? []);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.next(err);
  }
}
