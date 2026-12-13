import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/utils/save_image.dart';

Uint8List _makeSolidPng(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  group('条漫多图纵向拼接测试', () {
    test('正常多张不同宽度图片纵向等宽无缝拼接', () {
      final p1 = _makeSolidPng(200, 100, 255, 0, 0);
      final p2 = _makeSolidPng(400, 150, 0, 0, 255);

      final stitched = stitchImageBytesVertically([p1, p2]);
      expect(stitched, isNotNull);

      final decoded = img.decodeImage(stitched!);
      expect(decoded, isNotNull);
      // 统一按较宽图 400px 宽度对齐，p1 等比放大为 400x200，总高度 200 + 150 = 350
      expect(decoded!.width, 400);
      expect(decoded.height, 350);
    });

    test('超过最大总高度上限时自动等比缩放，防止 OOM', () {
      final p1 = _makeSolidPng(800, 1200, 10, 20, 30);
      final p2 = _makeSolidPng(800, 1200, 40, 50, 60);

      final stitched = stitchImageBytesVertically(
        [p1, p2],
        maxWidth: 800,
        maxTotalHeight: 1000,
      );
      expect(stitched, isNotNull);

      final decoded = img.decodeImage(stitched!);
      expect(decoded, isNotNull);
      expect(decoded!.height, lessThanOrEqualTo(1000));
      expect(decoded.width, greaterThanOrEqualTo(320));
    });

    test('空输入返回 null', () {
      expect(stitchImageBytesVertically(const []), isNull);
    });
  });
}
