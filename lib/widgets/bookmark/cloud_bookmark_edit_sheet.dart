import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show UiShapesContext;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../common/app_bottom_sheet.dart';

/// 云端书签编辑 / 单独保存弹窗的返回结果。
class CloudBookmarkEditResult {
  const CloudBookmarkEditResult({
    this.category,
    required this.tags,
    required this.note,
    required this.alsoSyncContent,
    this.deleted = false,
  });

  final String? category;
  final List<String> tags;
  final String note;
  final bool alsoSyncContent;
  final bool deleted;
}

/// 弹出云端书签「单独保存 / 编辑元数据」底部表单。
Future<CloudBookmarkEditResult?> showCloudBookmarkEditSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String title,
  String? initialCategory,
  List<String> initialTags = const [],
  String initialNote = '',
  bool showContentSyncToggle = false,
  bool initialSyncContent = true,
  bool allowDelete = false,
}) {
  final facets = ref.read(cloudBookmarkFacetsProvider);
  return AppBottomSheet.show<CloudBookmarkEditResult>(
    context: context,
    style: FluxSheetVariant.card,
    title: allowDelete
        ? context.l10n.cloudBookmark_editCloudBookmark
        : context.l10n.bookmarkSync_saveToLocal,
    builder: (ctx) => _CloudBookmarkEditBody(
      topicTitle: title,
      suggestedCategories: facets.sortedCategories,
      suggestedTags: facets.sortedTags,
      initialCategory: initialCategory,
      initialTags: initialTags,
      initialNote: initialNote,
      showContentSyncToggle: showContentSyncToggle,
      initialSyncContent: initialSyncContent,
      allowDelete: allowDelete,
    ),
  );
}

class _CloudBookmarkEditBody extends StatefulWidget {
  const _CloudBookmarkEditBody({
    required this.topicTitle,
    required this.suggestedCategories,
    required this.suggestedTags,
    this.initialCategory,
    required this.initialTags,
    required this.initialNote,
    required this.showContentSyncToggle,
    required this.initialSyncContent,
    required this.allowDelete,
  });

  final String topicTitle;
  final List<String> suggestedCategories;
  final List<String> suggestedTags;
  final String? initialCategory;
  final List<String> initialTags;
  final String initialNote;
  final bool showContentSyncToggle;
  final bool initialSyncContent;
  final bool allowDelete;

  @override
  State<_CloudBookmarkEditBody> createState() => _CloudBookmarkEditBodyState();
}

class _CloudBookmarkEditBodyState extends State<_CloudBookmarkEditBody> {
  late final TextEditingController _categoryController;
  late final TextEditingController _tagInputController;
  late final TextEditingController _noteController;
  late final List<String> _tags;
  late bool _alsoSyncContent;

  @override
  void initState() {
    super.initState();
    _categoryController = TextEditingController(
      text: widget.initialCategory ?? '',
    );
    _tagInputController = TextEditingController();
    _noteController = TextEditingController(text: widget.initialNote);
    _tags = List<String>.from(widget.initialTags);
    _alsoSyncContent = widget.initialSyncContent;
  }

  @override
  void dispose() {
    _categoryController.dispose();
    _tagInputController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _addTag(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return;
    if (!_tags.contains(t)) {
      setState(() => _tags.add(t));
    }
    _tagInputController.clear();
  }

  void _submit() {
    // 若标签输入框有未回车的文字，一并收进来
    final pendingTag = _tagInputController.text.trim();
    if (pendingTag.isNotEmpty && !_tags.contains(pendingTag)) {
      _tags.add(pendingTag);
    }
    final cat = _categoryController.text.trim();
    Navigator.of(context).pop(
      CloudBookmarkEditResult(
        category: cat.isEmpty ? null : cat,
        tags: List.unmodifiable(_tags),
        note: _noteController.text.trim(),
        alsoSyncContent: _alsoSyncContent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final quickTags = widget.suggestedTags
        .where((t) => !_tags.contains(t))
        .take(12)
        .toList();

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.topicTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),

          // 我的分类
          FluxTextField(
            controller: _categoryController,
            decoration: FluxInputDecoration(
              floatingLabelBehavior: FluxLabelBehavior.inside,
              labelText: context.l10n.cloudBookmark_categoryLabel,
              hintText: context.l10n.cloudBookmark_categoryHint,
              prefixIcon: AppIcon(AppIcons.folder, size: 18),
            ),
          ),
          if (widget.suggestedCategories.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final cat in widget.suggestedCategories.take(10))
                  FluxChoiceChip(
                    label: Text(cat),
                    selected: _categoryController.text.trim() == cat,
                    onSelected: (_) => setState(() {
                      _categoryController.text = cat;
                    }),
                  ),
              ],
            ),
          ],

          const SizedBox(height: 14),

          // 我的标签
          FluxTextField(
            controller: _tagInputController,
            textInputAction: TextInputAction.done,
            onSubmitted: _addTag,
            decoration: FluxInputDecoration(
              labelText: context.l10n.cloudBookmark_tagsLabel,
              hintText: context.l10n.cloudBookmark_tagsHint,
              prefixIcon: AppIcon(AppIcons.tag, size: 18),
              suffixIcon: FluxIconButton(
                icon: AppIcon(AppIcons.add, size: 20),
                onPressed: () => _addTag(_tagInputController.text),
              ),
            ),
          ),
          if (_tags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in _tags)
                  FluxInputChip(
                    label: Text(tag),
                    onDeleted: () => setState(() => _tags.remove(tag)),
                  ),
              ],
            ),
          ],
          if (quickTags.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in quickTags)
                  FluxActionChip(
                    avatar: AppIcon(AppIcons.add, size: 14),
                    label: Text(tag),
                    onPressed: () => _addTag(tag),
                  ),
              ],
            ),
          ],

          const SizedBox(height: 14),

          // 备注
          FluxTextField(
            controller: _noteController,
            minLines: 2,
            maxLines: 4,
            decoration: FluxInputDecoration(
              labelText: context.l10n.cloudBookmark_noteLabel,
              hintText: context.l10n.cloudBookmark_noteHint,
              alignLabelWithHint: true,
            ),
          ),

          if (widget.showContentSyncToggle) ...[
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: context.shapes.borderRadius(12),
              ),
              child: FluxSwitchRow(
                title: Text(context.l10n.cloudBookmark_alsoSyncContent),
                value: _alsoSyncContent,
                onChanged: (v) => setState(() => _alsoSyncContent = v),
              ),
            ),
          ],

          const SizedBox(height: 18),
          Row(
            children: [
              if (widget.allowDelete)
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () {
                    Navigator.of(context).pop(
                      const CloudBookmarkEditResult(
                        tags: [],
                        note: '',
                        alsoSyncContent: false,
                        deleted: true,
                      ),
                    );
                  },
                  icon: AppIcon(
                    AppIcons.trash,
                    size: 18,
                    color: theme.colorScheme.error,
                  ),
                  child: Text(
                    context.l10n.common_delete,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const Spacer(),
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.l10n.common_cancel),
              ),
              const SizedBox(width: 8),
              FluxButton(
                onPressed: _submit,
                child: Text(context.l10n.common_save),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
