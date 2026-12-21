// 26121719 SLIM6 等价回归：下载书库排序（getAll 输入顺序 + 索引二次排序）。
// 仅构造内存数据，不读取真实书库、不触发网络与数据库。
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/pages/download_library_view.dart';

import 'support/slim_fixtures_download.dart';

FakeDownloadedItem _downloaded(
  String id, {
  required String name,
  String subTitle = '',
  double? size,
  DateTime? time,
  List<String> tags = const [],
}) {
  return FakeDownloadedItem(
    id: id,
    name: name,
    subTitle: subTitle,
    tags: tags,
    type: DownloadType.picacg,
    comicSize: size,
    time: time,
  );
}

UnifiedLocalComicRef _local(
  String id, {
  required String title,
  String subtitle = '',
  DateTime? modifiedAt,
  LocalComicMetadata? metadata,
}) {
  return UnifiedLocalComicRef(
    id: id,
    path: '/local/$id',
    title: title,
    modifiedAt: modifiedAt,
    subtitle: subtitle,
    metadata: metadata,
  );
}

List<String> _indexOrder({
  required List<DownloadedItem> downloaded,
  required List<UnifiedLocalComicRef> local,
  required String sortSetting,
}) {
  final index = DownloadLibraryIndex.build(
    downloaded: downloaded,
    local: local,
    sortSetting: sortSetting,
  );
  return [for (final entry in index.query().entries) entry.id];
}

/// 优化前的完整行为参考：buildUnifiedLibraryEntries 后按旧索引元组严格排序。
List<String> _legacyOrder({
  required List<DownloadedItem> downloaded,
  required List<UnifiedLocalComicRef> local,
  required String sortSetting,
}) {
  final sort = DownloadLibrarySort.parse(sortSetting);
  final raw = buildUnifiedLibraryEntries(downloaded: downloaded, local: local);
  final indexed = <(int, UnifiedLibraryEntry)>[
    for (var i = 0; i < raw.length; i++) (i, raw[i]),
  ];
  indexed.sort((a, b) {
    final cmp = sort.compareEntries(a.$2, b.$2);
    if (cmp != 0) return cmp;
    return a.$1.compareTo(b.$1);
  });
  return [for (final item in indexed) item.$2.id];
}

List<DownloadedItem> _mixedDownloaded() => [
      _downloaded(
        'd1',
        name: 'Beta',
        subTitle: 'Writer B',
        size: 20,
        time: DateTime(2024, 1, 3),
        tags: const ['Action'],
      ),
      _downloaded(
        'd2',
        name: 'alpha',
        subTitle: 'Writer A',
        size: null,
        time: DateTime(2024, 1, 2),
      ),
      _downloaded(
        'd3',
        name: 'Gamma',
        subTitle: '',
        size: 10,
        time: null,
        tags: const ['SciFi'],
      ),
      _downloaded(
        'd4',
        name: 'Beta',
        subTitle: 'Writer B',
        size: 20,
        time: DateTime(2024, 1, 3),
        tags: const ['Action'],
      ),
      _downloaded(
        'd5',
        name: 'Delta',
        subTitle: 'writer a',
        size: 5,
        time: DateTime(2024, 1, 1),
      ),
    ];

List<UnifiedLocalComicRef> _mixedLocal() => [
      _local(
        'l1',
        title: 'Alpha',
        subtitle: 'Writer A',
        modifiedAt: DateTime(2024, 1, 4),
        metadata: const LocalComicMetadata(tags: ['Action']),
      ),
      _local(
        'l2',
        title: 'Beta',
        subtitle: 'Writer B',
        metadata: LocalComicMetadata(
          matchedAt: DateTime(2024, 1, 2).millisecondsSinceEpoch,
        ),
      ),
      _local(
        'l3',
        title: 'Epsilon',
        subtitle: '',
      ),
      _local(
        'l4',
        title: 'Delta',
        subtitle: 'Writer A',
        modifiedAt: DateTime(2024, 1, 1),
      ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SLIM6 书库索引排序等价', () {
    test('默认时间倒序跳过二次重排，混合书库同键与缺失时间保持稳定顺序', () {
      final downloaded = _mixedDownloaded();
      final local = _mixedLocal();

      final actual = _indexOrder(
        downloaded: downloaded,
        local: local,
        sortSetting: '00',
      );
      final legacy = _legacyOrder(
        downloaded: downloaded,
        local: local,
        sortSetting: '00',
      );

      expect(actual, legacy);
      expect(actual, [
        'local:l1', // 1-4
        'downloaded:d1', // 1-3，原始下标在前
        'downloaded:d4', // 1-3，同键保持输入顺序
        'downloaded:d2', // 1-2，下载条目先于本地条目
        'local:l2', // 1-2，来自 metadata.matchedAt 缺失时间回退
        'downloaded:d5', // 1-1
        'local:l4', // 1-1
        'downloaded:d3', // 缺失时间按 epoch 排最后，保持原下标
        'local:l3',
      ]);
    });

    test('全部排序设置（含无效值）与旧索引排序逐项一致', () {
      final downloaded = _mixedDownloaded();
      final local = _mixedLocal();
      for (final setting in [
        '',
        '00',
        '01',
        '10',
        '11',
        '20',
        '21',
        '30',
        '31',
        '99',
        '02',
      ]) {
        expect(
          _indexOrder(
            downloaded: downloaded,
            local: local,
            sortSetting: setting,
          ),
          _legacyOrder(
            downloaded: downloaded,
            local: local,
            sortSetting: setting,
          ),
          reason: 'sortSetting=$setting',
        );
      }
    });

    test('相等排序键按 rawEntries 下标稳定，不同时间不退回原始输入顺序', () {
      final downloaded = [
        _downloaded(
          'a',
          name: 'Same',
          size: 1,
          time: DateTime(2024, 1, 3),
        ),
        _downloaded(
          'b',
          name: 'Same',
          size: 2,
          time: DateTime(2024, 1, 1),
        ),
      ];
      final local = [
        _local('c', title: 'Same', modifiedAt: DateTime(2024, 1, 2)),
        _local('d', title: 'Same'),
      ];
      const expected = [
        'downloaded:a',
        'local:c',
        'downloaded:b',
        'local:d',
      ];

      // 同键在升序 / 降序下都只能由 rawEntries（先时间倒序）下标决定。
      expect(
        _indexOrder(
          downloaded: downloaded,
          local: local,
          sortSetting: '10',
        ),
        expected,
      );
      expect(
        _indexOrder(
          downloaded: downloaded,
          local: local,
          sortSetting: '11',
        ),
        expected,
      );
      expect(
        _legacyOrder(
          downloaded: downloaded,
          local: local,
          sortSetting: '10',
        ),
        expected,
      );
    });

    test('不同标题 / 作者 / 大小按升降序排列，缺失副标题与大小按原值比较', () {
      final downloaded = [
        _downloaded(
          'small',
          name: 'Bravo',
          subTitle: '',
          size: null,
          time: DateTime(2024, 1, 5),
        ),
        _downloaded(
          'large',
          name: 'Alpha',
          subTitle: 'Author B',
          size: 50,
          time: DateTime(2024, 1, 4),
        ),
        _downloaded(
          'mid',
          name: 'Charlie',
          subTitle: 'Author A',
          size: 10,
          time: DateTime(2024, 1, 3),
        ),
      ];
      final local = [
        _local(
          'local-ms',
          title: 'Delta',
          subtitle: '',
          modifiedAt: DateTime(2024, 1, 2),
        ),
      ];

      List<String> order(String setting) => _indexOrder(
            downloaded: downloaded,
            local: local,
            sortSetting: setting,
          );

      expect(order('00'), [
        'downloaded:small',
        'downloaded:large',
        'downloaded:mid',
        'local:local-ms',
      ]);
      expect(order('01'), [
        'local:local-ms',
        'downloaded:mid',
        'downloaded:large',
        'downloaded:small',
      ]);
      expect(order('10'), [
        'local:local-ms',
        'downloaded:mid',
        'downloaded:small',
        'downloaded:large',
      ]);
      expect(order('11'), [
        'downloaded:large',
        'downloaded:small',
        'downloaded:mid',
        'local:local-ms',
      ]);
      // 空副标题视作空串；降序排最后，升序排最前，空键按 rawEntries 下标稳定。
      expect(order('20'), [
        'downloaded:large',
        'downloaded:mid',
        'downloaded:small',
        'local:local-ms',
      ]);
      expect(order('21'), [
        'downloaded:small',
        'local:local-ms',
        'downloaded:mid',
        'downloaded:large',
      ]);
      // 缺失 comicSize 与本地条目均按 0 比较。
      expect(order('30'), [
        'downloaded:large',
        'downloaded:mid',
        'downloaded:small',
        'local:local-ms',
      ]);
      expect(order('31'), [
        'downloaded:small',
        'local:local-ms',
        'downloaded:mid',
        'downloaded:large',
      ]);
    });

    test('排列后叠加来源 / 类型 / 关键词 / 标签 / 分页筛选仍保持相对顺序', () {
      final downloaded = _mixedDownloaded();
      final local = _mixedLocal();
      final index = DownloadLibraryIndex.build(
        downloaded: downloaded,
        local: local,
        sortSetting: '00',
      );

      List<String> ids(DownloadLibraryQueryResult result) =>
          [for (final entry in result.entries) entry.id];

      expect(
        ids(index.query(sourceFilter: UnifiedLibrarySource.downloaded)),
        ['downloaded:d1', 'downloaded:d4', 'downloaded:d2', 'downloaded:d5',
          'downloaded:d3'],
      );
      expect(
        ids(index.query(sourceFilter: UnifiedLibrarySource.local)),
        ['local:l1', 'local:l2', 'local:l4', 'local:l3'],
      );
      expect(
        ids(index.query(downloadTypeFilter: DownloadType.picacg)),
        ['downloaded:d1', 'downloaded:d4', 'downloaded:d2', 'downloaded:d5',
          'downloaded:d3'],
      );
      expect(
        ids(index.query(searchMode: true, keyword: 'writer b')),
        ['downloaded:d1', 'downloaded:d4', 'local:l2'],
      );
      expect(
        ids(index.query(tagSearchMode: true, tagKeyword: 'action')),
        ['local:l1', 'downloaded:d1', 'downloaded:d4'],
      );

      final page1 = index.query(
        pagination: true,
        pageSize: 3,
        currentPage: 1,
      );
      final page2 = index.query(
        pagination: true,
        pageSize: 3,
        currentPage: 2,
      );
      expect(ids(page1), ['local:l1', 'downloaded:d1', 'downloaded:d4']);
      expect(ids(page2), ['downloaded:d2', 'local:l2', 'downloaded:d5']);
      expect(page2.maxPage, 3);
      expect(page2.total, 9);
    });
  });
}
