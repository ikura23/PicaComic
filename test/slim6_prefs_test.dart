import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> originalSettings;
  setUp(() {
    originalSettings = List<String>.from(appdata.settings);
  });
  tearDown(() {
    appdata.settings = originalSettings;
  });

  group('第六批具名设置访问器', () {
    test('高频设置复用既有访问器，短列表读取按旧默认值补齐', () {
      appdata.settings = ['keep'];
      expect(appdata.appSettings.theme, 0);
      expect(appdata.settings.length, 28);
      expect(appdata.settings[0], 'keep');
      expect(appdata.settings.sublist(1, 28), everyElement('0'));

      appdata.settings = ['keep'];
      expect(appdata.appSettings.darkMode, 0);
      expect(appdata.settings.length, 33);
      expect(appdata.settings.sublist(1, 33), everyElement('0'));

      appdata.settings = ['keep'];
      expect(appdata.appSettings.downloadPath, '');
      expect(appdata.settings.length, 23);
      expect(appdata.settings.sublist(1, 23), everyElement(''));

      appdata.settings = [];
      expect(appdata.appSettings.proxy, '0');
      expect(appdata.settings.length, 9);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.biometricAuthEnabled, false);
      expect(appdata.settings.length, 14);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.fluentUiEnabled, false);
      expect(appdata.settings.length, 92);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.liquidGlassEnabled, false);
      expect(appdata.settings.length, 104);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.languageCode, '');
      expect(appdata.appSettings.webDavConfig, '');
      expect(appdata.appSettings.webDavVersion, '0');
      expect(appdata.appSettings.disableSyncFields, '');
      expect(appdata.settings, isEmpty);
    });

    test('具名入口写入保持旧索引与备份字段格式', () {
      appdata.settings = List<String>.from(originalSettings);
      final originalLength = appdata.settings.length;

      appdata.appSettings.theme = 7;
      appdata.appSettings.darkMode = 2;
      appdata.appSettings.proxy = '127.0.0.1:7890';
      appdata.appSettings.downloadPath = r'D:\downloads';
      appdata.appSettings.languageCode = 'tw';
      appdata.appSettings.webDavConfig = 'https://dav.example/u;p;/path';
      appdata.appSettings.webDavVersion = '7';
      appdata.appSettings.disableSyncFields = '1, 2';
      appdata.appSettings.biometricAuthEnabled = true;
      appdata.appSettings.fluentUiEnabled = true;
      appdata.appSettings.liquidGlassEnabled = true;

      expect(appdata.settings.length, originalLength);
      expect(appdata.settings[8], '127.0.0.1:7890');
      expect(appdata.settings[13], '1');
      expect(appdata.settings[22], r'D:\downloads');
      expect(appdata.settings[27], '7');
      expect(appdata.settings[32], '2');
      expect(appdata.settings[45], 'https://dav.example/u;p;/path');
      expect(appdata.settings[46], '7');
      expect(appdata.settings[50], 'tw');
      expect(appdata.settings[91], '1');
      expect(appdata.settings[100], '1, 2');
      expect(appdata.settings[103], '1');

      final backup = appdata.toJson();
      final backupSettings = backup['settings'] as List;
      expect(backupSettings.length, originalLength);
      expect(backupSettings[8], '127.0.0.1:7890');
      expect(backupSettings[13], '1');
      expect(backupSettings[22], r'D:\downloads');
      expect(backupSettings[27], '7');
      expect(backupSettings[32], '2');
      expect(backupSettings[45], 'https://dav.example/u;p;/path');
      expect(backupSettings[46], '7');
      expect(backupSettings[50], 'tw');
      expect(backupSettings[91], '1');
      expect(backupSettings[100], '1, 2');
      expect(backupSettings[103], '1');
    });
  });

  group('成组设置读写保留旧索引默认值与格式', () {
    test('缺失项按各自旧补齐值补到对应索引', () {
      appdata.settings = [];
      expect(appdata.appSettings.comicsListDisplayType, 0);
      expect(appdata.settings.length, 26);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.homePageHistoryDisplayType, 0);
      expect(appdata.settings.length, 97);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.enableClockAndBatteryInfoInReader, false);
      expect(appdata.settings.length, 99);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.showChapterCommentsAtEnd, false);
      expect(appdata.settings.length, 100);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.followUpdatesFolder, '');
      expect(appdata.settings.length, 102);
      expect(appdata.settings, everyElement(''));

      appdata.settings = [];
      expect(appdata.appSettings.saveChapterCommentsOnDownload, false);
      expect(appdata.settings.length, 103);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.saveComicCommentsOnDownload, false);
      expect(appdata.settings.length, 105);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.refreshRateMode, '0');
      expect(appdata.settings.length, 39);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.comicDisplayMode, '0,1.0');
      expect(appdata.settings.length, 45);
      expect(appdata.settings, everyElement('0,1.0'));

      appdata.settings = [];
      expect(appdata.appSettings.showTileFavoriteBadge, false);
      expect(appdata.settings.length, 73);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.showTileHistoryBadge, false);
      expect(appdata.settings.length, 74);
      expect(appdata.settings, everyElement('0'));

      appdata.settings = [];
      expect(appdata.appSettings.downloadSort, '00');
      expect(appdata.settings.length, 27);
      expect(appdata.settings, everyElement('00'));

      appdata.settings = [];
      expect(appdata.appSettings.autoLanguageFilter, '0');
      expect(appdata.settings.length, 70);
      expect(appdata.settings, everyElement('0'));
    });

    test('成组写入落到旧索引并保留值归一化', () {
      appdata.settings = List<String>.filled(117, '0', growable: true);

      appdata.appSettings.comicsListDisplayType = 1;
      appdata.appSettings.hideReadInList = true;
      appdata.appSettings.homePageHistoryDisplayType = 2;
      expect(appdata.settings[96], '0');
      appdata.appSettings.homePageHistoryDisplayType = 1;
      appdata.appSettings.enableClockAndBatteryInfoInReader = true;
      appdata.appSettings.showChapterCommentsAtEnd = true;
      appdata.appSettings.followUpdatesFolder = '/updates';
      appdata.appSettings.saveChapterCommentsOnDownload = true;
      appdata.appSettings.saveComicCommentsOnDownload = true;
      appdata.appSettings.refreshRateMode = '60';
      appdata.appSettings.comicDisplayMode = '1,2.0';
      appdata.appSettings.showTileFavoriteBadge = true;
      appdata.appSettings.showTileHistoryBadge = true;
      appdata.appSettings.downloadSort = '21';
      appdata.appSettings.autoLanguageFilter = '1';
      appdata.appSettings.autoDetectClipboardJm = false;

      expect(appdata.settings[25], '1');
      expect(appdata.settings[93], '1');
      expect(appdata.settings[96], '1');
      expect(appdata.settings[98], '1');
      expect(appdata.settings[99], '1');
      expect(appdata.settings[101], '/updates');
      expect(appdata.settings[102], '1');
      expect(appdata.settings[104], '1');
      expect(appdata.settings[38], '60');
      expect(appdata.settings[44], '1,2.0');
      expect(appdata.settings[72], '1');
      expect(appdata.settings[73], '1');
      expect(appdata.settings[26], '21');
      expect(appdata.settings[69], '1');
      expect(appdata.settings[116], '0');

      expect(appdata.appSettings.comicsListDisplayType, 1);
      expect(appdata.appSettings.hideReadInList, true);
      expect(appdata.appSettings.homePageHistoryDisplayType, 1);
      expect(appdata.appSettings.enableClockAndBatteryInfoInReader, true);
      expect(appdata.appSettings.showChapterCommentsAtEnd, true);
      expect(appdata.appSettings.followUpdatesFolder, '/updates');
      expect(appdata.appSettings.saveChapterCommentsOnDownload, true);
      expect(appdata.appSettings.saveComicCommentsOnDownload, true);
      expect(appdata.appSettings.refreshRateMode, '60');
      expect(appdata.appSettings.comicDisplayMode, '1,2.0');
      expect(appdata.appSettings.showTileFavoriteBadge, true);
      expect(appdata.appSettings.showTileHistoryBadge, true);
      expect(appdata.appSettings.downloadSort, '21');
      expect(appdata.appSettings.autoLanguageFilter, '1');

      appdata.appSettings.downloadSort = '9';
      expect(appdata.settings[26], '00');
      appdata.appSettings.autoDetectClipboardJm = true;
      expect(appdata.settings[116], '1');
    });

    test('特殊缺省、越界保护与夹取行为保持不变', () {
      appdata.settings = ['x', 'y'];
      expect(appdata.appSettings.hideReadInList, false);
      expect(appdata.settings.length, 2);
      appdata.appSettings.hideReadInList = true;
      expect(appdata.settings.length, 94);
      expect(appdata.settings.sublist(2, 93), everyElement('0'));
      expect(appdata.settings[93], '1');

      appdata.settings = ['x'];
      expect(appdata.appSettings.hideReadThresholdInList, 100);
      expect(appdata.settings.length, 1);
      appdata.settings = List<String>.filled(95, '0', growable: true);
      appdata.settings[94] = '150';
      expect(appdata.appSettings.hideReadThresholdInList, 100);
      appdata.settings[94] = 'abc';
      expect(appdata.appSettings.hideReadThresholdInList, 100);
      appdata.appSettings.hideReadThresholdInList = -5;
      expect(appdata.settings[94], '0');
      appdata.appSettings.hideReadThresholdInList = 250;
      expect(appdata.settings[94], '100');

      appdata.settings = [];
      expect(appdata.appSettings.autoDetectClipboardJm, true);
      expect(appdata.settings, isEmpty);
      appdata.appSettings.autoDetectClipboardJm = false;
      expect(appdata.settings.length, 117);
      expect(appdata.settings.sublist(0, 117), everyElement('0'));
      appdata.appSettings.autoDetectClipboardJm = true;
      expect(appdata.settings[116], '1');
    });
  });

  group('设置页复用访问器并保留更新副作用', () {
    final pageSource =
        File('lib/pages/settings/settings_page.dart').readAsStringSync();
    final baseSource = File('lib/base.dart').readAsStringSync();

    test('base 复用既有具名访问器与统一补齐逻辑', () {
      for (final name in const [
        'theme',
        'darkMode',
        'proxy',
        'downloadPath',
        'authRequired',
        'fluentUi',
        'liquidGlassNav',
        'language',
        'webDavConfig',
        'webDavVersion',
        'disableSyncFields',
      ]) {
        expect(baseSource, contains('GlobalSettingAccessors.$name'));
      }
      expect(baseSource, contains('appdata._readGlobalSetting'));
      expect(baseSource, contains('appdata._writeGlobalSetting'));
      expect(baseSource, contains('_readAccessorBool'));
      expect(baseSource, contains('_writeAccessorBool'));
    });

    test('设置页不再直接读写已迁移索引', () {
      for (final index in const [8, 13, 22, 27, 32, 38, 50, 91, 102, 103]) {
        expect(
          RegExp('appdata\\.settings\\[$index\\]').hasMatch(pageSource),
          isFalse,
          reason: 'index $index 应通过具名访问器读写',
        );
      }
      expect(
        RegExp(r'appdata\.settings\[95\]').allMatches(pageSource).length,
        0,
        reason: '字体已迁至独立访问器 GlobalSettingAccessors.fontFamily(117)，不再触碰 95',
      );
      expect(pageSource, contains('GlobalSettingAccessors.fontFamily'));
      expect(pageSource, contains('String get _fontFamily'));
      expect(pageSource, contains('set _fontFamily'));
      for (final accessor in const [
        'appdata.appSettings.theme',
        'appdata.appSettings.darkMode',
        'appdata.appSettings.languageCode',
        'appdata.appSettings.biometricAuthEnabled',
        'appdata.appSettings.fluentUiEnabled',
        'appdata.appSettings.liquidGlassEnabled',
        'appdata.appSettings.saveChapterCommentsOnDownload',
        'appdata.appSettings.refreshRateMode',
      ]) {
        expect(pageSource, contains(accessor));
      }
    });

    test('外观互斥、写盘更新与平台分支保持', () {
      // 两种界面的冲突修正共用一个帧后回调。分别验证调用点与写回逻辑。
      const helper = '_scheduleDisableLiquidGlassIfConflict()';
      final start = pageSource.indexOf('bool $helper');
      expect(start, greaterThanOrEqualTo(0));
      final end = pageSource.indexOf('return true;', start);
      expect(end, greaterThan(start));
      final conflict = pageSource.substring(start, end);
      expect(conflict, contains('if (!_liquidGlassConflictFixScheduled)'));
      expect(conflict, contains('_liquidGlassConflictFixScheduled = true;'));
      expect('WidgetsBinding.instance.addPostFrameCallback'
          .allMatches(conflict), hasLength(1));
      expect(conflict, contains('_liquidGlassConflictFixScheduled = false;'));
      expect(conflict, contains('if (!mounted) return;'));
      expect(conflict, contains('appdata.appSettings.fluentUiEnabled'));
      expect(conflict, contains('appdata.appSettings.liquidGlassEnabled = false;'));
      expect(conflict, contains('appdata.updateSettings();'));
      expect(conflict, contains('MyApp.updater?.call();'));
      final controls = pageSource.substring(end);
      expect('if ($helper) return false;'.allMatches(controls), hasLength(2));
      expect('$helper;'.allMatches(controls), hasLength(1));
      for (final property in ['liquidGlassEnabled', 'fluentUiEnabled']) {
        expect('appdata.appSettings.$property = false;'.allMatches(controls),
            hasLength(2));
      }
      expect(
        'appdata.updateSettings();'.allMatches(pageSource).length,
        greaterThanOrEqualTo(20),
      );
      expect(
        'MyApp.updater?.call();'.allMatches(pageSource).length,
        greaterThanOrEqualTo(10),
      );
      expect(pageSource, contains('if (App.isAndroid)'));
      expect(pageSource, contains('if (App.isDesktop || App.isAndroid)'));
      expect(pageSource, contains('class _SettingsPageState'));
    });
  });
}
