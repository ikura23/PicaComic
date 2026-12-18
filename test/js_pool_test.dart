import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/js_pool.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('启动过程中关闭，等待中的任务可以退出', () async {
    final engine = IsolateJsEngine(Uint8List(0));
    final first = engine.execute('() => 1', []);
    final second = engine.execute('() => 2', []);
    expect(engine.pendingTasks, 2);
    engine.close();
    await Future.wait([
      expectLater(first, throwsStateError),
      expectLater(second, throwsStateError),
    ]);
    expect(engine.pendingTasks, 0);
    engine.close();
  });

  test('任务出错后可以继续，释放空闲引擎后自动重新启动', () async {
    final pool = JSPool();
    addTearDown(pool.releaseIdle);
    expect(await pool.execute('(v) => v + 1', [2]), 3);
    await expectLater(pool.execute('null', []), throwsA(anything));
    final result = pool.execute('(v) => v + 1', [3]);
    pool.releaseIdle();
    expect(await result, 4);
    pool.releaseIdle();
    expect(await pool.execute('(v) => v + 1', [5]), 6);
  });
}
