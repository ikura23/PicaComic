import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/network/cookie_jar.dart';

/// Opt-in only. Use a trusted local catalog and a fresh report path.
/// The test checks that each source gets a result, not that every site is online.
void main() {
  if (Platform.environment['PICA_LIVE_REPORT'] != null &&
      Platform.environment['PICA_CONFIGS'] != null) {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
  }
  final repo = Platform.environment['PICA_CONFIGS'];
  final out = Platform.environment['PICA_LIVE_REPORT'];
  final filter = Platform.environment['PICA_KEYS']?.split(',');
  test(
    'check public catalog without an account',
    () async {
      final dir = await Directory.systemTemp.createTemp('pica-run-');
      App.dataPath = dir.path;
      App.cachePath = dir.path;
      addTearDown(() async {
        ComicSource.sources.clear();
        await dir.delete(recursive: true);
      });
      CacheManager.createForTest('${dir.path}/cache', '${dir.path}/cache.db');
      SingleInstanceCookieJar('${dir.path}/temporary.db');
      JsEngine.cacheJsInit(File('assets/init.js').readAsBytesSync());
      await JsEngine().init();
      expect(JsEngine().runCode('typeof ComicSource'), 'function');
      final list =
          jsonDecode(File('$repo/index.json').readAsStringSync()) as List;
      final output = File(out!)..createSync(exclusive: true);
      final pending = <ComicSource>[];
      void record(Map<String, dynamic> row) {
        output.writeAsStringSync(
          '${jsonEncode(row)}\n',
          mode: FileMode.append,
          flush: true,
        );
      }

      for (final e in list) {
        if (filter != null && !filter.contains(e['key'])) continue;
        final name = e['fileName'] as String;
        try {
          final source = await ComicSourceParser().createAndParse(
            File('$repo/$name').readAsStringSync(),
            name,
            expectedKey: e['key'],
            expectedVersion: e['version'],
          );
          pending.add(source);
        } catch (error) {
          record({'key': e['key'], 'state': 'parse_failed'});
          rethrow;
        }
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      Future<void> worker() async {
        while (pending.isNotEmpty) {
          final source = pending.removeAt(0);
          final status = await SourceHealthManager.instance
              .runDeepBusinessCheck(source.key);
          record({
            'key': source.key,
            'state': status.state.name,
            'message': status.message,
            for (final check in status.checks.entries)
              check.key.name: check.value.name,
          });
        }
      }

      final expected = pending.length;
      expect(expected, greaterThan(0));
      await Future.wait(List.generate(4, (_) => worker()));
      expect(output.readAsLinesSync(), hasLength(expected));
    },
    timeout: const Timeout(Duration(minutes: 12)),
    tags: ['live'],
    skip: repo == null || out == null,
  );
}
