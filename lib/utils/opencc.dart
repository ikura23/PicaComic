import 'dart:convert';

import 'package:flutter/services.dart';

abstract class OpenCC {
  static bool _initialized = false;
  static Map<int, int> _s2t = const {};
  static Map<int, int> _t2s = const {};

  static bool get isInitialized => _initialized;

  static Future<void> init() async {
    var data = await rootBundle.load("assets/opencc.txt");
    var txt = utf8.decode(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    final s2t = <int, int>{};
    final t2s = <int, int>{};
    for (var line in txt.split('\n')) {
      line = line.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final runes = line.runes.toList();
      if (runes.length != 2) continue;
      final s = runes[0];
      final t = runes[1];
      s2t[s] = t;
      t2s[t] = s;
    }
    _s2t = s2t;
    _t2s = t2s;
    _initialized = true;
  }

  static bool hasChineseSimplified(String text) {
    if (!_initialized) return false;
    for (var rune in text.runes) {
      if (_s2t.containsKey(rune)) {
        return true;
      }
    }
    return false;
  }

  static bool hasChineseTraditional(String text) {
    if (!_initialized) return false;
    for (var rune in text.runes) {
      if (_t2s.containsKey(rune)) {
        return true;
      }
    }
    return false;
  }

  static String simplifiedToTraditional(String text) {
    if (!_initialized || text.isEmpty) return text;
    var sb = StringBuffer();
    for (var rune in text.runes) {
      final mapped = _s2t[rune];
      sb.writeCharCode(mapped ?? rune);
    }
    return sb.toString();
  }

  static String traditionalToSimplified(String text) {
    if (!_initialized || text.isEmpty) return text;
    var sb = StringBuffer();
    for (var rune in text.runes) {
      final mapped = _t2s[rune];
      sb.writeCharCode(mapped ?? rune);
    }
    return sb.toString();
  }
}
