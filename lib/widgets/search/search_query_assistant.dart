import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../constants.dart';
import '../../l10n/s.dart';
import '../../models/mention_user.dart';
import '../../models/search_filter.dart';
import '../../models/search_result.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/preferences_provider.dart';
import '../../services/preloaded_data_service.dart';
import '../../utils/blocked_user_filter.dart';
import '../../utils/search_query.dart';
import '../common/app_bottom_sheet.dart';
import 'search_list_row.dart';
import 'search_suggestions.dart';

extension _SearchOperatorHint on SearchOperator {
  String hint(BuildContext context) {
    final l10n = context.l10n;
    return switch (this) {
      SearchOperator.author => l10n.mention_searchHint,
      SearchOperator.category =>
        PreloadedDataService().siteSettingsSync?['tagging_enabled'] == false
            ? l10n.search_category
            : l10n.search_chooseCategoryOrTag,
      SearchOperator.tag => l10n.search_chooseTag,
      SearchOperator.scope => l10n.search_chooseScope,
      SearchOperator.status => l10n.search_chooseStatus,
      SearchOperator.order => l10n.search_chooseOrder,
    };
  }
}

/// 仅对显式条件补全。切换输入词时停止监听旧请求，迟到的响应不能替换当前候选。
final _authors = FutureProvider.autoDispose.family<List<MentionUser>, String>((
  ref,
  term,
) async {
  await Future<void>.delayed(const Duration(milliseconds: 250));
  if (!ref.mounted) return [];
  final result = await ref
      .read(discourseServiceProvider)
      .searchUsers(term: term, includeGroups: false, throwOnError: true);
  return result.users;
}, retry: (_, _) => null);

final _tags = FutureProvider.autoDispose.family<List<String>, String>((
  ref,
  term,
) async {
  await Future<void>.delayed(const Duration(milliseconds: 250));
  if (!ref.mounted) return [];
  final result = await ref
      .read(discourseServiceProvider)
      .searchTags(query: term, limit: 8, silent: true);
  return result.tagNames;
}, retry: (_, _) => null);

/// 输入时固定底部快捷操作，提交后切回排序栏，保留原结果列表的位置。
class SearchQueryAssistant extends StatelessWidget {
  const SearchQueryAssistant({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.currentQuery,
    required this.isDirectLink,
    required this.historyItem,
    required this.onOpenUser,
    required this.leading,
    required this.child,
    required this.onSearch,
    required this.onFilter,
    required this.filterCount,
    required this.titleOnly,
    this.filters,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String? currentQuery;
  final bool Function(String) isDirectLink;
  final Widget Function(String) historyItem;
  final ValueChanged<SearchUser> onOpenUser;
  final Widget? leading;
  final Widget child;
  final ValueChanged<String> onSearch;
  final Future<bool> Function() onFilter;
  final int filterCount;
  final bool titleOnly;
  final Widget? filters;

  @override
  Widget build(BuildContext context) {
    final settings = PreloadedDataService().siteSettingsSync;
    final authorsEnabled = settings?['enable_mentions'] != false;
    final tagsEnabled = settings?['tagging_enabled'] != false;
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      child: child,
      builder: (context, child) {
        final value = controller.value;
        final draft = value.text.trim();
        final changed = draft.isNotEmpty && draft != currentQuery;
        final editing = currentQuery == null || changed;
        final isLink = changed && isDirectLink(draft);
        final token = changed && focusNode.hasFocus && !isLink
            ? SearchToken.atCursor(value)
            : null;
        final suggesting =
            token != null &&
            (authorsEnabled || token.op != SearchOperator.author) &&
            (tagsEnabled || token.op != SearchOperator.tag);
        final parsed = SearchQuery(draft);
        final needsKeyword =
            !isLink &&
            ((changed &&
                    (parsed.needsKeyword || parsed.incompleteOffset != null)) ||
                (titleOnly && !parsed.hasKeyword));

        void edit(TextEditingValue next) {
          if (controller.text != value.text) return;
          controller.value = next;
          focusNode.requestFocus();
        }

        void insert(SearchOperator op) => edit(SearchToken.insert(value, op));

        Future<void> showTips({bool? restoreFocus}) async {
          final resume = restoreFocus ?? focusNode.hasFocus;
          focusNode.unfocus();
          final picked = await AppBottomSheet.show<SearchOperator>(
            context: context,
            title: l10n.search_tips,
            builder: (sheet) => _SearchOptions(
              options: {
                if (authorsEnabled)
                  SearchOperator.author.prefix: l10n.search_byAuthor,
                SearchOperator.category.prefix: l10n.search_byCategory,
                if (tagsEnabled) SearchOperator.tag.prefix: l10n.search_byTag,
                SearchOperator.scope.prefix: l10n.search_byScope,
                SearchOperator.status.prefix: l10n.search_chooseStatus,
                SearchOperator.order.prefix: l10n.search_chooseOrder,
              },
              shrinkWrap: true,
              onPick: (prefix) =>
                  Navigator.pop(sheet, SearchOperator.of(prefix)),
            ),
          );
          if (!context.mounted) return;
          if (picked != null) {
            insert(picked);
          } else if (resume) {
            focusNode.requestFocus();
          }
        }

        Future<void> openFilter() async {
          final resume = focusNode.hasFocus;
          final tips = await onFilter();
          if (context.mounted && tips) await showTips(restoreFocus: resume);
        }

        final keyboard = MediaQuery.viewInsetsOf(context).bottom;
        return Padding(
          // 结果页原有列表已预留键盘空间。编辑时仅在操作区下方避让一次。
          padding: EdgeInsets.only(bottom: editing ? keyboard : 0),
          child: Column(
            children: [
              if (!editing)
                TextFieldTapRegion(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        Expanded(child: leading!),
                        _FilterButton(
                          onPressed: openFilter,
                          count: filterCount,
                        ),
                      ],
                    ),
                  ),
                ),
              ?filters,
              Expanded(
                // 搜索操作在列表上下切换时保留原有结果的滚动位置。
                key: const ValueKey('search_content'),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Offstage(
                      offstage: changed || (editing && needsKeyword),
                      child: child,
                    ),
                    if (suggesting)
                      TextFieldTapRegion(
                        child: _Suggestions(
                          key: ValueKey((token.op, token.term)),
                          token: token,
                          tagsEnabled: tagsEnabled,
                          onPick: (query) =>
                              edit(token.complete(value.text, query)),
                        ),
                      )
                    else if (editing && needsKeyword)
                      Align(
                        alignment: AlignmentDirectional.topStart,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: SearchSectionTitle(l10n.search_enterKeyword),
                        ),
                      )
                    else if (changed)
                      SearchSuggestionsList(
                        query: parsed,
                        allowRemote:
                            !isLink &&
                            value.composing.isCollapsed &&
                            token == null,
                        historyItem: historyItem,
                        onOpenUser: onOpenUser,
                        onSearch: () => onSearch(value.text),
                      ),
                  ],
                ),
              ),
              if (editing)
                _SearchActions(
                  active: token?.op,
                  onAuthor: authorsEnabled
                      ? () => insert(SearchOperator.author)
                      : null,
                  onCategory: () => insert(SearchOperator.category),
                  onFilter: openFilter,
                  onTips: showTips,
                  hasFilters: filters != null,
                  canSubmit: !needsKeyword,
                  hasQuery: draft.isNotEmpty,
                  isLink: isLink,
                  onSearch: () => onSearch(value.text),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SearchActions extends StatelessWidget {
  const _SearchActions({
    required this.active,
    required this.onAuthor,
    required this.onCategory,
    required this.onFilter,
    required this.onTips,
    required this.onSearch,
    required this.hasFilters,
    required this.hasQuery,
    required this.canSubmit,
    required this.isLink,
  });

  final SearchOperator? active;
  final VoidCallback? onAuthor;
  final VoidCallback onCategory;
  final VoidCallback onFilter;
  final VoidCallback onTips;
  final VoidCallback onSearch;
  final bool hasFilters;
  final bool hasQuery;
  final bool canSubmit;
  final bool isLink;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final colors = theme.colorScheme;
    final actions = [
      if (onAuthor != null)
        (
          icon: Symbols.alternate_email_rounded,
          label: l10n.search_author,
          tooltip: l10n.search_byAuthor,
          tap: onAuthor!,
          selected: active == SearchOperator.author,
        ),
      (
        icon: Symbols.tag_rounded,
        label: l10n.search_category,
        tooltip: l10n.search_byCategory,
        tap: onCategory,
        selected: active == SearchOperator.category,
      ),
      (
        icon: Symbols.tune_rounded,
        label: l10n.common_filter,
        tooltip: l10n.search_advancedSearch,
        tap: onFilter,
        selected: hasFilters,
      ),
    ];
    final style = theme.textTheme.labelLarge;
    // 与短按钮共享排版参数，按最长的本地化标签决定是否统一收起文字。
    const iconSize = 18.0;
    const gap = 5.0;
    const inset = 8.0;
    final labelWidth = TextPainter.computeWidth(
      text: TextSpan(
        text: actions.map((a) => a.label).join('\n'),
        style: style,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final actionWidth = 2 * inset + iconSize + gap + labelWidth.ceil();
    return TextFieldTapRegion(
      child: SafeArea(
        top: false,
        child: Container(
          key: const ValueKey('search_actions'),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: colors.outlineVariant.withValues(alpha: 0.65),
              ),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          child: Row(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact =
                        constraints.maxWidth < actions.length * actionWidth;
                    return Row(
                      children: [
                        for (final action in actions)
                          Flexible(
                            child: Tooltip(
                              message: action.tooltip,
                              child: TextButton(
                                style: TextButton.styleFrom(
                                  textStyle: style,
                                  minimumSize: const Size(48, 48),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: inset,
                                  ),
                                  foregroundColor: action.selected
                                      ? context.emphasis.selected
                                      : colors.onSurfaceVariant,
                                ),
                                onPressed: action.tap,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      action.icon,
                                      size: compact ? 20 : iconSize,
                                    ),
                                    if (!compact) ...[
                                      const SizedBox(width: gap),
                                      Text(action.label, maxLines: 1),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              if (hasQuery || hasFilters)
                Tooltip(
                  message: isLink
                      ? l10n.search_openLink
                      : l10n.search_searchTopics,
                  child: FilledButton(
                    onPressed: canSubmit ? onSearch : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(68, 38),
                      padding: const EdgeInsets.symmetric(horizontal: 17),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(24),
                      ),
                    ),
                    child: Text(
                      isLink ? l10n.search_openLink : l10n.common_search,
                    ),
                  ),
                )
              else
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onSurfaceVariant,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    textStyle: theme.textTheme.labelMedium?.copyWith(
                      fontSize: 13,
                    ),
                  ),
                  onPressed: onTips,
                  child: Text(l10n.search_tips),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterButton extends StatelessWidget {
  const _FilterButton({required this.onPressed, required this.count});

  final VoidCallback onPressed;
  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final compact =
        MediaQuery.textScalerOf(context).scale(350) >
        MediaQuery.sizeOf(context).width;
    return Tooltip(
      message: context.l10n.search_advancedSearch,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 48),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Symbols.tune_rounded, size: 18),
            if (!compact) ...[
              const SizedBox(width: 6),
              Text(context.l10n.common_filter),
            ],
            if (count > 1 || (compact && count > 0)) ...[
              const SizedBox(width: 6),
              Badge.count(
                count: count,
                backgroundColor: colors.primary,
                textColor: colors.onPrimary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Suggestions extends ConsumerWidget {
  const _Suggestions({
    super.key,
    required this.token,
    required this.tagsEnabled,
    required this.onPick,
  });

  final SearchToken token;
  final bool tagsEnabled;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final term = token.term.toLowerCase();
    final currentUser = ref.watch(
      currentUserProvider.select((user) => user.value),
    );
    final options = <String, String>{};
    final authors = <String, SearchUserSuggestion>{};
    var loading = false;
    var failed = false;

    bool matches(String query, String label) =>
        query.substring(token.op.prefix.length).startsWith(term) ||
        label.toLowerCase().contains(term);

    void add(String query, String label) {
      if (matches(query, label)) options[query] = label;
    }

    switch (token.op) {
      case SearchOperator.author:
        if (currentUser != null && matches('@me', l10n.search_myPosts)) {
          authors['@me'] = SearchUserSuggestion(
            username: currentUser.username,
            name: l10n.search_myPosts,
            completion: '@me',
            imageUrl: currentUser.getAvatarUrl(
              size: SearchUserSuggestion.imageSize,
            ),
            onTap: () => onPick('@me'),
          );
        }
        if (term.isNotEmpty) {
          final users = ref.watch(_authors(term));
          loading = users.isLoading;
          failed = users.hasError;
          final blocked = ref.watch(
            preferencesProvider.select((p) => p.normalizedBlockedUsernames),
          );
          for (final user in users.value ?? const <MentionUser>[]) {
            if (BlockedUserFilter.isBlockedUsername(user.username, blocked)) {
              continue;
            }
            final key = '@${user.username}';
            authors[key] = SearchUserSuggestion(
              username: user.username,
              name: user.name,
              completion: key,
              imageUrl: user.getAvatarUrl(
                AppConstants.baseUrl,
                size: SearchUserSuggestion.imageSize,
              ),
              onTap: () => onPick(key),
            );
          }
        }
      case SearchOperator.category:
      case SearchOperator.tag:
        if (token.op == SearchOperator.category) {
          final categories = ref.watch(categoryMapProvider);
          loading = categories.isLoading;
          failed = categories.hasError;
          final map = categories.value;
          if (map != null) {
            for (final category in map.values) {
              final parent = map[category.parentCategoryId];
              final slug = parent == null
                  ? category.slug
                  : '${parent.slug}:${category.slug}';
              if (slug.toLowerCase().contains(term) ||
                  category.name.toLowerCase().contains(term)) {
                options['#$slug'] = category.name;
              }
            }
          }
        }
        if (tagsEnabled) {
          final tags = ref.watch(tagsProvider);
          loading |= tags.isLoading;
          failed |= tags.hasError;
          final names = <String>{
            for (final tag in tags.value ?? const <String>[])
              if (tag.toLowerCase().contains(term)) tag,
          };
          if (term.isNotEmpty) {
            final results = ref.watch(_tags(term));
            loading |= results.isLoading;
            failed |= results.hasError;
            names.addAll(results.value ?? const <String>[]);
          }
          for (final tag in names) {
            options['tags:$tag'] = tag;
          }
        }
      case SearchOperator.scope:
        add('in:title', l10n.search_titleOnly);
        add('in:first', l10n.search_firstOnly);
        add('in:replies', l10n.search_repliesOnly);
        if (currentUser != null) {
          for (final scope in SearchInType.values) {
            add('in:${scope.value}', scope.label);
          }
        }
      case SearchOperator.status:
        for (final status in SearchStatus.values) {
          add('status:${status.value}', status.label);
        }
      case SearchOperator.order:
        for (final order in SearchSortOrder.values) {
          if (order.value != null) add('order:${order.value}', order.label);
        }
    }

    final message = options.isNotEmpty || authors.isNotEmpty || loading
        ? null
        : failed
        ? l10n.search_suggestionsFailed
        : term.isNotEmpty
        ? l10n.search_noSuggestions
        : null;
    final title = token.op == SearchOperator.author && term.isNotEmpty
        ? l10n.search_chooseAuthor
        : token.op.hint(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: SearchSectionTitle(title),
        ),
        Expanded(
          child: authors.isNotEmpty
              ? ListView(
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  children: authors.values.toList(growable: false),
                )
              : _SearchOptions(
                  options: options,
                  message: message,
                  onPick: onPick,
                ),
        ),
      ],
    );
  }
}

/// 一行只保留可读名称和即将填入的条件；分类和标签使用类型区分同名项。
class _SearchOptions extends StatelessWidget {
  const _SearchOptions({
    required this.options,
    required this.onPick,
    this.shrinkWrap = false,
    this.message,
  });

  final Map<String, String> options;
  final bool shrinkWrap;
  final ValueChanged<String> onPick;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(message!, style: secondary),
          );
        }
        final entry = entries[index];
        final key = entry.key;
        final icon = switch (shrinkWrap ? null : SearchOperator.of(key)) {
          SearchOperator.category => Symbols.folder_rounded,
          SearchOperator.tag => Symbols.tag_rounded,
          _ => null,
        };
        return InkWell(
          onTap: () => onPick(key),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                if (icon != null) ...[
                  Icon(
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
