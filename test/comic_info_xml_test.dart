import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/utils/comic_info_xml.dart';

void main() {
  group('ComicInfo.xml 元数据生成与解析测试', () {
    test('完整元数据往返序列化与特殊字符转义正确', () {
      const origin = ComicInfoMetadata(
        title: '测试 & <漫画> "A"',
        alternateTitle: 'Test Comic',
        author: '作者甲',
        summary: '简介包含 <标签> & 引号',
        tags: ['全彩', 'full color', '汉化'],
        web: 'https://e-hentai.org/g/123456/abcdef0123/',
        pageCount: 42,
        languageIso: 'zh',
      );
      final xml = origin.toXmlString();
      expect(xml.contains('&amp;'), isTrue);
      expect(xml.contains('&lt;漫画&gt;'), isTrue);

      final parsed = ComicInfoMetadata.parseXmlString(xml);
      expect(parsed, isNotNull);
      expect(parsed!.title, '测试 & <漫画> "A"');
      expect(parsed.alternateTitle, 'Test Comic');
      expect(parsed.author, '作者甲');
      expect(parsed.summary, '简介包含 <标签> & 引号');
      expect(parsed.tags, containsAll(['全彩', 'full color', '汉化']));
      expect(parsed.web, 'https://e-hentai.org/g/123456/abcdef0123/');
      expect(parsed.pageCount, 42);
      expect(parsed.languageIso, 'zh');
    });

    test('无效文本返回 null', () {
      expect(ComicInfoMetadata.parseXmlString('plain text'), isNull);
    });
  });
}
