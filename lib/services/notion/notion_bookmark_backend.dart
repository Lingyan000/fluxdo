import 'package:flutter/foundation.dart';

import '../../models/cloud_bookmark.dart';
import '../../models/topic.dart';
import '../../utils/export_utils.dart';
import '../../utils/time_utils.dart';
import '../cloud_bookmarks/cloud_bookmark_backend.dart';
import '../discourse/discourse_service.dart';
import 'notion_client.dart';
import 'notion_config.dart';
import 'notion_sync_service.dart';

/// Notion 云端书签库后端实现。
///
/// - Database 行存储书签元数据（分类、多标签、备注、原站信息、正文同步时间）；
/// - 行本身即为 Notion Page，手动或日常备份正文时直接写入 Page Body，
///   改元数据只用 `PATCH /v1/pages/{id}` 绝不覆盖正文。
class NotionBookmarkBackend implements CloudBookmarkBackend {
  NotionBookmarkBackend({
    required this.config,
    NotionClient? client,
    NotionSyncService? syncService,
  }) : assert(config.isComplete, 'NotionConfig 必须配置完整'),
       _client = client ?? NotionClient(config.integrationToken!),
       _syncService =
           syncService ??
           NotionSyncService(
             config: config,
             client: client ?? NotionClient(config.integrationToken!),
           );

  final NotionConfig config;
  final NotionClient _client;
  final NotionSyncService _syncService;
  bool _schemaEnsured = false;
  String _titlePropertyName = 'Name';
  Map<String, String>? _propertyTypes;

  /// 按 databaseId 进程内缓存已校验的 schema 元信息，避免每次单条同步都重复拉取 database。
  static final Map<
    String,
    ({String titlePropertyName, Map<String, String> propertyTypes})
  >
  _schemaCache = {};

  /// 清理已缓存的 database schema（数据库升级或重新绑定时调用）。
  static void clearSchemaCache([String? databaseId]) {
    if (databaseId == null) {
      _schemaCache.clear();
    } else {
      _schemaCache.remove(databaseId);
    }
  }

  @override
  CloudBookmarkBackendType get type => CloudBookmarkBackendType.notion;

  Future<void> _ensureSchemaOnce() async {
    if (_schemaEnsured) return;
    final dbId = config.databaseId!;
    final cached = _schemaCache[dbId];
    if (cached != null) {
      _titlePropertyName = cached.titlePropertyName;
      _propertyTypes = cached.propertyTypes;
      _schemaEnsured = true;
      return;
    }

    // 1. 拉取数据库元信息，识别真实 title 属性名与现有列类型
    var db = await _client.retrieveDatabase(dbId);
    _captureSchemaMetadata(db);

    // 2. 尝试补齐缺失的标准书签列
    final existing = db['properties'] as Map<String, dynamic>? ?? const {};
    final missing = <String, dynamic>{};
    for (final entry in NotionClient.bookmarkDatabaseProperties.entries) {
      if (entry.key == 'Name') continue;
      if (!existing.containsKey(entry.key)) {
        missing[entry.key] = entry.value;
      }
    }
    if (missing.isNotEmpty) {
      try {
        await _client.ensureBookmarkDatabaseSchema(dbId);
        db = await _client.retrieveDatabase(dbId);
        _captureSchemaMetadata(db);
      } catch (e) {
        debugPrint('[NotionBookmarkBackend] ensureSchema warning: $e');
      }
    }
    if (_propertyTypes != null) {
      _schemaCache[dbId] = (
        titlePropertyName: _titlePropertyName,
        propertyTypes: Map<String, String>.unmodifiable(_propertyTypes!),
      );
    }
    _schemaEnsured = true;
  }

  void _captureSchemaMetadata(Map<String, dynamic> db) {
    final props = db['properties'] as Map<String, dynamic>? ?? const {};
    final types = <String, String>{};
    String? detectedTitle;
    for (final entry in props.entries) {
      if (entry.value is! Map<String, dynamic>) continue;
      final t = (entry.value as Map<String, dynamic>)['type'] as String?;
      if (t == null || t.isEmpty) continue;
      types[entry.key] = t;
      if (t == 'title' && detectedTitle == null) {
        detectedTitle = entry.key;
      }
    }
    if (detectedTitle != null && detectedTitle.isNotEmpty) {
      _titlePropertyName = detectedTitle;
    }
    if (types.isNotEmpty) {
      _propertyTypes = types;
    }
  }

  @override
  Future<CloudBookmarkFetchResult> fetchAll() async {
    final pages = await _client.queryDatabasePages(config.databaseId!);
    final items = <CloudBookmarkItem>[];
    for (final page in pages) {
      if (page['archived'] == true || page['in_trash'] == true) continue;
      final parsed = parsePageToItem(page);
      if (parsed != null) items.add(parsed);
    }
    return CloudBookmarkFetchResult(items: items, isFullSnapshot: true);
  }

  @override
  Future<CloudBookmarkFetchResult> fetchSince(DateTime sinceUtc) async {
    final pages = await _client.queryDatabasePages(
      config.databaseId!,
      editedAfterUtc: sinceUtc,
    );
    final items = <CloudBookmarkItem>[];
    final deleted = <String>{};
    for (final page in pages) {
      final id = page['id'] as String? ?? '';
      if (page['archived'] == true || page['in_trash'] == true) {
        if (id.isNotEmpty) deleted.add(id);
        continue;
      }
      final parsed = parsePageToItem(page);
      if (parsed != null) items.add(parsed);
    }
    return CloudBookmarkFetchResult(
      items: items,
      isFullSnapshot: false,
      deletedRemoteIds: deleted,
    );
  }

  @override
  Future<CloudBookmarkItem> upsertMetadata(
    CloudBookmarkItem draft, {
    bool skipRemoteLookup = false,
  }) async {
    final result = await _upsertMetadataInternal(
      draft,
      skipRemoteLookup: skipRemoteLookup,
    );
    return result.item;
  }

  Future<({CloudBookmarkItem item, bool createdNew})> _upsertMetadataInternal(
    CloudBookmarkItem draft, {
    bool skipRemoteLookup = false,
  }) async {
    await _ensureSchemaOnce();

    String? targetPageId = draft.effectiveNotionPageId;
    if (!skipRemoteLookup && targetPageId == null && draft.topicId > 0) {
      try {
        targetPageId = await _client.queryPage(
          config.databaseId!,
          topicId: draft.topicId,
          postId: draft.postId,
        );
      } on NotionApiException catch (e) {
        debugPrint('[NotionBookmarkBackend] queryPage before upsert failed: $e');
      }
    }

    final isUpdate = targetPageId != null && targetPageId.isNotEmpty;
    final properties = buildPageProperties(
      draft,
      titlePropertyName: _titlePropertyName,
      allowedPropertyTypes: _propertyTypes,
      isUpdate: isUpdate,
    );
    Map<String, dynamic> pageJson;
    if (isUpdate) {
      pageJson = await _client.updatePageProperties(targetPageId, properties);
    } else {
      pageJson = await _client.createPage(
        databaseId: config.databaseId!,
        properties: properties,
      );
    }

    final parsed = parsePageToItem(pageJson);
    if (parsed != null) return (item: parsed, createdNew: !isUpdate);

    final id = (pageJson['id'] as String?) ?? targetPageId ?? draft.remoteId;
    final url = (pageJson['url'] as String?) ?? _pageUrlFromId(id);
    return (
      item: draft.copyWith(
        remoteId: id,
        notionPageId: id,
        remoteUrl: url,
        docUrl: draft.hasContentBackup ? url : draft.docUrl,
        updatedAt: DateTime.now(),
      ),
      createdNew: !isUpdate,
    );
  }

  @override
  Future<void> deleteItem(String remoteId) async {
    if (remoteId.isEmpty) return;
    await _client.archivePage(remoteId);
  }

  @override
  Future<CloudBookmarkItem> syncContent({
    required CloudBookmarkItem item,
    required TopicDetail detail,
    Post? post,
    required bool includeAllPosts,
    void Function(int current, int total)? onProgress,
    bool Function()? isAccountStillValid,
    DiscourseService? discourseService,
  }) async {
    await _ensureSchemaOnce();

    // 1. 确保目标 Page 存在（不重建，不丢分类/标签/备注）
    final CloudBookmarkItem ensured;
    final bool createdNew;
    if (item.effectiveNotionPageId != null) {
      ensured = item;
      createdNew = false;
    } else {
      final res = await _upsertMetadataInternal(item);
      ensured = res.item;
      createdNew = res.createdNew;
    }
    final pageId = ensured.effectiveNotionPageId ?? ensured.remoteId;

    // 建页完成返回后若已切号或登出，立即中止正文同步阶段：
    // 绝不用新账号会话调 getPosts / getPostRaw，更不向原账号 Notion 写入正文块。
    if (isAccountStillValid != null && !isAccountStillValid()) {
      return ensured;
    }

    // 2~3. 准备帖子列表并转为 Notion blocks（全链路在 Zone 内透传账号校验与 DiscourseService）
    final List<Map<String, dynamic>> blocks;
    try {
      blocks = await ExportUtils.runWithAccountGuard(
        isAccountStillValid: isAccountStillValid,
        discourseService: discourseService,
        action: () async {
          final List<Post> posts;
          if (post != null) {
            posts = [post];
          } else if (!includeAllPosts && detail.postStream.posts.isNotEmpty) {
            posts = [detail.postStream.posts.first];
          } else {
            posts = await ExportUtils.fetchPostsForExport(
              detail: detail,
              scope: includeAllPosts
                  ? ExportScope.allPosts
                  : ExportScope.firstPostOnly,
              onProgress: onProgress,
              isAccountStillValid: isAccountStillValid,
              discourseService: discourseService,
            );
          }
          if (isAccountStillValid != null && !isAccountStillValid()) {
            throw const ExportAccountSwitchedException();
          }
          if (posts.isEmpty) {
            throw NotionApiException('No posts to sync');
          }

          return _syncService.convertPostsToBlocks(
            detail: detail,
            posts: posts,
          );
        },
      );
    } on ExportAccountSwitchedException {
      return ensured;
    }

    // 写入 Notion 正文块之前再做一次账号有效性复核，避免并发切号将他号会话读到的内容写入
    if (isAccountStillValid != null && !isAccountStillValid()) {
      return ensured;
    }

    await _syncService.replacePageContentBlocks(
      pageId: pageId,
      blocks: blocks,
      skipClearExisting: createdNew,
      onProgress: onProgress,
      isAccountStillValid: isAccountStillValid,
    );

    // 正文写入完成返回后再次复核账号有效性，避免切号后仍继续写回正文同步时间戳属性
    if (isAccountStillValid != null && !isAccountStillValid()) {
      return ensured;
    }

    // 4. 更新 Content Synced At / Synced 时间戳属性
    final syncedAt = DateTime.now();
    final updatedItem = ensured.copyWith(
      notionPageId: pageId,
      contentSyncedAt: syncedAt,
      docUrl: ensured.remoteUrl ?? _pageUrlFromId(pageId),
      remoteUrl: ensured.remoteUrl ?? _pageUrlFromId(pageId),
      updatedAt: syncedAt,
    );
    final pageJson = await _client.updatePageProperties(
      pageId,
      buildPageProperties(
        updatedItem,
        titlePropertyName: _titlePropertyName,
        allowedPropertyTypes: _propertyTypes,
        isUpdate: true,
      ),
    );
    return parsePageToItem(pageJson) ?? updatedItem;
  }

  /// 将 [CloudBookmarkItem] 编码为 Notion Page Properties。
  ///
  /// - 动态适配数据库真实的 `title` 列名（兼容「名称」「标题」「Title」「Name」等）；
  /// - 新建页面时省略空 `select` / 空 `date`，避免触发 Notion 400 validation_error；
  /// - 传入 [allowedPropertyTypes] 时自动过滤不存在或类型不匹配的列，兼容老库与自定义库。
  @visibleForTesting
  static Map<String, dynamic> buildPageProperties(
    CloudBookmarkItem item, {
    String titlePropertyName = 'Name',
    Map<String, String>? allowedPropertyTypes,
    bool isUpdate = false,
  }) {
    bool canWrite(String key, String expectedType) {
      if (allowedPropertyTypes == null) return true;
      return allowedPropertyTypes[key] == expectedType;
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final props = <String, dynamic>{
      titlePropertyName: {
        'title': [
          {
            'type': 'text',
            'text': {'content': _truncate(item.title, 200)},
          },
        ],
      },
    };

    if (item.url.isNotEmpty && canWrite('URL', 'url')) {
      props['URL'] = {'url': item.url};
    }
    if (canWrite('Topic ID', 'number')) {
      props['Topic ID'] = {'number': item.topicId};
    }
    if (canWrite('Post ID', 'number')) {
      props['Post ID'] = {'number': item.postId ?? 0};
    }
    if (item.postNumber != null &&
        item.postNumber! > 0 &&
        canWrite('Post Number', 'number')) {
      props['Post Number'] = {'number': item.postNumber};
    }
    if ((item.author.isNotEmpty || isUpdate) && canWrite('Author', 'rich_text')) {
      props['Author'] = {
        'rich_text': item.author.isEmpty
            ? const <Map<String, dynamic>>[]
            : [
                {
                  'type': 'text',
                  'text': {'content': _truncate(item.author, 200)},
                },
              ],
      };
    }
    if (canWrite('Site Category', 'select')) {
      if (item.siteCategory != null && item.siteCategory!.trim().isNotEmpty) {
        props['Site Category'] = {
          'select': {'name': _sanitizeSelectName(item.siteCategory!)},
        };
      } else if (isUpdate) {
        props['Site Category'] = {'select': null};
      }
    }
    if ((item.siteTags.isNotEmpty || isUpdate) &&
        canWrite('Site Tags', 'multi_select')) {
      props['Site Tags'] = {
        'multi_select': item.siteTags
            .map((t) => {'name': _sanitizeSelectName(t)})
            .where((m) => (m['name'] as String).isNotEmpty)
            .toList(),
      };
    }
    if (canWrite('Category', 'select')) {
      if (item.category != null && item.category!.trim().isNotEmpty) {
        props['Category'] = {
          'select': {'name': _sanitizeSelectName(item.category!)},
        };
      } else if (isUpdate) {
        props['Category'] = {'select': null};
      }
    }
    if ((item.tags.isNotEmpty || isUpdate) && canWrite('Tags', 'multi_select')) {
      props['Tags'] = {
        'multi_select': item.tags
            .map((t) => {'name': _sanitizeSelectName(t)})
            .where((m) => (m['name'] as String).isNotEmpty)
            .toList(),
      };
    }
    if ((item.note.isNotEmpty || isUpdate) && canWrite('Note', 'rich_text')) {
      props['Note'] = {
        'rich_text': item.note.isEmpty
            ? const <Map<String, dynamic>>[]
            : [
                {
                  'type': 'text',
                  'text': {'content': _truncate(item.note, 2000)},
                },
              ],
      };
    }
    if (canWrite('Bookmarked At', 'date')) {
      props['Bookmarked At'] = {
        'date': {'start': item.bookmarkedAt.toUtc().toIso8601String()},
      };
    }
    if (canWrite('Content Synced At', 'date')) {
      if (item.contentSyncedAt != null) {
        props['Content Synced At'] = {
          'date': {'start': item.contentSyncedAt!.toUtc().toIso8601String()},
        };
      } else if (isUpdate) {
        props['Content Synced At'] = {'date': null};
      }
    }
    if (canWrite('Synced', 'date')) {
      props['Synced'] = {
        'date': {'start': nowIso},
      };
    }
    return props;
  }

  /// 将 Notion Page JSON 解析为 [CloudBookmarkItem]。
  @visibleForTesting
  static CloudBookmarkItem? parsePageToItem(Map<String, dynamic> page) {
    final id = page['id'] as String? ?? '';
    if (id.isEmpty) return null;
    final props = page['properties'] as Map<String, dynamic>? ?? const {};

    final topicId = _readNumber(props['Topic ID']) ?? 0;
    final url = _readUrl(props['URL']) ?? '';
    // 至少要有 topicId 或 url 才算有效书签行
    if (topicId <= 0 && url.isEmpty) return null;

    final rawPostId = _readNumber(props['Post ID']);
    final postId = (rawPostId != null && rawPostId > 0) ? rawPostId : null;
    final rawPostNumber = _readNumber(props['Post Number']);
    final postNumber = (rawPostNumber != null && rawPostNumber > 0)
        ? rawPostNumber
        : _extractPostNumberFromUrl(url);

    final title = _readTitle(props) ?? '(untitled)';
    final author = _readRichText(props['Author']) ?? '';
    final siteCategory = _readSelect(props['Site Category']);
    final siteTags = _readMultiSelect(props['Site Tags']);
    final category = _readSelect(props['Category']);
    final tags = _readMultiSelect(props['Tags']);
    final note = _readRichText(props['Note']) ?? '';

    final createdTime = TimeUtils.parseUtcTime(
      page['created_time'] as String?,
    );
    final lastEditedTime = TimeUtils.parseUtcTime(
      page['last_edited_time'] as String?,
    );
    final bookmarkedAt =
        _readDate(props['Bookmarked At']) ??
        _readDate(props['Created']) ??
        createdTime ??
        DateTime.now();
    // 兼容旧版导出：若没有 Content Synced At 列但有老的 Synced 列且非本次仅元数据写入，
    // 这里严格优先读 Content Synced At，老版未升级的库回退读 Synced。
    final hasNewContentCol = props.containsKey('Content Synced At');
    final contentSyncedAt = hasNewContentCol
        ? _readDate(props['Content Synced At'])
        : _readDate(props['Synced']);

    final pageUrl = (page['url'] as String?) ?? _pageUrlFromId(id);

    return CloudBookmarkItem(
      remoteId: id,
      notionPageId: id,
      backendType: CloudBookmarkBackendType.notion,
      topicId: topicId > 0 ? topicId : (_extractTopicIdFromUrl(url) ?? 0),
      postId: postId,
      postNumber: postNumber,
      title: title,
      url: url,
      author: author,
      siteCategory: siteCategory,
      siteTags: siteTags,
      category: category,
      tags: tags,
      note: note,
      bookmarkedAt: bookmarkedAt,
      updatedAt: lastEditedTime ?? bookmarkedAt,
      contentSyncedAt: contentSyncedAt,
      docUrl: contentSyncedAt != null ? pageUrl : null,
      remoteUrl: pageUrl,
    );
  }

  /// Notion select/multi_select 选项名不允许包含逗号 `,`。
  static String _sanitizeSelectName(String raw) {
    return raw.trim().replaceAll(',', '、');
  }

  static String _truncate(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);

  static String _pageUrlFromId(String pageId) {
    return 'https://www.notion.so/${pageId.replaceAll('-', '')}';
  }

  static int? _readNumber(Object? prop) {
    if (prop is! Map<String, dynamic>) return null;
    final val = prop['number'];
    if (val is num) return val.toInt();
    return null;
  }

  static String? _readUrl(Object? prop) {
    if (prop is! Map<String, dynamic>) return null;
    final val = prop['url'] as String?;
    return (val != null && val.isNotEmpty) ? val : null;
  }

  static String? _readTitle(Map<String, dynamic> props) {
    // 先查 Name，再回退到任意 type == 'title' 的属性
    final named = props['Name'];
    if (named is Map<String, dynamic> && named['type'] == 'title') {
      final text = _readRichArray(named['title']);
      if (text != null && text.isNotEmpty) return text;
    }
    for (final value in props.values) {
      if (value is Map<String, dynamic> && value['type'] == 'title') {
        final text = _readRichArray(value['title']);
        if (text != null && text.isNotEmpty) return text;
      }
    }
    return null;
  }

  static String? _readRichText(Object? prop) {
    if (prop is! Map<String, dynamic>) return null;
    return _readRichArray(prop['rich_text']);
  }

  static String? _readRichArray(Object? arr) {
    if (arr is! List || arr.isEmpty) return null;
    final buf = StringBuffer();
    for (final item in arr) {
      if (item is Map<String, dynamic>) {
        final plain = item['plain_text'] as String?;
        if (plain != null) buf.write(plain);
      }
    }
    return buf.toString();
  }

  static String? _readSelect(Object? prop) {
    if (prop is! Map<String, dynamic>) return null;
    final sel = prop['select'];
    if (sel is Map<String, dynamic>) {
      final name = (sel['name'] as String?)?.trim();
      return (name != null && name.isNotEmpty) ? name : null;
    }
    return null;
  }

  static List<String> _readMultiSelect(Object? prop) {
    if (prop is! Map<String, dynamic>) return const [];
    final list = prop['multi_select'];
    if (list is! List) return const [];
    final out = <String>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        final name = (item['name'] as String?)?.trim();
        if (name != null && name.isNotEmpty) out.add(name);
      }
    }
    return List.unmodifiable(out);
  }

  static DateTime? _readDate(Object? prop) {
    if (prop is! Map<String, dynamic>) return null;
    final date = prop['date'];
    if (date is Map<String, dynamic>) {
      return TimeUtils.parseUtcTime(date['start'] as String?);
    }
    return null;
  }

  static int? _extractTopicIdFromUrl(String url) {
    final match = RegExp(r'/t/(?:[^/]+/)?(\d+)').firstMatch(url);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  static int? _extractPostNumberFromUrl(String url) {
    final match = RegExp(r'/t/[^/]+/\d+/(\d+)').firstMatch(url);
    return match == null ? null : int.tryParse(match.group(1)!);
  }
}
