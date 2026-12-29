import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_button.dart';
import 'flux_dialog.dart';
import 'flux_input_decoration.dart';
import 'flux_spinner.dart';
import 'flux_text_field.dart';
import 'flux_theme.dart';
import 'local_escape_guard.dart';

class _SaveLabel extends StatelessWidget {
  const _SaveLabel(this.label, this.saving);
  final String label;
  final bool saving;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      Opacity(opacity: saving ? 0 : 1, child: Text(label)),
      if (saving) FluxSpinner(size: 16, semanticLabel: label),
    ],
  );
}

/// 原位编辑共用的操作区。优先把取消和保存放在一起，长文字时允许分行。
class FluxInlineEditActions extends StatelessWidget {
  const FluxInlineEditActions({
    super.key,
    required this.saveLabel,
    required this.cancelLabel,
    required this.onSave,
    required this.onCancel,
    this.saving = false,
    this.leading,
  });

  final String saveLabel;
  final String cancelLabel;
  final VoidCallback? onSave;
  final VoidCallback? onCancel;
  final bool saving;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final buttons = Wrap(
      alignment: WrapAlignment.end,
      spacing: FluxSpacing.small,
      runSpacing: FluxSpacing.small,
      children: [
        FluxButton(
          variant: FluxButtonVariant.tonal,
          onPressed: saving ? null : onCancel,
          child: Text(cancelLabel),
        ),
        FluxButton(
          onPressed: saving ? null : onSave,
          child: _SaveLabel(saveLabel, saving),
        ),
      ],
    );
    if (leading == null) {
      return Align(alignment: AlignmentDirectional.centerEnd, child: buttons);
    }
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: FluxSpacing.small,
      runSpacing: FluxSpacing.small,
      children: [leading!, buttons],
    );
  }
}

/// 单值草稿独立于已确认的值。宿主可随时重建，切换编辑对象时应更换 key。
/// 恢复默认只修改草稿，取消或保存成功后才通知宿主收起。
class FluxInlineTextEditor extends StatefulWidget {
  const FluxInlineTextEditor({
    super.key,
    required this.label,
    required this.initialValue,
    required this.saveLabel,
    required this.cancelLabel,
    required this.onSave,
    required this.onClose,
    this.validator,
    this.keyboardType,
    this.hintText,
    this.maxLength,
    this.resetLabel,
    this.resetValue = '',
    this.failureMessage,
    this.helperText,
    this.dialogTitle,
    this.onChanged,
  });

  final String label;
  final String initialValue;
  final String saveLabel;
  final String cancelLabel;
  final Future<bool> Function(String value) onSave;
  final VoidCallback onClose;
  final String? Function(String value)? validator;
  final TextInputType? keyboardType;
  final String? hintText;
  final int? maxLength;
  final String? resetLabel;
  final String resetValue;
  final String? failureMessage;
  final String? helperText;

  /// 指定后使用对话框的标准操作区，由宿主管理弹出与关闭。
  final String? dialogTitle;

  /// 仅供上层表单判断是否有未保存的草稿。
  final ValueChanged<String>? onChanged;

  @override
  State<FluxInlineTextEditor> createState() => _FluxInlineTextEditorState();
}

class _FluxInlineTextEditorState extends State<FluxInlineTextEditor>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  late final _controller = TextEditingController(text: widget.initialValue);
  late final _focus = FocusNode(onKeyEvent: _handleSubmitKey);
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // 原位切换时同一焦点域可能已有焦点，仅靠 autofocus 不会转入编辑。
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _reset() {
    if (_saving) return;
    final text = widget.resetValue;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _clearError();
    widget.onChanged?.call(text);
    _focus.requestFocus();
  }

  void _clearError() {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _submit() async {
    if (_saving) return;
    final text = _controller.text;
    final error = widget.validator?.call(text);
    if (error != null) {
      setState(() => _error = error);
      _focus.requestFocus();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    bool saved = false;
    try {
      saved = await widget.onSave(text);
    } on Exception {
      if (widget.failureMessage == null) rethrow;
    } finally {
      if (mounted && !saved) {
        setState(() {
          _saving = false;
          _error = widget.failureMessage;
        });
        _focus.requestFocus();
      }
    }
    if (mounted && saved) widget.onClose();
  }

  KeyEventResult _handleSubmitKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (!_controller.value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyDownEvent) _submit();
    return KeyEventResult.handled;
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (!_controller.value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (!_saving && event is KeyDownEvent) widget.onClose();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final field = FluxTextField(
      controller: _controller,
      focusNode: _focus,
      selectAllOnFocus: true,
      autocorrect: false,
      keyboardType: widget.keyboardType,
      textInputAction: TextInputAction.done,
      maxLength: widget.maxLength,
      readOnly: _saving,
      onChanged: (value) {
        _clearError();
        widget.onChanged?.call(value);
      },
      onSubmitted: (_) => _submit(),
      decoration: FluxInputDecoration(
        floatingLabelBehavior: FluxLabelBehavior.inside,
        labelText: widget.label,
        hintText: widget.hintText,
        helperText: widget.helperText,
        helperMaxLines: 4,
        errorText: _error,
        errorMaxLines: 4,
      ),
    );
    final reset = widget.resetLabel == null
        ? null
        : FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: _saving ? null : _reset,
            child: Text(widget.resetLabel!),
          );
    final title = widget.dialogTitle;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        field,
        if (title == null) ...[
          const SizedBox(height: FluxSpacing.small),
          FluxInlineEditActions(
            saveLabel: widget.saveLabel,
            cancelLabel: widget.cancelLabel,
            saving: _saving,
            onSave: _submit,
            onCancel: widget.onClose,
            leading: reset,
          ),
        ] else if (reset != null)
          Align(alignment: AlignmentDirectional.centerStart, child: reset),
      ],
    );
    return LocalEscapeGuard(
      canHandle: () => true,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handleKey,
        child: title == null
            ? content
            : PopScope(
                canPop: !_saving,
                child: FluxAlertDialog(
                  title: Text(title),
                  scrollable: true,
                  content: content,
                  actions: [
                    FluxDialogAction.cancel(
                      child: FluxButton(
                        variant: FluxButtonVariant.plain,
                        onPressed: _saving ? null : widget.onClose,
                        child: Text(widget.cancelLabel),
                      ),
                    ),
                    FluxButton(
                      onPressed: _saving ? null : _submit,
                      child: _SaveLabel(widget.saveLabel, _saving),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
