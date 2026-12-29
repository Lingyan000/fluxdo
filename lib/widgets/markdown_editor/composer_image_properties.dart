import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show
        UiShapesContext,
        showInteractionDialog;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';

final RegExp _altLineBreaks = RegExp(r'[\r\n]+');

/// 将图片初始替代文本中的换行符折叠为空格，便于单行编辑。
String normalizeComposerAltInitial(String raw) =>
    raw.replaceAll(_altLineBreaks, ' ');

/// 清洗用户提交的图片替代文本（剔除换行并修剪首尾空白）。
String sanitizeComposerAltText(String raw) =>
    raw.replaceAll(_altLineBreaks, ' ').trim();

AppLocalizations? _tryL10n(BuildContext context) {
  try {
    return Translations.of(context);
  } catch (_) {
    return null;
  }
}

/// 弹窗式图片替代文本编辑器（保留向下兼容既有调用与测试）。
Future<String?> showComposerAltEditor(BuildContext context, String initial) =>
    showInteractionDialog<String>(
      context: context,
      builder: (_) => _AltDialog(initial: initial),
    );

/// 轻量原位图片替代文本编辑条：
/// - 挂载时自动聚焦并全选已有文本，方便直接输入替换；
/// - 单行输入并禁止换行，`Enter` 立即保存、`Esc` 放弃；
/// - 移动端由上下文工具栏协调器原地替换底栏，桌面端悬浮于选中图片旁。
class ComposerInlineAltEditorBar extends StatefulWidget {
  const ComposerInlineAltEditorBar({
    super.key,
    required this.initialText,
    required this.onSave,
    required this.onCancel,
    this.compact = false,
    this.showCancelButton = false,
  });

  final String initialText;
  final ValueChanged<String> onSave;
  final VoidCallback onCancel;
  final bool compact;
  final bool showCancelButton;

  @override
  State<ComposerInlineAltEditorBar> createState() =>
      _ComposerInlineAltEditorBarState();
}

class _ComposerInlineAltEditorBarState
    extends State<ComposerInlineAltEditorBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    final initial = normalizeComposerAltInitial(widget.initialText);
    _controller = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    _focusNode = FocusNode(
      debugLabel: 'ComposerInlineAltInput',
      onKeyEvent: _handleKeyEvent,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _settled) return;
      _focusNode.requestFocus();
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _save() {
    if (_settled) return;
    _settled = true;
    widget.onSave(sanitizeComposerAltText(_controller.text));
  }

  void _cancel() {
    if (_settled) return;
    _settled = true;
    widget.onCancel();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _tryL10n(context);
    final hintText = l10n?.editor_imageAltHint ?? '描述图片内容';
    final saveLabel = l10n?.common_save ?? '保存';
    final cancelLabel = l10n?.common_cancel ?? '取消';
    final fieldHeight = widget.compact ? 34.0 : 36.0;

    return TextFieldTapRegion(
      child: KeyedSubtree(
        key: const ValueKey('composer-inline-alt-bar'),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 6 : 4,
            vertical: widget.compact ? 4 : 0,
          ),
          child: Row(
            children: [
              Expanded(
                child: FluxInputShell(
                  radius: 10,
                  height: fieldHeight,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Center(
                    child: FluxTextField(
                      key: const ValueKey('composer-image-alt-input'),
                      controller: _controller,
                      focusNode: _focusNode,
                      autofocus: true,
                      maxLines: 1,
                      keyboardType: TextInputType.text,
                      textInputAction: TextInputAction.done,
                      inputFormatters: [
                        FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
                      ],
                      style: FluxTheme.of(context).textTheme.bodyMedium,
                      decoration: FluxInputDecoration(
                        hintText: hintText,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                      ).withoutBorder(),
                      onSubmitted: (_) => _save(),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              FluxButton(
                variant: FluxButtonVariant.plain,
                key: const ValueKey('composer-image-alt-save'),
                onPressed: _save,
                style: FluxButtonStyle.fixed(
                  minimumSize: Size(44, fieldHeight),
                  target: FluxDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(8),
                  ),
                ),
                child: Text(saveLabel),
              ),
              if (widget.showCancelButton)
                FluxIconButton(
                  key: const ValueKey('composer-image-alt-cancel'),
                  label: cancelLabel,
                  onPressed: _cancel,
                  density: FluxDensity.compact,
                  constraints: BoxConstraints.tightFor(
                    width: fieldHeight,
                    height: fieldHeight,
                  ),
                  icon: AppIcon(AppIcons.close, size: 18),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AltDialog extends StatefulWidget {
  const _AltDialog({required this.initial});
  final String initial;
  @override
  State<_AltDialog> createState() => _AltDialogState();
}

class _AltDialogState extends State<_AltDialog> {
  late final controller = TextEditingController(
    text: normalizeComposerAltInitial(widget.initial),
  );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _tryL10n(context);
    return FluxAlertDialog(
      scrollable: true,
      title: Text(l10n?.editor_imageAlt ?? '替代文本'),
      content: SizedBox(
        width: 400,
        child: FluxTextField(
          key: const ValueKey('composer-image-alt-input'),
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          inputFormatters: [
            FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
          ],
          decoration: FluxInputDecoration(
            hintText: l10n?.editor_imageAltHint ?? '描述图片内容',
          ),
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(l10n?.common_cancel ?? '取消'),
        ),
        FluxButton(
          onPressed: () =>
              Navigator.pop(context, sanitizeComposerAltText(controller.text)),
          child: Text(l10n?.common_save ?? '保存'),
        ),
      ],
    );
  }
}
