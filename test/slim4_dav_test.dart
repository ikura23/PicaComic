import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

import 'support/slim_fixtures_webdav.dart';

class _CountingSubmitter extends WebDavSettingsSubmitter {
  _CountingSubmitter({
    required WebDavSettingsBackend backend,
    required Future<bool> Function(String config) upload,
    required Future<bool> Function(String config) download,
  }) : super(backend: backend, upload: upload, download: download);

  int cancelCalls = 0;

  @override
  void cancel() {
    cancelCalls++;
    super.cancel();
  }
}

const _oldConfig = 'https://old.example/dav;old-user;old-pass;/old';

const _platforms = [
  ('Fluent', true),
  ('Material', false),
];

late List<String> _originalSettings;

Future<BuildContext> _pumpHarness(
  WidgetTester tester, {
  required bool fluentUi,
}) async {
  appdata.settings[91] = fluentUi ? '1' : '0';
  appdata.settings[103] = '0';
  late BuildContext pageContext;
  final home = Builder(
    builder: (context) {
      pageContext = context;
      return const SizedBox.shrink();
    },
  );
  await tester.pumpWidget(
    fluentUi
        ? fluent.FluentApp(
            navigatorKey: App.navigatorKey,
            home: home,
          )
        : MaterialApp(
            navigatorKey: App.navigatorKey,
            home: home,
          ),
  );
  await tester.pump();
  return pageContext;
}

List<TextEditingController> _fieldControllers(
  WidgetTester tester,
  bool fluentUi,
) {
  if (fluentUi) {
    return tester
        .widgetList<fluent.TextBox>(find.byType(fluent.TextBox))
        .map((field) => field.controller!)
        .toList(growable: false);
  }
  return tester
      .widgetList<TextField>(find.byType(TextField))
      .map((field) => field.controller!)
      .toList(growable: false);
}

List<bool> _obscureFlags(WidgetTester tester, bool fluentUi) {
  if (fluentUi) {
    return tester
        .widgetList<fluent.TextBox>(find.byType(fluent.TextBox))
        .map((field) => field.obscureText)
        .toList(growable: false);
  }
  return tester
      .widgetList<TextField>(find.byType(TextField))
      .map((field) => field.obscureText)
      .toList(growable: false);
}

void _editField(
  WidgetTester tester,
  bool fluentUi,
  int index,
  String value,
) {
  if (fluentUi) {
    final field = tester.widget<fluent.TextBox>(
      find.byType(fluent.TextBox).at(index),
    );
    field.controller!.text = value;
    return;
  }
  final field = tester.widget<TextField>(find.byType(TextField).at(index));
  field.controller!.text = value;
}

Future<void> _setAutoSync(
  WidgetTester tester,
  bool fluentUi,
  bool value,
) async {
  if (fluentUi) {
    tester
        .widget<fluent.ToggleSwitch>(find.byType(fluent.ToggleSwitch))
        .onChanged
        ?.call(value);
  } else {
    tester.widget<Switch>(find.byType(Switch)).onChanged?.call(value);
  }
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _selectUpload(
  WidgetTester tester,
  bool fluentUi, {
  required bool upload,
}) async {
  if (fluentUi) {
    final radios = tester
        .widgetList<fluent.RadioButton>(find.byType(fluent.RadioButton))
        .toList(growable: false);
    if (upload) {
      radios[0].onChanged?.call(false);
    } else {
      radios[1].onChanged?.call(true);
    }
  } else {
    tester
        .widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>))
        .onChanged
        .call(upload);
  }
  await tester.pump();
}

Finder _submitButtonFinder(bool fluentUi) => fluentUi
    ? find.byType(fluent.FilledButton)
    : find.byType(FilledButton);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _originalSettings = List<String>.from(appdata.settings);
    while (appdata.settings.length <= 103) {
      appdata.settings.add('0');
    }
    appdata.settings[91] = '0';
    appdata.settings[103] = '0';
  });

  tearDown(() {
    appdata.settings = _originalSettings;
  });

  group('WebDAV 双平台表单共享状态', () {
    test('四段配置初始化为输入字段并按旧协议生成请求', () {
      final backend = FakeWebDavSettingsBackend(
        config: _oldConfig,
        version: '7',
        disableSync: '3',
        autoSync: false,
      );
      final submitter = WebDavSettingsSubmitter(
        backend: backend,
        upload: (_) async => true,
        download: (_) async => true,
      );
      final form = WebDavSettingsFormController(
        submitter: submitter,
        webDavConfig: 'https://dav.example/pica;alice;secret;/backup',
        disableSync: 'field0, field1',
        autoSync: true,
      );

      expect(form.urlController.text, 'https://dav.example/pica');
      expect(form.usernameController.text, 'alice');
      expect(form.passwordController.text, 'secret');
      expect(form.pathController.text, '/backup');
      expect(form.disableSyncController.text, 'field0, field1');
      expect(form.hasWebDavConfig, isTrue);
      expect(form.autoSync, isTrue);
      expect(form.upload, isTrue);

      final request = form.toRequest();
      expect(request.url, 'https://dav.example/pica');
      expect(request.username, 'alice');
      expect(request.password, 'secret');
      expect(request.path, '/backup');
      expect(request.config, 'https://dav.example/pica;alice;secret;/backup');
      expect(request.disableSync, 'field0, field1');
      expect(request.autoSync, isTrue);
      expect(request.upload, isTrue);
      expect(request.shouldDisable, isFalse);
    });

    test('空配置与异常分段保留旧版提示判断和字段提取行为', () {
      final submitter = WebDavSettingsSubmitter(
        backend: FakeWebDavSettingsBackend(),
        upload: (_) async => true,
        download: (_) async => true,
      );

      final empty = WebDavSettingsFormController(submitter: submitter);
      expect(empty.urlController.text, '');
      expect(empty.usernameController.text, '');
      expect(empty.passwordController.text, '');
      expect(empty.pathController.text, '');
      expect(empty.hasWebDavConfig, isTrue);
      expect(empty.toRequest().shouldDisable, isTrue);

      final short = WebDavSettingsFormController(
        submitter: submitter,
        webDavConfig: 'https://dav.example;user',
      );
      expect(short.urlController.text, '');
      expect(short.usernameController.text, '');
      expect(short.passwordController.text, '');
      expect(short.pathController.text, '');
      expect(short.hasWebDavConfig, isTrue);

      final extra = WebDavSettingsFormController(
        submitter: submitter,
        webDavConfig: 'a;b;c;d;e',
      );
      expect(extra.urlController.text, 'a');
      expect(extra.usernameController.text, 'b');
      expect(extra.passwordController.text, 'c');
      expect(extra.pathController.text, 'd');
      expect(extra.hasWebDavConfig, isFalse);
      expect(extra.toRequest().config, 'a;b;c;d');
      expect(extra.toRequest().shouldDisable, isFalse);
    });

    test('切换自动同步和方向不裁剪字段，请求保留密码与空白原文', () {
      final form = WebDavSettingsFormController(
        submitter: WebDavSettingsSubmitter(
          backend: FakeWebDavSettingsBackend(),
          upload: (_) async => true,
          download: (_) async => true,
        ),
        webDavConfig: '  ;user; pass ;/path',
        disableSync: '9',
        autoSync: true,
      );

      form.autoSync = false;
      form.upload = false;
      form.disableSyncController.text = ' field0 ';
      var request = form.toRequest();
      expect(request.url, '  ');
      expect(request.username, 'user');
      expect(request.password, ' pass ');
      expect(request.path, '/path');
      expect(request.config, '  ;user; pass ;/path');
      expect(request.disableSync, ' field0 ');
      expect(request.autoSync, isFalse);
      expect(request.upload, isFalse);
      expect(request.shouldDisable, isTrue);

      form.upload = true;
      form.autoSync = true;
      request = form.toRequest();
      expect(request.upload, isTrue);
      expect(request.autoSync, isTrue);
      expect(request.password, ' pass ');
      expect(request.url, '  ');
    });

    test('同一弹窗生命周期内取消通知只触发一次', () {
      final counter = _CountingSubmitter(
        backend: FakeWebDavSettingsBackend(config: _oldConfig),
        upload: (_) async => true,
        download: (_) async => true,
      );
      final form = WebDavSettingsFormController(
        submitter: counter,
        webDavConfig: _oldConfig,
      );

      form.cancel();
      form.cancel();
      form.cancel();
      expect(counter.cancelCalls, 1);
    });
  });

  for (final (platformName, fluentUi) in _platforms) {
    group('$platformName WebDAV 表单行为', () {
      testWidgets('字段、帮助、手动切换与提交状态保持双平台一致', (tester) async {
        final backend = FakeWebDavSettingsBackend(
          config: _oldConfig,
          version: '7',
          disableSync: 'old, fields',
          autoSync: false,
        );
        final pending = Completer<bool>();
        final uploads = <String>[];
        final downloads = <String>[];
        final submitter = _CountingSubmitter(
          backend: backend,
          upload: (config) {
            uploads.add(config);
            return pending.future;
          },
          download: (config) {
            downloads.add(config);
            return pending.future;
          },
        );
        final form = WebDavSettingsFormController(
          submitter: submitter,
          webDavConfig: 'https://dav.example/old;alice;secret;/backup',
          disableSync: '1, 2',
          autoSync: true,
        );

        final context = await _pumpHarness(tester, fluentUi: fluentUi);
        showWebDavSettingsDialog(context, form);
        await tester.pumpAndSettle();

        final controllers = _fieldControllers(tester, fluentUi);
        expect(controllers.length, 5);
        expect(
          controllers.map((controller) => controller.text).toList(),
          [
            'https://dav.example/old',
            'alice',
            'secret',
            '/backup',
            '1, 2',
          ],
        );
        expect(_obscureFlags(tester, fluentUi),
            [false, false, true, false, false]);
        expect(
          find.text('操作成功后，应用将自动与服务器同步数据。'),
          findsOneWidget,
        );
        if (fluentUi) {
          expect(find.text('取消'), findsOneWidget);
          expect(
            tester.widget<Icon>(find.byIcon(Icons.help_outline)).size,
            16,
          );
        } else {
          expect(find.byIcon(Icons.close), findsOneWidget);
          expect(
            tester.widget<Icon>(find.byIcon(Icons.help_outline)).size,
            isNull,
          );
        }

        await tester.ensureVisible(find.byIcon(Icons.help_outline));
        await tester.tap(find.byIcon(Icons.help_outline));
        await tester.pumpAndSettle();
        expect(find.text('跳过同步字段'), findsOneWidget);
        expect(
          find.text('同步数据时跳过某些设置字段，这意味着这些字段不会被上传/覆盖。'),
          findsOneWidget,
        );
        Navigator.of(tester.element(find.text('跳过同步字段'))).pop();
        await tester.pumpAndSettle();
        expect(find.text('跳过同步字段'), findsNothing);

        _editField(tester, fluentUi, 0, 'https://dav.example/new');
        _editField(tester, fluentUi, 1, 'bob');
        _editField(tester, fluentUi, 2, 'new-pass');
        _editField(tester, fluentUi, 3, '/new');
        _editField(tester, fluentUi, 4, '3, 4');

        await _setAutoSync(tester, fluentUi, false);
        expect(form.autoSync, isFalse);
        expect(
          find.text('操作成功后，应用将自动与服务器同步数据。'),
          findsNothing,
        );
        final afterToggleControllers = _fieldControllers(tester, fluentUi);
        expect(
          afterToggleControllers.map((controller) => controller.text).toList(),
          [
            'https://dav.example/new',
            'bob',
            'new-pass',
            '/new',
            '3, 4',
          ],
        );
        for (var i = 0; i < controllers.length; i++) {
          expect(
            identical(afterToggleControllers[i], controllers[i]),
            isTrue,
          );
        }
        await _setAutoSync(tester, fluentUi, true);
        expect(form.autoSync, isTrue);
        expect(
          find.text('操作成功后，应用将自动与服务器同步数据。'),
          findsOneWidget,
        );

        await _selectUpload(tester, fluentUi, upload: false);
        expect(form.upload, isFalse);
        await _selectUpload(tester, fluentUi, upload: true);
        expect(form.upload, isTrue);
        await _selectUpload(tester, fluentUi, upload: false);
        expect(form.upload, isFalse);

        final submitFinder = _submitButtonFinder(fluentUi);
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        if (fluentUi) {
          expect(
            tester
                .widget<fluent.FilledButton>(find.byType(fluent.FilledButton))
                .onPressed,
            isNull,
          );
        } else {
          expect(
            tester
                .widget<FilledButton>(find.byType(FilledButton))
                .onPressed,
            isNull,
          );
        }
        expect(downloads, ['https://dav.example/new;bob;new-pass;/new']);
        expect(uploads, isEmpty);

        pending.complete(true);
        await tester.pumpAndSettle();
        expect(find.text('Webdav'), findsNothing);
        expect(
          backend.config,
          'https://dav.example/new;bob;new-pass;/new',
        );
        expect(backend.version, '0');
        expect(backend.disableSync, '3, 4');
        expect(backend.autoSync, isTrue);
        expect(submitter.cancelCalls, 1);
      });

      testWidgets('提交失败后恢复旧配置并可在原弹窗重试成功', (tester) async {
        final backend = FakeWebDavSettingsBackend(
          config: _oldConfig,
          version: '7',
          disableSync: '3',
          autoSync: false,
        );
        final uploads = <String>[];
        final submitter = _CountingSubmitter(
          backend: backend,
          upload: (config) async {
            uploads.add(config);
            return uploads.length > 1;
          },
          download: (_) async => false,
        );
        final form = WebDavSettingsFormController(
          submitter: submitter,
          webDavConfig: 'https://dav.example/new;new-user;new-pass;/new',
          disableSync: '4',
          autoSync: true,
        );

        final context = await _pumpHarness(tester, fluentUi: fluentUi);
        showWebDavSettingsDialog(context, form);
        await tester.pumpAndSettle();

        final submitFinder = _submitButtonFinder(fluentUi);
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 3));

        expect(uploads, ['https://dav.example/new;new-user;new-pass;/new']);
        expect(find.text('Webdav'), findsOneWidget);
        expect(find.text('继续'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(backend.config, _oldConfig);
        expect(backend.version, '7');
        expect(backend.disableSync, '3');
        expect(backend.autoSync, isFalse);

        final retryFinder = _submitButtonFinder(fluentUi);
        await tester.ensureVisible(retryFinder);
        await tester.tap(retryFinder);
        await tester.pumpAndSettle();

        expect(uploads.length, 2);
        expect(find.text('Webdav'), findsNothing);
        expect(
          backend.config,
          'https://dav.example/new;new-user;new-pass;/new',
        );
        expect(backend.disableSync, '4');
        expect(backend.autoSync, isTrue);
        expect(submitter.cancelCalls, 1);
      });

      testWidgets('提交中关闭或取消弹窗只清理一次并回滚配置', (tester) async {
        final backend = FakeWebDavSettingsBackend(
          config: _oldConfig,
          version: '7',
          disableSync: '3',
          autoSync: false,
        );
        final pending = Completer<bool>();
        final uploads = <String>[];
        final submitter = _CountingSubmitter(
          backend: backend,
          upload: (config) {
            uploads.add(config);
            return pending.future;
          },
          download: (_) async => false,
        );
        final form = WebDavSettingsFormController(
          submitter: submitter,
          webDavConfig: 'https://dav.example/new;new-user;new-pass;/new',
          disableSync: '4',
          autoSync: true,
        );

        final context = await _pumpHarness(tester, fluentUi: fluentUi);
        showWebDavSettingsDialog(context, form);
        await tester.pumpAndSettle();

        final submitFinder = _submitButtonFinder(fluentUi);
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(uploads.length, 1);
        expect(
          backend.config,
          'https://dav.example/new;new-user;new-pass;/new',
        );

        if (fluentUi) {
          await tester.tap(find.text('取消'));
        } else {
          await tester.ensureVisible(find.byIcon(Icons.close));
          await tester.pump();
          await tester.tap(find.byIcon(Icons.close));
        }
        await tester.pumpAndSettle();

        expect(find.text('Webdav'), findsNothing);
        expect(submitter.cancelCalls, 1);
        expect(backend.config, _oldConfig);
        expect(backend.version, '7');
        expect(backend.disableSync, '3');
        expect(backend.autoSync, isFalse);

        pending.complete(true);
        await tester.pumpAndSettle();
        expect(submitter.cancelCalls, 1);
        expect(backend.config, _oldConfig);
        expect(backend.version, '7');
        expect(backend.disableSync, '3');
        expect(backend.autoSync, isFalse);
      });
    });
  }
}
