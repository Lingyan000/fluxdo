import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart' show AppEmptyIcon;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/search_query.dart';

/// 整页搜索无匹配项时只给出一个下一步。清空关键词由输入框负责。
class SearchNoResults extends StatelessWidget {
  const SearchNoResults({
    super.key,
    required this.query,
    this.onClearFilters,
    this.waitingForAi = false,
  });

  final String query;
  final VoidCallback? onClearFilters;
  final bool waitingForAi;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget? action;
    if (waitingForAi) {
      final theme = FluxTheme.of(context);
      action = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FluxSpinner(size: 16, color: theme.colorScheme.tertiary),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              l10n.search_aiSearching,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      );
    } else if (onClearFilters != null) {
      action = FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: onClearFilters,
        child: Text(
          SearchQuery(query).hasKeyword
              ? l10n.search_clearFiltersKeepQuery
              : l10n.search_clearAll,
        ),
      );
    }
    return FluxEmptyState(
      icon: AppEmptyIcon(AppIcons.searchEmpty),
      title: l10n.search_noResults,
      message: action == null ? l10n.search_tryOtherKeywords : null,
      action: action,
    );
  }
}
