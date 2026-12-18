import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/js_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final repo = Platform.environment['PICA_CONFIGS'];
  test(
    'parse the configured scripts with the app QuickJS engine',
    () async {
      final dir = await Directory.systemTemp.createTemp('pica-catalog-');
      App.dataPath = dir.path;
      addTearDown(() async {
        ComicSource.sources.clear();
        await dir.delete(recursive: true);
      });
      JsEngine.cacheJsInit(File('assets/init.js').readAsBytesSync());
      await JsEngine().init();
      expect(JsEngine().runCode('typeof ComicSource'), 'function');
      final entries =
          jsonDecode(File('$repo/index.json').readAsStringSync()) as List;
      expect(entries, isNotEmpty);
      await expectLater(
        ComicSourceParser().createAndParse(
          'class Sample extends ComicSource { name = "Test"; key = "x"; version = "1"; }',
          'bad.js',
          expectedKey: 'y',
        ),
        throwsA(isA<ComicSourceParseException>()),
      );
      expect(File('${dir.path}/comic_source/bad.js').existsSync(), isFalse);
      expect(ComicSource.find('x'), isNull);
      final failures = <String>[];
      for (final entry in entries) {
        final name = entry['fileName'] as String;
        try {
          final js = File('$repo/$name').readAsStringSync();
          final source = await ComicSourceParser().createAndParse(
            js,
            name,
            expectedKey: entry['key'],
            expectedVersion: entry['version'],
          );
          // Exclude deferred network initialization.
          ComicSource.sources.clear();
          expect(source.key, entry['key']);
          expect(source.version, entry['version']);
        } catch (error) {
          failures.add('$name $error');
        }
      }
      printOnFailure(
        'Parsed ${entries.length - failures.length}/${entries.length}',
      );
      expect(failures, isEmpty);
    },
    skip: repo == null
        ? 'Set PICA_CONFIGS and supply flutter_qjs native library'
        : false,
  );
}
