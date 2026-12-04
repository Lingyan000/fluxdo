import 'dart:async';

import 'package:dio/dio.dart';
import 'package:emoji_extension/emoji_extension.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/cloud_bookmark.dart';
import '../models/topic.dart';
import '../services/notion/notion_bookmark_backend.dart';
import '../services/notion/notion_client.dart';
import '../services/webdav/webdav_bookmark_sync_service.dart';
import '../services/webdav/webdav_config.dart';
import '../storage/bookmark_article_store.dart';
import '../storage/cloud_bookmark_mirror_dao.dart';
import '../utils/export_utils.dart';
import '../utils/time_utils.dart';
import 'notion_config_provider.dart';
import 'theme_provider.dart';
import 'user_content_providers.dart';

// ── WebDAV 配置 Provider ─────────────────────────────────────────────

final webDavConfigRepositoryProvider = Provider<WebDavConfigRepository>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return WebDavConfigRepository(prefs);
});

class WebDavConfigNotifier extends Notifier<WebDavConfig> {
  String? _loadedAccountId;
  Future<void>? _loadFuture;

  @override
  WebDavConfig build() {
    ref.listen<AsyncValue<String?>>(currentUsernameProvider, (prev, next) {
      final name = next.value;
      if (name != _loadedAccountId) {
        _loadedAccountId = name;
        _loadFuture = _loadFor(name);
      }
    });

    final current = ref.read(currentUsernameProvider).value;
    if (current != null && current.isNotEmpty) {
      _loadedAccountId = current;
      _loadFuture = _loadFor(current);
      return const WebDavConfig();
    }

    _loadFuture = _hydrateAsync();
    return const WebDavConfig();
  }

  Future<void> _hydrateAsync() async {
    final name = await ref.read(currentUsernameProvider.future);
    if (!ref.mounted) return;
    _loadedAccountId = name;
    await _loadFor(name);
  }

  Future<void> _loadFor(String? accountId) async {
    if (accountId == null || accountId.isEmpty) {
      if (ref.mounted) state = const WebDavConfig();
      return;
    }
    final cfg = await ref.read(webDavConfigRepositoryProvider).read(accountId);
    if (!ref.mounted || _loadedAccountId != accountId) return;
    state = cfg;
  }

  Future<void> ensureLoaded() async {
    final pending = _loadFuture;
    if (pending != null) {
      await pending;
      return;
    }
    if (_loadedAccountId == null) {
      await _hydrateAsync();
    }
  }

  Future<void> update(WebDavConfig config) async {
    final name =
        _loadedAccountId ??
        await ref.read(currentUsernameProvider.future) ??
        'default';
    state = config;
    _loadedAccountId = name;
    await ref.read(webDavConfigRepositoryProvider).write(name, config);
  }

  Future<void> clear() async {
    final name =
        _loadedAccountId ??
        await ref.read(currentUsernameProvider.future) ??
        'default';
    state = const WebDavConfig();
    await ref.read(webDavConfigRepositoryProvider).clear(name);
  }
}

final webDavConfigProvider =
    NotifierProvider<WebDavConfigNotifier, WebDavConfig>(
      WebDavConfigNotifier.new,
    );

// ── 论坛书签自动收入本地收藏开关（默认关闭）─────────────────────────

const String _kAutoCollectOfficialPrefKey =
    'local_bookmark_auto_collect_official_v1';

class AutoCollectOfficialBookmarkNotifier extends Notifier<bool> {
  @override
  bool build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return prefs.getBool(_kAutoCollectOfficialPrefKey) ?? false;
  }

  Future<void> setEnabled(bool enabled) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setBool(_kAutoCollectOfficialPrefKey, enabled);
    state = enabled;
  }
}

final autoCollectOfficialBookmarkProvider =
    NotifierProvider<AutoCollectOfficialBookmarkNotifier, bool>(
      AutoCollectOfficialBookmarkNotifier.new,
    );

// ── 自动收入本地收藏时同时保存离线正文（默认开启）───────────────────

const String _kAutoCollectSaveArticlePrefKey =
    'local_bookmark_auto_collect_save_article_v1';

class AutoCollectSaveArticleNotifier extends Notifier<bool> {
  @override
  bool build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return prefs.getBool(_kAutoCollectSaveArticlePrefKey) ?? true;
  }

  Future<void> setEnabled(bool enabled) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setBool(_kAutoCollectSaveArticlePrefKey, enabled);
    state = enabled;
  }
}

final autoCollectSaveArticleProvider =
    NotifierProvider<AutoCollectSaveArticleNotifier, bool>(
      AutoCollectSaveArticleNotifier.new,
    );

// ── 本地收藏 DAO / 离线正文仓库 / Store ─────────────────────────────

final cloudBookmarkMirrorDaoProvider = Provider<CloudBookmarkMirrorDao>((ref) {
  return CloudBookmarkMirrorDao();
});

final bookmarkArticleStoreProvider = Provider<BookmarkArticleStore>((ref) {
  return BookmarkArticleStore();
});

/// 被删除的本地收藏及其离线正文，供撤销时原样恢复。
class DeletedLocalBookmark {
  const DeletedLocalBookmark({required this.item, this.article});

  final CloudBookmarkItem item;

  /// 删除前的离线正文；没有保存过正文时为 null。
  final String? article;
}

/// 批量导入结果汇总。
class CloudBookmarkImportSummary {
  const CloudBookmarkImportSummary({
    required this.imported,
    required this.skipped,
    required this.failedItems,
    this.firstError,
  });

  final int imported;
  final int skipped;
  final List<Topic> failedItems;
  final String? firstError;
}

/// Notion 双向同步结果汇总。
class NotionBookmarkSyncReport {
  const NotionBookmarkSyncReport({
    required this.pulled,
    required this.pushed,
    required this.totalActive,
    required this.hasChanges,
  });

  final int pulled;
  final int pushed;
  final int totalActive;
  final bool hasChanges;
}

/// 本地收藏库内存快照与同步状态（0 配置立即可用）。
class CloudBookmarkStoreState {
  const CloudBookmarkStoreState({
    this.items = const [],
    this.isSyncing = false,
    this.syncProgressDone = 0,
    this.syncProgressTotal = 0,
    this.lastSyncedAt,
    this.lastError,
  });

  /// 当前账号全部未删除的本地收藏条目。
  final List<CloudBookmarkItem> items;
  final bool isSyncing;
  final int syncProgressDone;
  final int syncProgressTotal;
  final DateTime? lastSyncedAt;
  final String? lastError;

  /// 按 `topicId:postId` 建内存索引，供详情页 O(1) 查询。
  CloudBookmarkItem? findByKey(int topicId, [int? postId]) {
    final key = CloudBookmarkItem.buildDedupeKey(topicId, postId);
    for (final item in items) {
      if (item.dedupeKey == key) return item;
    }
    return null;
  }

  /// 所有已存在的业务唯一键集合。
  Set<String> get dedupeKeySet => {for (final i in items) i.dedupeKey};

  /// 已存在的话题 ID 集合（供论坛书签导入页去重）。
  Set<int> get topicIdSet => {for (final i in items) i.topicId};

  CloudBookmarkStoreState copyWith({
    List<CloudBookmarkItem>? items,
    bool? isSyncing,
    int? syncProgressDone,
    int? syncProgressTotal,
    DateTime? lastSyncedAt,
    String? lastError,
    bool clearError = false,
  }) {
    return CloudBookmarkStoreState(
      items: items ?? this.items,
      isSyncing: isSyncing ?? this.isSyncing,
      syncProgressDone: syncProgressDone ?? this.syncProgressDone,
      syncProgressTotal: syncProgressTotal ?? this.syncProgressTotal,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// 将网络异常转换为普通用户可读的中文错误提示（避免裸露 DioException 栈信息）。
String formatBookmarkErrorMessage(Object error) {
  if (error is NotionApiException) {
    final raw = error.message;
    final lower = raw.toLowerCase();
    if (lower.contains('failed host lookup') ||
        lower.contains('socketexception') ||
        lower.contains('connection errored') ||
        lower.contains('connection closed') ||
        lower.contains('handshake') ||
        lower.contains('timeout')) {
      return '无法连接 Notion（网络或 DNS 波动），请检查网络/代理后重试，已同步条目会自动保留续传';
    }
    if (error.statusCode == 401) return 'Notion Token 无效或已失效，请在设置中重新配置';
    if (error.statusCode == 403 || error.statusCode == 404) {
      return 'Notion 数据库无权访问，请检查是否已给该数据库添加 Integration 授权';
    }
    if (error.statusCode == 429) return 'Notion 接口请求过于频繁，请稍后重试';
    return raw;
  }
  if (error is DioException) {
    final code = error.response?.statusCode;
    if (code == 403) return '无权访问该帖子（可能需要更高信任等级或已隐藏）';
    if (code == 404) return '帖子不存在或已被删除';
    if (code == 429) return '论坛请求过于频繁，请稍后再试';
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return '网络请求超时，请稍后重试';
    }
    if (code != null) return '请求失败（HTTP $code）';
    return '网络连接异常，请检查网络后重试';
  }
  return error.toString();
}

/// 本地收藏核心状态管理器（本地优先，支持离线正文、WebDAV 同步、Notion 同步与导出导入）。
class CloudBookmarkStoreNotifier extends Notifier<CloudBookmarkStoreState> {
  static const String _kLastWebDavSyncPrefix = 'local_bookmark_webdav_sync_';
  static const String _kMigratedLegacyNotionPrefix =
      'local_bookmark_migrated_notion_v1_';

  String? _accountId;
  bool _cancelSyncRequested = false;

  /// 请求中断正在进行的批量云端同步（已同步条目均已落盘保留）。
  void cancelSync() {
    if (!state.isSyncing) return;
    _cancelSyncRequested = true;
  }

  @override
  CloudBookmarkStoreState build() {
    ref.listen<AsyncValue<String?>>(currentUsernameProvider, (prev, next) {
      final name = next.value;
      if (name != _accountId) {
        _accountId = name;
        unawaited(_hydrateLocal(name));
      }
    });

    final current = ref.read(currentUsernameProvider).value;
    _accountId = current;
    unawaited(_hydrateLocal(current));
    return const CloudBookmarkStoreState();
  }

  Future<String> _resolveAccountId() async {
    final cached = _accountId;
    if (cached != null && cached.isNotEmpty) return cached;
    final name = await ref.read(currentUsernameProvider.future);
    final resolved = (name != null && name.isNotEmpty) ? name : 'default';
    _accountId = resolved;
    return resolved;
  }

  Future<void> _hydrateLocal(String? maybeAccount) async {
    final accountId = (maybeAccount != null && maybeAccount.isNotEmpty)
        ? maybeAccount
        : await _resolveAccountId();
    if (!ref.mounted) return;
    final dao = ref.read(cloudBookmarkMirrorDaoProvider);
    var allItems = await dao.readAllIncludingDeleted(
      accountId,
      CloudBookmarkBackendType.local,
    );

    // 一次性无损迁移旧版 Notion 镜像数据到本地主库，避免老用户丢收藏
    final prefs = ref.read(sharedPreferencesProvider);
    final migratedKey = '$_kMigratedLegacyNotionPrefix$accountId';
    if (prefs.getBool(migratedKey) != true) {
      try {
        final legacyNotion = await dao.readAllIncludingDeleted(
          accountId,
          CloudBookmarkBackendType.notion,
        );
        if (legacyNotion.isNotEmpty) {
          allItems = mergeBookmarkLists(allItems, legacyNotion);
          await dao.replaceAll(
            accountId,
            CloudBookmarkBackendType.local,
            allItems,
          );
        }
        await prefs.setBool(migratedKey, true);
      } catch (e) {
        debugPrint('[LocalBookmarkStore] legacy migrate ignored: $e');
      }
    }

    if (!ref.mounted) return;
    final lastSynced = TimeUtils.parseUtcTime(
      prefs.getString('$_kLastWebDavSyncPrefix$accountId'),
    );
    state = state.copyWith(
      items: _activeSorted(allItems),
      lastSyncedAt: lastSynced,
      clearError: true,
    );
  }

  List<CloudBookmarkItem> _activeSorted(Iterable<CloudBookmarkItem> all) {
    final active = all.where((i) => !i.isDeleted).toList()
      ..sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));
    return List.unmodifiable(active);
  }

  /// 保存或更新单条本地收藏（0 网络等待，永远成功）。
  Future<CloudBookmarkItem> upsertLocal(
    CloudBookmarkItem draft, {
    bool preservePinAndUsage = true,
  }) async {
    final accountId = await _resolveAccountId();
    final dao = ref.read(cloudBookmarkMirrorDaoProvider);
    final existingList = await dao.readAllIncludingDeleted(
      accountId,
      CloudBookmarkBackendType.local,
    );
    final existing = existingList
        .where((i) => i.dedupeKey == draft.dedupeKey)
        .firstOrNull;

    final resolvedPinned = preservePinAndUsage && !draft.pinned
        ? (existing?.pinned ?? false)
        : draft.pinned;
    final resolvedPinnedAt = resolvedPinned
        ? (draft.pinnedAt ?? existing?.pinnedAt)
        : null;
    final resolvedLastOpenedAt = preservePinAndUsage
        ? (draft.lastOpenedAt ?? existing?.lastOpenedAt)
        : draft.lastOpenedAt;
    final resolvedOpenCount =
        preservePinAndUsage && existing != null && draft.openCount < existing.openCount
        ? existing.openCount
        : draft.openCount;

    final normalized = draft.copyWith(
      remoteId: draft.dedupeKey,
      backendType: CloudBookmarkBackendType.local,
      notionPageId:
          draft.effectiveNotionPageId ?? existing?.effectiveNotionPageId,
      docUrl: draft.docUrl ?? existing?.docUrl,
      remoteUrl: draft.remoteUrl ?? existing?.remoteUrl,
      localContentSavedAt:
          draft.localContentSavedAt ?? existing?.localContentSavedAt,
      contentSyncedAt: draft.contentSyncedAt ?? existing?.contentSyncedAt,
      pinned: resolvedPinned,
      pinnedAt: resolvedPinnedAt,
      clearPinnedAt: !resolvedPinned,
      lastOpenedAt: resolvedLastOpenedAt,
      openCount: resolvedOpenCount,
      clearDeletedAt: true,
      updatedAt: DateTime.now(),
    );

    await dao.upsertOne(accountId, CloudBookmarkBackendType.local, normalized);
    if (!ref.mounted) return normalized;

    final updated = await dao.readAll(accountId, CloudBookmarkBackendType.local);
    state = state.copyWith(items: updated, clearError: true);
    return normalized;
  }

  /// 切换单条本地收藏的置顶状态（置顶条目在全部和分类视图中始终排最前）。
  Future<bool> togglePin(CloudBookmarkItem item) async {
    final nextPinned = !item.pinned;
    final now = DateTime.now();
    await upsertLocal(
      item.copyWith(
        pinned: nextPinned,
        pinnedAt: nextPinned ? now : null,
        clearPinnedAt: !nextPinned,
        updatedAt: now,
      ),
      preservePinAndUsage: false,
    );
    return nextPinned;
  }

  /// 记录条目被打开一次（用于「最近常看」排序；不改写 `updatedAt`，不触发额外云同步）。
  Future<void> recordOpened(CloudBookmarkItem item) async {
    final accountId = await _resolveAccountId();
    final dao = ref.read(cloudBookmarkMirrorDaoProvider);
    final currentItem =
        state.findByKey(item.topicId, item.postId) ?? item;
    final updatedItem = currentItem.copyWith(
      remoteId: currentItem.dedupeKey,
      backendType: CloudBookmarkBackendType.local,
      lastOpenedAt: DateTime.now(),
      openCount: currentItem.openCount + 1,
    );
    await dao.upsertOne(accountId, CloudBookmarkBackendType.local, updatedItem);
    if (!ref.mounted) return;

    final nextItems = [
      for (final existing in state.items)
        if (existing.dedupeKey == updatedItem.dedupeKey)
          updatedItem
        else
          existing,
    ];
    state = state.copyWith(items: List.unmodifiable(nextItems));
  }

  /// 软删除单条本地收藏（写墓碑供 WebDAV 多端同步删除，同时清理本地离线正文）。
  ///
  /// 返回删除前的条目与离线正文，交给 [restoreLocal] 即可撤销。
  Future<DeletedLocalBookmark> deleteLocal(CloudBookmarkItem item) async {
    final accountId = await _resolveAccountId();
    final dao = ref.read(cloudBookmarkMirrorDaoProvider);
    final articleStore = ref.read(bookmarkArticleStoreProvider);
    final article = await articleStore.readArticle(accountId, item);
    final now = DateTime.now();
    final tombstone = item.copyWith(
      remoteId: item.dedupeKey,
      backendType: CloudBookmarkBackendType.local,
      deletedAt: now,
      updatedAt: now,
      clearLocalContentSavedAt: true,
    );
    await dao.upsertOne(accountId, CloudBookmarkBackendType.local, tombstone);
    await articleStore.deleteArticle(accountId, item);

    if (ref.mounted) {
      final updated = await dao.readAll(
        accountId,
        CloudBookmarkBackendType.local,
      );
      state = state.copyWith(items: updated, clearError: true);
    }
    return DeletedLocalBookmark(item: item, article: article);
  }

  /// 撤销删除：恢复条目（含置顶、打开记录）与离线正文。
  Future<CloudBookmarkItem> restoreLocal(DeletedLocalBookmark deleted) async {
    final accountId = await _resolveAccountId();
    final article = deleted.article;
    final hasArticle = article != null && article.isNotEmpty;
    if (hasArticle) {
      await ref
          .read(bookmarkArticleStoreProvider)
          .writeArticle(accountId, deleted.item, article);
    }
    return upsertLocal(
      deleted.item.copyWith(
        localContentSavedAt: hasArticle
            ? (deleted.item.localContentSavedAt ?? DateTime.now())
            : null,
        clearLocalContentSavedAt: !hasArticle,
      ),
      preservePinAndUsage: false,
    );
  }

  /// 按需将帖子正文保存为本地离线 Markdown 文件（同时会在 WebDAV 同步时上传为 `articles/*.md`）。
  Future<CloudBookmarkItem> saveOfflineArticle({
    required CloudBookmarkItem item,
    required TopicDetail detail,
    Post? post,
    required bool includeAllPosts,
    void Function(int current, int total)? onProgress,
  }) async {
    final accountId = await _resolveAccountId();
    final ensured = await upsertLocal(item);

    final List<Post> posts;
    if (post != null) {
      posts = [post];
    } else if (!includeAllPosts &&
        detail.postStream.posts.firstOrNull?.postNumber == 1) {
      // 只存首帖且首帖已在内存中时直接复用，不再请求论坛
      posts = [detail.postStream.posts.first];
    } else {
      posts = await ExportUtils.fetchPostsForExport(
        detail: detail,
        scope: includeAllPosts
            ? ExportScope.allPosts
            : ExportScope.firstPostOnly,
        onProgress: onProgress,
      );
    }
    if (posts.isEmpty) {
      throw StateError('没有可保存的帖子内容');
    }

    final rawMarkdown = await ExportUtils.renderMarkdown(
      detail: detail,
      posts: posts,
    );
    final resolvedMarkdown = rawMarkdown.emojis.fromShortcodes();
    await ref
        .read(bookmarkArticleStoreProvider)
        .writeArticle(accountId, ensured, resolvedMarkdown);

    final now = DateTime.now();
    final updatedItem = ensured.copyWith(
      localContentSavedAt: now,
      updatedAt: now,
    );
    return upsertLocal(updatedItem);
  }

  /// 读取某条收藏已保存的本地离线 Markdown 正文。
  Future<String?> readOfflineArticle(CloudBookmarkItem item) async {
    final accountId = await _resolveAccountId();
    return ref.read(bookmarkArticleStoreProvider).readArticle(accountId, item);
  }

  /// 从论坛书签批量导入到本地收藏（纯本地写入，仅元数据，绝不抓正文、绝不删论坛书签）。
  Future<CloudBookmarkImportSummary> importOfficialTopics({
    required List<Topic> topics,
    required Map<int, String> categoryNameById,
    String? overrideCategory,
    List<String> extraTags = const [],
    void Function(int done, int total)? onProgress,
  }) async {
    final accountId = await _resolveAccountId();
    final dao = ref.read(cloudBookmarkMirrorDaoProvider);
    final existing = await dao.readAll(accountId, CloudBookmarkBackendType.local);
    final existingTopicIds = {for (final i in existing) i.topicId};

    final toInsert = <CloudBookmarkItem>[];
    var skipped = 0;

    for (var i = 0; i < topics.length; i++) {
      final topic = topics[i];
      onProgress?.call(i + 1, topics.length);
      if (existingTopicIds.contains(topic.id)) {
        skipped++;
        continue;
      }
      existingTopicIds.add(topic.id);
      toInsert.add(
        CloudBookmarkItem.fromOfficialTopic(
          backendType: CloudBookmarkBackendType.local,
          topic: topic,
          siteCategoryName: categoryNameById[int.tryParse(topic.categoryId)],
          overrideCategory: overrideCategory,
          extraTags: extraTags,
        ),
      );
    }

    if (toInsert.isNotEmpty) {
      await dao.upsertAll(accountId, CloudBookmarkBackendType.local, toInsert);
    }
    if (ref.mounted) {
      final refreshed = await dao.readAll(
        accountId,
        CloudBookmarkBackendType.local,
      );
      state = state.copyWith(items: refreshed, clearError: true);
    }

    return CloudBookmarkImportSummary(
      imported: toInsert.length,
      skipped: skipped,
      failedItems: const [],
    );
  }

  /// 从 JSON 备份导入并与现有本地收藏合并（返回新增或更新后的有效总数）。
  Future<int> importFromJsonItems(List<CloudBookmarkItem> imported) async {
    final accountId = await _resolveAccountId();
    final dao = ref.read(cloudBookmarkMirrorDaoProvider);
    final existingAll = await dao.readAllIncludingDeleted(
      accountId,
      CloudBookmarkBackendType.local,
    );
    final merged = mergeBookmarkLists(existingAll, imported);
    await dao.replaceAll(accountId, CloudBookmarkBackendType.local, merged);
    final active = _activeSorted(merged);
    if (ref.mounted) {
      state = state.copyWith(items: active, clearError: true);
    }
    return active.length;
  }

  /// 读取所有已导入的论坛话题 ID（供导入页去重）。
  Future<Set<int>> readImportedTopicIds() async {
    final accountId = await _resolveAccountId();
    final items = await ref
        .read(cloudBookmarkMirrorDaoProvider)
        .readAll(accountId, CloudBookmarkBackendType.local);
    return {for (final item in items) item.topicId};
  }

  /// 与 WebDAV 执行双向合并同步（同步 `bookmarks.json` 以及可选 `articles/*.md`）。
  Future<WebDavSyncReport> syncWithWebDav() async {
    if (state.isSyncing) {
      return WebDavSyncReport(
        mergedItems: state.items,
        totalActive: state.items.length,
        uploadedArticles: 0,
        downloadedArticles: 0,
        hasChanges: false,
      );
    }
    await ref.read(webDavConfigProvider.notifier).ensureLoaded();
    final cfg = ref.read(webDavConfigProvider);
    if (!cfg.isComplete) {
      throw StateError('请先配置 WebDAV 服务器地址、用户名和密码');
    }

    state = state.copyWith(isSyncing: true, clearError: true);
    try {
      final accountId = await _resolveAccountId();
      final dao = ref.read(cloudBookmarkMirrorDaoProvider);
      final localAll = await dao.readAllIncludingDeleted(
        accountId,
        CloudBookmarkBackendType.local,
      );
      final service = WebDavBookmarkSyncService(
        config: cfg,
        articleStore: ref.read(bookmarkArticleStoreProvider),
      );
      final report = await service.sync(
        accountId: accountId,
        localItemsIncludingDeleted: localAll,
      );

      await dao.replaceAll(
        accountId,
        CloudBookmarkBackendType.local,
        report.mergedItems,
      );
      final now = DateTime.now();
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(
        '$_kLastWebDavSyncPrefix$accountId',
        now.toUtc().toIso8601String(),
      );

      if (ref.mounted) {
        state = state.copyWith(
          items: _activeSorted(report.mergedItems),
          isSyncing: false,
          lastSyncedAt: now,
          clearError: true,
        );
      }
      return report;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          isSyncing: false,
          lastError: formatBookmarkErrorMessage(e),
        );
      }
      rethrow;
    }
  }

  /// 将单条本地收藏推送到 Notion（可选同步帖子正文），并把 Notion 链接回写到本地收藏。
  Future<CloudBookmarkItem> syncToNotionSingle({
    required CloudBookmarkItem item,
    TopicDetail? detail,
    Post? post,
    bool syncContent = false,
    bool includeAllPosts = false,
    void Function(int current, int total)? onProgress,
  }) async {
    await ref.read(notionConfigProvider.notifier).ensureLoaded();
    final notionCfg = ref.read(notionConfigProvider);
    if (!notionCfg.isComplete) {
      throw StateError('请先在设置中配置 Notion');
    }

    final ensured = await upsertLocal(item);
    final backend = NotionBookmarkBackend(config: notionCfg);
    final CloudBookmarkItem notionResult;
    if (syncContent && detail != null) {
      notionResult = await backend.syncContent(
        item: ensured,
        detail: detail,
        post: post,
        includeAllPosts: includeAllPosts,
        onProgress: onProgress,
      );
    } else {
      notionResult = await backend.upsertMetadata(ensured);
    }

    final merged = ensured.copyWith(
      notionPageId: notionResult.effectiveNotionPageId ?? notionResult.remoteId,
      docUrl: notionResult.docUrl ?? notionResult.remoteUrl ?? ensured.docUrl,
      remoteUrl: notionResult.remoteUrl ?? ensured.remoteUrl,
      contentSyncedAt: notionResult.contentSyncedAt ?? ensured.contentSyncedAt,
      updatedAt: DateTime.now(),
    );
    return upsertLocal(merged);
  }

  /// 本地收藏与 Notion Database 双向同步（先拉取合并落盘，再节流逐条推送 + 断点续传 + 可取消）。
  Future<NotionBookmarkSyncReport> syncAllWithNotion() async {
    if (state.isSyncing) {
      return NotionBookmarkSyncReport(
        pulled: 0,
        pushed: 0,
        totalActive: state.items.length,
        hasChanges: false,
      );
    }
    await ref.read(notionConfigProvider.notifier).ensureLoaded();
    final notionCfg = ref.read(notionConfigProvider);
    if (!notionCfg.isComplete) {
      throw StateError('请先在设置中配置 Notion');
    }

    _cancelSyncRequested = false;
    state = state.copyWith(
      isSyncing: true,
      syncProgressDone: 0,
      syncProgressTotal: 0,
      clearError: true,
    );
    try {
      final accountId = await _resolveAccountId();
      final dao = ref.read(cloudBookmarkMirrorDaoProvider);
      final localAll = await dao.readAllIncludingDeleted(
        accountId,
        CloudBookmarkBackendType.local,
      );
      final beforeKeys = {
        for (final i in localAll)
          '${i.dedupeKey}|${i.updatedAt.toUtc().millisecondsSinceEpoch}|${i.category ?? ''}|${i.tags.join(',')}|${i.note}|${i.isDeleted}',
      };

      final backend = NotionBookmarkBackend(config: notionCfg);
      final fetched = await backend.fetchAll();
      final remoteByKey = {for (final i in fetched.items) i.dedupeKey: i};

      // 1. 先合并拉取结果并立即落盘（即使后续推送断网也不丢已匹配的 notionPageId）
      final merged = mergeBookmarkLists(localAll, fetched.items);
      await dao.replaceAll(accountId, CloudBookmarkBackendType.local, merged);
      final workingByKey = {for (final i in merged) i.dedupeKey: i};

      final pendingPush = <CloudBookmarkItem>[];
      for (final item in merged) {
        if (item.isDeleted) continue;
        final remote = remoteByKey[item.dedupeKey];
        final needPush =
            remote == null ||
            item.updatedAt.isAfter(
              remote.updatedAt.add(const Duration(seconds: 2)),
            );
        if (needPush) {
          pendingPush.add(item);
        }
      }

      if (ref.mounted) {
        state = state.copyWith(
          items: _activeSorted(workingByKey.values),
          syncProgressDone: 0,
          syncProgressTotal: pendingPush.length,
        );
      }

      // 2. 节流逐条推送（契合 Notion 3 req/s 限流），每成功 1 条立即落盘实现断点续传
      var pushed = 0;
      var consecutiveFailures = 0;
      Object? lastPushError;

      for (var idx = 0; idx < pendingPush.length; idx++) {
        if (!ref.mounted || _cancelSyncRequested) break;
        final item = pendingPush[idx];
        final remote = remoteByKey[item.dedupeKey];
        try {
          final synced = await backend.upsertMetadata(
            item,
            // 刚执行过 fetchAll，已确定远端不存在时跳过冗余的 queryPage 请求（请求量减半）
            skipRemoteLookup: remote == null,
          );
          final updatedItem = item.copyWith(
            notionPageId: synced.effectiveNotionPageId ?? synced.remoteId,
            remoteUrl: synced.remoteUrl ?? item.remoteUrl,
            docUrl: synced.docUrl ?? item.docUrl,
            updatedAt: synced.updatedAt,
          );
          workingByKey[item.dedupeKey] = updatedItem;
          // 单条成功立刻写盘，中途断网下次直接续传
          await dao.upsertOne(
            accountId,
            CloudBookmarkBackendType.local,
            updatedItem,
          );
          pushed++;
          consecutiveFailures = 0;
        } catch (e) {
          lastPushError = e;
          consecutiveFailures++;
          debugPrint(
            '[NotionSync] push item ${item.topicId} failed (#$consecutiveFailures): $e',
          );
          // 连续失败 3 次（大概率网络/代理断开）及时熔断，避免空跑几百条
          if (consecutiveFailures >= 3) {
            break;
          }
        }

        if (ref.mounted) {
          state = state.copyWith(
            items: _activeSorted(workingByKey.values),
            syncProgressDone: idx + 1,
            syncProgressTotal: pendingPush.length,
          );
        }

        // Notion API 官方限流约 3 req/s，每条间隔 350ms 稳健防 429 与 DNS/连接抖动
        if (idx < pendingPush.length - 1 && !_cancelSyncRequested) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }

      final active = _activeSorted(workingByKey.values);
      final afterKeys = {
        for (final i in workingByKey.values)
          '${i.dedupeKey}|${i.updatedAt.toUtc().millisecondsSinceEpoch}|${i.category ?? ''}|${i.tags.join(',')}|${i.note}|${i.isDeleted}',
      };
      final hasChanges =
          pushed > 0 ||
          beforeKeys.length != afterKeys.length ||
          !beforeKeys.containsAll(afterKeys);

      if (consecutiveFailures >= 3 && lastPushError != null) {
        final friendly = formatBookmarkErrorMessage(lastPushError);
        final errText = pushed > 0
            ? '同步中途中断（本次已保存 $pushed 条，下次重试自动续传）：$friendly'
            : friendly;
        if (ref.mounted) {
          state = state.copyWith(
            items: active,
            isSyncing: false,
            syncProgressDone: 0,
            syncProgressTotal: 0,
            lastError: errText,
          );
        }
        throw StateError(errText);
      }

      if (ref.mounted) {
        state = state.copyWith(
          items: active,
          isSyncing: false,
          syncProgressDone: 0,
          syncProgressTotal: 0,
          lastSyncedAt: DateTime.now(),
          clearError: true,
        );
      }
      return NotionBookmarkSyncReport(
        pulled: fetched.items.length,
        pushed: pushed,
        totalActive: active.length,
        hasChanges: hasChanges,
      );
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          isSyncing: false,
          syncProgressDone: 0,
          syncProgressTotal: 0,
          lastError: formatBookmarkErrorMessage(e),
        );
      }
      rethrow;
    } finally {
      _cancelSyncRequested = false;
    }
  }
}

final cloudBookmarksProvider =
    NotifierProvider<CloudBookmarkStoreNotifier, CloudBookmarkStoreState>(
      CloudBookmarkStoreNotifier.new,
    );

// ── 本地过滤条件与派生视图 Providers ────────────────────────────────

const String _kLocalBookmarkSortPrefKey = 'local_bookmark_sort_v1';

class CloudBookmarkFilterNotifier extends Notifier<CloudBookmarkFilter> {
  @override
  CloudBookmarkFilter build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final savedSort = CloudBookmarkSortBy.fromCode(
      prefs.getString(_kLocalBookmarkSortPrefKey),
    );
    return CloudBookmarkFilter(sortBy: savedSort);
  }

  void update(CloudBookmarkFilter Function(CloudBookmarkFilter current) fn) {
    final prevSort = state.sortBy;
    final next = fn(state);
    state = next;
    if (next.sortBy != prevSort) {
      unawaited(
        ref
            .read(sharedPreferencesProvider)
            .setString(_kLocalBookmarkSortPrefKey, next.sortBy.code),
      );
    }
  }

  void setSortBy(CloudBookmarkSortBy sortBy) {
    if (state.sortBy == sortBy) return;
    state = state.copyWith(sortBy: sortBy);
    unawaited(
      ref
          .read(sharedPreferencesProvider)
          .setString(_kLocalBookmarkSortPrefKey, sortBy.code),
    );
  }

  void reset() {
    state = CloudBookmarkFilter(sortBy: state.sortBy);
  }
}

final cloudBookmarkFilterProvider =
    NotifierProvider<CloudBookmarkFilterNotifier, CloudBookmarkFilter>(
      CloudBookmarkFilterNotifier.new,
    );

final cloudBookmarkFacetsProvider = Provider<CloudBookmarkFacets>((ref) {
  final items = ref.watch(cloudBookmarksProvider.select((s) => s.items));
  return buildCloudBookmarkFacets(items);
});

final filteredCloudBookmarksProvider = Provider<List<CloudBookmarkItem>>((ref) {
  final items = ref.watch(cloudBookmarksProvider.select((s) => s.items));
  final filter = ref.watch(cloudBookmarkFilterProvider);
  return filterCloudBookmarks(items, filter);
});
