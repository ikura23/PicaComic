import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/update.dart';

/// 单个漫画源的健康状态枚举。
enum SourceHealthState {
  unknown,
  healthy,
  autoFixed,
  unhealthy,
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
  });

  final String sourceKey;
  final String sourceName;
  final SourceHealthState state;
  final int? latencyMs;
  final String message;
  final DateTime? checkedAt;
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

/// 开软件自动检测漫画源 + 安全静默热更新脚本 + 失效竞速切换健康分流引擎。
class SourceHealthManager {
  SourceHealthManager._();

  static final SourceHealthManager instance = SourceHealthManager._();

  /// 自动巡检冷却时间（6 小时内不重复打扰，手动点“立即体检”不受此限）。
  static const Duration autoCheckCooldown = Duration(hours: 6);

  /// 禁漫默认候选 API 域名池（按裸连直连优先探测）。
  static const List<String> defaultJmApiDomains = [
    'www.cdntwice.org',
    'www.cdnsha.org',
    'www.cdnaspa.cc',
    'www.cdnntr.cc',
  ];

  final ValueNotifier<Map<String, SourceHealthStatus>> statuses =
      ValueNotifier<Map<String, SourceHealthStatus>>(const {});
  final ValueNotifier<bool> isChecking = ValueNotifier<bool>(false);

  bool autoCheckEnabled = true;
  bool autoUpdateScripts = true;
  bool autoSwitchShunt = true;
  DateTime? _lastAutoCheckAt;
  bool _prefsLoaded = false;

  File get _stateFile => File('${App.dataPath}/source_health_state.json');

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
      };
      _stateFile.writeAsStringSync(jsonEncode(payload));
    } catch (_) {}
  }

  /// App 冷启动后延迟 2 秒调用，满足 6 小时冷却时在后台静默运行三段式自愈。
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
    final report = await runFullCheck(manual: false);
    if (report.hasAutoFix && onAutoFixMessage != null) {
      onAutoFixMessage(report.buildSummaryToast());
    }
    return report;
  }

  /// 执行一次完整的三段式体检：
  /// 1. 静默检查并安全热更新已安装漫画源 `.js` 脚本（先解析校验、备份 `.bak`，失败自动回滚）；
  /// 2. 轻量探测各已安装源当前分流连通性（JM 强制直连裸测，避免代理误判）；
  /// 3. 仅对失效/503/超时的源刷新域名池并自动竞速切换到最快健康分流。
  Future<SourceHealthReport> runFullCheck({bool manual = true}) async {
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
      // 第 1 步：静默检查并安全热更新在线漫画源脚本
      if (autoUpdateScripts) {
        final updated = await _autoUpdateInstalledScripts();
        updatedScripts.addAll(updated);
      }

      // 第 2 & 3 步：对已安装的漫画源并发做轻量连通性探测与失效自愈
      final installed = ComicSource.sources.where((s) => !s.isBuiltIn).toList();
      final futures = installed.map((source) async {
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
      if (remoteVer.isEmpty || !isNewerSourceVersion(remoteVer, source.version)) {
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
        // 写入前做基础完整性校验，防止 CDN 返回错误 HTML 页覆盖好脚本
        if (!scriptText.contains('class ') || scriptText.trimLeft().startsWith('<')) {
          continue;
        }

        final targetFile = File(source.filePath);
        final backupFile = File('${source.filePath}.bak');
        if (targetFile.existsSync()) {
          targetFile.copySync(backupFile.path);
        }
        try {
          targetFile.writeAsStringSync(scriptText);
          // 试解析确认新脚本语法完全健康，失败立刻从 .bak 秒回滚
          await ComicSourceParser().parse(scriptText, source.filePath);
          if (backupFile.existsSync()) {
            backupFile.deleteSync();
          }
          ComicSource.updates.remove(source.key);
          updatedNames.add(source.name);
          needReload = true;
        } catch (parseErr) {
          LogManager.addLog(
            LogLevel.warning,
            'SourceHealth',
            '新脚本 ${source.name} 预检失败，已自动回滚旧版本：$parseErr',
          );
          if (backupFile.existsSync()) {
            backupFile.copySync(targetFile.path);
            backupFile.deleteSync();
          }
        }
      } catch (_) {}
    }

    if (needReload) {
      await ComicSource.reload();
    }
    return updatedNames;
  }

  /// 对单个漫画源执行轻量连通探针；若异常且允许切分流，则竞速切换到最快可用分流。
  Future<(SourceHealthStatus, String?)> _checkAndHealSingleSource(
    ComicSource source, {
    required bool allowSwitchShunt,
  }) async {
    final now = DateTime.now();

    // 1. 禁漫天堂 (JM)：严格遵守裸连（直连不走梯子）探测策略
    if (source.key == 'jm') {
      final settings =
          (source.data['settings'] is Map) ? source.data['settings'] as Map : {};
      final currentIdx =
          (int.tryParse(settings['apiDomain']?.toString() ?? '1') ?? 1)
              .clamp(1, defaultJmApiDomains.length);
      final currentDomain = defaultJmApiDomains[currentIdx - 1];
      final probe = await probeEndpointLatency(
        'https://$currentDomain/setting',
        forceDirect: true,
      );
      if (probe.ok) {
        return (
          SourceHealthStatus(
            sourceKey: source.key,
            sourceName: source.name,
            state: SourceHealthState.healthy,
            latencyMs: probe.latencyMs,
            message: '分流 $currentIdx 正常 (直连 ${probe.latencyMs}ms)',
            checkedAt: now,
          ),
          null
        );
      }

      if (allowSwitchShunt) {
        final best = await pickFastestHealthyCandidate(
          defaultJmApiDomains.map((d) => 'https://$d/setting').toList(),
          forceDirect: true,
        );
        if (best != null) {
          final bestIdx = best.$1 + 1;
          final bestMs = best.$2;
          source.data['settings'] ??= <String, dynamic>{};
          (source.data['settings'] as Map)['apiDomain'] = bestIdx.toString();
          await source.saveData();
          final msg = '将「${source.name}」切至分流 $bestIdx (${bestMs}ms)';
          return (
            SourceHealthStatus(
              sourceKey: source.key,
              sourceName: source.name,
              state: SourceHealthState.autoFixed,
              latencyMs: bestMs,
              message: '已自动切至分流 $bestIdx (直连 ${bestMs}ms)',
              checkedAt: now,
            ),
            msg
          );
        }
      }

      return (
        SourceHealthStatus(
          sourceKey: source.key,
          sourceName: source.name,
          state: SourceHealthState.unhealthy,
          message: '直连异常 (${probe.reason})，可稍后重试或切换网络',
          checkedAt: now,
        ),
        null
      );
    }

    // 2. 绅士漫画 (htmanga / wnacg)：探测当前域名，失效时拉取动态域名表竞速切换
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
          null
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
              msg
            );
          }
        }
      }

      return (
        SourceHealthStatus(
          sourceKey: source.key,
          sourceName: source.name,
          state: SourceHealthState.unhealthy,
          message: '当前域名不可达 (${probe.reason})',
          checkedAt: now,
        ),
        null
      );
    }

    // 3. 其他已知在线源的轻量只读连通性状态检测（不盲改配置）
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
        null
      );
    }
    final probe = await probeEndpointLatency(probeUrl);
    return (
      SourceHealthStatus(
        sourceKey: source.key,
        sourceName: source.name,
        state: probe.ok
            ? SourceHealthState.healthy
            : SourceHealthState.unhealthy,
        latencyMs: probe.ok ? probe.latencyMs : null,
        message: probe.ok
            ? '连通正常 (${probe.latencyMs}ms)'
            : '当前网络受限 (${probe.reason})，建议检查代理',
        checkedAt: now,
      ),
      null
    );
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
        return 'https://picaapi.picacomic.com/';
      case 'copy_manga':
        return 'https://api.mangacopy.com/';
      case 'hitomi':
        return 'https://ltn.gold-usergeneratedcontent.net/';
      default:
        return null;
    }
  }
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

/// 对单个端点发起极轻量 HTTP 探针；[forceDirect] 为 true 时绕过全局代理强制直连（供 JM 裸连测试使用）。
Future<EndpointProbeResult> probeEndpointLatency(
  String url, {
  bool forceDirect = false,
  Duration timeout = const Duration(seconds: 4),
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) {
    return const EndpointProbeResult(ok: false, reason: '地址无效');
  }
  final sw = Stopwatch()..start();
  HttpClient? client;
  try {
    client = HttpClient()
      ..connectionTimeout = timeout
      ..badCertificateCallback = (_, __, ___) => true;
    if (forceDirect) {
      client.findProxy = (_) => 'DIRECT';
    }
    final req = await client.getUrl(uri).timeout(timeout);
    req.headers.set('User-Agent', 'Mozilla/5.0');
    final resp = await req.close().timeout(timeout);
    await resp.drain<void>().timeout(const Duration(seconds: 2));
    sw.stop();
    final code = resp.statusCode;
    // 2xx / 3xx / 401（未登录但 API 在线）均视为线路可达；403/503/5xx 判定异常
    final healthy = (code >= 200 && code < 400) || code == 401;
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
