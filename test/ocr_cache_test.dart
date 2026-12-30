import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/image_translation/ocr_cache.dart';
import 'package:pica_comic/foundation/image_translation/translation_types.dart';
import 'package:pica_comic/foundation/image_translation/translation_worker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File model;
  late int runs;
  Future<void> restart() async {
    final manager = CacheManager.createForTest(
      '${root.path}/cache',
      '${root.path}/cache.db',
    );
    await manager.checkCache();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-ocr-');
    model = await File('${root.path}/model').writeAsString('model');
    runs = 0;
    await restart();
  });
  tearDown(() async {
    CacheManager.instance = null;
    await root.delete(recursive: true);
  });

  Future<List<OcrBlock>> page({
    String key = 'a@1',
    int byte = 1,
    String source = 'ja',
    bool fail = false,
    bool clear = false,
  }) => OcrCache.resolve(
    pageKey: key,
    image: Uint8List.fromList([byte]),
    sourceLang: source,
    paths: WorkerModelPaths(detector: model.path),
    recognize: () async {
      runs++;
      if (fail) throw StateError('recognition failed');
      if (clear) await OcrCache.clear();
      return [
        OcrBlock(
          text: 'サンプル',
          language: 'ja',
          rect: IntRect(1, 2, 20, 21),
          eraseRect: IntRect(3, 4, 18, 19),
          eraseRects: [IntRect(3, 4, 9, 19), IntRect(12, 4, 18, 19)],
          backgroundColor: 0xffffffff,
          textColor: 0xff000000,
          lineHeight: 12,
        ),
      ];
    },
  );

  test(
    'failed translation can reuse raw OCR and line masks after restart',
    () async {
      await expectLater(() async {
        await page();
        throw StateError('LLM failed');
      }, throwsStateError);
      await restart();
      final block = (await page(fail: true)).single;
      expect(runs, 1);
      expect(block.text, 'サンプル');
      expect(block.language, 'ja');
      expect(block.rect.width, 19);
      expect(block.eraseRect.left, 3);
      expect(block.eraseRects.last.left, 12);
      expect(block.lineHeight, 12);
      expect(block.textColor, 0xff000000);
      expect(block.backgroundColor, 0xffffffff);
    },
  );
  test('change image, language or model invalidates recognition', () async {
    await page();
    await page(byte: 2);
    await page(byte: 2, source: 'auto');
    await model.writeAsString('new model');
    await page(byte: 2, source: 'auto');
    await page(byte: 2, source: 'auto');
    expect(runs, 4);
  });
  test('OCR failure and corrupted cache are retried', () async {
    await expectLater(page(fail: true), throwsStateError);
    await page();
    final path = await CacheManager().findCache('ocr@a@1');
    await File(path!).writeAsString('{');
    await page();
    await page();
    expect(runs, 3);
  });
  test('scope and global invalidation protect pending recognition', () async {
    await page();
    await page(key: 'b@1');
    await OcrCache.clear('a@');
    await page(key: 'b@1');
    await page();
    expect(runs, 3);
    await OcrCache.clear();
    await page(clear: true);
    await page();
    expect(runs, 5);
  });
}
