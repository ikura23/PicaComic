import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/foundation/pair.dart';
import 'package:pica_comic/utils/tags_translation.dart';

const _originalTagsJsonSha256 =
    'c1ec6ad9de3724ad5692ae7987be824de7a3ba88d4d1b3643f22ecc75c5054cd';
const _originalTagsTwSha256 =
    'a3543bed43cef3421197d1e09abe5cb8c88f79d33a072293f2d45dcd5f7acd7c';
const _namespaceOrder = [
  'rows',
  'reclass',
  'language',
  'parody',
  'character',
  'group',
  'artist',
  'cosplayer',
  'male',
  'female',
  'mixed',
  'other',
];

Future<String> _loadAssetText(String name) async {
  final data = await rootBundle.load(name);
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  return utf8.decode(bytes);
}

String _canonicalSha256(Map<String, Map<String, String>> data) {
  return sha256.convert(utf8.encode(jsonEncode(data))).toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;

  setUp(() {
    originalLanguage = appdata.settings[50];
  });

  tearDown(() {
    appdata.settings[50] = originalLanguage;
  });

  test('繁体资源仅保留 825 项差异覆盖', () async {
    final base =
        TagsTranslation.parseTagData(await _loadAssetText('assets/tags.json'));
    final overlay = TagsTranslation.parseTagData(
        await _loadAssetText('assets/tags_tw.json'));

    expect(base.keys.toList(), _namespaceOrder);
    expect(overlay.keys.toList(), [
      'rows',
      'reclass',
      'language',
      'cosplayer',
      'male',
      'female',
      'mixed',
      'other',
    ]);
    expect(
      overlay.values.fold<int>(0, (sum, tags) => sum + tags.length),
      825,
    );
    for (final namespace in overlay.entries) {
      final baseTags = base[namespace.key]!;
      for (final tag in namespace.value.entries) {
        expect(baseTags, contains(tag.key));
        expect(baseTags[tag.key], isNot(tag.value));
      }
    }
  });

  test('差异覆盖重建后的繁体全表与旧资源规范化哈希一致', () async {
    final base =
        TagsTranslation.parseTagData(await _loadAssetText('assets/tags.json'));
    final overlay = TagsTranslation.parseTagData(
        await _loadAssetText('assets/tags_tw.json'));
    final merged = TagsTranslation.mergeTagData(base, overlay);

    expect(_canonicalSha256(base), _originalTagsJsonSha256);
    expect(_canonicalSha256(merged), _originalTagsTwSha256);
    expect(merged.keys.toList(), _namespaceOrder);
    expect(
      merged.values.fold<int>(0, (sum, tags) => sum + tags.length),
      33738,
    );
    for (final namespace in base.entries) {
      expect(merged[namespace.key]!.keys.toList(),
          namespace.value.keys.toList());
    }
    expect(merged['language']!['italian'], '義大利語');
    expect(merged['reclass']!['doujinshi'], '同人誌');
    expect(merged['parody']!['86'], base['parody']!['86']);
  });

  test('繁体加载、语言切换与标签搜索保持', () async {
    appdata.settings[50] = 'cn';
    await TagsTranslation.readData();
    expect('language:italian'.translateTagsToCN, '意大利语');
    expect('reclass:doujinshi'.translateTagsToCN, '同人志');
    expect(TagsTranslation.languageTranslations['italian'], '意大利语');
    expect(matchesTag('意大利', 'italian', '意大利语'), isTrue);

    appdata.settings[50] = 'tw';
    await TagsTranslation.readData();
    expect('language:italian'.translateTagsToCN, '義大利語');
    expect('reclass:doujinshi'.translateTagsToCN, '同人誌');
    expect(TagsTranslation.languageTranslations['italian'], '義大利語');
    expect(matchesTag('義大利', 'italian', '義大利語'), isTrue);
    final suggestions = <Pair<String, TranslationType>>[];
    appendTagSuggestions('義大利', suggestions);
    expect(
      suggestions.any((pair) =>
          pair.left == 'italian' && pair.right == TranslationType.language),
      isTrue,
    );

    appdata.settings[50] = 'cn';
    await TagsTranslation.readData();
    expect('language:italian'.translateTagsToCN, '意大利语');
    expect(TagsTranslation.languageTranslations['italian'], '意大利语');
  });

  test('合并逻辑保留旧全量覆盖表的读取能力', () {
    final base = <String, Map<String, String>>{
      'rows': {'language': '语言', 'other': '其他'},
      'language': {'italian': '意大利语', 'english': '英语'},
    };
    final legacyFullTable = <String, Map<String, String>>{
      'rows': {'language': '語言', 'other': '其他'},
      'language': {'italian': '義大利語', 'english': '英语'},
    };

    final merged = TagsTranslation.mergeTagData(base, legacyFullTable);

    expect(merged.keys.toList(), ['rows', 'language']);
    expect(merged['rows']!.keys.toList(), ['language', 'other']);
    expect(merged['language']!.keys.toList(), ['italian', 'english']);
    expect(merged['rows']!['language'], '語言');
    expect(merged['rows']!['other'], '其他');
    expect(merged['language']!['italian'], '義大利語');
    expect(merged['language']!['english'], '英语');
    expect(base['rows']!['language'], '语言');
  });
}
