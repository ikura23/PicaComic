import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/reader_prefetch.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/foundation/image_translation/pre_translation_tasks.dart';

void main() {
  test('B01 循环默认无限，遵循文件重复次数，单次停在最后一帧', () {
    expect(
      AnimatedPlaybackSpeedController.instance.loopMode,
      AnimatedLoopMode.infinite,
    );
    expect(AnimatedLoopMode.infinite.frameLimit(5, 0), isNull);
    expect(AnimatedLoopMode.file.frameLimit(5, -1), isNull);
    expect(AnimatedLoopMode.file.frameLimit(5, 2), 15);
    expect(AnimatedLoopMode.once.frameLimit(5, -1), 5);
  });
  test('B03 预加载遵守上限，压力较高时降低或暂停', () {
    int count({
      int configured = 5,
      bool ios = false,
      bool busy = false,
      int used = 0,
      int pending = 0,
    }) => readerPrefetchCount(
      configured: configured,
      ios: ios,
      busy: busy,
      usedBytes: used,
      maximumBytes: 100,
      pending: pending,
    );
    expect(count(), 5);
    expect(count(configured: 0, busy: true), 0);
    expect(count(ios: true), 2);
    expect(count(busy: true), 1);
    expect(count(used: 75), 1);
    expect(count(used: 100), 0);
    expect(count(pending: 4), 0);
  });
  test('B04 服务器可达不能证明列表、搜索或图片业务正常', () {
    for (final code in [200, 401, 403, 503]) {
      expect(
        endpointHealth(EndpointProbeResult(ok: code != 503, statusCode: code)),
        SourceHealthState.unknown,
      );
    }
    expect(
      endpointHealth(const EndpointProbeResult(ok: false, reason: 'timeout')),
      SourceHealthState.unhealthy,
    );
  });
  test('B07 隔离损坏翻译任务、去重、保留手动暂停与失败页', () {
    final valid = <String, dynamic>{
      'id': 'id',
      'cid': 'comic',
      'keepPaused': true,
      'chapters': [
        {
          'eid': '1',
          'total': 3,
          'done': 1,
          'failed': 1,
          'failedPages': [1],
        },
      ],
    };
    final restored = readTranslationQueue([
      null,
      {},
      {...valid, 'comicType': 9999},
      {...valid, 'chapters': 'bad'},
      {
        ...valid,
        'chapters': [
          {'done': -1},
        ],
      },
      valid,
      valid,
      {...valid, 'id': 'next', 'keepPaused': false},
    ], active: true).toList();
    expect(restored, hasLength(2));
    expect(restored.first.status, PreTranslationTaskStatus.paused);
    expect(restored.first.chapters.single.failedPages, {1});
    expect(restored.last.isRunning, isTrue);
    expect(
      readTranslationQueue([
        restored.first.toJson(),
      ], active: false).single.status,
      PreTranslationTaskStatus.paused,
    );
  });
}
