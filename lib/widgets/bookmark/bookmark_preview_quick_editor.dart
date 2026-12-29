import 'package:flutter/widgets.dart';

import 'bookmark_name_edit_panel.dart';

class BookmarkPreviewQuickEditor extends StatefulWidget {
  const BookmarkPreviewQuickEditor({
    super.key,
    required this.onSave,
    this.initialName,
    this.suggestions = const <String>[],
    this.suggestionsLoader,
    this.closeInline,
  });

  final String? initialName;
  final List<String> suggestions;
  final Future<List<String>> Function()? suggestionsLoader;
  final Future<bool> Function(String? value) onSave;

  /// 在列表内使用时只收起当前行，不关闭所在路由。
  final VoidCallback? closeInline;

  @override
  State<BookmarkPreviewQuickEditor> createState() =>
      _BookmarkPreviewQuickEditorState();
}

class _BookmarkPreviewQuickEditorState
    extends State<BookmarkPreviewQuickEditor> {
  late final TextEditingController _controller;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName ?? '');
    if (widget.closeInline != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save(String? value) async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      final saved = await widget.onSave(value);
      if (saved && mounted) {
        if (widget.closeInline case final close?) {
          close();
        } else {
          Navigator.maybePop(context);
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BookmarkNameEditPanel(
      controller: _controller,
      initialSuggestions: widget.suggestions,
      suggestionsLoader: widget.suggestionsLoader,
      isSaving: _isSaving,
      onSave: _save,
      onCancel: widget.closeInline,
    );
  }
}
