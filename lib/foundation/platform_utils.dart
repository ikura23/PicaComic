import 'dart:io';

import 'package:flutter/foundation.dart';

class PlatformUtils {
  static final bool isOhos = detectOhos();

  /// 检测当前或指定平台快照是否为 OHOS/OpenHarmony（大小写不敏感）。
  static bool detectOhos({
    String? operatingSystem,
    String? operatingSystemVersion,
    Map<String, String>? environment,
  }) {
    if (kIsWeb) return false;
    try {
      final os = (operatingSystem ?? Platform.operatingSystem).toLowerCase();
      if (os == "ohos" || os == "openharmony") return true;
      final version =
          (operatingSystemVersion ?? Platform.operatingSystemVersion).toLowerCase();
      if (version.contains("openharmony") || version.contains("harmony")) {
        return true;
      }
      final env = environment ?? Platform.environment;
      return env.entries.any((entry) {
        final key = entry.key.toLowerCase();
        final value = entry.value.toLowerCase();
        return key.contains('openharmony') ||
            value.contains('openharmony') ||
            value.contains('ohos');
      });
    } catch (_) {
      return false;
    }
  }
}
