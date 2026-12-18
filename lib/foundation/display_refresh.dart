import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/log.dart';

/// 屏幕刷新率模式：
/// - [auto]：同分辨率下使用设备支持的最高刷新率；
/// - [lock60]：锁定最接近 60Hz 的模式（降低高刷耗电 / 兼容部分机型）。
enum DisplayRefreshMode { auto, lock60 }

/// 与原生侧约定的 MethodChannel 名称（仅 Android 实现，其它平台自动降级）。
const String displayRefreshChannelName = 'com.ikura.picacomic/display';

const String _logTitle = 'DisplayRefresh';

/// 将配置/持久化中的原始字符串归一化为 [DisplayRefreshMode]。
///
/// 兼容 `""` / `"0"` / `"1"` / `"auto"` -> auto，`"60"` / `"lock60"` -> lock60；
/// 其余未知值一律按 auto 处理，保证老配置无感降级。
DisplayRefreshMode normalizeRefreshRateMode(String? raw) {
  final value = (raw ?? '').trim().toLowerCase();
  switch (value) {
    case '60':
    case 'lock60':
    case 'lock_60':
    case '60hz':
      return DisplayRefreshMode.lock60;
    case '':
    case '0':
    case '1':
    case 'auto':
    default:
      return DisplayRefreshMode.auto;
  }
}

/// 将 [DisplayRefreshMode] 序列化为原生侧约定的字符串（`"auto"` / `"60"`）。
String serializeRefreshRateMode(DisplayRefreshMode mode) {
  return mode == DisplayRefreshMode.lock60 ? '60' : 'auto';
}

/// 屏幕刷新率控制器：所有原生调用都做异常兜底，失败只记日志不崩溃。
class DisplayRefreshController {
  /// 全局单例，业务侧直接使用。
  static final DisplayRefreshController instance = DisplayRefreshController();

  /// [channel] 与 [isAndroidOverride] 仅用于单元测试注入 mock。
  DisplayRefreshController({
    MethodChannel? channel,
    bool? isAndroidOverride,
  })  : _channel = channel ?? const MethodChannel(displayRefreshChannelName),
        _isAndroidOverride = isAndroidOverride;

  final MethodChannel _channel;
  final bool? _isAndroidOverride;
  DisplayRefreshMode? _lastConfiguredMode;

  /// 是否 Android 平台；非 Android 平台直接跳过原生调用。
  bool get isAndroid {
    final override = _isAndroidOverride;
    if (override != null) return override;
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// 下发刷新率模式。仅 Android 平台生效，任何异常都只记 warning 日志。
  Future<void> applyMode(DisplayRefreshMode mode) async {
    if (!isAndroid) return;
    // 显式切换/重试后，下一次生命周期同步应重新下发一次。
    _lastConfiguredMode = null;
    await _applyToNative(mode);
  }

  /// 解析设置中的原始字符串并下发对应模式。
  Future<void> applyConfiguredMode(String? rawSetting) async {
    if (!isAndroid) return;
    final mode = normalizeRefreshRateMode(rawSetting);
    // 启动与恢复生命周期可能连续触发同一配置，成功应用后不重复下发；
    // 原生侧返回 false 或调用异常时不缓存，便于下次恢复重试。
    if (_lastConfiguredMode == mode) return;
    if (await _applyToNative(mode)) {
      _lastConfiguredMode = mode;
    }
  }

  Future<bool> _applyToNative(DisplayRefreshMode mode) async {
    try {
      final result = await _channel.invokeMethod<dynamic>('setRefreshRateMode', <String, dynamic>{
        'mode': serializeRefreshRateMode(mode),
      });
      return result != false;
    } on MissingPluginException catch (error) {
      // 原生通道未注册（例如旧版本/裁剪包），静默降级
      LogManager.addLog(
        LogLevel.warning,
        _logTitle,
        'setRefreshRateMode 通道不可用: $error',
      );
      return false;
    } catch (error) {
      LogManager.addLog(
        LogLevel.warning,
        _logTitle,
        'setRefreshRateMode 调用失败(${serializeRefreshRateMode(mode)}): $error',
      );
      return false;
    }
  }

  /// 读取原生侧刷新率信息（当前分辨率、当前刷新率、可选模式等）。
  ///
  /// 非 Android、通道缺失或发生异常时返回 null，不抛出。
  Future<Map<String, dynamic>?> getRefreshRateInfo() async {
    if (!isAndroid) return null;
    try {
      final result = await _channel.invokeMethod<dynamic>('getRefreshRateInfo');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return null;
    } on MissingPluginException catch (error) {
      LogManager.addLog(
        LogLevel.warning,
        _logTitle,
        'getRefreshRateInfo 通道不可用: $error',
      );
      return null;
    } catch (error) {
      LogManager.addLog(
        LogLevel.warning,
        _logTitle,
        'getRefreshRateInfo 调用失败: $error',
      );
      return null;
    }
  }
}
