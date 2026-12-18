import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:pica_comic/foundation/image_translation/translation_types.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('翻译区域 JSON 往返保留擦除框与行高', () {
    final original = TranslatedRegion(
      rect: IntRect(1, 2, 30, 40),
      eraseRect: IntRect(2, 3, 28, 38),
      eraseRects: [IntRect(2, 3, 12, 38), IntRect(14, 3, 28, 38)],
      text: '译文',
      backgroundColor: 0xFFFFFFFF,
      textColor: 0xFF202020,
      lineHeight: 18,
    );
    final decoded = TranslatedRegion.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(original.toJson()))),
    );
    expect(decoded.rect.left, 1);
    expect(decoded.rect.bottom, 40);
    expect(decoded.eraseRect.left, 2);
    expect(decoded.eraseRects, hasLength(2));
    expect(decoded.eraseRects.last.right, 28);
    expect(decoded.text, '译文');
    expect(decoded.backgroundColor, 0xFFFFFFFF);
    expect(decoded.textColor, 0xFF202020);
    expect(decoded.lineHeight, 18);
  });

  test('损坏的翻译区域抛出格式错误而不是类型错误', () {
    final valid = {
      'l': 0,
      't': 0,
      'r': 10,
      'b': 10,
      'text': 'x',
      'bg': 0,
      'fg': 0,
    };
    expect(
      () => TranslatedRegion.fromJson({...valid, 'l': 'bad'}),
      throwsFormatException,
    );
    expect(
      () => TranslatedRegion.fromJson({...valid, 'text': 1}),
      throwsFormatException,
    );
    expect(
      () => TranslatedRegion.fromJson({...valid, 'r': 0}),
      throwsFormatException,
    );
    expect(
      () => TranslatedRegion.fromJson({
        ...valid,
        'es': [
          [0, 0, 10],
        ],
      }),
      throwsFormatException,
    );
    expect(
      () => TranslatedRegion.fromJson({...valid, 'lh': -1}),
      throwsFormatException,
    );
  });

  test('存储中的损坏区域不会伪装成无文本页面', () {
    expect(TranslationStore.decodeStoredRegions('[]'), isEmpty);
    expect(TranslationStore.decodeStoredRegions('{}'), isNull);
    expect(TranslationStore.decodeStoredRegions('null'), isNull);
    expect(TranslationStore.decodeStoredRegions('not json'), isNull);
    expect(TranslationStore.decodeStoredRegions('[1]'), isNull);
    expect(TranslationStore.decodeStoredRegions(null), isNull);
    expect(
      TranslationStore.decodeStoredRegions(
        jsonEncode([
          {'l': 0, 't': 0, 'r': 10, 'b': 10, 'text': 'x', 'bg': 0, 'fg': 0},
        ]),
      ),
      hasLength(1),
    );
  });

  test('加载快照时跳过损坏行并保留可用翻译', () {
    final store = TranslationStore.create()..isInitialized = true;
    addTearDown(store.close);
    final validRegions = jsonEncode([
      {'l': 0, 't': 0, 'r': 10, 'b': 10, 'text': 'ok', 'bg': 0, 'fg': 0},
    ]);
    store.applySnapshotForTest(
      pages: [
        ['good', validRegions, 100],
        ['bad-json', '{', 100],
        ['bad-shape', '{}', 100],
        ['bad-time', validRegions, 'yesterday'],
        ['', validRegions, 1],
        ['short'],
      ],
      chapters: [
        [
          'prefix@',
          'local',
          'comic',
          'chapter',
          'ja',
          'zh',
          '',
          '',
          '',
          1,
          100,
        ],
        ['bad', null],
      ],
      pageCounts: [
        ['local', 'comic', 'chapter', 12, 100],
        ['local', 'comic', 'bad', 0, 100],
        ['local', 'comic', 'bad2', '12', 100],
      ],
    );
    expect(store.count, 2);
    expect(store.get('good'), hasLength(1));
    expect(store.get('bad-json'), isNull);
    expect(store.get('bad-shape'), isNull);
    expect(store.get('bad-time'), hasLength(1));
    expect(store.chapters, hasLength(1));
    expect(store.chapterPageCounts('local', 'comic'), {'chapter': 12});
  });

  test('旧版翻译键迁移保留数据且不覆盖新版结果', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.dispose);
    db.execute(
      'create table translated_page (cache_key text primary key, regions text, time int);',
    );
    const legacyKey = 'pageTranslation@ja>zh@local@comic@chapter@p1@';
    const currentKey = 'pageTranslation@2@ja>zh@local@comic@chapter@p1@';
    db.execute('insert into translated_page values (?, ?, ?);', [
      legacyKey,
      '[{"l":0,"t":0,"r":5,"b":5,"text":"old","bg":0,"fg":0}]',
      10,
    ]);
    db.execute('insert into translated_page values (?, ?, ?);', [
      currentKey,
      '[]',
      20,
    ]);
    TranslationStore.migrateLegacyKeys(db);
    final rows = db.select(
      'select cache_key, regions, time from translated_page order by cache_key;',
    );
    expect(rows, hasLength(1));
    expect(rows.single['cache_key'], currentKey);
    expect(rows.single['regions'], '[]');
    expect(rows.single['time'], 20);
  });

  test('结构不一致的翻译表迁移保留原字段数据', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.dispose);
    db.execute(
      'create table translated_page (cache_key text primary key, regions text, time int, foreign_col text);',
    );
    db.execute('insert into translated_page values (?, ?, ?, ?);', [
      'k',
      '[]',
      42,
      'foreign',
    ]);
    TranslationStore.migrateSchema(db);
    final columns = db
        .select('pragma table_info(translated_page);')
        .map((row) => row['name'] as String)
        .toSet();
    expect(columns, {'cache_key', 'regions', 'time'});
    final row = db.select('select * from translated_page;').single;
    expect(row['cache_key'], 'k');
    expect(row['regions'], '[]');
    expect(row['time'], 42);
  });
}
