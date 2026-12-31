import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../services/preloaded_data_service.dart';
import '../../utils/search_query.dart';
import '../common/inline_retry_action.dart';

/// 搜索工具栏和筛选面板共用站点能力与条件列表，选择后的去向由入口决定。
class SearchTipsList extends StatelessWidget {
  const SearchTipsList({super.key, required this.onPick});

  final ValueChanged<SearchOperator> onPick;

  @override
  Widget build(BuildContext context) {
    final settings = PreloadedDataService().siteSettingsSync;
    final l10n = context.l10n;
    return SearchOptions(
      options: {
        if (settings?['enable_mentions'] != false)
          SearchOperator.author.prefix: l10n.search_byAuthor,
        SearchOperator.category.prefix: l10n.search_byCategory,
        if (settings?['tagging_enabled'] != false)
          SearchOperator.tag.prefix: l10n.search_byTag,
        SearchOperator.scope.prefix: l10n.search_byScope,
        SearchOperator.status.prefix: l10n.search_chooseStatus,
        SearchOperator.order.prefix: l10n.search_chooseOrder,
      },
      shrinkWrap: true,
      onPick: (prefix) => onPick(SearchOperator.of(prefix)!),
    );
  }
}

/// 一行只保留可读名称和即将填入的条件，分类和标签使用类型区分同名项。
class SearchOptions extends StatelessWidget {
  const SearchOptions({
    super.key,
    required this.options,
    required this.onPick,
    this.shrinkWrap = false,
    this.message,
    this.onRetry,
  });

  final Map<String, String> options;
  final bool shrinkWrap;
  final ValueChanged<String> onPick;
  final String? message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final entries = options.entries.toList(growable: false);
    return ListView.builder(
      primary: false,
      shrinkWrap: shrinkWrap,
      padding: shrinkWrap
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(20, 0, 20, 16),
      itemCount: message == null ? entries.length : 1,
      itemBuilder: (context, index) {
        if (message != null) {
          if (onRetry case final retry?) {
            return Align(
              alignment: AlignmentDirectional.centerStart,
              child: InlineRetryAction(onRetry: retry),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(message!, style: secondary),
          );
        }
        final entry = entries[index];
        final key = entry.key;
        final icon = switch (shrinkWrap ? null : SearchOperator.of(key)) {
          SearchOperator.category => AppIcons.folder,
          SearchOperator.tag => AppIcons.hash,
          _ => null,
        };
        return FluxPressable(
          onTap: () => onPick(key),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                if (icon != null) ...[
                  AppIcon(
                    icon,
                    size: 19,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  flex: 3,
                  child: Text(
                    entry.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  flex: 2,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: secondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
