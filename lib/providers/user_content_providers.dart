import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/topic.dart';
import '../pages/bookmarks/bookmarks_models.dart';
import '../services/auth_session.dart';
import '../storage/bookmark_cache_dao.dart';
import '../utils/paged_async_notifier.dart';
import '../utils/pagination_helper.dart';
import 'bookmark_sync_controller.dart';
import 'bookmarks_repository.dart';
import 'core_providers.dart';
import 'theme_provider.dart';

final bookmarksPageLoaderProvider = Provider<BookmarkPageLoader>((ref) {
  final service = ref.read(discourseServiceProvider);
  return (page, limit) => service.getUserBookmarks(page: page, limit: limit);
});

/// 断网启动且缺 `current_user_cache` 时（`currentUserProvider` 为 `AsyncError` 且无缓存用户），
/// 在当前 [AuthSession] 世代仍有效且存在本地登录凭证时回退读取安全存储的用户名；
/// 明确登出（`AsyncData(null)`）绝不走此回退，严格返回 null。
Future<String?> _resolveOfflineLocalUsername(Ref ref) async {
  final authGeneration = AuthSession().generation;
  final service = ref.read(discourseServiceProvider);
  try {
    final hasLocalSession =
        service.isAuthenticated || await service.isLoggedIn();
    if (!ref.mounted ||
        !AuthSession().isValid(authGeneration) ||
        !hasLocalSession) {
      return null;
    }
    final localUsername = await service.getUsername();
    if (!ref.mounted || !AuthSession().isValid(authGeneration)) {
      return null;
    }
    final latest = ref.read(currentUserProvider);
    if (latest.hasValue && latest.value == null) {
      return null;
    }
    return (localUsername != null && localUsername.isNotEmpty)
        ? localUsername
        : null;
  } catch (_) {
    return null;
  }
}

/// 当前账号 username，作为本地书签/收藏等缓存的隔离键。
///
/// 派生自 [currentUserProvider]：
/// - 首值加载中通过 `ref.listen` + 落定标记等待首次解析，既避免无监听仅 `await .future` 时被依赖
///   变化标脏而挂起，又保证首值落定后切号/登出能同步 0-microtask 立即失效；
/// - 首值已落定时通过精准 `.select` 监听身份字段，同账号非身份字段（未读数/头像/状态）变化不重建；
/// - 资料加载失败且无本地缓存用户（`AsyncError` 且 `value == null`）时，若本地凭证与当前
///   [AuthSession] 有效则回退本地用户名，防止离线启动将已登录账号误映射到 `default`；
///   明确登出（`AsyncData(null)`）严格返回 null。
final currentUsernameProvider = FutureProvider<String?>((ref) async {
  final current = ref.read(currentUserProvider);
  if (!current.hasValue && !current.hasError) {
    // 仅在首次等待 currentUserProvider 初始加载期间抑制 invalidateSelf；
    // 一旦首值落定或转入离线本地凭据读取，后续明确登出或切号均立即触发失效解阻。
    var invalidateOnChange = false;
    ref.listen(
      currentUserProvider.select(
        (value) => (
          hasValue: value.hasValue,
          hasError: !value.hasValue && value.hasError,
          username: value.value?.username,
        ),
      ),
      (_, _) {
        if (invalidateOnChange) {
          ref.invalidateSelf();
        }
      },
    );
    try {
      final user = await ref.read(currentUserProvider.future);
      if (!ref.mounted) return null;
      final latest = ref.read(currentUserProvider);
      invalidateOnChange = true;
      final username = latest.hasValue
          ? latest.value?.username
          : user?.username;
      return (username != null && username.isNotEmpty) ? username : null;
    } catch (_) {
      if (!ref.mounted) return null;
      final latest = ref.read(currentUserProvider);
      invalidateOnChange = true;
      if (latest.hasValue) {
        final fallback = latest.value?.username;
        return (fallback != null && fallback.isNotEmpty) ? fallback : null;
      }
      if (!latest.hasError) {
        ref.invalidateSelf();
        return null;
      }
      final offline = await _resolveOfflineLocalUsername(ref);
      if (!ref.mounted) return null;
      final afterOffline = ref.read(currentUserProvider);
      if (afterOffline.hasValue) {
        final username = afterOffline.value?.username;
        return (username != null && username.isNotEmpty) ? username : null;
      }
      return offline;
    }
  }

  final selected = ref.watch(
    currentUserProvider.select(
      (value) => (
        hasValue: value.hasValue,
        hasError: !value.hasValue && value.hasError,
        username: value.value?.username,
      ),
    ),
  );
  if (selected.hasValue) {
    final username = selected.username;
    return (username != null && username.isNotEmpty) ? username : null;
  }
  if (selected.hasError) {
    return _resolveOfflineLocalUsername(ref);
  }
  return null;
});

/// 删除书签后的本地缓存写穿透(全入口统一收口):
/// 服务端 DELETE 成功后调用,把 Hive 里对应条目立刻删掉——否则要等
/// 下次对账才消失,期间书签列表仍展示已删条目(用户实测漏报)。
/// container 版签名:帖子脚等非 Consumer 场景用
/// ProviderScope.containerOf(context) 也能调。
Future<void> purgeBookmarkFromLocalCache(
  ProviderContainer container,
  int bookmarkId,
) {
  return container
      .read(bookmarkSyncControllerProvider.notifier)
      .purgeLocal(bookmarkId);
}

/// 添加/编辑书签成功后的静默保鲜(全入口统一收口):服务端按
/// updated_at DESC 返回,刚增改的条目必在第一页——拉一页 upsert 即可
/// 让书签列表立刻反映变化,不需要客户端拼 payload 写穿(列表 entry 的
/// payload 只有列表接口给得全,帖子页现场构造不现实)。
///
/// 委托给 [BookmarkSyncController.pullFirstPage],失败静默:下次对账会补上。
Future<void> refreshBookmarkListCacheSilently(ProviderContainer container) {
  return container
      .read(bookmarkSyncControllerProvider.notifier)
      .pullFirstPage();
}

/// 分页助手（所有用户内容列表共用）
final _topicPaginationHelper = PaginationHelpers.forTopics<Topic>(
  keyExtractor: (topic) => topic.id,
);

/// 浏览历史 Notifier (支持分页)
class BrowsingHistoryNotifier extends AsyncNotifier<List<Topic>>
    with PagedAsyncNotifierMixin<Topic> {
  @override
  Future<List<Topic>> build() async {
    resetPagingState();
    final service = ref.read(discourseServiceProvider);
    final response = await service.getBrowsingHistory(page: 0);
    if (!ref.mounted) return const <Topic>[];

    final result = _topicPaginationHelper.processRefresh(
      PaginationResult(items: response.topics, moreUrl: response.moreTopicsUrl),
    );
    return completePagedRefresh(PagedPage.fromPagination(result));
  }

  Future<void> refresh() async {
    await runPagedRefresh(() async {
      final service = ref.read(discourseServiceProvider);
      final response = await service.getBrowsingHistory(page: 0);

      final result = _topicPaginationHelper.processRefresh(
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );
      return PagedPage.fromPagination(result);
    });
  }

  Future<void> loadMore() async {
    await runPagedLoadMore((currentList, nextPage) async {
      final service = ref.read(discourseServiceProvider);
      final response = await service.getBrowsingHistory(page: nextPage);

      final currentState = PaginationState(items: currentList);
      final paginationResult = _topicPaginationHelper.processLoadMore(
        currentState,
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );

      return PagedPage.fromPagination(
        paginationResult,
        advancePage: response.topics.isNotEmpty,
      );
    });
  }

  Future<void> retryLoadMore() {
    return retryPagedLoadMore(loadMore);
  }
}

final browsingHistoryProvider =
    AsyncNotifierProvider.autoDispose<BrowsingHistoryNotifier, List<Topic>>(() {
      return BrowsingHistoryNotifier();
    });

/// 论坛书签 Notifier：轻量首屏缓存 + 在线按需分页。
///
/// 已移除后台自动全量翻页对账：
/// - 首屏从本地首屏缓存快速展示，并仅在进入列表后按节流刷第 0 页；
/// - 往下滚动时按需在线请求下一页（不再把整个论坛书签库扫进本地）；
/// - 分类、多标签与高级过滤能力由云端书签库（Notion / 飞书）独立承接。
class BookmarksNotifier extends AsyncNotifier<List<Topic>> {
  late BookmarksRepository _repo;
  String? _accountId;
  bool _isLoadingMore = false;
  bool _isLoadingAll = false;
  bool _cancelLoadAllRequested = false;
  bool _isLoadMoreFailed = false;
  bool _hasMoreRemote = true;
  int _nextRemotePage = 1;
  int _buildGeneration = 0;
  StreamSubscription<void>? _repoSubscription;

  /// 本地首屏缓存的 id 顺序（用于快速秒开与编辑写穿）。
  List<int> _orderedIds = const <int>[];

  /// 首屏展示窗口上限。
  static const int _pageSize = 20;

  /// 是否还有更多页可在线加载。
  bool get hasMore => _hasMoreRemote;

  /// 在线分页加载是否进行中。
  bool get isLoadingMore => _isLoadingMore;

  /// 是否正在一键加载全部论坛书签。
  bool get isLoadingAll => _isLoadingAll;

  /// 上一次 [loadMore] 是否失败。
  bool get isLoadMoreFailed => _isLoadMoreFailed;

  void _cancelRepoSubscription() {
    final subscription = _repoSubscription;
    _repoSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
  }

  @override
  Future<List<Topic>> build() async {
    final gen = ++_buildGeneration;
    _cancelRepoSubscription();
    ref.onDispose(() {
      if (_buildGeneration == gen) {
        _buildGeneration++;
      }
      _cancelRepoSubscription();
    });

    _repo = ref.read(bookmarksRepositoryProvider);
    final username = await ref.read(currentUsernameProvider.future);
    if (!ref.mounted || gen != _buildGeneration) {
      return const <Topic>[];
    }
    if (username == null) {
      _accountId = null;
      _hasMoreRemote = false;
      return const <Topic>[];
    }
    _accountId = username;
    _nextRemotePage = 1;
    _hasMoreRemote = true;
    _isLoadingMore = false;
    _isLoadingAll = false;
    _cancelLoadAllRequested = false;
    _isLoadMoreFailed = false;

    _repoSubscription = _repo.watch().listen((_) {
      if (!ref.mounted || gen != _buildGeneration) return;
      unawaited(_refreshFirstPageFromRepository(gen));
    });

    final orderedIds = await _repo.idsOrderedByUpdated(username);
    if (!ref.mounted || gen != _buildGeneration) {
      return const <Topic>[];
    }
    _orderedIds = orderedIds;

    // 仅轻刷首屏第 0 页（不再后台全量翻页对账）
    unawaited(
      ref.read(bookmarkSyncControllerProvider.notifier).ensureFreshness(),
    );

    return _hydrateFirstPage(username, gen);
  }

  Future<List<Topic>> _hydrateFirstPage(String accountId, int gen) async {
    final take = _orderedIds.length < _pageSize
        ? _orderedIds.length
        : _pageSize;
    final ids = _orderedIds.sublist(0, take);
    final records = await _repo.readByIds(accountId, ids);
    if (!ref.mounted || gen != _buildGeneration) {
      return const <Topic>[];
    }
    final list = records.map((r) => r.topic).toList(growable: false);
    if (list.isNotEmpty && list.length < _pageSize) {
      _hasMoreRemote = false;
    }
    return list;
  }

  Future<void> _refreshFirstPageFromRepository(int gen) async {
    final accountId = _accountId;
    if (accountId == null) return;
    final newIds = await _repo.idsOrderedByUpdated(accountId);
    if (!ref.mounted || gen != _buildGeneration) return;
    _orderedIds = newIds;
    final take = _orderedIds.length < _pageSize
        ? _orderedIds.length
        : _pageSize;
    final ids = _orderedIds.sublist(0, take);
    final records = await _repo.readByIds(accountId, ids);
    if (!ref.mounted || gen != _buildGeneration) return;
    final firstPage = records.map((r) => r.topic).toList(growable: false);
    final current = state.value ?? const <Topic>[];
    if (_nextRemotePage <= 1 || current.length <= _pageSize) {
      _hasMoreRemote = firstPage.length >= _pageSize;
      state = AsyncValue.data(firstPage);
      return;
    }
    // 用户已经翻过后续在线页时，合并更新首屏并保留后续已翻页条目
    final firstKeys = {for (final t in firstPage) bookmarkTopicIdentity(t)};
    final tail = current
        .where((t) => !firstKeys.contains(bookmarkTopicIdentity(t)))
        .toList(growable: false);
    state = AsyncValue.data(List<Topic>.unmodifiable([...firstPage, ...tail]));
  }

  /// 下拉刷新：拉取最新第 0 页并重置在线翻页游标。
  Future<void> refresh() async {
    _cancelLoadAllRequested = true;
    _nextRemotePage = 1;
    _hasMoreRemote = true;
    _isLoadMoreFailed = false;
    await ref.read(bookmarkSyncControllerProvider.notifier).pullFirstPage();
  }

  /// 在线按需加载下一页论坛书签（不再依赖本地全量对账）。
  Future<void> loadMore() async {
    final accountId = _accountId;
    if (accountId == null) return;
    if (_isLoadingMore || !_hasMoreRemote) return;
    final gen = _buildGeneration;

    _isLoadingMore = true;
    _isLoadMoreFailed = false;
    _emit();
    try {
      final loader = ref.read(bookmarksPageLoaderProvider);
      final response = await loader(_nextRemotePage, _pageSize);
      if (!ref.mounted || gen != _buildGeneration) return;

      final current = state.value ?? const <Topic>[];
      final seenKeys = {for (final t in current) bookmarkTopicIdentity(t)};
      final appended = <Topic>[];
      for (final topic in response.topics) {
        if (seenKeys.add(bookmarkTopicIdentity(topic))) {
          appended.add(topic);
        }
      }

      final hasMoreUrl =
          response.moreTopicsUrl != null && response.moreTopicsUrl!.isNotEmpty;
      if (appended.isEmpty || !hasMoreUrl) {
        _hasMoreRemote = false;
      } else {
        _nextRemotePage++;
      }

      if (appended.isNotEmpty) {
        state = AsyncValue.data(
          List<Topic>.unmodifiable([...current, ...appended]),
        );
      }
    } catch (_) {
      if (!ref.mounted || gen != _buildGeneration) return;
      _isLoadMoreFailed = true;
      _emit();
    } finally {
      if (ref.mounted && gen == _buildGeneration) {
        _isLoadingMore = false;
        _emit();
      }
    }
  }

  /// 上一次 [loadMore] 失败时让用户点击"重试"。
  void retryLoadMore() {
    if (_isLoadingMore) return;
    if (!_isLoadMoreFailed) return;
    unawaited(loadMore());
  }

  /// 用户主动触发：逐页加载剩余全部论坛书签（用于补全分类汇总与列表，可随时取消）。
  ///
  /// 仅拉取书签元数据列表，不抓帖子正文；每页之间保留温和间隔避免触发限流。
  Future<void> loadAllPages({
    Duration pageDelay = const Duration(milliseconds: 250),
  }) async {
    if (_isLoadingAll || !_hasMoreRemote) return;
    if (_accountId == null) return;
    final gen = _buildGeneration;
    _isLoadingAll = true;
    _cancelLoadAllRequested = false;
    _isLoadMoreFailed = false;
    _emit();

    try {
      while (ref.mounted &&
          gen == _buildGeneration &&
          _hasMoreRemote &&
          !_cancelLoadAllRequested) {
        await loadMore();
        if (!ref.mounted ||
            gen != _buildGeneration ||
            !_hasMoreRemote ||
            _cancelLoadAllRequested ||
            _isLoadMoreFailed) {
          break;
        }
        if (pageDelay > Duration.zero) {
          await Future<void>.delayed(pageDelay);
        }
      }
    } finally {
      if (gen == _buildGeneration) {
        _isLoadingAll = false;
        _cancelLoadAllRequested = false;
        if (ref.mounted) _emit();
      }
    }
  }

  /// 中断正在进行的 [loadAllPages]，已加载的页面保留在列表中。
  void cancelLoadAll() {
    if (!_isLoadingAll) return;
    _cancelLoadAllRequested = true;
    _emit();
  }

  /// 本地写穿透:编辑书签元数据(name / reminderAt)后调用,写入 repository。
  /// 实际 UI 刷新由 repository.watch 推送。
  Future<void> applyLocalEditResult(
    int bookmarkId, {
    required String? name,
    required DateTime? reminderAt,
  }) async {
    final accountId = _accountId;
    if (accountId == null) return;
    await _repo.applyMetadataChange(
      accountId,
      bookmarkId,
      name: name,
      reminderAt: reminderAt,
      bookmarkUpdatedAt: DateTime.now().toUtc(),
    );
  }

  /// 本地写穿透:删除书签后调用。
  Future<void> removeBookmarkLocally(int bookmarkId) async {
    _removeFromStateMemory(bookmarkId);
    final accountId = _accountId;
    if (accountId == null) return;
    await _repo.deleteOne(accountId, bookmarkId);
  }

  /// 乐观删除:先移内存列表与本地缓存(列表立即响应,含在线翻页条目),返回备份 entry 供失败回滚。
  Future<BookmarkCacheEntry?> removeBookmarkOptimistically(
    int bookmarkId,
  ) async {
    _removeFromStateMemory(bookmarkId);
    final accountId = _accountId;
    if (accountId == null) return null;
    final backup = await _repo.findOne(accountId, bookmarkId);
    await _repo.deleteOne(accountId, bookmarkId);
    return backup;
  }

  /// 乐观删除失败后的回滚:把备份 entry 写回本地缓存；若原条目不在首屏缓存中
  /// (在线翻页条目)则按 [fallbackTopic] 直接恢复到当前列表。
  Future<void> restoreBookmark(
    BookmarkCacheEntry? backup, {
    Topic? fallbackTopic,
  }) async {
    if (backup != null) {
      final accountId = _accountId;
      if (accountId != null) {
        await _repo.upsertOne(accountId, backup);
        return;
      }
    }
    if (fallbackTopic != null && ref.mounted) {
      final current = state.value ?? const <Topic>[];
      final key = bookmarkTopicIdentity(fallbackTopic);
      if (!current.any((t) => bookmarkTopicIdentity(t) == key)) {
        state = AsyncValue.data(
          List<Topic>.unmodifiable([fallbackTopic, ...current]),
        );
      }
    }
  }

  void _removeFromStateMemory(int bookmarkId) {
    if (!ref.mounted) return;
    final current = state.value;
    if (current == null) return;
    final next = current
        .where((t) => t.bookmarkId != bookmarkId)
        .toList(growable: false);
    if (next.length != current.length) {
      state = AsyncValue.data(List<Topic>.unmodifiable(next));
    }
  }

  /// 兼容旧 API:同步移除本地某条书签(实际异步写入 repository)。
  void removeBookmarkById(int bookmarkId) {
    unawaited(removeBookmarkLocally(bookmarkId));
  }

  /// 兼容旧 API:更新本地某条书签的元数据。
  void updateBookmarkMeta(
    int bookmarkId, {
    String? name,
    DateTime? reminderAt,
    bool clearName = false,
    bool clearReminderAt = false,
  }) {
    unawaited(
      applyLocalEditResult(
        bookmarkId,
        name: clearName ? null : name,
        reminderAt: clearReminderAt ? null : reminderAt,
      ),
    );
  }

  void _emit() {
    if (!ref.mounted) return;
    final current = state.value;
    if (current == null) return;
    // 重新打包同一个 list 让监听 notifier 状态的 widget 感知到状态字段变化。
    state = AsyncValue.data(List<Topic>.unmodifiable(current));
  }
}

final bookmarksProvider =
    AsyncNotifierProvider.autoDispose<BookmarksNotifier, List<Topic>>(() {
      return BookmarksNotifier();
    });

/// 我的话题 Notifier (支持分页)
class MyTopicsNotifier extends AsyncNotifier<List<Topic>>
    with PagedAsyncNotifierMixin<Topic> {
  @override
  Future<List<Topic>> build() async {
    resetPagingState();
    final service = ref.read(discourseServiceProvider);
    final response = await service.getUserCreatedTopics(page: 0);
    if (!ref.mounted) return const <Topic>[];

    final result = _topicPaginationHelper.processRefresh(
      PaginationResult(items: response.topics, moreUrl: response.moreTopicsUrl),
    );
    return completePagedRefresh(PagedPage.fromPagination(result));
  }

  Future<void> refresh() async {
    await runPagedRefresh(() async {
      final service = ref.read(discourseServiceProvider);
      final response = await service.getUserCreatedTopics(page: 0);

      final result = _topicPaginationHelper.processRefresh(
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );
      return PagedPage.fromPagination(result);
    });
  }

  Future<void> loadMore() async {
    await runPagedLoadMore((currentList, nextPage) async {
      final service = ref.read(discourseServiceProvider);
      final response = await service.getUserCreatedTopics(page: nextPage);

      final currentState = PaginationState(items: currentList);
      final paginationResult = _topicPaginationHelper.processLoadMore(
        currentState,
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );

      return PagedPage.fromPagination(
        paginationResult,
        advancePage: response.topics.isNotEmpty,
      );
    });
  }

  Future<void> retryLoadMore() {
    return retryPagedLoadMore(loadMore);
  }
}

final myTopicsProvider =
    AsyncNotifierProvider.autoDispose<MyTopicsNotifier, List<Topic>>(() {
      return MyTopicsNotifier();
    });

/// 私信筛选类型
enum PrivateMessageFilter { inbox, sent, archive }

/// 私信列表 Notifier 基类 (支持分页)
abstract class PrivateMessagesNotifier extends AsyncNotifier<List<Topic>>
    with PagedAsyncNotifierMixin<Topic> {
  Future<TopicListResponse> fetch(int page);

  @override
  Future<List<Topic>> build() async {
    resetPagingState();
    final response = await fetch(0);
    if (!ref.mounted) return const <Topic>[];

    final result = _topicPaginationHelper.processRefresh(
      PaginationResult(items: response.topics, moreUrl: response.moreTopicsUrl),
    );
    return completePagedRefresh(PagedPage.fromPagination(result));
  }

  Future<void> refresh() async {
    await runPagedRefresh(() async {
      final response = await fetch(0);

      final result = _topicPaginationHelper.processRefresh(
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );
      return PagedPage.fromPagination(result);
    });
  }

  Future<void> loadMore() async {
    await runPagedLoadMore((currentList, nextPage) async {
      final response = await fetch(nextPage);

      final currentState = PaginationState<Topic>(items: currentList);
      final paginationResult = _topicPaginationHelper.processLoadMore(
        currentState,
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );

      return PagedPage.fromPagination(
        paginationResult,
        advancePage: response.topics.isNotEmpty,
      );
    });
  }

  Future<void> retryLoadMore() {
    return retryPagedLoadMore(loadMore);
  }
}

class _PmInboxNotifier extends PrivateMessagesNotifier {
  @override
  Future<TopicListResponse> fetch(int page) =>
      ref.read(discourseServiceProvider).getPrivateMessages(page: page);
}

class _PmSentNotifier extends PrivateMessagesNotifier {
  @override
  Future<TopicListResponse> fetch(int page) =>
      ref.read(discourseServiceProvider).getPrivateMessagesSent(page: page);
}

class _PmArchiveNotifier extends PrivateMessagesNotifier {
  @override
  Future<TopicListResponse> fetch(int page) =>
      ref.read(discourseServiceProvider).getPrivateMessagesArchive(page: page);
}

final pmInboxProvider =
    AsyncNotifierProvider.autoDispose<_PmInboxNotifier, List<Topic>>(
      () => _PmInboxNotifier(),
    );
final pmSentProvider =
    AsyncNotifierProvider.autoDispose<_PmSentNotifier, List<Topic>>(
      () => _PmSentNotifier(),
    );
final pmArchiveProvider =
    AsyncNotifierProvider.autoDispose<_PmArchiveNotifier, List<Topic>>(
      () => _PmArchiveNotifier(),
    );

// ── 论坛书签本地置顶与排序偏好 ────────────────────────────────────────

/// 论坛书签视图的本地置顶列表与排序方式（按账号隔离置顶，排序全局持久）。
class OfficialBookmarkViewPrefs {
  const OfficialBookmarkViewPrefs({
    this.sortBy = OfficialBookmarkSortBy.defaultOrder,
    this.pinnedBookmarkIds = const <int>[],
  });

  final OfficialBookmarkSortBy sortBy;

  /// 按最近置顶优先排序的 `bookmarkId` 列表。
  final List<int> pinnedBookmarkIds;

  bool isPinned(int? bookmarkId) =>
      bookmarkId != null && pinnedBookmarkIds.contains(bookmarkId);

  OfficialBookmarkViewPrefs copyWith({
    OfficialBookmarkSortBy? sortBy,
    List<int>? pinnedBookmarkIds,
  }) {
    return OfficialBookmarkViewPrefs(
      sortBy: sortBy ?? this.sortBy,
      pinnedBookmarkIds: pinnedBookmarkIds ?? this.pinnedBookmarkIds,
    );
  }
}

class OfficialBookmarkViewPrefsNotifier
    extends Notifier<OfficialBookmarkViewPrefs> {
  static const String _kSortPrefKey = 'official_bookmark_sort_v1';
  static const String _kPinnedPrefix = 'official_bookmark_pinned_ids_v1_';

  String? _accountId;

  @override
  OfficialBookmarkViewPrefs build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final savedSort = OfficialBookmarkSortBy.fromCode(
      prefs.getString(_kSortPrefKey),
    );

    ref.listen<AsyncValue<String?>>(currentUsernameProvider, (prev, next) {
      final name = next.value;
      if (name != _accountId) {
        _accountId = name;
        state = state.copyWith(pinnedBookmarkIds: _readPins(name));
      }
    });

    final current = ref.read(currentUsernameProvider).value;
    _accountId = current;
    if (current != null && current.isNotEmpty) {
      return OfficialBookmarkViewPrefs(
        sortBy: savedSort,
        pinnedBookmarkIds: _readPins(current),
      );
    }

    unawaited(_hydratePinsAsync());
    return OfficialBookmarkViewPrefs(sortBy: savedSort);
  }

  Future<void> _hydratePinsAsync() async {
    final name = await ref.read(currentUsernameProvider.future);
    if (!ref.mounted) return;
    _accountId = name;
    state = state.copyWith(pinnedBookmarkIds: _readPins(name));
  }

  List<int> _readPins(String? accountId) {
    if (accountId == null || accountId.isEmpty) return const <int>[];
    final prefs = ref.read(sharedPreferencesProvider);
    final raw = prefs.getStringList('$_kPinnedPrefix$accountId');
    if (raw == null || raw.isEmpty) return const <int>[];
    final ids = <int>[];
    for (final s in raw) {
      final parsed = int.tryParse(s);
      if (parsed != null && !ids.contains(parsed)) {
        ids.add(parsed);
      }
    }
    return List<int>.unmodifiable(ids);
  }

  Future<String?> _resolveAccountId() async {
    final cached = _accountId;
    if (cached != null && cached.isNotEmpty) return cached;
    final name = await ref.read(currentUsernameProvider.future);
    if (!ref.mounted) return null;
    _accountId = name;
    return name;
  }

  void setSortBy(OfficialBookmarkSortBy sortBy) {
    if (state.sortBy == sortBy) return;
    state = state.copyWith(sortBy: sortBy);
    unawaited(
      ref
          .read(sharedPreferencesProvider)
          .setString(_kSortPrefKey, sortBy.code),
    );
  }

  /// 切换指定论坛书签的本地置顶状态，返回切换后的置顶结果。
  Future<bool> togglePin(int bookmarkId) async {
    final next = List<int>.from(state.pinnedBookmarkIds);
    final bool pinnedNow;
    if (next.remove(bookmarkId)) {
      pinnedNow = false;
    } else {
      next.insert(0, bookmarkId);
      pinnedNow = true;
    }
    final frozen = List<int>.unmodifiable(next);
    state = state.copyWith(pinnedBookmarkIds: frozen);

    final accountId = await _resolveAccountId();
    if (!ref.mounted) return pinnedNow;
    if (accountId != null && accountId.isNotEmpty) {
      await ref
          .read(sharedPreferencesProvider)
          .setStringList(
            '$_kPinnedPrefix$accountId',
            [for (final id in frozen) '$id'],
          );
    }
    return pinnedNow;
  }

  /// 删除书签后顺手清理本地置顶记录。
  Future<void> removePinnedIfPresent(int bookmarkId) async {
    if (!state.pinnedBookmarkIds.contains(bookmarkId)) return;
    final next = List<int>.unmodifiable(
      state.pinnedBookmarkIds.where((id) => id != bookmarkId),
    );
    state = state.copyWith(pinnedBookmarkIds: next);
    final accountId = await _resolveAccountId();
    if (!ref.mounted) return;
    if (accountId != null && accountId.isNotEmpty) {
      await ref
          .read(sharedPreferencesProvider)
          .setStringList(
            '$_kPinnedPrefix$accountId',
            [for (final id in next) '$id'],
          );
    }
  }
}

final officialBookmarkViewPrefsProvider =
    NotifierProvider<
      OfficialBookmarkViewPrefsNotifier,
      OfficialBookmarkViewPrefs
    >(OfficialBookmarkViewPrefsNotifier.new);
