import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pica_comic/pages/settings/app_updater.dart';
import 'package:pica_comic/request/clients/download_http_client.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:pica_comic/utils/version.dart';

List<InstallationType> _platformTypes({
  bool isOhos = false,
  bool isWindows = false,
  bool isLinux = false,
  bool isMacOS = false,
  bool isIOS = false,
  bool isAndroid = false,
}) {
  return installationTypesForPlatform(
    isOhos: isOhos,
    isWindows: isWindows,
    isLinux: isLinux,
    isMacOS: isMacOS,
    isIOS: isIOS,
    isAndroid: isAndroid,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SemVer 共享解析与两套更新策略', () {
    test('规范化拆分与数字段解析保持原行为', () {
      expect(
        splitSemVer(' v5.2.0-test.1+500 '),
        ['5', '2', '0', 'test', '1'],
      );
      expect(splitSemVer('V5.2.1'), ['5', '2', '1']);
      expect(semVerNumber(['5', '02', 'x', 'hotfix'], 0), 5);
      expect(semVerNumber(['5', '02', 'x', 'hotfix'], 1), 2);
      expect(semVerNumber(['5', '02', 'x', 'hotfix'], 2), 0);
      expect(semVerNumber(['5'], 10), 0);
    });

    test('needUpdate 全段比较与 compareSemVer 预发布策略互不替代', () {
      expect(needUpdate('5.2.0', 'v5.2.1'), isTrue);
      expect(needUpdate('5.2.0', 'v5.2.0'), isFalse);
      expect(needUpdate('5.2.0+50000', '5.2.0'), isFalse);
      expect(needUpdate('5.2.0', '5.2.0+50000'), isFalse);
      expect(needUpdate('5.2.0', '5.2.0-test.1'), isTrue);
      expect(needUpdate('5.2.0-test.1', '5.2.0'), isFalse);
      expect(needUpdate('5.2.0', '5.2.0-hotfix'), isFalse);
      expect(needUpdate('5.2.0-hotfix', '5.2.0'), isFalse);
      expect(needUpdate('5.2.0-test.26121706', '5.2.0'), isFalse);
      expect(needUpdate('5.2.0', '5.2.0.1'), isTrue);

      expect(compareSemVer('5.2.0-test.1', '5.2.0'), isFalse);
      expect(compareSemVer('5.2.0-hotfix', '5.2.0'), isTrue);
      expect(compareSemVer('5.2.0', '5.2.0-hotfix'), isFalse);
      expect(compareSemVer('v5.2.1+99', 'V5.2.0+1'), isTrue);
      expect(compareSemVer('V5.2.0', 'v5.2'), isFalse);
    });
  });

  group('更新器安装类型与下载过滤', () {
    test('安装类型中文描述逐项保持一致', () {
      const expected = {
        InstallationType.windowsMsix: 'Windows MSIX 包',
        InstallationType.windowsPortable: 'Windows 便携版 (ZIP)',
        InstallationType.linuxDeb: 'Linux DEB 包',
        InstallationType.linuxTar: 'Linux TAR 包',
        InstallationType.macosDmg: 'macOS DMG 镜像',
        InstallationType.androidApk: 'Android APK',
        InstallationType.ios: 'iOS ipa',
        InstallationType.ohos: 'OHOS HAP',
        InstallationType.unknown: '未知安装类型',
      };
      expected.forEach((type, description) {
        expect(getInstallationTypeDescription(type), description);
      });
    });

    test('平台类型顺序与优先级保持不变', () {
      expect(_platformTypes(), isEmpty);
      expect(_platformTypes(isOhos: true, isWindows: true), [
        InstallationType.ohos,
      ]);
      expect(_platformTypes(isWindows: true), [
        InstallationType.windowsMsix,
        InstallationType.windowsPortable,
      ]);
      expect(_platformTypes(isLinux: true), [
        InstallationType.linuxDeb,
        InstallationType.linuxTar,
      ]);
      expect(_platformTypes(isMacOS: true), [InstallationType.macosDmg]);
      expect(_platformTypes(isIOS: true), [InstallationType.ios]);
      expect(_platformTypes(isAndroid: true), [InstallationType.androidApk]);
    });

    test('历史版本只保留当前平台存在非空下载地址的类型', () {
      final assets = <dynamic>[
        {
          'name': 'PicaComic_windows_5.2.1.msix',
          'browser_download_url': 'https://example.com/app.msix',
        },
        {
          'name': 'PicaComic_windows_5.2.1.zip',
          'browser_download_url': 'https://example.com/app.zip',
        },
        {
          'name': 'PicaComic_linux_5.2.1.deb',
          'browser_download_url': 'https://example.com/app.deb',
        },
        {
          'name': 'PicaComic_linux_5.2.1.tar.gz',
          'browser_download_url': 'https://example.com/app.tar.gz',
        },
        {
          'name': 'PicaComic_macos_5.2.1.dmg',
          'browser_download_url': 'https://example.com/app.dmg',
        },
        {
          'name': 'PicaComic_ohos_5.2.1_signed.hap',
          'browser_download_url': 'https://example.com/app.hap',
        },
        {
          'name': 'PicaComic_android_arm64_5.2.1_sign.apk',
          'mirror_download_url': 'https://mirror.example/app.apk',
        },
      ];

      expect(
        getDownloadableInstallationTypes(assets, _platformTypes(isWindows: true)),
        [
          InstallationType.windowsMsix,
          InstallationType.windowsPortable,
        ],
      );
      expect(
        getDownloadableInstallationTypes(assets, _platformTypes(isLinux: true)),
        isEmpty,
      );
      expect(
        getDownloadableInstallationTypes(assets, _platformTypes(isIOS: true)),
        isEmpty,
      );
      expect(
        getDownloadableInstallationTypes(assets, _platformTypes(isMacOS: true)),
        [InstallationType.macosDmg],
      );
      expect(
        getDownloadableInstallationTypes(assets, _platformTypes(isOhos: true)),
        [InstallationType.ohos],
      );
      expect(
        getDownloadableInstallationTypes(assets, _platformTypes(isAndroid: true)),
        [InstallationType.androidApk],
      );
      expect(
        getDownloadableInstallationTypes(
          [
            {
              'name': 'PicaComic_windows_5.2.1.zip',
              'browser_download_url': '',
            },
          ],
          [InstallationType.windowsPortable],
        ),
        isEmpty,
      );
    });

    test('Android 资产优先使用镜像地址并保持变体排序', () {
      final assets = <dynamic>[
        {
          'name': 'PicaComic_android_universal_5.2.1.apk',
          'browser_download_url': 'https://example.com/universal.apk',
        },
        {
          'name': 'PicaComic_android_arm64-v8a_5.2.1_sign.apk',
          'mirror_download_url': 'https://mirror.example/arm64.apk',
          'browser_download_url': 'https://example.com/arm64.apk',
        },
        {
          'name': 'PicaComic_android_x86_64_5.2.1.apk',
          'browser_download_url': 'https://example.com/x86.apk',
        },
      ];
      final preferred = getPreferredAndroidApkAssets(assets);
      expect(
        preferred.map((asset) => asset['name']),
        [
          'PicaComic_android_arm64-v8a_5.2.1_sign.apk',
          'PicaComic_android_universal_5.2.1.apk',
          'PicaComic_android_x86_64_5.2.1.apk',
        ],
      );
      expect(
        getUpdateDownloadUrlFromAsset(preferred.first),
        'https://mirror.example/arm64.apk',
      );
    });

    testWidgets('安装类型选项显示统一描述并响应点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InstallationTypeOptionTile(
              type: InstallationType.linuxDeb,
              onTap: () {
                tapped = true;
              },
            ),
          ),
        ),
      );

      expect(find.text('Linux DEB 包'), findsOneWidget);
      expect(find.byIcon(Icons.download), findsOneWidget);
      expect(find.byIcon(Icons.arrow_forward_ios), findsOneWidget);
      await tester.tap(find.text('Linux DEB 包'));
      expect(tapped, isTrue);
    });
  });

  group('下载 HTTP 客户端错误映射', () {
    test('非 unknown 使用 message 或缺省未知文案', () {
      final badResponse = DioException(
        requestOptions: RequestOptions(path: 'https://example.com'),
        type: DioExceptionType.badResponse,
        message: 'bad response',
      );
      expect(mapDownloadHttpError(badResponse), 'bad response');

      final noMessage = DioException(
        requestOptions: RequestOptions(path: 'https://example.com'),
        type: DioExceptionType.connectionTimeout,
      );
      expect(mapDownloadHttpError(noMessage), '未知'.tl);
    });

    test('unknown 使用 toString 第二行或 Network Error 回退', () {
      final unknown = DioException(
        requestOptions: RequestOptions(path: 'https://example.com'),
        type: DioExceptionType.unknown,
        error: Exception('boom'),
      );
      final expected =
          unknown.toString().split('\n').elementAtOrNull(1) ?? 'Network Error';
      expect(mapDownloadHttpError(unknown), expected);
    });
  });
}
