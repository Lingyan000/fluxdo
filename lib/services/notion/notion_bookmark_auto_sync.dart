import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/cloud_bookmark.dart';
import '../../models/topic.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/export_history_provider.dart';
import '../../providers/notion_config_provider.dart';
import '../../services/toast_service.dart';
import '../../storage/export_history_dao.dart';
import 'notion_config.dart';

/// 论坛书签后的可选联动触发器：
/// 1. 若用户开启了「收藏论坛书签时自动收入本地收藏」（默认关闭），静默记入本地收藏，
///    并按「同时保存离线正文」开关（默认开启）保存正文；
/// 2. 若用户配置了 Notion 并开启「加入书签时自动同步到 Notion」，推送到 Notion。
///
/// 优先复用当前页内存中的 [TopicDetail] / [Post]，避免重复请求 L 站。
/// 全链路自首个 `await` 前固定原账号与认证代际：详情返回前若切号/登出直接中止，
/// Notion 返回后若切号/登出仅显式写回原账号本地库与导出历史，绝不污染新账号。
class NotionBookmarkAutoSync {
  NotionBookmarkAutoSync._();

  /// 正在执行自动同步的 `(accountId:topicId:postId)` 集合，防止短时间重复触发并发请求与重复提示。
  static final Set<String> _inFlightKeys = <String>{};

  static String _keyOf(String accountId, int topicId, [int? postId]) =>
      '${accountId.toLowerCase()}:$topicId:${postId ?? 0}';

  /// 在发起论坛书签请求（首个 `await`）之前捕获原账号与认证代际上下文。
  static BookmarkAccountContext? captureAccountContext(WidgetRef ref) {
    if (!ref.context.mounted) return null;
    final container = ProviderScope.containerOf(ref.context, listen: false);
    return captureAccountContextForContainer(container);
  }

  /// 使用 [ProviderContainer] 同步捕获原账号与认证代际上下文。
  static BookmarkAccountContext captureAccountContextForContainer(
    ProviderContainer container,
  ) {
    return container.read(cloudBookmarksProvider.notifier).captureAccountContext();
  }

  /// 校验先前捕获的 [accountContext] 当前是否仍然有效。
  static bool isAccountContextValid(
    WidgetRef ref,
    BookmarkAccountContext? accountContext,
  ) {
    if (accountContext == null || !ref.context.mounted) return false;
    final container = ProviderScope.containerOf(ref.context, listen: false);
    return isAccountContextValidForContainer(container, accountContext);
  }

  /// 使用 [ProviderContainer] 校验 [accountContext] 是否仍然有效。
  static bool isAccountContextValidForContainer(
    ProviderContainer container,
    BookmarkAccountContext? accountContext,
  ) {
    if (accountContext == null) return false;
    return container
        .read(cloudBookmarksProvider.notifier)
        .isAccountContextValid(accountContext);
  }

  /// 「收藏话题」入口。
  static Future<void> tryTriggerTopic({
    required WidgetRef ref,
    required int topicId,
    TopicDetail? detail,
    BookmarkAccountContext? accountContext,
  }) async {
    if (!ref.context.mounted) return;
    final container = ProviderScope.containerOf(ref.context, listen: false);
    await _prepareAndTriggerTopic(
      container: container,
      topicId: topicId,
      detail: detail,
      accountContext: accountContext,
      awaitCompletion: false,
    );
  }

  /// 「收藏单条 post」入口。
  static Future<void> tryTriggerPost({
    required WidgetRef ref,
    required int topicId,
    required int postId,
    TopicDetail? detail,
    Post? post,
    BookmarkAccountContext? accountContext,
  }) async {
    if (!ref.context.mounted) return;
    final container = ProviderScope.containerOf(ref.context, listen: false);
    await _prepareAndTriggerPost(
      container: container,
      topicId: topicId,
      postId: postId,
      detail: detail,
      post: post,
      accountContext: accountContext,
      awaitCompletion: false,
    );
  }

  /// 测试入口：使用 [ProviderContainer] 运行并等待「收藏话题」自动同步完整结束。
  @visibleForTesting
  static Future<void> runTopicForContainer({
    required ProviderContainer container,
    required int topicId,
    TopicDetail? detail,
    BookmarkAccountContext? accountContext,
  }) {
    return _prepareAndTriggerTopic(
      container: container,
      topicId: topicId,
      detail: detail,
      accountContext: accountContext,
      awaitCompletion: true,
    );
  }

  /// 测试入口：使用 [ProviderContainer] 运行并等待「收藏单条 post」自动同步完整结束。
  @visibleForTesting
  static Future<void> runPostForContainer({
    required ProviderContainer container,
    required int topicId,
    required int postId,
    TopicDetail? detail,
    Post? post,
    BookmarkAccountContext? accountContext,
  }) {
    return _prepareAndTriggerPost(
      container: container,
      topicId: topicId,
      postId: postId,
      detail: detail,
      post: post,
      accountContext: accountContext,
      awaitCompletion: true,
    );
  }

  static Future<
    ({
      BookmarkAccountContext accountContext,
      bool autoLocal,
      NotionConfig? notionCfg,
    })?
  >
  _prepareAutoSync(
    ProviderContainer container, {
    BookmarkAccountContext? accountContext,
  }) async {
    final store = container.read(cloudBookmarksProvider.notifier);
    final initialContext = accountContext ?? store.captureAccountContext();
    if (!store.isAccountContextValid(initialContext)) return null;

    await container.read(notionConfigProvider.notifier).ensureLoaded();
    if (!store.isAccountContextValid(initialContext)) return null;

    final autoLocal = container.read(autoCollectOfficialBookmarkProvider);
    final notionCfg = container.read(notionConfigProvider);
    final autoNotion = notionCfg.isComplete && notionCfg.autoSyncOnBookmark;
    if (!autoLocal && !autoNotion) return null;

    final BookmarkAccountContext resolvedContext;
    try {
      resolvedContext = await store.resolveAccountContext(initialContext);
    } on BookmarkAccountSwitchedException {
      return null;
    }

    return (
      accountContext: resolvedContext,
      autoLocal: autoLocal,
      notionCfg: autoNotion ? notionCfg : null,
    );
  }

  static Future<void> _prepareAndTriggerTopic({
    required ProviderContainer container,
    required int topicId,
    required TopicDetail? detail,
    required BookmarkAccountContext? accountContext,
    required bool awaitCompletion,
  }) async {
    final prepared = await _prepareAutoSync(
      container,
      accountContext: accountContext,
    );
    if (prepared == null) return;

    final key = _keyOf(prepared.accountContext.accountId!, topicId);
    if (!_inFlightKeys.add(key)) return;

    final task = _runTopic(
      container: container,
      accountContext: prepared.accountContext,
      topicId: topicId,
      cachedDetail: detail,
      autoLocal: prepared.autoLocal,
      notionCfg: prepared.notionCfg,
    ).whenComplete(() => _inFlightKeys.remove(key));

    if (awaitCompletion) {
      await task;
    } else {
      unawaited(task);
    }
  }

  static Future<void> _prepareAndTriggerPost({
    required ProviderContainer container,
    required int topicId,
    required int postId,
    required TopicDetail? detail,
    required Post? post,
    required BookmarkAccountContext? accountContext,
    required bool awaitCompletion,
  }) async {
    final prepared = await _prepareAutoSync(
      container,
      accountContext: accountContext,
    );
    if (prepared == null) return;

    final key = _keyOf(prepared.accountContext.accountId!, topicId, postId);
    if (!_inFlightKeys.add(key)) return;

    final task = _runPost(
      container: container,
      accountContext: prepared.accountContext,
      topicId: topicId,
      postId: postId,
      cachedDetail: detail,
      cachedPost: post,
      autoLocal: prepared.autoLocal,
      notionCfg: prepared.notionCfg,
    ).whenComplete(() => _inFlightKeys.remove(key));

    if (awaitCompletion) {
      await task;
    } else {
      unawaited(task);
    }
  }

  static Future<void> _runTopic({
    required ProviderContainer container,
    required BookmarkAccountContext accountContext,
    required int topicId,
    required TopicDetail? cachedDetail,
    required bool autoLocal,
    required NotionConfig? notionCfg,
  }) async {
    final store = container.read(cloudBookmarksProvider.notifier);
    try {
      final detail =
          cachedDetail ??
          await container.read(discourseServiceProvider).getTopicDetail(topicId);
      if (!store.isAccountContextValid(accountContext)) return;

      final categoryMap = container.read(categoryMapProvider).value;
      final siteCategoryName = categoryMap?[detail.categoryId]?.name;

      final draft = CloudBookmarkItem.fromTopicDetail(
        detail: detail,
        siteCategoryName: siteCategoryName,
      );

      if (autoLocal) {
        await _collectLocal(
          container: container,
          accountContext: accountContext,
          draft: draft,
          detail: detail,
        );
        if (!store.isAccountContextValid(accountContext)) return;
      }

      if (notionCfg != null) {
        final saved = await store.syncToNotionSingle(
          item: draft,
          detail: detail,
          syncContent: notionCfg.syncContentOnBookmark,
          includeAllPosts: notionCfg.syncScope == NotionSyncScope.allPosts,
          accountContext: accountContext,
        );
        if (saved.effectiveDocumentUrl != null) {
          await _writeNotionHistory(
            container: container,
            accountContext: accountContext,
            topicId: topicId,
            title: detail.title,
            pageUrl: saved.effectiveDocumentUrl!,
            postCount: notionCfg.syncContentOnBookmark ? 1 : 0,
          );
        }
      }
    } on BookmarkAccountSwitchedException {
      // 自动同步途中切号或登出，静默中止
    } catch (e, st) {
      debugPrint('[BookmarkAutoSync] topic failed: $e\n$st');
      if (notionCfg != null && store.isAccountContextValid(accountContext)) {
        ToastService.showError(
          S.current.notion_syncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    }
  }

  static Future<void> _runPost({
    required ProviderContainer container,
    required BookmarkAccountContext accountContext,
    required int topicId,
    required int postId,
    required TopicDetail? cachedDetail,
    required Post? cachedPost,
    required bool autoLocal,
    required NotionConfig? notionCfg,
  }) async {
    final store = container.read(cloudBookmarksProvider.notifier);
    try {
      final detail =
          cachedDetail ??
          await container.read(discourseServiceProvider).getTopicDetail(topicId);
      if (!store.isAccountContextValid(accountContext)) return;

      final post = cachedPost ?? _findPost(detail, postId);
      if (post == null) {
        throw StateError('post #$postId not found in topic detail');
      }

      final headline =
          '${detail.title} · @${post.username} #${post.postNumber}';

      final categoryMap = container.read(categoryMapProvider).value;
      final siteCategoryName = categoryMap?[detail.categoryId]?.name;

      final draft = CloudBookmarkItem.fromTopicDetail(
        detail: detail,
        post: post,
        siteCategoryName: siteCategoryName,
      );

      if (autoLocal) {
        await _collectLocal(
          container: container,
          accountContext: accountContext,
          draft: draft,
          detail: detail,
          post: post,
        );
        if (!store.isAccountContextValid(accountContext)) return;
      }

      if (notionCfg != null) {
        final saved = await store.syncToNotionSingle(
          item: draft,
          detail: detail,
          post: post,
          syncContent: notionCfg.syncContentOnBookmark,
          includeAllPosts: false,
          accountContext: accountContext,
        );
        if (saved.effectiveDocumentUrl != null) {
          await _writeNotionHistory(
            container: container,
            accountContext: accountContext,
            topicId: topicId,
            title: headline,
            pageUrl: saved.effectiveDocumentUrl!,
            postCount: notionCfg.syncContentOnBookmark ? 1 : 0,
          );
        }
      }
    } on BookmarkAccountSwitchedException {
      // 自动同步途中切号或登出，静默中止
    } catch (e, st) {
      debugPrint('[BookmarkAutoSync] post failed: $e\n$st');
      if (notionCfg != null && store.isAccountContextValid(accountContext)) {
        ToastService.showError(
          S.current.notion_syncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    }
  }

  /// 收入本地收藏；开启「同时保存离线正文」时一并保存首帖或该楼正文。
  /// 正文保存失败不影响收藏本身，也不打扰用户。
  static Future<void> _collectLocal({
    required ProviderContainer container,
    required BookmarkAccountContext accountContext,
    required CloudBookmarkItem draft,
    required TopicDetail detail,
    Post? post,
  }) async {
    final store = container.read(cloudBookmarksProvider.notifier);
    if (!store.isAccountContextValid(accountContext)) return;
    if (!container.read(autoCollectSaveArticleProvider)) {
      await store.upsertLocal(draft, accountContext: accountContext);
      return;
    }
    try {
      await store.saveOfflineArticle(
        item: draft,
        detail: detail,
        post: post,
        includeAllPosts: false,
        accountContext: accountContext,
      );
    } on BookmarkAccountSwitchedException {
      rethrow;
    } catch (e, st) {
      debugPrint('[BookmarkAutoSync] save offline article failed: $e\n$st');
      if (!store.isAccountContextValid(accountContext)) return;
      // saveOfflineArticle 会先写入收藏再保存正文，这里兜底确保收藏已入库
      await store.upsertLocal(draft, accountContext: accountContext);
    }
  }

  static Post? _findPost(TopicDetail detail, int postId) {
    for (final p in detail.postStream.posts) {
      if (p.id == postId) return p;
    }
    return null;
  }

  static Future<void> _writeNotionHistory({
    required ProviderContainer container,
    required BookmarkAccountContext accountContext,
    required int topicId,
    required String title,
    required String pageUrl,
    required int postCount,
  }) async {
    final expectedUsername = accountContext.username;
    if (expectedUsername == null || expectedUsername.isEmpty) return;
    try {
      await container
          .read(exportHistoryProvider.notifier)
          .add(
            ExportHistoryEntry(
              id: const Uuid().v4(),
              sourceType: ExportHistorySource.topic,
              sourceTopicId: topicId,
              sourceTitle: title,
              format: ExportHistoryFormat.notion,
              targetType: ExportHistoryTarget.notion,
              targetRef: pageUrl,
              status: ExportHistoryStatus.success,
              createdAt: DateTime.now(),
              size: 0,
              postCount: postCount,
            ),
            expectedAccountId: expectedUsername,
            expectedAuthGeneration: accountContext.authGeneration,
          );
    } catch (e) {
      debugPrint('[BookmarkAutoSync] write history failed: $e');
    }
  }
}
