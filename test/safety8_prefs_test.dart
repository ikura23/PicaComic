import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('safety8_prefs_');
    App.dataPath = tempDir.path;
    App.cachePath = tempDir.path;
  });

  tearDownAll(() {
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    for (final entity in tempDir.listSync()) {
      if (entity is File) entity.deleteSync();
    }
  });

  group('磁盘旧设置逐项降级', () {
    test('非字符串槽位按原默认值填补，合法值与未知尾部完整保留', () async {
      final defaults = Appdata().settings;
      expect(defaults.length, 118);

      final raw = List<dynamic>.of(defaults);
      raw[0] = '0'; // 合法值覆盖默认 "1"，必须保留
      raw[1] = 123; // 非字符串 -> 原默认 "dd"
      raw[2] = null; // 非字符串 -> 原默认 "1"
      raw[3] = true; // 非字符串 -> 原默认 "0"
      raw[10] = null; // 旧首次使用记录 -> 原默认 "0"
      raw[13] = true; // 敏感生物识别不得变成 "true"/启用 -> 默认 "0"
      raw[22] = 456; // 下载目录 -> 原默认 ""
      raw[26] = 9; // 下载排序 -> 原默认 "00"
      raw[31] = 'https://example.org'; // 合法值保留
      raw[45] = ['https://dav.example']; // WebDAV 配置 -> 原默认 ""
      raw[50] = {'lang': 'tw'}; // 语言 -> 原默认 ""
      raw[82] = 1; // 内置源状态 -> 原默认 "000000"
      raw[91] = true; // Fluent UI -> 原默认 "0"
      raw[103] = '1'; // 合法值保留
      raw[106] = 1; // 忽略证书不得启用 -> 原默认 "0"
      raw[112] = true; // 请求日志不得启用 -> 原默认 "0"
      raw[116] = '0'; // 合法值覆盖默认 "1"，必须保留
      raw[117] = 999; // 字体家族非字符串 -> 原默认 ""
      raw.add('tail118'); // 未知尾部合法值保留
      raw.add(null); // 未知尾部损坏槽位按安全值填补
      raw.add('tail120');

      File('${App.dataPath}/settings')
          .writeAsStringSync(jsonEncode(raw), flush: true);

      final data = Appdata();
      await data.readSettings();

      expect(data.settings.length, 121);
      expect(data.settings[0], '0');
      expect(data.settings[1], 'dd');
      expect(data.settings[2], '1');
      expect(data.settings[3], '0');
      expect(data.settings[10], '0');
      expect(data.settings[13], '0');
      expect(data.settings[20], defaults[20]);
      expect(data.settings[22], '');
      expect(data.settings[26], '00');
      expect(data.settings[31], 'https://example.org');
      expect(data.settings[45], '');
      expect(data.settings[50], '');
      expect(data.settings[82], '000000');
      expect(data.settings[91], '0');
      expect(data.settings[103], '1');
      expect(data.settings[106], '0');
      expect(data.settings[112], '0');
      expect(data.settings[116], '0');
      expect(data.settings[117], '');
      expect(data.settings[118], 'tail118');
      expect(data.settings[119], '0');
      expect(data.settings[120], 'tail120');
      expect(data.settings, everyElement(isA<String>()));
    });

    test('全量非字符串旧文件不再整份回退且保持旧下标', () async {
      File('${App.dataPath}/settings')
          .writeAsStringSync(jsonEncode([null, 7, false, {'x': 1}]));

      final data = Appdata();
      await data.readSettings();

      expect(data.settings[0], '1');
      expect(data.settings[1], 'dd');
      expect(data.settings[2], '1');
      expect(data.settings[3], '0');
      expect(data.settings[26], '00');
      expect(data.settings[13], '0');
      expect(data.settings.length, greaterThanOrEqualTo(117));
    });
  });

  group('备份入口旧设置逐项降级', () {
    test('备份含非字符串时导入成功，合法值、本机敏感项与未知尾部保留', () async {
      final data = Appdata();
      data.settings[22] = r'D:\local\downloads';
      data.settings[13] = '0';
      data.settings[45] = 'https://dav.local';

      final raw = List<dynamic>.of(data.settings);
      raw[0] = '0';
      raw[1] = 123; // 非字符串 -> 默认 "dd"
      raw[2] = null; // 非字符串 -> 默认 "1"
      raw[3] = false; // 非字符串 -> 默认 "0"
      raw[13] = true; // 本机生物识别 "0" 必须保留
      raw[22] = 7; // 本机下载目录必须保留
      raw[26] = 9; // 非字符串 -> 默认 "00"
      raw[27] = '7'; // 合法值保留
      raw[45] = {'url': 'https://evil'}; // 非字符串 -> 默认 ""
      raw[50] = ['tw']; // 非字符串 -> 默认 ""
      raw[82] = 1; // 非字符串 -> 默认 "000000"
      raw[91] = true; // 非字符串 -> 默认 "0"
      raw[106] = 1; // 忽略证书不得启用 -> 默认 "0"
      raw[112] = true; // 请求日志不得启用 -> 默认 "0"
      raw[116] = '1'; // 合法值保留
      raw[117] = 'CustomFont'; // 合法字体名保留
      raw.add('tail118');
      raw.add(null);
      raw.add('tail120');

      final ok = await data.readDataFromJson({'settings': raw});

      expect(ok, isTrue);
      expect(data.settings.length, 121);
      expect(data.settings[0], '0');
      expect(data.settings[1], 'dd');
      expect(data.settings[2], '1');
      expect(data.settings[3], '0');
      expect(data.settings[13], '0');
      expect(data.settings[22], r'D:\local\downloads');
      expect(data.settings[26], '00');
      expect(data.settings[27], '7');
      expect(data.settings[45], '');
      expect(data.settings[50], '');
      expect(data.settings[82], '000000');
      expect(data.settings[91], '0');
      expect(data.settings[106], '0');
      expect(data.settings[112], '0');
      expect(data.settings[116], '1');
      expect(data.settings[117], 'CustomFont');
      expect(data.settings[118], 'tail118');
      expect(data.settings[119], '0');
      expect(data.settings[120], 'tail120');
      expect(data.settings, everyElement(isA<String>()));

      final persisted =
          jsonDecode(File('${App.dataPath}/settings').readAsStringSync())
              as List;
      expect(persisted.length, 121);
      expect(persisted[117], 'CustomFont');
      expect(persisted[118], 'tail118');
      expect(persisted[120], 'tail120');
      expect(persisted, everyElement(isA<String>()));
    });

    test('短本机列表导入更长备份保留高下标、跳过字段与安全默认', () async {
      final data = Appdata();
      data.settings = List<String>.filled(3, 'local', growable: true);
      data.settings[0] = 'L0';

      final incoming = List<String>.filled(120, '0');
      incoming[0] = 'R0';
      incoming[1] = 'R1';
      incoming[13] = '1'; // 本机缺失生物识别 -> 安全默认 "0"
      incoming[22] = r'X:\backup'; // 本机缺失下载目录 -> 安全默认 ""
      incoming[50] = 'R50';
      incoming[100] = '1, 110'; // 跳过 1 与未知高位 110
      incoming[110] = 'REMOTE110';
      incoming[119] = 'tail119';

      final ok = await data.readDataFromJson({'settings': incoming});

      expect(ok, isTrue);
      expect(data.settings.length, 120);
      expect(data.settings[0], 'R0');
      expect(data.settings[1], 'local');
      expect(data.settings[13], '0');
      expect(data.settings[22], '');
      expect(data.settings[26], '00');
      expect(data.settings[50], 'R50');
      expect(data.settings[100], '1, 110');
      expect(data.settings[110], '0.0');
      expect(data.settings[117], '0');
      expect(data.settings[119], 'tail119');
    });

    test('设置非列表与非法 firstUse 仍整体拒绝且不改动当前设置', () async {
      final data = Appdata();
      final before = List<String>.of(data.settings);

      expect(await data.readDataFromJson({'settings': {'a': 1}}), isFalse);
      expect(data.settings, before);

      expect(
        await data.readDataFromJson({
          'settings': List<String>.of(before),
          'firstUse': false,
        }),
        isFalse,
      );
      expect(data.settings, before);
    });
  });
}
