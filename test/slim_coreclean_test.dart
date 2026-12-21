import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/global_state.dart';
import 'package:pica_comic/utils/zip_utils.dart';

class _ProbeState extends State<StatefulWidget> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

List<int> _zipWithZip64DataDescriptor(String name, List<int> bytes) {
  final encodedName = utf8.encode(name);
  final crc32 = archive.getCrc32(bytes);
  final out = archive.OutputStream();

  // 本地文件头：bit 3 置位，CRC 与长度放在 24 字节 ZIP64 数据描述符中。
  out.writeUint32(0x04034b50);
  out.writeUint16(45);
  out.writeUint16(0x0808);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint32(0);
  out.writeUint32(0);
  out.writeUint32(0);
  out.writeUint16(encodedName.length);
  out.writeUint16(0);
  out.writeBytes(encodedName);
  out.writeBytes(bytes);

  out.writeUint32(0x08074b50);
  out.writeUint32(crc32);
  out.writeUint64(bytes.length);
  out.writeUint64(bytes.length);

  final centralDirectoryOffset = out.length;
  out.writeUint32(0x02014b50);
  out.writeUint16(20);
  out.writeUint16(45);
  out.writeUint16(0x0808);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint32(crc32);
  out.writeUint32(bytes.length);
  out.writeUint32(bytes.length);
  out.writeUint16(encodedName.length);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint32(0);
  out.writeUint32(0);
  out.writeBytes(encodedName);
  final centralDirectorySize = out.length - centralDirectoryOffset;

  out.writeUint32(0x06054b50);
  out.writeUint16(0);
  out.writeUint16(0);
  out.writeUint16(1);
  out.writeUint16(1);
  out.writeUint32(centralDirectorySize);
  out.writeUint32(centralDirectoryOffset);
  out.writeUint16(0);
  return out.getBytes();
}

void main() {
  group('GlobalState 使用共享 Pair 注册表', () {
    test('注册、重复键、查找失败与注销保持原语义', () {
      final first = _ProbeState();
      final second = _ProbeState();
      addTearDown(() {
        GlobalState.unregister(first);
        GlobalState.unregister(second);
      });
      GlobalState.register(first, 'a');
      GlobalState.register(second, 'a');
      GlobalState.register(second, 'b');

      expect(identical(GlobalState.find<_ProbeState>('a'), first), isTrue);
      expect(GlobalState.findOrNull<_ProbeState>('missing'), isNull);
      expect(
        () => GlobalState.find<_ProbeState>('missing'),
        throwsException,
      );

      GlobalState.unregister(first, 'a');
      expect(identical(GlobalState.find<_ProbeState>('a'), second), isTrue);
      GlobalState.unregister(second, 'a');
      expect(GlobalState.findOrNull<_ProbeState>('a'), isNull);
      expect(identical(GlobalState.findOrNull<_ProbeState>('b'), second), isTrue);
    });
  });

  group('备份核心条目判定', () {
    test('核心文件与非核心附属条目分类不变', () {
      for (final name in [
        'appdata',
        'local_favorite.db',
        'history.db',
        'cookies.db',
        'download.db',
        'nested/history.db',
      ]) {
        expect(kBackupCoreFiles.contains(name.split('/').last), isTrue);
        expect(isOptionalBackupFile(name), isFalse, reason: name);
      }
      for (final name in [
        'details_cache.db',
        'chapter_comments/1.json',
        'comic_comments/2.json',
        'local_add_comic/3.json',
      ]) {
        expect(isOptionalBackupFile(name), isTrue, reason: name);
      }
    });
  });

  group('便携 ZIP 写入与解压回归', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pica-slim-coreclean-');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('createPortableZipWriter 产物可被备份解压与漫画提取读取', () async {
      final image = File('${root.path}/page.jpg');
      await image.writeAsBytes([1, 2, 3]);
      final zipPath = '${root.path}/sample.zip';
      final writer = createPortableZipWriter(zipPath);
      await writer.addFile('pages/page.jpg', image.path);
      await writer.close();

      final restored = Directory('${root.path}/restored');
      await extractPortableZipFile(zipPath, restored.path);
      expect(
        await File('${restored.path}/pages/page.jpg').readAsBytes(),
        [1, 2, 3],
      );

      final pages = Directory('${root.path}/pages');
      expect(await extractComicArchive([zipPath, pages.path]), 1);
      expect(await File('${pages.path}/0.jpg').readAsBytes(), [1, 2, 3]);
    });

    test('portable 写入器的三字节条目可被备份解压与漫画提取读取', () async {
      final image = File('${root.path}/page.jpg');
      await image.writeAsBytes([1, 2, 3]);
      final zipPath = '${root.path}/portable.zip';
      final writer = createPortableZipWriter(zipPath, portable: true);
      await writer.addFile('pages/page.jpg', image.path);
      await writer.close();

      final restored = Directory('${root.path}/restored-portable');
      await extractPortableZipFile(zipPath, restored.path);
      expect(
        await File('${restored.path}/pages/page.jpg').readAsBytes(),
        [1, 2, 3],
      );

      final pages = Directory('${root.path}/pages-portable');
      expect(await extractComicArchive([zipPath, pages.path]), 1);
      expect(await File('${pages.path}/0.jpg').readAsBytes(), [1, 2, 3]);
    });

    test('ZIP64 数据描述符的三字节条目按中央目录长度与 CRC 校验通过', () async {
      final zipPath = '${root.path}/zip64-descriptor.zip';
      await File(zipPath).writeAsBytes(
        _zipWithZip64DataDescriptor('pages/page.jpg', [1, 2, 3]),
      );

      final restored = Directory('${root.path}/restored-zip64');
      await extractPortableZipFile(zipPath, restored.path);
      expect(
        await File('${restored.path}/pages/page.jpg').readAsBytes(),
        [1, 2, 3],
      );

      final pages = Directory('${root.path}/pages-zip64');
      expect(await extractComicArchive([zipPath, pages.path]), 1);
      expect(await File('${pages.path}/0.jpg').readAsBytes(), [1, 2, 3]);
    });
  });
}
