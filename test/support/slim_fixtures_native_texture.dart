import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/native_animated_texture.dart';

/// 记录一次桥接调用，便于断言协议参数。
class RecordedCall {
  RecordedCall(this.method, this.arguments);

  final String method;
  final Object? arguments;

  Map<String, dynamic> get args => (arguments as Map).cast<String, dynamic>();
}

/// 安装 mock 方法通道处理器，并返回调用记录列表。
List<RecordedCall> installNativeTextureHandler(
  Future<Object?> Function(MethodCall call) handler,
) {
  final calls = <RecordedCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(NativeAnimatedTextureBridge.channel, (
        MethodCall call,
      ) async {
        calls.add(RecordedCall(call.method, call.arguments));
        return handler(call);
      });
  return calls;
}

/// 原生纹理创建结果，默认尺寸与测试桥接协议一致。
Map<String, dynamic> textureResult({
  int textureId = 7,
  int width = 100,
  int height = 200,
  int decodeWidth = 200,
  int decodeHeight = 400,
}) {
  return <String, dynamic>{
    'textureId': textureId,
    'width': width,
    'height': height,
    'decodeWidth': decodeWidth,
    'decodeHeight': decodeHeight,
  };
}
