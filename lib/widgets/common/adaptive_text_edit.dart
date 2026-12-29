import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';

/// 单项编辑保留入口所在的位置，手机沿用轻量对话框。
/// [builder] 在桌面编辑期间收到输入区，宿主用它替换触发项并保留行外壳。
class AdaptiveTextEdit extends StatefulWidget {
  const AdaptiveTextEdit({
    super.key,
    required this.label,
    required this.initialValue,
    required this.onSave,
    required this.builder,
    this.dialogTitle,
    this.dialogLabel,
    this.hintText,
    this.helperText,
    this.validator,
    this.maxLength,
    this.keyboardType,
    this.resetLabel,
    this.resetValue = '',
    this.failureMessage,
    this.padding = EdgeInsets.zero,
    this.onSaved,
  });

  final String label;
  final String initialValue;
  final Future<bool> Function(String value) onSave;
  final Widget Function(VoidCallback edit, Widget? editor) builder;
  final String? dialogTitle;
  final String? dialogLabel;
  final String? hintText;
  final String? helperText;
  final String? Function(String value)? validator;
  final int? maxLength;
  final TextInputType? keyboardType;
  final String? resetLabel;
  final String resetValue;
  final String? failureMessage;
  final EdgeInsetsGeometry padding;

  /// 仅在提交成功、编辑层收起后触发，适合继续关闭外层选择器。
  final ValueChanged<String>? onSaved;

  @override
  State<AdaptiveTextEdit> createState() => _AdaptiveTextEditState();
}

class _AdaptiveTextEditState extends State<AdaptiveTextEdit>
    with AutomaticKeepAliveClientMixin {
  bool _editing = false;
  bool _dialogOpen = false;
  String? _saved;

  @override
  bool get wantKeepAlive => _editing || _dialogOpen;

  Future<void> _open() async {
    if (!mounted || _editing || _dialogOpen) return;
    _saved = null;
    if (FluxAdaptive.of(context).platform.isDesktopPlatform) {
      setState(() => _editing = true);
      updateKeepAlive();
      return;
    }
    // 弹框位于独立路由，输入法或窗口尺寸变化可能重建弹框及其下方的列表。
    final config = widget;
    _dialogOpen = true;
    updateKeepAlive();
    try {
      final value = await showAppDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => _editor(
          ctx,
          config,
          dialogTitle: config.dialogTitle ?? config.label,
          onClose: () => Navigator.of(ctx).pop(_saved),
        ),
      );
      if (mounted && value != null) widget.onSaved?.call(value);
    } finally {
      _dialogOpen = false;
      if (mounted) updateKeepAlive();
    }
  }

  void _finish() {
    final value = _saved;
    setState(() => _editing = false);
    updateKeepAlive();
    if (value != null) widget.onSaved?.call(value);
  }

  Widget _editor(
    BuildContext context,
    AdaptiveTextEdit config, {
    String? dialogTitle,
    required VoidCallback onClose,
  }) {
    final l10n = context.l10n;
    final label = dialogTitle == null
        ? config.label
        : config.dialogLabel ?? config.label;
    return FluxInlineTextEditor(
      dialogTitle: dialogTitle,
      label: label == dialogTitle ? '' : label,
      initialValue: config.initialValue,
      hintText: config.hintText,
      helperText: config.helperText,
      maxLength: config.maxLength,
      keyboardType: config.keyboardType,
      resetLabel: config.resetLabel,
      resetValue: config.resetValue,
      validator: config.validator,
      saveLabel: dialogTitle == null ? l10n.common_save : l10n.common_confirm,
      cancelLabel: l10n.common_cancel,
      failureMessage: config.failureMessage ?? l10n.settings_saveFailed,
      onSave: (value) async {
        if (!mounted || !await config.onSave(value)) return false;
        _saved = value;
        return true;
      },
      onClose: onClose,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.builder(
      _open,
      _editing
          ? Padding(
              padding: widget.padding,
              child: _editor(context, widget, onClose: _finish),
            )
          : null,
    );
  }
}
