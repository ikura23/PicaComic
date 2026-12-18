import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/update.dart';

class SourceIssue implements Exception {
  const SourceIssue(this.message);
  final String message;

  @override
  String toString() => message;
}

String sourceFailure(Object error, {String stage = '添加漫画源'}) {
  LogManager.addLog(
    LogLevel.warning,
    'SourceCatalog',
    '$stage / ${error.runtimeType} / ${error is DioException ? error.type.name : ''}',
  );
  if (error is SourceIssue) return '$stage：${error.message}';
  if (error is TimeoutException) return '$stage：连接超时，请检查网络后重试';
  if (error is SocketException) return '$stage：无法连接仓库，请检查网络或使用本地脚本';
  if (error is DioException) {
    if (CancelToken.isCancel(error)) return '$stage：已取消';
    final status = error.response?.statusCode;
    if (status == 404) return '$stage：找不到文件（404），请刷新漫画源列表或核对链接';
    if (status == 429) return '$stage：请求过于频繁（429），请稍后再试';
    if (status == 403) return '$stage：服务器拒绝访问（403），请稍后再试';
    if (status == 502 || status == 503 || status == 504) {
      return '$stage：仓库暂时无法响应（$status），请稍后重试';
    }
    if (status != null) return '$stage：服务器返回 $status，请稍后再试';
    if (_timeout(error)) return '$stage：连接超时，请检查网络后重试';
    if (error.type == DioExceptionType.badCertificate) {
      return '$stage：无法验证服务器证书';
    }
    return '$stage：无法连接仓库，请检查网络或使用本地脚本';
  }
  if (error is FileSystemException) return '$stage：无法读写文件，请检查存储空间和文件权限';
  if (error is ComicSourceParseException) {
    if (error.message.contains('需要最低应用版本')) return error.message;
    if (error.message.contains('与更新清单不符')) return '$stage：脚本与列表不一致，请刷新后重试';
    return '$stage：脚本解析失败，请更新客户端或向源维护者反馈';
  }
  return '$stage：操作失败，请记录源名称和客户端版本并反馈';
}

bool _timeout(DioException e) => const {
  DioExceptionType.connectionTimeout,
  DioExceptionType.receiveTimeout,
  DioExceptionType.sendTimeout,
}.contains(e.type);

Uri _http(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null ||
      !['https', 'http'].contains(uri.scheme) ||
      uri.host.isEmpty) {
    throw const SourceIssue('请输入完整的 HTTP 或 HTTPS 链接');
  }
  return uri;
}

class SourceEntry {
  final String key, name, version, url, description;
  SourceEntry(this.key, this.name, this.version, this.url, this.description);
}

class SourceCatalog {
  SourceCatalog({Dio? client})
    : _dio =
          client ??
          logDio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              sendTimeout: const Duration(seconds: 8),
              responseType: ResponseType.plain,
            ),
          );
  final Dio _dio;

  static String get indexUrl => '${kComicSourceRepositoryUrl}index.json';

  // Only the owner's default catalog can fall back to the same file and branch.
  static String? alternative(Uri uri) {
    const base =
        'https://raw.githubusercontent.com/ikura23/pica_configs/refs/heads/master/';
    if (!uri.toString().startsWith(base)) return null;
    final file = uri.toString().substring(base.length);
    if (!RegExp(r'^(index\.json|[\w.-]+\.js)$').hasMatch(file)) return null;
    return 'https://api.github.com/repos/ikura23/pica_configs/contents/$file?ref=master';
  }

  Future<String> _download(Uri uri, {CancelToken? cancel}) async {
    Future<String> get(String url, {bool api = false}) async {
      final res = await _dio.get<String>(
        url,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.plain,
          extra: const {'sourceCatalogRequest': true},
          headers: api ? {'Accept': 'application/vnd.github.raw+json'} : null,
        ),
      );
      final body = res.data;
      if (body == null || body.trim().isEmpty) {
        throw const SourceIssue('下载内容为空，请稍后重试');
      }
      if (body.trimLeft().startsWith('<')) {
        throw const SourceIssue('收到的是网页，请检查链接或网络登录状态');
      }
      return body;
    }

    try {
      return await get(uri.toString());
    } on DioException catch (e) {
      final fallback = alternative(uri);
      final status = e.response?.statusCode;
      final retry =
          _timeout(e) ||
          e.type == DioExceptionType.connectionError ||
          (e.type == DioExceptionType.unknown && e.error is SocketException) ||
          (status != null && status >= 500 && status < 600);
      if (fallback == null || !retry || cancel?.isCancelled == true) rethrow;
      return get(fallback, api: true);
    }
  }

  Future<List<SourceEntry>> entries([String? address]) async {
    final index = _http(address ?? indexUrl);
    if (index.path.toLowerCase().endsWith('.js')) {
      throw const SourceIssue('这是单个漫画源，请返回「添加漫画源」粘贴该链接');
    }
    final body = await _download(index);
    dynamic list;
    try {
      list = jsonDecode(body);
    } on FormatException {
      throw const SourceIssue('列表格式不正确，请填写 index.json 链接');
    }
    if (list is! List) throw const SourceIssue('需要漫画源列表（index.json）');
    final result = <SourceEntry>[];
    final seen = <String>{};
    for (final item in list) {
      if (item is! Map || item['key'] is! String || item['name'] is! String) {
        continue;
      }
      final key = (item['key'] as String).trim();
      final name = (item['name'] as String).trim();
      final direct = item['url']?.toString().trim() ?? '';
      final file = item['fileName']?.toString().trim() ?? '';
      final link = Uri.tryParse(direct);
      final hasLink =
          link != null &&
          ['http', 'https'].contains(link.scheme) &&
          link.host.isNotEmpty;
      final resolved = hasLink
          ? resolveComicSourceUrl(direct)
          : (file.isEmpty ? null : Uri.tryParse(file)?.toString());
      if (key.isEmpty || name.isEmpty || resolved == null) continue;
      final url = index.resolve(resolved);
      if ((url.scheme != 'http' && url.scheme != 'https') ||
          url.host.isEmpty || !seen.add(key)) {
        continue;
      }
      result.add(
        SourceEntry(
          key,
          name,
          item['version']?.toString() ?? '',
          url.toString(),
          item['description']?.toString() ?? '',
        ),
      );
    }
    if (list.isNotEmpty && result.isEmpty) {
      throw const SourceIssue('列表没有有效的漫画源，请检查仓库地址');
    }
    return result;
  }

  Future<SourceEntry> find(String key) async {
    return (await entries()).firstWhere(
      (entry) => entry.key == key,
      orElse: () => throw SourceIssue('列表中没有 $key，请刷新或联系维护者'),
    );
  }

  Future<({String text, String fileName})> script(
    String url, {
    CancelToken? cancel,
  }) async {
    if (url.trimLeft().startsWith('class ') || url.contains('extends ComicSource')) {
      throw const SourceIssue('粘贴的是脚本内容，请改用 .js 链接或从本地文件导入');
    }
    final uri = _http(url);
    if (uri.path.toLowerCase().endsWith('/index.json')) {
      throw const SourceIssue('这是列表地址，请在「漫画源列表」中填写，或直接粘贴 .js 链接');
    }
    if (uri.host == 'github.com' && uri.pathSegments.contains('blob')) {
      throw const SourceIssue('这是 GitHub 网页，请复制 Raw 原始文件链接');
    }
    final text = await _download(uri, cancel: cancel);
    if (text.trimLeft().startsWith('[') && text.contains('"fileName"')) {
      throw const SourceIssue('这是漫画源列表，请在「漫画源列表」中填写地址');
    }
    if (!RegExp(r'extends\s+ComicSource\b').hasMatch(text)) {
      throw const SourceIssue('内容不是漫画源脚本，请使用 .js 原始文件');
    }
    final last = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    final name = last.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
    return (
      text: text,
      fileName: name.isEmpty || name == '.' || name == '..'
          ? 'source.js'
          : name,
    );
  }
}
