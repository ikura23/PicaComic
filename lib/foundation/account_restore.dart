import 'package:pica_comic/network/res.dart';

/// 导入账号的验证状态。这里只保存来源 key 与状态，不保存任何账号凭据。
enum AccountRestoreStatus { pending, verified, failed, manualLogin }

class AccountRestoreStatusStore {
  static final Map<String, AccountRestoreStatus> _statuses = {};

  static AccountRestoreStatus? statusOf(String key) => _statuses[key];

  static void markPending(String key) =>
      _statuses[key] = AccountRestoreStatus.pending;

  static void markVerified(String key) =>
      _statuses[key] = AccountRestoreStatus.verified;

  static void markFailed(String key) =>
      _statuses[key] = AccountRestoreStatus.failed;

  static void markManualLogin(String key) =>
      _statuses[key] = AccountRestoreStatus.manualLogin;

  static void clear(String key) => _statuses.remove(key);

  static bool isLoginBlocked(String key) {
    final status = _statuses[key];
    return status == AccountRestoreStatus.pending ||
        status == AccountRestoreStatus.failed ||
        status == AccountRestoreStatus.manualLogin;
  }

  static void resetForTest() => _statuses.clear();
}

class AccountRestoreTarget {
  const AccountRestoreTarget({
    required this.name,
    required this.account,
    required this.login,
    required this.save,
    this.key,
    this.onPending,
  });
  final String? key;
  final String name;
  final Object? account;
  final Future<Res<bool>> Function(String, String)? login;
  final Future<void> Function() save;
  final Future<void> Function()? onPending;
}

class AccountRestoreResults {
  int succeeded = 0;
  final failed = <String>[];
  final manualLogin = <String>[];
  int get attempted => succeeded + failed.length;
}

Future<AccountRestoreResults> restoreAccounts(
  Iterable<AccountRestoreTarget> targets,
) async {
  final results = AccountRestoreResults();
  for (final target in targets) {
    final key = target.key ?? target.name;
    final account = target.account;
    final login = target.login;
    if (account == null ||
        account == '' ||
        (account is List && account.isEmpty)) {
      AccountRestoreStatusStore.clear(key);
      continue;
    }
    if (AccountRestoreStatusStore.statusOf(key) !=
        AccountRestoreStatus.pending) {
      AccountRestoreStatusStore.markPending(key);
    }
    try {
      await target.onPending?.call();
    } catch (_) {
      // 回调失败不改变本次导入仍处于待验证状态。
    }
    if (login == null ||
        account is! List ||
        account.length < 2 ||
        account[0] is! String ||
        account[1] is! String ||
        (account[0] as String).trim().isEmpty ||
        (account[1] as String).isEmpty) {
      AccountRestoreStatusStore.markManualLogin(key);
      results.manualLogin.add(target.name);
      continue;
    }
    try {
      final result = await login(account[0] as String, account[1] as String);
      if (result.error || result.dataOrNull != true) {
        AccountRestoreStatusStore.markFailed(key);
        results.failed.add(target.name);
        continue;
      }
      await target.save();
      AccountRestoreStatusStore.markVerified(key);
      results.succeeded++;
    } catch (_) {
      AccountRestoreStatusStore.markFailed(key);
      results.failed.add(target.name);
    }
  }
  return results;
}
