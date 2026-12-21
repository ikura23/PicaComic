// 26121717 精简回归：下载页 Fluent / Material 共用搜索、标签、分类切换与排序持久化。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/pages/download_library_view.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slim_fixtures_download.dart';

List<DownloadedItem> _sampleDownloaded() {
  return [
    for (var i = 0; i < 12; i++)
      FakeDownloadedItem(
        id: 'd$i',
        name: switch (i) {
          0 => 'Alpha',
          1 => 'Beta',
          _ => 'Item ${i.toString().padLeft(2, '0')}',
        },
        subTitle: 'Author $i',
        tags: [i.isEven ? 'Action' : 'SciFi'],
        eps: const ['EP 1'],
        downloadedEps: const [1],
        includeIdNameJson: true,
        comicSize: (i + 1) * 10.0,
        time: DateTime(2024, 1, i + 2),
        type: DownloadType.picacg,
      ),
  ];
}

List<String> _titles(List<UnifiedLibraryEntry> entries) =>
    entries.map((entry) => entry.displayTitle).toList();

DownloadPageLogic _buildLogic({bool pagination = false}) {
  appdata.settings[25] = pagination ? '1' : '0';
  final logic = DownloadPageLogic();
  logic.initSearchController();
  logic.baseComics = _sampleDownloaded();
  logic.pageSize = 2;
  logic.applyFilters();
  return logic;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('pica-slim4-down-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    // 测试中不触发自动同步定时器，避免联网副作用。
    appdata.implicitData[15] = '0';
    appdata.settings[50] = 'cn';
  });

  setUp(() {
    appdata.settings[25] = '0';
    appdata.settings[26] = '00';
  });

  tearDownAll(() async {
    await appdata.flushPendingSettingsWrite();
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('SLIM4 排序设置持久化', () {
    test('合并后的排序写入保持 settings[26] 双位格式与升降序', () async {
      appdata.settings[26] = '00';

      saveDownloadSortSetting(order: 2);
      expect(appdata.settings[26], '20');
      expect(DownloadLibrarySort.parse(appdata.settings[26]).order, 2);
      expect(DownloadLibrarySort.parse(appdata.settings[26]).ascending, isFalse);

      saveDownloadSortSetting(ascending: true);
      expect(appdata.settings[26], '21');
      expect(DownloadLibrarySort.parse(appdata.settings[26]).order, 2);
      expect(DownloadLibrarySort.parse(appdata.settings[26]).ascending, isTrue);

      // 仅修改排序位时保留已有升序位，仅修改升降序时保留已有排序位。
      saveDownloadSortSetting(order: 3);
      expect(appdata.settings[26], '31');
      saveDownloadSortSetting(ascending: false);
      expect(appdata.settings[26], '30');
      saveDownloadSortSetting(order: 0, ascending: true);
      expect(appdata.settings[26], '01');
      expect(appdata.settings[50], 'cn');

      await appdata.flushPendingSettingsWrite();
    });

    test('DownloadLibrarySort.copyWith 不修改原对象且保留未指定字段', () {
      const origin = DownloadLibrarySort(order: 1, ascending: true);
      final byOrder = origin.copyWith(order: 3);
      final byAscending = origin.copyWith(ascending: false);

      expect(origin.settingValue, '11');
      expect(byOrder.settingValue, '31');
      expect(byAscending.settingValue, '10');
      expect(origin.order, 1);
      expect(origin.ascending, isTrue);
    });
  });

  group('SLIM4 搜索 / 标签 / 分类状态切换', () {
    test('普通搜索进入同步焦点标记与光标，退出清空关键词并保留当前页', () {
      final logic = _buildLogic(pagination: true);
      addTearDown(logic.dispose);
      expect(logic.maxPage, 6);
      logic.currentPage = 3;
      logic.applyFilters();
      expect(logic.currentPage, 3);
      logic.startSelectionAt(0);
      expect(logic.selecting, isTrue);

      logic.toggleNormalSearch();
      expect(logic.searchMode, isTrue);
      expect(logic.tagSearchMode, isFalse);
      expect(logic.categorySearchMode, isFalse);
      expect(logic.searchInit, isTrue);
      expect(logic.searchController!.text, '');
      expect(logic.searchController!.selection.baseOffset, 0);
      expect(logic.searchController!.selection.extentOffset, 0);
      expect(logic.selecting, isFalse);
      expect(logic.selectedNum, 0);
      expect(logic.currentPage, 3);
      expect(logic.libraryIndexBuilds, 1);

      logic.handleSearchSubmitted('Alpha');
      expect(logic.keyword, 'Alpha');
      expect(logic.keyword_, 'Alpha');
      expect(logic.currentPage, 1);
      expect(_titles(logic.comics), ['Alpha']);

      logic.currentPage = 1;
      logic.toggleNormalSearch();
      expect(logic.searchMode, isFalse);
      expect(logic.searchInit, isFalse);
      expect(logic.keyword, '');
      // 原行为保留已提交关键词记录，重新进入普通搜索时据此重置页码。
      expect(logic.keyword_, 'Alpha');
      expect(logic.searchController!.text, '');
      expect(_titles(logic.comics), hasLength(2));

      // 重新进入普通搜索时，原已提交关键词记录会触发页码回到第 1 页。
      logic.currentPage = 3;
      logic.applyFilters();
      expect(logic.currentPage, 3);
      logic.toggleNormalSearch();
      expect(logic.searchMode, isTrue);
      expect(logic.searchInit, isTrue);
      expect(logic.currentPage, 1);
      expect(logic.searchController!.text, '');
      expect(logic.searchController!.selection.baseOffset, 0);
    });

    test('标签与分类进入同步各自关键词和光标，退出保留关键词与当前页', () {
      final logic = _buildLogic(pagination: true);
      addTearDown(logic.dispose);
      logic.currentPage = 3;
      logic.applyFilters();

      // 标签进入：同步已有标签关键词，关键词变化时才重置分页。
      logic.tagKeyword = 'Action';
      logic.toggleTagSearch();
      expect(logic.tagSearchMode, isTrue);
      expect(logic.searchMode, isFalse);
      expect(logic.categorySearchMode, isFalse);
      expect(logic.searchInit, isTrue);
      expect(logic.searchController!.text, 'Action');
      expect(logic.searchController!.selection.baseOffset, 'Action'.length);
      expect(logic.currentPage, 1);
      expect(logic.comics, hasLength(2));

      logic.currentPage = 2;
      logic.applyFilters();
      expect(logic.currentPage, 2);
      logic.startSelectionAt(0);
      expect(logic.selecting, isTrue);
      logic.toggleTagSearch();
      expect(logic.tagSearchMode, isFalse);
      expect(logic.searchMode, isFalse);
      expect(logic.tagKeyword, 'Action');
      expect(logic.searchController!.text, '');
      expect(logic.selecting, isFalse);
      expect(logic.currentPage, 2);

      // 重新进入标签搜索沿用原关键词；关键词未变化时保留当前页。
      logic.toggleTagSearch();
      expect(logic.tagSearchMode, isTrue);
      expect(logic.searchController!.text, 'Action');
      expect(logic.searchController!.selection.baseOffset, 'Action'.length);
      expect(logic.currentPage, 2);
      logic.toggleTagSearch();
      expect(logic.tagSearchMode, isFalse);

      // 分类进入 / 退出。
      logic.categoryKeyword = '分类甲';
      logic.toggleCategorySearch();
      expect(logic.categorySearchMode, isTrue);
      expect(logic.searchMode, isFalse);
      expect(logic.tagSearchMode, isFalse);
      expect(logic.searchInit, isTrue);
      expect(logic.searchController!.text, '分类甲');
      expect(logic.searchController!.selection.baseOffset, '分类甲'.length);
      expect(logic.comics, isEmpty);
      logic.startSelectionAt(0);
      logic.toggleCategorySearch();
      expect(logic.categorySearchMode, isFalse);
      expect(logic.categoryKeyword, '分类甲');
      expect(logic.searchController!.text, '');
      expect(logic.selecting, isFalse);
    });

    test('标签 / 分类与普通搜索互相切换时保持互斥、关键词同步与索引复用', () {
      final logic = _buildLogic();
      addTearDown(logic.dispose);

      logic.tagKeyword = 'SciFi';
      logic.toggleTagSearch();
      expect(_titles(logic.comics), hasLength(6));
      expect(logic.libraryIndexBuilds, 1);

      // 从标签切到普通搜索。
      logic.keyword = '';
      logic.keyword_ = '';
      logic.toggleNormalSearch();
      expect(logic.searchMode, isTrue);
      expect(logic.tagSearchMode, isFalse);
      expect(logic.categorySearchMode, isFalse);
      expect(logic.searchInit, isTrue);
      expect(logic.searchController!.text, '');
      expect(_titles(logic.comics), hasLength(12));

      // 从普通搜索切到分类，再从分类切回普通搜索。
      logic.categoryKeyword = 'Action';
      logic.toggleCategorySearch();
      expect(logic.categorySearchMode, isTrue);
      expect(logic.searchMode, isFalse);
      expect(logic.tagSearchMode, isFalse);
      expect(logic.searchController!.text, 'Action');
      expect(logic.libraryIndexBuilds, 1);

      logic.toggleNormalSearch();
      expect(logic.searchMode, isTrue);
      expect(logic.categorySearchMode, isFalse);
      expect(logic.tagSearchMode, isFalse);
      expect(logic.searchController!.text, '');
      expect(logic.searchInit, isTrue);
      expect(logic.libraryIndexBuilds, 1);
      expect(logic.comics, hasLength(12));
    });

    test('搜索提交即时生效且普通 / 标签 / 分类分支与防抖输入一致', () {
      final logic = _buildLogic();
      addTearDown(logic.dispose);

      logic.toggleNormalSearch();
      logic.handleSearchSubmitted('Beta');
      expect(logic.keyword, 'Beta');
      expect(_titles(logic.comics), ['Beta']);

      logic.toggleTagSearch();
      logic.handleSearchSubmitted('Action');
      expect(logic.tagKeyword, 'Action');
      expect(logic.comics, hasLength(6));
      expect(_titles(logic.comics), contains('Alpha'));

      logic.toggleCategorySearch();
      logic.handleSearchSubmitted('不存在分类');
      expect(logic.categoryKeyword, '不存在分类');
      expect(logic.comics, isEmpty);
    });
  });

  group('SLIM4 分模式防抖与刷新时机', () {
    testWidgets('普通 / 标签 / 分类使用独立防抖，真实切换后跨模式关键词均留存',
        (tester) async {
      final logic = _buildLogic();
      addTearDown(logic.dispose);

      // 普通搜索输入 A 尚未生效，立即切到标签搜索输入 B。
      logic.toggleNormalSearch();
      logic.handleSearchChanged('Alpha');
      expect(logic.keyword, '');
      logic.toggleTagSearch();
      expect(logic.searchMode, isFalse);
      expect(logic.tagSearchMode, isTrue);
      logic.handleSearchChanged('SciFi');
      expect(logic.tagKeyword, '');

      await tester.pump(const Duration(milliseconds: 299));
      expect(logic.keyword, '');
      expect(logic.tagKeyword, '');
      await tester.pump(const Duration(milliseconds: 1));
      // 两个独立计时器都生效，跨模式关键词不会互相覆盖或丢失。
      expect(logic.keyword, 'Alpha');
      expect(logic.tagKeyword, 'SciFi');
      expect(logic.searchMode, isFalse);
      expect(logic.tagSearchMode, isTrue);
      expect(_titles(logic.comics), hasLength(6));
      expect(logic.libraryIndexBuilds, 1);

      // 同模式连续输入只保留最后一次，且切到分类后已有模式关键词仍留存。
      logic.debounceUpdateTagKeyword('Action');
      logic.debounceUpdateTagKeyword('SciFi');
      logic.toggleCategorySearch();
      logic.handleSearchChanged('Action');
      await tester.pump(const Duration(milliseconds: 300));
      expect(logic.keyword, 'Alpha');
      expect(logic.tagKeyword, 'SciFi');
      expect(logic.categoryKeyword, 'Action');
      expect(logic.categorySearchMode, isTrue);
    });

    testWidgets('退出当前模式会取消所有模式待触发的防抖', (tester) async {
      final logic = _buildLogic();
      addTearDown(logic.dispose);

      logic.toggleNormalSearch();
      logic.handleSearchChanged('Alpha');
      logic.toggleTagSearch();
      logic.handleSearchChanged('SciFi');
      logic.toggleCategorySearch();
      logic.handleSearchChanged('分类甲');

      logic.toggleCategorySearch();
      expect(logic.categorySearchMode, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      expect(logic.keyword, '');
      expect(logic.tagKeyword, '');
      expect(logic.categoryKeyword, '');
    });

    testWidgets('IME 组词期间不触发搜索防抖，组词结束后正常触发', (tester) async {
      final logic = _buildLogic();
      addTearDown(logic.dispose);
      logic.searchMode = true;
      logic.searchController!.value = const TextEditingValue(
        text: 'abc',
        composing: TextRange(start: 0, end: 2),
      );
      logic.handleSearchChanged('abc');
      await tester.pump(const Duration(milliseconds: 300));
      expect(logic.keyword, '');

      logic.searchController!.value = const TextEditingValue(
        text: 'Alpha',
        selection: TextSelection.collapsed(offset: 5),
      );
      logic.handleSearchChanged('Alpha');
      await tester.pump(const Duration(milliseconds: 300));
      expect(logic.keyword, 'Alpha');
      expect(_titles(logic.comics), ['Alpha']);
    });

    testWidgets('refresh 与 dispose 取消防抖计时器，退出后不再触发搜索',
        (tester) async {
      final logic = _buildLogic();
      addTearDown(logic.dispose);
      logic.searchMode = true;
      logic.debounceUpdateKeyword('Alpha');
      logic.refresh();
      await tester.pump(const Duration(milliseconds: 300));
      expect(logic.keyword, '');
      expect(logic.searchMode, isFalse);

      final disposed = _buildLogic();
      disposed.toggleNormalSearch();
      disposed.handleSearchChanged('Beta');
      disposed.toggleTagSearch();
      disposed.handleSearchChanged('SciFi');
      disposed.dispose();
      await tester.pump(const Duration(milliseconds: 300));
      expect(disposed.keyword, '');
      expect(disposed.tagKeyword, '');
    });
  });
}
