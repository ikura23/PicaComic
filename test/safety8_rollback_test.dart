import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/data_migration.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('pica-safety8-rollback-');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('恢复步骤异常逐项隔离，后续仍执行且不外抛', () async {
    final executed = <String>[];
    final errors = <String>[];
    final ok = await runRecoveryTasksIsolated(
      [
        RecoveryTask('syncOk', () {
          executed.add('syncOk');
        }),
        RecoveryTask('syncThrow', () {
          executed.add('syncThrow');
          throw StateError('sync-failure');
        }),
        RecoveryTask('asyncThrow', () async {
          executed.add('asyncThrow');
          await Future<void>.delayed(Duration.zero);
          throw StateError('async-failure');
        }),
        RecoveryTask('lastOk', () async {
          await Future<void>.delayed(Duration.zero);
          executed.add('lastOk');
        }),
      ],
      onError: (name, error, stack) {
        errors.add(name);
        throw StateError('logging-failure-must-be-isolated');
      },
    );

    expect(ok, isFalse);
    expect(
      executed,
      ['syncOk', 'syncThrow', 'asyncThrow', 'lastOk'],
    );
    expect(errors, ['syncThrow', 'asyncThrow']);
  });

  test('回滚失败提示包含真实快照与下载恢复材料路径', () {
    final message = buildRollbackFailureMessage(
      snapshotPath: p.join(root.path, 'migration_rollback_abc'),
      downloadRecoveryPath: p.join(root.path, 'download', '.restore-xyz'),
    );

    expect(message, contains('migration_rollback_abc'));
    expect(message, contains('.restore-xyz'));
    expect(message, contains('回滚快照'));
    expect(message, contains('下载恢复材料'));
  });

  test('无快照时不误报快照，下载材料路径仍单独列出', () {
    final noMaterial = buildRollbackFailureMessage();
    expect(noMaterial, isNot(contains('快照')));
    expect(noMaterial, contains('暂停同步'));

    final downloadOnly = buildRollbackFailureMessage(
      downloadRecoveryPath: p.join(root.path, 'download', '.restore-only'),
    );
    expect(downloadOnly, isNot(contains('快照')));
    expect(downloadOnly, contains('.restore-only'));
  });

  test('真实保留路径以磁盘现存目录为准，快照缺失不返回路径', () {
    final dataDir = Directory(p.join(root.path, 'data'))..createSync();
    File(p.join(dataDir.path, 'settings')).writeAsStringSync('OLD');
    final snapshot = MigrationRollbackSnapshot.create(dataDir.path);
    final retained = snapshot.retainedPath;
    expect(retained, isNotNull);
    expect(Directory(retained!).existsSync(), isTrue);
    expect(p.basename(retained).startsWith('migration_rollback_'), isTrue);

    snapshot.snapshotDir.deleteSync(recursive: true);
    expect(snapshot.retainedPath, isNull);
    expect(
      buildRollbackFailureMessage(snapshotPath: snapshot.retainedPath),
      isNot(contains('快照')),
    );

    final disposable = MigrationRollbackSnapshot.create(dataDir.path);
    expect(disposable.retainedPath, isNotNull);
    disposable.dispose();
    expect(disposable.retainedPath, isNull);
  });

  test('下载回滚失败时保留 .restore 材料路径，成功后不再误报', () async {
    final library = Directory(p.join(root.path, 'library'))..createSync();
    final oldA = File(p.join(library.path, 'a.jpg'))..writeAsStringSync('OLD_A');
    final oldB = File(p.join(library.path, 'b.jpg'))..writeAsStringSync('OLD_B');
    final input = Directory(p.join(root.path, 'input'))..createSync();
    File(p.join(input.path, 'a.jpg')).writeAsStringSync('NEW_A');
    File(p.join(input.path, 'b.jpg')).writeAsStringSync('NEW_B');

    final okImporter = DownloadImport(library);
    await okImporter.apply(input);
    expect(okImporter.recoveryPath, isNotNull);
    await okImporter.rollback();
    expect(okImporter.recoveryPath, isNull);
    expect(oldA.readAsStringSync(), 'OLD_A');
    expect(oldB.readAsStringSync(), 'OLD_B');
    await okImporter.dispose();

    // apply 会把输入文件移动到书库；第二次导入前必须重新创建输入材料。
    File(p.join(input.path, 'a.jpg')).writeAsStringSync('NEW_A');
    File(p.join(input.path, 'b.jpg')).writeAsStringSync('NEW_B');

    final failedImporter = DownloadImport(library);
    await failedImporter.apply(input);
    final savedPath = failedImporter.recoveryPath;
    expect(savedPath, isNotNull);
    final savedDir = savedPath!;
    // 旧文件被移动到 .restore 暂存目录保留原字节。
    final savedA = File(p.join(savedDir, 'a.jpg'));
    final savedB = File(p.join(savedDir, 'b.jpg'));
    expect(savedA.existsSync(), isTrue);
    expect(savedB.existsSync(), isTrue);
    expect(savedA.readAsStringSync(), 'OLD_A');
    expect(savedB.readAsStringSync(), 'OLD_B');

    // 让目标位置变为同名非空目录：rename 和 copy 都无法覆盖，模拟真实保留材料。
    final blockingDir = Directory(p.join(library.path, 'a.jpg'));
    File(p.join(library.path, 'a.jpg')).deleteSync();
    blockingDir.createSync();
    final blocker = File(p.join(blockingDir.path, 'keep.txt'))
      ..writeAsStringSync('BLOCK');

    await expectLater(
      failedImporter.rollback(),
      throwsA(isA<FileSystemException>()),
    );
    final retained = failedImporter.recoveryPath;
    expect(retained, savedDir);
    expect(Directory(retained!).existsSync(), isTrue);
    expect(p.basename(retained).startsWith('.restore-'), isTrue);
    // 旧文件仍保留原字节，未被导入内容或清理动作破坏。
    expect(savedA.readAsStringSync(), 'OLD_A');
    expect(blockingDir.existsSync(), isTrue);
    expect(blocker.readAsStringSync(), 'BLOCK');
    // 另一个可恢复的旧文件已成功还原。
    expect(oldB.readAsStringSync(), 'OLD_B');
    expect(
      buildRollbackFailureMessage(downloadRecoveryPath: retained),
      contains(retained),
    );

    // 暂存目录即使仍存在，只要没有旧文件就不得误报恢复路径。
    savedA.deleteSync();
    expect(Directory(savedDir).existsSync(), isTrue);
    expect(failedImporter.recoveryPath, isNull);
    expect(
      buildRollbackFailureMessage(
        downloadRecoveryPath: failedImporter.recoveryPath,
      ),
      isNot(contains('.restore-')),
    );
    await failedImporter.dispose();
    expect(Directory(savedDir).existsSync(), isFalse);
  });
}
