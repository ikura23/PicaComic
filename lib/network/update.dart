import 'package:pica_comic/utils/version.dart';

/// 统一使用自有 GitHub 仓库，不再切回上游 Codeberg。
bool get _useCodeberg => false;

const _githubComicSourceRepositoryUrl =
    "https://raw.githubusercontent.com/ikura23/pica_configs/refs/heads/master/";
const _legacyGithubComicSourceRepositoryUrl =
    "https://raw.githubusercontent.com/ccbkv/pica_configs/refs/heads/master/";
const _codebergComicSourceRepositoryUrl =
    "https://codeberg.org/ccbkv/pica_configs/raw/branch/master/";

String get kProjectRepoUrl => "https://github.com/ikura23/PicaComic";
String get kProjectIssuesUrl => "$kProjectRepoUrl/issues";
String get kProjectReleasesApiUrl =>
    "https://api.github.com/repos/ikura23/PicaComic/releases";
String get kComicSourceRepositoryUrl => _useCodeberg
    ? _codebergComicSourceRepositoryUrl
    : _githubComicSourceRepositoryUrl;
String get kComicSourceHelpUrl => "$kProjectRepoUrl/blob/master/doc/comic_source.md";
String get kHtApiListUrl => _useCodeberg
    ? "https://codeberg.org/ccbkv/PicaComicapitxt/raw/branch/main/htmanga_api_list.txt"
    : "https://raw.githubusercontent.com/ccbkv/PicaComicapitxt/refs/heads/main/htmanga_api_list.txt";

String resolveComicSourceUrl(String url) {
  // Older catalogs used short branch paths, a double slash or a browser prefix.
  final legacy = RegExp(
    r'^(?:view-source:)?https://raw\.githubusercontent\.com/ccbkv/pica_configs/(?:refs/heads/)?master/+([\w.-]+\.js)$',
  ).firstMatch(url);
  if (legacy != null) return '$kComicSourceRepositoryUrl${legacy[1]}';
  if (_useCodeberg) {
    if (url.startsWith(_githubComicSourceRepositoryUrl)) {
      return url.replaceFirst(
          _githubComicSourceRepositoryUrl, _codebergComicSourceRepositoryUrl);
    }
    if (url.startsWith(_legacyGithubComicSourceRepositoryUrl)) {
      return url.replaceFirst(_legacyGithubComicSourceRepositoryUrl,
          _codebergComicSourceRepositoryUrl);
    }
  } else {
    if (url.startsWith(_codebergComicSourceRepositoryUrl)) {
      return url.replaceFirst(
          _codebergComicSourceRepositoryUrl, _githubComicSourceRepositoryUrl);
    }
    if (url.startsWith(_legacyGithubComicSourceRepositoryUrl)) {
      return url.replaceFirst(_legacyGithubComicSourceRepositoryUrl,
          _githubComicSourceRepositoryUrl);
    }
  }
  return url;
}

bool compareSemVer(String ver1, String ver2) {
  final v1 = splitSemVer(ver1);
  final v2 = splitSemVer(ver2);

  for (int i = 0; i < 3; i++) {
    int num1 = semVerNumber(v1, i);
    int num2 = semVerNumber(v2, i);

    if (num1 > num2) {
      return true;
    } else if (num1 < num2) {
      return false;
    }
  }

  var v14 = v1.elementAtOrNull(3);
  var v24 = v2.elementAtOrNull(3);

  if (v14 == null && v24 == 'test') return false;
  if (v14 != v24) {
    if (v14 == null && v24 != "hotfix") {
      return true;
    } else if (v14 == null) {
      return false;
    }
    if (v24 == null) {
      if (v14 == "hotfix") {
        return true;
      }
      return false;
    }
    return v14.compareTo(v24) > 0;
  }

  return false;
}
