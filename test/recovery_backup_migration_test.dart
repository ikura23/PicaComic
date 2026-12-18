import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/data_migration.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-recovery-backup-');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('清单缺失 appdata 时按格式错误拦截，不泄漏文件系统异常', () async {
    final manifest = File(p.join(root.path, backupManifestName));
    await manifest.writeAsString(
      jsonEncode({'version': 1, 'files': <String, dynamic>{}}),
    );
    await expectLater(
      verifyBackupDirectory(root),
      throwsA(isA<FormatException>()),
    );
  });

  test('回滚快照包含搜索历史，导入新增的搜索历史会被撤销', () async {
    final dataDir = Directory(p.join(root.path, 'data'))..createSync();
    final searchHistory = File(p.join(dataDir.path, 'searchHistory.txt'));
    searchHistory.writeAsStringSync('旧关键词\n');
    final snapshot = MigrationRollbackSnapshot.create(dataDir.path);
    try {
      searchHistory.writeAsStringSync('被导入覆盖\n');
      snapshot.restore();
      expect(searchHistory.readAsStringSync(), '旧关键词\n');
    } finally {
      snapshot.dispose();
    }

    final freshDir = Directory(p.join(root.path, 'fresh'))..createSync();
    final fresh = MigrationRollbackSnapshot.create(freshDir.path);
    try {
      File(p.join(freshDir.path, 'searchHistory.txt')).writeAsStringSync('新增');
      fresh.restore();
      expect(
        File(p.join(freshDir.path, 'searchHistory.txt')).existsSync(),
        isFalse,
      );
    } finally {
      fresh.dispose();
    }
  });

  test('书库导入回滚恢复同名旧页并删除本次新增页', () async {
    final library = Directory(p.join(root.path, 'library'))..createSync();
    final input = Directory(p.join(root.path, 'input'))..createSync();
    File(p.join(library.path, 'book', '0.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old');
    File(p.join(input.path, 'book', '0.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('new');
    File(p.join(input.path, 'book', '1.jpg')).writeAsStringSync('added');
    final importer = DownloadImport(library);
    await importer.apply(input);
    expect(
      File(p.join(library.path, 'book', '0.jpg')).readAsStringSync(),
      'new',
    );
    await importer.rollback();
    expect(
      File(p.join(library.path, 'book', '0.jpg')).readAsStringSync(),
      'old',
    );
    expect(File(p.join(library.path, 'book', '1.jpg')).existsSync(), isFalse);
    await importer.dispose();
  });
}
