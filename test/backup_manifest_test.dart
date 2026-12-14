import 'dart:convert';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/zip_utils.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';

void main() {
  late Directory root;
  late File config, page, manifest;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-manifest-');
    config = File('${root.path}/appdata');
    await config.writeAsString('{"backupFormat":1}');
    page = File('${root.path}/download/漫画/1.jpg');
    await page.create(recursive: true);
    await page.writeAsBytes([1, 2, 3]);
    manifest = File('${root.path}/$backupManifestName');
    await manifest.writeAsString(
      jsonEncode(
        await buildBackupManifest({
          'appdata': config,
          'download/漫画/1.jpg': page,
        }),
      ),
    );
  });
  tearDown(() => root.delete(recursive: true));
  test('生成真实 picadata，检查预览和解压后的全部文件', () async {
    final output = File('${root.path}/sample.picadata');
    final restored = Directory('${root.path}/restored');
    final result = await writeBackupArchive(
      root.path,
      '{"backupFormat":1,"settings":[]}',
      '${root.path}/download',
      output.path,
      portable: true,
    );
    expect(result, isNull);
    final preview = await inspectBackupFile(output.path);
    expect(preview.isValid, isTrue, reason: preview.errorMessage);
    await extractPortableZipFile(output.path, restored.path);
    await verifyBackupDirectory(restored);
    expect(await File('${restored.path}/download/漫画/1.jpg').readAsBytes(), [
      1,
      2,
      3,
    ]);
    expect(await page.readAsBytes(), [1, 2, 3]);
  });
  test('中文目录与正常清单完整往返', () async {
    await verifyBackupDirectory(root);
  });
  test('同长度损坏、缺页和未登记条目均失败', () async {
    await page.writeAsBytes([1, 2, 4]);
    await expectLater(verifyBackupDirectory(root), throwsFormatException);
    await page.delete();
    await expectLater(verifyBackupDirectory(root), throwsFormatException);
    await page.writeAsBytes([1, 2, 3]);
    await File('${root.path}/extra').writeAsString('x');
    await expectLater(verifyBackupDirectory(root), throwsFormatException);
  });
  test('新备份缺少清单时停止，旧版无清单仍可读', () async {
    await manifest.delete();
    await expectLater(verifyBackupDirectory(root), throwsFormatException);
    await config.writeAsString('{}');
    await verifyBackupDirectory(root);
  });
}
