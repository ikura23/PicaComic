import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_translation/translation_worker.dart';
import 'package:pica_comic/foundation/image_translation/translation_types.dart';
import 'package:pica_comic/foundation/image_translation/ordered_group_committer.dart';
import 'package:pica_comic/foundation/image_translation/rate_limiter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final worker = TranslationWorker.instance;
  Future<List<OcrBlock>> recognize() => worker.ocrPage(
    RgbaImage(1, 1, Uint8List(4)),
    sourceLang: 'auto',
    paths: WorkerModelPaths(detector: 'missing-model.onnx'),
  );

  test('启动识别时退出，正在等的页面全部返回', () async {
    final result = [recognize(), recognize()];
    worker.dispose();
    await Future.wait([
      for (final task in result) expectLater(task, throwsStateError),
    ]);
    expect(worker.isWarm, isFalse);
  });

  test('识别失败后不把模型标为已就绪', () async {
    addTearDown(worker.dispose);
    await expectLater(recognize(), throwsA(isA<Exception>()));
    expect(worker.isWarm, isFalse);
  });

  test('预翻译重复返回不重复计数，也不覆盖先返回的结果', () {
    final groups = OrderedGroupCommitter(0);
    final first = GroupResult(1, 0, {});
    final second = GroupResult(2, 0, {});
    expect(groups.record(1, second), isEmpty);
    expect(groups.record(1, first), isEmpty);
    expect(groups.record(0, first), [first, second]);
    expect(groups.record(1, second), isEmpty);
    expect(groups.hasPending, isFalse);
  });

  test('排队超时不会占用后续识别任务名额', () async {
    final gate = ConcurrencyGate((_) => 1);
    await gate.acquire('a');
    await expectLater(
      gate.acquire('a', maxWait: Duration.zero),
      throwsA(isA<TimeoutException>()),
    );
    final next = gate.acquire('a');
    gate.release('a');
    await next;
    expect(gate.activeOf('a'), 1);
    gate.release('a');
    expect(gate.activeOf('a'), 0);
    expect(gate.waitingOf('a'), 0);
  });
}
