import 'dart:convert';

const ehCookieFields = {'ipb_member_id', 'ipb_pass_hash', 'igneous', 'star'};

Map<String, String> parseEhCookies(String raw) {
  final result = <String, String>{};
  void add(Object? name, Object? value) {
    final key = name.toString().trim().toLowerCase();
    if (!ehCookieFields.contains(key) || value == null) return;
    final text = value.toString().trim();
    if (text.isEmpty || RegExp(r'[\s;,\x00-\x1f\x7f]').hasMatch(text)) return;
    if (key == 'igneous' && text == 'mystery') return;
    result[key] = text;
  }

  final input = raw.trim();
  if (input.startsWith('{') || input.startsWith('[')) {
    try {
      final obj = jsonDecode(input);
      if (obj is Map) obj.forEach(add);
      final list = obj is Map ? obj['cookies'] : obj;
      if (list is List) {
        for (final item in list.whereType<Map>()) {
          add(item['name'], item['value']);
        }
      }
    } on FormatException {
      return {};
    }
  } else {
    for (final line in input.split(RegExp(r'[;\r\n]+'))) {
      final match = RegExp(
        r'^\s*(?:cookie\s*:\s*)?(\w+)\s*[:=]\s*(\S+)\s*$',
        caseSensitive: false,
      ).firstMatch(line);
      if (match != null) add(match[1], match[2]);
    }
  }
  return result;
}
