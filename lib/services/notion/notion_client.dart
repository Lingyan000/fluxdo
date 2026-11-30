import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// Notion API 异常。
class NotionApiException implements Exception {
  NotionApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() =>
      'NotionApiException(${statusCode ?? '-'}${code != null ? '/$code' : ''}): $message';
}

/// `POST /v1/search` 返回的可访问对象摘要（Database 或 Page）。
class NotionAccessibleObject {
  const NotionAccessibleObject({
    required this.id,
    required this.objectType,
    required this.title,
    this.url,
    this.hasBookmarkSchema = false,
  });

  final String id;

  /// `'database'` 或 `'page'`。
  final String objectType;
  final String title;
  final String? url;
  final bool hasBookmarkSchema;

  bool get isDatabase => objectType == 'database';
  bool get isPage => objectType == 'page';
}

/// 从用户粘贴的 Notion URL、UUID 或 32 位十六进制字符串中提取标准 ID。
String? extractNotionIdFromInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  // 若包含 URL 查询参数（例如 `?v=...`），优先去掉 query/fragment 再取末尾 32 位 ID。
  final withoutQuery = trimmed.split('?').first.split('#').first;

  final dashedUuid = RegExp(
    r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',
  ).allMatches(withoutQuery);
  if (dashedUuid.isNotEmpty) {
    return dashedUuid.last.group(0)!.toLowerCase();
  }

  final compactHex = RegExp(r'[0-9a-fA-F]{32}').allMatches(withoutQuery);
  if (compactHex.isNotEmpty) {
    return compactHex.last.group(0)!.toLowerCase();
  }
  return null;
}

/// Notion API 薄封装。
///
/// 设计：
/// - 用独立 Dio 实例，不带任何 linux.do cookie；headers 固定 Authorization + Notion-Version
/// - 不做缓存、不做重试（除 429 速率限制）；调用方自己控制时序
/// - 方法返回原始 JSON Map，让上层决定怎么解析；只在 HTTP 非 2xx 时抛
class NotionClient {
  NotionClient(this.token, {Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://api.notion.com/v1/',
              headers: {
                'Authorization': 'Bearer $token',
                'Notion-Version': _notionVersion,
                'Content-Type': 'application/json',
              },
              // Notion 大多 < 5s，留点余量给国内网络。
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              // 我们自己根据 statusCode 抛 NotionApiException
              validateStatus: (_) => true,
            ),
          );

  static const String _notionVersion = '2022-06-28';

  final String token;
  final Dio _dio;

  /// 查询 database 里匹配 (topicId, postId) 的第一个 page id。
  /// [postId] 传 `null` 表示查"整篇话题"的 page (Post ID 字段为空或 0)。
  /// 找不到返回 null。
  Future<String?> queryPage(
    String databaseId, {
    required int topicId,
    int? postId,
    String topicIdProperty = 'Topic ID',
    String postIdProperty = 'Post ID',
  }) async {
    final filters = <Map<String, dynamic>>[
      {
        'property': topicIdProperty,
        'number': {'equals': topicId},
      },
    ];
    if (postId != null && postId > 0) {
      filters.add({
        'property': postIdProperty,
        'number': {'equals': postId},
      });
    } else {
      // 整篇话题:Post ID 字段为空,或显式为 0
      filters.add({
        'or': [
          {
            'property': postIdProperty,
            'number': {'is_empty': true},
          },
          {
            'property': postIdProperty,
            'number': {'equals': 0},
          },
        ],
      });
    }
    final body = {
      'filter': {'and': filters},
      'page_size': 1,
    };
    final res = await _post('databases/$databaseId/query', body);
    final results = res['results'] as List?;
    if (results == null || results.isEmpty) return null;
    return (results.first as Map<String, dynamic>)['id'] as String?;
  }

  /// 已废弃的旧接口,保留过渡。请改用 [queryPage]。
  @Deprecated('Use queryPage instead')
  Future<String?> queryPageByTopicId(
    String databaseId,
    int topicId, {
    String topicIdProperty = 'Topic ID',
  }) {
    return queryPage(
      databaseId,
      topicId: topicId,
      postId: null,
      topicIdProperty: topicIdProperty,
    );
  }

  /// 创建 page。[children] 最多 100 个 block。
  Future<Map<String, dynamic>> createPage({
    required String databaseId,
    required Map<String, dynamic> properties,
    List<Map<String, dynamic>>? children,
  }) {
    return _post('pages', {
      'parent': {'database_id': databaseId},
      'properties': properties,
      if (children != null && children.isNotEmpty) 'children': children,
    });
  }

  /// 向已有 block / page 追加 children，最多 100 个 / 次。
  Future<Map<String, dynamic>> appendBlockChildren(
    String blockId,
    List<Map<String, dynamic>> children,
  ) {
    return _patch('blocks/$blockId/children', {'children': children});
  }

  /// archive 一个 page（Notion 的「软删」）。
  Future<Map<String, dynamic>> archivePage(String pageId) {
    return _patch('pages/$pageId', {'archived': true});
  }

  /// 书签库完整 schema 定义（兼容既有导出列 + 新增分类/多标签/备注/正文状态列）。
  static const Map<String, Map<String, dynamic>> bookmarkDatabaseProperties = {
    'Name': {'title': {}},
    'URL': {'url': {}},
    'Topic ID': {'number': {}},
    'Post ID': {'number': {}},
    'Post Number': {'number': {}},
    'Author': {'rich_text': {}},
    'Site Category': {'select': {}},
    'Site Tags': {'multi_select': {}},
    'Category': {'select': {}},
    'Tags': {'multi_select': {}},
    'Note': {'rich_text': {}},
    'Bookmarked At': {'date': {}},
    'Content Synced At': {'date': {}},
    'Created': {'date': {}},
    'Synced': {'date': {}},
  };

  /// 原地更新 page 的 properties（绝不触碰正文 blocks）。
  Future<Map<String, dynamic>> updatePageProperties(
    String pageId,
    Map<String, dynamic> properties,
  ) {
    return _patch('pages/$pageId', {'properties': properties});
  }

  /// 拉取某个 block / page 下的直接子 block ID 列表（用于覆盖正文前清理旧内容）。
  Future<List<String>> listBlockChildIds(String blockId) async {
    final ids = <String>[];
    String? cursor;
    while (true) {
      final query = cursor == null
          ? 'blocks/$blockId/children?page_size=100'
          : 'blocks/$blockId/children?page_size=100&start_cursor=${Uri.encodeQueryComponent(cursor)}';
      final res = await _get(query);
      final results = res['results'] as List? ?? const [];
      for (final item in results) {
        if (item is Map<String, dynamic>) {
          final id = item['id'] as String?;
          if (id != null && id.isNotEmpty) ids.add(id);
        }
      }
      final hasMore = res['has_more'] == true;
      cursor = res['next_cursor'] as String?;
      if (!hasMore || cursor == null || cursor.isEmpty) break;
    }
    return ids;
  }

  /// 删除（归档）单个 block。
  Future<Map<String, dynamic>> deleteBlock(String blockId) {
    return _delete('blocks/$blockId');
  }

  /// 分页查询 database 里的 pages；传入 [editedAfterUtc] 时走增量过滤。
  Future<List<Map<String, dynamic>>> queryDatabasePages(
    String databaseId, {
    DateTime? editedAfterUtc,
  }) async {
    final pages = <Map<String, dynamic>>[];
    String? cursor;
    while (true) {
      final body = <String, dynamic>{
        'page_size': 100,
        if (cursor != null && cursor.isNotEmpty) 'start_cursor': cursor,
        if (editedAfterUtc != null)
          'filter': {
            'timestamp': 'last_edited_time',
            'last_edited_time': {
              'on_or_after': editedAfterUtc.toUtc().toIso8601String(),
            },
          },
      };
      final res = await _post('databases/$databaseId/query', body);
      final results = res['results'] as List? ?? const [];
      for (final raw in results) {
        if (raw is Map<String, dynamic>) {
          pages.add(raw);
        }
      }
      final hasMore = res['has_more'] == true;
      cursor = res['next_cursor'] as String?;
      if (!hasMore || cursor == null || cursor.isEmpty) break;
    }
    return pages;
  }

  /// 调用 `POST /v1/search` 自动发现当前 Integration 已获授权的 Database 与 Page。
  Future<List<NotionAccessibleObject>> searchAccessibleObjects({
    int pageSize = 50,
  }) async {
    final res = await _post('search', {
      'page_size': pageSize,
      'sort': {'direction': 'descending', 'timestamp': 'last_edited_time'},
    });
    final results = res['results'] as List? ?? const [];
    final items = <NotionAccessibleObject>[];
    for (final raw in results) {
      if (raw is! Map<String, dynamic>) continue;
      final objectType = raw['object'] as String?;
      final id = raw['id'] as String?;
      if (id == null || id.isEmpty) continue;
      if (objectType == 'database') {
        final title = _extractPlainTextArray(raw['title']) ?? '(untitled)';
        final props = raw['properties'] as Map<String, dynamic>? ?? const {};
        final hasSchema =
            props.containsKey('Topic ID') && props.containsKey('URL');
        items.add(
          NotionAccessibleObject(
            id: id,
            objectType: 'database',
            title: title,
            url: raw['url'] as String?,
            hasBookmarkSchema: hasSchema,
          ),
        );
      } else if (objectType == 'page') {
        // 跳过属于某个 database 行的子 page，只展示可作为建库父容器的普通页面
        final parent = raw['parent'] as Map<String, dynamic>?;
        if (parent != null && parent['type'] == 'database_id') continue;
        final title = _extractPageTitle(raw) ?? '(untitled)';
        items.add(
          NotionAccessibleObject(
            id: id,
            objectType: 'page',
            title: title,
            url: raw['url'] as String?,
          ),
        );
      }
    }
    return items;
  }

  /// 在某 parent page 下创建一个新的 database，properties 按完整书签库 schema。
  /// 返回创建后的 database JSON（含 id）。
  Future<Map<String, dynamic>> createDatabaseForExport({
    required String parentPageId,
    required String title,
  }) {
    return _post('databases', {
      'parent': {'type': 'page_id', 'page_id': parentPageId},
      'title': [
        {
          'type': 'text',
          'text': {'content': title},
        },
      ],
      'properties': bookmarkDatabaseProperties,
    });
  }

  /// 仅用于「测试连接」：拉一下 database meta，能拿到说明 token + db id 都对。
  Future<Map<String, dynamic>> retrieveDatabase(String databaseId) {
    return _get('databases/$databaseId');
  }

  /// 在已有 database 上补一个 Number 类型的 property(没有则新增,已有则无操作)。
  /// 用于把"老版本一键创建"的 database 升级到新 schema(加 Post ID)。
  Future<void> ensureNumberProperty(
    String databaseId,
    String propertyName,
  ) async {
    final db = await retrieveDatabase(databaseId);
    final props = db['properties'] as Map<String, dynamic>?;
    if (props != null && props.containsKey(propertyName)) return;
    await _patch('databases/$databaseId', {
      'properties': {
        propertyName: {'number': {}},
      },
    });
  }

  /// 检查 database 是否已包含书签库所需的全部字段。
  Future<bool> hasBookmarkDatabaseSchema(String databaseId) async {
    final db = await retrieveDatabase(databaseId);
    final props = db['properties'] as Map<String, dynamic>? ?? const {};
    for (final key in bookmarkDatabaseProperties.keys) {
      if (key == 'Name') continue; // title 列用户可能自定义名称
      if (!props.containsKey(key)) return false;
    }
    return true;
  }

  /// 为老 database 增量补齐缺失的书签库字段（已有列不动，绝不覆盖用户数据）。
  Future<void> ensureBookmarkDatabaseSchema(String databaseId) async {
    final db = await retrieveDatabase(databaseId);
    final existing = db['properties'] as Map<String, dynamic>? ?? const {};
    final toAdd = <String, dynamic>{};
    for (final entry in bookmarkDatabaseProperties.entries) {
      if (entry.key == 'Name') continue;
      if (!existing.containsKey(entry.key)) {
        toAdd[entry.key] = entry.value;
      }
    }
    if (toAdd.isEmpty) return;
    await _patch('databases/$databaseId', {'properties': toAdd});
  }

  /// 检查 database 是否含某个 property。
  Future<bool> hasProperty(String databaseId, String propertyName) async {
    final db = await retrieveDatabase(databaseId);
    final props = db['properties'] as Map<String, dynamic>?;
    return props != null && props.containsKey(propertyName);
  }

  static String? _extractPlainTextArray(Object? arr) {
    if (arr is! List || arr.isEmpty) return null;
    final buf = StringBuffer();
    for (final item in arr) {
      if (item is Map<String, dynamic>) {
        final plain = item['plain_text'] as String?;
        if (plain != null) buf.write(plain);
      }
    }
    final text = buf.toString().trim();
    return text.isEmpty ? null : text;
  }

  static String? _extractPageTitle(Map<String, dynamic> page) {
    final props = page['properties'] as Map<String, dynamic>?;
    if (props == null) return null;
    for (final entry in props.values) {
      if (entry is Map<String, dynamic> && entry['type'] == 'title') {
        return _extractPlainTextArray(entry['title']);
      }
    }
    return null;
  }

  // -- internal --

  Future<Map<String, dynamic>> _get(String path) async {
    final res = await _request(() => _dio.get<dynamic>(path));
    return res;
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) {
    return _request(() => _dio.post<dynamic>(path, data: body));
  }

  Future<Map<String, dynamic>> _patch(String path, Map<String, dynamic> body) {
    return _request(() => _dio.patch<dynamic>(path, data: body));
  }

  Future<Map<String, dynamic>> _delete(String path) {
    return _request(() => _dio.delete<dynamic>(path));
  }

  /// 包装一次请求 —— 处理 429 / 5xx / 瞬态网络抖动重试 + 非 2xx 转 NotionApiException。
  /// 最多尝试 4 次（含 3 次退避重试），避免批量同步期间单次 DNS / 连接抖动导致整体中断。
  Future<Map<String, dynamic>> _request(
    Future<Response<dynamic>> Function() send,
  ) async {
    const maxAttempts = 4;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final Response<dynamic> resp;
      try {
        resp = await send();
      } on DioException catch (e) {
        final isTransient =
            e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.unknown;
        if (isTransient && attempt < maxAttempts - 1) {
          final waitMs = 1000 * (1 << attempt); // 1s, 2s, 4s
          debugPrint(
            '[Notion] transient network error (${e.type}), retry #${attempt + 1} after ${waitMs}ms',
          );
          await Future<void>.delayed(Duration(milliseconds: waitMs));
          continue;
        }
        throw NotionApiException(
          e.message ?? 'network error',
          statusCode: e.response?.statusCode,
        );
      }
      final code = resp.statusCode ?? 0;
      if (code == 429 || (code >= 500 && code <= 504)) {
        if (attempt < maxAttempts - 1) {
          final retryAfter = double.tryParse(
            resp.headers.value('Retry-After') ?? '',
          );
          final wait = Duration(
            milliseconds: retryAfter != null
                ? (retryAfter * 1000).toInt().clamp(500, 15000)
                : 1000 * (1 << attempt),
          );
          debugPrint(
            '[Notion] HTTP $code, retry #${attempt + 1} after ${wait.inMilliseconds}ms',
          );
          await Future<void>.delayed(wait);
          continue;
        }
      }
      if (code < 200 || code >= 300) {
        final data = resp.data;
        String message = 'HTTP $code';
        String? errCode;
        if (data is Map) {
          message = (data['message'] as String?) ?? message;
          errCode = data['code'] as String?;
        }
        throw NotionApiException(message, statusCode: code, code: errCode);
      }
      final data = resp.data;
      if (data is Map<String, dynamic>) return data;
      return <String, dynamic>{};
    }
    throw NotionApiException('Notion API rate-limited too long');
  }
}
