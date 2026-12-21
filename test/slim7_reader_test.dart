// 第七批阅读器质量复审：大型混合画廊、横竖图无缝布局、动图视口调度与释放。
//
// 全部用例离线执行：仅使用临时生成的微型真实 PNG/GIF 文件与原生纹理通道 mock，
// 不读取用户画廊、不联网、不依赖真实设备。

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/animated_image_accelerator.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/foundation/reader_memory_budget.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

import 'support/slim_fixtures_native_texture.dart';
import 'support/slim_fixtures_reader.dart';
import 'support/slim_fixtures_static_image.dart';

const int _kTotalPages = 120;

/// 120 页混合画廊：横/竖/超长静图、Flutter 解码 GIF、原生纹理横/竖动图交替出现。
class _MixedGalleryFixture {
  _MixedGalleryFixture({
    required this.tempDir,
    required this.providers,
    required this.nativePages,
    required this.pathToPageIndex,
  });

  final Directory tempDir;
  final List<ImageProvider> providers;
  final Set<int> nativePages;
  final Map<String, int> pathToPageIndex;

  static _MixedGalleryFixture create({int totalPages = _kTotalPages}) {
    final tempDir = Directory.systemTemp.createTempSync('pica-slim7-reader-');
    final portraitPng = solidPng(80, 120);
    final landscapePng = solidPng(120, 80);
    final tallPng = solidPng(60, 180);
    final flutterGif = twoFrameGif();

    final providers = <ImageProvider>[];
    final nativePages = <int>{};
    final pathToPageIndex = <String, int>{};

    for (var page = 0; page < totalPages; page++) {
      switch (page % 6) {
        case 0:
          // 竖图静图（2:3）
          providers.add(MemoryImage(Uint8List.fromList(portraitPng)));
          break;
        case 1:
          // 横图动图：原生纹理路径（3:2）
          final widePath = '${tempDir.path}/page_${page}_wide.gif';
          File(widePath).writeAsBytesSync(twoFrameGif());
          pathToPageIndex[widePath] = page;
          nativePages.add(page);
          providers.add(FileImage(File(widePath)));
          break;
        case 2:
          // 横图静图（3:2）
          providers.add(MemoryImage(Uint8List.fromList(landscapePng)));
          break;
        case 3:
          // 竖图动图：原生纹理路径（2:3）
          final tallPath = '${tempDir.path}/page_${page}_tall.gif';
          File(tallPath).writeAsBytesSync(twoFrameGif());
          pathToPageIndex[tallPath] = page;
          nativePages.add(page);
          providers.add(FileImage(File(tallPath)));
          break;
        case 4:
          // Flutter 解码多帧 GIF（2:1）
          providers.add(MemoryImage(Uint8List.fromList(flutterGif)));
          break;
        default:
          // 超长竖图静图（1:3）
          providers.add(MemoryImage(Uint8List.fromList(tallPng)));
          break;
      }
    }

    return _MixedGalleryFixture(
      tempDir: tempDir,
      providers: providers,
      nativePages: nativePages,
      pathToPageIndex: pathToPageIndex,
    );
  }

  void disposeTempDir() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

class _TextureTracker {
  int _nextTextureId = 1000;
  final Map<int, int> _pageByTexture = <int, int>{};
  final Map<int, Set<int>> _activeByPage = <int, Set<int>>{};
  final List<int> createdIds = <int>[];
  final List<int> disposedIds = <int>[];
  final List<int> updateIds = <int>[];

  int createForPage(int page) {
    final id = _nextTextureId++;
    createdIds.add(id);
    _pageByTexture[id] = page;
    _activeByPage.putIfAbsent(page, () => <int>{}).add(id);
    return id;
  }

  void disposeTexture(int id) {
    disposedIds.add(id);
    final page = _pageByTexture.remove(id);
    if (page == null) return;
    final active = _activeByPage[page];
    active?.remove(id);
    if (active != null && active.isEmpty) {
      _activeByPage.remove(page);
    }
  }

  void disposeAll() {
    for (final id in _pageByTexture.keys.toList(growable: false)) {
      disposeTexture(id);
    }
  }

  Set<int> get openPages => _activeByPage.keys.toSet();

  bool get hasOpenTextures => _pageByTexture.isNotEmpty;

  bool get hasDuplicateActivePage =>
      _activeByPage.values.any((ids) => ids.length > 1);
}

_TextureTracker _installNativeTextureMock(_MixedGalleryFixture gallery) {
  final tracker = _TextureTracker();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  NativeAnimatedTextureBridge.debugOverrideSupported = true;
  messenger.setMockMethodCallHandler(
    NativeAnimatedTextureBridge.channel,
    (MethodCall call) async {
      final arguments = call.arguments is Map
          ? (call.arguments as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      switch (call.method) {
        case 'isSupported':
          return true;
        case 'create':
          final path = arguments['filePath'] as String? ?? '';
          final page = gallery.pathToPageIndex[path];
          if (page == null) return null;
          final textureId = tracker.createForPage(page);
          final wide = path.contains('_wide.gif');
          return textureResult(
            textureId: textureId,
            width: wide ? 1200 : 800,
            height: wide ? 800 : 1200,
            decodeWidth: wide ? 1200 : 800,
            decodeHeight: wide ? 800 : 1200,
          );
        case 'update':
          final textureId = arguments['textureId'] as int?;
          if (textureId != null) tracker.updateIds.add(textureId);
          return null;
        case 'dispose':
          final textureId = arguments['textureId'] as int?;
          if (textureId != null) tracker.disposeTexture(textureId);
          return null;
        case 'disposeAll':
          tracker.disposeAll();
          return null;
        default:
          return null;
      }
    },
  );
  return tracker;
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  int maxTries = 260,
}) {
  return pumpUntilCondition(
    tester,
    condition,
    maxTries: maxTries,
    stepMilliseconds: 16,
    reason: reason,
  );
}

Widget _readerApp(ComicReadingPage reader, ComicReadingPageLogic logic) {
  return MaterialApp(
    home: Builder(
      builder: (context) => Stack(
        children: [
          reader.buildComicView(logic, context, 'slim7-reader'),
        ],
      ),
    ),
  );
}

Set<int> _expectedResident(
  AnimatedViewportWindow window,
  int totalPages, {
  required bool memoryPressure,
}) {
  final playing = window.playingPages;
  final minPage = playing.reduce(math.min);
  final maxPage = playing.reduce(math.max);
  final before = memoryPressure ? 0 : 1;
  final after = memoryPressure ? 0 : 1;
  final start = (minPage - before).clamp(0, totalPages - 1);
  final end = (maxPage + after).clamp(0, totalPages - 1);
  return <int>{for (var page = start; page <= end; page++) page};
}

({Rect rect, Size imageSize}) _contentOfPage(
  WidgetTester tester,
  int page,
  Set<int> nativePages,
) {
  final comicFinder = find.byWidgetPredicate(
    (widget) => widget is ComicImage && widget.pageIndex == page,
    skipOffstage: false,
  );
  expect(comicFinder, findsOneWidget, reason: '可见页 $page 应只有一个 ComicImage');
  if (nativePages.contains(page)) {
    final textureFinder = find.descendant(
      skipOffstage: false,
      of: comicFinder,
      matching: find.byType(Texture, skipOffstage: false),
    );
    expect(textureFinder, findsOneWidget, reason: '原生动图页 $page 应显示 Texture');
    final wide = page % 6 == 1;
    return (
      rect: tester.getRect(textureFinder),
      imageSize: wide ? const Size(1200, 800) : const Size(800, 1200),
    );
  }
  final rawFinder = find.descendant(
    skipOffstage: false,
    of: comicFinder,
    matching: find.byType(RawImage, skipOffstage: false),
  );
  expect(rawFinder, findsOneWidget, reason: 'Flutter 图片页 $page 应显示 RawImage');
  final raw = tester.widget<RawImage>(rawFinder);
  final image = raw.image;
  expect(image, isNotNull, reason: '图片页 $page 应已完成解码');
  return (
    rect: tester.getRect(rawFinder),
    imageSize: Size(image!.width.toDouble(), image.height.toDouble()),
  );
}

Future<void> _pumpGalleryReady(
  WidgetTester tester,
  ComicReadingPageLogic logic,
  _MixedGalleryFixture gallery,
) async {
  await _waitFor(
    tester,
    () {
      final window = logic.animatedViewportNotifier.value;
      if (window.playingPages.isEmpty) return false;
      for (final page in window.playingPages) {
        // 连续阅读列表会提前构建缓存区内的待命页；视口窗口包含这些
        // 已布局页，查找时必须连同 Offstage 子树一起检查。
        final comicFinder = find.byWidgetPredicate(
          (widget) => widget is ComicImage && widget.pageIndex == page,
          skipOffstage: false,
        );
        if (comicFinder.evaluate().length != 1) return false;
        if (gallery.nativePages.contains(page)) {
          final textureFinder = find.descendant(
            skipOffstage: false,
            of: comicFinder,
            matching: find.byType(Texture, skipOffstage: false),
          );
          if (textureFinder.evaluate().isEmpty) return false;
        } else {
          final rawFinder = find.descendant(
            skipOffstage: false,
            of: comicFinder,
            matching: find.byType(RawImage, skipOffstage: false),
          );
          if (rawFinder.evaluate().isEmpty) return false;
          final raw = tester.widget<RawImage>(rawFinder.first);
          if (raw.image == null) return false;
        }
      }
      return true;
    },
    reason: '等待大型混合画廊可见页解码与原生纹理创建超时',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, null);
    NativeAnimatedTextureBridge.resetForTest();
    animatedPlaybackActive.value = true;
    AnimatedPlaybackSpeedController.instance.setSpeed(1.0);
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    ComicImage.clear();
  });

  void configureReaderView(WidgetTester tester) {
    final savedSettings = List<String>.of(appdata.settings);
    addTearDown(() => appdata.settings = savedSettings);
    appdata.settings[9] = '4'; // 从上至下连续阅读
    appdata.settings[28] = '3'; // 预取
    appdata.settings[43] = '0'; // 不缩小宽度
    appdata.settings[113] = '0'; // 居中对齐
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(355, 2400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
  }

  testWidgets('120 页横竖静图/Flutter GIF/原生纹理混排：懒构建有界、精确比例无缝布局',
      (tester) async {
    configureReaderView(tester);
    final gallery = _MixedGalleryFixture.create();
    addTearDown(gallery.disposeTempDir);
    final tracker = _installNativeTextureMock(gallery);
    final reader = ComicReadingPage(ReaderGalleryFixture(gallery.providers), 1, 1);
    final logic = StateController.find<ComicReadingPageLogic>()
      ..urls = List<String>.generate(_kTotalPages, (page) => 'page$page');
    addTearDown(() {
      logic.disposeResources();
      logic.dispose();
    });
    await tester.pumpWidget(_readerApp(reader, logic));
    await _pumpGalleryReady(tester, logic, gallery);

    final builtComicImages = find.byType(ComicImage).evaluate().length;
    expect(
      builtComicImages,
      greaterThan(0),
      reason: '视口内应真实构建 ComicImage',
    );
    expect(
      builtComicImages,
      lessThan(_kTotalPages ~/ 2),
      reason: '120 页画廊必须懒构建，不得一次构建全部页面',
    );
    expect(
      logic.imageStates.length,
      lessThan(_kTotalPages ~/ 2),
      reason: '页面状态登记不得泄漏到已卸载页',
    );
    expect(
      logic.requestedLoadingItems.where((e) => e).length,
      lessThan(_kTotalPages ~/ 3),
      reason: '预取标记窗口不得随大型画廊线性膨胀',
    );

    final window = logic.animatedViewportNotifier.value;
    expect(window.playingPages, isNotEmpty);
    expect(window.playingPages.difference(window.residentPages), isEmpty);
    expect(
      window.residentPages,
      _expectedResident(window, _kTotalPages, memoryPressure: false),
      reason: '非低内存时驻留窗口应为可见页上下各扩 1 页',
    );
    expect(tracker.openPages.difference(window.residentPages), isEmpty);
    expect(tracker.hasDuplicateActivePage, isFalse);

    final contents = <({int page, Rect rect, Size imageSize})>[];
    for (final page in window.playingPages) {
      final content = _contentOfPage(tester, page, gallery.nativePages);
      contents.add((page: page, rect: content.rect, imageSize: content.imageSize));
    }
    contents.sort((a, b) => a.rect.top.compareTo(b.rect.top));

    for (var i = 0; i < contents.length; i++) {
      final entry = contents[i];
      expect(
        entry.rect.left,
        closeTo(0, 0.01),
        reason: '第 ${entry.page} 页应铺满视口宽度且左对齐',
      );
      expect(
        entry.rect.width,
        closeTo(355, 0.01),
        reason: '第 ${entry.page} 页宽度应等于阅读视口 355',
      );
      final expectedHeight =
          355 * entry.imageSize.height / entry.imageSize.width;
      expect(
        entry.rect.height,
        closeTo(expectedHeight, 0.01),
        reason: '第 ${entry.page} 页（${entry.imageSize.width.toInt()}x'
            '${entry.imageSize.height.toInt()}）必须按精确比例展开',
      );
      expect(
        entry.rect.width / entry.rect.height,
        closeTo(entry.imageSize.width / entry.imageSize.height, 0.001),
        reason: '第 ${entry.page} 页不得裁切或拉伸',
      );
      if (i > 0) {
        final gap = entry.rect.top - contents[i - 1].rect.bottom;
        expect(
          gap,
          closeTo(0, 0.01),
          reason: '第 ${contents[i - 1].page} 页与第 ${entry.page} 页之间不得出现黑缝',
        );
      }
    }

    // 退出后页面状态登记应全部注销，原生纹理全部销毁。
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    await _waitFor(
      tester,
      () => !tracker.hasOpenTextures,
      reason: '退出混合画廊后全部原生纹理应释放',
    );
    expect(logic.imageStates, isEmpty);
    expect(tracker.createdIds.toSet(), tracker.disposedIds.toSet());
    expect(tester.takeException(), isNull);
  });

  testWidgets('120 页画廊长距离反复跳页与低内存：视口窗口收敛、远页纹理释放、退出清零',
      (tester) async {
    configureReaderView(tester);
    final gallery = _MixedGalleryFixture.create();
    addTearDown(gallery.disposeTempDir);
    final tracker = _installNativeTextureMock(gallery);
    final reader = ComicReadingPage(
      ReaderGalleryFixture(gallery.providers),
      1,
      1,
    );
    final logic = StateController.find<ComicReadingPageLogic>()
      ..urls = List<String>.generate(_kTotalPages, (page) => 'page$page');
    addTearDown(() {
      logic.disposeResources();
      logic.dispose();
    });

    await tester.pumpWidget(_readerApp(reader, logic));
    await _pumpGalleryReady(tester, logic, gallery);

    Future<void> expectWindowAt(
      int pageIndex, {
      String? reason,
    }) async {
      await tester.pump();
      await _waitFor(
        tester,
        () {
          final window = logic.animatedViewportNotifier.value;
          if (!window.playingPages.contains(pageIndex)) return false;
          final expected = _expectedResident(
            window,
            _kTotalPages,
            memoryPressure: logic.memoryPressureActive,
          );
          if (window.residentPages.length != expected.length) return false;
          if (!expected.every(window.residentPages.contains)) return false;
          if (tracker.hasDuplicateActivePage) return false;
          if (tracker.openPages.difference(window.residentPages).isNotEmpty) {
            return false;
          }
          // 可见区域包含动图时，等待新区域内至少一张原生纹理真正建立。
          return tracker.openPages.any(window.playingPages.contains);
        },
        reason: reason ?? '跳转到第 ${pageIndex + 1} 页后视口窗口未收敛',
      );
      final window = logic.animatedViewportNotifier.value;
      final expected = _expectedResident(
        window,
        _kTotalPages,
        memoryPressure: logic.memoryPressureActive,
      );
      expect(window.playingPages, isNotEmpty);
      expect(window.playingPages.difference(window.residentPages), isEmpty);
      expect(window.residentPages, expected);
      expect(tracker.openPages.difference(window.residentPages), isEmpty);
      expect(tracker.hasDuplicateActivePage, isFalse);
      final residentNative =
          gallery.nativePages.intersection(window.residentPages).length;
      expect(tracker.openPages.length, lessThanOrEqualTo(residentNative));
    }

    final normalTargets = <int>[7, 31, 55, 79, 103, 119, 91, 67, 43, 19, 0, 61];
    for (final target in normalTargets) {
      logic.jumpToPage(target + 1);
      await expectWindowAt(
        target,
        reason: '反复长距离跳转到第 ${target + 1} 页应保持视口窗口有界并释放远页纹理',
      );
    }

    // 当前位于第 62 页（0-based 61），触发低内存压力，驻留窗口收紧为仅可见页。
    ReaderMemoryPressureBus.instance.notifyMemoryPressure();
    expect(logic.memoryPressureActive, isTrue);
    // 避免用例在慢机上超过 15 秒真实窗口引起偶发抖动。
    logic.debugSetMemoryPressureUntil(DateTime.now().add(const Duration(minutes: 10)));
    await expectWindowAt(
      61,
      reason: '低内存压力下应只保留可见页原生纹理，邻页不得重建',
    );
    expect(logic.memoryPressureActive, isTrue);

    // 压力窗口内继续跳页：新视口同样不得预驻留上下邻页。
    for (final target in const <int>[97, 13, 109, 35, 85]) {
      logic.jumpToPage(target + 1);
      await expectWindowAt(
        target,
        reason: '低内存压力期间跳到第 ${target + 1} 页不得恢复邻页预驻留',
      );
      final window = logic.animatedViewportNotifier.value;
      expect(
        window.residentPages,
        _expectedResident(window, _kTotalPages, memoryPressure: true),
        reason: '低内存压力期间驻留窗口不包含上下邻页',
      );
    }

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    await _waitFor(
      tester,
      () => !tracker.hasOpenTextures,
      reason: '退出阅读器后应释放全部原生动图纹理',
    );
    await tester.pump(const Duration(milliseconds: 32));
    await _waitFor(
      tester,
      () => !tracker.hasOpenTextures,
      reason: '退出后晚到创建结果也必须立即销毁',
    );
    expect(tracker.openPages, isEmpty);
    expect(tracker.createdIds.toSet().length, tracker.createdIds.length);
    expect(tracker.disposedIds.toSet().length, tracker.disposedIds.length);
    expect(tracker.disposedIds.toSet(), tracker.createdIds.toSet());
    expect(tracker.createdIds, isNotEmpty);
    expect(logic.imageStates, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
