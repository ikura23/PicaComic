import 'package:pica_comic/foundation/local_archive_service.dart';

/// 本地漫画候选匹配的置信度。
enum LocalMatchConfidence { high, ambiguous, weak, none }

/// 候选匹配中检测到的歧义或冲突类型。
enum LocalMatchIssue {
  differentVolume,
  volumeUnknown,
  authorMismatch,
  authorUnknown,
  groupMismatch,
  groupUnknown,
  languageMismatch,
  tiedCandidates,
  partialTitle,
  weakTitle,
}

extension LocalMatchIssueLabel on LocalMatchIssue {
  String get label => switch (this) {
        LocalMatchIssue.differentVolume => '卷号不同',
        LocalMatchIssue.volumeUnknown => '候选未标注卷号',
        LocalMatchIssue.authorMismatch => '作者不一致',
        LocalMatchIssue.authorUnknown => '候选未提供作者',
        LocalMatchIssue.groupMismatch => '汉化版本不同',
        LocalMatchIssue.groupUnknown => '候选未标注汉化版本',
        LocalMatchIssue.languageMismatch => '语言/版本不同',
        LocalMatchIssue.tiedCandidates => '存在多个相近候选',
        LocalMatchIssue.partialTitle => '标题仅部分匹配',
        LocalMatchIssue.weakTitle => '标题相似度低',
      };
}

/// 单个候选的本地匹配评估结果（只使用本地标题、元数据与候选自身字段）。
class LocalMatchAssessment {
  const LocalMatchAssessment({
    required this.candidate,
    required this.score,
    required this.titleScore,
    required this.reasons,
    required this.issues,
    required this.order,
  });

  final LocalSourceMatchCandidate candidate;
  final int score;
  final int titleScore;
  final List<String> reasons;
  final List<LocalMatchIssue> issues;
  final int order;

  bool get hasConflict => issues.any(
        (issue) =>
            issue == LocalMatchIssue.differentVolume ||
            issue == LocalMatchIssue.authorMismatch ||
            issue == LocalMatchIssue.groupMismatch ||
            issue == LocalMatchIssue.languageMismatch ||
            issue == LocalMatchIssue.partialTitle ||
            issue == LocalMatchIssue.weakTitle,
      );

  String get confidenceLabel {
    if (hasConflict || score < 40) return '需核对';
    if (score >= 70) return '较匹配';
    return '低匹配';
  }
}

/// 一次本地候选匹配决策：包含排序后的候选、置信度与面向用户的中文说明。
class LocalMatchDecision {
  const LocalMatchDecision({
    required this.localTitle,
    required this.assessments,
    required this.confidence,
    required this.best,
    required this.issues,
    required this.summary,
  });

  final String localTitle;
  final List<LocalMatchAssessment> assessments;
  final LocalMatchConfidence confidence;
  final LocalMatchAssessment? best;
  final List<LocalMatchIssue> issues;
  final String summary;

  bool get isEmpty => assessments.isEmpty;

  /// 是否属于唯一且标题完全一致、无冲突的高置信本地推荐。
  ///
  /// 该标记只用于排序/提示；旧版本标题搜索仍必须由用户手动确认，
  /// 不得仅凭此评分自动写入或覆盖本地元数据。
  bool get canAutoApply =>
      confidence == LocalMatchConfidence.high &&
      best != null &&
      best!.titleScore >= 75 &&
      !best!.hasConflict;
}

/// 本地漫画信息匹配助手。
///
/// 只对调用方已经拿到的本地候选列表做纯本地评分，不访问网络、不修改漫画源；
/// 用于识别同名不同卷、作者不一致、汉化版本不同等歧义，避免弱匹配自动覆盖。
class LocalMatchAssistant {
  const LocalMatchAssistant._();

  static LocalMatchDecision evaluate({
    required String localTitle,
    String localFileName = '',
    LocalComicMetadata? existingMetadata,
    List<String> localTags = const [],
    required List<LocalSourceMatchCandidate> candidates,
  }) {
    final localRaw = <String>[
      localFileName,
      localTitle,
      if (existingMetadata != null) existingMetadata.title,
    ].where((e) => e.trim().isNotEmpty).join(' ');

    final localBase = _normalizeTitle(localTitle).isNotEmpty
        ? _normalizeTitle(localTitle)
        : _normalizeTitle(
            localFileName.isNotEmpty
                ? localFileName
                : (existingMetadata?.title ?? ''),
          );
    final localVolumes = _extractVolumes(localRaw);
    final localAuthors = _splitNames(existingMetadata?.author ?? '');
    final localGroups = _extractGroups(localRaw, localTags);
    final localLanguages = _extractLanguages(localRaw, localTags);
    final existingTags = <String>[
      ...?existingMetadata?.tags,
      ...localTags,
    ].map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty).toSet();

    if (candidates.isEmpty || localBase.isEmpty) {
      return LocalMatchDecision(
        localTitle: localTitle,
        assessments: const [],
        confidence: LocalMatchConfidence.none,
        best: null,
        issues: const [],
        summary: '未找到候选',
      );
    }

    final assessments = <LocalMatchAssessment>[];
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      final comic = candidate.comic;
      final rawCandidate = <String>[
        comic.title,
        comic.subTitle,
        ...comic.tags,
      ].where((e) => e.trim().isNotEmpty).join(' ');
      final candidateBase = _normalizeTitle(comic.title).isNotEmpty
          ? _normalizeTitle(comic.title)
          : _normalizeTitle(comic.subTitle);
      final titleScore = _scoreTitle(localBase, candidateBase);

      var score = titleScore;
      final reasons = <String>[];
      final issues = <LocalMatchIssue>[];

      if (titleScore <= 0) {
        _addIssue(issues, LocalMatchIssue.weakTitle);
      } else if (titleScore < 35) {
        _addIssue(issues, LocalMatchIssue.weakTitle);
        reasons.add('标题仅部分相似');
      } else if (titleScore >= 75) {
        reasons.add('标题完全一致');
      } else {
        _addIssue(issues, LocalMatchIssue.partialTitle);
        reasons.add('标题仅部分匹配');
      }

      // 卷/部/篇：本地与候选都标注时要求一致，本地有而候选缺失视为待确认。
      final candidateVolumes = _extractVolumes(rawCandidate);
      if (localVolumes.isNotEmpty && candidateVolumes.isNotEmpty) {
        if (localVolumes.intersection(candidateVolumes).isNotEmpty) {
          score += 15;
          reasons.add('卷号一致');
        } else {
          score -= 35;
          _addIssue(issues, LocalMatchIssue.differentVolume);
          reasons.add('卷号不同');
        }
      } else if (localVolumes.isNotEmpty && candidateVolumes.isEmpty) {
        score -= 10;
        _addIssue(issues, LocalMatchIssue.volumeUnknown);
        reasons.add('候选未标注卷号');
      }

      // 作者：本地已有作者时，与候选作者不一致必须降权并标记冲突。
      final candidateAuthors = _extractCandidateAuthors(candidate);
      if (localAuthors.isNotEmpty && candidateAuthors.isNotEmpty) {
        if (_namesOverlap(localAuthors, candidateAuthors)) {
          score += 15;
          reasons.add('作者一致');
        } else {
          score -= 30;
          _addIssue(issues, LocalMatchIssue.authorMismatch);
          reasons.add('作者不一致');
        }
      } else if (localAuthors.isNotEmpty && candidateAuthors.isEmpty) {
        score -= 5;
        _addIssue(issues, LocalMatchIssue.authorUnknown);
        reasons.add('候选未提供作者');
      }

      // 汉化组/制作组：优先比较方括号组名与候选标签中的 group/team 字段。
      final candidateGroups = _extractGroups(rawCandidate, comic.tags);
      if (localGroups.isNotEmpty && candidateGroups.isNotEmpty) {
        if (localGroups.intersection(candidateGroups).isNotEmpty) {
          score += 10;
          reasons.add('汉化版本一致');
        } else {
          score -= 25;
          _addIssue(issues, LocalMatchIssue.groupMismatch);
          reasons.add('汉化版本不同');
        }
      } else if (localGroups.isNotEmpty && candidateGroups.isEmpty) {
        score -= 8;
        _addIssue(issues, LocalMatchIssue.groupUnknown);
        reasons.add('候选未标注汉化版本');
      }

      // 语言/版本：双方都识别到时不允许互相冲突。
      final candidateLanguages = _extractLanguages(rawCandidate, comic.tags);
      if (localLanguages.isNotEmpty && candidateLanguages.isNotEmpty) {
        if (localLanguages.intersection(candidateLanguages).isNotEmpty) {
          score += 5;
          reasons.add('语言一致');
        } else {
          score -= 15;
          _addIssue(issues, LocalMatchIssue.languageMismatch);
          reasons.add('语言/版本不同');
        }
      }

      if (existingTags.isNotEmpty && comic.tags.isNotEmpty) {
        final overlap = comic.tags
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty && existingTags.contains(e))
            .length;
        if (overlap > 0) {
          score += overlap > 5 ? 5 : overlap;
          reasons.add('标签相符');
        }
      }

      final clamped = score < 0 ? 0 : (score > 100 ? 100 : score);
      assessments.add(
        LocalMatchAssessment(
          candidate: candidate,
          score: clamped,
          titleScore: titleScore,
          reasons: _uniqueStrings(reasons),
          issues: _uniqueIssues(issues),
          order: i,
        ),
      );
    }

    assessments.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.order.compareTo(b.order);
    });

    final best = assessments.first;
    final second = assessments.length > 1 ? assessments[1] : null;
    final decisionIssues = <LocalMatchIssue>[...best.issues];

    final tied = second != null &&
        second.titleScore >= 35 &&
        second.score >= 35 &&
        (best.score - second.score) < 10;
    if (tied) {
      _addIssue(decisionIssues, LocalMatchIssue.tiedCandidates);
    }

    LocalMatchConfidence confidence;
    String summary;
    if (best.titleScore < 35 || best.score < 35) {
      confidence = LocalMatchConfidence.weak;
      summary = '匹配度较低，请核对标题、卷号、作者与汉化版本后手动选择';
    } else if (best.titleScore >= 75 &&
        best.score >= 70 &&
        !best.hasConflict &&
        !tied) {
      confidence = LocalMatchConfidence.high;
      final author = best.candidate.comic.subTitle.trim();
      summary = '高置信匹配：${best.candidate.sourceName} · '
          '${best.candidate.comic.title}'
          '${author.isNotEmpty ? " · $author" : ""}';
    } else {
      confidence = LocalMatchConfidence.ambiguous;
      final labels = _uniqueIssues(decisionIssues).map((e) => e.label).toList();
      summary = labels.isEmpty
          ? '存在多个相近候选，请手动确认匹配项'
          : '存在歧义（${labels.join(' · ')}），请手动确认匹配项';
    }

    return LocalMatchDecision(
      localTitle: localTitle,
      assessments: List<LocalMatchAssessment>.unmodifiable(assessments),
      confidence: confidence,
      best: best,
      issues: List<LocalMatchIssue>.unmodifiable(_uniqueIssues(decisionIssues)),
      summary: summary,
    );
  }

  static int _scoreTitle(String localBase, String candidateBase) {
    if (localBase.isEmpty || candidateBase.isEmpty) return 0;
    if (localBase == candidateBase) return 75;
    final minLen =
        localBase.length < candidateBase.length ? localBase.length : candidateBase.length;
    final maxLen =
        localBase.length > candidateBase.length ? localBase.length : candidateBase.length;
    if (minLen >= 2 &&
        (localBase.contains(candidateBase) ||
            candidateBase.contains(localBase))) {
      final ratio = minLen / maxLen;
      final score = 40 + (10 * ratio).round();
      return score > 50 ? 50 : score;
    }
    final dice = _bigramDice(localBase, candidateBase);
    final score = (dice * 50).round();
    if (score > 50) return 50;
    return score < 12 ? 0 : score;
  }

  static double _bigramDice(String a, String b) {
    if (a == b) return 1;
    final ga = _bigrams(a);
    final gb = _bigrams(b);
    if (ga.isEmpty || gb.isEmpty) return 0;
    final counts = <String, int>{};
    for (final g in ga) {
      counts[g] = (counts[g] ?? 0) + 1;
    }
    var overlap = 0;
    for (final g in gb) {
      final c = counts[g] ?? 0;
      if (c > 0) {
        overlap++;
        counts[g] = c - 1;
      }
    }
    return (2 * overlap) / (ga.length + gb.length);
  }

  static List<String> _bigrams(String value) {
    final chars = value.runes.map(String.fromCharCode).toList();
    if (chars.length < 2) return chars;
    return [
      for (var i = 0; i < chars.length - 1; i++) '${chars[i]}${chars[i + 1]}',
    ];
  }

  static String _normalizeTitle(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return '';
    for (final ext in kLocalArchiveExtensions) {
      if (value.toLowerCase().endsWith(ext)) {
        value = value.substring(0, value.length - ext.length).trim();
      }
    }
    value = stripLeadingNumericId(value);
    value = value.replaceAll(
      RegExp(r'\[[^\]]*\]|【[^】]*】|\([^)]*\)|（[^）]*）'),
      ' ',
    );
    value = value.replaceAll(
      RegExp(r'第\s*[0-9零一二三四五六七八九十百两]+\s*[卷部册集话章回]'),
      ' ',
    );
    value = value.replaceAll(
      RegExp(r'(?:vol(?:ume)?)\s*\.?\s*\d+', caseSensitive: false),
      ' ',
    );
    value = value.replaceAll(
      RegExp(r'(?:^|[^a-z0-9])v\s*\d{1,3}(?![0-9])', caseSensitive: false),
      ' ',
    );
    value = value.replaceAll(
      RegExp(r'part\s*\.?\s*\d+', caseSensitive: false),
      ' ',
    );
    value = value.replaceAll(
      RegExp(r'(?:上卷|中卷|下卷|上集|下集|前篇|后篇|续篇|完结篇|番外)'),
      ' ',
    );
    value = value.toLowerCase();
    value = value.replaceAll(
      RegExp(r'[\s\-_.:：—–、|｜~～·,，/\\!！?？]+'),
      '',
    );
    return value;
  }

  static Set<String> _extractVolumes(String raw) {
    final text = raw.toLowerCase();
    final out = <String>{};
    final cn = RegExp(r'第\s*([0-9零一二三四五六七八九十百两]+)\s*[卷部册集话章回]');
    for (final m in cn.allMatches(text)) {
      final v = _normalizeNumber(m.group(1) ?? '');
      if (v.isNotEmpty) out.add('vol:$v');
    }
    final vol = RegExp(r'(?:vol(?:ume)?)\s*\.?\s*(\d{1,3})', caseSensitive: false);
    for (final m in vol.allMatches(text)) {
      final v = _normalizeNumber(m.group(1) ?? '');
      if (v.isNotEmpty) out.add('vol:$v');
    }
    final vShort = RegExp(
      r'(?:^|[^a-z0-9])v\s*(\d{1,3})(?![0-9])',
      caseSensitive: false,
    );
    for (final m in vShort.allMatches(text)) {
      final v = _normalizeNumber(m.group(1) ?? '');
      if (v.isNotEmpty) out.add('vol:$v');
    }
    final part = RegExp(r'part\s*\.?\s*(\d{1,3})', caseSensitive: false);
    for (final m in part.allMatches(text)) {
      final v = _normalizeNumber(m.group(1) ?? '');
      if (v.isNotEmpty) out.add('part:$v');
    }
    final named = RegExp(r'(上卷|中卷|下卷|上集|下集|前篇|后篇|续篇|完结篇|番外)');
    for (final m in named.allMatches(text)) {
      out.add('part:${m.group(1)}');
    }
    return out;
  }

  static String _normalizeNumber(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final ascii = int.tryParse(trimmed);
    if (ascii != null) return ascii.toString();
    const digits = <String, int>{
      '零': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    if (trimmed == '十') return '10';
    if (trimmed.contains('十')) {
      final parts = trimmed.split('十');
      final tens = parts[0].isEmpty ? 1 : (digits[parts[0]] ?? -1);
      final ones = parts.length > 1 && parts[1].isNotEmpty
          ? (digits[parts[1]] ?? -1)
          : 0;
      if (tens >= 0 && ones >= 0) return (tens * 10 + ones).toString();
      return trimmed;
    }
    final single = digits[trimmed];
    return single == null ? trimmed : single.toString();
  }

  static List<String> _splitNames(String raw) {
    if (raw.trim().isEmpty) return const [];
    return raw
        .split(RegExp(r'[,，、/&;；|]+'))
        .map(_normalizeName)
        .where((e) => e.isNotEmpty && e != '未知' && e != 'unknown')
        .toList();
  }

  static String _normalizeName(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-_.:：—–、|｜~～·,，/\\()\[\]【】（）]+'), '');
  }

  static List<String> _extractCandidateAuthors(LocalSourceMatchCandidate candidate) {
    final out = <String>[
      ..._splitNames(candidate.comic.subTitle),
      ..._taggedValues(candidate.comic.tags, const {
        'artist',
        'artists',
        'author',
        'authors',
        'writer',
      }),
    ];
    return _uniqueStrings(out);
  }

  static Set<String> _extractGroups(String raw, List<String> tags) {
    final out = <String>{};
    final bracket = RegExp(r'[\[【\(（]([^\]】\)）]{1,48})[\]】\)）]');
    for (final m in bracket.allMatches(raw)) {
      final token = m.group(1)?.trim() ?? '';
      if (token.isEmpty) continue;
      if (_isGroupToken(token)) {
        final normalized = _normalizeName(token);
        if (normalized.isNotEmpty) out.add(normalized);
      }
    }
    out.addAll(
      _taggedValues(tags, const {
        'group',
        'groups',
        'circle',
        'team',
        'scan',
        'scanner',
        '汉化组',
      }).map(_normalizeName).where((e) => e.isNotEmpty),
    );
    return out;
  }

  static bool _isGroupToken(String token) {
    final lower = token.toLowerCase();
    if (RegExp(r'^(?:c|cm|comic1)\d{2,3}$').hasMatch(lower)) return false;
    if (RegExp(r'^(?:vol|v|part|ch|chapter)\s*\.?\s*\d+$').hasMatch(lower)) {
      return false;
    }
    if (RegExp(r'^\d+$').hasMatch(lower)) return false;
    if (_languageToken(lower).isNotEmpty) return false;
    if (RegExp(
      r'^(?:全彩|无修|无码|高清|合集|单行本|数字版|中文|漢化|汉化|翻译|翻譯|繁體|简体|translated|chinese|raw)$',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return false;
    }
    return RegExp(
      r'汉化组|漢化組|汉化|漢化|翻譯|翻译|字幕|组$|社$|team|scan|circle|studio|works',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  static Set<String> _extractLanguages(String raw, List<String> tags) {
    final out = <String>{};
    final bracket = RegExp(r'[\[【\(（]([^\]】\)）]{1,48})[\]】\)）]');
    final tokens = <String>[
      ...bracket.allMatches(raw).map((m) => m.group(1) ?? ''),
      ...tags,
    ];
    for (final token in tokens) {
      final lang = _languageToken(token.trim().toLowerCase());
      if (lang.isNotEmpty) out.add(lang);
    }
    return out;
  }

  static String _languageToken(String token) {
    if (token.isEmpty) return '';
    if (RegExp(
      r'(?:^|[\s:：])(?:language|lang)?[:：]?\s*(?:chinese|zh|中文|简中|繁中|简体|繁体)$',
    ).hasMatch(token)) {
      return 'zh';
    }
    if (RegExp(
      r'(?:^|[\s:：])(?:language|lang)?[:：]?\s*(?:japanese|jp|日本語|日文|日语|raw)$',
    ).hasMatch(token)) {
      return 'ja';
    }
    if (RegExp(
      r'(?:^|[\s:：])(?:language|lang)?[:：]?\s*(?:english|en|英文|英语)$',
    ).hasMatch(token)) {
      return 'en';
    }
    if (RegExp(r'^(?:中文|汉化|汉化版|简体|繁体|简中|繁中|chinese|zh|translated)$')
        .hasMatch(token)) {
      return 'zh';
    }
    if (RegExp(r'^(?:日文|日语|日本語|japanese|jp|raw)$').hasMatch(token)) {
      return 'ja';
    }
    if (RegExp(r'^(?:英文|英语|english|en)$').hasMatch(token)) {
      return 'en';
    }
    return '';
  }

  static List<String> _taggedValues(List<String> tags, Set<String> keys) {
    final out = <String>[];
    for (final tag in tags) {
      final trimmed = tag.trim();
      if (trimmed.isEmpty) continue;
      final idx = trimmed.indexOf(RegExp(r'[:：]'));
      if (idx <= 0) continue;
      final key = trimmed.substring(0, idx).trim().toLowerCase();
      if (!keys.contains(key)) continue;
      final value = trimmed.substring(idx + 1).trim();
      if (value.isNotEmpty) out.add(value);
    }
    return out;
  }

  static bool _namesOverlap(List<String> a, List<String> b) {
    for (final x in a) {
      for (final y in b) {
        if (x == y) return true;
        final minLen = x.length < y.length ? x.length : y.length;
        if (minLen >= 2 && (x.contains(y) || y.contains(x))) return true;
      }
    }
    return false;
  }

  static void _addIssue(List<LocalMatchIssue> issues, LocalMatchIssue issue) {
    if (!issues.contains(issue)) issues.add(issue);
  }

  static List<LocalMatchIssue> _uniqueIssues(List<LocalMatchIssue> issues) {
    final out = <LocalMatchIssue>[];
    for (final issue in issues) {
      if (!out.contains(issue)) out.add(issue);
    }
    return out;
  }

  static List<String> _uniqueStrings(List<String> values) {
    final out = <String>[];
    for (final value in values) {
      if (value.isNotEmpty && !out.contains(value)) out.add(value);
    }
    return out;
  }
}
