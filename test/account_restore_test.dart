import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/account_restore.dart';
import 'package:pica_comic/network/res.dart';

void main() {
  test('空账号不触发登录，交互来源和损坏记录提示手动登录', () async {
    final result = await restoreAccounts([
      for (final value in [
        null,
        '',
        [],
        'ok',
        [1, 'a'],
        ['a'],
        ['', 'p'],
        ['a', ''],
      ])
        AccountRestoreTarget(
          name: 'source',
          account: value,
          login: (a, b) async => throw StateError('unexpected'),
          save: () async {},
        ),
      AccountRestoreTarget(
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
}
