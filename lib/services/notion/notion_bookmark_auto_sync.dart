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
import '../../services/discourse/discourse_service.dart';
import '../../services/toast_service.dart';
import '../../storage/export_history_dao.dart';
import 'notion_config.dart';

/// 论坛书签后的可选联动触发器：
/// 1. 若用户开启了「收藏论坛书签时自动收入本地收藏」（默认关闭），静默记入本地收藏，
///    并按「同时保存离线正文」开关（默认开启）保存正文；
/// 2. 若用户配置了 Notion 并开启「加入书签时自动同步到 Notion」，推送到 Notion。
///
/// 优先复用当前页内存中的 [TopicDetail] / [Post]，避免重复请求 L 站。
class NotionBookmarkAutoSync {
  NotionBookmarkAutoSync._();

  /// 正在执行自动同步的 `(topicId:postId)` 集合，防止短时间重复触发并发请求与重复提示。
  static final Set<String> _inFlightKeys = <String>{};

  static String _keyOf(int topicId, [int? postId]) => '$topicId:${postId ?? 0}';

  /// 「收藏话题」入口。
  static Future<void> tryTriggerTopic({
    required WidgetRef ref,
    required int topicId,
    TopicDetail? detail,
  }) async {
    await ref.read(notionConfigProvider.notifier).ensureLoaded();
    final autoLocal = ref.read(autoCollectOfficialBookmarkProvider);
    final notionCfg = ref.read(notionConfigProvider);
    final autoNotion = notionCfg.isComplete && notionCfg.autoSyncOnBookmark;
    if (!autoLocal && !autoNotion) return;

    final key = _keyOf(topicId);
    if (!_inFlightKeys.add(key)) return;

    unawaited(
      _runTopic(
        ref: ref,
        topicId: topicId,
        cachedDetail: detail,
        autoLocal: autoLocal,
        notionCfg: autoNotion ? notionCfg : null,
      ).whenComplete(() => _inFlightKeys.remove(key)),
    );
  }

  /// 「收藏单条 post」入口。
  static Future<void> tryTriggerPost({
    required WidgetRef ref,
    required int topicId,
    required int postId,
    TopicDetail? detail,
    Post? post,
  }) async {
    await ref.read(notionConfigProvider.notifier).ensureLoaded();
    final autoLocal = ref.read(autoCollectOfficialBookmarkProvider);
    final notionCfg = ref.read(notionConfigProvider);
    final autoNotion = notionCfg.isComplete && notionCfg.autoSyncOnBookmark;
    if (!autoLocal && !autoNotion) return;

    final key = _keyOf(topicId, postId);
    if (!_inFlightKeys.add(key)) return;

    unawaited(
      _runPost(
        ref: ref,
        topicId: topicId,
        postId: postId,
        cachedDetail: detail,
        cachedPost: post,
        autoLocal: autoLocal,
        notionCfg: autoNotion ? notionCfg : null,
      ).whenComplete(() => _inFlightKeys.remove(key)),
    );
  }

  static Future<void> _runTopic({
    required WidgetRef ref,
    required int topicId,
    required TopicDetail? cachedDetail,
    required bool autoLocal,
    required NotionConfig? notionCfg,
  }) async {
    try {
      final detail =
          cachedDetail ?? await DiscourseService().getTopicDetail(topicId);

      final categoryMap = ref.read(categoryMapProvider).value;
      final siteCategoryName = categoryMap?[detail.categoryId]?.name;
      final store = ref.read(cloudBookmarksProvider.notifier);

      final draft = CloudBookmarkItem.fromTopicDetail(
        detail: detail,
        siteCategoryName: siteCategoryName,
      );

      if (autoLocal) {
        await _collectLocal(ref: ref, draft: draft, detail: detail);
      }

      if (notionCfg != null) {
        final saved = await store.syncToNotionSingle(
          item: draft,
          detail: detail,
          syncContent: notionCfg.syncContentOnBookmark,
          includeAllPosts: notionCfg.syncScope == NotionSyncScope.allPosts,
        );
        if (saved.effectiveDocumentUrl != null) {
          await _writeNotionHistory(
            ref: ref,
            topicId: topicId,
            title: detail.title,
            pageUrl: saved.effectiveDocumentUrl!,
            postCount: notionCfg.syncContentOnBookmark ? 1 : 0,
          );
        }
      }
    } catch (e, st) {
      debugPrint('[BookmarkAutoSync] topic failed: $e\n$st');
      if (notionCfg != null) {
        ToastService.showError(
          S.current.notion_syncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    }
  }

  static Future<void> _runPost({
    required WidgetRef ref,
    required int topicId,
    required int postId,
    required TopicDetail? cachedDetail,
    required Post? cachedPost,
    required bool autoLocal,
    required NotionConfig? notionCfg,
  }) async {
    try {
      final detail =
          cachedDetail ?? await DiscourseService().getTopicDetail(topicId);
      final post = cachedPost ?? _findPost(detail, postId);
      if (post == null) {
        throw StateError('post #$postId not found in topic detail');
      }

      final headline =
          '${detail.title} · @${post.username} #${post.postNumber}';

      final categoryMap = ref.read(categoryMapProvider).value;
      final siteCategoryName = categoryMap?[detail.categoryId]?.name;
      final store = ref.read(cloudBookmarksProvider.notifier);

      final draft = CloudBookmarkItem.fromTopicDetail(
        detail: detail,
        post: post,
        siteCategoryName: siteCategoryName,
      );

      if (autoLocal) {
        await _collectLocal(
          ref: ref,
          draft: draft,
          detail: detail,
          post: post,
        );
      }

      if (notionCfg != null) {
        final saved = await store.syncToNotionSingle(
          item: draft,
          detail: detail,
          post: post,
          syncContent: notionCfg.syncContentOnBookmark,
          includeAllPosts: false,
        );
        if (saved.effectiveDocumentUrl != null) {
          await _writeNotionHistory(
            ref: ref,
            topicId: topicId,
            title: headline,
            pageUrl: saved.effectiveDocumentUrl!,
            postCount: notionCfg.syncContentOnBookmark ? 1 : 0,
          );
        }
      }
    } catch (e, st) {
      debugPrint('[BookmarkAutoSync] post failed: $e\n$st');
      if (notionCfg != null) {
        ToastService.showError(
          S.current.notion_syncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    }
  }

  /// 收入本地收藏；开启「同时保存离线正文」时一并保存首帖或该楼正文。
  /// 正文保存失败不影响收藏本身，也不打扰用户。
  static Future<void> _collectLocal({
    required WidgetRef ref,
    required CloudBookmarkItem draft,
    required TopicDetail detail,
    Post? post,
  }) async {
    final store = ref.read(cloudBookmarksProvider.notifier);
    if (!ref.read(autoCollectSaveArticleProvider)) {
      await store.upsertLocal(draft);
      return;
    }
    try {
      await store.saveOfflineArticle(
        item: draft,
        detail: detail,
        post: post,
        includeAllPosts: false,
      );
    } catch (e, st) {
      debugPrint('[BookmarkAutoSync] save offline article failed: $e\n$st');
      // saveOfflineArticle 会先写入收藏再保存正文，这里兜底确保收藏已入库
      await store.upsertLocal(draft);
    }
  }

  static Post? _findPost(TopicDetail detail, int postId) {
    for (final p in detail.postStream.posts) {
      if (p.id == postId) return p;
    }
    return null;
  }

  static Future<void> _writeNotionHistory({
    required WidgetRef ref,
    required int topicId,
    required String title,
    required String pageUrl,
    required int postCount,
  }) async {
    try {
      await ref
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
          );
    } catch (e) {
      debugPrint('[BookmarkAutoSync] write history failed: $e');
    }
  }
}
