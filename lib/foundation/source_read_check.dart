part of 'source_health_manager.dart';

enum _ReadFailureKind {
  loginRequired,
  restricted,
  rateLimited,
  tls,
  connectionRefused,
  dns,
  timeout,
  upstreamServer,
  httpClient,
  unknown,
}

class _ReadFailure {
  const _ReadFailure(this.kind, {this.statusCode});

  final _ReadFailureKind kind;
  final int? statusCode;
}

/// Runs only when a user requests a deep check. No login, favorites or reading
/// history calls. Uses the reader's normal cache and image processing.
class _SourceReadCheck {
  final ComicSource source;
  _SourceReadCheck(this.source);

  static const limit = Duration(seconds: 20);
  final checks = {
    for (final d in SourceCheckDimension.values)
      d: SourceCheckItemState.untested,
  };
  bool usedSearch = false;

  Future<List<BaseComic>> _home() async {
    if (source.explorePages.isEmpty) return [];
    final page = source.explorePages.first;
    if (page.loadPage != null) return (await page.loadPage!(1)).data;
    if (page.loadMultiPart != null) {
      return (await page.loadMultiPart!()).data
          .expand((e) => e.comics)
          .toList();
    }
    if (page.loadMixed != null) {
      final items = (await page.loadMixed!(1)).data;
      return [
        for (final item in items)
          if (item is ExplorePagePart)
            ...item.comics
          else if (item is List)
            ...item.whereType<BaseComic>(),
      ];
    }
    if (source.key == 'hitomi' && !source.isBuiltIn) {
      final result = await JsEngine().runCode(
        "ComicSource.sources.hitomi.explore[0].load(1,'index','-all')",
      );
      return [
        for (final item in result['comics'])
          CustomComic.fromJson(item, source.key),
      ];
    }
    return [];
  }

  Future<BaseComic> _firstBook() async {
    bool usable(BaseComic c) => c.id.isNotEmpty && c.title.trim().isNotEmpty;
    final search = source.searchPageData;
    try {
      final items = await _home();
      for (final item in items) {
        if (usable(item)) return item;
      }
    } catch (error) {
      if (_restricted(error) || search?.loadPage == null) rethrow;
    }
    if (search?.loadPage == null) throw const FormatException('empty list');
    usedSearch = true;
    final options =
        search!.searchOptions?.map((o) => o.defaultValue).toList() ?? [];
    final results = (await search.loadPage!('love', 1, options)).data;
    return results.firstWhere(
      usable,
      orElse: () => throw const FormatException('empty list'),
    );
  }

  Future<void> _image(String id, String? ep, String url) async {
    final image = await ImageManager()
        .getCustomImage(url, id, ep ?? id, source.key)
        .last;
    final bytes = image.data ?? await image.getFile().readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 2);
    try {
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  }

  static String _safeErrorText(Object error) {
    var text = error.toString();
    if (error is DioException && error.error != null) {
      text = '$text ${error.error}';
    }
    if (text.length > 4096) text = text.substring(0, 4096);
    // 仅用于分类，先移除 URL，避免路径或查询参数里的数字参与匹配，
    // 同时后续消息也不会回显这些内容。
    return text.replaceAll(RegExp(r'https?://\S+', caseSensitive: false), ' ');
  }

  static int? _statusCode(Object error, String text) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code != null && code >= 400 && code <= 599) return code;
    }
    try {
      final dynamic value = error;
      final dynamic status = value.statusCode;
      if (status is int && status >= 400 && status <= 599) return status;
    } catch (_) {}
    try {
      final dynamic value = error;
      final dynamic response = value.response;
      if (response != null) {
        final dynamic status = response.statusCode;
        if (status is int && status >= 400 && status <= 599) return status;
      }
    } catch (_) {}
    for (final pattern in [
      RegExp(
        r'\bhttp\b\s*[:：=#/-]?\s*([45]\d\d)\b',
        caseSensitive: false,
      ),
      RegExp(
        r'\b(?:status\s*code|statuscode|status|error\s*code)\b\s*[:：=#]?\s*([45]\d\d)\b',
        caseSensitive: false,
      ),
      RegExp(
        r'\bcode\b\s*[:：=#]\s*([45]\d\d)\b',
        caseSensitive: false,
      ),
      RegExp(r'(?:状态码|响应码|错误码)\s*[:：=#]?\s*([45]\d\d)\b'),
      RegExp(
        r'(?:^|[\s(\[])([45]\d\d)\s+(?:unauthorized|forbidden|too many requests|bad request|not found|request timeout|bad gateway|internal server error|service unavailable|gateway timeout)\b',
        caseSensitive: false,
      ),
    ]) {
      final match = pattern.firstMatch(text);
      if (match != null) return int.parse(match.group(1)!);
    }
    return null;
  }

  static _ReadFailureKind? _socketFailure(Object error) {
    SocketException? socket;
    if (error is SocketException) socket = error;
    if (error is DioException && error.error is SocketException) {
      socket = error.error as SocketException;
    }
    if (socket == null) return null;
    final code = socket.osError?.errorCode;
    final detail = '${socket.message} ${socket.osError?.message ?? ''}';
    if (code == 1225 ||
        code == 10061 ||
        RegExp(
          r'connection refused|拒绝网络连接|连接被拒绝|actively refused|econnrefused',
          caseSensitive: false,
        ).hasMatch(detail)) {
      return _ReadFailureKind.connectionRefused;
    }
    if (code == 11001 ||
        code == 11002 ||
        code == 11003 ||
        code == 11004 ||
        RegExp(
          r'failed host lookup|no address associated|nodename nor servname|getaddrinfo|name or service not known|temporary failure in name resolution|域名解析|无法解析',
          caseSensitive: false,
        ).hasMatch(detail)) {
      return _ReadFailureKind.dns;
    }
    return null;
  }

  static _ReadFailure _diagnose(Object error) {
    final text = _safeErrorText(error);
    final status = _statusCode(error, text);

    if (status == 401) {
      return const _ReadFailure(
        _ReadFailureKind.loginRequired,
        statusCode: 401,
      );
    }
    if (status == 429) {
      return const _ReadFailure(_ReadFailureKind.rateLimited, statusCode: 429);
    }
    if (status == 403) {
      return const _ReadFailure(_ReadFailureKind.restricted, statusCode: 403);
    }
    if (status != null && status >= 500) {
      return _ReadFailure(_ReadFailureKind.upstreamServer, statusCode: status);
    }
    if (status != null && status >= 400) {
      return _ReadFailure(_ReadFailureKind.httpClient, statusCode: status);
    }

    if (RegExp(
      r'登录|登入|login required|not logged in|please log ?in|\blogin\b|\blogged\b',
      caseSensitive: false,
    ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.loginRequired);
    }
    if (RegExp(
      r'too many requests|rate limit|请求过于频繁|限流|操作频繁',
      caseSensitive: false,
    ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.rateLimited);
    }
    if (RegExp(
      r'安全验证|验证后|captcha|cloudflare|access denied|forbidden|访问受限|访问被拒绝',
      caseSensitive: false,
    ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.restricted);
    }

    final inner = error is DioException ? error.error : null;
    if (error is TlsException ||
        error is HandshakeException ||
        inner is TlsException ||
        inner is HandshakeException ||
        (error is DioException &&
            error.type == DioExceptionType.badCertificate) ||
        RegExp(
          r'handshake|tls|ssl|certificate|证书|握手失败|握手|wrong_version_number|certificate_verify_failed|bad certificate',
          caseSensitive: false,
        ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.tls);
    }
    if (error is TimeoutException ||
        (error is DioException &&
            (error.type == DioExceptionType.connectionTimeout ||
                error.type == DioExceptionType.sendTimeout ||
                error.type == DioExceptionType.receiveTimeout)) ||
        RegExp(
          r'timed?\s*out|timeout|超时|deadline exceeded',
          caseSensitive: false,
        ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.timeout);
    }
    final socketFailure = _socketFailure(error);
    if (socketFailure != null) return _ReadFailure(socketFailure);
    if (RegExp(
      r'connection refused|拒绝网络连接|连接被拒绝|actively refused|econnrefused|errno\s*=\s*(?:1225|10061)\b',
      caseSensitive: false,
    ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.connectionRefused);
    }
    if (RegExp(
      r'failed host lookup|no address associated|nodename nor servname|getaddrinfo|name or service not known|temporary failure in name resolution|域名解析|无法解析主机',
      caseSensitive: false,
    ).hasMatch(text)) {
      return const _ReadFailure(_ReadFailureKind.dns);
    }
    return const _ReadFailure(_ReadFailureKind.unknown);
  }

  static bool _restricted(Object error) {
    final kind = _diagnose(error).kind;
    return kind == _ReadFailureKind.loginRequired ||
        kind == _ReadFailureKind.restricted ||
        kind == _ReadFailureKind.rateLimited;
  }

  static String _failureReason(_ReadFailure failure) {
    switch (failure.kind) {
      case _ReadFailureKind.timeout:
        return '超时';
      case _ReadFailureKind.tls:
        return '安全连接失败（TLS握手失败）';
      case _ReadFailureKind.connectionRefused:
        return '连接被拒绝';
      case _ReadFailureKind.dns:
        return '域名解析失败';
      case _ReadFailureKind.upstreamServer:
        return '上游服务异常（${failure.statusCode}）';
      case _ReadFailureKind.httpClient:
        return '失败（${failure.statusCode}）';
      default:
        return '失败';
    }
  }

  SourceHealthStatus _result(SourceHealthState state, String message) =>
      SourceHealthStatus(
        sourceKey: source.key,
        sourceName: source.name,
        state: state,
        message: message,
        checkedAt: DateTime.now(),
        checks: Map.unmodifiable(checks),
      );

  Future<SourceHealthStatus> run() async {
    if (source.loadComicInfo == null ||
        source.loadComicPages == null ||
        (source.explorePages.isEmpty &&
            source.searchPageData?.loadPage == null)) {
      return _result(SourceHealthState.unknown, '这个源暂不支持自动试读，请手动打开一本书。');
    }
    var stage = SourceCheckDimension.listOrSearch;
    var label = '列表';
    try {
      final book = await _firstBook().timeout(limit);
      checks[SourceCheckDimension.connectivity] = SourceCheckItemState.pass;
      checks[stage] = SourceCheckItemState.pass;
      stage = SourceCheckDimension.detail;
      label = '详情';
      final info = (await source.loadComicInfo!(book.id).timeout(limit)).data;
      if (info.title.trim().isEmpty) throw const FormatException('empty title');
      final ep = info.chapters?.ids.firstOrNull;
      label = '章节';
      final pages = (await source.loadComicPages!(book.id, ep).timeout(
        limit,
      )).data;
      if (pages.isEmpty || pages.first.trim().isEmpty) {
        throw const FormatException('no pages');
      }
      checks[stage] = SourceCheckItemState.pass;
      stage = SourceCheckDimension.image;
      label = '第一页';
      await _image(book.id, ep, pages.first).timeout(limit);
      checks[stage] = SourceCheckItemState.pass;
      return _result(
        SourceHealthState.healthy,
        usedSearch ? '通过搜索打开了第一页，首页未验证。' : '已从首页打开一本书，第一页可以显示。',
      );
    } catch (error) {
      final failure = _diagnose(error);
      final restricted =
          failure.kind == _ReadFailureKind.loginRequired ||
          failure.kind == _ReadFailureKind.restricted ||
          failure.kind == _ReadFailureKind.rateLimited;
      checks[stage] = restricted
          ? SourceCheckItemState.warnChallenge
          : SourceCheckItemState.fail;
      if (failure.kind == _ReadFailureKind.loginRequired) {
        return _result(SourceHealthState.unknown, '请先登录这个漫画源，再试读。');
      }
      if (failure.kind == _ReadFailureKind.rateLimited) {
        final code =
            failure.statusCode == null ? '' : '（${failure.statusCode}）';
        return _result(
          SourceHealthState.unknown,
          '请求过于频繁$code，请稍后再试。',
        );
      }
      if (failure.kind == _ReadFailureKind.restricted) {
        final code =
            failure.statusCode == null ? '' : '（${failure.statusCode}）';
        return _result(
          SourceHealthState.unknown,
          '访问受限$code，请检查网站提示或稍后再试。',
        );
      }
      final reason = _failureReason(failure);
      return _result(
        SourceHealthState.unhealthy,
        stage == SourceCheckDimension.listOrSearch
            ? '加载列表$reason，请稍后重试。'
            : '本次加载$label$reason，请换一本书或稍后重试。',
      );
    }
  }
}
