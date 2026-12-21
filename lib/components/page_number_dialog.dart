import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart'
    show Button, ContentDialog, showToast;
import 'package:pica_comic/utils/translations.dart';

/// 显示共享的页码输入对话框；只负责输入与范围校验，不改变调用方分页状态。
Future<int?> showPageNumberDialog(
  BuildContext context,
  int maxPage, {
  int? initialPage,
}) {
  return showDialog<int>(
    context: context,
    builder: (context) => _PageNumberDialog(
      maxPage: maxPage,
      initialPage: initialPage,
    ),
  );
}

class _PageNumberDialog extends StatefulWidget {
  const _PageNumberDialog({
    required this.maxPage,
    this.initialPage,
  });

  final int maxPage;
  final int? initialPage;

  @override
  State<_PageNumberDialog> createState() => _PageNumberDialogState();
}

class _PageNumberDialogState extends State<_PageNumberDialog> {
  late final TextEditingController controller;
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    controller = TextEditingController(
      text: widget.initialPage?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "输入页码".tl,
      content: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: "页码".tl,
            hintText: "1-${widget.maxPage}",
          ),
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
          ],
        ),
      ),
      actions: [
        Button.filled(
          onPressed: () {
            if (_submitted) return;
            final p = int.tryParse(controller.text);
            if (p != null && p >= 1 && p <= widget.maxPage) {
              _submitted = true;
              Navigator.pop(context, p);
            } else {
              showToast(message: "页码无效".tl);
            }
          },
          child: Text("确认".tl),
        ),
      ],
    );
  }
}
