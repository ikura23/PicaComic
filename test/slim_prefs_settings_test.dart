import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('全局设置具名访问器', () {
    test('保留旧版数字索引、默认值与补齐值', () {
      final short = <String>['keep'];
      expect(GlobalSettingAccessors.theme.read(short), '0');
      expect(short, ['keep']);

      GlobalSettingAccessors.downloadPath.write(short, '/downloads');
      expect(short.length, 23);
      expect(short.sublist(1, 22), everyElement(''));
      expect(short[22], '/downloads');

      GlobalSettingAccessors.proxy.write(short, '127.0.0.1:7890');
      expect(short[8], '127.0.0.1:7890');
      expect(short[7], '');

      expect(GlobalSettingAccessors.fluentUi.index, 91);
      expect(GlobalSettingAccessors.liquidGlassNav.index, 103);
      expect(GlobalSettingAccessors.webDavConfig.index, 45);
      expect(GlobalSettingAccessors.disableSyncFields.index, 100);
    });

    test('具名读写保持 settings 长度与备份字段格式', () {
      final original = List<String>.from(appdata.settings);
      addTearDown(() => appdata.settings = original);

      final length = appdata.settings.length;
      appdata.appSettings.proxy = '127.0.0.1:7890';
      appdata.appSettings.downloadPath = r'D:\downloads';
      appdata.appSettings.languageCode = 'tw';
      appdata.appSettings.webDavConfig = 'https://dav.example/u;p;/path';
      appdata.appSettings.webDavVersion = '7';
      appdata.appSettings.disableSyncFields = '1, 2';

      expect(appdata.settings.length, length);
      expect(appdata.settings[8], '127.0.0.1:7890');
      expect(appdata.settings[22], r'D:\downloads');
      expect(appdata.settings[50], 'tw');
      expect(appdata.settings[45], 'https://dav.example/u;p;/path');
      expect(appdata.settings[46], '7');
      expect(appdata.settings[100], '1, 2');

      final backup = appdata.toJson();
      final backupSettings = backup['settings'] as List;
      expect(backupSettings[8], '127.0.0.1:7890');
      expect(backupSettings[22], r'D:\downloads');
      expect(backupSettings[50], 'tw');
      expect(backupSettings[45], 'https://dav.example/u;p;/path');
      expect(backupSettings[46], '7');
      expect(backupSettings[100], '1, 2');

      const request = WebDavSettingsRequest(
        url: 'https://dav.example',
        username: 'u',
        password: 'p',
        path: '/path',
        disableSync: '1, 2',
        autoSync: false,
        upload: true,
      );
      expect(request.config, 'https://dav.example;u;p;/path');
    });
  });

  group('全局设置页重复回调与无效注释', () {
    final source = File('lib/pages/settings/settings_page.dart').readAsStringSync();

    test('清除缓存只保留一个异步回调实现', () {
      expect(
        RegExp(r'await CacheManager\(\)\.clear\(\);').allMatches(source).length,
        1,
      );
      expect(source, contains('Future<void> _clearCache()'));
      expect(
        RegExp(r'\bon(?:Tap|Pressed): _clearCache').allMatches(source).length,
        greaterThanOrEqualTo(3),
      );
      expect(
        '_buildStorageActionRow'.allMatches(source).length,
        greaterThanOrEqualTo(10),
      );
    });

    test('OHOS 废弃图标注释块已移除且平台分支保持', () {
      expect(source, isNot(contains('_OhosPlatformPainter')));
      expect(source, contains('Platform.isIOS'));
      expect(source, contains('Platform.isAndroid'));
      expect(source, contains('Platform.isMacOS'));
      expect(source, contains('Platform.isLinux'));
      expect(source, contains('Platform.isWindows'));
    });

    test('清除缓存行 Material 仅尾部按钮触发，Fluent 保持原行与按钮入口', () {
      final start = source.indexOf('Widget _buildClearCacheRow()');
      final end = source.indexOf('Widget _buildDataHeaderRow()');
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final clearCacheRow = source.substring(start, end);
      final fluentStart = clearCacheRow.indexOf('if (App.isFluent)');
      final materialStart =
          clearCacheRow.indexOf('return ListTile(', fluentStart);
      expect(fluentStart, greaterThanOrEqualTo(0));
      expect(materialStart, greaterThan(fluentStart));
      final fluentBranch = clearCacheRow.substring(fluentStart, materialStart);
      final materialBranch = clearCacheRow.substring(materialStart);
      expect('onPressed: _clearCache'.allMatches(fluentBranch).length, 2);
      expect(clearCacheRow, isNot(contains('onTap: _clearCache')));
      final materialButton = materialBranch.indexOf('ElevatedButton(');
      expect(materialButton, greaterThanOrEqualTo(0));
      expect(
        'onPressed: _clearCache'.allMatches(materialBranch).length,
        1,
      );
      expect(
        materialBranch.substring(0, materialButton),
        isNot(contains('onTap:')),
      );
      expect(
        materialBranch.substring(materialButton),
        contains('onPressed: _clearCache'),
      );
    });
  });
}
