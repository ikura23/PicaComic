import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/sync_merge.dart';

void main() {
  group('WebDAV 自动预合并执行策略', () {
    test('自动预合并强制开启时间戳保护，旧远端被跳过时停止上传并清理', () async {
      final cleanup = <String>[];
      final downloaded = <String>[];
      final imported = <String>[];
      bool? seenCheckTimestamp;

      final result = await executeWebDavPreUploadMerge(
        remoteFileNames: ['9.picadata', '5.picadata', '3.picadata'],
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          downloaded.add(candidate.name);
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          imported.add(candidate.name);
          seenCheckTimestamp = checkTimestamp;
          // 模拟本地配置版本更新，importBackupFileSafe 因时间戳保护跳过旧备份。
          return !checkTimestamp;
        },
        cleanupTemp: (path) async => cleanup.add(path),
      );

      expect(seenCheckTimestamp, isTrue);
      expect(imported, ['9.picadata']);
      expect(downloaded, ['9.picadata']);
      expect(cleanup, ['temp/9.picadata']);
      expect(result.success, isFalse);
      expect(result.importedName, isNull);
      expect(result.discarded, isFalse);
      expect(result.error, contains('9.picadata'));
    });

    test('最新版下载 429 或损坏立即失败，不降级旧备份并清理临时文件', () async {
      final cleanup = <String>[];
      final attempted = <String>[];
      var importCalls = 0;

      final result = await executeWebDavPreUploadMerge(
        remoteFileNames: ['9.picadata', '5.picadata'],
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          attempted.add(candidate.name);
          throw Exception('HTTP 429 Too Many Requests');
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          importCalls++;
          return true;
        },
        cleanupTemp: (path) async => cleanup.add(path),
      );

      expect(attempted, ['9.picadata']);
      expect(importCalls, 0);
      expect(cleanup, ['temp/9.picadata']);
      expect(result.success, isFalse);
      expect(result.rateLimited, isTrue);
      expect(result.importedName, isNull);
    });

    test('预合并配置切换后在导入前丢弃任务且清理临时文件', () async {
      var current = true;
      var imported = false;
      final cleanup = <String>[];

      final result = await executeWebDavPreUploadMerge(
        remoteFileNames: ['8.picadata', '7.picadata'],
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          current = false;
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          imported = true;
          return true;
        },
        cleanupTemp: (path) async => cleanup.add(path),
        isStillCurrent: () => current,
      );

      expect(imported, isFalse);
      expect(cleanup, ['temp/8.picadata']);
      expect(result.success, isFalse);
      expect(result.discarded, isTrue);
    });
  });

  group('WebDAV 下载执行策略', () {
    test('无更新时不下载、不重置保护基线', () async {
      final plan = planWebDavDownload(
        remoteFileNames: ['10.picadata', '9.picadata'],
        localVersion: 10,
        isManual: false,
      );
      expect(plan.action, WebDavDownloadPlanAction.noUpdate);

      var touched = false;
      final result = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async {
          touched = true;
          return 'temp';
        },
        downloadCandidate: (candidate, path) async => touched = true,
        importCandidate: (path, candidate, checkTimestamp) async {
          touched = true;
          return const WebDavImportOutcome(success: true);
        },
        cleanupTemp: (path) async => touched = true,
      );

      expect(touched, isFalse);
      expect(result.success, isTrue);
      expect(result.noUpdate, isTrue);
      expect(result.imported, isFalse);
    });

    test('最新版失败不自动降级旧备份，且时间戳保护跳过不视为已导入', () async {
      final remoteNames = ['5.picadata', '4.picadata', '3.picadata'];
      final plan = planWebDavDownload(
        remoteFileNames: remoteNames,
        localVersion: 4,
        isManual: false,
      );
      expect(plan.action, WebDavDownloadPlanAction.download);
      expect(plan.candidate!.name, '5.picadata');
      expect(plan.checkTimestamp, isTrue);

      final downloaded = <String>[];
      final cleanup = <String>[];
      var importCalls = 0;
      final failed = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          downloaded.add(candidate.name);
          throw Exception('HTTP 429 Too Many Requests');
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          importCalls++;
          return const WebDavImportOutcome(success: true);
        },
        cleanupTemp: (path) async => cleanup.add(path),
      );

      expect(downloaded, ['5.picadata']);
      expect(importCalls, 0);
      expect(cleanup, ['temp/5.picadata']);
      expect(failed.success, isFalse);
      expect(failed.rateLimited, isTrue);
      expect(failed.imported, isFalse);
      expect(failed.candidateName, '5.picadata');

      final skipped = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {},
        importCandidate: (path, candidate, checkTimestamp) async {
          expect(checkTimestamp, isTrue);
          return const WebDavImportOutcome(
            success: true,
            skippedByTimestamp: true,
          );
        },
        cleanupTemp: (path) async {},
      );
      expect(skipped.success, isTrue);
      expect(skipped.skippedByTimestamp, isTrue);
      expect(skipped.imported, isFalse);
    });

    test('手动明确选择旧备份允许导入旧版，自动下载不跳过时间戳保护', () async {
      final manualOld = planWebDavDownload(
        remoteFileNames: ['9.picadata', '4.picadata'],
        localVersion: 9,
        isManual: true,
        selectedBackupName: '4.picadata',
      );
      expect(manualOld.action, WebDavDownloadPlanAction.download);
      expect(manualOld.candidate!.version, 4);
      expect(manualOld.explicitSelection, isTrue);
      expect(manualOld.checkTimestamp, isFalse);

      var seenCheckTimestamp = true;
      final imported = await executeWebDavDownloadAttempt(
        plan: manualOld,
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {},
        importCandidate: (path, candidate, checkTimestamp) async {
          seenCheckTimestamp = checkTimestamp;
          return const WebDavImportOutcome(success: true);
        },
        cleanupTemp: (path) async {},
      );
      expect(seenCheckTimestamp, isFalse);
      expect(imported.success, isTrue);
      expect(imported.imported, isTrue);
      expect(imported.candidateName, '4.picadata');
    });

    test('下载完成后配置切换则丢弃任务且不导入', () async {
      final plan = planWebDavDownload(
        remoteFileNames: ['6.picadata', '5.picadata'],
        localVersion: 5,
        isManual: false,
      );
      var current = true;
      var imported = false;
      final cleanup = <String>[];
      final result = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          current = false;
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          imported = true;
          return const WebDavImportOutcome(success: true);
        },
        cleanupTemp: (path) async => cleanup.add(path),
        isStillCurrent: () => current,
      );
      expect(imported, isFalse);
      expect(cleanup, ['temp/6.picadata']);
      expect(result.success, isFalse);
      expect(result.discarded, isTrue);
    });

    test('A→B→A 切换后旧 B 自动任务不得因当前回到 A 被放行', () async {
      final guard = WebDavConfigGuard();
      var currentConfig = 'A';
      guard.captureTask(
        taskConfig: 'A',
        savedConfigAtStart: 'A',
        isManualExplicit: false,
      );
      currentConfig = 'B';
      final taskB = guard.captureTask(
        taskConfig: 'B',
        savedConfigAtStart: 'B',
        isManualExplicit: false,
      );
      final plan = planWebDavDownload(
        remoteFileNames: ['8.picadata', '7.picadata'],
        localVersion: 7,
        isManual: false,
      );
      var imported = false;
      final cleanup = <String>[];

      final result = await executeWebDavDownloadAttempt(
        plan: plan,
        allocateTempPath: (candidate) async => 'temp/${candidate.name}',
        downloadCandidate: (candidate, path) async {
          // 旧 B 下载期间账号切回 A。
          currentConfig = 'A';
        },
        importCandidate: (path, candidate, checkTimestamp) async {
          imported = true;
          return const WebDavImportOutcome(success: true);
        },
        cleanupTemp: (path) async => cleanup.add(path),
        isStillCurrent: () =>
            guard.isStillCurrent(taskB, currentConfig: currentConfig),
      );

      expect(imported, isFalse);
      expect(cleanup, ['temp/8.picadata']);
      expect(result.success, isFalse);
      expect(result.discarded, isTrue);
      expect(
        guard.isStillCurrent(taskB, currentConfig: currentConfig),
        isFalse,
      );
    });
  });

  group('WebDAV 上传/配置切换保护', () {
    test('手动上传遇到版本不一致只提示冲突，绝不隐式导入远端旧备份', () {
      final conflict = planWebDavUpload(
        localVersion: 100,
        remoteFileNames: ['90.picadata', '80.picadata'],
        isManual: true,
      );
      expect(conflict.action, WebDavUploadAction.manualConflict);
      expect(conflict.candidate, isNull);
      expect(conflict.message, isNotNull);

      final legacyConflict = planWebDavUpload(
        localVersion: 0,
        remoteFileNames: ['picadata'],
        isManual: true,
      );
      expect(legacyConflict.action, WebDavUploadAction.manualConflict);

      final sameVersion = planWebDavUpload(
        localVersion: 100,
        remoteFileNames: ['100.picadata'],
        isManual: true,
      );
      expect(sameVersion.action, WebDavUploadAction.upload);
    });

    test('自动上传仅在最新版候选上预合并，相同版本直接上传', () {
      final autoMerge = planWebDavUpload(
        localVersion: 100,
        remoteFileNames: ['90.picadata', '80.picadata'],
        isManual: false,
      );
      expect(autoMerge.action, WebDavUploadAction.mergeLatest);
      expect(autoMerge.candidate!.name, '90.picadata');

      final legacyMerge = planWebDavUpload(
        localVersion: 0,
        remoteFileNames: ['picadata'],
        isManual: false,
      );
      expect(legacyMerge.action, WebDavUploadAction.mergeLatest);
      expect(legacyMerge.candidate!.name, 'picadata');

      final noMerge = planWebDavUpload(
        localVersion: 100,
        remoteFileNames: ['100.picadata'],
        isManual: false,
      );
      expect(noMerge.action, WebDavUploadAction.upload);
    });

    test('配置守卫每个操作独立快照：A→B→A 旧 B 自动任务严格等值失败', () {
      final guard = WebDavConfigGuard();
      final taskA = guard.captureTask(
        taskConfig: 'A',
        savedConfigAtStart: 'A',
        isManualExplicit: false,
      );
      expect(guard.isStillCurrent(taskA, currentConfig: 'A'), isTrue);

      final taskB = guard.captureTask(
        taskConfig: 'B',
        savedConfigAtStart: 'B',
        isManualExplicit: false,
      );
      expect(taskB.epoch, greaterThan(taskA.epoch));
      expect(guard.isStillCurrent(taskB, currentConfig: 'B'), isTrue);

      // 未启动新任务直接切回 A：旧 B 自动任务也必须因严格等值失败而丢弃。
      expect(guard.isStillCurrent(taskB, currentConfig: 'A'), isFalse);
      // 旧 A 已被 B 任务取代，即使当前配置回到 A 也不得复活。
      expect(guard.isStillCurrent(taskA, currentConfig: 'A'), isFalse);

      // 切回 A 并启动新自动任务后，旧 B 仍保持失效。
      final taskA2 = guard.captureTask(
        taskConfig: 'A',
        savedConfigAtStart: 'A',
        isManualExplicit: false,
      );
      expect(guard.isStillCurrent(taskB, currentConfig: 'A'), isFalse);
      expect(guard.isStillCurrent(taskA2, currentConfig: 'A'), isTrue);
    });

    test('仅显式手动且启动时配置未保存时例外，自动任务始终严格等值', () {
      final guard = WebDavConfigGuard();
      final oldSaved = guard.captureTask(
        taskConfig: 'A',
        savedConfigAtStart: 'A',
        isManualExplicit: false,
      );
      // 设置页显式传入尚未保存的新配置 B，启动时已保存配置仍是 A。
      final explicit = guard.captureTask(
        taskConfig: 'B',
        savedConfigAtStart: 'A',
        isManualExplicit: true,
      );
      expect(explicit.isExplicitUnsavedAtStart, isTrue);
      expect(guard.isStillCurrent(explicit, currentConfig: 'A'), isTrue);
      expect(guard.isStillCurrent(explicit, currentConfig: 'B'), isTrue);
      // 显式任务启动后旧任务立即失效。
      expect(guard.isStillCurrent(oldSaved, currentConfig: 'A'), isFalse);
      // 运行中切到第三个配置时显式任务也必须丢弃。
      expect(guard.isStillCurrent(explicit, currentConfig: 'other'), isFalse);

      // 显式配置在启动时已保存（与启动快照相同）则不享受例外。
      final explicitSaved = guard.captureTask(
        taskConfig: 'C',
        savedConfigAtStart: 'C',
        isManualExplicit: true,
      );
      expect(explicitSaved.isExplicitUnsavedAtStart, isFalse);
      expect(
        guard.isStillCurrent(explicitSaved, currentConfig: 'A'),
        isFalse,
      );
      // 自动任务即使启动时配置与当前不同，也必须严格等值，绝不放行。
      final autoMismatch = guard.captureTask(
        taskConfig: 'D',
        savedConfigAtStart: 'C',
        isManualExplicit: false,
      );
      expect(
        guard.isStillCurrent(autoMismatch, currentConfig: 'C'),
        isFalse,
      );
    });
  });
}
