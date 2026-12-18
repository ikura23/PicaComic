import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

class _Backend implements WebDavSettingsBackend {
  _Backend({
    required this.config,
    required this.version,
    required this.disableSync,
    required this.autoSync,
  });

  @override
  String config;

  @override
  String version;

  @override
  String disableSync;

  @override
  bool autoSync;

  int saveCalls = 0;
  int flushCalls = 0;
  int? gateOnSaveCall;
  Completer<void>? saveGate;
  int? failOnSaveCall;

  @override
  Future<void> save({bool syncData = true}) async {
    saveCalls++;
    final call = saveCalls;
    if (gateOnSaveCall == call) {
      await saveGate!.future;
    }
    if (failOnSaveCall == call) {
      throw StateError('disk full');
    }
  }

  @override
  Future<void> flush() async {
    flushCalls++;
  }
}

const _oldConfig = 'https://old.example/dav;old-user;old-pass;/old';

WebDavSettingsRequest _request({
  String url = 'https://new.example/dav',
  String username = 'new-user',
  String password = 'new-pass',
  String path = '/new',
  String disableSync = '4',
  bool autoSync = true,
  bool upload = true,
}) =>
    WebDavSettingsRequest(
      url: url,
      username: username,
      password: password,
      path: path,
      disableSync: disableSync,
      autoSync: autoSync,
      upload: upload,
    );

_Backend _oldBackend({bool autoSync = false}) => _Backend(
      config: _oldConfig,
      version: '7',
      disableSync: '3',
      autoSync: autoSync,
    );

void _expectOldState(_Backend backend, {bool autoSync = false}) {
  expect(backend.config, _oldConfig);
  expect(backend.version, '7');
  expect(backend.disableSync, '3');
  expect(backend.autoSync, autoSync);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('切换服务器并上传：使用新地址且成功后提交新配置', () async {
    final backend = _oldBackend(autoSync: false);
    final seen = <String>[];
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (config) async {
        seen.add(config);
        backend.version = '99';
        return true;
      },
      download: (_) async => false,
    );

    final result = await submitter.submit(_request(autoSync: true));

    expect(result, WebDavSubmitResult.success);
    expect(seen, ['https://new.example/dav;new-user;new-pass;/new']);
    expect(backend.config, 'https://new.example/dav;new-user;new-pass;/new');
    expect(backend.version, '99');
    expect(backend.disableSync, '4');
    expect(backend.autoSync, isTrue);
    expect(backend.saveCalls, 1);
    expect(backend.flushCalls, 1);
  });

  test('切换服务器并下载：失败时恢复旧服务器与旧自动同步状态', () async {
    final backend = _oldBackend(autoSync: true);
    final seen = <String>[];
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async => false,
      download: (config) async {
        seen.add(config);
        return false;
      },
    );

    final result = await submitter.submit(
      _request(autoSync: true, upload: false),
    );

    expect(result, WebDavSubmitResult.failure);
    expect(seen, ['https://new.example/dav;new-user;new-pass;/new']);
    _expectOldState(backend, autoSync: true);
  });

  test('切换服务器并下载成功：保留导入的新版本并开启自动同步', () async {
    final backend = _oldBackend(autoSync: false);
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async => false,
      download: (_) async {
        backend.version = '55';
        return true;
      },
    );

    final result = await submitter.submit(
      _request(autoSync: true, upload: false),
    );

    expect(result, WebDavSubmitResult.success);
    expect(backend.config, 'https://new.example/dav;new-user;new-pass;/new');
    expect(backend.version, '55');
    expect(backend.disableSync, '4');
    expect(backend.autoSync, isTrue);
  });

  test('保存配置时写入磁盘异常会回滚内存并保持旧配置', () async {
    final backend = _oldBackend(autoSync: false);
    backend.failOnSaveCall = 1;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async => true,
      download: (_) async => true,
    );

    final result = await submitter.submit(_request(autoSync: false));

    expect(result, WebDavSubmitResult.failure);
    _expectOldState(backend);
    expect(backend.saveCalls, 2);
  });

  test('成功提交阶段写盘异常会回滚旧版本号', () async {
    final backend = _oldBackend(autoSync: false);
    backend.failOnSaveCall = 1;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async {
        backend.version = '99';
        return true;
      },
      download: (_) async => true,
    );

    final result = await submitter.submit(_request(autoSync: true));

    expect(result, WebDavSubmitResult.failure);
    _expectOldState(backend);
    expect(backend.saveCalls, 2);
  });

  test('禁用同步写盘异常会恢复原配置', () async {
    final backend = _oldBackend(autoSync: true);
    backend.failOnSaveCall = 1;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async => true,
      download: (_) async => true,
    );

    final result = await submitter.submit(
      _request(url: '', username: '', password: '', autoSync: true),
    );

    expect(result, WebDavSubmitResult.failure);
    _expectOldState(backend, autoSync: true);
  });

  test('慢速写盘期间取消：最终恢复旧配置且可重新提交', () async {
    final backend = _oldBackend(autoSync: false);
    backend.gateOnSaveCall = 1;
    backend.saveGate = Completer<void>();
    var uploads = 0;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async {
        uploads++;
        return true;
      },
      download: (_) async => true,
    );

    final first = submitter.submit(_request(autoSync: false));
    await Future<void>.delayed(Duration.zero);
    expect(backend.config, 'https://new.example/dav;new-user;new-pass;/new');

    submitter.cancel();
    backend.saveGate!.complete();
    expect(await first, WebDavSubmitResult.cancelled);
    _expectOldState(backend);

    final retried = await submitter.submit(_request(autoSync: true));
    expect(retried, WebDavSubmitResult.success);
    expect(backend.config, 'https://new.example/dav;new-user;new-pass;/new');
    expect(backend.disableSync, '4');
    expect(backend.autoSync, isTrue);
    expect(uploads, 1);
  });

  test('取消后在途任务未结束前重复提交仍被忽略', () async {
    final backend = _oldBackend(autoSync: false);
    final pending = Completer<bool>();
    var uploads = 0;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) {
        uploads++;
        return pending.future;
      },
      download: (_) async => true,
    );

    final first = submitter.submit(_request(autoSync: true));
    await Future<void>.delayed(Duration.zero);
    submitter.cancel();
    expect(await submitter.submit(_request(autoSync: true)),
        WebDavSubmitResult.ignored);
    expect(uploads, 1);

    pending.complete(true);
    expect(await first, WebDavSubmitResult.cancelled);
    _expectOldState(backend);
  });

  test('仅清空服务器地址即可禁用同步（与界面提示一致）', () async {
    final backend = _oldBackend(autoSync: true);
    var operations = 0;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async {
        operations++;
        return true;
      },
      download: (_) async {
        operations++;
        return true;
      },
    );

    final result = await submitter.submit(
      _request(
        url: '   ',
        username: 'old-user',
        password: 'old-pass',
        path: '/old',
        autoSync: true,
      ),
    );

    expect(result, WebDavSubmitResult.disabled);
    expect(backend.config, ';;;');
    expect(backend.version, '0');
    expect(backend.autoSync, isFalse);
    expect(operations, 0);
  });
}
