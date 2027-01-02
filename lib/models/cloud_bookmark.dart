import '../constants.dart';
import '../models/topic.dart';
import '../utils/avatar_url.dart';
import '../utils/bookmark_name_utils.dart';
import '../utils/time_utils.dart';
import '../utils/url_helper.dart';

/// 收藏数据来源 / 同步目标类型。
enum CloudBookmarkBackendType {
  local('local'),
  notion('notion');

  const CloudBookmarkBackendType(this.code);
  final String code;

  static CloudBookmarkBackendType? fromCode(String? code) {
    if (code == null || code.isEmpty) return null;
    for (final value in values) {
      if (value.code == code) return value;
    }
    return null;
  }
}

/// 正文备份状态筛选。
enum CloudBookmarkContentFilter {
  all,
  synced,
  unsynced,
}

/// 收藏排序方式。
enum CloudBookmarkSortBy {
  bookmarkedAtDesc('bookmarked_at_desc'),
  bookmarkedAtAsc('bookmarked_at_asc'),
  updatedAtDesc('updated_at_desc'),
  frequentlyOpened('frequently_opened');

  const CloudBookmarkSortBy(this.code);
  final String code;

  static CloudBookmarkSortBy fromCode(String? code) {
    if (code == null || code.isEmpty) {
      return CloudBookmarkSortBy.bookmarkedAtDesc;
    }
    for (final value in values) {
      if (value.code == code) return value;
    }
    return CloudBookmarkSortBy.bookmarkedAtDesc;
  }
}

/// 本地收藏条目（本地主存，同时支持 WebDAV 双向同步、Notion 同步与 JSON/Markdown 导出）。
class CloudBookmarkItem {
  const CloudBookmarkItem({
    required this.remoteId,
    this.backendType = CloudBookmarkBackendType.local,
    required this.topicId,
    this.postId,
    this.postNumber,
    required this.title,
    required this.url,
    this.author = '',
    this.authorAvatarTemplate,
    this.siteCategory,
    this.siteTags = const [],
    this.category,
    this.tags = const [],
    this.note = '',
    required this.bookmarkedAt,
    required this.updatedAt,
    this.localContentSavedAt,
    this.contentSyncedAt,
    this.notionPageId,
    this.docUrl,
    this.remoteUrl,
    this.deletedAt,
    this.pinned = false,
    this.pinnedAt,
    this.lastOpenedAt,
    this.openCount = 0,
  });

  /// 条目持久化主键（本地默认等于 [dedupeKey]；Notion 单独记录在 [notionPageId]）。
  final String remoteId;

  final CloudBookmarkBackendType backendType;

  /// 话题 ID。
  final int topicId;

  /// 楼层 ID；为空或 <= 0 表示整篇话题级收藏。
  final int? postId;

  /// 楼层号，用于回跳定位。
  final int? postNumber;

  final String title;
  final String url;
  final String author;
  final String? authorAvatarTemplate;

  String? authorAvatarUrl({required int size}) {
    final username = author.trim().toLowerCase();
    if (username.isEmpty) return null;
    final template = _normalizeOptionalString(authorAvatarTemplate);
    if (template != null) {
      final url = UrlHelper.resolveUrlWithCdn(
        AvatarUrl.resolve(template, size: size),
      );
      // 收藏也能从外部文件导入，仅加载本站及其可信图片域名。
      final uri = Uri.tryParse(url);
      if (uri != null &&
          uri.scheme == 'https' &&
          UrlHelper.isTrustedImageHost(uri)) {
        return url;
      }
    }

    // 旧收藏只有用户名。站点会把已失效的正数上传 ID 重定向到当前头像，
    // 直接走头像图片缓存，无需为每条收藏查询用户资料。
    final host = Uri.parse(AppConstants.baseUrl).host;
    return UrlHelper.resolveUrlWithCdn(
      '/user_avatar/$host/${Uri.encodeComponent(username)}/${AvatarUrl.selectSize(size)}/1.png',
    );
  }

  /// 原站分类与标签（收藏/导入时自动记录）。
  final String? siteCategory;
  final List<String> siteTags;

  /// 用户自定义分类（单选）、自定义标签（多选）与备注。
  final String? category;
  final List<String> tags;
  final String note;

  /// 收藏时间（本地时间，解析自 UTC）。
  final DateTime bookmarkedAt;

  /// 最后编辑时间（用于多端 WebDAV 合并与排序）。
  final DateTime updatedAt;

  /// 本地离线 Markdown 正文保存时间（非空表示本地和 WebDAV `articles/` 存有正文）。
  final DateTime? localContentSavedAt;

  /// Notion 正文同步时间。
  final DateTime? contentSyncedAt;

  /// 关联的 Notion Page ID（同步到 Notion 后回填，元数据变更时原地更新不覆盖正文）。
  final String? notionPageId;

  /// 关联的外部云文档链接（如 Notion 页面 URL）。
  final String? docUrl;

  /// 远端记录直达链接（如 Notion 页面 URL）。
  final String? remoteUrl;

  /// 软删除时间戳（用于 WebDAV 跨设备同步墓碑，非空时在 UI 中隐藏）。
  final DateTime? deletedAt;

  /// 是否置顶（置顶条目在全部和分类视图中始终排最前）。
  final bool pinned;

  /// 置顶时间（多条置顶按最近置顶优先排序）。
  final DateTime? pinnedAt;

  /// 最近打开时间（用于「最近常看」排序）。
  final DateTime? lastOpenedAt;

  /// 累计打开次数（用于「最近常看」排序）。
  final int openCount;

  bool get isPostLevel => postId != null && postId! > 0;

  bool get isDeleted => deletedAt != null;

  bool get hasLocalArticle => localContentSavedAt != null;

  bool get hasNotionBackup =>
      (notionPageId != null && notionPageId!.isNotEmpty) ||
      (effectiveDocumentUrl != null && effectiveDocumentUrl!.isNotEmpty);

  /// 是否已有离线正文或 Notion 正文备份。
  bool get hasContentBackup =>
      localContentSavedAt != null || contentSyncedAt != null;

  /// 复合业务唯一键：`topicId:postId`（整帖收藏 `postId` 归一化为 0）。
  String get dedupeKey => buildDedupeKey(topicId, postId);

  /// 本地及 WebDAV `articles/` 目录下的确定性 Markdown 文件名。
  String get localArticleFileName => buildArticleFileName(topicId, postId);

  /// 存储主键：优先用非空 [remoteId]，否则回落 [dedupeKey]。
  String get storageKey => remoteId.isNotEmpty ? remoteId : dedupeKey;

  /// 关联的 Notion 页面 ID（兼容旧数据中 `backendType == notion` 时存在 [remoteId] 的情况）。
  String? get effectiveNotionPageId {
    if (notionPageId != null && notionPageId!.isNotEmpty) return notionPageId;
    if (backendType == CloudBookmarkBackendType.notion &&
        remoteId.isNotEmpty &&
        remoteId != dedupeKey) {
      return remoteId;
    }
    return null;
  }

  /// 打开外部文档时优先使用的 URL（Notion 页面）。
  String? get effectiveDocumentUrl {
    if (docUrl != null && docUrl!.isNotEmpty) return docUrl;
    if (remoteUrl != null && remoteUrl!.isNotEmpty) return remoteUrl;
    return null;
  }

  static String buildDedupeKey(int topicId, [int? postId]) {
    final normalizedPostId = (postId != null && postId > 0) ? postId : 0;
    return '$topicId:$normalizedPostId';
  }

  static String buildArticleFileName(int topicId, [int? postId]) {
    if (postId != null && postId > 0) {
      return 'topic_${topicId}_post_$postId.md';
    }
    return 'topic_$topicId.md';
  }

  CloudBookmarkItem copyWith({
    String? remoteId,
    CloudBookmarkBackendType? backendType,
    int? topicId,
    int? postId,
    bool clearPostId = false,
    int? postNumber,
    bool clearPostNumber = false,
    String? title,
    String? url,
    String? author,
    String? authorAvatarTemplate,
    String? siteCategory,
    bool clearSiteCategory = false,
    List<String>? siteTags,
    String? category,
    bool clearCategory = false,
    List<String>? tags,
    String? note,
    DateTime? bookmarkedAt,
    DateTime? updatedAt,
    DateTime? localContentSavedAt,
    bool clearLocalContentSavedAt = false,
    DateTime? contentSyncedAt,
    bool clearContentSyncedAt = false,
    String? notionPageId,
    bool clearNotionPageId = false,
    String? docUrl,
    bool clearDocUrl = false,
    String? remoteUrl,
    bool clearRemoteUrl = false,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    bool? pinned,
    DateTime? pinnedAt,
    bool clearPinnedAt = false,
    DateTime? lastOpenedAt,
    bool clearLastOpenedAt = false,
    int? openCount,
  }) {
    return CloudBookmarkItem(
      remoteId: remoteId ?? this.remoteId,
      backendType: backendType ?? this.backendType,
      topicId: topicId ?? this.topicId,
      postId: clearPostId ? null : (postId ?? this.postId),
      postNumber: clearPostNumber ? null : (postNumber ?? this.postNumber),
      title: title ?? this.title,
      url: url ?? this.url,
      author: author ?? this.author,
      authorAvatarTemplate:
          authorAvatarTemplate ??
          (author == null || author == this.author
              ? this.authorAvatarTemplate
              : null),
      siteCategory: clearSiteCategory
          ? null
          : (siteCategory ?? this.siteCategory),
      siteTags: siteTags ?? this.siteTags,
      category: clearCategory ? null : (category ?? this.category),
      tags: tags ?? this.tags,
      note: note ?? this.note,
      bookmarkedAt: bookmarkedAt ?? this.bookmarkedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      localContentSavedAt: clearLocalContentSavedAt
          ? null
          : (localContentSavedAt ?? this.localContentSavedAt),
      contentSyncedAt: clearContentSyncedAt
          ? null
          : (contentSyncedAt ?? this.contentSyncedAt),
      notionPageId: clearNotionPageId
          ? null
          : (notionPageId ?? this.notionPageId),
      docUrl: clearDocUrl ? null : (docUrl ?? this.docUrl),
      remoteUrl: clearRemoteUrl ? null : (remoteUrl ?? this.remoteUrl),
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      pinned: pinned ?? this.pinned,
      pinnedAt: clearPinnedAt ? null : (pinnedAt ?? this.pinnedAt),
      lastOpenedAt: clearLastOpenedAt
          ? null
          : (lastOpenedAt ?? this.lastOpenedAt),
      openCount: openCount ?? this.openCount,
    );
  }

  Map<String, dynamic> toCacheJson() => {
    'remote_id': storageKey,
    'backend_type': backendType.code,
    'topic_id': topicId,
    if (postId != null && postId! > 0) 'post_id': postId,
    if (postNumber != null && postNumber! > 0) 'post_number': postNumber,
    'title': title,
    'url': url,
    'author': author,
    if (authorAvatarTemplate != null)
      'author_avatar_template': authorAvatarTemplate,
    if (siteCategory != null && siteCategory!.isNotEmpty)
      'site_category': siteCategory,
    'site_tags': siteTags,
    if (category != null && category!.isNotEmpty) 'category': category,
    'tags': tags,
    'note': note,
    'bookmarked_at': bookmarkedAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    if (localContentSavedAt != null)
      'local_content_saved_at': localContentSavedAt!.toUtc().toIso8601String(),
    if (contentSyncedAt != null)
      'content_synced_at': contentSyncedAt!.toUtc().toIso8601String(),
    if (effectiveNotionPageId != null) 'notion_page_id': effectiveNotionPageId,
    if (docUrl != null && docUrl!.isNotEmpty) 'doc_url': docUrl,
    if (remoteUrl != null && remoteUrl!.isNotEmpty) 'remote_url': remoteUrl,
    if (deletedAt != null) 'deleted_at': deletedAt!.toUtc().toIso8601String(),
    if (pinned) 'pinned': true,
    if (pinned && pinnedAt != null)
      'pinned_at': pinnedAt!.toUtc().toIso8601String(),
    if (lastOpenedAt != null)
      'last_opened_at': lastOpenedAt!.toUtc().toIso8601String(),
    if (openCount > 0) 'open_count': openCount,
  };

  factory CloudBookmarkItem.fromCacheJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final backend =
        CloudBookmarkBackendType.fromCode(json['backend_type'] as String?) ??
        CloudBookmarkBackendType.local;
    final topicId = (json['topic_id'] as num?)?.toInt() ?? 0;
    final rawPostId = (json['post_id'] as num?)?.toInt();
    final postId = (rawPostId != null && rawPostId > 0) ? rawPostId : null;
    final rawPostNumber = (json['post_number'] as num?)?.toInt();
    final rawRemoteId = _normalizeOptionalString(json['remote_id'] as String?);
    final rawNotionPageId = _normalizeOptionalString(
      json['notion_page_id'] as String?,
    );
    final resolvedRemoteId =
        rawRemoteId ?? buildDedupeKey(topicId, postId);
    final resolvedNotionPageId =
        rawNotionPageId ??
        (backend == CloudBookmarkBackendType.notion &&
                resolvedRemoteId != buildDedupeKey(topicId, postId)
            ? resolvedRemoteId
            : null);

    return CloudBookmarkItem(
      remoteId: resolvedRemoteId,
      backendType: backend,
      topicId: topicId,
      postId: postId,
      postNumber: (rawPostNumber != null && rawPostNumber > 0)
          ? rawPostNumber
          : null,
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
      author: json['author'] as String? ?? '',
      authorAvatarTemplate: _normalizeOptionalString(
        json['author_avatar_template'] as String?,
      ),
      siteCategory: _normalizeOptionalString(json['site_category'] as String?),
      siteTags: _normalizeStringList(json['site_tags']),
      category: _normalizeOptionalString(json['category'] as String?),
      tags: _normalizeStringList(json['tags']),
      note: json['note'] as String? ?? '',
      bookmarkedAt:
          TimeUtils.parseUtcTime(json['bookmarked_at'] as String?) ?? now,
      updatedAt: TimeUtils.parseUtcTime(json['updated_at'] as String?) ?? now,
      localContentSavedAt: TimeUtils.parseUtcTime(
        json['local_content_saved_at'] as String?,
      ),
      contentSyncedAt: TimeUtils.parseUtcTime(
        json['content_synced_at'] as String?,
      ),
      notionPageId: resolvedNotionPageId,
      docUrl: _normalizeOptionalString(json['doc_url'] as String?),
      remoteUrl: _normalizeOptionalString(json['remote_url'] as String?),
      deletedAt: TimeUtils.parseUtcTime(json['deleted_at'] as String?),
      pinned: json['pinned'] == true,
      pinnedAt: TimeUtils.parseUtcTime(json['pinned_at'] as String?),
      lastOpenedAt: TimeUtils.parseUtcTime(json['last_opened_at'] as String?),
      openCount: ((json['open_count'] as num?)?.toInt() ?? 0).clamp(0, 1 << 30),
    );
  }

  /// 从已加载的 [TopicDetail]（及可选单楼 [Post]）构造本地收藏草稿，不发起任何 L 站请求。
  factory CloudBookmarkItem.fromTopicDetail({
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
    required TopicDetail detail,
    Post? post,
    String? siteCategoryName,
    String? category,
    List<String> tags = const [],
    String note = '',
    String? remoteId,
  }) {
    final now = DateTime.now();
    // 跳转到中间楼层时，已加载的第一条回复不一定是主楼。
    final authorPost =
        post ??
        detail.postStream.posts.where((p) => p.postNumber == 1).firstOrNull;
    final targetPost = post;
    final isPost = targetPost != null;
    final title = isPost
        ? '${detail.title} · @${targetPost.username} #${targetPost.postNumber}'
        : detail.title;
    final url = isPost
        ? '${AppConstants.baseUrl}/t/${detail.slug}/${detail.id}/${targetPost.postNumber}'
        : '${AppConstants.baseUrl}/t/${detail.slug}/${detail.id}';
    final author = authorPost?.username ?? detail.createdBy?.username ?? '';
    final avatarTemplate =
        _normalizeOptionalString(authorPost?.avatarTemplate) ??
        (detail.createdBy?.username == author
            ? _normalizeOptionalString(detail.createdBy?.avatarTemplate)
            : null);
    final postId = isPost ? targetPost.id : null;
    return CloudBookmarkItem(
      remoteId: (remoteId != null && remoteId.isNotEmpty)
          ? remoteId
          : buildDedupeKey(detail.id, postId),
      backendType: backendType,
      topicId: detail.id,
      postId: postId,
      postNumber: isPost ? targetPost.postNumber : 1,
      title: title,
      url: url,
      author: author,
      authorAvatarTemplate: avatarTemplate,
      siteCategory: _normalizeOptionalString(siteCategoryName),
      siteTags: (detail.tags ?? const <Tag>[])
          .map((t) => t.name.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false),
      category: _normalizeOptionalString(category),
      tags: _normalizeStringList(tags),
      note: note.trim(),
      bookmarkedAt: now,
      updatedAt: now,
    );
  }

  /// 从论坛书签列表的 [Topic] 构造导入草稿（仅元数据，0 额外请求）。
  factory CloudBookmarkItem.fromOfficialTopic({
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
    required Topic topic,
    String? siteCategoryName,
    String? overrideCategory,
    List<String> extraTags = const [],
  }) {
    final now = DateTime.now();
    final postNumber = topic.bookmarkedPostNumber;
    final hasPostTarget =
        topic.bookmarkableType == 'Post' &&
        postNumber != null &&
        postNumber > 0;
    final url = hasPostTarget
        ? '${AppConstants.baseUrl}/t/${topic.slug}/${topic.id}/$postNumber'
        : '${AppConstants.baseUrl}/t/${topic.slug}/${topic.id}';
    final mappedCategory =
        _normalizeOptionalString(overrideCategory) ??
        normalizeBookmarkName(topic.bookmarkName);
    final poster = topic.posters.firstOrNull?.user;
    final posterName = _normalizeOptionalString(poster?.username);
    return CloudBookmarkItem(
      remoteId: buildDedupeKey(topic.id),
      backendType: backendType,
      topicId: topic.id,
      postId: null,
      postNumber: postNumber,
      title: topic.title,
      url: url,
      author: posterName ?? topic.lastPosterUsername ?? '',
      authorAvatarTemplate: posterName == null
          ? null
          : _normalizeOptionalString(poster?.avatarTemplate),
      siteCategory: _normalizeOptionalString(siteCategoryName),
      siteTags: topic.tags
          .map((t) => t.name.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false),
      category: mappedCategory,
      tags: _normalizeStringList(extraTags),
      note: '',
      bookmarkedAt: topic.createdAt ?? now,
      updatedAt: topic.lastPostedAt ?? topic.createdAt ?? now,
    );
  }

  static String? _normalizeOptionalString(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<String> _normalizeStringList(Object? raw) {
    if (raw is! Iterable) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final trimmed = item.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(trimmed)) {
        out.add(trimmed);
      }
    }
    return List.unmodifiable(out);
  }
}

/// 纯函数：合并两份收藏清单（按 `dedupeKey` 匹配，较新 `updatedAt` 胜出，并保留关联元数据）。
List<CloudBookmarkItem> mergeBookmarkLists(
  List<CloudBookmarkItem> localItems,
  List<CloudBookmarkItem> incomingItems,
) {
  final merged = <String, CloudBookmarkItem>{};
  for (final item in localItems) {
    merged[item.dedupeKey] = item;
  }
  for (final incoming in incomingItems) {
    final existing = merged[incoming.dedupeKey];
    if (existing == null) {
      merged[incoming.dedupeKey] = incoming.copyWith(
        remoteId: incoming.dedupeKey,
        backendType: CloudBookmarkBackendType.local,
      );
      continue;
    }

    final incomingEffectiveTime = incoming.deletedAt ?? incoming.updatedAt;
    final existingEffectiveTime = existing.deletedAt ?? existing.updatedAt;
    final winner = incomingEffectiveTime.isAfter(existingEffectiveTime)
        ? incoming
        : existing;
    final loser = identical(winner, incoming) ? existing : incoming;

    // 保留两边已有的关联信息（如 Notion 链接或离线正文时间），避免单边覆盖丢失；
    // 打开次数与最近打开时间按两边最大值合并，兼容跨设备同步与 Notion 拉取（远端无此字段）。
    final mergedOpenCount = winner.openCount >= loser.openCount
        ? winner.openCount
        : loser.openCount;
    final incomingFromNotion =
        incoming.backendType == CloudBookmarkBackendType.notion;
    final resolvedPinned = incomingFromNotion && identical(winner, incoming)
        ? existing.pinned
        : winner.pinned;
    final resolvedPinnedAt = resolvedPinned
        ? (incomingFromNotion && identical(winner, incoming)
              ? existing.pinnedAt
              : (winner.pinnedAt ?? loser.pinnedAt))
        : null;
    merged[incoming.dedupeKey] = winner.copyWith(
      remoteId: winner.dedupeKey,
      backendType: CloudBookmarkBackendType.local,
      authorAvatarTemplate:
          winner.authorAvatarTemplate ??
          (winner.author == loser.author ? loser.authorAvatarTemplate : null),
      notionPageId: winner.effectiveNotionPageId ?? loser.effectiveNotionPageId,
      docUrl: winner.docUrl ?? loser.docUrl,
      remoteUrl: winner.remoteUrl ?? loser.remoteUrl,
      contentSyncedAt: _maxDateTime(
        winner.contentSyncedAt,
        loser.contentSyncedAt,
      ),
      localContentSavedAt: _maxDateTime(
        winner.localContentSavedAt,
        loser.localContentSavedAt,
      ),
      pinned: resolvedPinned,
      pinnedAt: resolvedPinnedAt,
      clearPinnedAt: !resolvedPinned,
      lastOpenedAt: _maxDateTime(winner.lastOpenedAt, loser.lastOpenedAt),
      openCount: mergedOpenCount,
    );
  }
  final out = merged.values.toList()
    ..sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));
  return out;
}

DateTime? _maxDateTime(DateTime? a, DateTime? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a.isAfter(b) ? a : b;
}

/// 未分类筛选哨兵值。
const String kCloudBookmarkUnsetCategory = '__cloud_category_unset__';

/// 收藏本地高级过滤条件（纯值对象）。
class CloudBookmarkFilter {
  const CloudBookmarkFilter({
    this.category,
    this.tags = const <String>{},
    this.matchAllTags = false,
    this.siteCategory,
    this.siteTag,
    this.contentFilter = CloudBookmarkContentFilter.all,
    this.query = '',
    this.sortBy = CloudBookmarkSortBy.bookmarkedAtDesc,
  });

  /// `null` = 全部；[kCloudBookmarkUnsetCategory] = 未分类；其余为指定分类名。
  final String? category;

  /// 用户自定义标签多选。
  final Set<String> tags;

  /// `false` = 包含任意标签（OR）；`true` = 同时包含全部已选标签（AND）。
  final bool matchAllTags;

  /// 原站分类过滤。
  final String? siteCategory;

  /// 原站标签过滤。
  final String? siteTag;

  /// 正文备份状态过滤。
  final CloudBookmarkContentFilter contentFilter;

  /// 本地关键词搜索（匹配标题、备注、作者、分类与标签）。
  final String query;

  final CloudBookmarkSortBy sortBy;

  bool get hasActiveFilters =>
      category != null ||
      tags.isNotEmpty ||
      siteCategory != null ||
      siteTag != null ||
      contentFilter != CloudBookmarkContentFilter.all ||
      query.trim().isNotEmpty;

  int get activeFilterCount {
    var count = 0;
    if (category != null) count++;
    if (tags.isNotEmpty) count++;
    if (siteCategory != null) count++;
    if (siteTag != null) count++;
    if (contentFilter != CloudBookmarkContentFilter.all) count++;
    return count;
  }

  CloudBookmarkFilter copyWith({
    String? category,
    bool clearCategory = false,
    Set<String>? tags,
    bool? matchAllTags,
    String? siteCategory,
    bool clearSiteCategory = false,
    String? siteTag,
    bool clearSiteTag = false,
    CloudBookmarkContentFilter? contentFilter,
    String? query,
    CloudBookmarkSortBy? sortBy,
  }) {
    return CloudBookmarkFilter(
      category: clearCategory ? null : (category ?? this.category),
      tags: tags ?? this.tags,
      matchAllTags: matchAllTags ?? this.matchAllTags,
      siteCategory: clearSiteCategory
          ? null
          : (siteCategory ?? this.siteCategory),
      siteTag: clearSiteTag ? null : (siteTag ?? this.siteTag),
      contentFilter: contentFilter ?? this.contentFilter,
      query: query ?? this.query,
      sortBy: sortBy ?? this.sortBy,
    );
  }
}

/// 聚合统计结果：用于展示分类栏、标签候选与原站维度筛选项。
class CloudBookmarkFacets {
  const CloudBookmarkFacets({
    required this.totalCount,
    required this.unsetCategoryCount,
    required this.categoryCounts,
    required this.tagCounts,
    required this.siteCategoryCounts,
    required this.siteTagCounts,
    required this.syncedContentCount,
  });

  final int totalCount;
  final int unsetCategoryCount;
  final Map<String, int> categoryCounts;
  final Map<String, int> tagCounts;
  final Map<String, int> siteCategoryCounts;
  final Map<String, int> siteTagCounts;
  final int syncedContentCount;

  int get unsyncedContentCount => totalCount - syncedContentCount;

  List<String> get sortedCategories => _sortKeysByCount(categoryCounts);
  List<String> get sortedTags => _sortKeysByCount(tagCounts);
  List<String> get sortedSiteCategories => _sortKeysByCount(siteCategoryCounts);
  List<String> get sortedSiteTags => _sortKeysByCount(siteTagCounts);

  static List<String> _sortKeysByCount(Map<String, int> map) {
    final entries = map.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });
    return entries.map((e) => e.key).toList(growable: false);
  }
}

/// 纯函数：统计未删除收藏的各维度计数。
CloudBookmarkFacets buildCloudBookmarkFacets(List<CloudBookmarkItem> items) {
  final categoryCounts = <String, int>{};
  final tagCounts = <String, int>{};
  final siteCategoryCounts = <String, int>{};
  final siteTagCounts = <String, int>{};
  var unsetCategoryCount = 0;
  var syncedContentCount = 0;
  var totalCount = 0;

  for (final item in items) {
    if (item.isDeleted) continue;
    totalCount++;
    final cat = item.category;
    if (cat == null || cat.isEmpty) {
      unsetCategoryCount++;
    } else {
      categoryCounts.update(cat, (v) => v + 1, ifAbsent: () => 1);
    }

    for (final tag in item.tags) {
      tagCounts.update(tag, (v) => v + 1, ifAbsent: () => 1);
    }

    final sc = item.siteCategory;
    if (sc != null && sc.isNotEmpty) {
      siteCategoryCounts.update(sc, (v) => v + 1, ifAbsent: () => 1);
    }

    for (final st in item.siteTags) {
      siteTagCounts.update(st, (v) => v + 1, ifAbsent: () => 1);
    }

    if (item.hasContentBackup) {
      syncedContentCount++;
    }
  }

  return CloudBookmarkFacets(
    totalCount: totalCount,
    unsetCategoryCount: unsetCategoryCount,
    categoryCounts: categoryCounts,
    tagCounts: tagCounts,
    siteCategoryCounts: siteCategoryCounts,
    siteTagCounts: siteTagCounts,
    syncedContentCount: syncedContentCount,
  );
}

/// 纯函数：对本地收藏执行组合过滤与排序（自动排除软删除墓碑，0 网络请求）。
List<CloudBookmarkItem> filterCloudBookmarks(
  List<CloudBookmarkItem> items,
  CloudBookmarkFilter filter,
) {
  final q = filter.query.trim().toLowerCase();
  final out = items.where((item) {
    if (item.isDeleted) return false;

    // 1. 我的分类
    if (filter.category != null) {
      if (filter.category == kCloudBookmarkUnsetCategory) {
        if (item.category != null && item.category!.isNotEmpty) return false;
      } else if (item.category != filter.category) {
        return false;
      }
    }

    // 2. 我的标签（OR / AND）
    if (filter.tags.isNotEmpty) {
      if (filter.matchAllTags) {
        for (final t in filter.tags) {
          if (!item.tags.contains(t)) return false;
        }
      } else {
        var matched = false;
        for (final t in filter.tags) {
          if (item.tags.contains(t)) {
            matched = true;
            break;
          }
        }
        if (!matched) return false;
      }
    }

    // 3. 原站分类
    if (filter.siteCategory != null &&
        item.siteCategory != filter.siteCategory) {
      return false;
    }

    // 4. 原站标签
    if (filter.siteTag != null && !item.siteTags.contains(filter.siteTag)) {
      return false;
    }

    // 5. 正文备份状态
    switch (filter.contentFilter) {
      case CloudBookmarkContentFilter.all:
        break;
      case CloudBookmarkContentFilter.synced:
        if (!item.hasContentBackup) return false;
      case CloudBookmarkContentFilter.unsynced:
        if (item.hasContentBackup) return false;
    }

    // 6. 关键词
    if (q.isNotEmpty) {
      final hitTitle = item.title.toLowerCase().contains(q);
      final hitNote = item.note.toLowerCase().contains(q);
      final hitAuthor = item.author.toLowerCase().contains(q);
      final hitCategory = (item.category ?? '').toLowerCase().contains(q);
      final hitTag = item.tags.any((t) => t.toLowerCase().contains(q));
      final hitSiteTag = item.siteTags.any((t) => t.toLowerCase().contains(q));
      if (!hitTitle &&
          !hitNote &&
          !hitAuthor &&
          !hitCategory &&
          !hitTag &&
          !hitSiteTag) {
        return false;
      }
    }

    return true;
  }).toList();

  out.sort((a, b) {
    // 置顶条目始终排在最前面，多条置顶按最近置顶优先
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (a.pinned && b.pinned) {
      final aPin = a.pinnedAt ?? a.updatedAt;
      final bPin = b.pinnedAt ?? b.updatedAt;
      final pinCmp = bPin.compareTo(aPin);
      if (pinCmp != 0) return pinCmp;
    }

    switch (filter.sortBy) {
      case CloudBookmarkSortBy.bookmarkedAtDesc:
        final cmp = b.bookmarkedAt.compareTo(a.bookmarkedAt);
        if (cmp != 0) return cmp;
        return b.updatedAt.compareTo(a.updatedAt);
      case CloudBookmarkSortBy.bookmarkedAtAsc:
        final cmp = a.bookmarkedAt.compareTo(b.bookmarkedAt);
        if (cmp != 0) return cmp;
        return a.updatedAt.compareTo(b.updatedAt);
      case CloudBookmarkSortBy.updatedAtDesc:
        final cmp = b.updatedAt.compareTo(a.updatedAt);
        if (cmp != 0) return cmp;
        return b.bookmarkedAt.compareTo(a.bookmarkedAt);
      case CloudBookmarkSortBy.frequentlyOpened:
        final countCmp = b.openCount.compareTo(a.openCount);
        if (countCmp != 0) return countCmp;
        final aOpened = a.lastOpenedAt;
        final bOpened = b.lastOpenedAt;
        if (aOpened != null && bOpened != null) {
          final openCmp = bOpened.compareTo(aOpened);
          if (openCmp != 0) return openCmp;
        } else if (aOpened != null || bOpened != null) {
          return aOpened != null ? -1 : 1;
        }
        return b.bookmarkedAt.compareTo(a.bookmarkedAt);
    }
  });

  return out;
}
