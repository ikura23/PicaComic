// 26121718 第五批精简：跨平台文件导出/选择公共操作与平台识别回归。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/platform_utils.dart';
import 'package:pica_comic/utils/io_tools.dart';

const _fileSelectorChannel = MethodChannel('plugins.flutter.io/file_selector');
const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory workDir;
  late List<MethodCall> calls;
  String? savePath;
  List<String>? openPaths;
  Object? saveError;
  String? directoryPath;
  var caseIndex = 0;

  setUpAll(() async {
    tempRoot = await Directory.systemTemp.createTemp('pica-slim5-platform-');
  });

  tearDownAll(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  setUp(() async {
    workDir = await Directory(
      '${tempRoot.path}${Platform.pathSeparator}case_${caseIndex++}',
    ).create(recursive: true);
    calls = <MethodCall>[];
    savePath = null;
    openPaths = null;
    saveError = null;
    directoryPath = null;

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getSavePath':
          if (saveError != null) throw saveError!;
          return savePath;
        case 'getDirectoryPath':
          if (saveError != null) throw saveError!;
          return directoryPath;
        case 'openFile':
          return openPaths;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_pathProviderChannel, (call) async {
      switch (call.method) {
        case 'getTemporaryDirectory':
        case 'getApplicationSupportDirectory':
        case 'getApplicationCacheDirectory':
          return workDir.path;
      }
      return null;
    });
  });

  tearDown(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_fileSelectorChannel, null);
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    if (await workDir.exists()) {
      await workDir.delete(recursive: true);
    }
  });

  group('PlatformUtils.detectOhos', () {
    test('按系统名、版本与环境变量识别 OHOS/OpenHarmony', () {
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'OHOS',
          operatingSystemVersion: '',
          environment: const {},
        ),
        isTrue,
      );
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'OpenHarmony',
          operatingSystemVersion: '',
          environment: const {},
        ),
        isTrue,
      );
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'linux',
          operatingSystemVersion: 'OpenHarmony 5.0',
          environment: const {},
        ),
        isTrue,
      );
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'unknown',
          operatingSystemVersion: 'HarmonyOS NEXT',
          environment: const {},
        ),
        isTrue,
      );
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'linux',
          operatingSystemVersion: '',
          environment: const {'OpenHarmony_SDK': '1'},
        ),
        isTrue,
      );
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'linux',
          operatingSystemVersion: '',
          environment: const {'DEVICE_FLAVOR': 'OHOS'},
        ),
        isTrue,
      );
    });

    test('普通平台与无关环境变量不误判', () {
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'android',
          operatingSystemVersion: '13',
          environment: const {'PATH': '/system/bin'},
        ),
        isFalse,
      );
      expect(
        PlatformUtils.detectOhos(
          operatingSystem: 'windows',
          operatingSystemVersion: '10.0.19045',
          environment: const {'PATH': r'C:\Windows'},
        ),
        isFalse,
      );
    });
  });

  group('跨平台 PDF 导出', () {
    test('桌面另存为写出原字节并按 pdf 过滤、随后清理临时文件', () async {
      final source = File('${workDir.path}${Platform.pathSeparator}sample.pdf');
      final bytes = <int>[0x25, 0x50, 0x44, 0x46, 1, 2, 3, 4];
      await source.writeAsBytes(bytes);
      final target =
          File('${workDir.path}${Platform.pathSeparator}out${Platform.pathSeparator}chosen.pdf');
      await target.parent.create(recursive: true);
      savePath = target.path;

      expect(await exportPdf(source.path), isTrue);
      expect(await target.readAsBytes(), bytes);
      expect(await source.exists(), isFalse);

      final call = calls.singleWhere((item) => item.method == 'getSavePath');
      final args = call.arguments as Map;
      expect(args['suggestedName'], 'sample.pdf');
      final groups = args['acceptedTypeGroups'] as List;
      final group = groups.single as Map;
      expect(group['label'], 'pdf');
      expect(group['extensions'], ['pdf']);
    });

    test('取消保存返回 true 且仍清理临时 PDF', () async {
      final source = File('${workDir.path}${Platform.pathSeparator}cancel.pdf');
      await source.writeAsBytes([1, 2, 3]);
      savePath = null;

      expect(await exportPdf(source.path), isTrue);
      expect(await source.exists(), isFalse);
      expect(calls.single.method, 'getSavePath');
    });

    test('保存对话框异常返回 false 且保留 PDF 原字节', () async {
      final source = File('${workDir.path}${Platform.pathSeparator}fail.pdf');
      final bytes = <int>[1, 2, 3];
      await source.writeAsBytes(bytes);
      saveError = PlatformException(code: 'permission_denied');

      expect(await exportPdf(source.path), isFalse);
      expect(await source.readAsBytes(), bytes);
    });
  });

  group('跨平台文本数据导出', () {
    test('桌面按 UTF-8 写出选定文件并保留建议文件名', () async {
      const data = '{"标题":"漫画","value":1}\n';
      final target =
          File('${workDir.path}${Platform.pathSeparator}exported.json');
      await target.parent.create(recursive: true);
      savePath = target.path;

      await exportStringDataAsFile(data, 'book.json');
      expect(await target.readAsBytes(), utf8.encode(data));

      final call = calls.singleWhere((item) => item.method == 'getSavePath');
      expect((call.arguments as Map)['suggestedName'], 'book.json');
    });

    test('取消保存不创建目标文件', () async {
      savePath = null;
      await exportStringDataAsFile('payload', 'cancel.json');
      expect(calls.single.method, 'getSavePath');
      final files = await workDir
          .list(recursive: true)
          .where((item) => item is File)
          .cast<File>()
          .toList();
      expect(files, isEmpty);
    });

    test('保存对话框异常原样向上抛出', () async {
      saveError = PlatformException(code: 'denied');
      await expectLater(
        exportStringDataAsFile('payload', 'fail.json'),
        throwsA(isA<PlatformException>()),
      );
    });
  });

  group('跨平台文件选择公共操作', () {
    test('桌面备份选择按 picadata/zip 过滤并返回路径', () async {
      final picked =
          File('${workDir.path}${Platform.pathSeparator}backup.picadata');
      await picked.writeAsString('backup');
      openPaths = [picked.path];

      expect(await pickBackupFilePath(), picked.path);
      final call = calls.singleWhere((item) => item.method == 'openFile');
      final args = call.arguments as Map;
      expect(args['multiple'], isFalse);
      final group = (args['acceptedTypeGroups'] as List).single as Map;
      expect(group['label'], 'PicaComic Backup');
      expect(group['extensions'], ['picadata', 'zip']);
    });

    test('桌面备份选择取消返回 null', () async {
      openPaths = null;
      expect(await pickBackupFilePath(), isNull);
    });

    test('桌面读取文本文件按扩展名过滤并返回内容', () async {
      final dataFile =
          File('${workDir.path}${Platform.pathSeparator}favorites.json');
      await dataFile.writeAsString('{"name":"中文"}');
      openPaths = [dataFile.path];

      expect(
        await getDataFromUserSelectedFile(['json', 'txt']),
        '{"name":"中文"}',
      );
      final call = calls.singleWhere((item) => item.method == 'openFile');
      final args = call.arguments as Map;
      final group = (args['acceptedTypeGroups'] as List).single as Map;
      expect(group['label'], 'data');
      expect(group['extensions'], ['json', 'txt']);
    });

    test('桌面文本文件选择取消返回 null', () async {
      openPaths = null;
      expect(await getDataFromUserSelectedFile(['json']), isNull);
    });
  });

  test('saveLog 桌面复制日志到所选目录', () async {
    final outDir =
        Directory('${workDir.path}${Platform.pathSeparator}logs_out');
    await outDir.create(recursive: true);
    directoryPath = outDir.path;

    saveLog('export log content');
    final outFile = File('${outDir.path}${Platform.pathSeparator}logs.txt');
    for (var i = 0; i < 100; i++) {
      if (outFile.existsSync()) {
        try {
          if (outFile.readAsStringSync() == 'export log content') break;
        } catch (_) {}
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(await outFile.readAsString(), 'export log content');
    expect(
      calls.any((item) => item.method == 'getDirectoryPath'),
      isTrue,
    );
  });
}
