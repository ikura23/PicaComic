import 'dart:convert';

bool isEhHost(String host) => const {
  'e-hentai.org',
  'www.e-hentai.org',
  'exhentai.org',
  'forums.e-hentai.org',
  'api.e-hentai.org',
}.contains(host.toLowerCase());

String? ehBanMessage(Object? data) {
  final String text;
  if (data is List<int>) {
    text = utf8.decode(data.take(4096).toList(), allowMalformed: true);
  } else if (data is String) {
    text = data.length > 4096 ? data.substring(0, 4096) : data;
  } else {
    return null;
  }
  final plain = text
      .replaceAll(
        RegExp(r'<[^>]*>|&nbsp;|&#160;|\uFEFF', caseSensitive: false),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final expiry = RegExp(
    r'\b(?:(?:the |your |this )?ban )?(?:will )?expires? in\s*:?\s*|\b(?:remaining(?: ban)? time|time remaining)\s*[:=]?\s*',
    caseSensitive: false,
  ).firstMatch(plain);
  final banned = RegExp(
    r'\b(?:(?:your|this|the) )?IP(?: address| range)?(?: \([^)]{1,50}\)| [\da-f:.]+)? (?:has been|is|was) (?:temporarily |currently )?(?:banned|blocked)\b',
    caseSensitive: false,
  ).hasMatch(plain);
  if (!banned &&
      !(expiry != null &&
          RegExp(r'\bIP\b', caseSensitive: false).hasMatch(plain) &&
          RegExp(r'\bban\b', caseSensitive: false).hasMatch(plain))) {
    return null;
  }
  final start =
      expiry?.end ??
      RegExp(
        r'\b(?:banned|blocked) for\s+(?=\d)',
        caseSensitive: false,
      ).firstMatch(plain)?.end;
  const prefix = 'EH 已封禁当前 IP';
  const unknown = '$prefix，站点未提供剩余时间。';
  if (start == null) return unknown;
  final remaining = plain.substring(start).split(RegExp(r'[.!。]')).first;
  final clock = RegExp(
    r'^(\d{1,4}):([0-5]\d):([0-5]\d)\b',
  ).firstMatch(remaining);
  if (clock != null) {
    return '$prefix，剩余 ${clock[1]} 小时 ${clock[2]} 分钟 ${clock[3]} 秒。';
  }
  const units = {'d': '天', 'h': '小时', 'm': '分钟', 's': '秒'};
  final parts = <String>[];
  final duration = RegExp(
    r'^(?:about |approximately )?(\d{1,6})\s*(days?|hours?|hrs?|minutes?|mins?|seconds?|secs?|[dhms])(?=\b|\d)',
    caseSensitive: false,
  );
  var rest = remaining;
  while (parts.length < 4) {
    final match = duration.firstMatch(rest);
    if (match == null) break;
    parts.add('${match[1]} ${units[match[2]![0].toLowerCase()]}');
    rest = rest
        .substring(match.end)
        .replaceFirst(RegExp(r'^[,\s]*(?:and\s+)?', caseSensitive: false), '');
  }
  return parts.isEmpty ? unknown : '$prefix，剩余 ${parts.join(' ')}。';
}

String? ehResponseError(Object? body) {
  final ban = ehBanMessage(body);
  if (ban != null) return ban;
  if (body is! String ||
      body.isEmpty ||
      body.startsWith('<') ||
      body.startsWith('{') ||
      body.startsWith('[')) {
    return null;
  }
  if (body.contains('IP')) {
    return 'EH 返回了 IP 相关提示，未确认封禁。请检查站点、登录状态和网络。';
  }
  return null;
}
