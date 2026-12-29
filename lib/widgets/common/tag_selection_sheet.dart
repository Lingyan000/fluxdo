import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../services/discourse/discourse_service.dart';
import 'tag_selection_view.dart';
import 'topic_selection_sheet.dart';

/// 独立标签面板，提交后将草稿交还打开面板的页面。
class TagSelectionSheet extends StatelessWidget {
  const TagSelectionSheet({
    super.key,
    this.title,
    this.categoryId,
    required this.availableTags,
    required this.selectedTags,
    this.maxTags = 5,
    this.minTags = 0,
    this.filterForInput = false,
  });

  final String? title;
  final int? categoryId;
  final List<String> availableTags;
  final List<String> selectedTags;
  final int maxTags;
  final int minTags;
  final bool filterForInput;

  @override
  Widget build(BuildContext context) => TopicSelectionSheet<String>(
    title: title ?? context.l10n.search_chooseTag,
    initial: selectedTags,
    builder: (scroll, draft, change) => TagSelectionView(
      searchTags: DiscourseService().searchTags,
      scrollController: scroll,
      categoryId: categoryId,
      availableTags: availableTags,
      selectedTags: draft,
      maxTags: maxTags,
      minTags: minTags,
      filterForInput: filterForInput,
      onChanged: change,
    ),
  );
}
