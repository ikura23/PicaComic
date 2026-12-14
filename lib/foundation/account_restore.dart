import 'package:pica_comic/network/res.dart';

class AccountRestoreTarget {
  const AccountRestoreTarget({
    required this.name,
    required this.account,
    required this.login,
    required this.save,
  });
  final String name;
  final Object? account;
  final Future<Res<bool>> Function(String, String)? login;
  final Future<void> Function() save;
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
    final account = target.account;
    final login = target.login;
    if (account == null ||
        account == '' ||
        (account is List && account.isEmpty)) {
      continue;
    }
    if (login == null ||
        account is! List ||
        account.length < 2 ||
        account[0] is! String ||
        account[1] is! String ||
        (account[0] as String).trim().isEmpty ||
        (account[1] as String).isEmpty) {
      results.manualLogin.add(target.name);
      continue;
    }
    try {
      final result = await login(account[0] as String, account[1] as String);
      if (result.error || result.dataOrNull != true) {
        results.failed.add(target.name);
        continue;
      }
      await target.save();
      results.succeeded++;
    } catch (_) {
      results.failed.add(target.name);
    }
  }
  return results;
}
