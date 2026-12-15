import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pointycastle/export.dart' as pc;

/// 单个漫画源的健康状态枚举。
enum SourceHealthState {
  unknown,
  healthy,
  autoFixed,
  unhealthy,
}

/// 按需深度业务检查的维度：连通 / 列表或搜索 / 详情 / 首图。
enum SourceCheckDimension {
  connectivity,
  listOrSearch,
  detail,
  image,
}

/// 单个深度检查维度的结果状态。
enum SourceCheckItemState {
  pass,
  warnChallenge,
  fail,
  untested,
}

/// 单个漫画源的最新体检结果，供漫画源管理页展示红绿灯与延迟。
class SourceHealthStatus {
  const SourceHealthStatus({
    required this.sourceKey,
    required this.sourceName,
    required this.state,
    this.latencyMs,
    this.message = '',
    this.checkedAt,
    this.checks = const {},
  });

  final String sourceKey;
  final String sourceName;
  final SourceHealthState state;
  final int? latencyMs;
  final String message;
  final DateTime? checkedAt;
  final Map<SourceCheckDimension, SourceCheckItemState> checks;
}

/// 一次自动巡检或手动体检的汇总报告。
class SourceHealthReport {
  const SourceHealthReport({
    required this.updatedScripts,
    required this.switchedShunts,
    required this.statuses,
    this.skippedByCooldown = false,
  });

  final List<String> updatedScripts;
  final List<String> switchedShunts;
  final Map<String, SourceHealthStatus> statuses;
  final bool skippedByCooldown;

  bool get hasAutoFix => updatedScripts.isNotEmpty || switchedShunts.isNotEmpty;

  String buildSummaryToast() {
    final parts = <String>[];
    if (updatedScripts.isNotEmpty) {
      parts.add('已自动更新 ${updatedScripts.length} 个漫画源脚本');
    }
    if (switchedShunts.isNotEmpty) {
      parts.add(switchedShunts.join('；'));
    }
    return parts.join('，');
  }
}

/// 开软件自动检测漫画源 + 安全静默热更新脚本 + 点开 JM 按需抢跑选最优分流/图床引擎。
class SourceHealthManager {
  SourceHealthManager._() {
    proxyBypassPredicate = shouldBypassProxyForUri;
  }

  static final SourceHealthManager instance = SourceHealthManager._();

  /// 自动巡检冷却时间（6 小时内不重复打扰，手动点“立即体检”不受此限）。
  static const Duration autoCheckCooldown = Duration(hours: 6);

  /// JM 按需抢跑冷却（同一会话 30 分钟内无需重复测速）。
  static const Duration jmOnDemandCooldown = Duration(minutes: 30);

  /// 持久化的 JM 优选结果有效期（30 分钟）。
  static const Duration jmCacheValidity = Duration(minutes: 30);

  /// 禁漫历史保底候选 API 域名池（按裸连直连优先探测）。
  static const List<String> fallbackJmApiDomains = [
    'www.cdntwice.org',
    'www.cdnsha.org',
    'www.cdnaspa.cc',
    'www.cdnntr.cc',
  ];

  /// 禁漫图床 CDN 候选池（对应 imageStream 1 / 2 / 3）。
  static const List<String> jmImageHosts = [
    'cdn-msp.jmapinodeudzn.net',
    'cdn-msp2.jmapinodeudzn.net',
    'cdn-msp3.jmapinodeudzn.net',
  ];

  static const _jmDomainSecret = 'diosfjckwpqpdfjkvnqQjsik';
  static const _jmServerListBase =
      'https://rup4a04-c02.tos-cn-hongkong.bytepluses.com/';

  final ValueNotifier<Map<String, SourceHealthStatus>> statuses =
      ValueNotifier<Map<String, SourceHealthStatus>>(const {});
  final ValueNotifier<bool> isChecking = ValueNotifier<bool>(false);

  bool autoCheckEnabled = true;
  bool autoUpdateScripts = true;
  bool autoSwitchShunt = true;
  DateTime? _lastAutoCheckAt;
  bool _prefsLoaded = false;

  /// 运行时记录的禁漫最快 API 域名、所有实测真活域名列表、图床域名与生效通道（true=绕过代理直连，false=走当前代理）。
  String? preferredJmApiDomain;
  List<String> healthyJmApiDomains = const [];
  String? preferredJmImageHost;
  bool jmUseDirect = true;
  final Set<String> _knownJmApiHosts = Set<String>.from(fallbackJmApiDomains);
  DateTime? _lastJmCheckAt;
  int? _jmCheckedAtMs;
  String? _jmProxyFingerprint;
  int _lastJmProxyEpoch = -1;
  Future<SourceHealthStatus>? _jmInFlight;

  File get _stateFile => File('${App.dataPath}/source_health_state.json');

  /// 判断一个请求 URL 是否属于禁漫 API 域名（排除域名列表与图床域名本身）。
  bool isJmApiUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty || host.contains('bytepluses.com')) return false;
    if (isJmImageUrl(rawUrl)) return false;
    if (_knownJmApiHosts.contains(host)) return true;
    return host.contains('cdnutc.') ||
        host.contains('cdngwc.') ||
        host.contains('cdntwice.') ||
        host.contains('cdnsha.') ||
        host.contains('cdnaspa.') ||
        host.contains('cdnntr.') ||
        host.contains('jmapi');
  }

  /// 判断一个请求 URL 是否属于禁漫图床 CDN 域名。
  bool isJmImageUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (jmImageHosts.contains(host)) return true;
    return host.contains('jmapinode') || host.startsWith('cdn-msp');
  }

  /// 供全局 ProxyHttpOverrides 判断该请求是否应绕过代理直连（确保图床与 API 通道 100% 同步）。
  bool shouldBypassProxyForUri(Uri uri) {
    if (!jmUseDirect) return false;
    final url = uri.toString();
    return isJmApiUrl(url) || isJmImageUrl(url);
  }

  /// 将发往任意禁漫 API 域名或图床的 URL 透明改写为已测出的最快活域名。
  String rewriteJmUrlIfNeeded(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return rawUrl;
    final host = uri.host.toLowerCase();
    if (isJmImageUrl(rawUrl)) {
      if (preferredJmImageHost != null && host != preferredJmImageHost) {
        return uri.replace(host: preferredJmImageHost).toString();
      }
      return rawUrl;
    }
    if (preferredJmApiDomain != null &&
        isJmApiUrl(rawUrl) &&
        host != preferredJmApiDomain) {
      return uri.replace(host: preferredJmApiDomain).toString();
    }
    return rawUrl;
  }

  Future<void> _loadPrefs() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      if (_stateFile.existsSync()) {
        final decoded = jsonDecode(_stateFile.readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          autoCheckEnabled = decoded['autoCheckEnabled'] as bool? ?? true;
          autoUpdateScripts = decoded['autoUpdateScripts'] as bool? ?? true;
          autoSwitchShunt = decoded['autoSwitchShunt'] as bool? ?? true;
          final ts = decoded['lastAutoCheckMs'] as int?;
          if (ts != null) {
            _lastAutoCheckAt = DateTime.fromMillisecondsSinceEpoch(ts);
          }
          final checkedMs = decoded['checkedAtMs'] as int?;
          if (checkedMs != null) {
            final checkedAt =
                DateTime.fromMillisecondsSinceEpoch(checkedMs);
            final valid =
                DateTime.now().difference(checkedAt) <= jmCacheValidity;
            if (valid) {
              _lastJmCheckAt = checkedAt;
              _jmCheckedAtMs = checkedMs;
              final preferredApi =
                  decoded['preferredJmApiDomain'] as String?;
              if (preferredApi != null && preferredApi.isNotEmpty) {
                preferredJmApiDomain = preferredApi;
                _knownJmApiHosts.add(preferredApi.toLowerCase());
              }
              final healthy = decoded['healthyJmApiDomains'];
              if (healthy is List) {
                final hosts = healthy
                    .map((e) => e.toString().trim().toLowerCase())
                    .where((e) => e.isNotEmpty)
                    .toList();
                healthyJmApiDomains = hosts;
                _knownJmApiHosts.addAll(hosts);
              }
              final preferredImg =
                  decoded['preferredJmImageHost'] as String?;
              if (preferredImg != null && preferredImg.isNotEmpty) {
                preferredJmImageHost = preferredImg;
              }
              jmUseDirect = decoded['jmUseDirect'] as bool? ?? true;
              _jmProxyFingerprint =
                  decoded['proxyFingerprint'] as String?;
              _lastJmProxyEpoch = proxyEpoch;
            } else {
              _jmCheckedAtMs = null;
            }
          }
        }
      }
    } catch (_) {}
  }

  Future<void> savePrefs({
    bool? enabled,
    bool? updateScripts,
    bool? switchShunt,
  }) async {
    await _loadPrefs();
    if (enabled != null) autoCheckEnabled = enabled;
    if (updateScripts != null) autoUpdateScripts = updateScripts;
    if (switchShunt != null) autoSwitchShunt = switchShunt;
    _persistStateSync();
  }

  void _persistStateSync() {
    try {
      final payload = {
        'autoCheckEnabled': autoCheckEnabled,
        'autoUpdateScripts': autoUpdateScripts,
        'autoSwitchShunt': autoSwitchShunt,
        'lastAutoCheckMs': _lastAutoCheckAt?.millisecondsSinceEpoch,
        'preferredJmApiDomain': preferredJmApiDomain,
        'healthyJmApiDomains': healthyJmApiDomains,
        'preferredJmImageHost': preferredJmImageHost,
        'jmUseDirect': jmUseDirect,
        'proxyFingerprint': _jmProxyFingerprint ?? _currentProxyFingerprint(),
        'checkedAtMs': _jmCheckedAtMs,
      };
      _stateFile.writeAsStringSync(jsonEncode(payload));
    } catch (_) {}
  }

  /// 当前代理配置指纹，用于判断持久化的 JM 优选结果是否仍然适用。
  String _currentProxyFingerprint() {
    final overrides = proxyHttpOverrides;
    final proxyStr = overrides?.proxyStr ?? '';
    final user = overrides?.parsed?.username ?? '';
    return '${proxyStr.isEmpty ? 'direct' : proxyStr}|$user';
  }

  /// App 冷启动后延迟 2 秒调用，满足 6 小时冷却时在后台静默运行。
  /// 注意：开机巡检默认跳过禁漫（JM），改为用户点开禁漫在线漫画时再按需自动跑，避免无谓触发风控。
  Future<SourceHealthReport?> runStartupCheck({
    void Function(String message)? onAutoFixMessage,
  }) async {
    await _loadPrefs();
    if (!autoCheckEnabled) return null;
    if (_lastAutoCheckAt != null &&
        DateTime.now().difference(_lastAutoCheckAt!) < autoCheckCooldown) {
      return SourceHealthReport(
        updatedScripts: const [],
        switchedShunts: const [],
        statuses: statuses.value,
        skippedByCooldown: true,
      );
    }

    await Future.delayed(const Duration(seconds: 2));
    final report = await runFullCheck(manual: false, includeJm: false);
    if (report.hasAutoFix && onAutoFixMessage != null) {
      onAutoFixMessage(report.buildSummaryToast());
    }
    return report;
  }

  /// 当用户点开禁漫在线漫画时按需自动调用：
  /// 1. 优先用纯直连拉取官方最新动态域名池并与保底池合并并发抢跑（省梯子流量、避脏 IP 503）；
  /// 2. 若直连全挂且当前配置了代理，自动切代理通道再抢跑兜底；
  /// 3. 严格同步 `jmUseDirect`，保证测速通道与 JsEngine 实际访问通道 100% 一致。
  Future<SourceHealthStatus> ensureJmReadyOnDemand({bool force = false}) async {
    await _loadPrefs();
    final proxyChanged = _lastJmProxyEpoch != proxyEpoch ||
        (_jmProxyFingerprint != null &&
            _jmProxyFingerprint != _currentProxyFingerprint());
    if (!force &&
        !proxyChanged &&
        preferredJmApiDomain != null &&
        _lastJmCheckAt != null &&
        DateTime.now().difference(_lastJmCheckAt!) < jmOnDemandCooldown) {
      final cached = statuses.value['jm'];
      if (cached != null &&
          (cached.state == SourceHealthState.healthy ||
              cached.state == SourceHealthState.autoFixed)) {
        return cached;
      }
    }
    if (_jmInFlight != null) {
      return _jmInFlight!;
    }
    final task = _runJmSmartRaceAndSelect().whenComplete(() {
      _jmInFlight = null;
    });
    _jmInFlight = task;
    return task;
  }

  Future<SourceHealthStatus> _runJmSmartRaceAndSelect() async {
    final now = DateTime.now();
    final jmSource = ComicSource.find('jm');
    final sourceName = jmSource?.name ?? '禁漫天堂';

    // 阶段 1：优先纯直连抢跑（3 秒快测；国内开着梯子看 EH 时也能自动绕梯直连禁漫）
    final directHit = await _raceJmOnChannel(forceDirect: true);
    if (directHit != null) {
      return _applyJmSelection(
        jmSource: jmSource,
        sourceName: sourceName,
        selection: directHit,
        useDirect: true,
        checkedAt: now,
      );
    }

    // 阶段 2：直连全挂时，若当前配置了代理/梯子，自动切换走代理通道再抢跑兜底
    final hasActiveProxy = (proxyHttpOverrides?.proxyStr?.isNotEmpty ?? false);
    if (hasActiveProxy) {
      final proxyHit = await _raceJmOnChannel(forceDirect: false);
      if (proxyHit != null) {
        return _applyJmSelection(
          jmSource: jmSource,
          sourceName: sourceName,
          selection: proxyHit,
          useDirect: false,
          checkedAt: now,
        );
      }
    }

    _lastJmCheckAt = DateTime.now();
    _jmCheckedAtMs = _lastJmCheckAt!.millisecondsSinceEpoch;
    _jmProxyFingerprint = _currentProxyFingerprint();
    _lastJmProxyEpoch = proxyEpoch;
    _persistStateSync();
    final failMsg = hasActiveProxy
        ? '禁漫直连和当前代理线路都连不上，请检查网络或更换代理节点后重试。'
        : '禁漫当前所有直连线路都连不上，请检查手机网络或稍后再试。';
    final status = SourceHealthStatus(
      sourceKey: 'jm',
      sourceName: sourceName,
      state: SourceHealthState.unhealthy,
      message: failMsg,
      checkedAt: now,
    );
    _updateSingleStatus('jm', status);
    return status;
  }

  /// 当某条禁漫分流域名临时抽风（500/502/503/504/超时/假活HTML）时，立即将其降权并轮换到下一条真活域名。
  String? rotateJmApiDomainOnFailure(String failedHost) {
    final cleanFailed = failedHost.trim().toLowerCase();
    // 暂时轮换供当前请求重试，下一次打开时重新检测线路。
    if (cleanFailed == preferredJmApiDomain) _lastJmCheckAt = null;
    final pool = <String>[
      ...healthyJmApiDomains,
      for (final h in _knownJmApiHosts)
        if (!healthyJmApiDomains.contains(h)) h,
    ];
    final next = pool.firstWhere(
      (h) => h.isNotEmpty && h != cleanFailed,
      orElse: () => '',
    );
    if (next.isEmpty) return null;
    if (healthyJmApiDomains.contains(cleanFailed)) {
      healthyJmApiDomains = [
        ...healthyJmApiDomains.where((h) => h != cleanFailed),
        cleanFailed,
      ];
    }
    preferredJmApiDomain = next;
    return next;
  }

  /// 当某条禁漫图床 CDN 临时抽风时，立即轮换到下一条可用图床域名并返回。
  String? rotateJmImageHostOnFailure(String failedHost) {
    final cleanFailed = failedHost.trim().toLowerCase();
    final pool = <String>[
      for (final h in jmImageHosts)
        if (h.toLowerCase() != cleanFailed) h,
    ];
    if (pool.isEmpty) return null;
    final next = pool.first;
    preferredJmImageHost = next;
    _persistStateSync();
    return next;
  }

  /// 立即失效 JM 优选缓存（域名/图床/通道），下次进入禁漫时重新测速选优。
  void invalidateJmCache() {
    _lastJmCheckAt = null;
    _jmCheckedAtMs = null;
    _jmProxyFingerprint = null;
    _lastJmProxyEpoch = -1;
    _jmInFlight = null;
    _persistStateSync();
  }

  Future<
      ({
        String bestDomain,
        int bestMs,
        List<String> healthyDomains,
        List<String> officialDomains,
        (int, int)? imgBest,
      })?> _raceJmOnChannel({required bool forceDirect}) async {
    final officialDomains =
        await fetchOfficialJmDomains(forceDirect: forceDirect);
    final mergedPool = <String>[];
    final seen = <String>{};
    for (final d in [...officialDomains, ...fallbackJmApiDomains]) {
      final clean = d.trim().toLowerCase();
      if (clean.isNotEmpty && seen.add(clean)) {
        mergedPool.add(clean);
        _knownJmApiHosts.add(clean);
      }
    }

    final timeout =
        forceDirect ? const Duration(seconds: 6) : const Duration(seconds: 7);
    final apiFuture = _probeJmApiDomains(
      mergedPool,
      forceDirect: forceDirect,
      timeout: timeout,
    );
    final imgFuture = pickFastestHealthyCandidate(
      jmImageHosts.map((h) => 'https://$h/').toList(),
      forceDirect: forceDirect,
      timeout: const Duration(seconds: 4),
    );
    final healthyApiList = await apiFuture;
    if (healthyApiList.isEmpty) return null;
    final imgBest = await imgFuture;

    return (
      bestDomain: healthyApiList.first.$1,
      bestMs: healthyApiList.first.$2,
      healthyDomains: healthyApiList.map((e) => e.$1).toList(),
      officialDomains: officialDomains,
      imgBest: imgBest,
    );
  }

  /// 并发探测禁漫 API 候选池，带正式签名头并校验响应体为真实 JSON（剔除返回 HTML 网页的假活域名）。
  Future<List<(String, int)>> _probeJmApiDomains(
    List<String> domains, {
    required bool forceDirect,
    required Duration timeout,
  }) async {
    if (domains.isEmpty) return const [];
    final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final token = md5.convert(utf8.encode('${ts}18comicAPPContent')).toString();
    final tokenParam = '$ts,1.7.5';

    final results = await Future.wait(
      domains.map((domain) async {
        final sw = Stopwatch()..start();
        HttpClient? client;
        try {
          client = HttpClient()
            ..connectionTimeout = timeout
            ..badCertificateCallback = ((_, __, ___) => true);
          if (forceDirect) {
            client.findProxy = (_) => 'DIRECT';
          }
          final req = await client
              .getUrl(Uri.parse('https://$domain/setting'))
              .timeout(timeout);
          req.headers.set('User-Agent', 'Mozilla/5.0 (Linux; Android 13)');
          req.headers.set('tokenparam', tokenParam);
          req.headers.set('token', token);
          final resp = await req.close().timeout(timeout);
          if (resp.statusCode != 200) {
            await resp.drain<void>();
            return null;
          }
          // 只读取前一小段响应体，校验是否为真实禁漫 JSON，剔除假活 HTML 页
          final buffer = <int>[];
          await for (final chunk in resp.timeout(const Duration(seconds: 3))) {
            buffer.addAll(chunk);
            if (buffer.length >= 256) break;
          }
          sw.stop();
          final sample = utf8.decode(buffer, allowMalformed: true).trimLeft();
          if (sample.startsWith('{') && sample.contains('"code"')) {
            return (domain, sw.elapsedMilliseconds);
          }
          return null;
        } catch (_) {
          return null;
        } finally {
          client?.close(force: true);
        }
      }),
    );

    final alive = results.whereType<(String, int)>().toList()
      ..sort((a, b) => a.$2.compareTo(b.$2));
    return alive;
  }

  Future<SourceHealthStatus> _applyJmSelection({
    required ComicSource? jmSource,
    required String sourceName,
    required ({
      String bestDomain,
      int bestMs,
      List<String> healthyDomains,
      List<String> officialDomains,
      (int, int)? imgBest,
    }) selection,
    required bool useDirect,
    required DateTime checkedAt,
  }) async {
    preferredJmApiDomain = selection.bestDomain;
    healthyJmApiDomains = selection.healthyDomains;
    jmUseDirect = useDirect;
    _lastJmCheckAt = DateTime.now();
    _jmCheckedAtMs = _lastJmCheckAt!.millisecondsSinceEpoch;
    _jmProxyFingerprint = _currentProxyFingerprint();
    _lastJmProxyEpoch = proxyEpoch;

    String? imgNote;
    if (selection.imgBest != null) {
      final bestImgIdx = selection.imgBest!.$1 + 1;
      preferredJmImageHost = jmImageHosts[selection.imgBest!.$1];
      imgNote = '图床$bestImgIdx(${selection.imgBest!.$2}ms)';
      if (jmSource != null && autoSwitchShunt) {
        jmSource.data['settings'] ??= <String, dynamic>{};
        (jmSource.data['settings'] as Map)['imageStream'] =
            bestImgIdx.toString();
      }
    }

    final officialIdx = selection.officialDomains.indexOf(selection.bestDomain);
    if (jmSource != null && autoSwitchShunt) {
      if (officialIdx >= 0 && officialIdx < 4) {
        jmSource.data['settings'] ??= <String, dynamic>{};
        (jmSource.data['settings'] as Map)['apiDomain'] =
            (officialIdx + 1).toString();
      }
      await jmSource.saveData();
    }

    _persistStateSync();

    final modeLabel = useDirect ? '直连已选优' : '代理已选优';
    final detail =
        '$modeLabel：${selection.bestDomain} (${selection.bestMs}ms)${imgNote != null ? ' · $imgNote' : ''}';
    final status = SourceHealthStatus(
      sourceKey: 'jm',
      sourceName: sourceName,
      state: SourceHealthState.autoFixed,
      latencyMs: selection.bestMs,
      message: detail,
      checkedAt: checkedAt,
    );
    _updateSingleStatus('jm', status);
    return status;
  }

  void _updateSingleStatus(String key, SourceHealthStatus status) {
    final next = Map<String, SourceHealthStatus>.from(statuses.value);
    next[key] = status;
    statuses.value = Map.unmodifiable(next);
  }

  /// 拉取并解密禁漫官方动态域名列表（自动按 当年 -> 2025 尝试；支持直连或代理通道）。
  Future<List<String>> fetchOfficialJmDomains({bool forceDirect = true}) async {
    final currentYear = DateTime.now().year;
    final candidateYears = <int>{currentYear + 1, currentYear, 2026, 2025}
        .where((y) => y >= 2025)
        .toList()
      ..sort((a, b) => b.compareTo(a));

    for (final year in candidateYears) {
      final url = '${_jmServerListBase}newsvr-$year.txt';
      HttpClient? client;
      try {
        client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 3)
          ..badCertificateCallback = ((_, __, ___) => true);
        if (forceDirect) {
          client.findProxy = (_) => 'DIRECT';
        }
        final req = await client.getUrl(Uri.parse(url)).timeout(
              const Duration(seconds: 3),
            );
        req.headers.set('User-Agent', 'Mozilla/5.0');
        final resp = await req.close().timeout(const Duration(seconds: 3));
        if (resp.statusCode == 200) {
          final body = await utf8.decoder
              .bind(resp)
              .join()
              .timeout(const Duration(seconds: 3));
          final decoded = decryptJmServerList(body.trim());
          if (decoded.isNotEmpty) {
            return decoded;
          }
        } else {
          await resp.drain<void>();
        }
      } catch (_) {
      } finally {
        client?.close(force: true);
      }
    }
    return const [];
  }

  /// 执行一次完整体检：
  /// [includeJm] 为 false（开机静默巡检）时跳过禁漫，等用户点开禁漫在线漫画时再自动跑；
  /// 手动点击「一键体检修复」时为 true，一并检测禁漫。
  Future<SourceHealthReport> runFullCheck({
    bool manual = true,
    bool includeJm = true,
  }) async {
    await _loadPrefs();
    if (isChecking.value) {
      return SourceHealthReport(
        updatedScripts: const [],
        switchedShunts: const [],
        statuses: statuses.value,
      );
    }
    isChecking.value = true;
    final updatedScripts = <String>[];
    final switchedShunts = <String>[];
    final nextStatuses = Map<String, SourceHealthStatus>.from(statuses.value);

    try {
      if (autoUpdateScripts) {
        final updated = await _autoUpdateInstalledScripts();
        updatedScripts.addAll(updated);
      }

      final installed = ComicSource.sources
          .where((s) => !s.isBuiltIn && (includeJm || s.key != 'jm'))
          .toList();
      final futures = installed.map((source) async {
        if (source.key == 'jm') {
          final st = await ensureJmReadyOnDemand(force: manual);
          nextStatuses['jm'] = st;
          if (st.state == SourceHealthState.autoFixed &&
              preferredJmApiDomain != null) {
            switchedShunts.add(
              '已为「${source.name}」锁定最快直连分流 (${st.latencyMs ?? 0}ms)',
            );
          }
          return;
        }
        final result = await _checkAndHealSingleSource(
          source,
          allowSwitchShunt: autoSwitchShunt,
        );
        nextStatuses[source.key] = result.$1;
        if (result.$2 != null && result.$2!.isNotEmpty) {
          switchedShunts.add(result.$2!);
        }
      });
      await Future.wait(futures);

      statuses.value = Map.unmodifiable(nextStatuses);
      _lastAutoCheckAt = DateTime.now();
      _persistStateSync();

      return SourceHealthReport(
        updatedScripts: updatedScripts,
        switchedShunts: switchedShunts,
        statuses: statuses.value,
      );
    } catch (e, s) {
      LogManager.addLog(
        LogLevel.warning,
        'SourceHealth',
        '漫画源巡检异常：$e\n$s',
      );
      return SourceHealthReport(
        updatedScripts: updatedScripts,
        switchedShunts: switchedShunts,
        statuses: statuses.value,
      );
    } finally {
      isChecking.value = false;
    }
  }

  /// 安全热更新已安装漫画源 `.js`：下载 -> 语法解析预检 -> 备份 `.bak` 覆盖 -> 失败回滚。
  Future<List<String>> _autoUpdateInstalledScripts() async {
    final installed = ComicSource.sources.where((s) => !s.isBuiltIn).toList();
    if (installed.isEmpty) return const [];

    final repoBases = <String>[
      kComicSourceRepositoryUrl,
      'https://raw.githubusercontent.com/ikura23/pica_configs/refs/heads/master/',
      'https://raw.githubusercontent.com/ccbkv/pica_configs/refs/heads/master/',
      'https://codeberg.org/ccbkv/pica_configs/raw/branch/master/',
    ];

    List<dynamic>? entries;
    String? workingBase;
    final dio = logDio();
    for (final base in repoBases.toSet()) {
      try {
        final resp = await dio.get<String>(
          '${base}index.json',
          options: Options(
            responseType: ResponseType.plain,
            receiveTimeout: const Duration(seconds: 6),
            sendTimeout: const Duration(seconds: 6),
          ),
        );
        if (resp.statusCode == 200 && resp.data != null) {
          final parsed = jsonDecode(resp.data!);
          if (parsed is List) {
            entries = parsed;
            workingBase = base;
            break;
          }
        }
      } catch (_) {}
    }
    if (entries == null || workingBase == null) return const [];

    final updatedNames = <String>[];
    var needReload = false;

    for (final source in installed) {
      Map<String, dynamic>? remote;
      for (final item in entries) {
        if (item is Map && item['key']?.toString() == source.key) {
          remote = Map<String, dynamic>.from(item);
          break;
        }
      }
      if (remote == null) continue;

      final remoteVer = remote['version']?.toString() ?? '';
      if (remoteVer.isEmpty ||
          !isNewerSourceVersion(remoteVer, source.version)) {
        continue;
      }

      final fileName = remote['fileName']?.toString();
      if (fileName == null || fileName.isEmpty) continue;
      final scriptUrl = Uri.parse(workingBase).resolve(fileName).toString();

      try {
        final scriptResp = await dio.get<String>(
          scriptUrl,
          options: Options(
            responseType: ResponseType.plain,
            receiveTimeout: const Duration(seconds: 8),
          ),
        );
        final scriptText = scriptResp.data;
        if (scriptResp.statusCode != 200 ||
            scriptText == null ||
            scriptText.trim().length < 50) {
          continue;
        }
        if (!scriptText.contains('class ') ||
            scriptText.trimLeft().startsWith('<')) {
          continue;
        }

        final targetFile = File(source.filePath);
        if (!targetFile.existsSync()) continue;
        // Parsing updates the live JS registry. Reload it even after a failure.
        needReload = true;
        await replaceSourceScript(targetFile, scriptText, (candidate) async {
          await ComicSourceParser().parse(
            candidate,
            source.filePath,
            expectedKey: source.key,
            expectedVersion: remoteVer,
          );
        });
        ComicSource.updates.remove(source.key);
        updatedNames.add(source.name);
      } catch (_) {}
    }

    if (needReload) {
      await ComicSource.reload();
    }
    return updatedNames;
  }

  /// 对非 JM 漫画源执行轻量连通探针与失效自愈。
  Future<(SourceHealthStatus, String?)> _checkAndHealSingleSource(
    ComicSource source, {
    required bool allowSwitchShunt,
  }) async {
    final now = DateTime.now();

    if (source.key == 'htmanga' || source.key == 'wnacg') {
      final settings =
          (source.data['settings'] is Map) ? source.data['settings'] as Map : {};
      final currentDomain =
          (settings['domain']?.toString() ?? 'https://www.wn01.cc').trim();
      final probe = await probeEndpointLatency(currentDomain);
      if (probe.ok) {
        return (
          SourceHealthStatus(
            sourceKey: source.key,
            sourceName: source.name,
            state: SourceHealthState.healthy,
            latencyMs: probe.latencyMs,
            message: '当前域名正常 (${probe.latencyMs}ms)',
            checkedAt: now,
          ),
          null,
        );
      }

      if (allowSwitchShunt) {
        final candidates = await _fetchHtmangaCandidateDomains();
        if (candidates.isNotEmpty) {
          final best = await pickFastestHealthyCandidate(candidates);
          if (best != null) {
            final bestDomain = candidates[best.$1];
            final bestMs = best.$2;
            source.data['settings'] ??= <String, dynamic>{};
            (source.data['settings'] as Map)['domain'] = bestDomain;
            await source.saveData();
            final msg = '已为「${source.name}」切换至可用域名 (${bestMs}ms)';
            return (
              SourceHealthStatus(
                sourceKey: source.key,
                sourceName: source.name,
                state: SourceHealthState.autoFixed,
                latencyMs: bestMs,
                message: '已自动切换可用域名 (${bestMs}ms)',
                checkedAt: now,
              ),
              msg,
            );
          }
        }
      }

      return (
        SourceHealthStatus(
          sourceKey: source.key,
          sourceName: source.name,
          state: SourceHealthState.unhealthy,
          message: formatFriendlyNetworkError(
            probe.reason,
            statusCode: probe.statusCode,
            sourceName: source.name,
          ),
          checkedAt: now,
        ),
        null,
      );
    }

    final probeUrl = _defaultProbeUrlForSource(source.key);
    if (probeUrl == null) {
      return (
        SourceHealthStatus(
          sourceKey: source.key,
          sourceName: source.name,
          state: SourceHealthState.unknown,
          message: '已就绪 (v${source.version})',
          checkedAt: now,
        ),
        null,
      );
    }
    final isApiOrCdnRoot = const {'picacg', 'copy_manga', 'hitomi'}
        .contains(source.key);
    final probe = await probeEndpointLatency(
      probeUrl,
      acceptClientErrorAsReachable: isApiOrCdnRoot,
    );
    // 对于 Cloudflare / 防爬 403/503（常见于未带 Cookie 的裸探针），若实际站点可达则温和提示而非误报红灯
    final isSoftChallenge =
        probe.statusCode == 401 ||
        probe.statusCode == 403 ||
        probe.statusCode == 503;
    return (
      SourceHealthStatus(
        sourceKey: source.key,
        sourceName: source.name,
        state: endpointHealth(probe),
        latencyMs: probe.latencyMs,
        message: isSoftChallenge
            ? '站点返回 HTTP ${probe.statusCode}，请检查登录或稍后重试'
            : probe.ok
            ? '服务器可达 (${probe.latencyMs}ms)，尚未验证业务功能'
            : formatFriendlyNetworkError(
                probe.reason,
                statusCode: probe.statusCode,
                sourceName: source.name,
              ),
        checkedAt: now,
      ),
      null,
    );
  }

  /// 按需深度业务检查（仅手动触发）：依次探测连通 / 列表或搜索 / 详情 / 首图并填充 `checks`。
  Future<SourceHealthStatus> runDeepBusinessCheck(String sourceKey) async {
    await _loadPrefs();
    final source = ComicSource.find(sourceKey);
    final sourceName = source?.name ?? sourceKey;
    final now = DateTime.now();
    final checks = <SourceCheckDimension, SourceCheckItemState>{
      for (final d in SourceCheckDimension.values) d: SourceCheckItemState.untested,
    };
    int? latencyMs;
    String message = '';

    final targets = _deepCheckTargetsForSource(sourceKey, source);

    final connectivityUrl = targets[SourceCheckDimension.connectivity];
    if (connectivityUrl != null) {
      final probe = await probeEndpointLatency(
        connectivityUrl,
        acceptClientErrorAsReachable: true,
      );
      latencyMs = probe.latencyMs;
      if (probe.ok) {
        checks[SourceCheckDimension.connectivity] = SourceCheckItemState.pass;
      } else if (const {401, 403, 503}.contains(probe.statusCode)) {
        checks[SourceCheckDimension.connectivity] =
            SourceCheckItemState.warnChallenge;
        message = '站点返回 HTTP ${probe.statusCode}，请检查登录或稍后重试';
      } else {
        checks[SourceCheckDimension.connectivity] = SourceCheckItemState.fail;
        message = formatFriendlyNetworkError(
          probe.reason,
          statusCode: probe.statusCode,
          sourceName: sourceName,
        );
      }
    }

    for (final dimension in const [
      SourceCheckDimension.listOrSearch,
      SourceCheckDimension.detail,
      SourceCheckDimension.image,
    ]) {
      final url = targets[dimension];
      if (url == null) continue;
      final probe = await probeEndpointLatency(
        url,
        acceptClientErrorAsReachable: true,
      );
      if (probe.ok) {
        checks[dimension] = SourceCheckItemState.pass;
      } else if (const {401, 403, 503}.contains(probe.statusCode)) {
        checks[dimension] = SourceCheckItemState.warnChallenge;
      } else {
        checks[dimension] = SourceCheckItemState.fail;
      }
    }

    final hasFail = checks.values.contains(SourceCheckItemState.fail);
    final hasChallenge =
        checks.values.contains(SourceCheckItemState.warnChallenge);
    final hasPass = checks.values.contains(SourceCheckItemState.pass);
    final state = hasFail
        ? SourceHealthState.unhealthy
        : hasChallenge
            ? SourceHealthState.unknown
            : hasPass
                ? SourceHealthState.healthy
                : SourceHealthState.unknown;
    if (message.isEmpty) {
      message = hasFail
          ? '深度业务检查未通过，请检查网络或稍后重试。'
          : hasChallenge
              ? '站点返回安全验证，请完成验证或稍后重试。'
              : hasPass
                  ? '深度业务检查通过'
                  : '深度业务检查完成';
    }

    final status = SourceHealthStatus(
      sourceKey: sourceKey,
      sourceName: sourceName,
      state: state,
      latencyMs: latencyMs,
      message: message,
      checkedAt: now,
      checks: Map.unmodifiable(checks),
    );
    _updateSingleStatus(sourceKey, status);
    return status;
  }

  Map<SourceCheckDimension, String?> _deepCheckTargetsForSource(
    String key,
    ComicSource? source,
  ) {
    final targets = <SourceCheckDimension, String?>{
      for (final d in SourceCheckDimension.values) d: null,
    };
    if (key == 'jm') {
      final api = (preferredJmApiDomain != null &&
              preferredJmApiDomain!.isNotEmpty)
          ? preferredJmApiDomain!
          : (_knownJmApiHosts.isNotEmpty
              ? _knownJmApiHosts.first
              : fallbackJmApiDomains.first);
      final img = (preferredJmImageHost != null &&
              preferredJmImageHost!.isNotEmpty)
          ? preferredJmImageHost!
          : jmImageHosts.first;
      targets[SourceCheckDimension.connectivity] = 'https://$api/setting';
      targets[SourceCheckDimension.listOrSearch] =
          'https://$api/promote?page=0';
      targets[SourceCheckDimension.detail] = 'https://$api/album?id=1';
      targets[SourceCheckDimension.image] = 'https://$img/';
      return targets;
    }
    if (key == 'htmanga' || key == 'wnacg') {
      final settings =
          (source?.data['settings'] is Map) ? source!.data['settings'] as Map : {};
      final domain =
          (settings['domain']?.toString() ?? 'https://www.wn01.cc').trim();
      for (final d in SourceCheckDimension.values) {
        targets[d] = domain;
      }
      return targets;
    }
    final base = _defaultProbeUrlForSource(key);
    if (base == null) return targets;
    switch (key) {
      case 'ehentai':
        targets[SourceCheckDimension.connectivity] = 'https://e-hentai.org/';
        targets[SourceCheckDimension.listOrSearch] =
            'https://e-hentai.org/?page=0';
        targets[SourceCheckDimension.detail] = 'https://e-hentai.org/g/1/';
        targets[SourceCheckDimension.image] = 'https://ehgt.org/';
        break;
      case 'nhentai':
        targets[SourceCheckDimension.connectivity] = 'https://nhentai.net/';
        targets[SourceCheckDimension.listOrSearch] =
            'https://nhentai.net/?page=1';
        targets[SourceCheckDimension.detail] = 'https://nhentai.net/g/1/';
        targets[SourceCheckDimension.image] = 'https://i.nhentai.net/';
        break;
      case 'picacg':
        targets[SourceCheckDimension.connectivity] =
            'https://picaapi.picacomic.com/categories';
        targets[SourceCheckDimension.listOrSearch] =
            'https://picaapi.picacomic.com/comics?page=1';
        targets[SourceCheckDimension.detail] =
            'https://picaapi.picacomic.com/comics/1';
        targets[SourceCheckDimension.image] =
            'https://storage1.picacomic.com/';
        break;
      case 'copy_manga':
        targets[SourceCheckDimension.connectivity] =
            'https://api.mangacopy.com/api/v3/system/network2';
        targets[SourceCheckDimension.listOrSearch] =
            'https://api.mangacopy.com/api/v3/search/comic?limit=1';
        targets[SourceCheckDimension.detail] =
            'https://api.mangacopy.com/api/v3/comic/1';
        targets[SourceCheckDimension.image] =
            'https://hi77-overseas.mangafuna.xyz/';
        break;
      case 'hitomi':
        targets[SourceCheckDimension.connectivity] = 'https://hitomi.la/';
        targets[SourceCheckDimension.listOrSearch] =
            'https://hitomi.la/search.html?query=test';
        targets[SourceCheckDimension.detail] =
            'https://hitomi.la/galleries/1.html';
        targets[SourceCheckDimension.image] = 'https://i.hitomi.la/';
        break;
      default:
        for (final d in SourceCheckDimension.values) {
          targets[d] = base;
        }
        break;
    }
    return targets;
  }

  Future<List<String>> _fetchHtmangaCandidateDomains() async {
    try {
      final resp = await logDio().get<String>(
        kHtApiListUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 6),
        ),
      );
      if (resp.statusCode == 200 && resp.data != null) {
        return resp.data!
            .split(RegExp(r'[\r\n]+'))
            .map((e) => e.trim())
            .where((e) => e.startsWith('http://') || e.startsWith('https://'))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  String? _defaultProbeUrlForSource(String key) {
    switch (key) {
      case 'ehentai':
        return 'https://e-hentai.org/';
      case 'nhentai':
        return 'https://nhentai.net/';
      case 'picacg':
        return 'https://picaapi.picacomic.com/categories';
      case 'copy_manga':
        return 'https://api.mangacopy.com/api/v3/system/network2';
      case 'hitomi':
        return 'https://hitomi.la/';
      default:
        return null;
    }
  }
}

/// 纯 Dart 解密禁漫官方动态域名表（AES-256-ECB + PKCS7，密钥为固定口令的 32 位小写 MD5 十六进制串）。
List<String> decryptJmServerList(String base64Payload) {
  if (base64Payload.isEmpty) return const [];
  try {
    final keyHex = md5
        .convert(utf8.encode(SourceHealthManager._jmDomainSecret))
        .toString()
        .toLowerCase();
    final keyBytes = Uint8List.fromList(utf8.encode(keyHex));
    final encrypted = base64Decode(base64Payload.replaceAll(RegExp(r'\s+'), ''));

    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.ECBBlockCipher(pc.AESEngine()),
    )..init(
        false,
        pc.PaddedBlockCipherParameters<pc.KeyParameter, pc.CipherParameters?>(
          pc.KeyParameter(keyBytes),
          null,
        ),
      );
    final decrypted = cipher.process(Uint8List.fromList(encrypted));
    final jsonMap = jsonDecode(utf8.decode(decrypted, allowMalformed: true));
    if (jsonMap is! Map) return const [];

    final domains = <String>[];
    final seen = <String>{};
    void addHost(dynamic raw) {
      final s = raw?.toString().trim().toLowerCase() ?? '';
      if (s.isNotEmpty && s.contains('.') && seen.add(s)) {
        domains.add(s);
      }
    }

    if (jsonMap['Server'] is List) {
      for (final item in jsonMap['Server'] as List) {
        addHost(item);
      }
    }
    if (jsonMap['jm3_Server'] is List) {
      for (final item in jsonMap['jm3_Server'] as List) {
        if (item is List && item.isNotEmpty) {
          addHost(item.first);
        } else {
          addHost(item);
        }
      }
    }
    return domains;
  } catch (_) {
    return const [];
  }
}

/// 将复杂英文网络堆栈/HTTP 报错翻译为简短一两句大白话，让普通用户一眼看懂原因与对策。
String formatFriendlyNetworkError(
  Object? error, {
  int? statusCode,
  String? sourceName,
}) {
  final prefix = (sourceName != null && sourceName.isNotEmpty)
      ? '$sourceName：'
      : '';
  final raw = error?.toString() ?? '';
  final lower = raw.toLowerCase();

  final code = statusCode ?? _extractStatusCode(raw);
  if (code == 503 || lower.contains('cloudflare')) {
    return '${prefix}触发了网站安全验证（503），请完成验证或稍后重试。';
  }
  if (code == 403) {
    return '${prefix}访问被拦截（403），请检查登录状态、代理或稍后重试。';
  }
  if (code == 404) {
    return '${prefix}当前分流地址已失效（404），请重试以自动切换可用线路。';
  }
  if (code != null && code >= 500) {
    return '${prefix}服务器临时开小差（$code），点「重试」或换一条分流再试即可。';
  }
  if (lower.contains('timeout') || lower.contains('超时')) {
    return '${prefix}连接超时，当前网络较慢或线路拥堵，请重试或切换网络。';
  }
  if (lower.contains('failed host lookup') ||
      lower.contains('socketexception') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset')) {
    return '${prefix}连不上服务器，请检查网络是否畅通（境外源请确认代理）。';
  }
  if (lower.contains('handshake') || lower.contains('certificate')) {
    return '${prefix}安全连接握手失败，请检查代理设置或系统时间是否准确。';
  }
  return '${prefix}加载失败，请点击重试或切换网络环境。';
}

/// 供全 App 错误页使用：把生硬的英文状态码/异常栈转成大白话，中文提示本身原样保留。
String formatDisplayErrorMessage(String rawMessage) {
  final trimmed = rawMessage.trim();
  if (trimmed.isEmpty) return '加载失败，请点击重试。';
  final lower = trimmed.toLowerCase();
  final looksTechnical = lower.contains('invalid status code') ||
      lower.contains('dioexception') ||
      lower.contains('socketexception') ||
      lower.contains('timeoutexception') ||
      lower.contains('handshakeexception') ||
      lower.contains('connection timeout') ||
      lower.contains('receive timeout') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection reset') ||
      lower.contains('connection refused') ||
      lower.contains('jsexception') ||
      lower.contains('formatexception') ||
      lower.contains('http 5') ||
      lower.contains('http 404') ||
      lower.contains('http 403');
  if (!looksTechnical && RegExp(r'[\u4e00-\u9fff]').hasMatch(trimmed)) {
    return trimmed;
  }
  if (lower.contains('formatexception') ||
      lower.contains('unexpected character') ||
      lower.contains('syntaxerror')) {
    return '当前线路返回了异常页面，请点「重试」自动切换分流。';
  }
  return formatFriendlyNetworkError(trimmed);
}

int? _extractStatusCode(String text) {
  final match = RegExp(r'\b(403|404|500|502|503|504)\b').firstMatch(text);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// 轻量单端点探针结果。
class EndpointProbeResult {
  const EndpointProbeResult({
    required this.ok,
    this.statusCode,
    this.latencyMs = 0,
    this.reason = '',
  });

  final bool ok;
  final int? statusCode;
  final int latencyMs;
  final String reason;
}

/// 比较远端版本号是否高于本地版本号（语义化主.次.修比较）。
bool isNewerSourceVersion(String remote, String local) {
  final rParts = remote.replaceFirst('v', '').split('.');
  final lParts = local.replaceFirst('v', '').split('.');
  final maxLen = rParts.length > lParts.length ? rParts.length : lParts.length;
  for (var i = 0; i < maxLen; i++) {
    final rv = i < rParts.length ? (int.tryParse(rParts[i]) ?? 0) : 0;
    final lv = i < lParts.length ? (int.tryParse(lParts[i]) ?? 0) : 0;
    if (rv > lv) return true;
    if (rv < lv) return false;
  }
  return false;
}

/// 对单个端点发起极轻量 HTTP 探针；优先使用 `HEAD` 且拿到响应头即立即断开（不下载整页正文防 2 秒误超时）。
/// [forceDirect] 为 true 时绕过全局代理强制直连（供 JM 裸连测试使用）。
/// [acceptClientErrorAsReachable] 为 true 时（纯 API/CDN 端点），400/401/403/404 均视为服务器正常响应。
Future<EndpointProbeResult> probeEndpointLatency(
  String url, {
  bool forceDirect = false,
  bool acceptClientErrorAsReachable = false,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) {
    return const EndpointProbeResult(ok: false, reason: '地址无效');
  }
  const browserUa =
      'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
  final sw = Stopwatch()..start();
  HttpClient? client;
  try {
    client = HttpClient()
      ..connectionTimeout = timeout
      ..badCertificateCallback = (_, __, ___) => true;
    if (forceDirect) {
      client.findProxy = (_) => 'DIRECT';
    }
    Future<HttpClientResponse> sendProbe(String method) async {
      final req = await client!.openUrl(method, uri).timeout(timeout);
      req.headers.set('User-Agent', browserUa);
      req.headers.set('Accept', '*/*');
      return req.close().timeout(timeout);
    }

    var resp = await sendProbe('HEAD');
    // 部分站点不支持 HEAD (405)，自动回退 GET，但只看响应头立即关闭连接，绝不等待下载整页正文
    if (resp.statusCode == 405) {
      resp = await sendProbe('GET');
    }
    sw.stop();
    final code = resp.statusCode;
    final healthy = (code >= 200 && code < 400) ||
        code == 401 ||
        (acceptClientErrorAsReachable && (code == 400 || code == 403 || code == 404));
    return EndpointProbeResult(
      ok: healthy,
      statusCode: code,
      latencyMs: sw.elapsedMilliseconds,
      reason: healthy ? 'OK' : 'HTTP $code',
    );
  } on TimeoutException {
    return const EndpointProbeResult(ok: false, reason: '连接超时');
  } catch (e) {
    return EndpointProbeResult(ok: false, reason: e.runtimeType.toString());
  } finally {
    client?.close(force: true);
  }
}

/// 并发探测候选 URL 列表，返回最快可用的 `(候选索引, 延迟ms)`；全部失败返回 null。
Future<(int, int)?> pickFastestHealthyCandidate(
  List<String> urls, {
  bool forceDirect = false,
  Duration timeout = const Duration(seconds: 4),
}) async {
  if (urls.isEmpty) return null;
  final results = await Future.wait(
    List.generate(
      urls.length,
      (index) async => (
        index,
        await probeEndpointLatency(
          urls[index],
          forceDirect: forceDirect,
          timeout: timeout,
        ),
      ),
    ),
  );
  (int, int)? best;
  for (final item in results) {
    if (!item.$2.ok) continue;
    if (best == null || item.$2.latencyMs < best.$2) {
      best = (item.$1, item.$2.latencyMs);
    }
  }
  return best;
}

// An HTTP reply establishes connectivity only. Business checks are separate.
SourceHealthState endpointHealth(EndpointProbeResult probe) {
  if (probe.ok || const {401, 403, 503}.contains(probe.statusCode)) {
    return SourceHealthState.unknown;
  }
  return SourceHealthState.unhealthy;
}

Future<void> replaceSourceScript(
  File target,
  String text,
  Future<void> Function(String) validate,
) async {
  final stage = await target.parent.createTemp('source-update-');
  final candidate = File('${stage.path}/candidate');
  try {
    await candidate.writeAsString(text, flush: true);
    await validate(await candidate.readAsString());
    if (await target.exists()) {
      // 覆盖前保留 1 份备份（统一存放在专用备份目录，避免污染脚本目录本身）。
      try {
        final backup = _sourceScriptBackupFile(target);
        await backup.writeAsString(await target.readAsString(), flush: true);
      } catch (_) {}
    }
    await candidate.rename(target.path);
  } finally {
    if (await candidate.exists()) await candidate.delete();
    await stage.delete();
  }
}

/// 计算某个脚本对应的唯一备份文件（放在数据目录/临时目录的专用备份子目录，保留 1 份）。
File _sourceScriptBackupFile(File target) {
  final key = md5.convert(utf8.encode(target.absolute.path)).toString();
  String baseDir;
  try {
    baseDir = '${App.dataPath}/source_script_backups';
  } catch (_) {
    baseDir = '${Directory.systemTemp.path}/pica_source_script_backups';
  }
  final dir = Directory(baseDir);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return File('${dir.path}/$key.bak');
}

/// 是否存在可回滚的脚本备份。
bool hasSourceScriptBackup(String filePath) {
  try {
    return _sourceScriptBackupFile(File(filePath)).existsSync();
  } catch (_) {
    return false;
  }
}

/// 用备份恢复目标脚本；备份不存在或恢复失败时返回 false。
Future<bool> rollbackSourceScript(String filePath) async {
  final File backup;
  try {
    backup = _sourceScriptBackupFile(File(filePath));
  } catch (_) {
    return false;
  }
  if (!await backup.exists()) return false;
  try {
    final content = await backup.readAsString();
    final target = File(filePath);
    final stage = await target.parent.createTemp('source-rollback-');
    final candidate = File('${stage.path}/candidate');
    try {
      await candidate.writeAsString(content, flush: true);
      await candidate.rename(target.path);
    } finally {
      if (await candidate.exists()) await candidate.delete();
      await stage.delete();
    }
    return true;
  } catch (_) {
    return false;
  }
}
