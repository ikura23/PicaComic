import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:image/image.dart' as img;

String? _cachedInitScript;
int _activeModifications = 0;
const _maxConcurrentModifications = 2;
final _modificationWaiters = <Completer<void>>[];

Future<void> _acquireModSlot() async {
  if (_activeModifications < _maxConcurrentModifications) {
    _activeModifications++;
    return;
  }
  final c = Completer<void>();
  _modificationWaiters.add(c);
  await c.future;
}

void _releaseModSlot() {
  if (_modificationWaiters.isNotEmpty) {
    final next = _modificationWaiters.removeAt(0);
    next.complete();
  } else if (_activeModifications > 0) {
    _activeModifications--;
  }
}

/// 最多 2 路并发执行图片重组（既控内存，又避免条漫预加载排死队导致圆圈转满不出图）。
Future<Uint8List> modifyImageWithScript(Uint8List data, String script) async {
  await _acquireModSlot();
  try {
    final initScript =
        _cachedInitScript ??= await rootBundle.loadString('assets/init.js');
    final codec = await ui.instantiateImageCodec(data);
    late final _ScriptImage image;
    try {
      final frame = await codec.getNextFrame();
      try {
        final bytes = await frame.image
            .toByteData(format: ui.ImageByteFormat.rawStraightRgba);
        if (bytes == null) throw StateError('Failed to decode image');
        image = _ScriptImage(
          frame.image.width,
          frame.image.height,
          bytes.buffer
              .asUint32List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 4),
        );
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
    return await compute(_modifyImage, (image, script, initScript));
  } finally {
    _releaseModSlot();
  }
}

class _ScriptImage {
  _ScriptImage(this.width, this.height, this.pixels);

  final int width;
  final int height;
  final Uint32List pixels;

  factory _ScriptImage.empty(int width, int height) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Image dimensions must be positive');
    }
    return _ScriptImage(width, height, Uint32List(width * height));
  }

  void checkRange(int x, int y, int w, int h) {
    if (x < 0 || y < 0 || w < 0 || h < 0 || x + w > width || y + h > height) {
      throw RangeError('Image range is out of bounds');
    }
  }

  void fill(int x, int y, _ScriptImage source, int sx, int sy, int w, int h) {
    checkRange(x, y, w, h);
    source.checkRange(sx, sy, w, h);
    for (var row = 0; row < h; row++) {
      final start = (y + row) * width + x;
      pixels.setRange(
          start, start + w, source.pixels, (sy + row) * source.width + sx);
    }
  }
}

Uint8List _modifyImage((_ScriptImage, String, String) task) {
  final (image, script, initScript) = task;
  final engine = FlutterQjs();
  final images = <int, _ScriptImage>{0: image};
  var nextKey = 1;
  int store(_ScriptImage value) {
    final key = nextKey++;
    images[key] = value;
    return key;
  }

  Object? receive(dynamic message) {
    if (message is! Map || message['method'] != 'image') {
      throw UnsupportedError('Only the Image API is available in modifyImage');
    }
    int number(String name) => (message[name] as num).toInt();
    if (message['function'] == 'emptyImage') {
      return store(_ScriptImage.empty(number('width'), number('height')));
    }
    final target = images[message['key']];
    if (target == null) throw StateError('Invalid image reference');
    switch (message['function']) {
      case 'getWidth':
        return target.width;
      case 'getHeight':
        return target.height;
      case 'copyRange':
        final copy = _ScriptImage.empty(number('width'), number('height'));
        copy.fill(
            0, 0, target, number('x'), number('y'), copy.width, copy.height);
        return store(copy);
      case 'copyAndRotate90':
        final copy = _ScriptImage.empty(target.height, target.width);
        for (var y = 0; y < target.height; y++) {
          for (var x = 0; x < target.width; x++) {
            copy.pixels[x * copy.width + target.height - y - 1] =
                target.pixels[y * target.width + x];
          }
        }
        return store(copy);
      case 'fillImageAt':
      case 'fillImageRangeAt':
        final source = images[message['image']];
        if (source == null) throw StateError('Invalid source image reference');
        final full = message['function'] == 'fillImageAt';
        target.fill(
          number('x'),
          number('y'),
          source,
          full ? 0 : number('srcX'),
          full ? 0 : number('srcY'),
          full ? source.width : number('width'),
          full ? source.height : number('height'),
        );
        return null;
      default:
        throw UnsupportedError(
            'Unknown image operation: ${message['function']}');
    }
  }

  try {
    engine.dispatch();
    final setGlobal =
        engine.evaluate('(value) => { globalThis.sendMessage = value; }')
            as JSInvokable;
    try {
      setGlobal([receive]);
    } finally {
      setGlobal.free();
    }
    engine.evaluate(initScript);
    final key = engine.evaluate('''
      (() => {
        $script
        return modifyImage(new Image(0)).key;
      })()
    ''');
    final result = images[key];
    if (result == null) throw StateError('modifyImage must return an Image');
    final output = img.Image.fromBytes(
      width: result.width,
      height: result.height,
      bytes: result.pixels.buffer,
      bytesOffset: result.pixels.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    // 漫画拼图（如 JM 切块还原）几乎 100% 为不透明图：抽样检测 alpha，无透明通道时用高速 JPG 编码，
    // 速度比默认高压缩 PNG 快 20~50 倍，彻底消除“进度圆圈转满但图片久久不出”的卡顿。
    bool hasAlpha = false;
    final pixels = result.pixels;
    final step = pixels.length > 64 ? pixels.length ~/ 64 : 1;
    for (var i = 0; i < pixels.length; i += step) {
      if ((pixels[i] >>> 24) < 250) {
        hasAlpha = true;
        break;
      }
    }
    return hasAlpha
        ? img.encodePng(output, level: 1)
        : img.encodeJpg(output, quality: 92);
  } finally {
    images.clear();
    engine.close();
    engine.port.close();
  }
}
