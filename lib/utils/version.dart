import 'dart:math';

List<String> splitSemVer(String version) {
  var value = version.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1);
  }
  // Build metadata does not affect precedence.
  return value.split('+').first.replaceFirst('-', '.').split('.');
}

int semVerNumber(List<String> parts, int index) {
  if (index >= parts.length) {
    return 0;
  }
  final match = RegExp(r'^\d+').firstMatch(parts[index]);
  if (match == null) {
    return 0;
  }
  return int.parse(match.group(0)!);
}

bool needUpdate(String localVersion, String remoteVersion) {
  final localVersionList = splitSemVer(localVersion);
  final remoteVersionList = splitSemVer(remoteVersion);
  final maxLength = max(localVersionList.length, remoteVersionList.length);
  for (var i = 0; i < maxLength; i++) {
    final localSegment = semVerNumber(localVersionList, i);
    final remoteSegment = semVerNumber(remoteVersionList, i);
    if (remoteSegment > localSegment) {
      return true;
    } else if (remoteSegment < localSegment) {
      return false;
    }
  }
  return false;
}
