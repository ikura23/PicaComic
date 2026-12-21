import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/data_migration.dart';
import 'package:pica_comic/foundation/sync_merge.dart';
import 'package:pica_comic/network/webdav.dart';

MigrationImportResult _result({
  bool success = true,
  bool skippedByTimestamp = false,
}) {
  return MigrationImportResult(
    success: success,
    skippedByTimestamp: skippedByTimestamp,
  );
}

void main() {
  group('WebDAV 上传预合并旧版本接线', () {
    test('时间戳保护跳过且候选带版本号时调用定向合并并接受', () async {
      final calls = <String>[];
      var stillCurrentCalls = 0;
      bool stillCurrent() {
        stillCurrentCalls++;
        return true;
      }

      final accepted = await Webdav.resolveWebDavPreUploadImport(
        result: _result(skippedByTimestamp: true),
        candidate:
            const WebDavBackupCandidate(name: '7.picadata', version: 7),
        path: '/cache/7.picadata',
        stillCurrent: stillCurrent,
        mergeOlder: (path, expectedVersion, checkCurrent) async {
          calls.add('$path#$expectedVersion');
          expect(checkCurrent(), isTrue);
          return true;
        },
      );

      expect(accepted, isTrue);
      expect(calls, ['/cache/7.picadata#7']);
      expect(stillCurrentCalls, greaterThan(0));
    });

    test('无版本号旧 picadata、校验失败或非跳过成功保持原判定', () async {
      var mergeCalls = 0;
      Future<bool> merge(String path, int version, bool Function() current) async {
        mergeCalls++;
        return true;
      }

      // 旧版无编号备份被时间戳跳过时不得绕过保护合并。
      expect(
        await Webdav.resolveWebDavPreUploadImport(
          result: _result(skippedByTimestamp: true),
          candidate: const WebDavBackupCandidate(name: 'picadata', version: null),
          path: '/cache/picadata',
          stillCurrent: () => true,
          mergeOlder: merge,
        ),
        isFalse,
      );
      // 导入本身失败时即使带版本号也不合并。
      expect(
        await Webdav.resolveWebDavPreUploadImport(
          result: _result(success: false, skippedByTimestamp: true),
          candidate:
              const WebDavBackupCandidate(name: '8.picadata', version: 8),
          path: '/cache/8.picadata',
          stillCurrent: () => true,
          mergeOlder: merge,
        ),
        isFalse,
      );
      // 正常导入成功不走旧版本合并。
      expect(
        await Webdav.resolveWebDavPreUploadImport(
          result: _result(),
          candidate:
              const WebDavBackupCandidate(name: '8.picadata', version: 8),
          path: '/cache/8.picadata',
          stillCurrent: () => true,
          mergeOlder: merge,
        ),
        isTrue,
      );
      expect(mergeCalls, 0);
    });

    test('合并失败、异常或配置切换均安全中止且不再接受', () async {
      const candidate = WebDavBackupCandidate(name: '7.picadata', version: 7);

      expect(
        await Webdav.resolveWebDavPreUploadImport(
          result: _result(skippedByTimestamp: true),
          candidate: candidate,
          path: '/cache/7.picadata',
          stillCurrent: () => true,
          mergeOlder: (path, version, current) async => false,
        ),
        isFalse,
      );

      await expectLater(
        Webdav.resolveWebDavPreUploadImport(
          result: _result(skippedByTimestamp: true),
          candidate: candidate,
          path: '/cache/7.picadata',
          stillCurrent: () => true,
          mergeOlder: (path, version, current) async =>
              throw StateError('merge failed'),
        ),
        throwsA(isA<StateError>()),
      );

      var current = false;
      var mergeCalled = false;
      expect(
        await Webdav.resolveWebDavPreUploadImport(
          result: _result(skippedByTimestamp: true),
          candidate: candidate,
          path: '/cache/7.picadata',
          stillCurrent: () => current,
          mergeOlder: (path, version, checkCurrent) async {
            mergeCalled = true;
            return true;
          },
        ),
        isFalse,
      );
      expect(mergeCalled, isFalse);

      // 合并期间配置已切换，即使底层返回成功也必须拒绝。
      current = true;
      expect(
        await Webdav.resolveWebDavPreUploadImport(
          result: _result(skippedByTimestamp: true),
          candidate: candidate,
          path: '/cache/7.picadata',
          stillCurrent: () => current,
          mergeOlder: (path, version, checkCurrent) async {
            current = false;
            return true;
          },
        ),
        isFalse,
      );
    });

    test('上传前合并执行器接入旧版本合并：成功继续，失败不降级旧备份', () async {
      final cleanup = <String>[];
      final mergeCalls = <String>[];

      Future<WebDavPreUploadMergeResult> run({
        required Future<bool> Function() merge,
        bool Function()? isStillCurrent,
      }) {
        return executeWebDavPreUploadMerge(
          remoteFileNames: ['9.picadata', '7.picadata', 'picadata'],
          allocateTempPath: (candidate) async => 'temp/${candidate.name}',
          downloadCandidate: (candidate, path) async {},
          importCandidate: (path, candidate, checkTimestamp) async {
            expect(checkTimestamp, isTrue);
            final result = _result(skippedByTimestamp: true);
            return Webdav.resolveWebDavPreUploadImport(
              result: result,
              candidate: candidate,
              path: path,
              stillCurrent: isStillCurrent ?? () => true,
              mergeOlder: (path, expectedVersion, current) async {
                mergeCalls.add('${candidate.name}#$expectedVersion');
                return merge();
              },
            );
          },
          cleanupTemp: (path) async => cleanup.add(path),
          isStillCurrent: isStillCurrent,
        );
      }

      final merged = await run(merge: () async => true);
      expect(merged.success, isTrue);
      expect(merged.importedName, '9.picadata');
      expect(mergeCalls, ['9.picadata#9']);
      expect(cleanup, ['temp/9.picadata']);

      final failed = await run(merge: () async => false);
      expect(failed.success, isFalse);
      expect(failed.importedName, isNull);
      expect(failed.discarded, isFalse);
      // 失败后只清理本次最新候选，绝不回退尝试 7.picadata 或 picadata。
      expect(cleanup, ['temp/9.picadata', 'temp/9.picadata']);
    });

    test('webdav.dart 保留原校验、手动冲突与下载路径不改接旧版本合并', () {
      final source = File('lib/network/webdav.dart').readAsStringSync();
      expect(source, contains("import 'package:pica_comic/foundation/webdav_premerge.dart';"));
      expect(source, contains('mergeOlder ?? mergeOlderWebDavBackup'));
      expect(source, contains('result.skippedByTimestamp'));
      expect(source, contains('candidate.version'));
      expect(source, contains('WebDavUploadAction.manualConflict'));
      expect(source, contains('keepSyncConfig: true'));
      expect(source, contains('resolveWebDavPreUploadImport'));
      // 手动下载的导入候选仍只走原时间戳判定，不接旧版本自动合并。
      final downloadSection = source.substring(
        source.indexOf('static Future<bool> downloadData'),
      );
      expect(
        downloadSection.contains('resolveWebDavPreUploadImport'),
        isFalse,
      );
    });
  });
}
