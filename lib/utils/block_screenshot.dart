import 'package:flutter/services.dart';

const _kScreenshotChannel =
    MethodChannel("com.github.pacalini.pica_comic/screenshot");

void blockScreenshot() {
  _kScreenshotChannel.invokeMethod("blockScreenshot");
}

void allowScreenshot() {
  _kScreenshotChannel.invokeMethod("allowScreenshot");
}
