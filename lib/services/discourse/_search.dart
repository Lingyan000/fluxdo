part of 'discourse_service.dart';

/// `#` 分类 / 标签自动补全候选项（对应 Discourse `/hashtags/search.json` 返回项）。
class HashtagSearchItem {
  const HashtagSearchItem({
    required this.ref,
    required this.text,
    required this.slug,
    required this.type,
    this.id,
    this.description,
    this.secondaryText,
    this.icon,
    this.colors = const [],
    this.styleType,
    this.emoji,
    this.relativeUrl,
  });

  /// 插入正文使用的唯一引用串（如 `dev`、`linux::tag`），提交时写为 `#ref `。
  final String ref;

  /// 展示名称（分类名或标签名）。
  final String text;

  /// 规范 slug。
  final String slug;

  /// 数据源类型（常见 `category`、`tag`）。
  final String type;

  /// 资源标识（分类 ID 或标签名 / ID）。
  final Object? id;

  /// 描述信息（如分类说明）。
  final String? description;

  /// 次要补充信息（如标签计数）。
  final String? secondaryText;

  /// 图标名称（如 `folder`、`tag`、`square-full`）。
  final String? icon;

  /// 颜色十六进制列表（子分类可含父子双色 `[parentHex, childHex]`）。
  final List<String> colors;

  /// 图标展示风格（如 `square`、`icon`、`emoji`）。
  final String? styleType;

  /// 表情短名（不含冒号）。
  final String? emoji;

  /// 站内相对地址（如 `/c/dev/4`、`/tag/flutter`）。
  final String? relativeUrl;

  bool get isCategory => type == 'category';
  bool get isTag => type == 'tag';

  factory HashtagSearchItem.fromJson(Map<String, dynamic> json) {
    final rawColors = json['colors'];
    final colors = <String>[
      if (rawColors is List)
        for (final color in rawColors)
          if (color is String && color.trim().isNotEmpty) color.trim(),
    ];
    final slug = (json['slug'] as String? ?? '').trim();
    final ref = (json['ref'] as String? ?? slug).trim();
    final rawText = (json['text'] as String? ?? '').trim();
    final text = rawText.isNotEmpty ? rawText : (slug.isNotEmpty ? slug : ref);
    return HashtagSearchItem(
      id: json['id'],
      ref: ref,
      text: text,
      slug: slug.isNotEmpty ? slug : ref,
      type: (json['type'] as String? ?? '').trim(),
      description: json['description'] as String?,
      secondaryText: json['secondary_text'] as String?,
      icon: json['icon'] as String?,
      colors: List.unmodifiable(colors),
      styleType: json['style_type'] as String?,
      emoji: json['emoji'] as String?,
      relativeUrl: json['relative_url'] as String?,
    );
  }

  /// 解析 `/hashtags/search.json` 响应体中的 `results` 数组，自动过滤无效条目。
  static List<HashtagSearchItem> parseResults(dynamic data) {
    if (data is! Map<String, dynamic>) return const [];
    final rawResults = data['results'];
    if (rawResults is! List) return const [];
    final items = <HashtagSearchItem>[];
    for (final entry in rawResults) {
      if (entry is! Map<String, dynamic>) continue;
      final item = HashtagSearchItem.fromJson(entry);
      if (item.ref.isNotEmpty) items.add(item);
    }
    return items;
  }
}

class _HashtagCacheEntry {
  const _HashtagCacheEntry({required this.items, required this.cachedAtMs});

  final List<HashtagSearchItem> items;
  final int cachedAtMs;
}

/// 搜索相关
mixin _SearchMixin on _DiscourseServiceBase {
  static const int _hashtagCacheTtlMs = 30 * 1000;
  static final Stopwatch _hashtagCacheClock = Stopwatch()..start();
  final Map<String, _HashtagCacheEntry> _hashtagCache = {};

  /// 清理 `#` 自动补全内存短缓存。
  @visibleForTesting
  void clearHashtagSearchCache() => _hashtagCache.clear();

  /// 搜索 `#` 分类 / 标签候选（对应 Discourse `GET /hashtags/search.json`）。
  ///
  /// 内置 30 秒内存短缓存；请求失败或旧版站点返回 404 时优雅降级为本地已加载分类
  /// 与 `searchTags` 合并结果，不向外抛异常。
  Future<List<HashtagSearchItem>> searchHashtags({
    required String term,
    List<String> order = const ['category', 'tag'],
  }) async {
    final normalizedOrder = order.where((e) => e.isNotEmpty).toList();
    final effectiveOrder = normalizedOrder.isEmpty
        ? const ['category', 'tag']
        : normalizedOrder;
    final cacheKey = '${effectiveOrder.join(',')}\u0000$term';
    final nowMs = _hashtagCacheClock.elapsedMilliseconds;

    final cached = _hashtagCache[cacheKey];
    if (cached != null && nowMs - cached.cachedAtMs <= _hashtagCacheTtlMs) {
      return cached.items;
    }
    if (cached != null) {
      _hashtagCache.remove(cacheKey);
    }
    if (_hashtagCache.length > 64) {
      _hashtagCache.removeWhere(
        (_, entry) => nowMs - entry.cachedAtMs > _hashtagCacheTtlMs,
      );
    }

    try {
      final response = await _dio.get(
        '/hashtags/search.json',
        queryParameters: {
          'term': term,
          'order[]': effectiveOrder,
        },
        // 逐字自动补全请求静默过盾，并显式声明 normal 优先级避免排队饥饿。
        options: Options(extra: {'isSilent': true, 'priority': 'normal'}),
      );
      final items = List<HashtagSearchItem>.unmodifiable(
        HashtagSearchItem.parseResults(response.data),
      );
      _hashtagCache[cacheKey] = _HashtagCacheEntry(
        items: items,
        cachedAtMs: _hashtagCacheClock.elapsedMilliseconds,
      );
      return items;
    } catch (e) {
      debugPrint('[DiscourseService] searchHashtags failed: $e');
      final fallback = await _searchHashtagsFallback(
        term: term,
        order: effectiveOrder,
      );
      if (fallback.isNotEmpty) {
        _hashtagCache[cacheKey] = _HashtagCacheEntry(
          items: fallback,
          cachedAtMs: _hashtagCacheClock.elapsedMilliseconds,
        );
      }
      return fallback;
    }
  }

  /// 旧版站点不支持 `/hashtags/search.json` 或网络异常时的降级检索：
  /// 结合预加载分类与 `searchTags` 拼装候选，绝不向外抛异常。
  Future<List<HashtagSearchItem>> _searchHashtagsFallback({
    required String term,
    required List<String> order,
  }) async {
    final lowerTerm = term.trim().toLowerCase();
    final categoryItems = <HashtagSearchItem>[];
    final tagItems = <HashtagSearchItem>[];

    if (order.contains('category')) {
      try {
        final categories = await PreloadedDataService().getCategories();
        if (categories != null && categories.isNotEmpty) {
          final byId = {for (final c in categories) c.id: c};
          for (final c in categories) {
            if (c.slug.isEmpty) continue;
            if (lowerTerm.isNotEmpty &&
                !c.name.toLowerCase().contains(lowerTerm) &&
                !c.slug.toLowerCase().contains(lowerTerm)) {
              continue;
            }
            final parent = c.parentCategoryId == null
                ? null
                : byId[c.parentCategoryId!];
            final ref = parent != null && parent.slug.isNotEmpty
                ? '${parent.slug}:${c.slug}'
                : c.slug;
            final colors = <String>[
              if (parent != null && parent.color.isNotEmpty) parent.color,
              if (c.color.isNotEmpty) c.color,
            ];
            categoryItems.add(
              HashtagSearchItem(
                id: c.id,
                ref: ref,
                text: c.name,
                slug: c.slug,
                type: 'category',
                description: c.description,
                icon: c.icon,
                colors: List.unmodifiable(colors),
                relativeUrl: '/c/${c.slug}/${c.id}',
              ),
            );
            if (categoryItems.length >= 10) break;
          }
        }
      } catch (e) {
        debugPrint('[DiscourseService] searchHashtags category fallback failed: $e');
      }
    }

    if (order.contains('tag')) {
      try {
        final tagResult = await searchTags(query: term, limit: 10);
        for (final t in tagResult.results) {
          if (t.name.isEmpty) continue;
          tagItems.add(
            HashtagSearchItem(
              id: t.name,
              ref: t.name,
              text: t.text,
              slug: t.name,
              type: 'tag',
              secondaryText: t.count > 0 ? '${t.count}' : null,
              icon: 'tag',
              relativeUrl: '/tag/${t.name}',
            ),
          );
        }
      } catch (e) {
        debugPrint('[DiscourseService] searchHashtags tag fallback failed: $e');
      }
    }

    final merged = <HashtagSearchItem>[];
    final seenRefs = <String>{};
    for (final kind in order) {
      final bucket = switch (kind) {
        'category' => categoryItems,
        'tag' => tagItems,
        _ => const <HashtagSearchItem>[],
      };
      for (final item in bucket) {
        if (seenRefs.add(item.ref)) {
          merged.add(item);
        } else if (item.isTag && seenRefs.add('${item.ref}::tag')) {
          merged.add(
            HashtagSearchItem(
              id: item.id,
              ref: '${item.ref}::tag',
              text: item.text,
              slug: item.slug,
              type: item.type,
              description: item.description,
              secondaryText: item.secondaryText,
              icon: item.icon,
              colors: item.colors,
              styleType: item.styleType,
              emoji: item.emoji,
              relativeUrl: item.relativeUrl,
            ),
          );
        }
      }
    }
    return List<HashtagSearchItem>.unmodifiable(merged);
  }

  /// 搜索帖子/用户
  ///
  /// [typeFilter] 用于指定搜索类型，可选值：topic, post, user, category, tag
  /// 注意：分页只有在指定 typeFilter 时才会生效
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) => _searchPage(query: query, page: page, typeFilter: typeFilter);

  /// 搜索页从第一页开始按话题分页，换词时可取消在途请求。
  Future<SearchResult> searchTopics({
    required String query,
    required int page,
    required CancelToken cancelToken,
  }) => _searchPage(
    query: query,
    page: page,
    typeFilter: 'topic',
    cancelToken: cancelToken,
  );

  Future<SearchResult> _searchPage({
    required String query,
    required int page,
    required String? typeFilter,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      '/search.json',
      queryParameters: {
        'q': query,
        if (page > 1) 'page': page,
        'type_filter': ?typeFilter,
      },
      cancelToken: cancelToken,
    );
    return SearchResult.fromJson(response.data);
  }

  /// 输入阶段只查直达建议，不记录未提交的关键词。
  Future<SearchSuggestions> searchSuggestions({
    required String query,
    required CancelToken cancelToken,
  }) async {
    final response = await _dio.get(
      '/search/query.json',
      queryParameters: {
        'term': query,
        'type_filter': 'exclude_topics',
        'skip_search_log': true,
      },
      options: Options(extra: {'isSilent': true, 'priority': 'normal'}),
      cancelToken: cancelToken,
    );
    return SearchSuggestions.fromJson(response.data);
  }

  /// AI 语义搜索
  /// 返回格式与标准搜索一致（使用 GroupedSearchResultSerializer）
  Future<SearchResult> semanticSearch({required String query}) async {
    final response = await _dio.get(
      '/discourse-ai/embeddings/semantic-search',
      queryParameters: {'q': query},
    );
    return SearchResult.fromJson(response.data);
  }

  /// 获取最近搜索记录
  Future<List<String>> getRecentSearches({bool throwOnError = false}) async {
    try {
      final response = await _dio.get(
        '/u/recent-searches.json',
        // 后台拉取搜索历史不弹前台验证；显式声明 normal 避免被调度器按 isSilent 降级排队。
        options: Options(extra: {'isSilent': true, 'priority': 'normal'}),
      );
      final List<dynamic> searches = response.data['recent_searches'] ?? [];
      return searches.cast<String>();
    } catch (e) {
      if (throwOnError) rethrow;
      return [];
    }
  }

  /// 清空最近搜索记录
  Future<void> clearRecentSearches() async {
    await _dio.delete('/u/recent-searches.json');
  }

  /// 搜索标签
  ///
  /// [filterForInput] 为 true 时只返回当前分类允许的标签（创建话题用），
  /// 为 false 时返回所有标签（筛选/浏览用）。
  /// [silent] 用于键入联想，不弹验证面板，失败交给调用方区别于空结果。
  Future<TagSearchResult> searchTags({
    String query = '',
    int? categoryId,
    List<String>? selectedTags,
    int? limit,
    bool filterForInput = false,
    bool silent = false,
  }) async {
    try {
      final queryParams = <String, dynamic>{
        'q': query,
        if (filterForInput) 'filterForInput': true,
      };
      if (limit != null) {
        queryParams['limit'] = limit;
      }
      if (categoryId != null) {
        queryParams['categoryId'] = categoryId;
      }
      if (selectedTags != null && selectedTags.isNotEmpty) {
        queryParams['selected_tags'] = selectedTags;
      }

      final response = await _dio.get(
        '/tags/filter/search',
        queryParameters: queryParams,
        options: silent
            ? Options(extra: {'isSilent': true, 'priority': 'normal'})
            : null,
      );
      return TagSearchResult.fromJson(response.data as Map<String, dynamic>);
    } catch (e) {
      debugPrint('[DiscourseService] searchTags failed: $e');
      if (silent) rethrow;
      return TagSearchResult(results: []);
    }
  }

  /// 搜索用户（用于 @提及自动补全 / 私信收件人选择）
  ///
  /// [includeMessageableGroups]：只返回**当前用户能发私信**的群组
  /// （Discourse users_controller#search_users 的三个群组开关语义不同：
  /// `include_groups` = 所有可见群组、`include_mentionable_groups` = 可 @
  /// 的群组、`include_messageable_groups` = 可发私信的群组）。新建私信选
  /// 收件人时应当只开这一个，另两个关掉——否则会列出发不了私信的群组。
  Future<MentionSearchResult> searchUsers({
    required String term,
    int? topicId,
    int? categoryId,
    bool includeGroups = true,
    bool includeMessageableGroups = false,
    bool throwOnError = false,
    int limit = 6,
  }) async {
    try {
      final queryParams = <String, dynamic>{
        'term': term,
        'include_groups': includeGroups,
        'limit': limit,
      };
      if (includeMessageableGroups) {
        queryParams['include_messageable_groups'] = true;
        // 新建私信不绑定话题：不限定「话题可见用户」，否则搜不到人
        queryParams['topic_allowed_users'] = false;
      }
      if (topicId != null) {
        queryParams['topic_id'] = topicId;
      }
      // 私信没有分类,TopicDetail 会把 category_id 兜底成 0;
      // 带 category_id=0 请求会被 Discourse 以 404 拒绝(分类不存在),
      // 导致私信里 @ 搜不到人。0 及负值一律不发。
      if (categoryId != null && categoryId > 0) {
        queryParams['category_id'] = categoryId;
      }

      // 逐字触发的自动补全请求:被 CF 挑战时只做后台静默过盾,
      // 不能每敲一个字就弹前台验证页(私信 @ 疯狂过盾问题)。
      //
      // priority 必须显式给 normal:调度器对 isSilent 一律推断成 low
      // (request_scheduler_interceptor._inferPriority),而队列是按优先级
      // 排序的堆、没有 aging —— 后到的 normal 会不断反超已排队的 low。
      // 每 host 只有 3 个并发槽,边加载楼层边打字时补全会被饿死。
      final response = await _dio.get(
        '/u/search/users',
        queryParameters: queryParams,
        options: Options(extra: {'isSilent': true, 'priority': 'normal'}),
      );
      return MentionSearchResult.fromJson(response.data as Map<String, dynamic>);
    } catch (e) {
      if (throwOnError) rethrow;
      debugPrint('[DiscourseService] searchUsers failed: $e');
      return const MentionSearchResult(users: [], groups: []);
    }
  }

  /// 验证 @ 提及的用户/群组是否有效
  Future<MentionCheckResult> checkMentions(List<String> names) async {
    if (names.isEmpty) {
      return const MentionCheckResult();
    }
    try {
      final response = await _dio.get(
        '/composer/mentions',
        queryParameters: {
          'names[]': names,
        },
        // 编辑器内自动触发的校验请求,同样不应弹前台验证;
        // 同样显式声明 normal,避免被调度器按 isSilent 降级排队。
        options: Options(extra: {'isSilent': true, 'priority': 'normal'}),
      );
      return MentionCheckResult.fromJson(response.data as Map<String, dynamic>);
    } catch (e) {
      debugPrint('[DiscourseService] checkMentions failed: $e');
      return const MentionCheckResult();
    }
  }
}
