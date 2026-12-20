import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../models/search_result.dart';
import '../../pages/group_page.dart';
import '../../pages/tag_topics_page.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/preferences_provider.dart';
import '../../services/preloaded_data_service.dart';
import '../../utils/blocked_user_filter.dart';
import '../../utils/category_navigation.dart';
import '../../utils/search_query.dart';
import '../common/smart_avatar.dart';
import 'search_list_row.dart';

/// 只订阅当前草稿。更换关键词、提交或离开页面后不再接收旧建议。
final _suggestions = FutureProvider.autoDispose
    .family<SearchSuggestions, String>((ref, term) async {
      ref.watch(currentUserProvider.select((user) => user.value?.username));
      final delay = Completer<void>();
      final timer = Timer(const Duration(milliseconds: 400), delay.complete);
      ref.onDispose(() {
        timer.cancel();
        if (!delay.isCompleted) delay.complete();
      });
      await delay.future;
      if (!ref.mounted) return const SearchSuggestions();
      final token = CancelToken();
      ref.onDispose(token.cancel);
      return ref
          .read(discourseServiceProvider)
          .searchSuggestions(query: term, cancelToken: token);
    }, retry: (_, _) => null);

/// 搜索框下方的直达列表。历史固定在前，网络返回后只在下方追加。
class SearchSuggestionsList extends ConsumerWidget {
  const SearchSuggestionsList({
    super.key,
    required this.query,
    required this.allowRemote,
    required this.historyItem,
    required this.onOpenUser,
    required this.onSearch,
  });

  final SearchQuery query;
  final bool allowRemote;
  final Widget Function(String) historyItem;
  final ValueChanged<SearchUser> onOpenUser;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final term = query.text;
    final draft = term.toLowerCase();
    final history = ref.watch(recentSearchesProvider.select((s) => s.items));
    final matches = history
        .where((item) {
          final keyword = SearchQuery(item).withoutOrder.toLowerCase();
          return keyword != draft && keyword.contains(draft);
        })
        .take(2);
    final settings = PreloadedDataService().siteSettingsSync;
    final minLength = settings?['min_search_term_length'] as int? ?? 1;
    final canSuggest =
        allowRemote &&
        query.hasKeyword &&
        term.runes.length >= minLength &&
        (ModalRoute.isCurrentOf(context) ?? true);
    final result = canSuggest ? ref.watch(_suggestions(term)) : null;
    final suggestions = result?.value;
    final rows = [
      for (final item in matches) historyItem(item),
      if (suggestions != null)
        ..._destinations(
          context,
          ref,
          suggestions,
          settings?['tagging_enabled'] != false,
        ),
    ];
    return ListView(
      key: ValueKey(term),
      primary: false,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      children: [
        ...rows,
        if (rows.isEmpty && allowRemote && result?.isLoading != true)
          SearchListRow(
            leading: Icon(
              Symbols.search_rounded,
              size: 20,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            title: Text(context.l10n.search_forTopics(term)),
            onTap: onSearch,
          ),
      ],
    );
  }

  Iterable<Widget> _destinations(
    BuildContext context,
    WidgetRef ref,
    SearchSuggestions suggestions,
    bool tagsEnabled,
  ) sync* {
    final blocked = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    final l10n = context.l10n;
    final categories = suggestions.categories;
    final tags = tagsEnabled ? suggestions.tags : null;
    final hasTags = tags != null && tags.isNotEmpty;
    void open(WidgetBuilder builder) {
      FocusScope.of(context).unfocus();
      Navigator.of(context).push(InteractionPageRoute(builder: builder));
    }

    if (categories.isNotEmpty || hasTags) {
      yield const SizedBox(height: 10);
      yield SearchSectionTitle(
        !hasTags
            ? l10n.search_category
            : categories.isEmpty
            ? l10n.search_tags
            : l10n.search_categoriesAndTags,
      );
      yield Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Wrap(
          spacing: 8,
          children: [
            for (final category in categories)
              SearchChip(
                label: category.name,
                accent: true,
                icon: Icon(
                  Symbols.folder_rounded,
                  semanticLabel: l10n.search_category,
                ),
                onTap: () {
                  FocusScope.of(context).unfocus();
                  openCategoryPage(context, category.id, useWorkspace: false);
                },
              ),
            if (hasTags)
              for (final tag in tags)
                SearchChip(
                  label: tag.name,
                  icon: Icon(
                    Symbols.tag_rounded,
                    semanticLabel: l10n.search_tags,
                  ),
                  onTap: () => open((_) => TagTopicsPage(tagName: tag.name)),
                ),
          ],
        ),
      );
    }

    final users = suggestions.users
        .where(
          (user) =>
              !BlockedUserFilter.isBlockedUsername(user.username, blocked),
        )
        .toList(growable: false);
    final groups = suggestions.groups;
    if (users.isEmpty && groups.isEmpty) return;
    yield const SizedBox(height: 16);
    yield SearchSectionTitle(
      groups.isEmpty
          ? l10n.search_users
          : users.isEmpty
          ? l10n.mention_group
          : l10n.search_usersAndGroups,
    );
    for (final user in users) {
      yield SearchUserSuggestion(
        username: user.username,
        name: user.name,
        imageUrl: user.getAvatarUrl(size: SearchUserSuggestion.imageSize),
        onTap: () => onOpenUser(user),
      );
    }
    for (final group in groups) {
      yield SearchListRow(
        leading: Container(
          width: SearchUserSuggestion.diameter,
          height: SearchUserSuggestion.diameter,
          decoration: ShapeDecoration(
            shape: context.shapes.circle(),
            color: Theme.of(context).colorScheme.primaryContainer
                .withValues(alpha: 0.55),
          ),
          child: Icon(
            Symbols.group_rounded,
            color: context.emphasis.accent,
            size: 22,
          ),
        ),
        title: Text(group.displayName),
        subtitle: l10n.search_groupHandle(group.name),
        onTap: () => open((_) => GroupPage(name: group.name)),
      );
    }
  }
}

/// 搜索用户时打开资料，补全作者时填入 @用户名。没有昵称时只显示一行。
class SearchUserSuggestion extends StatelessWidget {
  const SearchUserSuggestion({
    super.key,
    required this.username,
    required this.imageUrl,
    required this.onTap,
    this.name,
    this.completion,
  });

  static const diameter = 38.0;
  static const imageSize = 96;

  final String username;
  final String? name;
  final String? imageUrl;
  final String? completion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final display = name?.trim();
    final hasName =
        display != null && display.isNotEmpty && display != username;
    return SearchListRow(
      leading: Semantics(
        label: context.l10n.search_users,
        excludeSemantics: true,
        child: SmartAvatar(
          radius: diameter / 2,
          imageUrl: imageUrl,
          fallbackText: username,
          backgroundColor: colors.secondaryContainer,
          foregroundColor: colors.onSecondaryContainer,
        ),
      ),
      title: Text(hasName ? display : completion ?? username),
      subtitle: hasName ? completion ?? '@$username' : null,
      trailing: completion == null
          ? null
          : Icon(
              Symbols.north_west_rounded,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
      onTap: onTap,
    );
  }
}
