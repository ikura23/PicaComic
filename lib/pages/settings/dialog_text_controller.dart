import 'package:flutter/material.dart';

/// 弹窗输入控制器宿主：控制器在状态创建时生成并跨路由重建复用，
/// 直到弹窗路由卸载（退场动画结束）才释放。
class DialogTextController extends StatefulWidget {
  const DialogTextController({
    super.key,
    required this.initialText,
    required this.builder,
  });

  final String initialText;

  final Widget Function(BuildContext context, TextEditingController controller)
      builder;

  @override
  State<DialogTextController> createState() => _DialogTextControllerState();
}

class _DialogTextControllerState extends State<DialogTextController> {
  late final TextEditingController controller =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, controller);
}
