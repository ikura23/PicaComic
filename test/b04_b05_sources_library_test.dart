import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_archive_service.dart';
import 'package:pica_comic/foundation/search_sources.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/foundation/unified_library.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/utils/file_type.dart';
import 'package:pica_comic/utils/io_tools.dart';

/// 测试用的极简已下载条目，避免依赖具体网络源的下载模型。
class _FakeDownloadedItem extends DownloadedItem {
  _FakeDownloadedItem({
    required this.id,
    required this.name,
    this.subTitle = '',
    this.tags = const [],
    DateTime? timeValue,
    String? directoryValue,
  }) {
    time = timeValue;
    directory = directoryValue;
  }

  @override
  final String id;

  @override
  final String name;

  @override
  final String subTitle;

  @override
  final List<String> tags;

  @override
  double? comicSize;

  @override
  DownloadType get type => DownloadType.other;

  @override
  List<String> get eps => const [];

  @override
  List<int> get downloadedEps => const [];

  @override
  Map<String, dynamic> toJson() => const <String, dynamic>{};
}

/// 把普通字节列表包装为 Uint8List，便于构造图片魔数样本。
Uint8List _u8(List<int> values) => Uint8List.fromList(values);

/// 构造 WebP 样本：RIFF + 小端 chunkSize + WEBP + 额外填充字节。
Uint8List _buildWebp(int chunkSize, {int extraBytes = 0}) {
  return _u8([
    0x52, 0x49, 0x46, 0x46, // RIFF
    chunkSize & 0xFF,
    (chunkSize >> 8) & 0xFF,
    (chunkSize >> 16) & 0xFF,
    (chunkSize >> 24) & 0xFF,
    0x57, 0x45, 0x42, 0x50, // WEBP
    ...List<int>.filled(extraBytes, 0),
  ]);
}

/// 构造 GIF 样本：GIF87a / GIF89a 头部 + 若干字节 + 可选 trailer(0x3B)。
Uint8List _buildGif(String header, {required bool withTrailer}) {
  return _u8([
    ...header.codeUnits,
    0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
    if (withTrailer) 0x3B else 0x00,
  ]);
}

/// 在指定缓存目录写入固定大小文件并设置 mtime，模拟 LRU 时间戳。
File _writeCacheFile(Directory dir, String name, int size, DateTime mtime) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(List<int>.filled(size, 1), flush: true);
  file.setLastModifiedSync(mtime);
  return file;
}

void main() {
  late Directory dataDir;

  setUpAll(() {
    // 将应用数据目录重定向到临时目录，避免备份文件 / 状态文件污染真实目录。
    dataDir = Directory.systemTemp.createTempSync('b04_b05_appdata_');
    try {
      App.dataPath = dataDir.path;
    } catch (_) {
      // 若已被其他初始化流程赋值则忽略，测试仍走系统临时目录兜底。
    }
    try {
      App.cachePath = dataDir.path;
    } catch (_) {
      // 同上，忽略重复初始化。
    }
  });

  tearDownAll(() {
    try {
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结果。
    }
  });

  group('B04 源诊断与回退', () {
    test('SourceHealthStatus 分项状态结构完整且默认字段向后兼容', () {
      // 仅传必填字段时，其余字段保持安全默认值（兼容旧调用方）。
      const defaultStatus = SourceHealthStatus(
        sourceKey: 'jm',
        sourceName: '禁漫',
        state: SourceHealthState.unknown,
      );
      expect(defaultStatus.latencyMs, isNull);
      expect(defaultStatus.message, '');
      expect(defaultStatus.checkedAt, isNull);
      expect(defaultStatus.checks, isEmpty);

      // 枚举维度与状态取值保持固定顺序，供管理页红绿灯展示。
      expect(SourceCheckDimension.values, [
        SourceCheckDimension.connectivity,
        SourceCheckDimension.listOrSearch,
        SourceCheckDimension.detail,
        SourceCheckDimension.image,
      ]);
      expect(SourceCheckItemState.values, [
        SourceCheckItemState.pass,
        SourceCheckItemState.warnChallenge,
        SourceCheckItemState.fail,
        SourceCheckItemState.untested,
      ]);

      final checkedAt = DateTime(2025, 1, 2, 3, 4, 5);
      final detailed = SourceHealthStatus(
        sourceKey: 'ehentai',
        sourceName: 'E-Hentai',
        state: SourceHealthState.autoFixed,
        latencyMs: 321,
        message: '已自动切换分流',
        checkedAt: checkedAt,
        checks: const {
          SourceCheckDimension.connectivity: SourceCheckItemState.pass,
          SourceCheckDimension.listOrSearch: SourceCheckItemState.warnChallenge,
          SourceCheckDimension.detail: SourceCheckItemState.fail,
          SourceCheckDimension.image: SourceCheckItemState.untested,
        },
      );
      expect(detailed.sourceKey, 'ehentai');
      expect(detailed.sourceName, 'E-Hentai');
      expect(detailed.state, SourceHealthState.autoFixed);
      expect(detailed.latencyMs, 321);
      expect(detailed.message, '已自动切换分流');
      expect(detailed.checkedAt, checkedAt);
      expect(detailed.checks.length, 4);
      expect(
        detailed.checks[SourceCheckDimension.listOrSearch],
        SourceCheckItemState.warnChallenge,
      );
      expect(
        detailed.checks[SourceCheckDimension.detail],
        SourceCheckItemState.fail,
      );

      // 汇总报告默认无自动修复，构建摘要 Toast 安全。
      const emptyReport = SourceHealthReport(
        updatedScripts: [],
        switchedShunts: [],
        statuses: {},
      );
      expect(emptyReport.hasAutoFix, isFalse);
      expect(emptyReport.skippedByCooldown, isFalse);
      expect(emptyReport.buildSummaryToast(), '');

      const fixedReport = SourceHealthReport(
        updatedScripts: ['jm'],
        switchedShunts: ['禁漫已切换线路'],
        statuses: {},
      );
      expect(fixedReport.hasAutoFix, isTrue);
      expect(fixedReport.buildSummaryToast(), contains('已自动更新 1 个漫画源脚本'));
      expect(fixedReport.buildSummaryToast(), contains('禁漫已切换线路'));
    });

    test('replaceSourceScript 原子更新、独立目录备份并可一键回滚旧版', () async {
      final root = Directory.systemTemp.createTempSync('b04_script_update_');
      try {
        final scriptDir =
            Directory('${root.path}${Platform.pathSeparator}scripts')
              ..createSync(recursive: true);
        final target = File(
          '${scriptDir.path}${Platform.pathSeparator}source.js',
        );
        target.writeAsStringSync('old-script');

        // 尚未替换过时不存在可回滚备份。
        expect(hasSourceScriptBackup(target.path), isFalse);

        // 合法更新：校验阶段目标文件仍保持旧内容，校验通过后原子替换。
        var validatedText = '';
        await replaceSourceScript(target, 'new-script', (text) async {
          validatedText = text;
          expect(target.readAsStringSync(), 'old-script');
        });
        expect(validatedText, 'new-script');
        expect(target.readAsStringSync(), 'new-script');
        expect(hasSourceScriptBackup(target.path), isTrue);

        // 备份位于独立目录，脚本目录本身不被备份文件污染，且无暂存残留。
        final backupDir = Directory(
          '${dataDir.path}${Platform.pathSeparator}source_script_backups',
        );
        expect(backupDir.existsSync(), isTrue);
        expect(
          backupDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.bak'))
              .isNotEmpty,
          isTrue,
        );
        final scriptEntries = scriptDir.listSync();
        expect(scriptEntries.length, 1);
        expect(scriptEntries.single.path, target.path);

        // 校验失败时保留当前内容，不写入备份也不破坏现有文件。
        await expectLater(
          replaceSourceScript(target, 'broken-script', (_) async {
            throw const FormatException('校验失败');
          }),
          throwsFormatException,
        );
        expect(target.readAsStringSync(), 'new-script');
        expect(scriptEntries.length, 1);
        expect(scriptDir.listSync().length, 1);

        // 一键回滚恢复旧版脚本内容。
        expect(await rollbackSourceScript(target.path), isTrue);
        expect(target.readAsStringSync(), 'old-script');
        expect(hasSourceScriptBackup(target.path), isTrue);

        // 无备份的目标文件回滚返回 false，不抛异常。
        final noBackupPath =
            '${root.path}${Platform.pathSeparator}no_backup.js';
        expect(hasSourceScriptBackup(noBackupPath), isFalse);
        expect(await rollbackSourceScript(noBackupPath), isFalse);
      } finally {
        if (root.existsSync()) root.deleteSync(recursive: true);
      }
    });

    test('loadSearchSource 保留超时/CF 拦截等具体友好原因而非固定文案', () async {
      // 超时：提示中应包含来源前缀与连接超时原因。
      final pending = Completer<Res<List<int>>>();
      final timedOut = await loadSearchSource<int>(
        () => pending.future,
        timeout: const Duration(milliseconds: 10),
      );
      expect(timedOut.error, isTrue);
      expect(timedOut.errorMessage, contains('搜索：'));
      expect(timedOut.errorMessage, contains('连接超时'));

      // Cloudflare / 503 安全验证。
      final cfBlocked = await loadSearchSource<int>(
        () async => throw Exception('Invalid Status Code: 503'),
      );
      expect(cfBlocked.error, isTrue);
      expect(cfBlocked.errorMessage, contains('搜索：'));
      expect(cfBlocked.errorMessage, contains('安全验证（503）'));

      // 仅包含 cloudflare 关键字的异常同样给出安全验证原因。
      final cloudflareError = await loadSearchSource<int>(
        () async => throw Exception('cloudflare challenge page'),
      );
      expect(cloudflareError.errorMessage, contains('安全验证（503）'));

      // 403 拦截：与 503 文案不同，说明不再是一刀切固定文案。
      final forbidden = await loadSearchSource<int>(
        () async => throw Exception('HTTP 403 Forbidden'),
      );
      expect(forbidden.error, isTrue);
      expect(forbidden.errorMessage, contains('访问被拦截（403）'));
      expect(forbidden.errorMessage, isNot(equals(cfBlocked.errorMessage)));

      // 正常加载：数据原样透传。
      final ok = await loadSearchSource<int>(
        () async => const Res<List<int>>([1, 2, 3], subData: 'ok'),
      );
      expect(ok.error, isFalse);
      expect(ok.data, [1, 2, 3]);
      expect(ok.subData, 'ok');
    });

    group('JM 图床轮换与缓存失效', () {
      final mgr = SourceHealthManager.instance;

      tearDown(() {
        mgr.preferredJmImageHost = null;
        mgr.preferredJmApiDomain = null;
        mgr.healthyJmApiDomains = const [];
      });

      test('rotateJmImageHostOnFailure 跳过故障图床并更新优选图床', () {
        mgr.preferredJmImageHost = null;
        expect(SourceHealthManager.jmImageHosts, [
          'cdn-msp.jmapinodeudzn.net',
          'cdn-msp2.jmapinodeudzn.net',
          'cdn-msp3.jmapinodeudzn.net',
        ]);

        // 首个图床故障时切到候选池下一条。
        final next = mgr.rotateJmImageHostOnFailure(
          'cdn-msp.jmapinodeudzn.net',
        );
        expect(next, 'cdn-msp2.jmapinodeudzn.net');
        expect(mgr.preferredJmImageHost, 'cdn-msp2.jmapinodeudzn.net');

        // 带空格与大写的故障域名也能匹配并跳过。
        final next2 = mgr.rotateJmImageHostOnFailure(
          ' CDN-MSP2.jmapinodeudzn.net ',
        );
        expect(next2, 'cdn-msp.jmapinodeudzn.net');
        expect(mgr.preferredJmImageHost, 'cdn-msp.jmapinodeudzn.net');

        // 未知故障域名回退到候选池首个图床。
        final next3 = mgr.rotateJmImageHostOnFailure('unknown.example.com');
        expect(next3, 'cdn-msp.jmapinodeudzn.net');
        expect(mgr.preferredJmImageHost, 'cdn-msp.jmapinodeudzn.net');

        // 优选图床生效后，图床 URL 会被透明改写。
        mgr.preferredJmImageHost = 'cdn-msp3.jmapinodeudzn.net';
        expect(
          mgr.rewriteJmUrlIfNeeded(
            'https://cdn-msp.jmapinodeudzn.net/media/photos/1/00001.webp',
          ),
          'https://cdn-msp3.jmapinodeudzn.net/media/photos/1/00001.webp',
        );
      });

      test('invalidateJmCache 清空测速时间戳并保留优选状态持久化', () {
        mgr.preferredJmImageHost = null;
        final rotated = mgr.rotateJmImageHostOnFailure(
          'cdn-msp.jmapinodeudzn.net',
        );
        expect(rotated, 'cdn-msp2.jmapinodeudzn.net');

        final stateFile = File(
          '${dataDir.path}${Platform.pathSeparator}source_health_state.json',
        );
        expect(stateFile.existsSync(), isTrue);
        var payload =
            jsonDecode(stateFile.readAsStringSync()) as Map<String, dynamic>;
        expect(payload['preferredJmImageHost'], 'cdn-msp2.jmapinodeudzn.net');

        // 缓存失效后测速时间戳被清空，优选图床状态仍被保留。
        mgr.invalidateJmCache();
        payload =
            jsonDecode(stateFile.readAsStringSync()) as Map<String, dynamic>;
        expect(payload['checkedAtMs'], isNull);
        expect(payload['preferredJmImageHost'], 'cdn-msp2.jmapinodeudzn.net');
        expect(mgr.preferredJmImageHost, 'cdn-msp2.jmapinodeudzn.net');
      });
    });
  });

  group('B05 统一书库、LRU、防误删与下载防截断', () {
    group('统一书库混排与筛选', () {
      late List<DownloadedItem> downloaded;
      late List<UnifiedLocalComicRef> local;

      setUp(() {
        downloaded = [
          _FakeDownloadedItem(
            id: '101',
            name: '3456789-下载漫画A',
            subTitle: '作者甲',
            tags: const [' 标签1 ', '', 'TagX'],
            timeValue: DateTime(2024, 1, 1),
            directoryValue: 'dir101',
          ),
          _FakeDownloadedItem(
            id: '102',
            name: '[12345] 下载漫画B',
            subTitle: '作者乙',
            tags: const ['标签2'],
            timeValue: DateTime(2024, 3, 1),
            directoryValue: 'dir102',
          ),
        ];
        local = [
          UnifiedLocalComicRef(
            id: 'local1',
            path: '/tmp/a.cbz',
            title: '2345678-本地漫画C',
            coverPath: 'c.jpg',
            modifiedAt: DateTime(2024, 2, 1),
            subtitle: '副标题C',
            tags: const ['本地标签'],
            metadata: const LocalComicMetadata(
              title: '本地漫画C',
              author: '作者丙',
              tags: ['元数据标签', ' 本地标签 '],
            ),
          ),
          UnifiedLocalComicRef(
            id: 'local2',
            path: '/tmp/b.cbz',
            title: '1984 George Orwell',
            modifiedAt: DateTime(2024, 3, 1),
          ),
        ];
      });

      test('已下载与本地漫画混排、标题清洗、元数据补全且稳定倒序', () {
        final entries = buildUnifiedLibraryEntries(
          downloaded: downloaded,
          local: local,
        );

        // 按 updatedAt 倒序；时间相同的 d2 与 l2 保持输入顺序（d2 在前）。
        expect(entries.map((e) => e.id).toList(), [
          'downloaded:102',
          'local:local2',
          'local:local1',
          'downloaded:101',
        ]);

        final d1 = entries[3];
        expect(d1.sourceKind, UnifiedLibrarySource.downloaded);
        expect(d1.displayTitle, '下载漫画A');
        expect(d1.subtitle, '作者甲');
        expect(d1.tags, ['标签1', 'TagX']);
        expect(d1.downloadedItem, isNotNull);
        expect(d1.localComic, isNull);
        expect(d1.coverPath, contains('dir101'));
        expect(d1.coverPath, endsWith('cover.jpg'));

        final d2 = entries[0];
        expect(d2.displayTitle, '下载漫画B');
        expect(d2.sourceKind, UnifiedLibrarySource.downloaded);

        final l1 = entries[2];
        expect(l1.sourceKind, UnifiedLibrarySource.local);
        // 元数据标题覆盖原始标题，作者覆盖副标题，标签去重且去除空白。
        expect(l1.displayTitle, '本地漫画C');
        expect(l1.subtitle, '作者丙');
        expect(l1.tags, ['元数据标签', '本地标签']);
        expect(l1.coverPath, 'c.jpg');
        expect(l1.localComic, isNotNull);
        expect(l1.downloadedItem, isNull);

        // 4 位年份标题不会被误清洗。
        final l2 = entries[1];
        expect(l2.displayTitle, '1984 George Orwell');
        expect(l2.subtitle, '');
        expect(l2.tags, isEmpty);
      });

      test('all / downloaded / local 三种来源筛选互斥且保留排序', () {
        final all = buildUnifiedLibraryEntries(
          downloaded: downloaded,
          local: local,
          filter: UnifiedLibrarySource.all,
        );
        expect(all.length, 4);

        final onlyDownloaded = buildUnifiedLibraryEntries(
          downloaded: downloaded,
          local: local,
          filter: UnifiedLibrarySource.downloaded,
        );
        expect(onlyDownloaded.map((e) => e.id).toList(), [
          'downloaded:102',
          'downloaded:101',
        ]);
        expect(
          onlyDownloaded.every(
            (e) => e.sourceKind == UnifiedLibrarySource.downloaded,
          ),
          isTrue,
        );

        final onlyLocal = buildUnifiedLibraryEntries(
          downloaded: downloaded,
          local: local,
          filter: UnifiedLibrarySource.local,
        );
        expect(onlyLocal.map((e) => e.id).toList(), [
          'local:local2',
          'local:local1',
        ]);
        expect(
          onlyLocal.every((e) => e.sourceKind == UnifiedLibrarySource.local),
          isTrue,
        );
      });

      test('关键词过滤大小写不敏感且覆盖标题 / 副标题 / 标签', () {
        List<String> idsFor(String keyword) => buildUnifiedLibraryEntries(
              downloaded: downloaded,
              local: local,
              keyword: keyword,
            ).map((e) => e.id).toList();

        // 空白关键词等价于不过滤。
        expect(idsFor('   ').length, 4);
        // 标题匹配（清洗后的展示标题）。
        expect(idsFor('下载漫画'), ['downloaded:102', 'downloaded:101']);
        expect(idsFor('1984'), ['local:local2']);
        // 副标题（本地漫画作者）匹配。
        expect(idsFor('作者丙'), ['local:local1']);
        // 标签大小写不敏感匹配。
        expect(idsFor('tagx'), ['downloaded:101']);
        expect(idsFor('元数据标签'), ['local:local1']);
        // 无匹配返回空列表。
        expect(idsFor('不存在的关键词'), isEmpty);
      });

      test('前导数字清洗规则覆盖多种编号格式且不误伤年份与纯数字', () {
        expect(stripLeadingNumericId('3456789-漫画标题'), '漫画标题');
        expect(stripLeadingNumericId('[12345] 漫画标题'), '漫画标题');
        expect(stripLeadingNumericId('（12345）漫画标题'), '漫画标题');
        expect(stripLeadingNumericId('#123456 漫画标题'), '漫画标题');
        expect(stripLeadingNumericId('1234567 漫画标题'), '漫画标题');
        expect(stripLeadingNumericId('1234567-abcdef0123-标题'), '标题');
        expect(stripLeadingNumericId('1984 George Orwell'), '1984 George Orwell');
        expect(stripLeadingNumericId('123456'), '123456');
        expect(stripLeadingNumericId('   '), '');
      });

      test('缺失时间回退 epoch，元数据 matchedAt 可作为更新时间兜底', () {
        final itemWithoutTime = _FakeDownloadedItem(
          id: '201',
          name: '123456',
        );
        final matchedAt = DateTime(2024, 5, 1).millisecondsSinceEpoch;
        final localWithMatchedAt = UnifiedLocalComicRef(
          id: 'local3',
          path: '/tmp/c.cbz',
          title: '3456789-原始标题',
          subtitle: '副标题',
          metadata: LocalComicMetadata(
            title: '元数据标题',
            author: '',
            tags: const ['A'],
            matchedAt: matchedAt,
          ),
        );
        const localWithoutTime = UnifiedLocalComicRef(
          id: 'local4',
          path: '/tmp/d.cbz',
          title: '3456789-原始标题',
        );

        final entries = buildUnifiedLibraryEntries(
          downloaded: [itemWithoutTime],
          local: [localWithMatchedAt, localWithoutTime],
        );

        // matchedAt 更新的条目排最前，其次为 epoch 时间的条目（保持输入顺序）。
        expect(entries.map((e) => e.id).toList(), [
          'local:local3',
          'downloaded:201',
          'local:local4',
        ]);

        final matchedEntry = entries[0];
        expect(matchedEntry.displayTitle, '元数据标题');
        // 元数据作者为空时回退到 ref 副标题。
        expect(matchedEntry.subtitle, '副标题');
        expect(matchedEntry.tags, ['A']);
        expect(
          matchedEntry.updatedAt.millisecondsSinceEpoch,
          matchedAt,
        );

        final downloadedEntry = entries[1];
        // 纯数字标题原样保留，不裁空。
        expect(downloadedEntry.displayTitle, '123456');
        expect(downloadedEntry.updatedAt.millisecondsSinceEpoch, 0);

        final plainLocal = entries[2];
        expect(plainLocal.displayTitle, '原始标题');
        expect(plainLocal.updatedAt.millisecondsSinceEpoch, 0);
      });
    });

    group('ArchiveCacheManager LRU 与临时文件清理', () {
      late Directory cacheRoot;
      late Directory pagesDir;
      late Directory coversDir;

      setUp(() {
        cacheRoot = Directory.systemTemp.createTempSync('b05_archive_cache_');
        pagesDir =
            Directory('${cacheRoot.path}${Platform.pathSeparator}pages')
              ..createSync(recursive: true);
        coversDir =
            Directory('${cacheRoot.path}${Platform.pathSeparator}covers')
              ..createSync(recursive: true);
      });

      tearDown(() {
        if (cacheRoot.existsSync()) cacheRoot.deleteSync(recursive: true);
      });

      test('清理 *.part 残留、过期封面并按容量淘汰最旧 mtime 页面文件', () async {
        final now = DateTime.now();
        final oldest = _writeCacheFile(
          pagesDir,
          '1.jpg',
          100,
          now.subtract(const Duration(hours: 3)),
        );
        final middle = _writeCacheFile(
          pagesDir,
          '2.jpg',
          100,
          now.subtract(const Duration(hours: 2)),
        );
        final newest = _writeCacheFile(
          pagesDir,
          '3.jpg',
          100,
          now.subtract(const Duration(hours: 1)),
        );
        final pagesPart = _writeCacheFile(
          pagesDir,
          '4.jpg.part',
          10,
          now,
        );
        final coversPart = _writeCacheFile(
          coversDir,
          'cover.jpg.part',
          10,
          now,
        );
        final expiredCover = _writeCacheFile(
          coversDir,
          'expired.jpg',
          50,
          now.subtract(const Duration(days: 40)),
        );
        final freshCover = _writeCacheFile(
          coversDir,
          'fresh.jpg',
          50,
          now.subtract(const Duration(days: 1)),
        );

        final manager = ArchiveCacheManager(
          pagesDir: pagesDir.path,
          coversDir: coversDir.path,
          maxPagesBytes: 250,
          maxPagesFiles: 100,
          maxCoversBytes: 1024,
          coversMaxAge: const Duration(days: 30),
        );
        await manager.cleanup();

        // *.part 临时文件全部清除。
        expect(pagesPart.existsSync(), isFalse);
        expect(coversPart.existsSync(), isFalse);
        // 过期封面被删除，未过期封面保留。
        expect(expiredCover.existsSync(), isFalse);
        expect(freshCover.existsSync(), isTrue);
        // 页面总字节 300 > 250，仅淘汰 mtime 最旧的 1.jpg。
        expect(oldest.existsSync(), isFalse);
        expect(middle.existsSync(), isTrue);
        expect(newest.existsSync(), isTrue);
      });

      test('touch 刷新 mtime 后改变 LRU 淘汰顺序，并支持文件数量上限', () async {
        final now = DateTime.now();
        final a = _writeCacheFile(
          coversDir,
          'a.jpg',
          50,
          now.subtract(const Duration(hours: 3)),
        );
        final b = _writeCacheFile(
          coversDir,
          'b.jpg',
          50,
          now.subtract(const Duration(hours: 2)),
        );
        final c = _writeCacheFile(
          coversDir,
          'c.jpg',
          50,
          now.subtract(const Duration(hours: 1)),
        );

        final manager = ArchiveCacheManager(
          pagesDir: pagesDir.path,
          coversDir: coversDir.path,
          maxPagesBytes: 1024 * 1024,
          maxPagesFiles: 2,
          maxCoversBytes: 120,
          coversMaxAge: const Duration(days: 30),
        );
        // 命中 a 后刷新其 mtime，使 b 成为最旧文件。
        manager.touch(a.path);
        await manager.cleanup();

        expect(b.existsSync(), isFalse);
        expect(a.existsSync(), isTrue);
        expect(c.existsSync(), isTrue);

        // 页面文件数量上限：3 个文件超过 maxPagesFiles=2，淘汰最旧文件。
        final p1 = _writeCacheFile(
          pagesDir,
          'p1.jpg',
          10,
          now.subtract(const Duration(hours: 3)),
        );
        final p2 = _writeCacheFile(
          pagesDir,
          'p2.jpg',
          10,
          now.subtract(const Duration(hours: 2)),
        );
        final p3 = _writeCacheFile(
          pagesDir,
          'p3.jpg',
          10,
          now.subtract(const Duration(hours: 1)),
        );
        await manager.cleanup();
        expect(p1.existsSync(), isFalse);
        expect(p2.existsSync(), isTrue);
        expect(p3.existsSync(), isTrue);
      });

      test('cleanupThrottled 在节流间隔内跳过重复清理', () async {
        final now = DateTime.now();
        final manager = ArchiveCacheManager(
          pagesDir: pagesDir.path,
          coversDir: coversDir.path,
          throttleInterval: const Duration(minutes: 10),
        );
        await manager.cleanupThrottled();

        // 节流窗口内新增的 .part 文件不会被第二次清理删除。
        final part = _writeCacheFile(pagesDir, 'late.part', 10, now);
        await manager.cleanupThrottled();
        expect(part.existsSync(), isTrue);

        // 新建管理器（无上次清理记录）再次触发即可正常清理。
        final freshManager = ArchiveCacheManager(
          pagesDir: pagesDir.path,
          coversDir: coversDir.path,
          throttleInterval: const Duration(minutes: 10),
        );
        await freshManager.cleanupThrottled();
        expect(part.existsSync(), isFalse);
      });
    });

    group('防误删与托管路径安全校验', () {
      late Directory sandboxRoot;

      setUp(() {
        sandboxRoot = Directory.systemTemp.createTempSync('b05_managed_root_');
      });

      tearDown(() {
        if (sandboxRoot.existsSync()) sandboxRoot.deleteSync(recursive: true);
      });

      test('isManagedLocalCopyPath 仅托管子路径返回 true，其余一律 false', () {
        final sep = Platform.pathSeparator;
        final managedRoot =
            Directory('${sandboxRoot.path}${sep}managed')..createSync();
        final subDir =
            Directory('${managedRoot.path}${sep}sub')..createSync();
        final managedFile = File('${subDir.path}${sep}comic.cbz')
          ..writeAsStringSync('managed');

        final externalDir =
            Directory('${sandboxRoot.path}${sep}external')..createSync();
        final externalFile = File('${externalDir.path}${sep}comic.cbz')
          ..writeAsStringSync('external');

        // 托管子路径返回 true。
        expect(isManagedLocalCopyPath(managedFile.path, managedRoot.path), isTrue);
        expect(isManagedLocalCopyPath(subDir.path, managedRoot.path), isTrue);

        // 外部路径返回 false。
        expect(
          isManagedLocalCopyPath(externalFile.path, managedRoot.path),
          isFalse,
        );
        // 托管根目录本身（含尾部分隔符）返回 false。
        expect(isManagedLocalCopyPath(managedRoot.path, managedRoot.path), isFalse);
        expect(
          isManagedLocalCopyPath('${managedRoot.path}$sep', managedRoot.path),
          isFalse,
        );
        // 同前缀兄弟目录（managed2）不算托管路径。
        final siblingDir =
            Directory('${sandboxRoot.path}${sep}managed2')..createSync();
        final siblingFile = File('${siblingDir.path}${sep}comic.cbz')
          ..writeAsStringSync('sibling');
        expect(
          isManagedLocalCopyPath(siblingFile.path, managedRoot.path),
          isFalse,
        );
        // `..` 穿越逃出托管根目录返回 false。
        final traversalPath =
            '${managedRoot.path}$sep..$sep..${sep}external${sep}comic.cbz';
        expect(isManagedLocalCopyPath(traversalPath, managedRoot.path), isFalse);
        // 空路径返回 false。
        expect(isManagedLocalCopyPath('', managedRoot.path), isFalse);
        expect(isManagedLocalCopyPath(managedFile.path, ''), isFalse);
      });

      test('removeLocalRecordOnly 仅删元数据，外部原文件字节与 SHA-256 不变', () async {
        final externalDir =
            Directory('${sandboxRoot.path}${Platform.pathSeparator}external')
              ..createSync(recursive: true);
        final externalFile = File(
          '${externalDir.path}${Platform.pathSeparator}original.cbz',
        );
        // 写入固定内容，模拟用户磁盘上的漫画原件。
        final originalBytes = List<int>.generate(256, (i) => (i * 7) % 256);
        externalFile.writeAsBytesSync(originalBytes, flush: true);
        final beforeHash = sha256.convert(originalBytes).toString();

        final store = LocalComicMetadataStore.instance;
        await store.save(
          externalFile.path,
          const LocalComicMetadata(
            title: '外部漫画',
            author: '外部作者',
            tags: ['外部标签'],
            sourceKey: 'jm',
            comicId: '123456',
          ),
        );
        expect(store.getSync(externalFile.path), isNotNull);

        await removeLocalRecordOnly(externalFile.path);

        // 元数据记录已移除，但磁盘原文件完全不受影响。
        expect(store.getSync(externalFile.path), isNull);
        expect(externalFile.existsSync(), isTrue);
        final afterBytes = externalFile.readAsBytesSync();
        expect(afterBytes, originalBytes);
        expect(sha256.convert(afterBytes).toString(), beforeHash);
      });

      test('deleteManagedLocalCopy 拒绝外部路径并抛出 StateError', () async {
        final sep = Platform.pathSeparator;
        final managedRoot =
            Directory('${sandboxRoot.path}${sep}managed')..createSync();
        final externalDir =
            Directory('${sandboxRoot.path}${sep}external')..createSync();
        final externalFile = File('${externalDir.path}${sep}keep.cbz')
          ..writeAsBytesSync([1, 2, 3, 4], flush: true);

        await expectLater(
          deleteManagedLocalCopy(
            targetPath: externalFile.path,
            managedRootPath: managedRoot.path,
          ),
          throwsStateError,
        );
        // 外部原件必须 100% 保留。
        expect(externalFile.existsSync(), isTrue);
        expect(externalFile.readAsBytesSync(), [1, 2, 3, 4]);
      });

      test('deleteManagedLocalCopy 可正常删除托管副本并清理元数据', () async {
        final sep = Platform.pathSeparator;
        final managedRoot =
            Directory('${sandboxRoot.path}${sep}managed')..createSync();
        final copyDir =
            Directory('${managedRoot.path}${sep}copies')..createSync();
        final copyFile = File('${copyDir.path}${sep}vol1.cbz')
          ..writeAsStringSync('managed-copy');

        final store = LocalComicMetadataStore.instance;
        await store.save(
          copyFile.path,
          const LocalComicMetadata(title: '托管副本'),
        );
        expect(store.getSync(copyFile.path), isNotNull);

        final deleted = await deleteManagedLocalCopy(
          targetPath: copyFile.path,
          managedRootPath: managedRoot.path,
        );
        expect(deleted, isTrue);
        expect(copyFile.existsSync(), isFalse);
        expect(store.getSync(copyFile.path), isNull);

        // 托管目录副本同样可递归删除。
        final dirCopy = Directory('${managedRoot.path}${sep}dir_copy')
          ..createSync();
        File('${dirCopy.path}${sep}1.jpg').writeAsStringSync('x');
        final dirDeleted = await deleteManagedLocalCopy(
          targetPath: dirCopy.path,
          managedRootPath: managedRoot.path,
        );
        expect(dirDeleted, isTrue);
        expect(dirCopy.existsSync(), isFalse);
      });
    });

    group('下载图片完整性防截断 (isLikelyCompleteImageBytes)', () {
      test('准确识别完整的 JPEG / PNG / WebP / GIF', () {
        // 完整 JPEG：以 FF D8 开头且结尾附近存在 FF D9。
        final jpegComplete = _u8([
          0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
          0x49, 0x46, 0x00, 0x01, 0xFF, 0xD9,
        ]);
        expect(isLikelyCompleteImageBytes(jpegComplete), isTrue);

        // 完整 PNG：签名 + 结尾附近 IEND 块标记。
        final pngComplete = _u8([
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0x00, 0x00, 0x00, 0x0D, 0x49, 0x45, 0x4E, 0x44,
          0xAE, 0x42, 0x60, 0x82,
        ]);
        expect(isLikelyCompleteImageBytes(pngComplete), isTrue);

        // 完整 WebP：长度满足 chunkSize + 8。
        expect(isLikelyCompleteImageBytes(_buildWebp(4)), isTrue);
        expect(
          isLikelyCompleteImageBytes(_buildWebp(4, extraBytes: 2)),
          isTrue,
        );

        // 完整 GIF：GIF89a / GIF87a 且结尾附近存在 trailer(0x3B)。
        expect(
          isLikelyCompleteImageBytes(_buildGif('GIF89a', withTrailer: true)),
          isTrue,
        );
        expect(
          isLikelyCompleteImageBytes(_buildGif('GIF87a', withTrailer: true)),
          isTrue,
        );
      });

      test('准确识别截断的 JPEG / PNG / WebP / GIF', () {
        // 截断 JPEG：缺少结尾 FF D9。
        final jpegTruncated = _u8([
          0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
          0x49, 0x46, 0x00, 0x01,
        ]);
        expect(isLikelyCompleteImageBytes(jpegTruncated), isFalse);

        // EOI 离尾部超过 64 字节窗口，同样视为截断。
        final jpegEoiTooFar = _u8([
          0xFF, 0xD8, 0xFF, 0xD9,
          ...List<int>.filled(120, 0x00),
        ]);
        expect(isLikelyCompleteImageBytes(jpegEoiTooFar), isFalse);

        // 截断 PNG：缺少 IEND 块标记。
        final pngTruncated = _u8([
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0x00, 0x00, 0x00, 0x0D, 0x00, 0x00, 0x00, 0x00,
        ]);
        expect(isLikelyCompleteImageBytes(pngTruncated), isFalse);

        // 截断 WebP：声明 chunkSize=100 但实际仅 12 字节。
        expect(isLikelyCompleteImageBytes(_buildWebp(100)), isFalse);
        // 非法 WebP：chunkSize 为 0。
        expect(isLikelyCompleteImageBytes(_buildWebp(0)), isFalse);

        // 截断 GIF：缺少 trailer(0x3B)。
        expect(
          isLikelyCompleteImageBytes(_buildGif('GIF89a', withTrailer: false)),
          isFalse,
        );
      });

      test('空数据、过短数据与无法识别的坏字节一律返回 false', () {
        expect(isLikelyCompleteImageBytes(Uint8List(0)), isFalse);
        // 仅 4 字节的 JPEG 魔数片段，长度不足 12。
        expect(
          isLikelyCompleteImageBytes(_u8([0xFF, 0xD8, 0xFF, 0xD9])),
          isFalse,
        );
        // 仅 8 字节的 PNG 签名，长度不足 12。
        expect(
          isLikelyCompleteImageBytes(
            _u8([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
          ),
          isFalse,
        );
        // 12 字节以上的任意垃圾字节。
        expect(
          isLikelyCompleteImageBytes(_u8(List<int>.filled(32, 0x41))),
          isFalse,
        );
        expect(
          isLikelyCompleteImageBytes(_u8(List<int>.generate(24, (i) => i))),
          isFalse,
        );
      });
    });

    group('checkDownloadPath 下载目录健康检查', () {
      late String originalDownloadPath;
      late Directory probeRoot;

      setUp(() {
        originalDownloadPath = appdata.settings[22];
        probeRoot = Directory.systemTemp.createTempSync('b05_dl_path_');
      });

      tearDown(() {
        // 还原用户配置与健康状态，避免影响后续测试。
        appdata.settings[22] = originalDownloadPath;
        DownloadManager().setPathHealth(DownloadPathHealth.ready);
        if (probeRoot.existsSync()) probeRoot.deleteSync(recursive: true);
      });

      test('目录缺失时保留 appdata.settings[22] 原值并标记 missing', () async {
        final missingPath =
            '${probeRoot.path}${Platform.pathSeparator}not_exists_download';
        expect(Directory(missingPath).existsSync(), isFalse);

        appdata.settings[22] = missingPath;
        await checkDownloadPath();

        // 严禁清空用户配置的下载路径。
        expect(appdata.settings[22], missingPath);
        expect(appdata.settings[22], isNotEmpty);
        // 下载路径健康状态应标记为 missing，并保留配置路径记录。
        expect(DownloadManager().pathHealth, DownloadPathHealth.missing);
        expect(DownloadManager().configuredCustomPath, missingPath);
      });
    });
  });
}
