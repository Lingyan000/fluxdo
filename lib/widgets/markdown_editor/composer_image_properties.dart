import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart' show showInteractionDialog;

Future<String?> showComposerAltEditor(BuildContext context, String initial) =>
    showInteractionDialog<String>(
      context: context,
      builder: (_) => _AltDialog(initial: initial),
    );

class _AltDialog extends StatefulWidget {
  const _AltDialog({required this.initial});
  final String initial;
  @override
  State<_AltDialog> createState() => _AltDialogState();
}

class _AltDialogState extends State<_AltDialog> {
  static final _lineBreaks = RegExp(r'[\r\n]+');

  late final controller = TextEditingController(
    text: widget.initial.replaceAll(_lineBreaks, ' '),
  );
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('替代文本'),
    content: SizedBox(
      width: 400,
      child: TextField(
        key: const ValueKey('composer-image-alt-input'),
        controller: controller,
        autofocus: true,
        minLines: 2,
        maxLines: 4,
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.done,
        inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[\r\n]'))],
        decoration: const InputDecoration(hintText: '描述图片内容'),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(
          context,
          controller.text.replaceAll(_lineBreaks, ' ').trim(),
        ),
        child: const Text('保存'),
      ),
    ],
  );
}
