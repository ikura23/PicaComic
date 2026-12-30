import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/image_loader/image_recombine.dart';
import 'package:pica_comic/network/jm_network/jm_photo.dart';

void main() {
  test('JM reads photo chapter and filename without CDN suffixes', () {
    for (final ext in ['jpg', 'png', 'webp', 'jpeg', 'avif']) {
      expect(
        parseJmPhoto(
          'https://cdn/media/photos/552123/00%31.v2.$ext?u=/a.jpg#x',
          '111',
        ),
        (epsId: '552123', pictureName: '001.v2'),
      );
    }
    expect(parseJmPhoto('https://cdn/photos/bad/001', '123'), (
      epsId: '123',
      pictureName: '001',
    ));
    expect(isJmGif('https://cdn/001.GIF?t=4#x'), isTrue);
    expect(isJmGif('https://cdn/001.webp?t=.gif'), isFalse);
  });

  test('JM cache separates chapters, skips old keys and ignores tokens', () {
    const path = 'https://cdn/001.webp';
    final key = jmPhotoCacheKey(path, '123');
    expect(key, isNot(path));
    expect(key, jmPhotoCacheKey('$path?t=123#f', '123'));
    expect(key, isNot(jmPhotoCacheKey(path, '456')));
  });

  test('JM restores all 10 bands including the last uneven rows', () async {
    final image = img.Image(width: 8, height: 83);
    for (final pixel in image) {
      final c = (pixel.y ~/ 8).clamp(0, 9) * 25;
      pixel.setRgb(c, c, c);
    }
    final bytes = img.encodePng(image);
    expect(
      await JmRecombine.recombineImage(bytes, '123', '220980', '001'),
      bytes,
    );
    final output = img.decodeJpg(
      await JmRecombine.recombineImage(bytes, '230000', '220980', '001'),
    )!;
    expect(output.height, image.height);
    expect(output.width, image.width);
    for (var row = 0; row < output.height; row++) {
      final band = (82 - row) ~/ 8;
      expect(output.getPixel(0, row).r, closeTo(band.clamp(0, 9) * 25, 5));
    }
  });
}
