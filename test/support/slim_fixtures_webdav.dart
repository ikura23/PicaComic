import 'dart:async';

import 'package:pica_comic/pages/settings/settings_page.dart';

/// 共享 WebDAV 设置后端假实现，覆盖保存/刷新计数及可选的保存阻塞与失败注入。
class FakeWebDavSettingsBackend implements WebDavSettingsBackend {
  FakeWebDavSettingsBackend({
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
  int? gateOnSaveCall;
  Completer<void>? saveGate;
  int? failOnSaveCall;

  @override
  Future<void> save({bool syncData = true}) async {
    saveCalls++;
    syncDataFlags.add(syncData);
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
