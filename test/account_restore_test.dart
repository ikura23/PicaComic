import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/account_restore.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/network/res.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'pica_account_restore_test_',
    );
    App.dataPath = tempDir.path;
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  setUp(AccountRestoreStatusStore.resetForTest);

  test('空账号不触发登录，交互来源和损坏记录提示手动登录', () async {
    final values = [
      null,
      '',
      [],
      'ok',
      [1, 'a'],
      ['a'],
      ['', 'p'],
      ['a', ''],
    ];
    final result = await restoreAccounts([
      for (var i = 0; i < values.length; i++)
        AccountRestoreTarget(
          key: 'bad$i',
          name: 'source',
          account: values[i],
          login: (a, b) async => throw StateError('unexpected'),
          save: () async {},
        ),
      AccountRestoreTarget(
        key: 'manual',
        name: 'manual',
        account: ['a', 'p'],
        login: null,
        save: () async {},
      ),
    ]);
    expect(result.attempted, 0);
    expect(result.manualLogin, hasLength(6));
    expect(result.manualLogin.last, 'manual');
  });
  test('拒绝、异常、写入失败只计一次，接着恢复下一来源', () async {
    final saved = <int>[];
    final result = await restoreAccounts([
      for (final i in [0, 1, 2, 3, 4])
        AccountRestoreTarget(
          key: 's$i',
          name: 's$i',
          account: ['a', 'p'],
          login: (a, b) async => switch (i) {
            0 => const Res.error('private'),
            1 => const Res(false),
            2 => throw StateError('private'),
            _ => const Res(true),
          },
          save: () async {
            if (i == 3) throw StateError('write');
            saved.add(i);
          },
        ),
    ]);
    expect(result.attempted, 5);
    expect(result.succeeded, 1);
    expect(result.failed, ['s0', 's1', 's2', 's3']);
    expect(saved, [4]);
  });

  test('验证中、失败和等待交互都阻止登录，成功保存后解除', () async {
    final pendingSeen = <bool>[];
    final result = await restoreAccounts([
      AccountRestoreTarget(
        key: 'ok',
        name: 'ok',
        account: ['a', 'p'],
        onPending: () async {
          pendingSeen.add(AccountRestoreStatusStore.isLoginBlocked('ok'));
        },
        login: (a, b) async {
          pendingSeen.add(AccountRestoreStatusStore.isLoginBlocked('ok'));
          return const Res(true);
        },
        save: () async {},
      ),
      AccountRestoreTarget(
        key: 'fail',
        name: 'fail',
        account: ['a', 'p'],
        login: (a, b) async => const Res(false),
        save: () async {},
      ),
      AccountRestoreTarget(
        key: 'manual',
        name: 'manual',
        account: ['a', 'p'],
        login: null,
        save: () async {},
      ),
    ]);
    expect(pendingSeen, [true, true]);
    expect(result.succeeded, 1);
    expect(result.failed, ['fail']);
    expect(result.manualLogin, ['manual']);
    expect(
      AccountRestoreStatusStore.statusOf('ok'),
      AccountRestoreStatus.verified,
    );
    expect(AccountRestoreStatusStore.isLoginBlocked('ok'), isFalse);
    expect(
      AccountRestoreStatusStore.statusOf('fail'),
      AccountRestoreStatus.failed,
    );
    expect(AccountRestoreStatusStore.isLoginBlocked('fail'), isTrue);
    expect(
      AccountRestoreStatusStore.statusOf('manual'),
      AccountRestoreStatus.manualLogin,
    );
    expect(AccountRestoreStatusStore.isLoginBlocked('manual'), isTrue);
  });

  test('格式损坏在验证前标记未登录，且不会触发登录', () async {
    var pendingSeen = false;
    var loginCalled = false;
    final result = await restoreAccounts([
      AccountRestoreTarget(
        key: 'broken',
        name: 'broken',
        account: ['a'],
        onPending: () async {
          pendingSeen = AccountRestoreStatusStore.isLoginBlocked('broken');
        },
        login: (a, b) async {
          loginCalled = true;
          return const Res(true);
        },
        save: () async {},
      ),
    ]);
    expect(pendingSeen, isTrue);
    expect(loginCalled, isFalse);
    expect(result.manualLogin, ['broken']);
    expect(
      AccountRestoreStatusStore.statusOf('broken'),
      AccountRestoreStatus.manualLogin,
    );
    expect(AccountRestoreStatusStore.isLoginBlocked('broken'), isTrue);
  });

  test('网页登录再次写入同一个 ok 才解除未验证，普通保存不解除', () async {
    final source = ComicSource.unknown('web_same_ok');
    source.data['account'] = 'ok';
    await source.saveData();
    await source.markImportedAccountUnverified();
    expect(source.isLogin, isFalse);
    expect(
      AccountRestoreStatusStore.statusOf('web_same_ok'),
      AccountRestoreStatus.pending,
    );

    // 无关字段的普通保存不能解除未验证状态。
    source.data['theme'] = 'dark';
    await source.saveData();
    expect(source.isLogin, isFalse);
    expect(source.data['_accountRestoreUnverified'], isTrue);
    expect(
      AccountRestoreStatusStore.statusOf('web_same_ok'),
      AccountRestoreStatus.pending,
    );
    final normalFile = File('${App.dataPath}/comic_source/web_same_ok.data');
    final normalDisk =
        jsonDecode(await normalFile.readAsString()) as Map<String, dynamic>;
    expect(normalDisk['_accountRestoreUnverified'], isTrue);

    // 网页登录确认成功，再次写入相同的 'ok'。
    source.data['account'] = 'ok';
    await source.saveDataAfterLoginSuccess();
    expect(source.isLogin, isTrue);
    expect(source.data.containsKey('_accountRestoreUnverified'), isFalse);
    expect(
      AccountRestoreStatusStore.statusOf('web_same_ok'),
      AccountRestoreStatus.verified,
    );
    final successDisk =
        jsonDecode(await normalFile.readAsString()) as Map<String, dynamic>;
    expect(successDisk['account'], 'ok');
    expect(successDisk.containsKey('_accountRestoreUnverified'), isFalse);
  });

  test('成功保存写盘失败复原未验证标记', () async {
    final source = ComicSource.unknown('write_fail');
    source.data['account'] = 'ok';
    await source.saveData();
    await source.markImportedAccountUnverified();
    final dataFile = File('${App.dataPath}/comic_source/write_fail.data');
    await dataFile.delete();
    await Directory(dataFile.path).create(recursive: true);
    await expectLater(
      source.saveDataAfterLoginSuccess(),
      throwsA(isA<FileSystemException>()),
    );
    expect(source.isLogin, isFalse);
    expect(source.data['_accountRestoreUnverified'], isTrue);
    expect(
      AccountRestoreStatusStore.statusOf('write_fail'),
      AccountRestoreStatus.pending,
    );
    expect(AccountRestoreStatusStore.isLoginBlocked('write_fail'), isTrue);
  });

  test('自动恢复最终写盘失败复原标记并保持阻止登录', () async {
    final source = ComicSource.unknown('restore_fail');
    source.data['account'] = 'ok';
    await source.saveData();
    await source.markImportedAccountUnverified();
    final dataFile = File('${App.dataPath}/comic_source/restore_fail.data');
    await dataFile.delete();
    await Directory(dataFile.path).create(recursive: true);
    final result = await restoreAccounts([
      AccountRestoreTarget(
        key: source.key,
        name: source.name,
        account: ['a', 'p'],
        login: (a, b) async => const Res(true),
        save: source.saveDataAfterLoginSuccess,
      ),
    ]);
    expect(result.succeeded, 0);
    expect(result.failed, [source.name]);
    expect(source.isLogin, isFalse);
    expect(source.data['_accountRestoreUnverified'], isTrue);
    expect(
      AccountRestoreStatusStore.statusOf('restore_fail'),
      AccountRestoreStatus.failed,
    );
    expect(AccountRestoreStatusStore.isLoginBlocked('restore_fail'), isTrue);
  });

  test('重新加载其它账号时清理遗留 pending 状态', () async {
    final source = ComicSource.unknown('reload_other');
    source.data['account'] = 'ok';
    await source.saveData();
    await source.markImportedAccountUnverified();
    await source.loadData();
    expect(source.isLogin, isFalse);
    expect(
      AccountRestoreStatusStore.statusOf('reload_other'),
      AccountRestoreStatus.pending,
    );

    // 重新加载到另一份没有未验证标记的账号数据。
    final dataFile = File('${App.dataPath}/comic_source/reload_other.data');
    await dataFile.writeAsString(
      jsonEncode({
        'account': ['other', 'pw'],
      }),
      flush: true,
    );
    await source.loadData();
    expect(source.isLogin, isTrue);
    expect(AccountRestoreStatusStore.statusOf('reload_other'), isNull);
    expect(AccountRestoreStatusStore.isLoginBlocked('reload_other'), isFalse);
  });
}
