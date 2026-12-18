import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

class _FakeWebDavSettingsBackend implements WebDavSettingsBackend {
  _FakeWebDavSettingsBackend({
    this.config = '',
    this.version = '0',
    this.disableSync = '',
    this.autoSync = false,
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
  final List<bool> syncDataFlags = [];

  @override
  Future<void> save({bool syncData = true}) async {
    saveCalls++;
    syncDataFlags.add(syncData);
  }

  @override
  Future<void> flush() async {
    flushCalls++;
  }
}

const _oldRequest = WebDavSettingsRequest(
  url: 'https://old.example/dav',
  username: 'old-user',
  password: 'old-pass',
  path: '/old',
  disableSync: '3',
  autoSync: true,
  upload: true,
);

const _newRequest = WebDavSettingsRequest(
  url: 'https://new.example/dav',
  username: 'new-user',
  password: 'new-pass',
  path: '/new',
  disableSync: '4',
  autoSync: true,
  upload: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('提交前取消不改动已有配置', () {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '7',
      disableSync: '3',
      autoSync: true,
    );
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async => true,
      download: (_) async => true,
    );

    submitter.cancel();

    expect(backend.config, _oldRequest.config);
    expect(backend.version, '7');
    expect(backend.disableSync, '3');
    expect(backend.autoSync, isTrue);
    expect(backend.saveCalls, 0);
  });

  test('提交中取消会恢复旧配置，迟到的成功不会开启自动同步', () async {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '7',
      disableSync: '3',
      autoSync: true,
    );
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

    final future = submitter.submit(_newRequest);
    await Future<void>.delayed(Duration.zero);
    expect(uploads, 1);
    expect(backend.config, _newRequest.config);

    submitter.cancel();
    expect(backend.config, _oldRequest.config);
    expect(backend.version, '7');
    expect(backend.disableSync, '3');
    expect(backend.autoSync, isTrue);

    pending.complete(true);
    final result = await future;

    expect(result, WebDavSubmitResult.cancelled);
    expect(backend.config, _oldRequest.config);
    expect(backend.version, '7');
    expect(backend.disableSync, '3');
    expect(backend.autoSync, isTrue);
    expect(backend.saveCalls, greaterThan(0));
  });

  test('失败不污染配置也不误启自动同步，重试成功后才提交', () async {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '7',
      disableSync: '3',
      autoSync: false,
    );
    final seenConfigs = <String>[];
    var attempt = 0;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (config) async {
        seenConfigs.add(config);
        attempt++;
        if (attempt == 1) return false;
        backend.version = '42';
        return true;
      },
      download: (_) async => false,
    );

    final failed = await submitter.submit(_newRequest);
    expect(failed, WebDavSubmitResult.failure);
    expect(backend.config, _oldRequest.config);
    expect(backend.version, '7');
    expect(backend.disableSync, '3');
    expect(backend.autoSync, isFalse);

    final retried = await submitter.submit(_newRequest);
    expect(retried, WebDavSubmitResult.success);
    expect(seenConfigs, [_newRequest.config, _newRequest.config]);
    expect(backend.config, _newRequest.config);
    expect(backend.version, '42');
    expect(backend.disableSync, '4');
    expect(backend.autoSync, isTrue);
  });

  test('下载失败与异常同样回滚配置并保持自动同步关闭', () async {
    for (final failWithException in [false, true]) {
      final backend = _FakeWebDavSettingsBackend(
        config: _oldRequest.config,
        version: '9',
        disableSync: '3',
        autoSync: false,
      );
      final submitter = WebDavSettingsSubmitter(
        backend: backend,
        upload: (_) async => true,
        download: (_) async {
          if (failWithException) throw StateError('network down');
          return false;
        },
      );
      const request = WebDavSettingsRequest(
        url: 'https://new.example/dav',
        username: 'new-user',
        password: 'new-pass',
        path: '/new',
        disableSync: '4',
        autoSync: true,
        upload: false,
      );

      final result = await submitter.submit(request);

      expect(result, WebDavSubmitResult.failure);
      expect(backend.config, _oldRequest.config);
      expect(backend.version, '9');
      expect(backend.disableSync, '3');
      expect(backend.autoSync, isFalse);
    }
  });

  test('提交进行中重复点击会被忽略，不会发起第二次请求', () async {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '1',
      disableSync: '3',
      autoSync: false,
    );
    final pending = Completer<bool>();
    var uploads = 0;
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) {
        uploads++;
        return pending.future;
      },
      download: (_) async => false,
    );

    final first = submitter.submit(_newRequest);
    await Future<void>.delayed(Duration.zero);
    final duplicate = await submitter.submit(_newRequest);
    expect(duplicate, WebDavSubmitResult.ignored);
    expect(uploads, 1);

    pending.complete(true);
    expect(await first, WebDavSubmitResult.success);
    expect(backend.config, _newRequest.config);
    expect(backend.autoSync, isTrue);
  });

  test('关闭自动同步时直接保存配置，配置变化才重置版本号', () async {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '8',
      disableSync: '3',
      autoSync: true,
    );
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

    const sameServer = WebDavSettingsRequest(
      url: 'https://old.example/dav',
      username: 'old-user',
      password: 'old-pass',
      path: '/old',
      disableSync: '5',
      autoSync: false,
      upload: true,
    );
    expect(await submitter.submit(sameServer), WebDavSubmitResult.saved);
    expect(backend.config, sameServer.config);
    expect(backend.version, '8');
    expect(backend.disableSync, '5');
    expect(backend.autoSync, isFalse);

    const newServer = WebDavSettingsRequest(
      url: 'https://new.example/dav',
      username: 'new-user',
      password: 'new-pass',
      path: '/new',
      disableSync: '6',
      autoSync: false,
      upload: true,
    );
    expect(await submitter.submit(newServer), WebDavSubmitResult.saved);
    expect(backend.config, newServer.config);
    expect(backend.version, '0');
    expect(backend.disableSync, '6');
    expect(backend.autoSync, isFalse);
    expect(operations, 0);
  });

  test('清空地址、用户名和密码会禁用同步并关闭自动同步', () async {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '11',
      disableSync: '3',
      autoSync: true,
    );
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
    const clearRequest = WebDavSettingsRequest(
      url: '  ',
      username: '',
      password: '',
      path: '/ignored',
      disableSync: '9',
      autoSync: true,
      upload: true,
    );

    final result = await submitter.submit(clearRequest);

    expect(result, WebDavSubmitResult.disabled);
    expect(backend.config, ';;;');
    expect(backend.version, '0');
    expect(backend.disableSync, '3');
    expect(backend.autoSync, isFalse);
    expect(operations, 0);
  });

  test('成功或失败后关闭对话框触发的取消不会二次回滚', () async {
    final backend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '7',
      disableSync: '3',
      autoSync: false,
    );
    final submitter = WebDavSettingsSubmitter(
      backend: backend,
      upload: (_) async => true,
      download: (_) async => true,
    );

    expect(await submitter.submit(_newRequest), WebDavSubmitResult.success);
    submitter.cancel();
    expect(backend.config, _newRequest.config);
    expect(backend.version, '0');
    expect(backend.disableSync, '4');
    expect(backend.autoSync, isTrue);

    final failedBackend = _FakeWebDavSettingsBackend(
      config: _oldRequest.config,
      version: '7',
      disableSync: '3',
      autoSync: true,
    );
    final failedSubmitter = WebDavSettingsSubmitter(
      backend: failedBackend,
      upload: (_) async => false,
      download: (_) async => false,
    );

    expect(
      await failedSubmitter.submit(_newRequest),
      WebDavSubmitResult.failure,
    );
    failedSubmitter.cancel();
    expect(failedBackend.config, _oldRequest.config);
    expect(failedBackend.version, '7');
    expect(failedBackend.disableSync, '3');
    expect(failedBackend.autoSync, isTrue);
  });
}
