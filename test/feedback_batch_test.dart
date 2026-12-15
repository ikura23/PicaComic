// 离线批量单测：漫画源去重防重入、历史搜索迁移补导、剪贴板 JM 号识别与画廊名占位符清洗。
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show Appdata, appdata;
import 'package:pica_comic/foundation/comic_source/comic_source.dart'
    show ComicSource;
import 'package:pica_comic/foundation/local_archive_service.dart'
    show stripLeadingNumericId;
import 'package:pica_comic/utils/clipboard_sanitizer.dart';
import 'package:pica_comic/utils/io_tools.dart' show parseSearchHistoryText;

/// 构造仅用于去重测试的假漫画源。
ComicSource _fakeSource(String key, String name) =>
    ComicSource.named(name: name, key: key, filePath: 'test');

void main() {
  late List<ComicSource> savedSources;
  late List<String> savedSettings;

  setUpAll(() {
    // 记录全局默认设置副本，供 tearDown 还原。
    savedSettings = List<String>.from(appdata.settings);
  });

  setUp(() {
    // 每个用例隔离全局漫画源列表，避免互相污染。
    savedSources = ComicSource.sources;
    ComicSource.sources = <ComicSource>[];
  });

  tearDown(() {
    ComicSource.sources = savedSources;
    appdata.settings = List<String>.from(savedSettings);
  });

  group('#1 漫画源去重防重入', () {
    test('deduplicateSourcesByKey 保留最后一个同 key 实例且顺序稳定', () {
      final a1 = _fakeSource('a', 'A1');
      final b1 = _fakeSource('b', 'B1');
      final a2 = _fakeSource('a', 'A2');
      final c1 = _fakeSource('c', 'C1');
      final b2 = _fakeSource('b', 'B2');
      final result = ComicSource.deduplicateSourcesByKey([a1, b1, a2, c1, b2]);
      // 顺序按首次出现位置固定，实例取最后一次出现的对象。
      expect(result.map((e) => e.key).toList(), ['a', 'b', 'c']);
      expect(result.map((e) => e.name).toList(), ['A2', 'B2', 'C1']);
      expect(identical(result[0], a2), isTrue);
      expect(identical(result[1], b2), isTrue);
      // 空列表与无重复列表保持原样。
      expect(ComicSource.deduplicateSourcesByKey([]), isEmpty);
      expect(
        ComicSource.deduplicateSourcesByKey([a1, b1]).map((e) => e.key).toList(),
        ['a', 'b'],
      );
    });

    test('registerOrReplaceSource 多次注册同 key 只保留 1 份', () {
      const keys = ['picacg', 'ehentai', 'jm', 'hitomi', 'htmanga', 'nhentai'];
      // 模拟内置源被连续注册两轮，不应出现 6×2 重复。
      for (var round = 0; round < 2; round++) {
        for (final key in keys) {
          ComicSource.registerOrReplaceSource(
            _fakeSource(key, '第${round + 1}轮-$key'),
          );
        }
      }
      expect(ComicSource.sources.length, 6);
      expect(ComicSource.sources.map((e) => e.key).toList(), keys);
      expect(
        ComicSource.sources.every((e) => e.name.startsWith('第2轮-')),
        isTrue,
      );
      // 同 key 再次注册仍只有一份，并原地替换为最新实例。
      final latest = _fakeSource('jm', '最新禁漫');
      ComicSource.registerOrReplaceSource(latest);
      expect(ComicSource.sources.length, 6);
      expect(ComicSource.sources.where((e) => e.key == 'jm').length, 1);
      expect(identical(ComicSource.sources[2], latest), isTrue);
      // 历史遗留的同 key 重复项会在注册时被一并清理。
      ComicSource.sources = [
        _fakeSource('jm', '旧1'),
        _fakeSource('jm', '旧2'),
      ];
      final fresh = _fakeSource('jm', '新');
      ComicSource.registerOrReplaceSource(fresh);
      expect(ComicSource.sources.length, 1);
      expect(identical(ComicSource.sources.single, fresh), isTrue);
    });
  });

  group('#2 历史搜索迁移与补导', () {
    test('mergeSearchHistory 去空白、保序去重且保留最新顺序', () {
      // 重复项保留最新出现的位置：a,b + a,c => b,a,c。
      expect(Appdata.mergeSearchHistory(['a', 'b'], ['a', 'c']), ['b', 'a', 'c']);
      // 空白项被剔除，重复项合并后只出现一次。
      expect(
        Appdata.mergeSearchHistory([' 旧词 ', '', '  '], ['新词', '旧词', ' 新词 ']),
        ['旧词', '新词'],
      );
      // 传入空列表（或仅空白）绝不清空已有搜索历史。
      expect(
        Appdata.mergeSearchHistory(['保留1', '保留2'], []),
        ['保留1', '保留2'],
      );
      expect(
        Appdata.mergeSearchHistory(['保留1', '保留2'], ['', '   ']),
        ['保留1', '保留2'],
      );
      // 已有历史为空时直接采用导入内容并去重。
      expect(Appdata.mergeSearchHistory([], ['x', 'x', 'y']), ['x', 'y']);
    });

    test('parseSearchHistoryText 解析 CRLF/LF、过滤空行并保序去重', () {
      // 混合 \r\n 与 \n，空行被过滤，重复项保留最新位置：词二,词一,词三。
      const raw = '词一\r\n\r\n词二\n  \n词一\r\n词三\n';
      expect(parseSearchHistoryText(raw), ['词二', '词一', '词三']);
      expect(parseSearchHistoryText('  \r\n\n  '), isEmpty);
    });

    test('autoDetectClipboardJm 默认开启（索引 116）并可来回切换', () {
      expect(appdata.settings.length, greaterThan(116));
      expect(appdata.settings[116], '1');
      expect(appdata.appSettings.autoDetectClipboardJm, isTrue);
      // 关闭后索引 116 写为 "0"。
      appdata.appSettings.autoDetectClipboardJm = false;
      expect(appdata.settings[116], '0');
      expect(appdata.appSettings.autoDetectClipboardJm, isFalse);
      // 再次开启恢复为 "1"。
      appdata.appSettings.autoDetectClipboardJm = true;
      expect(appdata.settings[116], '1');
      expect(appdata.appSettings.autoDetectClipboardJm, isTrue);
      // settings 越界（未初始化）时默认视为开启。
      final saved = appdata.settings;
      appdata.settings = <String>[];
      expect(appdata.appSettings.autoDetectClipboardJm, isTrue);
      appdata.settings = saved;
    });
  });

  group('#4 剪贴板 JM 号识别', () {
    test('extractStrictJmId 识别 6~7 位纯数字与带装饰的合法车牌', () {
      expect(extractStrictJmId('423456'), '423456');
      expect(extractStrictJmId('1234567'), '1234567');
      // 全角数字归一化为半角。
      expect(extractStrictJmId('４２３４５６'), '423456');
      // 夹杂 emoji / 占位符的拆分数字可拼回完整车牌。
      expect(extractStrictJmId('123🔥456'), '123456');
      expect(extractStrictJmId('JM 42★34·56'), '423456');
      expect(extractStrictJmId('车牌：123456'), '123456');
      expect(extractStrictJmId('   '), isNull);
    });

    test('extractStrictJmId 严格拒绝手机号、长数字、全零与普通 URL', () {
      // 11 位手机号、8~10 位长数字均不当作车牌。
      expect(extractStrictJmId('13812345678'), isNull);
      expect(extractStrictJmId('12345678'), isNull);
      expect(extractStrictJmId('1234567890'), isNull);
      // 全零数字无意义。
      expect(extractStrictJmId('000000'), isNull);
      // 普通 URL 中的数字片段直接拒绝。
      expect(extractStrictJmId('https://example.com/123456'), isNull);
    });
  });

  group('#5 画廊原名防和谐占位符清洗', () {
    test('sanitizePastedSearchText 清洗 emoji、零宽字符与占位符', () {
      final r1 = sanitizePastedSearchText('女🌸仆★咖*啡*厅');
      expect(r1.cleanedText, '女仆咖啡厅');
      expect(r1.wasCleaned, isTrue);
      expect(r1.jmId, isNull);

      final r2 = sanitizePastedSearchText('[作🔥者] 本子·原名');
      expect(r2.cleanedText, '[作者] 本子原名');
      expect(r2.wasCleaned, isTrue);
      expect(r2.jmId, isNull);

      // 零宽空格同样被清理。
      final r3 = sanitizePastedSearchText('女\u200B仆咖啡厅');
      expect(r3.cleanedText, '女仆咖啡厅');
      expect(r3.wasCleaned, isTrue);
    });

    test('sanitizePastedSearchText 不误伤日文长音符、连字符与正常括号', () {
      final jp = sanitizePastedSearchText('コーヒー');
      expect(jp.cleanedText, 'コーヒー');
      expect(jp.wasCleaned, isFalse);
      expect(jp.jmId, isNull);

      final en = sanitizePastedSearchText('[Author] Comic-01');
      expect(en.cleanedText, '[Author] Comic-01');
      expect(en.wasCleaned, isFalse);
      expect(en.jmId, isNull);
    });

    test('normalizeJmIdInput 统一归一化为纯数字车牌', () {
      expect(normalizeJmIdInput('jm423456'), '423456');
      expect(normalizeJmIdInput('JM423456'), '423456');
      expect(normalizeJmIdInput('423456'), '423456');
      expect(normalizeJmIdInput('000000'), isNull);
      expect(normalizeJmIdInput(''), isNull);
      // 命中车牌时 sanitizePastedSearchText 直接返回纯数字并标记已清洗。
      final plate = sanitizePastedSearchText('车牌：123456');
      expect(plate.jmId, '123456');
      expect(plate.cleanedText, '123456');
      expect(plate.wasCleaned, isTrue);
    });
  });

  group('#6 压缩包导入前导数字全覆盖清洗', () {
    test('stripLeadingNumericId 清除无空格括号/中文、gid-token 与短编号分隔符', () {
      expect(stripLeadingNumericId('123456[汉化组]标题'), '[汉化组]标题');
      expect(stripLeadingNumericId('1234【全彩】标题'), '【全彩】标题');
      expect(stripLeadingNumericId('1234567标题'), '标题');
      expect(stripLeadingNumericId('1234567-abcdef0123[汉化组]标题'), '[汉化组]标题');
      expect(stripLeadingNumericId('[1234567-abcdef0123] 标题'), '标题');
      expect(stripLeadingNumericId('01_标题'), '标题');
      expect(stripLeadingNumericId('123-标题'), '标题');
      expect(stripLeadingNumericId('[01]标题'), '标题');
      expect(stripLeadingNumericId('【123】标题'), '标题');
      expect(stripLeadingNumericId('#123 标题'), '标题');
      expect(stripLeadingNumericId('123456|标题'), '标题');
      expect(stripLeadingNumericId('123456·标题'), '标题');
    });

    test('stripLeadingNumericId 保护年份、小数书名、短空格与纯数字不被误伤', () {
      expect(stripLeadingNumericId('1984 George Orwell'), '1984 George Orwell');
      expect(stripLeadingNumericId('2024年度精选'), '2024年度精选');
      expect(stripLeadingNumericId('2.5次元的诱惑'), '2.5次元的诱惑');
      expect(stripLeadingNumericId('12 标题'), '12 标题');
      expect(stripLeadingNumericId('第12话 标题'), '第12话 标题');
      expect(stripLeadingNumericId('123456'), '123456');
    });
  });
}
