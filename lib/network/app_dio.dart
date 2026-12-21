import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:dio_http2_adapter/dio_http2_adapter.dart';
import 'package:pica_comic/network/http_client.dart';
import '../base.dart';
import '../foundation/app.dart';

const Set<String> _kSensitiveHeaderKeys = {
  'authorization',
  'proxy-authorization',
  'cookie',
  'set-cookie',
  'x-api-key',
  'token',
};

const Set<String> _kSensitiveBodyKeys = {
  'password',
  'pwd',
  'pass',
  'token',
  'authorization',
  'cookie',
  'api_key',
  'apikey',
  'secret',
  'ipb_pass_hash',
  'igneous',
};

Map<String, dynamic> _sanitizeHeaders(Map<String, dynamic> rawHeaders) {
  final result = <String, dynamic>{};
  for (final entry in rawHeaders.entries) {
    final lower = entry.key.toLowerCase();
    if (_kSensitiveHeaderKeys.contains(lower)) {
      result[entry.key] = '<REDACTED>';
    } else {
      result[entry.key] = entry.value;
    }
  }
  return result;
}

String _sanitizeRequestData(String path, dynamic data) {
  if (data == null) return 'null';
  final lowerPath = path.toLowerCase();
  if (lowerPath.contains('login') ||
      lowerPath.contains('sign-in') ||
      lowerPath.contains('signin') ||
      lowerPath.contains('auth')) {
    return '<REDACTED_AUTH_BODY>';
  }
  if (data is Map) {
    final masked = <String, dynamic>{};
    for (final entry in data.entries) {
      final k = entry.key.toString().toLowerCase();
      if (_kSensitiveBodyKeys.any((s) => k.contains(s))) {
        masked[entry.key.toString()] = '<REDACTED>';
      } else {
        masked[entry.key.toString()] = entry.value;
      }
    }
    return masked.toString();
  }
  final text = data.toString();
  final lowerText = text.toLowerCase();
  if (_kSensitiveBodyKeys.any((s) => lowerText.contains(s))) {
    return '<REDACTED_SENSITIVE_DATA>';
  }
  return text.length > 512 ? '${text.substring(0, 512)}...' : text;
}

class MyLogInterceptor extends Interceptor {
  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final safeBody = _sanitizeRequestData(
      err.requestOptions.path,
      err.response?.data,
    );
    LogManager.addLog(LogLevel.error, "Network",
        "${err.requestOptions.method} ${err.requestOptions.path}\n$err\n$safeBody");
    switch(err.type) {
      case DioExceptionType.badResponse:
        var statusCode = err.response?.statusCode;
        if(statusCode != null){
          err = err.copyWith(message: "Invalid Status Code: $statusCode. "
              "${_getStatusCodeInfo(statusCode)}");
        }
      case DioExceptionType.connectionTimeout:
        err = err.copyWith(message: "Connection Timeout");
      case DioExceptionType.receiveTimeout:
        err = err.copyWith(message: "Receive Timeout: "
            "This indicates that the server is too busy to respond");
      case DioExceptionType.unknown:
        if(err.toString().contains("Connection terminated during handshake")) {
          err = err.copyWith(message: "Connection terminated during handshake: "
              "This may be caused by the firewall blocking the connection "
              "or your requests are too frequent.");
        } else if (err.toString().contains("Connection reset by peer")) {
          err = err.copyWith(message: "Connection reset by peer: "
              "The error is unrelated to app, please check your network.");
        }
      default: {}
    }
    handler.next(err);
  }

  static const errorMessages = <int, String>{
    400: "The Request is invalid.",
    401: "The Request is unauthorized.",
    403: "No permission to access the resource. Check your account or network.",
    404: "Not found.",
    429: "Too many requests. Please try again later.",
  };

  String _getStatusCodeInfo(int? statusCode){
    if(statusCode != null && statusCode >= 500) {
      return "This is server-side error, please try again later. "
          "Do not report this issue.";
    } else {
      return errorMessages[statusCode] ?? "";
    }
  }

  @override
  void onResponse(
      Response<dynamic> response, ResponseInterceptorHandler handler) {
    final success = response.statusCode != null && response.statusCode! < 400;
    if (!success || LogManager.verboseNetwork) {
      var headers = _sanitizeHeaders(
        response.headers.map.map((key, value) => MapEntry(
            key.toLowerCase(),
            value.length == 1 ? value.first : value.toString())),
      );
      String content;
      if(response.data is List<int>) {
        try {
          content = utf8.decode(response.data, allowMalformed: false);
        }
        catch(e) {
          content = "<Bytes>\nlength:${response.data.length}";
        }
      } else {
        content = response.data.toString();
      }
      content = _sanitizeRequestData(response.realUri.path, content);
      LogManager.addLog(
          success ? LogLevel.info : LogLevel.error,
          "Network",
          "Response ${response.realUri.toString()} ${response.statusCode}\n"
              "headers:\n$headers\n$content");
    }
    handler.next(response);
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (options.extra['sourceCatalogRequest'] == true) {
      handler.next(options);
      return;
    }
    options.connectTimeout ??= const Duration(seconds: 15);
    options.receiveTimeout ??= const Duration(seconds: 15);
    options.sendTimeout ??= const Duration(seconds: 15);
    handler.next(options);
  }
}

class AppHttpAdapter implements HttpClientAdapter{
  HttpClientAdapter? adapter;
  int _adapterProxyEpoch = -1;

  final bool http2;

  AppHttpAdapter(this.http2);

  static Future<HttpClientAdapter> createAdapter(bool http2) async{
    return http2 ? Http2Adapter(ConnectionManager(
      idleTimeout: const Duration(seconds: 15),
      onClientCreate: (_, config) {
        final uri = proxyHttpOverrides?.proxyUri;
        if (uri != null && appdata.settings[58] != "1") {
          config.proxy = uri;
        }
      },
    ),) : IOHttpClientAdapter();
  }

  @override
  void close({bool force = false}) {
    adapter?.close(force: force);
  }


  /// 直接使用ip访问绕过sni
  bool changeHost(RequestOptions options){
    var config = const JsonDecoder().convert(File("${App.dataPath}/rule.json").readAsStringSync());
    if((config["sni"] ?? []).contains(options.uri.host) && (config["rule"] ?? {})[options.uri.host] != null) {
      options.path = options.path.replaceFirst(
          options.uri.host, config["rule"][options.uri.host]!);
      return true;
    }
    return false;
  }

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async{
    if (adapter != null && _adapterProxyEpoch != proxyEpoch) {
      adapter!.close(force: true);
      adapter = null;
    }
    if (adapter == null) {
      adapter = await createAdapter(http2);
      _adapterProxyEpoch = proxyEpoch;
    }
    int retry = 0;
    while(true){
      try{
        var res = await fetchOnce(o, requestStream, cancelFuture);
        return res;
      }
      catch(e){
        // The catalog already retries transient failures against its own alternate endpoint.
        if (o.extra['sourceCatalogRequest'] == true) rethrow;
        if(e is DioException) {
          if(e.response?.statusCode != null) {
            var code = e.response!.statusCode!;
            if(code >= 400 && code < 500) {
              rethrow;
            }
          }
        }
        LogManager.addLog(LogLevel.error, "Network",
            "${o.method} ${o.path}\n$e\nRetrying...");
        retry++;
        if(retry == 2){
          rethrow;
        }
        await Future.delayed(const Duration(seconds: 1));
      }
    }
  }

  Future<ResponseBody> fetchOnce(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async{
    var options = o.copyWith();
    if (LogManager.verboseNetwork) {
      final safeHeaders = _sanitizeHeaders(options.headers);
      final safeData = _sanitizeRequestData(options.path, options.data);
      LogManager.addLog(LogLevel.info, "Network",
          "${options.method} ${options.path}\nheaders:\n$safeHeaders\ndata:$safeData");
    }
    if(appdata.settings[58] == "0"){
      return checkCookie(await adapter!.fetch(options, requestStream, cancelFuture));
    }
    if(!changeHost(options)){
      return checkCookie(await adapter!.fetch(options, requestStream, cancelFuture));
    }
    if(options.headers["host"] == null && options.headers["Host"] == null){
      options.headers["host"] = options.uri.host;
    }
    options.followRedirects = false;
    var res = await adapter!.fetch(options, requestStream, cancelFuture);
    const maxRedirects = 5;
    var redirectCount = 0;
    var currentUri = o.uri;
    int effectivePort(Uri u) =>
        u.hasPort ? u.port : (u.scheme.toLowerCase() == 'https' ? 443 : 80);
    while (res.statusCode > 300 &&
        res.statusCode < 400 &&
        redirectCount < maxRedirects) {
      final locations = res.headers["location"] ?? res.headers["Location"];
      if (locations == null || locations.isEmpty) {
        break;
      }
      final rawLocation = locations.first.trim();
      if (rawLocation.isEmpty) {
        break;
      }
      final parsedLocation = Uri.tryParse(rawLocation);
      if (parsedLocation == null) {
        break;
      }
      final nextUri = currentUri.resolveUri(parsedLocation);
      if (nextUri.scheme != 'http' && nextUri.scheme != 'https') {
        break;
      }
      redirectCount++;
      final isCrossOrigin =
          nextUri.scheme.toLowerCase() != currentUri.scheme.toLowerCase() ||
              nextUri.host.toLowerCase() != currentUri.host.toLowerCase() ||
              effectivePort(nextUri) != effectivePort(currentUri);
      if (isCrossOrigin) {
        options.headers.removeWhere((k, _) {
          final lower = k.toLowerCase();
          return lower == 'host' ||
              lower == 'cookie' ||
              lower == 'authorization';
        });
      }
      options.path = nextUri.toString();
      options.queryParameters = <String, dynamic>{};
      final hostHeader =
          nextUri.hasPort ? '${nextUri.host}:${nextUri.port}' : nextUri.host;
      if (changeHost(options) || isCrossOrigin) {
        options.headers["host"] = hostHeader;
      }
      currentUri = nextUri;
      res = await adapter!.fetch(options, requestStream, cancelFuture);
    }
    return checkCookie(res);
  }

  /// 检查cookie是否合法, 去除无效cookie
  ResponseBody checkCookie(ResponseBody res){
    if(res.headers["set-cookie"] == null){
      return res;
    }

    var cookies = <String>[];

    var invalid = <String>[];

    for(var cookie in res.headers["set-cookie"]!){
      try{
        Cookie.fromSetCookieValue(cookie);
        cookies.add(cookie);
      }
      catch(e){
       invalid.add(cookie);
      }
    }

    if(cookies.isNotEmpty){
      res.headers["set-cookie"] = cookies;
    }
    else{
      res.headers.remove("set-cookie");
    }

    if(invalid.isNotEmpty){
      res.headers["invalid-cookie"] = invalid;
    }

    return res;
  }
}

Dio logDio([BaseOptions? options, bool http2 = false]) {
  var dio = Dio(options)..interceptors.add(MyLogInterceptor());
  dio.httpClientAdapter = AppHttpAdapter(http2);
  return dio;
}


