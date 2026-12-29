import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import 'bookmark_name_autocomplete_field.dart';

class BookmarkNameEditor extends StatefulWidget {
  const BookmarkNameEditor({
    super.key,
    required this.controller,
    required this.suggestions,
    this.onSave,
    this.onCancel,
    this.isSaving = false,
  });

  final TextEditingController controller;
  final Iterable<String> suggestions;
  final Future<void> Function(String? value)? onSave;
  final VoidCallback? onCancel;
  final bool isSaving;

  bool get showInlineSaveButton => onSave != null;

  @override
  State<BookmarkNameEditor> createState() => _BookmarkNameEditorState();
}

class _BookmarkNameEditorState extends State<BookmarkNameEditor> {
  static const double _compactLayoutWidth = 420;

  Future<void> _save() async {
    final save = widget.onSave;
    if (save == null || widget.isSaving) {
      return;
    }
    final value = widget.controller.text.trim();
    await save(value.isEmpty ? null : value);
  }

  @override
  Widget build(BuildContext context) {
    final field = BookmarkNameAutocompleteField(
      controller: widget.controller,
      suggestions: widget.suggestions,
      labelText: context.l10n.bookmark_nameLabel,
      onInlineSubmit: widget.onCancel != null ? _save : null,
      enabled: !widget.isSaving,
    );

    if (!widget.showInlineSaveButton) {
      return field;
    }

    if (widget.onCancel case final cancel?) {
      final actions = FluxInlineEditActions(
        saveLabel: context.l10n.common_save,
        cancelLabel: context.l10n.common_cancel,
        saving: widget.isSaving,
        onSave: _save,
        onCancel: cancel,
      );
      return LocalEscapeGuard(
        canHandle: () => true,
        child: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
          },
          // 补全浮层先消费 DismissIntent，已收起时才传到这一层。
          child: Actions(
            actions: {
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) {
                  if (!widget.isSaving) cancel();
                  return null;
                },
              ),
            },
            child: LayoutBuilder(
              builder: (context, constraints) {
                final narrow =
                    constraints.maxWidth <
                    _compactLayoutWidth *
                        MediaQuery.textScalerOf(context).scale(14) /
                        14;
                return Flex(
                  direction: narrow ? Axis.vertical : Axis.horizontal,
                  mainAxisSize: MainAxisSize.min,
                  spacing: FluxSpacing.small,
                  children: [
                    if (narrow) field else Expanded(child: field),
                    actions,
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactLayout = constraints.maxWidth < _compactLayoutWidth;
        final saveButton = SizedBox(
          width: compactLayout ? double.infinity : null,
          child: FluxButton(
            onPressed: widget.isSaving ? null : _save,
            child: widget.isSaving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: FluxCircularProgress(
                      size: 36,
                      strokeWidth: 2,
                      color: FluxSwatches.white,
                    ),
                  )
                : Text(context.l10n.common_save),
          ),
        );

        return compactLayout
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [field, const SizedBox(height: 12), saveButton],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: field),
                  const SizedBox(width: 12),
                  saveButton,
                ],
              );
      },
    );
  }
}
