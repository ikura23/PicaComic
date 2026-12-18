import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  for (final (w, h) in [(100, 200), (1200, 2100), (600, 240)]) {
    testWidgets('连续居中原生动图 $w × $h 铺满、无裁切，退出释放一次', (tester) async {
      final dir = Directory('build').createTempSync('texture-test-');
      final file = File('${dir.path}/probe.gif')
        ..writeAsBytesSync(
          base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=='),
        );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      NativeAnimatedTextureBridge.debugOverrideSupported = true;
      var creates = 0;
      var disposes = 0;
      messenger.setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, (
        call,
      ) async {
        if (call.method == 'dispose') disposes++;
        if (call.method != 'create') return null;
        creates++;
        return {
          'textureId': 9,
          'width': w,
          'height': h,
          'decodeWidth': w,
          'decodeHeight': h,
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(
          NativeAnimatedTextureBridge.channel,
          null,
        );
        NativeAnimatedTextureBridge.resetForTest();
        ComicImage.clear();
        file.deleteSync();
        dir.deleteSync();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: SingleChildScrollView(
            child: Center(
              child: ComicImage(
                image: FileImage(file),
                width: 360,
                fit: BoxFit.contain,
                alignment: Alignment.center,
                pageIndex: 0,
              ),
            ),
          ),
        ),
      );
      final texture = find.byType(Texture);
      for (int i = 0; i < 100 && texture.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final rect = tester.getRect(texture);
      expect(rect.left, closeTo(0, 0.01));
      expect(rect.right, closeTo(360, 0.01));
      expect(rect.top, closeTo(0, 0.01));
      expect(rect.height, closeTo(360 * h / w, 0.01));
      expect(creates, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(disposes, 1);
    });
  }
}
