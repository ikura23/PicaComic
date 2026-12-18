import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:sqlite3/sqlite3.dart';

const _page1Key = 'pageTranslation@2@ja>zh@local@comic-1@chapter-1@p1@';
const _page2Key = 'pageTranslation@2@ja>zh@local@comic-1@chapter-1@p2@';
const _localOnlyKey = 'pageTranslation@2@ja>zh@local@comic-1@chapter-1@p3@';

List<Map<String, dynamic>> _structuredRegions() => [
  {
    'l': 10,
    't': 20,
    'r': 110,
    'b': 80,
    'text': '译文第一行\n译文第二行',
    'bg': 0xFFFFFFFF,
    'fg': 0xFF202020,
    'el': 12,
    'et': 22,
    'er': 108,
    'eb': 78,
    'es': [
      [12, 22, 60, 78],
      [64, 22, 108, 78],
    ],
    'lh': 18,
  },
];

Database _openTranslationDb() {
  final db = sqlite3.openInMemory();
  db.execute('''
    create table translated_page (
      cache_key text primary key,
      regions text,
      time int
    );
  ''');
  db.execute('''
    create table translated_chapter_index (
      scope_prefix text primary key,
      source_key text not null,
      comic_id text not null,
      chapter_id text not null,
      source_lang text not null,
      target_lang text not null,
      comic_title text not null default '',
      comic_cover text not null default '',
      chapter_title text not null default '',
      page_count int not null default 0,
      updated_at int not null default 0
    );
  ''');
  db.execute('''
    create table chapter_page_count (
      source_key text not null,
      comic_id text not null,
      chapter_id text not null,
      total_pages int not null,
      updated_at int not null,
      primary key (source_key, comic_id, chapter_id)
    );
  ''');
  return db;
}

void main() {
  test('工程拒绝旧图片地址和无效页码，不改动本地译文', () {
    final db = _openTranslationDb();
    addTearDown(db.dispose);
    for (final key in [
      'unknown',
      _page1Key.replaceFirst('p1@', 'image.png'),
      _page1Key.replaceFirst('p1@', 'file:///sample.png'),
      _page1Key.replaceFirst('p1@', 'p-1@'),
    ]) {
      final json = jsonEncode({
        'version': 1,
        'pages': [
          {'cacheKey': key, 'regions': [], 'time': 100},
        ],
      });
      expect(
        () => TranslationStore.decodeProject(db, json),
        throwsFormatException,
      );
    }
    expect(db.select('select * from translated_page'), isEmpty);
  });

  test('工程导出导入保留真实格式 cache_key 与结构化排版', () {
    final source = _openTranslationDb();
    addTearDown(source.dispose);
    final target = _openTranslationDb();
    addTearDown(target.dispose);

    source.execute(
      'insert into translated_page (cache_key, regions, time) values (?, ?, ?);',
      [_page1Key, jsonEncode(_structuredRegions()), 100],
    );
    source.execute(
      'insert into translated_page (cache_key, regions, time) values (?, ?, ?);',
      [_page2Key, '[]', 200],
    );

    final encoded = TranslationStore.encodeProject(source);
    final project = jsonDecode(encoded) as Map<String, dynamic>;
    expect(project['version'], 1);
    final exportedPages = (project['pages'] as List)
        .cast<Map<String, dynamic>>();
    expect(exportedPages, hasLength(2));
    final exported1 = exportedPages.firstWhere(
      (page) => page['cacheKey'] == _page1Key,
    );
    expect(exported1['time'], 100);
    expect(exported1['regions'], _structuredRegions());
    final exported2 = exportedPages.firstWhere(
      (page) => page['cacheKey'] == _page2Key,
    );
    expect(exported2['time'], 200);
    expect(exported2['regions'], isEmpty);

    final applied = TranslationStore.decodeProject(target, encoded);
    expect(applied, 2);

    final rows = target.select(
      'select cache_key, regions, time from translated_page '
      'order by cache_key;',
    );
    expect(rows, hasLength(2));
    expect(rows[0]['cache_key'], _page1Key);
    expect(rows[1]['cache_key'], _page2Key);
    expect(rows[0]['time'], 100);
    expect(rows[1]['time'], 200);

    final regions = TranslationStore.decodeStoredRegions(rows[0]['regions']);
    expect(regions, isNotNull);
    expect(regions, hasLength(1));
    final region = regions!.single;
    expect(region.rect.left, 10);
    expect(region.rect.top, 20);
    expect(region.rect.right, 110);
    expect(region.rect.bottom, 80);
    expect(region.eraseRect.left, 12);
    expect(region.eraseRect.right, 108);
    expect(region.eraseRects, hasLength(2));
    expect(region.eraseRects.first.right, 60);
    expect(region.eraseRects.last.left, 64);
    expect(region.eraseRects.last.right, 108);
    expect(region.text, '译文第一行\n译文第二行');
    expect(region.backgroundColor, 0xFFFFFFFF);
    expect(region.textColor, 0xFF202020);
    expect(region.lineHeight, 18);

    final emptyRegions = TranslationStore.decodeStoredRegions(
      rows[1]['regions'],
    );
    expect(emptyRegions, isEmpty);
  });

  test('重复导入不覆盖本地记录也不重复计数', () {
    final source = _openTranslationDb();
    addTearDown(source.dispose);
    final target = _openTranslationDb();
    addTearDown(target.dispose);

    source.execute(
      'insert into translated_page (cache_key, regions, time) values (?, ?, ?);',
      [_page1Key, jsonEncode(_structuredRegions()), 100],
    );
    source.execute(
      'insert into translated_page (cache_key, regions, time) values (?, ?, ?);',
      [_page2Key, '[]', 200],
    );
    final encoded = TranslationStore.encodeProject(source);

    final localRegions = jsonEncode([
      {
        'l': 1,
        't': 2,
        'r': 30,
        'b': 40,
        'text': '本地译文',
        'bg': 0xFFFFFFFF,
        'fg': 0xFF000000,
      },
    ]);
    target.execute(
      'insert into translated_page (cache_key, regions, time) values (?, ?, ?);',
      [_page1Key, localRegions, 999],
    );

    final firstImport = TranslationStore.decodeProject(target, encoded);
    expect(firstImport, 1);
    final secondImport = TranslationStore.decodeProject(target, encoded);
    expect(secondImport, 0);

    final rows = target.select(
      'select cache_key, regions, time from translated_page '
      'order by cache_key;',
    );
    expect(rows, hasLength(2));
    expect(rows[0]['cache_key'], _page1Key);
    expect(rows[0]['regions'], localRegions);
    expect(rows[0]['time'], 999);
    expect(rows[1]['cache_key'], _page2Key);
    expect(rows[1]['time'], 200);
    expect(target.select('select count(*) from translated_page;').first[0], 2);
    final chapterIndex = target.select(
      'select page_count from translated_chapter_index where scope_prefix = ?;',
      ['pageTranslation@2@ja>zh@local@comic-1@chapter-1@'],
    );
    expect(chapterIndex, hasLength(1));
    expect(chapterIndex.single['page_count'], 2);
  });

  test('工程中靠后的页面损坏时不产生部分写入', () {
    final target = _openTranslationDb();
    addTearDown(target.dispose);

    final localRegions = jsonEncode([
      {
        'l': 1,
        't': 2,
        'r': 30,
        'b': 40,
        'text': '已有本地译文',
        'bg': 0xFFFFFFFF,
        'fg': 0xFF000000,
      },
    ]);
    target.execute(
      'insert into translated_page (cache_key, regions, time) values (?, ?, ?);',
      [_localOnlyKey, localRegions, 50],
    );

    final damaged = jsonEncode({
      'version': 1,
      'pages': [
        {'cacheKey': _page1Key, 'regions': _structuredRegions(), 'time': 100},
        {
          'cacheKey': _page2Key,
          'regions': [
            {'l': 0, 't': 0, 'r': 0, 'b': 10, 'text': '坏区域', 'bg': 0, 'fg': 0},
          ],
          'time': 200,
        },
      ],
    });

    expect(
      () => TranslationStore.decodeProject(target, damaged),
      throwsFormatException,
    );

    final rows = target.select(
      'select cache_key, regions, time from translated_page;',
    );
    expect(rows, hasLength(1));
    expect(rows.single['cache_key'], _localOnlyKey);
    expect(rows.single['regions'], localRegions);
    expect(rows.single['time'], 50);
  });
}
