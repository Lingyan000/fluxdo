import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/pending_post.dart';
import '../storage/app_database.dart';
import 'core_providers.dart';
import 'bookmark_name_suggestions_provider.dart';
import 'bookmark_sync_controller.dart';
import 'notification_list_provider.dart';
import 'recent_notifications_provider.dart';
import 'topic_list/topic_list_provider.dart';
import 'topic_list/filter_provider.dart';
import 'topic_list/sort_provider.dart';
import 'topic_list/tab_state_provider.dart';
import 'pinned_categories_provider.dart';
import 'search_provider.dart';
import 'user_content_providers.dart';
import 'category_provider.dart';
import 'message_bus/notification_providers.dart';
import 'message_bus/pm_tracking_providers.dart';
import 'message_bus/session_channel_providers.dart';
import 'message_bus/topic_tracking_providers.dart';
import 'ldc_providers.dart';
import 'cdk_providers.dart';
import 'directory_providers.dart';
import '../modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';

class AppStateRefresher {
  AppStateRefresher._();

  static DateTime? _lastRefreshTime;

  /// 调用方用 [ProviderScope.containerOf] 取 container 后传入，
  /// 避免 [Future.delayed] 闭包持有的 [WidgetRef] 在延迟期间随 widget unmount 失效，
  /// 进而抛 StateError 中断后续 invalidate（曾导致登录后 ProfilePage 卡 loading）。
  static void refreshAll(ProviderContainer container) {
    // 去抖：2 秒内重复调用直接跳过（如 authStateProvider listener + _goToLogin 同时触发）
    final now = DateTime.now();
    if (_lastRefreshTime != null && now.difference(_lastRefreshTime!) < const Duration(seconds: 2)) {
      return;
    }
    _lastRefreshTime = now;

    // 第一批：主页渲染必需（用户信息 + 分类 + 话题列表）
    for (final refresh in _coreRefreshers) {
      refresh(container);
    }
    _refreshTopicTabs(container);
    // 切号或重新登录刷新后，关闭不属于当前账号的旧账号 Hive Box（同账号刷新保留）
    unawaited(() async {
      try {
        final user = await container.read(currentUserProvider.future);
        await AppDatabase.closeAccountBoxes(keepAccountId: user?.username);
      } catch (_) {
        // 容器销毁或拉取当前用户失败时忽略清理异常
      }
    }());
    // 第二批：延迟 1 秒执行，避免并发请求过多触发风控
    Future.delayed(const Duration(seconds: 1), () {
      for (final refresh in _deferredRefreshers) {
        refresh(container);
      }
    });
  }

  static Future<void> resetForLogout(ProviderContainer container) async {
    container.read(currentUserProvider.notifier).clearCache();
    container.read(userSummaryProvider.notifier).clearCache();
    container.read(connectStatsProvider.notifier).clearCache();
    container.read(bookmarkNameSuggestionsProvider.notifier).clearCache();
    container.read(recentSearchesProvider.notifier).clearCache();
    final clearVisits = container
        .read(recentlyViewedTopicsProvider.notifier)
        .clearCache();
    container.read(bookmarkSyncControllerProvider.notifier).reset();
    PendingReplyTargetRegistry.clear();
    // 登出时 invalidate 所有（不会发请求，因为数据被清空了）
    for (final refresh in _coreRefreshers) {
      refresh(container);
    }
    for (final refresh in _deferredRefreshers) {
      refresh(container);
    }
    // 重置筛选/排序/标签，并释放所有已实例化的话题列表与标签筛选状态
    container.read(topicFilterProvider.notifier).setFilter(TopicListFilter.latest);
    container.read(topicSortOrderProvider.notifier).setOrder(TopicSortOrder.defaultOrder);
    container.read(topicSortAscendingProvider.notifier).setAscending(false);
    final pinnedIds = container.read(pinnedCategoriesProvider);
    final allTabIds = <int?>{
      null,
      ...pinnedIds,
      ...TopicListNotifier.activeCategoryIds,
    };
    for (final id in allTabIds) {
      if (container.read(tabTagsProvider(id).exists)) {
        container.invalidate(tabTagsProvider(id));
      }
      final listProvider = topicListProvider(id);
      if (container.read(listProvider.exists)) {
        container.read(listProvider.notifier).releaseForLogout();
        container.invalidate(listProvider);
      }
    }
    container.read(activeCategorySlugsProvider.notifier).reset();
    try {
      await clearVisits;
      await container.read(ldcUserInfoProvider.notifier).disable();
      await container.read(cdkUserInfoProvider.notifier).disable();
      await container.read(metaversePluginsProvider.notifier).signOutAll();
    } finally {
      // 登出后统一关闭旧账号打开的全部账号级 Hive Box，释放文件句柄与内存缓存
      await AppDatabase.closeAccountBoxes();
    }
  }

  /// 刷新话题列表各 tab
  /// 只刷新当前 tab，非活跃 tab 标记 stale，切换到时才刷新
  static void _refreshTopicTabs(ProviderContainer container) {
    final currentCategoryId = container.read(currentTabCategoryIdProvider);
    container.invalidate(topicListProvider(currentCategoryId));

    // 非当前 tab 标记 stale，不发请求
    final pinnedIds = container.read(pinnedCategoriesProvider);
    final staleTabs = <int?>{};
    for (final categoryId in [null, ...pinnedIds]) {
      if (categoryId == currentCategoryId) continue;
      staleTabs.add(categoryId);
    }
    container.read(staleTabsProvider.notifier).state = staleTabs;
  }

  /// 第一批：主页渲染必需的 provider
  /// 用户信息、分类列表（tab 栏依赖）
  static final List<void Function(ProviderContainer container)>
      _coreRefreshers = [
    (c) => c.invalidate(currentUserProvider),
    (c) => c.invalidate(recentNotificationsProvider),
    (c) => c.invalidate(categoriesProvider),
    (c) => c.invalidate(topicTrackingStateMetaProvider),
    (c) => c.invalidate(topicTrackingStateProvider),
  ];

  /// 第二批：非首屏必需，延迟执行以降低并发请求量
  static final List<void Function(ProviderContainer container)>
      _deferredRefreshers = [
    (c) => c.invalidate(userSummaryProvider),
    (c) => c.invalidate(notificationListProvider),
    (c) => c.invalidate(tagsProvider),
    (c) => c.invalidate(canTagTopicsProvider),
    (c) {
      final activeSlugs = c.read(activeCategorySlugsProvider);
      for (final slug in activeSlugs) {
        c.invalidate(categoryTopicsProvider(slug));
      }
    },
    (c) => c.invalidate(browsingHistoryProvider),
    (c) => c.invalidate(bookmarksProvider),
    (c) => c.invalidate(myTopicsProvider),
    (c) => c.invalidate(notificationCountStateProvider),
    (c) => c.invalidate(notificationChannelProvider),
    (c) => c.invalidate(notificationAlertChannelProvider),
    (c) => c.invalidate(logoutChannelProvider),
    (c) => c.invalidate(pmTrackingProvider),
    (c) => c.invalidate(doNotDisturbProvider),
    (c) => c.invalidate(userStatusProvider),
    (c) => c.invalidate(userDraftCountProvider),
    (c) => c.invalidate(reviewableCountsProvider),
    (c) => c.invalidate(messageBusInitProvider),
    (c) => c.invalidate(ldcUserInfoProvider),
    (c) => c.invalidate(cdkUserInfoProvider),
    (c) => c.invalidate(connectStatsProvider),
    (c) => c.invalidate(recentSearchesProvider),
  ];
}
