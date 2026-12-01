import '../models/user_group.dart'
    show GroupSection, GroupActivityFilter, GroupDirectoryOrder;

/// 话题链接解析结果
class TopicLinkInfo {
  final int topicId;
  final String? slug;
  final int? postNumber;

  const TopicLinkInfo({required this.topicId, this.slug, this.postNumber});
}

/// 用户链接解析结果
class UserLinkInfo {
  final String username;

  const UserLinkInfo({required this.username});
}

/// 分类链接解析结果。
class CategoryLinkInfo {
  const CategoryLinkInfo({required this.categoryId});

  final int categoryId;
}

/// 用户组目录链接及其筛选条件。
class GroupDirectoryLinkInfo {
  const GroupDirectoryLinkInfo({
    this.filter = '',
    this.type,
    this.order,
    this.ascending = true,
    this.username,
  });
  final String filter;
  final String? type;
  final GroupDirectoryOrder? order;
  final bool ascending;
  final String? username;
}

/// 用户组页面及其活动筛选链接。
class GroupLinkInfo {
  const GroupLinkInfo({
    required this.name,
    this.section = GroupSection.members,
    this.activityFilter = GroupActivityFilter.posts,
    this.categoryId,
  });

  final String name;
  final GroupSection section;
  final GroupActivityFilter activityFilter;
  final int? categoryId;
}

/// 聊天链接解析结果(/chat/c/:slug/:channelId[/t/:threadId][/:messageId])
class ChatLinkInfo {
  final int channelId;
  final int? threadId;
  final int? messageId;

  const ChatLinkInfo({required this.channelId, this.threadId, this.messageId});
}

/// 标题中可自动解析的绝对 URL。
class TitleUrlInfo {
  /// 用户在标题里写的原文（仅 trim），用于与当前标题比对
  final String url;

  /// 规范化后的 URI（协议相对形式已补为 https）
  final Uri uri;

  /// 实际对外使用的绝对 URL（提交 featured_link / 请求 onebox 用这个）
  String get absoluteUrl => uri.toString();

  const TitleUrlInfo({required this.url, required this.uri});
}

class DiscourseUrlParser {
  DiscourseUrlParser._();

  /// 纯数字 ID 格式：/t/12345 或 /t/12345/1
  /// 必须优先匹配，否则 /t/12345/1 中的 12345 会被误当作 slug
  static final _topicIdOnlyRegex = RegExp(
    r'/t/(\d+)(?:/(\d+))?(?:[/?#]|$)',
    caseSensitive: false,
  );

  /// 带 slug 格式：/t/topic-slug/12345 或 /t/topic-slug/12345/1
  static final _topicWithSlugRegex = RegExp(
    r'/t/([^/]+)/(\d+)(?:/(\d+))?',
    caseSensitive: false,
  );

  /// 仅含 slug 格式：/t/some-slug（slug 不能以数字开头）
  static final _topicSlugOnlyRegex = RegExp(
    r'/t/([^/\d][^/?#]*)$',
    caseSensitive: false,
  );

  /// 用户链接格式：/u/username
  static final _userRegex = RegExp(r'/u/([^/?#]+)', caseSensitive: false);

  static final _categoryRegex = RegExp(
    r'^/c/(?:[^/]+/)*?(\d+)(?:/|$)',
    caseSensitive: false,
  );

  static final _tagRegex = RegExp(r'/tag/([^/?#]+)', caseSensitive: false);

  /// 聊天链接:官方 chat_message.url 口径
  /// - `/chat/c/:slug/:channelId/t/:threadId/:messageId?`(thread 内消息)
  /// - `/chat/c/:slug/:channelId/:messageId?`(频道消息;slug 常为 "-")
  static final _chatThreadRegex = RegExp(
    r'/chat/c/[^/?#]+/(\d+)/t/(\d+)(?:/(\d+))?(?:[/?#]|$)',
    caseSensitive: false,
  );
  static final _chatChannelRegex = RegExp(
    r'/chat/c/[^/?#]+/(\d+)(?:/(\d+))?(?:[/?#]|$)',
    caseSensitive: false,
  );

  /// 解析话题链接，返回 [TopicLinkInfo] 或 null
  ///
  /// 支持格式：
  /// - `/t/12345` → topicId=12345
  /// - `/t/12345/1` → topicId=12345, postNumber=1
  /// - `/t/topic-slug/12345` → topicId=12345, slug=topic-slug
  /// - `/t/topic-slug/12345/1` → topicId=12345, slug=topic-slug, postNumber=1
  static TopicLinkInfo? parseTopic(String url) {
    // 优先匹配纯数字 ID 格式
    final idOnlyMatch = _topicIdOnlyRegex.firstMatch(url);
    if (idOnlyMatch != null) {
      return TopicLinkInfo(
        topicId: int.parse(idOnlyMatch.group(1)!),
        postNumber: int.tryParse(idOnlyMatch.group(2) ?? ''),
      );
    }

    // 匹配带 slug 格式
    final withSlugMatch = _topicWithSlugRegex.firstMatch(url);
    if (withSlugMatch != null) {
      final slugStr = withSlugMatch.group(1)!;
      return TopicLinkInfo(
        topicId: int.parse(withSlugMatch.group(2)!),
        slug: slugStr != 'topic' ? slugStr : null,
        postNumber: int.tryParse(withSlugMatch.group(3) ?? ''),
      );
    }

    return null;
  }

  /// 解析仅含 slug 的话题链接（/t/some-slug），返回 slug 或 null
  ///
  /// 注意：此方法仅匹配没有数字 ID 的 slug 链接，
  /// 带 ID 的链接应使用 [parseTopic]。
  static String? parseTopicSlug(String url) {
    final match = _topicSlugOnlyRegex.firstMatch(url);
    return match?.group(1);
  }

  /// 解析用户链接，返回 [UserLinkInfo] 或 null
  static UserLinkInfo? parseUser(String url) {
    final match = _userRegex.firstMatch(url);
    if (match != null) {
      return UserLinkInfo(username: match.group(1)!);
    }
    return null;
  }

  static CategoryLinkInfo? parseCategory(String url) {
    final path = Uri.tryParse(url)?.path;
    if (path == null) return null;
    final match = _categoryRegex.firstMatch(path);
    final id = int.tryParse(match?.group(1) ?? '');
    return id == null || id <= 0 ? null : CategoryLinkInfo(categoryId: id);
  }

  static GroupDirectoryLinkInfo? parseGroupDirectory(String url) {
    try {
      final uri = Uri.tryParse(url);
      if (uri == null) return null;
      final segments = uri.pathSegments.toList();
      if (segments.isNotEmpty && segments.last.isEmpty) segments.removeLast();
      if (segments.length != 1 ||
          (segments.single != 'groups' && segments.single != 'g')) {
        return null;
      }
      final query = uri.queryParameters;
      return GroupDirectoryLinkInfo(
        filter: query['filter'] ?? '',
        type: query['type']?.isNotEmpty == true ? query['type'] : null,
        order: GroupDirectoryOrder.values
            .where((order) => order.apiValue == query['order'])
            .firstOrNull,
        ascending: query['asc'] == 'true',
        username: query['username']?.isNotEmpty == true
            ? query['username']
            : null,
      );
    } on FormatException {
      return null;
    }
  }

  static GroupLinkInfo? parseGroup(String url) {
    try {
      final uri = Uri.tryParse(url);
      final segments = uri?.pathSegments.toList();
      if (segments == null) return null;
      if (segments.isNotEmpty && segments.last.isEmpty) segments.removeLast();
      if (segments.length < 2 || segments.length > 4) return null;
      if (segments.first != 'g' && segments.first != 'groups') return null;

      final name = segments[1];
      // 这些路径由 Discourse 的集合路由处理。
      if (name.isEmpty ||
          name.contains('/') ||
          name == 'new' ||
          name == 'search' ||
          name == 'check-name' ||
          name == 'by-id') {
        return null;
      }
      final section = segments.length == 2
          ? GroupSection.members
          : GroupSection.values
                .where((item) => item.name == segments[2])
                .firstOrNull;
      if (section == null) return null;
      var activityFilter = GroupActivityFilter.posts;
      if (segments.length == 4) {
        if (section != GroupSection.activity) return null;
        final filter = GroupActivityFilter.values
            .where((item) => item.name == segments[3])
            .firstOrNull;
        if (filter == null) return null;
        activityFilter = filter;
      }
      final categoryId = int.tryParse(
        uri!.queryParameters['category_id'] ?? '',
      );
      return GroupLinkInfo(
        name: name,
        section: section,
        activityFilter: activityFilter,
        categoryId: categoryId != null && categoryId > 0 ? categoryId : null,
      );
    } on FormatException {
      return null;
    }
  }

  static String? parseTag(String url) {
    final match = _tagRegex.firstMatch(url);
    final raw = match?.group(1);
    if (raw == null) return null;
    // Dart 的 Uri.decodeComponent 遇到未百分号编码的非 ASCII 字符（如裸中文）
    // 或畸形 % 序列会抛 ArgumentError；仅在含 % 时尝试解码并安全回退。
    if (!raw.contains('%')) return raw;
    try {
      return Uri.decodeComponent(raw);
    } on ArgumentError {
      return raw;
    }
  }

  /// 解析标题中的单独 HTTP(S) URL。
  ///
  /// Discourse 只有在标题内容本身就是 URL 时才会触发行内 onebox，
  /// 因此带有空格或其它文字的标题不应被当作 URL 处理。
  ///
  /// 对齐官方 `ComposerTitle#isAbsoluteUrl` 的
  /// `/^(https?:)?\/\/[\w\.\-]+/i` + 无空白字符：协议相对 URL
  /// （`//example.com`）也算，补齐为 https 后返回。
  static TitleUrlInfo? parseTitleUrl(String value) {
    final url = value.trim();
    if (url.isEmpty || RegExp(r'\s').hasMatch(url)) return null;

    // 协议相对形式：补上 https 再解析，否则 Uri 拿不到 scheme。
    final normalized = url.startsWith('//') ? 'https:$url' : url;

    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty) return null;

    // 只放行 http/https，javascript: 等危险协议必须拦下。
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;

    // url 保留用户原文（仅 trim），uri 为规范化后的可用形式。
    return TitleUrlInfo(url: url, uri: uri);
  }

  /// 解析聊天链接,返回 [ChatLinkInfo] 或 null(thread 形态优先匹配,
  /// 否则 /t/:threadId 会被当成 messageId)
  static ChatLinkInfo? parseChat(String url) {
    final threadMatch = _chatThreadRegex.firstMatch(url);
    if (threadMatch != null) {
      return ChatLinkInfo(
        channelId: int.parse(threadMatch.group(1)!),
        threadId: int.parse(threadMatch.group(2)!),
        messageId: int.tryParse(threadMatch.group(3) ?? ''),
      );
    }
    final channelMatch = _chatChannelRegex.firstMatch(url);
    if (channelMatch != null) {
      return ChatLinkInfo(
        channelId: int.parse(channelMatch.group(1)!),
        messageId: int.tryParse(channelMatch.group(2) ?? ''),
      );
    }
    return null;
  }

  static bool isHomepage(String url) {
    final resolved = Uri.tryParse(url);
    if (resolved == null) return false;
    return (resolved.path.isEmpty || resolved.path == '/') &&
        resolved.query.isEmpty &&
        resolved.fragment.isEmpty;
  }

  /// 是否是用户链接（用于快速判断）
  static bool isUserLink(String url) {
    return _userRegex.hasMatch(url);
  }
}
