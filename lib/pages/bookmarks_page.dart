import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../l10n/s.dart';
import '../models/search_filter.dart';
import '../models/topic.dart';
import '../navigation/nav_action_bus.dart';
import '../pages/bookmarks/bookmark_migration_page.dart';
import '../pages/bookmarks/bookmarks_models.dart';
import '../pages/cloud_bookmark_settings_page.dart';
import '../providers/bookmark_name_suggestions_provider.dart';
import '../providers/cloud_bookmark_providers.dart';
import '../providers/discourse_providers.dart';
import '../providers/notion_config_provider.dart';
import '../providers/preferences_provider.dart';
import '../providers/bookmark_sync_controller.dart';
import '../providers/user_content_providers.dart';
import '../providers/user_content_search_provider.dart';
import '../models/shortcut_binding.dart';
import '../providers/shortcut_provider.dart';
import '../services/app_error_handler.dart';
import '../services/discourse/discourse_service.dart';
import '../services/toast_service.dart';
import '../utils/dialog_utils.dart';
import '../utils/link_launcher.dart';
import '../utils/load_more_coordinator.dart';
import '../utils/platform_utils.dart';
import '../utils/scroll_semantics.dart';
import '../widgets/bookmark/bookmark_edit_sheet_launcher.dart';
import '../widgets/bookmark/bookmark_undo_delete.dart';
import '../widgets/bookmark/bookmarks_list_content.dart';
import '../widgets/bookmark/bookmarks_workspace_tab_bar.dart';
import '../widgets/bookmark/cloud_bookmarks_view.dart';
import '../widgets/bookmark/mobile_topic_workspace_app_bar.dart';
import '../widgets/search/searchable_app_bar.dart';
import '../widgets/search/user_content_search_view.dart';
import 'topics_page.dart';
import 'topic_detail_page/topic_detail_page.dart';
import '../widgets/common/emoji_text.dart';

typedef BookmarksWorkspaceTopicPageBuilder =
    Widget Function(
      BuildContext context,
      BookmarkWorkspaceTopicTab tab,
      bool parentActive,
    );

/// 我的书签页面
class BookmarksPage extends ConsumerStatefulWidget {
  const BookmarksPage({
    super.key,
    this.isActive = true,
    this.workspaceTopicPageBuilder,
  });

  /// 是否为当前活跃的 tab（嵌入底栏时用于决定是否响应 NavActionBus）
  final bool isActive;
  final BookmarksWorkspaceTopicPageBuilder? workspaceTopicPageBuilder;

  @override
  ConsumerState<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends ConsumerState<BookmarksPage>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final LoadMoreCoordinator _loadMoreCoordinator = LoadMoreCoordinator();
  late final TabController _libraryTabController;
  late final UserContentSearchNotifier _searchNotifier;
  late final double Function() _readBarVisibility;
  late final void Function(double value) _writeBarVisibility;
  String? _selectedBookmarkName;
  bool _showCloudLibrary = false;
  bool _isLocalSearchMode = false;
  BookmarksWorkspaceState _workspaceState = const BookmarksWorkspaceState();

  /// 桌面端 Esc 退出书签页(maybePop 会依次经过 PopScope:搜索模式先退
  /// 搜索、手机工作区先回书签标签,最后才真正 pop 路由)。
  ShortcutScopeBinding? _shortcutScopeBinding;

  @override
  void initState() {
    super.initState();
    _libraryTabController = TabController(length: 2, vsync: this);
    _libraryTabController.addListener(_onLibraryTabChanged);
    if (PlatformUtils.isDesktop) {
      // 手机端不创建桌面快捷键绑定，避免 dispose 首次触发懒初始化读取 ref。
      _shortcutScopeBinding = ShortcutScopeBinding(
        ref: ref,
        scope: ShortcutScope.context,
        enabled: () => widget.isActive,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _shortcutScopeBinding?.register(context, {
          ShortcutAction.closeOverlay: () {
            if (mounted) Navigator.of(context).maybePop();
          },
        });
      });
    }
    _scrollController.addListener(_onScroll);
    _searchNotifier = ref.read(
      userContentSearchProvider(SearchInType.bookmarks).notifier,
    );
    final barVisibilityController = ref.read(barVisibilityProvider.notifier);
    _readBarVisibility = () => barVisibilityController.state;
    _writeBarVisibility = (value) => barVisibilityController.state = value;
  }

  @override
  void didUpdateWidget(covariant BookmarksPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      _workspaceState = const BookmarksWorkspaceState();
      _setMobileBottomBarHidden(false);
    } else if (!oldWidget.isActive && widget.isActive) {
      // 重新切回当前页时，按当前工作区状态恢复底栏可见性。
      _syncMobileBottomBarVisibility(workspaceState: _workspaceState);
    }
  }

  @override
  void dispose() {
    _libraryTabController.removeListener(_onLibraryTabChanged);
    _libraryTabController.dispose();
    _shortcutScopeBinding?.disposeDeferred();
    _setMobileBottomBarHidden(false);
    _scrollController.dispose();
    Future.microtask(_searchNotifier.exitSearchMode);
    super.dispose();
  }

  void _onLibraryTabChanged() {
    final nextLocal = _libraryTabController.index == 1;
    if (_showCloudLibrary == nextLocal) return;
    _switchLibraryMode(nextLocal);
  }

  void _onScroll() {
    _publishScrollProgress();
    final distance =
        _scrollController.position.maxScrollExtent -
        _scrollController.position.pixels;
    if (_loadMoreCoordinator.shouldTriggerForDistance(distance)) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    final notifier = ref.read(bookmarksProvider.notifier);
    await _loadMoreCoordinator.loadMore(
      loadMore: notifier.loadMore,
      hasMore: () => notifier.hasMore,
      isActive: () => mounted,
      progressCount: () => ref.read(bookmarksProvider).value?.length ?? 0,
    );
  }

  void _publishScrollProgress() {
    if (!_scrollController.hasClients) return;
    final raw = _scrollController.offset;
    final progress = raw < 0 ? 0.0 : raw;
    final current = ref.read(navScrollProgressProvider(NavEntryIds.bookmarks));
    final atZero = progress == 0 && current != 0;
    final crossed =
        (progress >= navScrollIconThreshold) !=
        (current >= navScrollIconThreshold);
    if (!atZero && !crossed && (progress - current).abs() < 4.0) return;
    ref.read(navScrollProgressProvider(NavEntryIds.bookmarks).notifier).state =
        progress;
  }

  void _switchLibraryMode(bool showLocal) {
    if (_showCloudLibrary == showLocal) return;
    setState(() {
      _showCloudLibrary = showLocal;
      if (!showLocal && _isLocalSearchMode) {
        _isLocalSearchMode = false;
        ref
            .read(cloudBookmarkFilterProvider.notifier)
            .update((cur) => cur.copyWith(query: ''));
      }
    });
  }

  void _enterLocalSearch() {
    setState(() => _isLocalSearchMode = true);
  }

  void _exitLocalSearch() {
    if (!_isLocalSearchMode) return;
    setState(() => _isLocalSearchMode = false);
    ref
        .read(cloudBookmarkFilterProvider.notifier)
        .update((cur) => cur.copyWith(query: ''));
  }

  Future<void> _onRefresh() async {
    _loadMoreCoordinator.resetCooldown();
    await ref.read(bookmarksProvider.notifier).refresh();
  }

  Future<void> _triggerQuickSync() async {
    final webDavReady = ref.read(webDavConfigProvider).isComplete;
    final notionReady = ref.read(notionConfigProvider).isComplete;
    final notifier = ref.read(cloudBookmarksProvider.notifier);
    try {
      if (webDavReady) {
        final report = await notifier.syncWithWebDav();
        if (mounted && report.hasChanges) {
          ToastService.showSuccess(
            S.current.bookmarkSync_webdavSyncSuccess(
              report.totalActive,
              report.uploadedArticles,
              report.downloadedArticles,
            ),
          );
        }
        return;
      }
      if (notionReady) {
        final report = await notifier.syncAllWithNotion();
        if (mounted && report.hasChanges) {
          ToastService.showSuccess(
            S.current.bookmarkSync_notionSyncSuccess(
              report.pulled,
              report.pushed,
              report.totalActive,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(formatBookmarkErrorMessage(e));
      }
    }
  }

  void _onBookmarkTap(Topic topic) {
    // chat 消息书签:走统一链接分发进原生频道页(带消息锚点)
    if (topic.isChatMessageBookmark) {
      final url = topic.bookmarkableUrl;
      if (url != null && url.isNotEmpty) {
        launchContentLink(context, url);
      }
      return;
    }
    final preferences = ref.read(preferencesProvider);
    if (_useWorkspace(preferences)) {
      _openTopicInWorkspace(
        topic: topic,
        scrollToPostNumber: resolveBookmarkScrollToPostNumber(topic),
      );
      return;
    }
    _openTopicRoute(
      topicId: topic.id,
      initialTitle: topic.title,
      scrollToPostNumber: resolveBookmarkScrollToPostNumber(topic),
      bookmarkId: topic.bookmarkId,
      bookmarkName: topic.bookmarkName,
      bookmarkReminderAt: topic.bookmarkReminderAt,
      bookmarkableType: topic.bookmarkableType,
    );
  }

  void _openTopicRoute({
    required int topicId,
    String? initialTitle,
    int? scrollToPostNumber,
    int? bookmarkId,
    String? bookmarkName,
    DateTime? bookmarkReminderAt,
    String? bookmarkableType,
  }) {
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: topicId,
          initialTitle: initialTitle,
          scrollToPostNumber: scrollToPostNumber,
          initialBookmarkId: bookmarkId,
          initialBookmarkName: bookmarkName,
          initialBookmarkReminderAt: bookmarkReminderAt,
          initialBookmarkableType: bookmarkableType,
        ),
      ),
    );
  }

  void _openTopicInWorkspace({required Topic topic, int? scrollToPostNumber}) {
    _openWorkspaceTab(
      topicId: topic.id,
      title: topic.title,
      scrollToPostNumber: scrollToPostNumber,
      bookmarkId: topic.bookmarkId,
      bookmarkName: topic.bookmarkName,
      bookmarkReminderAt: topic.bookmarkReminderAt,
      bookmarkableType: topic.bookmarkableType,
    );
  }

  void _openWorkspaceTab({
    required int topicId,
    required String title,
    int? scrollToPostNumber,
    int? bookmarkId,
    String? bookmarkName,
    DateTime? bookmarkReminderAt,
    String? bookmarkableType,
    bool activate = true,
  }) {
    late final BookmarksWorkspaceState nextState;
    setState(() {
      nextState = activate
          ? _workspaceState.openTopicTab(
              topicId: topicId,
              title: title,
              scrollToPostNumber: scrollToPostNumber,
              bookmarkId: bookmarkId,
              bookmarkName: bookmarkName,
              bookmarkReminderAt: bookmarkReminderAt,
              bookmarkableType: bookmarkableType,
            )
          : _workspaceState.openTopicTabInBackground(
              topicId: topicId,
              title: title,
              scrollToPostNumber: scrollToPostNumber,
              bookmarkId: bookmarkId,
              bookmarkName: bookmarkName,
              bookmarkReminderAt: bookmarkReminderAt,
              bookmarkableType: bookmarkableType,
            );
      _workspaceState = nextState;
    });
    _syncMobileBottomBarVisibility(workspaceState: nextState);
  }

  void _onSearchPressed(bool useTabbedWorkspace) {
    ref
        .read(userContentSearchProvider(SearchInType.bookmarks).notifier)
        .enterSearchMode();
    if (!useTabbedWorkspace) {
      return;
    }
    setState(() {
      _workspaceState = _workspaceState.activateBookmarksTab();
    });
    _setMobileBottomBarHidden(false);
  }

  void _onBookmarkMiddleClick(Topic topic) {
    // chat 书签没有话题上下文,中键也走链接分发进频道页
    if (topic.isChatMessageBookmark) {
      final url = topic.bookmarkableUrl;
      if (url != null && url.isNotEmpty) {
        launchContentLink(context, url);
      }
      return;
    }
    final preferences = ref.read(preferencesProvider);
    if (!_useDesktopWorkspace(preferences)) {
      return;
    }
    _openWorkspaceTab(
      topicId: topic.id,
      title: topic.title,
      scrollToPostNumber: resolveBookmarkScrollToPostNumber(topic),
      bookmarkId: topic.bookmarkId,
      bookmarkName: topic.bookmarkName,
      bookmarkReminderAt: topic.bookmarkReminderAt,
      bookmarkableType: topic.bookmarkableType,
      activate: false,
    );
  }

  bool _useWorkspace(AppPreferences preferences) {
    return (PlatformUtils.isDesktop || PlatformUtils.isMobile) &&
        preferences.bookmarksOpenMode == BookmarksOpenMode.tabbedWorkspace;
  }

  bool _useDesktopWorkspace(AppPreferences preferences) {
    return PlatformUtils.isDesktop && _useWorkspace(preferences);
  }

  bool _useMobileWorkspace(AppPreferences preferences) {
    return PlatformUtils.isMobile && _useWorkspace(preferences);
  }

  String _workspaceSwitcherLabel(int count) {
    return S.current.bookmarks_workspaceOpenedCount(count);
  }

  void _activateBookmarksTab() {
    setState(() {
      _workspaceState = _workspaceState.activateBookmarksTab();
    });
    _setMobileBottomBarHidden(false);
  }

  void _closeActiveWorkspaceTab() {
    final activeTopic = _workspaceState.activeTopicTab;
    if (activeTopic == null) {
      return;
    }
    late final BookmarksWorkspaceState nextState;
    setState(() {
      nextState = _workspaceState.closeTopicTab(activeTopic.topicId);
      _workspaceState = nextState;
    });
    _syncMobileBottomBarVisibility(workspaceState: nextState);
  }

  bool _shouldHideMobileBottomBar(
    AppPreferences preferences, {
    required BookmarksWorkspaceState workspaceState,
  }) {
    return widget.isActive &&
        _useMobileWorkspace(preferences) &&
        workspaceState.activeTopicTab != null;
  }

  void _syncMobileBottomBarVisibility({
    required BookmarksWorkspaceState workspaceState,
  }) {
    final preferences = ref.read(preferencesProvider);
    _setMobileBottomBarHidden(
      _shouldHideMobileBottomBar(preferences, workspaceState: workspaceState),
    );
  }

  void _setMobileBottomBarHidden(bool hidden) {
    final target = hidden ? 0.0 : 1.0;
    final current = _readBarVisibility();
    if (current == target) {
      return;
    }
    _writeBarVisibility(target);
  }

  Future<void> _showWorkspaceSwitcher() async {
    if (_workspaceState.topicTabs.isEmpty) {
      return;
    }

    await showAppBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            key: const ValueKey('bookmark-workspace-switcher-sheet'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetContext).size.height * 0.65,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _workspaceSwitcherLabel(_workspaceState.topicTabs.length),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _workspaceState.topicTabs.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, indent: 12, endIndent: 12),
                      itemBuilder: (context, index) {
                        final tab = _workspaceState.topicTabs[index];
                        final selected =
                            _workspaceState.activeTabId == tab.tabId;
                        return ListTile(
                          key: ValueKey(
                            'bookmark-workspace-switcher-item-${tab.topicId}',
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          leading: Icon(
                            selected
                                ? Symbols.radio_button_checked_rounded
                                : Symbols.radio_button_unchecked_rounded,
                            color: selected
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outline,
                          ),
                          title: Text(
                            tab.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () {
                            setState(() {
                              _workspaceState = _workspaceState
                                  .activateTopicTab(tab.topicId);
                            });
                            Navigator.pop(sheetContext);
                          },
                          trailing: IconButton(
                            key: ValueKey(
                              'bookmark-workspace-switcher-close-${tab.topicId}',
                            ),
                            tooltip: context.l10n.common_close,
                            onPressed: () {
                              setState(() {
                                _workspaceState = _workspaceState.closeTopicTab(
                                  tab.topicId,
                                );
                              });
                              Navigator.pop(sheetContext);
                            },
                            icon: const Icon(Symbols.close_rounded),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  MenuTabBar<void> _buildLibraryTabBar(BuildContext context) {
    return MenuTabBar<void>(
      controller: _libraryTabController,
      mode: MenuTabMode.label,
      items: [
        MenuTabItem<void>(
          label: context.l10n.cloudBookmark_tabOfficial,
          icon: Symbols.bookmark_rounded,
        ),
        MenuTabItem<void>(
          label: context.l10n.bookmarkSync_localTab,
          icon: Symbols.bookmarks_rounded,
        ),
      ],
    );
  }

  PreferredSizeWidget? _buildAppBar(
    BuildContext context,
    UserContentSearchState searchState,
    bool useWorkspace,
    bool useMobileWorkspace,
  ) {
    if (searchState.isSearchMode) {
      return SearchableAppBar(
        title: context.l10n.bookmarks_title,
        isSearchMode: true,
        onSearchPressed: () => _onSearchPressed(useWorkspace),
        showSearchButton: !useWorkspace,
        onCloseSearch: () => ref
            .read(userContentSearchProvider(SearchInType.bookmarks).notifier)
            .exitSearchMode(),
        onSearch: (query) => ref
            .read(userContentSearchProvider(SearchInType.bookmarks).notifier)
            .search(query),
        showFilterButton: true,
        filterActive: searchState.filter.isNotEmpty,
        onFilterPressed: () =>
            showSearchFilterPanel(context, ref, SearchInType.bookmarks),
        searchHint: context.l10n.bookmarks_searchHint,
      );
    }

    if (_showCloudLibrary && _isLocalSearchMode) {
      final currentQuery = ref.read(cloudBookmarkFilterProvider).query;
      return SearchableAppBar(
        title: context.l10n.bookmarkSync_localTab,
        isSearchMode: true,
        showSubmitSearchButton: false,
        initialSearchText: currentQuery,
        onSearchPressed: _enterLocalSearch,
        onCloseSearch: _exitLocalSearch,
        onSearch: (query) => ref
            .read(cloudBookmarkFilterProvider.notifier)
            .update((cur) => cur.copyWith(query: query)),
        onSearchChanged: (query) => ref
            .read(cloudBookmarkFilterProvider.notifier)
            .update((cur) => cur.copyWith(query: query)),
        searchHint: context.l10n.cloudBookmark_searchLocalHint,
      );
    }

    if (!useWorkspace) {
      return SearchableAppBar(
        title: context.l10n.bookmarks_title,
        bottom: _buildLibraryTabBar(context),
        isSearchMode: false,
        onSearchPressed: _showCloudLibrary
            ? _enterLocalSearch
            : () => _onSearchPressed(false),
        showSearchButton: true,
        onCloseSearch: () => ref
            .read(userContentSearchProvider(SearchInType.bookmarks).notifier)
            .exitSearchMode(),
        onSearch: (query) => ref
            .read(userContentSearchProvider(SearchInType.bookmarks).notifier)
            .search(query),
        showFilterButton: false,
        filterActive: false,
        searchHint: context.l10n.bookmarks_searchHint,
        trailingActions: _showCloudLibrary
            ? _buildLocalAppBarActions()
            : const [],
      );
    }

    if (!useMobileWorkspace) {
      return null;
    }

    final activeTopic = _workspaceState.activeTopicTab;
    final hasOpenedTopics = _workspaceState.topicTabs.isNotEmpty;

    if (activeTopic != null) {
      if (widget.workspaceTopicPageBuilder == null) {
        return null;
      }
      return AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: 0,
        title: Row(
          children: [
            IconButton(
              key: const ValueKey('bookmark-workspace-mobile-back'),
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: _activateBookmarksTab,
              icon: const Icon(Symbols.arrow_back_rounded),
            ),
            IconButton(
              key: const ValueKey('bookmark-workspace-mobile-close'),
              tooltip: context.l10n.common_close,
              onPressed: _closeActiveWorkspaceTab,
              icon: const Icon(Symbols.close_rounded),
            ),
            Expanded(
              child: EmojiText(
                activeTopic.title,
                key: const ValueKey('bookmark-workspace-mobile-title-text'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            MobileWorkspaceCountButton(
              key: const ValueKey('bookmark-workspace-mobile-count-button'),
              count: _workspaceState.topicTabs.length,
              tooltip: _workspaceSwitcherLabel(
                _workspaceState.topicTabs.length,
              ),
              onPressed: _showWorkspaceSwitcher,
            ),
          ],
        ),
      );
    }

    return AppBar(
      leading: null,
      title: Text(
        context.l10n.bookmarks_title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      bottom: _buildLibraryTabBar(context),
      actions: [
        IconButton(
          icon: const Icon(Symbols.search_rounded),
          onPressed: _showCloudLibrary
              ? _enterLocalSearch
              : () => _onSearchPressed(true),
          tooltip: context.l10n.common_search,
        ),
        if (_showCloudLibrary) ..._buildLocalAppBarActions(),
        if (hasOpenedTopics)
          MobileWorkspaceCountButton(
            key: const ValueKey('bookmark-workspace-mobile-count-button'),
            count: _workspaceState.topicTabs.length,
            tooltip: _workspaceSwitcherLabel(_workspaceState.topicTabs.length),
            onPressed: _showWorkspaceSwitcher,
          ),
      ],
    );
  }

  List<Widget> _buildLocalAppBarActions() {
    final isSyncing = ref.watch(
      cloudBookmarksProvider.select((s) => s.isSyncing),
    );
    final hasAnyRemote =
        ref.watch(webDavConfigProvider.select((c) => c.isComplete)) ||
        ref.watch(notionConfigProvider.select((c) => c.isComplete));
    return [
      SwipeDismissiblePopupMenuButton<String>(
        tooltip: context.l10n.common_more,
        icon: isSyncing
            ? const LoadingSpinner(size: 18)
            : const Icon(Symbols.more_vert_rounded),
        onSelected: (action) {
          switch (action) {
            case 'sync':
              if (!isSyncing) _triggerQuickSync();
            case 'import':
              Navigator.of(context).push(
                InteractionPageRoute(
                  builder: (_) => const BookmarkMigrationPage(),
                ),
              );
            case 'settings':
              Navigator.of(context).push(
                InteractionPageRoute(
                  builder: (_) => const CloudBookmarkSettingsPage(),
                ),
              );
          }
        },
        itemBuilder: (ctx) => [
          if (hasAnyRemote)
            PopupMenuItem(
              value: 'sync',
              enabled: !isSyncing,
              child: Row(
                children: [
                  const Icon(Symbols.sync_rounded, size: 18),
                  const SizedBox(width: 10),
                  Text(ctx.l10n.bookmarkSync_syncNow),
                ],
              ),
            ),
          PopupMenuItem(
            value: 'import',
            child: Row(
              children: [
                const Icon(Symbols.move_to_inbox_rounded, size: 18),
                const SizedBox(width: 10),
                Text(ctx.l10n.bookmarkSync_importFromForum),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'settings',
            child: Row(
              children: [
                const Icon(Symbols.settings_rounded, size: 18),
                const SizedBox(width: 10),
                Text(ctx.l10n.bookmarkSync_settingsTitle),
              ],
            ),
          ),
        ],
      ),
    ];
  }

  int _workspaceActiveIndex() {
    if (_workspaceState.activeTabId == BookmarksWorkspaceState.bookmarksTabId) {
      return 0;
    }
    final topicIndex = _workspaceState.topicTabs.indexWhere(
      (tab) => tab.tabId == _workspaceState.activeTabId,
    );
    return topicIndex == -1 ? 0 : topicIndex + 1;
  }

  Widget _buildWorkspaceTopicPage(BookmarkWorkspaceTopicTab tab) {
    final showMobileWorkspaceChrome = _useMobileWorkspace(
      ref.read(preferencesProvider),
    );
    final parentActive =
        widget.isActive && _workspaceState.activeTabId == tab.tabId;
    final customBuilder = widget.workspaceTopicPageBuilder;
    final Widget page = customBuilder != null
        ? customBuilder(context, tab, parentActive)
        : TopicDetailPage(
            topicId: tab.topicId,
            initialTitle: tab.title,
            scrollToPostNumber: tab.scrollToPostNumber,
            initialBookmarkId: tab.bookmarkId,
            initialBookmarkName: tab.bookmarkName,
            initialBookmarkReminderAt: tab.bookmarkReminderAt,
            initialBookmarkableType: tab.bookmarkableType,
            embeddedMode: true,
            parentActive: parentActive,
            instanceId: tab.instanceId,
            onEmbeddedBack: showMobileWorkspaceChrome
                ? _activateBookmarksTab
                : null,
            onEmbeddedClose: showMobileWorkspaceChrome
                ? _closeActiveWorkspaceTab
                : null,
            embeddedTabCount: showMobileWorkspaceChrome
                ? _workspaceState.topicTabs.length
                : null,
            onEmbeddedShowTabs: showMobileWorkspaceChrome
                ? _showWorkspaceSwitcher
                : null,
            hideInlineHeaderTitle: showMobileWorkspaceChrome,
          );

    // 工作台激活话题页时底栏已强制隐藏（滑出屏外），但 extendBody 的
    // 底栏槽位恒定，body MediaQuery 的 padding.bottom 仍是底栏槽高 ——
    // 这里还原为系统真实安全区，让嵌入详情页（回复栏等）用足全屏
    return Builder(
      builder: (context) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            padding: mq.padding.copyWith(bottom: mq.viewPadding.bottom),
          ),
          child: page,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bookmarksAsync = ref.watch(bookmarksProvider);
    final bookmarksNotifier = ref.watch(bookmarksProvider.notifier);
    final preferences = ref.watch(preferencesProvider);
    final searchState = ref.watch(
      userContentSearchProvider(SearchInType.bookmarks),
    );
    final useWorkspace = _useWorkspace(preferences);
    final useMobileWorkspace = _useMobileWorkspace(preferences);
    final interceptWorkspacePop =
        useMobileWorkspace &&
        !searchState.isSearchMode &&
        _workspaceState.activeTabId != BookmarksWorkspaceState.bookmarksTabId;

    // 切换打开方式（_useMobileWorkspace 受 preferences 控制）时，同步底栏可见性。
    // 其它入口（widget.isActive 变化、工作区 tab 切换）已在 didUpdateWidget /
    // _activateBookmarksTab / openTopicTab 等显式调用 _syncMobileBottomBarVisibility。
    ref.listen<AppPreferences>(preferencesProvider, (previous, next) {
      if (previous == null) return;
      if (_useMobileWorkspace(previous) == _useMobileWorkspace(next)) return;
      _syncMobileBottomBarVisibility(workspaceState: _workspaceState);
    });

    ref.listen<AsyncValue<List<Topic>>>(bookmarksProvider, (_, next) {
      final topics = next.asData?.value;
      if (topics == null) {
        return;
      }
      final notifier = ref.read(bookmarkNameSuggestionsProvider.notifier);
      final bookmarksState = ref.read(bookmarksProvider.notifier);
      final isCompleteSnapshot =
          !ref.read(bookmarkSyncControllerProvider).isSyncing &&
          !bookmarksState.hasMore &&
          !bookmarksState.isLoadMoreFailed;
      notifier.seedFromTopics(topics, isCompleteSnapshot: isCompleteSnapshot);
    });

    // 嵌入底栏时响应快捷动作（仅活跃 tab 响应）
    ref.listen(navActionBusProvider, (_, event) {
      if (event == null || event.targetId != NavEntryIds.bookmarks) return;
      if (!widget.isActive) return;
      if (interceptWorkspacePop) {
        _activateBookmarksTab();
        return;
      }
      switch (event.action) {
        case NavAction.scrollToTop:
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
          break;
        case NavAction.refresh:
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
          _onRefresh();
          ref.resetNavScrollProgress(NavEntryIds.bookmarks);
          break;
      }
    });

    return PopScope(
      canPop:
          !searchState.isSearchMode &&
          !_isLocalSearchMode &&
          !interceptWorkspacePop,
      onPopInvokedWithResult: (bool didPop, dynamic result) {
        if (!didPop) {
          if (_isLocalSearchMode) {
            _exitLocalSearch();
            return;
          }
          if (searchState.isSearchMode) {
            ref
                .read(
                  userContentSearchProvider(SearchInType.bookmarks).notifier,
                )
                .exitSearchMode();
            return;
          }
          if (interceptWorkspacePop) {
            _activateBookmarksTab();
          }
        }
      },
      child: Scaffold(
        appBar: _buildAppBar(
          context,
          searchState,
          useWorkspace,
          useMobileWorkspace,
        ),
        body: useWorkspace
            ? _buildWorkspaceBody(
                context,
                bookmarksAsync,
                bookmarksNotifier,
                searchState,
                preferences,
                showDesktopTabBar: _useDesktopWorkspace(preferences),
              )
            : _buildBookmarksPane(
                context,
                bookmarksAsync,
                bookmarksNotifier,
                searchState,
                preferences,
                workspaceOpenEnabled: false,
              ),
      ),
    );
  }

  Widget _buildWorkspaceBody(
    BuildContext context,
    AsyncValue<List<Topic>> bookmarksAsync,
    BookmarksNotifier bookmarksNotifier,
    UserContentSearchState searchState,
    AppPreferences preferences, {
    required bool showDesktopTabBar,
  }) {
    final workspaceContent = IndexedStack(
      index: _workspaceActiveIndex(),
      children: [
        _buildBookmarksPane(
          context,
          bookmarksAsync,
          bookmarksNotifier,
          searchState,
          preferences,
          workspaceOpenEnabled: true,
          showInlineModeSwitch: showDesktopTabBar,
        ),
        for (final tab in _workspaceState.topicTabs)
          KeyedSubtree(
            key: ValueKey(tab.instanceId),
            child: _buildWorkspaceTopicPage(tab),
          ),
      ],
    );

    return Column(
      children: [
        if (showDesktopTabBar)
          BookmarksWorkspaceTabBar(
            activeTabId: _workspaceState.activeTabId,
            topicTabs: _workspaceState.topicTabs,
            bookmarksLabel: context.l10n.bookmarks_title,
            onBack: Navigator.of(context).canPop()
                ? () => Navigator.of(context).maybePop()
                : null,
            isSearchMode: searchState.isSearchMode || _isLocalSearchMode,
            onSearchTap: _showCloudLibrary
                ? _enterLocalSearch
                : () => _onSearchPressed(true),
            onBookmarksTap: () {
              setState(() {
                _workspaceState = _workspaceState.activateBookmarksTab();
              });
            },
            onTopicTap: (topicId) {
              setState(() {
                _workspaceState = _workspaceState.activateTopicTab(topicId);
              });
            },
            onTopicClose: (topicId) {
              setState(() {
                _workspaceState = _workspaceState.closeTopicTab(topicId);
              });
            },
            trailing: _showCloudLibrary
                ? _buildLocalAppBarActions()
                : const [],
          ),
        Expanded(child: workspaceContent),
      ],
    );
  }

  Widget _buildBookmarksPane(
    BuildContext context,
    AsyncValue<List<Topic>> bookmarksAsync,
    BookmarksNotifier bookmarksNotifier,
    UserContentSearchState searchState,
    AppPreferences preferences, {
    required bool workspaceOpenEnabled,
    bool showInlineModeSwitch = false,
  }) {
    final bookmarkNameSuggestions = ref.watch(bookmarkNameSuggestionsProvider);
    final bookmarkNameSuggestionsLoader = ref
        .read(bookmarkNameSuggestionsProvider.notifier)
        .ensureLoaded;
    final officialViewPrefs = ref.watch(officialBookmarkViewPrefsProvider);

    final officialList = BookmarksListContent(
      key: const PageStorageKey('forum-bookmarks'),
      bookmarksAsync: bookmarksAsync,
      bookmarkNameSuggestions: bookmarkNameSuggestions,
      bookmarkNameSuggestionsLoader: bookmarkNameSuggestionsLoader,
      scrollController: _scrollController,
      onRefresh: _onRefresh,
      onTap: _onBookmarkTap,
      onMiddleClick: _onBookmarkMiddleClick,
      enableLongPress: preferences.longPressPreview,
      showSummaryBar: !searchState.isSearchMode,
      selectedBookmarkName: _selectedBookmarkName,
      onSelectedBookmarkName: (value) {
        setState(() {
          _selectedBookmarkName = value;
        });
      },
      hasMore: bookmarksNotifier.hasMore,
      isLoadMoreFailed: bookmarksNotifier.isLoadMoreFailed,
      isLoadingMore: bookmarksNotifier.isLoadingMore,
      isLoadingAll: bookmarksNotifier.isLoadingAll,
      onLoadAll: () => bookmarksNotifier.loadAllPages(),
      onCancelLoadAll: bookmarksNotifier.cancelLoadAll,
      sortBy: officialViewPrefs.sortBy,
      onSortChanged: (nextSort) => ref
          .read(officialBookmarkViewPrefsProvider.notifier)
          .setSortBy(nextSort),
      pinnedBookmarkIds: officialViewPrefs.pinnedBookmarkIds,
      onTogglePinBookmark: _togglePinOfficialBookmark,
      syncState: ref.watch(bookmarkSyncControllerProvider),
      onRetrySync: () => ref
          .read(bookmarkSyncControllerProvider.notifier)
          .ensureFreshness(force: true),
      onRetryLoadMore: bookmarksNotifier.retryLoadMore,
      onEditBookmark: _editBookmark,
      onQuickRenameBookmark: _quickRenameBookmark,
      onClearReminder: _clearReminder,
      onDeleteBookmark: _deleteBookmark,
    );

    final mainContent = Column(
      children: [
        if (showInlineModeSwitch) _buildLibraryTabBar(context),
        Expanded(
          child: DirectionalTabBarView(
            controller: _libraryTabController,
            physics: _isLocalSearchMode && !showInlineModeSwitch
                ? const NeverScrollableScrollPhysics()
                : null,
            children: [
              scopeScrollSemantics(officialList),
              CloudBookmarksView(
                key: const PageStorageKey('local-bookmarks'),
                onOpenTopic: ({
                  required int topicId,
                  required String title,
                  int? scrollToPostNumber,
                }) {
                  if (workspaceOpenEnabled) {
                    _openWorkspaceTab(
                      topicId: topicId,
                      title: title,
                      scrollToPostNumber: scrollToPostNumber,
                    );
                  } else {
                    Navigator.of(context).push(
                      InteractionPageRoute(
                        builder: (_) => TopicDetailPage(
                          topicId: topicId,
                          initialTitle: title,
                          scrollToPostNumber: scrollToPostNumber,
                        ),
                      ),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );

    return Stack(
      children: [
        Offstage(
          offstage: searchState.isSearchMode,
          child: mainContent,
        ),
        if (searchState.isSearchMode)
          UserContentSearchView(
            inType: SearchInType.bookmarks,
            emptySearchHint: context.l10n.bookmarks_emptySearchHint,
            onOpenTopic: workspaceOpenEnabled
                ? ({
                    required int topicId,
                    required String title,
                    int? scrollToPostNumber,
                  }) {
                    ref
                        .read(
                          userContentSearchProvider(
                            SearchInType.bookmarks,
                          ).notifier,
                        )
                        .exitSearchMode();
                    _openWorkspaceTab(
                      topicId: topicId,
                      title: title,
                      scrollToPostNumber: scrollToPostNumber,
                    );
                  }
                : null,
          ),
      ],
    );
  }

  Future<void> _togglePinOfficialBookmark(Topic topic) async {
    final bookmarkId = topic.bookmarkId;
    if (bookmarkId == null) return;
    final pinned = await ref
        .read(officialBookmarkViewPrefsProvider.notifier)
        .togglePin(bookmarkId);
    if (!mounted) return;
    ToastService.showSuccess(
      pinned ? S.current.bookmarks_pinned : S.current.bookmarks_unpinned,
    );
  }

  Future<void> _editBookmark(Topic topic) async {
    final bookmarkId = topic.bookmarkId;
    if (bookmarkId == null) return;

    final result = await showBookmarkEditSheetWithCachedNames(
      context,
      ref,
      bookmarkId: bookmarkId,
      initialName: topic.bookmarkName,
      initialReminderAt: topic.bookmarkReminderAt,
      seedTopics: ref.read(bookmarksProvider).value ?? const [],
    );
    if (result == null || !mounted) return;

    final notifier = ref.read(bookmarksProvider.notifier);
    if (result.deleted) {
      final backup = await notifier.removeBookmarkOptimistically(bookmarkId);
      final deleteCompleted = result.deleteCompleted;
      if (deleteCompleted != null) {
        unawaited(
          deleteCompleted.then((succeeded) {
            if (succeeded) {
              unawaited(
                ref
                    .read(officialBookmarkViewPrefsProvider.notifier)
                    .removePinnedIfPresent(bookmarkId),
              );
              return;
            }
            if (!mounted) return;
            unawaited(
              notifier.restoreBookmark(backup, fallbackTopic: topic),
            );
          }),
        );
      } else {
        unawaited(
          ref
              .read(officialBookmarkViewPrefsProvider.notifier)
              .removePinnedIfPresent(bookmarkId),
        );
      }
    } else {
      notifier.updateBookmarkMeta(
        bookmarkId,
        name: result.name,
        clearName: result.name == null,
        reminderAt: result.reminderAt,
        clearReminderAt: result.reminderAt == null,
      );
    }
  }

  Future<void> _clearReminder(Topic topic) async {
    final bookmarkId = topic.bookmarkId;
    if (bookmarkId == null) return;

    try {
      await DiscourseService().clearBookmarkReminder(bookmarkId);
      if (!mounted) return;
      ref
          .read(bookmarksProvider.notifier)
          .updateBookmarkMeta(bookmarkId, clearReminderAt: true);
      ToastService.showSuccess(S.current.bookmarks_reminderCancelled);
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  Future<void> _deleteBookmark(Topic topic) async {
    final bookmarkId = topic.bookmarkId;
    if (bookmarkId == null) return;

    // 乐观删除:先移本地条目让列表立即响应;撤销窗口内暂不请求服务端,
    // 用户撤销或服务端失败时回滚。
    final notifier = ref.read(bookmarksProvider.notifier);
    final backup = await notifier.removeBookmarkOptimistically(bookmarkId);
    final deleted = await runUndoableDelete(
      message: S.current.bookmarks_deleted,
      commit: () async {
        try {
          await DiscourseService().deleteBookmark(bookmarkId);
          return true;
        } on DioException catch (_) {
          // 网络错误已由 ErrorInterceptor 处理
          return false;
        } catch (e, s) {
          AppErrorHandler.handleUnexpected(e, s);
          return false;
        }
      },
    );
    if (!deleted) {
      // 离开页面后也要回滚：缓存仓库不依赖页面存活
      await notifier.restoreBookmark(backup, fallbackTopic: topic);
      return;
    }
    if (!mounted) return;
    unawaited(
      ref
          .read(officialBookmarkViewPrefsProvider.notifier)
          .removePinnedIfPresent(bookmarkId),
    );
    ref.read(bookmarkNameSuggestionsProvider.notifier).markDirty();
  }

  Future<bool> _quickRenameBookmark(Topic topic, String? name) async {
    final bookmarkId = topic.bookmarkId;
    if (bookmarkId == null) return false;

    try {
      await DiscourseService().updateBookmark(
        bookmarkId,
        name: name?.trim() ?? '',
        reminderAt: topic.bookmarkReminderAt,
      );
      if (!mounted) return false;
      ref
          .read(bookmarksProvider.notifier)
          .updateBookmarkMeta(
            bookmarkId,
            name: name?.trim().isNotEmpty == true ? name!.trim() : null,
            clearName: name?.trim().isNotEmpty != true,
            reminderAt: topic.bookmarkReminderAt,
          );
      ref
          .read(bookmarkNameSuggestionsProvider.notifier)
          .markDirty(optimisticName: name);
      ToastService.showSuccess(S.current.common_bookmarkUpdated);
      return true;
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
      return false;
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
      return false;
    }
  }
}
