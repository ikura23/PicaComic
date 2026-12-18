import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/local_match_assistant.dart';
import 'package:pica_comic/network/base_comic.dart';

LocalSourceMatchCandidate _candidate({
  String sourceKey = 'synthetic',
  String sourceName = '合成源',
  required String title,
  String author = '',
  List<String> tags = const [],
  String id = '1',
}) {
  return LocalSourceMatchCandidate(
    sourceKey: sourceKey,
    sourceName: sourceName,
    comic: CustomComic(
      title,
      author,
      '',
      id,
      tags,
      '',
      sourceKey,
    ),
  );
}

void main() {
  group('B04 本地信息匹配助手（纯本地候选）', () {
    test('唯一完全一致候选为高置信且可自动套用', () {
      final decision = LocalMatchAssistant.evaluate(
        localTitle: '测试作品',
        candidates: [
          _candidate(title: '测试作品', author: '作者甲'),
        ],
      );
      expect(decision.confidence, LocalMatchConfidence.high);
      expect(decision.canAutoApply, isTrue);
      expect(decision.best, isNotNull);
      expect(decision.best!.score, greaterThanOrEqualTo(75));
      expect(decision.best!.candidate.comic.title, '测试作品');
      expect(decision.issues, isEmpty);
      expect(decision.summary, contains('高置信匹配'));
    });

    test('同名不同卷按卷号区分，本地无卷号时为歧义且禁止自动套用', () {
      final vol2 = LocalMatchAssistant.evaluate(
        localTitle: '作品X 第2卷',
        candidates: [
          _candidate(title: '作品X 第1卷', author: '作者甲', id: 'v1'),
          _candidate(title: '作品X 第2卷', author: '作者甲', id: 'v2'),
        ],
      );
      expect(vol2.confidence, LocalMatchConfidence.high);
      expect(vol2.canAutoApply, isTrue);
      expect(vol2.best!.candidate.comic.id, 'v2');
      final vol1Assessment = vol2.assessments.firstWhere(
        (item) => item.candidate.comic.id == 'v1',
      );
      expect(vol1Assessment.issues, contains(LocalMatchIssue.differentVolume));
      expect(vol1Assessment.score, lessThan(vol2.best!.score));

      final unknownVolume = LocalMatchAssistant.evaluate(
        localTitle: '作品X',
        candidates: [
          _candidate(title: '作品X 第1卷', author: '作者甲', id: 'v1'),
          _candidate(title: '作品X 第2卷', author: '作者甲', id: 'v2'),
        ],
      );
      expect(unknownVolume.confidence, LocalMatchConfidence.ambiguous);
      expect(unknownVolume.canAutoApply, isFalse);
      expect(unknownVolume.issues, contains(LocalMatchIssue.tiedCandidates));
      expect(unknownVolume.summary, contains('手动确认'));
    });

    test('中文数字卷号与阿拉伯数字卷号等价', () {
      final decision = LocalMatchAssistant.evaluate(
        localTitle: '作品X 第二卷',
        candidates: [
          _candidate(title: '作品X 第2卷', author: '作者甲', id: 'v2'),
          _candidate(title: '作品X 第3卷', author: '作者甲', id: 'v3'),
        ],
      );
      expect(decision.confidence, LocalMatchConfidence.high);
      expect(decision.best!.candidate.comic.id, 'v2');
      expect(decision.best!.reasons, contains('卷号一致'));
    });

    test('作者不一致降权并判歧义，作者一致高置信', () {
      const localMeta = LocalComicMetadata(
        title: '作品A',
        author: '作者甲',
      );
      final mismatch = LocalMatchAssistant.evaluate(
        localTitle: '作品A',
        existingMetadata: localMeta,
        candidates: [
          _candidate(title: '作品A', author: '作者乙', id: 'wrong'),
        ],
      );
      expect(mismatch.confidence, LocalMatchConfidence.ambiguous);
      expect(mismatch.canAutoApply, isFalse);
      expect(mismatch.issues, contains(LocalMatchIssue.authorMismatch));

      final matched = LocalMatchAssistant.evaluate(
        localTitle: '作品A',
        existingMetadata: localMeta,
        candidates: [
          _candidate(title: '作品A', author: '作者甲', id: 'right'),
          _candidate(title: '作品A', author: '作者乙', id: 'wrong'),
        ],
      );
      expect(matched.confidence, LocalMatchConfidence.high);
      expect(matched.canAutoApply, isTrue);
      expect(matched.best!.candidate.comic.id, 'right');
      expect(matched.best!.reasons, contains('作者一致'));
    });

    test('汉化组不同判歧义，相同或未知时按规则处理', () {
      const localMeta = LocalComicMetadata(
        title: '[汉化组甲] 作品Y',
      );
      final sameGroup = LocalMatchAssistant.evaluate(
        localTitle: '[汉化组甲] 作品Y',
        existingMetadata: localMeta,
        candidates: [
          _candidate(title: '[汉化组甲] 作品Y', id: 'same'),
        ],
      );
      expect(sameGroup.confidence, LocalMatchConfidence.high);
      expect(sameGroup.canAutoApply, isTrue);
      expect(sameGroup.best!.reasons, contains('汉化版本一致'));

      final differentGroup = LocalMatchAssistant.evaluate(
        localTitle: '[汉化组甲] 作品Y',
        existingMetadata: localMeta,
        candidates: [
          _candidate(title: '[汉化组乙] 作品Y', id: 'other'),
        ],
      );
      expect(differentGroup.confidence, LocalMatchConfidence.ambiguous);
      expect(differentGroup.canAutoApply, isFalse);
      expect(
        differentGroup.issues,
        contains(LocalMatchIssue.groupMismatch),
      );

      final unknownGroup = LocalMatchAssistant.evaluate(
        localTitle: '作品Y',
        candidates: [
          _candidate(title: '[汉化组甲] 作品Y', id: 'g1'),
          _candidate(title: '[汉化组乙] 作品Y', id: 'g2'),
        ],
      );
      expect(unknownGroup.confidence, LocalMatchConfidence.ambiguous);
      expect(unknownGroup.canAutoApply, isFalse);
    });

    test('语言版本不同触发冲突提示且不自动套用', () {
      final mismatch = LocalMatchAssistant.evaluate(
        localTitle: '作品Z [中文]',
        candidates: [
          _candidate(title: '作品Z [English]', id: 'en'),
        ],
      );
      expect(mismatch.confidence, LocalMatchConfidence.ambiguous);
      expect(mismatch.canAutoApply, isFalse);
      expect(mismatch.issues, contains(LocalMatchIssue.languageMismatch));

      final matched = LocalMatchAssistant.evaluate(
        localTitle: '作品Z [中文]',
        candidates: [
          _candidate(title: '作品Z [中文]', id: 'zh'),
        ],
      );
      expect(matched.confidence, LocalMatchConfidence.high);
      expect(matched.best!.reasons, contains('语言一致'));
    });

    test('弱标题相似度不自动套用', () {
      final weak = LocalMatchAssistant.evaluate(
        localTitle: '完全不同的标题',
        candidates: [
          _candidate(title: '无关作品', author: '某作者'),
        ],
      );
      expect(weak.confidence, LocalMatchConfidence.weak);
      expect(weak.canAutoApply, isFalse);
      expect(weak.best!.issues, contains(LocalMatchIssue.weakTitle));
    });

    test('标题仅部分包含时即使作者一致也不自动套用', () {
      const localMeta = LocalComicMetadata(
        title: '作品X特别篇',
        author: '作者甲',
      );
      final decision = LocalMatchAssistant.evaluate(
        localTitle: '作品X特别篇',
        existingMetadata: localMeta,
        candidates: [
          _candidate(title: '作品X', author: '作者甲', id: 'partial'),
        ],
      );
      expect(decision.best!.titleScore, lessThan(75));
      expect(
        decision.best!.issues,
        contains(LocalMatchIssue.partialTitle),
      );
      expect(decision.confidence, isNot(LocalMatchConfidence.high));
      expect(decision.canAutoApply, isFalse);
      expect(decision.best!.score, lessThan(70));
    });

    test('合并元数据保留用户原有字段、原件标题与来源补齐', () {
      const existing = LocalComicMetadata(
        title: '本地原始标题',
        author: '本地作者',
        summary: '本地简介',
        tags: ['全彩', '汉化'],
      );
      const incoming = LocalComicMetadata(
        title: '来源标题',
        author: '来源作者',
        summary: '来源简介',
        tags: ['汉化', '新标签'],
        sourceKey: 'jm',
        comicId: '123',
        sourceUrl: 'https://example.invalid/album/123',
        matchedAt: 100,
      );

      final auto = LocalComicSourceEnricher.mergeMetadata(
        existing: existing,
        incoming: incoming,
        preferExistingDetails: true,
      );
      expect(auto.title, '本地原始标题');
      expect(auto.author, '本地作者');
      expect(auto.summary, '本地简介');
      expect(auto.tags, ['全彩', '汉化', '新标签']);
      expect(auto.sourceKey, 'jm');
      expect(auto.comicId, '123');

      final manual = LocalComicSourceEnricher.mergeMetadata(
        existing: existing,
        incoming: incoming,
        preferExistingDetails: false,
      );
      expect(manual.title, '本地原始标题');
      expect(manual.author, '来源作者');
      expect(manual.summary, '来源简介');
      expect(manual.tags, ['汉化', '新标签', '全彩']);
      expect(manual.sourceKey, 'jm');
    });

    test('自动合并遇到已有来源ID冲突时不覆盖来源身份，手动选择才可切换', () {
      const existing = LocalComicMetadata(
        title: '本地原始标题',
        author: '本地作者',
        sourceKey: 'jm',
        comicId: '123',
        sourceUrl: 'https://example.invalid/album/123',
      );
      const incoming = LocalComicMetadata(
        title: '来源标题',
        author: '来源作者',
        tags: ['来源标签'],
        sourceKey: 'nhentai',
        comicId: '456',
        sourceUrl: 'https://example.invalid/g/456/',
        matchedAt: 200,
      );

      final auto = LocalComicSourceEnricher.mergeMetadata(
        existing: existing,
        incoming: incoming,
        preferExistingDetails: true,
      );
      expect(auto.sourceKey, 'jm');
      expect(auto.comicId, '123');
      expect(auto.sourceUrl, 'https://example.invalid/album/123');
      expect(auto.author, '本地作者');
      expect(auto.tags, isEmpty);

      final sameSourceConflict = LocalComicSourceEnricher.mergeMetadata(
        existing: existing,
        incoming: const LocalComicMetadata(
          title: '来源标题',
          sourceKey: 'jm',
          comicId: '999',
          sourceUrl: 'https://example.invalid/album/999',
        ),
        preferExistingDetails: true,
      );
      expect(sameSourceConflict.sourceKey, 'jm');
      expect(sameSourceConflict.comicId, '123');
      expect(sameSourceConflict.sourceUrl, 'https://example.invalid/album/123');

      final manual = LocalComicSourceEnricher.mergeMetadata(
        existing: existing,
        incoming: incoming,
        preferExistingDetails: false,
      );
      expect(manual.sourceKey, 'nhentai');
      expect(manual.comicId, '456');
      expect(manual.sourceUrl, 'https://example.invalid/g/456/');
    });
  });
}
