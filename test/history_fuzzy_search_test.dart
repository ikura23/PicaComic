import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history_search_index.dart';

void main() {
  group('历史记录宽泛模糊搜索测试', () {
    test('支持按书名、作者、标签与空格多词组合同时匹配', () {
      final doc = HistorySearchDoc(
        title: '[汉化组] 夏日海滩物语',
        author: '山田太郎',
        tags: const ['female:swimsuit', 'full_color', '纯爱'],
        includeTagCnTranslation: false,
      );

      expect(doc.matchesQuery('海滩'), isTrue);
      expect(doc.matchesQuery('山田'), isTrue);
      expect(doc.matchesQuery('swimsuit'), isTrue);
      expect(doc.matchesQuery('fullcolor'), isTrue);
      expect(doc.matchesQuery('山田 纯爱'), isTrue);
      expect(doc.matchesQuery('海滩 swimsuit'), isTrue);
      expect(doc.matchesQuery('山田 不存在的词'), isFalse);
    });

    test('支持漏字子序列模糊匹配与长词拼写 1 字符容错', () {
      final doc = HistorySearchDoc(
        title: '异世界冒险者公会日志',
        author: 'Kurokawa',
        tags: const ['fantasy', 'schoolgirl'],
        includeTagCnTranslation: false,
      );

      // 漏字子序列：跳过中间字符仍命中
      expect(doc.matchesQuery('异世公会'), isTrue);
      // 长词 1 字符拼写容错
      expect(doc.matchesQuery('kurokwa'), isTrue);
      expect(doc.matchesQuery('fantazy'), isTrue);
      // 差异过大不误命中
      expect(doc.matchesQuery('cyberpunk'), isFalse);
    });

    test('全角半角与大小写归一化', () {
      final doc = HistorySearchDoc(
        title: 'ＡＢＣ　Test Story',
        author: 'AuthorX',
        tags: const ['Tag_One'],
        includeTagCnTranslation: false,
      );
      expect(doc.matchesQuery('abc story'), isTrue);
      expect(doc.matchesQuery('authorx tagone'), isTrue);
    });
  });
}
