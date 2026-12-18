import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/image_translation/pre_translation_tasks.dart';

void main() {
  test('预翻译工程 JSON 往返保留进度、暂停、失败页与时间', () {
    final task = PreTranslationTask(
      id: 'task-1',
      cid: 'comic-1',
      sourceKey: 'source',
      comicType: ComicType.values.first,
      title: '标题',
      cover: 'cover',
      createdAt: DateTime.parse('2025-01-02T03:04:05.000'),
      finishedAt: DateTime.parse('2025-01-02T04:05:06.000'),
      status: PreTranslationTaskStatus.paused,
      chapters: [
        PreTranslationChapter(
          eid: 'chapter-1',
          title: '第一话',
          total: 8,
          done: 5,
          failed: 2,
          canceled: true,
          paused: true,
          failedPages: {1, 6},
        ),
        PreTranslationChapter(eid: 'chapter-2', title: '第二话'),
      ],
    );
    final restored = PreTranslationTask.fromJson(
      Map<String, dynamic>.from(task.toJson()),
    );
    expect(restored.id, task.id);
    expect(restored.cid, task.cid);
    expect(restored.sourceKey, task.sourceKey);
    expect(restored.comicType, task.comicType);
    expect(restored.title, task.title);
    expect(restored.cover, task.cover);
    expect(restored.createdAt, task.createdAt);
    expect(restored.finishedAt, task.finishedAt);
    expect(restored.status, PreTranslationTaskStatus.paused);
    expect(restored.chapters, hasLength(2));
    final chapter = restored.chapters.first;
    expect(chapter.eid, 'chapter-1');
    expect(chapter.title, '第一话');
    expect(chapter.total, 8);
    expect(chapter.done, 5);
    expect(chapter.failed, 2);
    expect(chapter.canceled, isTrue);
    expect(chapter.paused, isTrue);
    expect(chapter.failedPages, {1, 6});
    expect(restored.chapters.last.eid, 'chapter-2');
    expect(restored.chapters.last.failedPages, isEmpty);
  });

  test('活动队列恢复区分自动恢复与手动暂停', () {
    final running = <String, dynamic>{
      'id': 'run',
      'cid': 'comic',
      'sourceKey': 'source',
      'chapters': [
        {'eid': '1', 'total': 2, 'done': 1},
      ],
      'finishedAt': '2025-01-01T00:00:00.000',
    };
    final paused = {...running, 'id': 'paused', 'keepPaused': true};
    final restored = readTranslationQueue([
      running,
      paused,
    ], active: true).toList();
    expect(restored, hasLength(2));
    expect(restored[0].isRunning, isTrue);
    expect(restored[0].finishedAt, isNull);
    expect(restored[1].status, PreTranslationTaskStatus.paused);
    expect(restored[1].finishedAt, isNull);
    final history = readTranslationQueue([
      {...running, 'id': 'done', 'status': 'completed'},
    ], active: false).single;
    expect(history.status, PreTranslationTaskStatus.completed);
  });

  test('损坏或重复的预翻译记录被隔离，不影响同批有效任务', () {
    final valid = <String, dynamic>{
      'id': 'valid',
      'cid': 'comic',
      'sourceKey': 'source',
      'comicType': 0,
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
      42,
      {},
      {...valid, 'id': 'bad-type', 'comicType': 9999},
      {...valid, 'id': 'bad-chapters', 'chapters': 'oops'},
      {
        ...valid,
        'id': 'bad-counts',
        'chapters': [
          {'eid': '1', 'total': 2, 'done': 2, 'failed': 1},
        ],
      },
      {
        ...valid,
        'id': 'negative',
        'chapters': [
          {'eid': '1', 'total': 2, 'done': -1},
        ],
      },
      {
        ...valid,
        'id': 'bad-failed-page',
        'chapters': [
          {
            'eid': '1',
            'total': 2,
            'done': 1,
            'failed': 1,
            'failedPages': [2],
          },
        ],
      },
      {
        ...valid,
        'id': 'bad-field',
        'chapters': [
          {'eid': '1', 'total': 'two'},
        ],
      },
      {
        ...valid,
        'id': 'duplicate-chapter',
        'chapters': [
          {'eid': '1', 'total': 1},
          {'eid': '1', 'total': 1},
        ],
      },
      valid,
      valid,
    ], active: false).toList();
    expect(restored, hasLength(1));
    expect(restored.single.id, 'valid');
    expect(restored.single.chapters.single.failedPages, {1});
  });

  test('空或非列表队列记录安全返回空结果', () {
    expect(readTranslationQueue(null, active: true), isEmpty);
    expect(readTranslationQueue('broken', active: false), isEmpty);
    expect(readTranslationQueue([], active: true), isEmpty);
  });
}
