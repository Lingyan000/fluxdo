import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/notification.dart';
import '../utils/paged_async_notifier.dart';
import '../utils/pagination_helper.dart';
import 'core_providers.dart';

/// 通知列表的已读状态筛选，[query] 为服务端 `filter` 参数
enum NotificationReadFilter {
  all(null),
  unread('unread'),
  read('read');

  const NotificationReadFilter(this.query);
  final String? query;
}

/// 最近、分类和历史列表共用同一套已读同步。请求期间推送的新通知不在快照中。
abstract class NotificationReadListNotifier
    extends AsyncNotifier<List<DiscourseNotification>> {
  bool _reloadAfterRead = false;

  bool takeReadReload() {
    final reload = _reloadAfterRead;
    _reloadAfterRead = false;
    return reload;
  }

  Set<int>? unreadIds(Set<int>? typeIds) {
    final list = state.value;
    if (list == null || state.isLoading) return null;
    return {
      for (final n in list)
        if (!n.read &&
            (typeIds == null || typeIds.contains(n.notificationType.id)))
          n.id,
    };
  }

  void markLocalRead(Set<int>? ids) {
    // 点击时或回执时尚在加载，或中途才打开的列表，都可能读到旧快照。
    // 重新读取时不能合并到旧请求，也不能推进已看位置。
    if (ids == null || state.isLoading) {
      _reloadAfterRead = true;
      ref.invalidateSelf(asReload: true);
      return;
    }
    state.whenData((list) {
      if (!list.any((n) => !n.read && ids.contains(n.id))) return;
      state = AsyncValue.data([
        for (final n in list)
          if (!n.read && ids.contains(n.id)) n.copyWith(read: true) else n,
      ]);
    });
  }
}

/// 通知列表 Notifier (支持分页和刷新，用于历史通知页面)
/// autoDispose：离开页面后自动清除，下次进入重新加载
class NotificationListNotifier extends NotificationReadListNotifier
    with PagedAsyncNotifierMixin<DiscourseNotification> {
  NotificationListNotifier(this.filter);

  final NotificationReadFilter filter;
  int _totalRows = 0;

  /// 分页助手
  static final _paginationHelper =
      PaginationHelpers.forNotifications<DiscourseNotification>(
        keyExtractor: (n) => n.id,
      );

  Future<PagedPage<DiscourseNotification>> _loadFirstPage({
    bool allowCoalescing = false,
  }) async {
    final requestRef = ref;
    final service = requestRef.read(discourseServiceProvider);
    final response = await service.getNotifications(
      filter: filter.query,
      allowCoalescing: allowCoalescing,
    );
    if (requestRef.mounted) _totalRows = response.totalRowsNotifications;
    return PagedPage(
      items: response.notifications,
      hasMore: response.notifications.length < response.totalRowsNotifications,
    );
  }

  @override
  Future<List<DiscourseNotification>> build() async {
    resetPagingState();
    final requestRef = ref;
    final page = await _loadFirstPage(allowCoalescing: !takeReadReload());
    return requestRef.mounted ? completePagedRefresh(page) : page.items;
  }

  /// 刷新列表（手动下拉刷新不合并在途旧请求，确保拿到最新快照）
  Future<void> refresh() async {
    await runPagedRefresh(() => _loadFirstPage(allowCoalescing: false));
  }

  /// 加载更多
  Future<void> loadMore() async {
    await runPagedLoadMore((currentList, _) async {
      final offset = currentList.length;

      final service = ref.read(discourseServiceProvider);
      final response = await service.getNotifications(
        offset: offset,
        filter: filter.query,
      );

      final currentState = PaginationState(items: currentList);
      final paginationResult = _paginationHelper.processLoadMore(
        currentState,
        PaginationResult(items: response.notifications, totalRows: _totalRows),
      );

      return PagedPage(
        items: paginationResult.items,
        hasMore: response.notifications.isNotEmpty && paginationResult.hasMore,
      );
    });
  }

  /// 手动重试加载更多
  Future<void> retryLoadMore() {
    return retryPagedLoadMore(loadMore);
  }

  /// 标记单个通知为已读。「未读」筛选下也只改样式不移除，避免列表跳动。
  void markAsRead(int notificationId) {
    state.whenData((list) {
      state = AsyncValue.data(
        list.map((n) {
          if (n.id == notificationId && !n.read) {
            return n.copyWith(read: true);
          }
          return n;
        }).toList(),
      );
    });
  }
}

final notificationListProvider = AsyncNotifierProvider.family
    .autoDispose<
      NotificationListNotifier,
      List<DiscourseNotification>,
      NotificationReadFilter
    >(NotificationListNotifier.new);
