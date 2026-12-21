import 'package:common_ui/common_ui.dart'
    show AppDropdown, AppDropdownItem, AppEmptyIcon, UiShapesContext;
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../l10n/s.dart';
import '../../models/category.dart';
import '../../models/topic.dart';
import '../../models/topic_card_style.dart';
import '../../pages/bookmarks/bookmarks_models.dart';
import '../../providers/bookmark_sync_controller.dart';
import '../../providers/preferences_provider.dart';
import '../topic/topic_card_layout.dart';
import '../topic/topic_card_prewarmer.dart';
import '../topic/painted_topic_card.dart';
import '../../utils/blocked_user_filter.dart';
import '../../utils/time_utils.dart';
import 'bookmark_preview_quick_editor.dart';
import '../common/error_view.dart';
import '../common/morphing_dialog_anchor.dart';
import '../common/icon_glyph_span.dart';
import '../common/paged_list_footer.dart';
import '../common/recent_items_list_view.dart';
import '../desktop_refresh_indicator.dart';
import '../../utils/responsive.dart';
import '../topic/topic_list_skeleton.dart';
import '../topic/topic_item_builder.dart';
import '../../providers/discourse_providers.dart';
import '../../services/topic_preview_preloader.dart';
import '../topic/topic_preview_dialog.dart';
import '../../theme/app_colors.dart';
import '../common/emoji_text.dart';
import '../../utils/emoji_shortcodes.dart';

class BookmarksListContent extends ConsumerWidget {
  const BookmarksListContent({
    super.key,
    required this.bookmarksAsync,
    required this.bookmarkNameSuggestions,
    required this.bookmarkNameSuggestionsLoader,
    required this.scrollController,
    required this.onRefresh,
    required this.onTap,
    required this.onMiddleClick,
    required this.enableLongPress,
    required this.showSummaryBar,
    required this.selectedBookmarkName,
    required this.onSelectedBookmarkName,
    required this.hasMore,
    required this.isLoadMoreFailed,
    required this.isLoadingMore,
    this.isLoadingAll = false,
    this.onLoadAll,
    this.onCancelLoadAll,
    this.sortBy = OfficialBookmarkSortBy.defaultOrder,
    this.onSortChanged,
    this.pinnedBookmarkIds = const [],
    this.onTogglePinBookmark,
    this.syncState = const BookmarkSyncState(),
    this.onRetrySync,
    required this.onRetryLoadMore,
    required this.onEditBookmark,
    required this.onQuickRenameBookmark,
    required this.onClearReminder,
    required this.onDeleteBookmark,
  });

  final AsyncValue<List<Topic>> bookmarksAsync;
  final List<String> bookmarkNameSuggestions;
  final Future<List<String>> Function() bookmarkNameSuggestionsLoader;
  final ScrollController scrollController;
  final Future<void> Function() onRefresh;
  final ValueChanged<Topic> onTap;
  final ValueChanged<Topic> onMiddleClick;
  final bool enableLongPress;
  final bool showSummaryBar;
  final String? selectedBookmarkName;
  final ValueChanged<String?> onSelectedBookmarkName;
  final bool hasMore;
  final bool isLoadMoreFailed;
  final bool isLoadingMore;
  final bool isLoadingAll;
  final VoidCallback? onLoadAll;
  final VoidCallback? onCancelLoadAll;
  final OfficialBookmarkSortBy sortBy;
  final ValueChanged<OfficialBookmarkSortBy>? onSortChanged;
  final List<int> pinnedBookmarkIds;
  final Future<void> Function(Topic topic)? onTogglePinBookmark;

  /// 全局同步状态:空态据此区分「正在同步」「同步失败」「真没有书签」。
  final BookmarkSyncState syncState;
  final VoidCallback? onRetrySync;
  final VoidCallback onRetryLoadMore;
  final Future<void> Function(Topic topic) onEditBookmark;
  final Future<bool> Function(Topic topic, String? name) onQuickRenameBookmark;
  final Future<void> Function(Topic topic) onClearReminder;
  final Future<void> Function(Topic topic) onDeleteBookmark;

  // ── 长列表线性税的记忆化(本页单实例,static 安全)──────────────
  //
  // 此前每次 rebuild 都全量重跑三趟 O(N):屏蔽过滤 → 名称汇总 → 名称
  // 筛选;滚动中分页落地一次就是一次页面重建,列表越长线性税越重。
  // 全部以"输入 identity + 键值"判缓存,数据换代(新 list 实例)自动
  // 重算,零语义变化。
  static List<Topic>? _visibleSrc;
  static Set<String>? _visibleBlockedRef;
  static List<Topic>? _visibleResult;

  static List<Topic> _memoVisible(List<Topic> topics, Set<String> blocked) {
    if (identical(_visibleSrc, topics) &&
        identical(_visibleBlockedRef, blocked) &&
        _visibleResult != null) {
      return _visibleResult!;
    }
    _visibleSrc = topics;
    _visibleBlockedRef = blocked;
    return _visibleResult = BlockedUserFilter.visibleTopics(topics, blocked);
  }

  static List<Topic>? _summariesSrc;
  static List<BookmarkNameSummary>? _summariesResult;

  static List<BookmarkNameSummary> _memoSummaries(List<Topic> topics) {
    if (identical(_summariesSrc, topics) && _summariesResult != null) {
      return _summariesResult!;
    }
    _summariesSrc = topics;
    return _summariesResult = buildBookmarkNameSummaries(topics);
  }

  static List<Topic>? _filterSrc;
  static String? _filterKey;
  static List<Topic>? _filterResult;

  static List<Topic> _memoFiltered(List<Topic> topics, String? name) {
    if (identical(_filterSrc, topics) &&
        _filterKey == name &&
        _filterResult != null) {
      return _filterResult!;
    }
    _filterSrc = topics;
    _filterKey = name;
    return _filterResult = filterBookmarksByName(topics, name);
  }

  static List<Topic>? _sortSrc;
  static OfficialBookmarkSortBy? _sortMode;
  static List<int>? _sortPinnedRef;
  static List<Topic>? _sortResult;

  static List<Topic> _memoSorted(
    List<Topic> topics,
    OfficialBookmarkSortBy sortBy,
    List<int> pinnedBookmarkIds,
  ) {
    if (identical(_sortSrc, topics) &&
        _sortMode == sortBy &&
        identical(_sortPinnedRef, pinnedBookmarkIds) &&
        _sortResult != null) {
      return _sortResult!;
    }
    _sortSrc = topics;
    _sortMode = sortBy;
    _sortPinnedRef = pinnedBookmarkIds;
    return _sortResult = sortOfficialBookmarks(
      topics,
      sortBy: sortBy,
      pinnedBookmarkIds: pinnedBookmarkIds,
    );
  }

  bool _isPinned(Topic topic) =>
      topic.bookmarkId != null && pinnedBookmarkIds.contains(topic.bookmarkId);

  /// 卡片 widget 实例签名缓存(首页 _topicItemCache 同款机制):分页
  /// 落地/页面 setState 引发的 delegate 重建里,签名未变的卡返回同一
  /// widget 实例 → Element.updateChild 短路,零重建。签名涵盖构建
  /// 入参:topic(恒等)、长按开关、元信息宽、名称建议(identity)、
  /// 提醒过期态(色带颜色依赖 now,过期翻转须重建)。缓存的 item 持有
  /// 构建时的回调闭包 —— 闭包捕获的是稳定的页面 State,行为等价
  /// (首页同款先例)。
  static final Map<String, ({Object sig, Widget item})> _itemCache = {};

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 话题卡自定义样式:改设置触发 rebuild(自绘排版直读全局快照,
    // stamp 变化换新实例);widget 路径进 sig 防命中旧卡
    ref.watch(preferencesProvider.select((p) => p.topicCardStyle));
    return DesktopRefreshIndicator(
      onRefresh: onRefresh,
      child: bookmarksAsync.when(
        data: (topics) => _buildDataContent(
          context,
          _memoVisible(
            topics,
            ref.watch(
              preferencesProvider.select((p) => p.normalizedBlockedUsernames),
            ),
          ),
          // 列表层订阅一次分类表传给每张卡,取代每张 TopicCard 各自
          // ref.watch(categoryMapProvider)(快滚双卡同帧就是双份订阅+
          // 依赖注册)。首页早有此优化,书签页此前漏了
          ref.watch(categoryMapProvider).value,
        ),
        loading: () => const TopicListSkeleton(),
        error: (error, stack) =>
            ErrorView(error: error, stackTrace: stack, onRetry: onRefresh),
      ),
    );
  }

  /// 书签卡取排版单一入口:itemBuilder 挂载路径与列表外层的
  /// [CardPrewarmScope] 预热路径共用,identity/宽度/theme/色带/摘要
  /// 全同口径 —— 预热建的缓存挂载帧必命中(任一参数口径不一致,
  /// stamp 对不上就是白热)。
  TopicCardLayout _obtainBookmarkLayout(
    BuildContext context,
    Topic topic,
    Map<int, Category>? categoryMap,
    double? statsAvailableWidth,
  ) {
    final reminderAt = topic.bookmarkReminderAt;
    final reminderExpired =
        reminderAt != null && reminderAt.isBefore(DateTime.now());
    final categoryId = int.tryParse(topic.categoryId);
    // 桌面端对齐 widget 版 buildTopicItem 的列宽约束:内容居中、
    // 卡宽 ≤ maxContentWidth;排版宽随之
    final cardWidth = topicCardWidthFor(context);
    final isPinned = _isPinned(topic);
    return TopicCardLayout.obtain(
      identity: bookmarkTopicIdentity(topic),
      topic: topic,
      width: cardWidth,
      theme: Theme.of(context),
      category: categoryMap?[categoryId],
      excerptText: _cleanedExcerptOf(topic),
      bandPinned: isPinned,
      bandPinnedLabel: isPinned ? context.l10n.bookmarks_pinned : null,
      bandName: normalizeBookmarkName(topic.bookmarkName),
      bandReminder: reminderAt == null
          ? null
          : (reminderExpired
                ? context.l10n.bookmarks_expired
                : ' ${TimeUtils.formatDetailTime(reminderAt)}'),
      bandExpired: reminderExpired,
      statsAvailableWidth: statsAvailableWidth ?? 460,
      emojiUrlOf: topicCardEmojiUrlResolver,
    );
  }

  Widget _buildDataContent(
    BuildContext context,
    List<Topic> topics,
    Map<int, Category>? categoryMap,
  ) {
    if (topics.isEmpty) {
      return _buildEmptyState(context);
    }

    final filteredTopics = _memoSorted(
      _memoFiltered(topics, selectedBookmarkName),
      sortBy,
      pinnedBookmarkIds,
    );
    // 每卡入参一次性算好(此前在 itemBuilder 里逐卡算 + 逐卡注册
    // MediaQuery 依赖)
    final double? statsAvailableWidth = Responsive.isMobile(context)
        ? MediaQuery.sizeOf(context).width - 88
        : null;
    final listView = RecentItemsListView(
      controller: scrollController,
      // 仅复用轻量自绘卡。排除页尾、动图及依赖当前时间的提醒色带。
      capacity: 48,
      canRetain: (index) {
        if (!kUsePaintedTopicCard || index >= filteredTopics.length) {
          return false;
        }
        final topic = filteredTopics[index];
        final avatar = topic.posters.firstOrNull?.user?.animatedAvatar;
        return topic.bookmarkReminderAt == null &&
            (avatar == null || avatar.isEmpty);
      },
      // 顶部间距随筛选栏调整，底部让出 extendBody 注入的底栏高度。
      padding: EdgeInsets.fromLTRB(
        12,
        showSummaryBar ? 8 : 12,
        12,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: filteredTopics.length + 1,
      itemBuilder: (context, index) {
        if (filteredTopics.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: Text(
                context.l10n.search_noResults,
                style: TextStyle(color: Theme.of(context).colorScheme.outline),
              ),
            ),
          );
        }

        if (index == filteredTopics.length) {
          return _buildFooter(context);
        }

        final topic = filteredTopics[index];
        final reminderAt = topic.bookmarkReminderAt;
        final reminderExpired =
            reminderAt != null && reminderAt.isBefore(DateTime.now());

        // ── 自绘卡路径(默认):整卡 1 个 RenderObject,排版在
        // TopicCardLayout 全局缓存里一次算死,挂载帧纯绘制 1~2ms。
        // widget 版路径保留在 else 分支(kUsePaintedCard=false 一键回退)
        if (kUsePaintedTopicCard) {
          final isMobile = Responsive.isMobile(context);
          final cardWidth = topicCardWidthFor(context);
          final layout = _obtainBookmarkLayout(
            context,
            topic,
            categoryMap,
            statsAvailableWidth,
          );
          Widget card = MorphingDialogAnchor(
            enabled: enableLongPress,
            builder: (cardContext) => PaintedTopicCard(
              key: ValueKey(bookmarkTopicIdentity(topic)),
              layout: layout,
              onTap: () => onTap(topic),
              onMiddleClick: () => onMiddleClick(topic),
              onLongPress: enableLongPress
                  ? () => TopicPreviewDialog.show(
                      context,
                      topic: topic,
                      onOpen: () => onTap(topic),
                      sourceContext: cardContext,
                      // chat 书签无话题上下文:正文直接用书签 excerpt,
                      // 不按话题 id 拉详情(那个 id 是书签 id,必 404)
                      firstPostLoader: topic.isChatMessageBookmark
                          ? () async => topic.excerpt ?? ''
                          : null,
                      actions: topic.bookmarkId != null
                          ? _buildPreviewActions(context, topic)
                          : null,
                      customActionPanelBuilder: topic.bookmarkId != null
                          ? (_) => BookmarkPreviewQuickEditor(
                              initialName: topic.bookmarkName,
                              suggestions: bookmarkNameSuggestions,
                              suggestionsLoader: bookmarkNameSuggestionsLoader,
                              onSave: (value) =>
                                  onQuickRenameBookmark(topic, value),
                            )
                          : null,
                    )
                  : null,
              // 长按意图预加载:chat 书签无话题上下文(那个 id 是书签
              // id,预取必 404),不参与
              onPreviewIntent: enableLongPress && !topic.isChatMessageBookmark
                  ? () => TopicPreviewPreloader.preload(
                      ProviderScope.containerOf(
                        context,
                        listen: false,
                      ).read(discourseServiceProvider),
                      topic.id,
                    )
                  : null,
            ),
          );
          if (!isMobile) {
            card = Center(
              child: SizedBox(width: cardWidth, child: card),
            );
          }
          return card;
        }

        // 提醒过期态进签名:色带颜色依赖 now,跨过提醒时刻要重建。
        // 主题恒等也进签名:色带/摘要的颜色在构造参数里烤死(不同于
        // 卡内 build 时现读),深浅色切换必须换代。
        final isPinned = _isPinned(topic);
        final sig = (
          topic: topic,
          isPinned: isPinned,
          enableLongPress: enableLongPress,
          statsAvailableWidth: statsAvailableWidth,
          suggestions: bookmarkNameSuggestions,
          reminderExpired: reminderExpired,
          themeSig: TopicCardLayout.themeSignature(Theme.of(context)),
          categoryMap: categoryMap,
          cardStyle: TopicCardStyleScope.current,
        );
        final cacheKey = bookmarkTopicIdentity(topic);
        final hit = _itemCache[cacheKey];
        if (hit != null && hit.sig == sig) {
          return hit.item;
        }
        final item = buildTopicItem(
          context: context,
          topic: topic,
          isSelected: false,
          onTap: () => onTap(topic),
          onMiddleClick: () => onMiddleClick(topic),
          // chat 书签无话题上下文,长按预览必错,禁用
          enableLongPress: enableLongPress && !topic.isChatMessageBookmark,
          statsAvailableWidth: statsAvailableWidth,
          categoryMap: categoryMap,
          topWidget: _buildBookmarkTopBar(context, topic),
          middleWidget: _buildBookmarkExcerpt(context, topic),
          previewCustomActionPanelBuilder: topic.bookmarkId != null
              ? (_) => BookmarkPreviewQuickEditor(
                  initialName: topic.bookmarkName,
                  suggestions: bookmarkNameSuggestions,
                  suggestionsLoader: bookmarkNameSuggestionsLoader,
                  onSave: (value) => onQuickRenameBookmark(topic, value),
                )
              : null,
          previewActions: topic.bookmarkId != null
              ? _buildPreviewActions(context, topic)
              : null,
        );
        if (_itemCache.length > 600) _itemCache.clear();
        _itemCache[cacheKey] = (sig: sig, item: item);
        return item;
      },
    );

    // 空闲时按列表实际使用的布局预热书签卡，避免滚动时重新排版摘要。
    final bookmarkList = CardPrewarmScope<Topic>(
      items: filteredTopics,
      signature: (
        identityHashCode(filteredTopics),
        identityHashCode(pinnedBookmarkIds),
        TopicCardLayout.themeSignature(Theme.of(context)),
        topicCardWidthFor(context),
        statsAvailableWidth,
        identityHashCode(categoryMap),
        TopicCardStyleScope.current,
      ),
      warmItem: (context, topic) => _obtainBookmarkLayout(
        context,
        topic,
        categoryMap,
        statsAvailableWidth,
      ),
      child: listView,
    );

    if (!showSummaryBar) {
      return bookmarkList;
    }

    final theme = Theme.of(context);
    final showLoadAll =
        (hasMore || isLoadingAll) && onLoadAll != null && topics.isNotEmpty;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _BookmarkSummaryBar(
                    summaries: _memoSummaries(topics),
                    selectedBookmarkName: selectedBookmarkName,
                    onSelectedBookmarkName: onSelectedBookmarkName,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              if (onSortChanged != null) ...[
                AppDropdown<OfficialBookmarkSortBy>(
                  compact: true,
                  isDense: true,
                  menuMinWidth: 148,
                  value: sortBy,
                  items: [
                    AppDropdownItem<OfficialBookmarkSortBy>(
                      value: OfficialBookmarkSortBy.defaultOrder,
                      label: context.l10n.bookmarks_sortDefault,
                      leading: const Icon(Symbols.sort_rounded, size: 16),
                    ),
                    AppDropdownItem<OfficialBookmarkSortBy>(
                      value: OfficialBookmarkSortBy.oldestFirst,
                      label: context.l10n.bookmarks_sortOldest,
                      leading: const Icon(Symbols.history_rounded, size: 16),
                    ),
                    AppDropdownItem<OfficialBookmarkSortBy>(
                      value: OfficialBookmarkSortBy.lastActiveDesc,
                      label: context.l10n.bookmarks_sortLastActive,
                      leading: const Icon(Symbols.schedule_rounded, size: 16),
                    ),
                    AppDropdownItem<OfficialBookmarkSortBy>(
                      value: OfficialBookmarkSortBy.titleAsc,
                      label: context.l10n.bookmarks_sortTitle,
                      leading: const Icon(Symbols.title_rounded, size: 16),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) onSortChanged!(value);
                  },
                ),
                if (showLoadAll) const SizedBox(width: 2),
              ],
              if (showLoadAll)
                InkWell(
                  borderRadius: context.shapes.borderRadius(8),
                  onTap: isLoadingAll ? onCancelLoadAll : onLoadAll,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isLoadingAll)
                          const LoadingSpinner(size: 13)
                        else
                          Icon(
                            Symbols.download_rounded,
                            size: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        const SizedBox(width: 4),
                        Text(
                          isLoadingAll
                              ? context.l10n.bookmarks_loadingAllProgress(
                                  topics.length,
                                )
                              : context.l10n.bookmarks_loadAll,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(child: bookmarkList),
      ],
    );
  }

  /// 空态三分:首次同步进行中 → 「正在同步」;同步失败 → 错误 + 重试;
  /// 其余 → 真没有书签。此前失败态没有任何 UI 出口,断网首开显示
  /// 「暂无书签」误导用户。
  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    if (syncState.isSyncing) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const LoadingSpinner(size: 32),
            const SizedBox(height: 16),
            Text(
              context.l10n.bookmarks_initialSyncing,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }
    if (syncState.isFailed) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Symbols.sync_problem_rounded,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              context.l10n.bookmarks_syncFailed,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            if (onRetrySync != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: onRetrySync,
                child: Text(context.l10n.common_retry),
              ),
            ],
          ],
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AppEmptyIcon(
            Symbols.bookmark_rounded,
            size: 64,
            color: context.appColors.grey,
          ),
          const SizedBox(height: 16),
          Text(
            context.l10n.bookmarks_empty,
            style: TextStyle(color: context.appColors.grey),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    return PagedListFooter(
      hasMore: hasMore,
      isLoadingMore: isLoadingMore,
      isLoadMoreFailed: isLoadMoreFailed,
      onRetry: onRetryLoadMore,
    );
  }

  List<PreviewAction> _buildPreviewActions(BuildContext context, Topic topic) {
    final theme = Theme.of(context);
    final bookmarkId = topic.bookmarkId;
    if (bookmarkId == null) {
      return [];
    }

    final pinned = _isPinned(topic);
    return [
      if (onTogglePinBookmark != null)
        PreviewAction(
          icon: pinned ? Symbols.keep_off_rounded : Symbols.keep_rounded,
          label: pinned
              ? context.l10n.bookmarks_unpin
              : context.l10n.bookmarks_pin,
          onTap: () => onTogglePinBookmark!(topic),
        ),
      PreviewAction(
        icon: Symbols.edit_rounded,
        label: context.l10n.bookmark_editBookmark,
        onTap: () => onEditBookmark(topic),
      ),
      if (topic.bookmarkReminderAt != null)
        PreviewAction(
          icon: Symbols.alarm_off_rounded,
          label: context.l10n.bookmarks_cancelReminder,
          onTap: () => onClearReminder(topic),
        ),
      PreviewAction(
        icon: Symbols.delete_rounded,
        label: context.l10n.common_deleteBookmark,
        color: theme.colorScheme.error,
        onTap: () => onDeleteBookmark(topic),
      ),
    ];
  }

  Widget? _buildBookmarkTopBar(BuildContext context, Topic topic) {
    final isPinned = _isPinned(topic);
    final bookmarkName = normalizeBookmarkName(topic.bookmarkName);
    final hasName = bookmarkName != null;
    final hasReminder = topic.bookmarkReminderAt != null;
    if (!isPinned && !hasName && !hasReminder) {
      return null;
    }

    final colorScheme = Theme.of(context).colorScheme;
    final isExpired =
        hasReminder && topic.bookmarkReminderAt!.isBefore(DateTime.now());
    final backgroundColor = isExpired
        ? colorScheme.errorContainer.withValues(alpha: 0.5)
        : colorScheme.secondaryContainer.withValues(alpha: 0.6);
    final foregroundColor = isExpired
        ? colorScheme.error
        : colorScheme.onSecondaryContainer;

    final spans = <InlineSpan>[];
    void appendSeparator() {
      spans.add(
        TextSpan(
          text: '  ·  ',
          style: TextStyle(color: foregroundColor.withValues(alpha: 0.4)),
        ),
      );
    }

    if (isPinned) {
      spans.add(
        iconGlyphSpan(
          context,
          Symbols.keep_rounded,
          size: 13,
          color: foregroundColor,
        ),
      );
      spans.add(TextSpan(text: ' ${context.l10n.bookmarks_pinned}'));
    }
    if (hasName) {
      if (spans.isNotEmpty) appendSeparator();
      // 字形 span 替代 WidgetSpan(Icon):见 iconGlyphSpan 注释
      spans.add(
        iconGlyphSpan(
          context,
          Symbols.bookmark_rounded,
          size: 13,
          color: foregroundColor,
        ),
      );
      spans.add(TextSpan(text: ' $bookmarkName'));
    }
    if (hasReminder) {
      if (spans.isNotEmpty) appendSeparator();
      spans.add(
        iconGlyphSpan(
          context,
          Symbols.alarm_rounded,
          size: 13,
          color: foregroundColor,
        ),
      );
      spans.add(
        TextSpan(
          text: isExpired
              ? context.l10n.bookmarks_expired
              : ' ${TimeUtils.formatDetailTime(topic.bookmarkReminderAt!)}',
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      color: backgroundColor,
      child: Text.rich(
        TextSpan(children: spans),
        style: TextStyle(fontSize: 12, color: foregroundColor, height: 1.3),
      ),
    );
  }

  /// 摘要清洗结果缓存(topic.id → (源串, 清洗结果)):正则+多趟 replaceAll
  /// 不便宜,itemBuilder 每次重建都重跑是纯税。以源串 identical 判失效
  /// (刷新拉到新数据 = 新字符串实例,自动重算)。
  static final Map<int, (String, String)> _excerptCleanCache = {};

  /// 清洗后的摘要文本(自绘卡路径直接用字符串;空串归 null)
  String? _cleanedExcerptOf(Topic topic) {
    final raw = topic.excerpt;
    if (raw == null) return null;
    final hit = _excerptCleanCache[topic.id];
    final String cleaned;
    if (hit != null && identical(hit.$1, raw)) {
      cleaned = hit.$2;
    } else {
      cleaned = _cleanExcerpt(raw);
      if (_excerptCleanCache.length > 500) _excerptCleanCache.clear();
      _excerptCleanCache[topic.id] = (raw, cleaned);
    }
    return cleaned.isEmpty ? null : cleaned;
  }

  Widget? _buildBookmarkExcerpt(BuildContext context, Topic topic) {
    final cleaned = _cleanedExcerptOf(topic);
    if (cleaned == null) {
      return null;
    }

    final colorScheme = Theme.of(context).colorScheme;
    return EmojiText(
      cleaned,
      inline: true,
      style: TextStyle(
        fontSize: 12,
        color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
        height: 1.4,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  String _cleanExcerpt(String html) {
    return emojiImagesToShortcodes(html)
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&hellip;', '...')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

class _BookmarkSummaryBar extends StatelessWidget {
  const _BookmarkSummaryBar({
    required this.summaries,
    required this.selectedBookmarkName,
    required this.onSelectedBookmarkName,
  });

  static const String _allSummaryKey = '__bookmark_summary_all__';

  final List<BookmarkNameSummary> summaries;
  final String? selectedBookmarkName;
  final ValueChanged<String?> onSelectedBookmarkName;

  @override
  Widget build(BuildContext context) {
    final items = <AppDropdownItem<String>>[
      AppDropdownItem<String>(
        value: _allSummaryKey,
        label: context.l10n.common_all,
        leading: const Icon(Symbols.bookmark_rounded, size: 16),
      ),
      for (final summary in summaries)
        AppDropdownItem<String>(
          value: summary.filterKey,
          label: summary.isUnset
              ? '${context.l10n.common_notSet} (${summary.count})'
              : summary.label,
          leading: Icon(
            summary.isUnset
                ? Symbols.label_off_rounded
                : Symbols.label_rounded,
            size: 16,
          ),
        ),
    ];

    final currentKey = selectedBookmarkName ?? _allSummaryKey;
    final resolvedValue = items.any((item) => item.value == currentKey)
        ? currentKey
        : _allSummaryKey;

    return AppDropdown<String>(
      key: const ValueKey('bookmark-summary-dropdown'),
      compact: true,
      isDense: true,
      menuMinWidth: 180,
      value: resolvedValue,
      items: items,
      onChanged: (value) {
        if (value == null || value == _allSummaryKey) {
          onSelectedBookmarkName(null);
        } else {
          onSelectedBookmarkName(value);
        }
      },
    );
  }
}
