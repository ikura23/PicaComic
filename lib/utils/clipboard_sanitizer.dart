/// 剪贴板文本清洗与禁漫车牌号识别工具。
///
/// 纯 Dart 实现，不依赖任何 Flutter UI 组件，可直接用于单元测试。
library;

/// 剪贴板粘贴文本清洗结果。
class ClipboardSanitizeResult {
  /// 原始剪贴板文本。
  final String rawText;

  /// 清洗后的文本（可能是纯数字 JM 车号，也可能是去掉占位符后的画廊名）。
  final String cleanedText;

  /// 严格识别出的 6~7 位纯数字 JM 车号，未命中为 null。
  final String? jmId;

  /// [cleanedText] 与 `rawText.trim()` 不同时为 true。
  final bool wasCleaned;

  const ClipboardSanitizeResult({
    required this.rawText,
    required this.cleanedText,
    this.jmId,
    this.wasCleaned = false,
  });
}

/// 显式车牌模式：JM / 禁漫 / 车牌 / 神秘代码 + 分隔符 + 6~24 位数字/非单词字符。
final RegExp _kExplicitJmPattern =
    RegExp(r'(?:jm|JM|禁漫|车牌|神秘代码)\s*[:：#\-\s]*([0-9\W_]{6,24})');

/// 显式 JM 前缀模式（用于判断文本中是否已显式声明车牌号）。
final RegExp _kExplicitJmPrefixPattern = RegExp(r'(?:jm|JM|禁漫|车牌|神秘代码)');

/// 连续 8 位及以上数字（手机号 / QQ 号 / 时间戳等），用于防误判。
final RegExp _kLongDigitRunPattern = RegExp(r'\d{8,}');

/// 零宽字符 + 变体选择符 + Keycap 组合符。
final RegExp _kInvisiblePattern = RegExp(
  r'[\u200B-\u200F\u202A-\u202E\u2060\uFEFF\uFE0E\uFE0F\u20E3]',
);

/// 常见 Emoji 与符号区间（含代理对表情、杂项符号、装饰符号、国旗区域指示符）。
final RegExp _kEmojiPattern = RegExp(
  r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2300}-\u{23FF}\u{FE0E}\u{FE0F}\u{20E3}\u{1F1E6}-\u{1F1FF}]',
  unicode: true,
);

/// 肤色修饰符区间。
final RegExp _kSkinTonePattern = RegExp(
  r'[\u{1F3FB}-\u{1F3FF}]',
  unicode: true,
);

/// 夹在 CJK / 假名 / 汉字字符之间的防和谐占位符。
final RegExp _kCjkInterleavedPlaceholderPattern = RegExp(
  r'(?<=[\u3400-\u4DBF\u4E00-\u9FFF\u3040-\u309F\u30A0-\u30FF])'
  r'[\s*#·•★☆●○◆◇■□▲▼※丨｜╱╲✦✧✿❀❁♡♥❤]+'
  r'(?=[\u3400-\u4DBF\u4E00-\u9FFF\u3040-\u309F\u30A0-\u30FF])',
);

/// 折叠连续空白。
final RegExp _kWhitespacePattern = RegExp(r'\s+');

/// 全角数字转半角数字。
String _normalizeFullWidthDigits(String text) {
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    if (rune >= 0xFF10 && rune <= 0xFF19) {
      buffer.writeCharCode(rune - 0xFF10 + 0x30);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// 去掉零宽字符、变体选择符与 Keycap 组合符。
String _stripInvisible(String text) {
  return text.replaceAll(_kInvisiblePattern, '');
}

/// 从给定片段中提取所有数字并拼接。
String _digitsOnly(String text) {
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    if (rune >= 0x30 && rune <= 0x39) {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// 判断数字串是否全为 0。
bool _isAllZero(String digits) {
  if (digits.isEmpty) return true;
  for (final rune in digits.runes) {
    if (rune != 0x30) return false;
  }
  return true;
}

/// 判断文本是否包含明显非 JM 的 URL（域名不含 jm / 18comic）。
bool _containsNonJmUrl(String text) {
  final matches = RegExp(r'https?://\S+', caseSensitive: false).allMatches(text);
  for (final match in matches) {
    final url = match.group(0) ?? '';
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? url.toLowerCase();
    if (!host.contains('jm') && !host.contains('18comic')) {
      return true;
    }
  }
  return false;
}

/// 从文本中严格识别 6~7 位纯数字 JM 车号，未命中返回 null。
String? extractStrictJmId(String text) {
  if (text.trim().isEmpty) {
    return null;
  }

  // 先规范化全角数字并清理不可见字符
  final normalized = _stripInvisible(_normalizeFullWidthDigits(text));

  // 明显非 JM 的 URL 直接拒绝，避免把 URL 里的数字当车牌
  if (_containsNonJmUrl(normalized)) {
    return null;
  }

  final hasExplicitPrefix = _kExplicitJmPrefixPattern.hasMatch(normalized);

  // 原文本包含连续 >= 8 位数字且没有显式 JM 前缀时，直接拒绝防误判
  if (!hasExplicitPrefix && _kLongDigitRunPattern.hasMatch(normalized)) {
    return null;
  }

  // 优先匹配显式车牌模式
  final explicitMatch = _kExplicitJmPattern.firstMatch(normalized);
  if (explicitMatch != null) {
    final digits = _digitsOnly(explicitMatch.group(1) ?? '');
    if (digits.length >= 6 && digits.length <= 7 && !_isAllZero(digits)) {
      return digits;
    }
  }

  // 否则仅在原文长度 <= 80 时做整段纯数字兜底识别
  if (text.trim().length <= 80) {
    final withoutEmoji = normalized.replaceAll(_kEmojiPattern, '');
    // 剔除 emoji、标点、符号和空白后若仍含字母 / 假名 / 汉字，则不是纯数字车号
    final hasLetterOrCjk = RegExp(
      r'[A-Za-z\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]',
    ).hasMatch(withoutEmoji);
    final digits = _digitsOnly(withoutEmoji);
    if (!hasLetterOrCjk &&
        digits.length >= 6 &&
        digits.length <= 7 &&
        !_isAllZero(digits) &&
        !_kLongDigitRunPattern.hasMatch(normalized)) {
      return digits;
    }
  }

  return null;
}

/// 清洗剪贴板粘贴到搜索框的文本。
///
/// 若命中 6~7 位 JM 车号则直接返回纯数字车号；
/// 否则视为画廊原名 / 普通搜索词，清理防和谐占位符后返回。
ClipboardSanitizeResult sanitizePastedSearchText(String rawText) {
  final trimmedRaw = rawText.trim();
  final jmId = extractStrictJmId(rawText);
  if (jmId != null) {
    return ClipboardSanitizeResult(
      rawText: rawText,
      cleanedText: jmId,
      jmId: jmId,
      wasCleaned: jmId != trimmedRaw,
    );
  }

  // 视为画廊原名 / 普通搜索词，执行防和谐占位符清洗
  var cleaned = _stripInvisible(rawText);
  // 去掉 Emoji、肤色修饰符等装饰符号
  cleaned = cleaned.replaceAll(_kEmojiPattern, '');
  cleaned = cleaned.replaceAll(_kSkinTonePattern, '');
  // 去掉夹在 CJK / 假名 / 汉字字词之间的防和谐占位符
  cleaned = cleaned.replaceAll(_kCjkInterleavedPlaceholderPattern, '');
  // 折叠多余连续空白并 trim
  cleaned = cleaned.replaceAll(_kWhitespacePattern, ' ').trim();

  // 若清洗后意外变空则回退原文
  if (cleaned.isEmpty) {
    cleaned = trimmedRaw;
  }

  return ClipboardSanitizeResult(
    rawText: rawText,
    cleanedText: cleaned,
    wasCleaned: cleaned != trimmedRaw,
  );
}

/// 将 `jm423456` / `JM423456` / `423456` 统一转为纯数字 `"423456"`。
///
/// 仅在能识别出 6~7 位纯数字车号时返回，否则返回 null。
String? normalizeJmIdInput(String input) {
  final normalized = _stripInvisible(_normalizeFullWidthDigits(input)).trim();
  if (normalized.isEmpty) {
    return null;
  }

  // 支持 jm 前缀或纯数字
  final match = RegExp(
    r'^(?:jm\s*[:：#\-\s]*)?(\d{6,7})$',
    caseSensitive: false,
  ).firstMatch(normalized);
  if (match != null) {
    final digits = match.group(1)!;
    if (!_isAllZero(digits)) {
      return digits;
    }
  }

  // 兼容带分隔符的粘贴形态（例如 123🔥456）
  return extractStrictJmId(normalized);
}
