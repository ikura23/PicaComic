import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/utils/extensions.dart';
import '../base.dart';
import '../foundation/app.dart';

/// 解析代理字符串（自动剥离误填的 http:// 或 https:// 前缀，并分离 user:pass@ 认证信息）。
class ParsedProxyConfig {
  const ParsedProxyConfig({
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  final String host;
  final int port;
  final String? username;
  final String? password;

  String get hostPort => '$host:$port';
  String get findProxyDirective => 'PROXY $host:$port;';
  bool get hasCredentials =>
      username != null && username!.isNotEmpty && password != null;
}

ParsedProxyConfig? parseManualProxyConfig(String? raw) {
  if (raw == null) return null;
  var cleaned = raw.trim();
  if (cleaned.isEmpty || cleaned == '0' || cleaned == 'direct' || cleaned == 'system') {
    return null;
  }
  cleaned = cleaned.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
  if (cleaned.endsWith('/')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  if (cleaned.isEmpty) return null;

  String? username;
  String? password;
  var hostPart = cleaned;
  final atIdx = cleaned.lastIndexOf('@');
  if (atIdx != -1) {
    final cred = cleaned.substring(0, atIdx);
    hostPart = cleaned.substring(atIdx + 1);
    final colonIdx = cred.indexOf(':');
    if (colonIdx != -1) {
      username = cred.substring(0, colonIdx);
      password = cred.substring(colonIdx + 1);
    } else {
      username = cred;
      password = '';
    }
  }

  final lastColon = hostPart.lastIndexOf(':');
  if (lastColon <= 0 || lastColon == hostPart.length - 1) {
    return null;
  }
  final host = hostPart.substring(0, lastColon).trim();
  final port = int.tryParse(hostPart.substring(lastColon + 1).trim());
  if (host.isEmpty || port == null || port <= 0 || port > 65535) {
    return null;
  }
  return ParsedProxyConfig(
    host: host,
    port: port,
    username: username,
    password: password,
  );
}

///获取系统设置中的代理, 仅windows,安卓有效
Future<String?> getProxy() async {
  if (appdata.settings[58] == "1") {
    final file = File("${App.dataPath}/rule.json");
    if (file.existsSync()) {
      var json = const JsonDecoder().convert(file.readAsStringSync());
      return "${InternetAddress.loopbackIPv4.address}:${json["port"]}";
    }
  }

  // 手动设置的代理（同时兼容 direct / "" 为直连，system / "0" 为系统代理）
  final rawSetting = appdata.settings[8].removeAllBlank;
  if (rawSetting.isEmpty || rawSetting == "direct") return null;
  if (rawSetting != "0" && rawSetting != "system") return rawSetting;
  // 对于安卓/Windows, 获取系统代理

  String res;
  if (!App.isLinux) {
    const channel = MethodChannel("com.github.pacalini.pica_comic/proxy");
    try {
      res = await channel.invokeMethod("getProxy");
    } catch (e) {
      return null;
    }
  } else {
    res = "No Proxy";
  }
  if (res == "No Proxy") return null;
  //windows上部分代理工具会将代理设置为http=127.0.0.1:8888;https=127.0.0.1:8888;ftp=127.0.0.1:7890的形式
  if (res.contains("https")) {
    var proxies = res.split(";");
    for (String proxy in proxies) {
      proxy = proxy.removeAllBlank;
      if (proxy.startsWith('https=')) {
        return proxy.substring(6);
      }
    }
  }
  final RegExp regex = RegExp(
    r'^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}:\d+$',
    caseSensitive: false,
    multiLine: false,
  );
  if (!regex.hasMatch(res)) {
    return null;
  }

  return res;
}

ProxyHttpOverrides? proxyHttpOverrides;

/// 全局代理变更版本号，用于通知单例 AppHttpAdapter 立即关闭旧连接并重建适配器。
int proxyEpoch = 0;

/// 可选的直连绕过判断（例如国内开梯子时让禁漫 API/图床按直连结果自动绕过梯子，避免耗流量与脏 IP 503）。
bool Function(Uri uri)? proxyBypassPredicate;

///获取代理设置并应用
Future<void> setNetworkProxy() async {
  var rawProxy = await getProxy();
  final parsed = parseManualProxyConfig(rawProxy);
  final proxyDirective = parsed != null
      ? parsed.findProxyDirective
      : (rawProxy != null && rawProxy.trim().isNotEmpty
          ? "PROXY ${rawProxy.trim()};"
          : null);

  if (proxyHttpOverrides == null) {
    proxyHttpOverrides = ProxyHttpOverrides(proxyDirective, parsed: parsed);
    HttpOverrides.global = proxyHttpOverrides;
    proxyEpoch++;
    Log.info("Network", "Set Proxy $proxyDirective (epoch=$proxyEpoch)");
  } else if (proxyHttpOverrides!.proxy != proxyDirective ||
      proxyHttpOverrides!.parsed?.username != parsed?.username ||
      proxyHttpOverrides!.parsed?.password != parsed?.password) {
    proxyHttpOverrides!.proxy = proxyDirective;
    proxyHttpOverrides!.parsed = parsed;
    HttpOverrides.global = proxyHttpOverrides;
    proxyEpoch++;
    Log.info("Network", "Set Proxy $proxyDirective (epoch=$proxyEpoch)");
  }
}

void setProxy(String? rawProxy) {
  final parsed = parseManualProxyConfig(rawProxy);
  final proxyDirective = parsed != null
      ? parsed.findProxyDirective
      : (rawProxy != null && rawProxy.trim().isNotEmpty
          ? "PROXY ${rawProxy.trim()};"
          : null);
  proxyHttpOverrides = ProxyHttpOverrides(proxyDirective, parsed: parsed);
  HttpOverrides.global = proxyHttpOverrides;
  proxyEpoch++;
}

class ProxyHttpOverrides extends HttpOverrides {
  String? proxy;
  ParsedProxyConfig? parsed;
  ProxyHttpOverrides(this.proxy, {this.parsed});

  String? get proxyStr =>
      parsed?.hostPort ??
      proxy?.replaceAll("PROXY", "").replaceAll(" ", "").replaceAll(";", "");

  Uri? get proxyUri {
    final cfg = parsed;
    if (cfg != null) {
      return Uri(
        scheme: 'http',
        host: cfg.host,
        port: cfg.port,
        userInfo: cfg.hasCredentials ? '${cfg.username}:${cfg.password}' : null,
      );
    }
    final str = proxyStr;
    if (str == null || str.isEmpty) return null;
    return Uri.tryParse('http://$str');
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionTimeout = const Duration(seconds: 5);
    final cfg = parsed;
    if (cfg != null && cfg.hasCredentials) {
      client.addProxyCredentials(
        cfg.host,
        cfg.port,
        '',
        HttpClientBasicCredentials(cfg.username!, cfg.password!),
      );
    }
    client.findProxy = (uri) {
      if (proxyBypassPredicate != null && proxyBypassPredicate!(uri)) {
        return "DIRECT";
      }
      return proxy ?? "DIRECT";
    };
    client.idleTimeout = const Duration(seconds: 100);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) {
      if (appdata.settings[106] == "1") return true;
      if (host.contains("cdn")) return true;
      final ipv4RegExp = RegExp(
          r'^((25[0-5]|2[0-4]\d|[0-1]?\d?\d)(\.(25[0-5]|2[0-4]\d|[0-1]?\d?\d)){3})$');
      if (ipv4RegExp.hasMatch(host)) {
        // 允许ip访问
        return true;
      }
      return false;
    };
    return client;
  }
}
