// 帖子数据模型
import 'package:fluxdo/utils/avatar_url.dart';
import 'package:flutter/foundation.dart' show listEquals;
import '../l10n/s.dart';
import '../utils/time_utils.dart';
import '../utils/url_helper.dart';
import '../utils/bookmark_name_utils.dart';
import 'pending_post.dart';
import 'post_calendar.dart';
import 'user.dart';
import 'topic_timeline_lookup.dart';

/// 标签模型
class Tag {
  final int? id;
  final String name;
  final String? slug;

  const Tag({this.id, required this.name, this.slug});

  factory Tag.fromJson(dynamic json) {
    // 兼容新旧格式
    if (json is String) {
      // 旧格式：直接是字符串
      return Tag(name: json);
    } else if (json is Map<String, dynamic>) {
      // 新格式：对象格式
      return Tag(
        id: json['id'] as int?,
        name: json['name'] as String? ?? '',
        slug: json['slug'] as String?,
      );
    } else {
      // 降级处理
      return Tag(name: json.toString());
    }
  }

  @override
  String toString() => name;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Tag && other.name == name;
  }

  @override
  int get hashCode => name.hashCode;
}

/// 话题订阅级别
enum TopicNotificationLevel {
  muted(0),
  regular(1),
  tracking(2),
  watching(3);

  const TopicNotificationLevel(this.value);
  final int value;

  String get label {
    switch (this) {
      case TopicNotificationLevel.muted:
        return S.current.topic_levelMuted;
      case TopicNotificationLevel.regular:
        return S.current.topic_levelRegular;
      case TopicNotificationLevel.tracking:
        return S.current.topic_levelTracking;
      case TopicNotificationLevel.watching:
        return S.current.topic_levelWatching;
    }
  }

  String get description {
    switch (this) {
      case TopicNotificationLevel.muted:
        return S.current.topic_levelMutedDesc;
      case TopicNotificationLevel.regular:
        return S.current.topic_levelRegularDesc;
      case TopicNotificationLevel.tracking:
        return S.current.topic_levelTrackingDesc;
      case TopicNotificationLevel.watching:
        return S.current.topic_levelWatchingDesc;
    }
  }

  static TopicNotificationLevel fromValue(int? value) {
    return TopicNotificationLevel.values.firstWhere(
      (e) => e.value == value,
      orElse: () => TopicNotificationLevel.regular,
    );
  }
}

/// 投票选项
class PollOption {
  final String id;
  final String html;
  final int votes;

  PollOption({required this.id, required this.html, required this.votes});

  factory PollOption.fromJson(Map<String, dynamic> json) {
    return PollOption(
      id: json['id'] as String? ?? '',
      html: json['html'] as String? ?? '',
      votes: json['votes'] as int? ?? 0,
    );
  }
}

/// 投票
class Poll {
  final int id;
  final String name;
  final String type;
  final String status;
  final String results;
  final List<PollOption> options;
  final int voters;
  final String? chartType; // 'bar' | 'pie'(API 直接下发,饼图判定主源)
  final String? title;

  Poll({
    required this.id,
    required this.name,
    required this.type,
    required this.status,
    required this.results,
    required this.options,
    required this.voters,
    this.chartType,
    this.title,
  });

  factory Poll.fromJson(Map<String, dynamic> json) {
    return Poll(
      id: json['id'] as int? ?? 0,
      name: json['name'] as String? ?? '',
      type: json['type'] as String? ?? 'regular',
      status: json['status'] as String? ?? 'open',
      results: json['results'] as String? ?? 'always',
      options:
          (json['options'] as List<dynamic>?)
              ?.map((e) => PollOption.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      voters: json['voters'] as int? ?? 0,
      chartType: json['chart_type'] as String?,
      title: json['title'] as String?,
    );
  }
}

/// post-voting(问答)话题里答案帖下的评论(独立模型,非 post;
/// 帖子 JSON 预载前 5 条,本期只读展示)
class PostVotingComment {
  final int id;
  final int? userId;
  final String? name;
  final String username;
  final DateTime? createdAt;
  final String raw;
  final String cooked;
  final int voteCount;
  final bool userVoted;

  PostVotingComment({
    required this.id,
    this.userId,
    this.name,
    required this.username,
    this.createdAt,
    required this.raw,
    required this.cooked,
    this.voteCount = 0,
    this.userVoted = false,
  });

  factory PostVotingComment.fromJson(Map<String, dynamic> json) {
    return PostVotingComment(
      id: json['id'] as int? ?? 0,
      userId: json['user_id'] as int?,
      name: json['name'] as String?,
      username: json['username'] as String? ?? '',
      createdAt: TimeUtils.parseUtcTime(json['created_at'] as String?),
      raw: json['raw'] as String? ?? '',
      cooked: json['cooked'] as String? ?? '',
      voteCount: (json['post_voting_vote_count'] as num?)?.toInt() ?? 0,
      userVoted: json['user_voted'] as bool? ?? false,
    );
  }

  PostVotingComment copyWith({int? voteCount, bool? userVoted}) {
    return PostVotingComment(
      id: id,
      userId: userId,
      name: name,
      username: username,
      createdAt: createdAt,
      raw: raw,
      cooked: cooked,
      voteCount: voteCount ?? this.voteCount,
      userVoted: userVoted ?? this.userVoted,
    );
  }
}

/// 话题相关的用户信息
class TopicUser {
  final int id;
  final String username;
  final String? name;
  final String avatarTemplate;
  final String? animatedAvatar;
  final int postCount;

  TopicUser({
    required this.id,
    required this.username,
    this.name,
    required this.avatarTemplate,
    this.animatedAvatar,
    this.postCount = 0,
  });

  /// 显示名:优先昵称,空则回退 username
  String get displayName {
    final n = name?.trim();
    return (n != null && n.isNotEmpty) ? n : username;
  }

  factory TopicUser.fromJson(Map<String, dynamic> json) {
    return TopicUser(
      id: json['id'] as int,
      username: json['username'] as String? ?? '',
      name: json['name'] as String?,
      avatarTemplate: json['avatar_template'] as String? ?? '',
      animatedAvatar: json['animated_avatar'] as String?,
      postCount: json['post_count'] as int? ?? 0,
    );
  }

  /// 静态模板端点 URL(恒为尺寸化静态小图);动图原件见 [animatedAvatarUrl]
  String getAvatarUrl({int size = 40}) {
    final template = AvatarUrl.resolve(avatarTemplate, size: size);
    return UrlHelper.resolveUrlWithCdn(template);
  }

  /// 动画头像原件 URL(无则 null)。注意这是**原始 gif 全文件**
  /// (几百 KB~几 MB,无尺寸化),只应喂给真正播放动画的层;
  /// 静态展示一律用 [getAvatarUrl] 的模板端点(几 KB 小图)
  String? get animatedAvatarUrl =>
      (animatedAvatar != null && animatedAvatar!.isNotEmpty)
      ? UrlHelper.resolveUrlWithCdn(animatedAvatar!)
      : null;
}

/// 私信收件人里的群组（details.allowed_groups，BasicGroupSerializer）。
///
/// `id` 允许为空：邀请群组的接口只回 success_json，本地追加时手上只有
/// 名字；而移除群组（remove-allowed-group）与展示都只用 [name]，id 仅
/// 用于跳转群组页，缺了不影响成员管理。
class TopicGroup {
  final int? id;
  final String name;
  final String? fullName;
  final int? userCount;

  const TopicGroup({
    this.id,
    required this.name,
    this.fullName,
    this.userCount,
  });

  /// 显示名:优先全名,空则回退群组名
  String get displayName {
    final n = fullName?.trim();
    return (n != null && n.isNotEmpty) ? n : name;
  }

  factory TopicGroup.fromJson(Map<String, dynamic> json) {
    return TopicGroup(
      id: (json['id'] as num?)?.toInt(),
      name: json['name'] as String? ?? '',
      fullName: json['full_name'] as String?,
      userCount: (json['user_count'] as num?)?.toInt(),
    );
  }
}

/// 话题海报（参与者）信息
class TopicPoster {
  final int userId;
  final String description;
  final String extras;
  final TopicUser? user;

  TopicPoster({
    required this.userId,
    required this.description,
    required this.extras,
    this.user,
  });

  factory TopicPoster.fromJson(
    Map<String, dynamic> json,
    Map<int, TopicUser> userMap,
  ) {
    // 推荐话题(suggested_topics/related_topics)的 poster 走
    // SuggestedPosterSerializer:has_one :user, embed: :objects —— 用户对象
    // 内嵌在 poster 里,没有 user_id,也没有顶层 users 表。列表接口则相反
    // (user_id + 顶层 users)。两种形状都要吃下。
    final embeddedUser = json['user'] as Map<String, dynamic>?;
    final userId =
        json['user_id'] as int? ?? embeddedUser?['id'] as int? ?? 0;
    return TopicPoster(
      userId: userId,
      description: json['description'] as String? ?? '',
      extras: json['extras'] as String? ?? '',
      user:
          userMap[userId] ??
          (embeddedUser != null ? TopicUser.fromJson(embeddedUser) : null) ??
          // 从本地缓存反序列化时没有 userMap；fallback 到嵌入在
          // poster entry 里的用户字段（normalizeBookmarkListEntry 写入）。
          (json['_avatar_template'] != null || json['_username'] != null
              ? TopicUser(
                  id: userId,
                  username: json['_username'] as String? ?? '',
                  name: json['_name'] as String?,
                  avatarTemplate: json['_avatar_template'] as String? ?? '',
                  animatedAvatar: json['_animated_avatar'] as String?,
                )
              : null),
    );
  }
}

class Topic {
  final int id;
  final String title;
  final String slug;
  final int postsCount;
  final int replyCount;
  final int views;
  final int likeCount;
  final String? excerpt;

  /// 列表接口自带的首图，无需额外请求首楼。
  final String? imageUrl;
  final DateTime? createdAt;
  final DateTime? lastPostedAt;
  final String? lastPosterUsername;
  final String categoryId;
  final bool pinned;
  final bool visible;
  final bool closed;
  final bool archived;
  final List<Tag> tags;
  final List<TopicPoster> posters;

  // 已读状态相关
  final bool unseen; // 新话题（从未见过）
  final int unread; // 未读帖子数
  final int newPosts; // 新帖子数
  final int? lastReadPostNumber; // 最后阅读的帖子编号
  final int highestPostNumber; // 最高帖子编号
  final int? notificationLevel; // 话题通知级别（无用户数据时为 null）

  /// 话题本身尚未读过或忽略；未读回复不影响此状态。
  /// 已有阅读位置时，服务端暂未清除的 unseen 也不能让话题重新变为未读。
  bool get isUnseenTopic => unseen && (lastReadPostNumber ?? 0) == 0;

  // 书签相关（从书签列表 API 获取）
  final int? bookmarkedPostNumber; // 帖子书签对应的帖子编号（bookmarkable_type 为 Post 时有值）
  final int? bookmarkId; // 书签 ID（用于编辑/删除）
  final String? bookmarkName; // 书签备注名称
  final DateTime? bookmarkReminderAt; // 书签提醒时间
  final String? bookmarkableType; // 书签类型（Post/Topic/ChatMessage）

  /// chat 消息书签(服务端下发 'ChatMessage';'Chat::Message' 为创建
  /// API 入参形态,双认兜底)
  bool get isChatMessageBookmark =>
      bookmarkableType == 'ChatMessage' || bookmarkableType == 'Chat::Message';
  final String? bookmarkableUrl; // 书签目标 URL（chat 书签跳转用）

  // 已解决问题相关
  final bool hasAcceptedAnswer; // 话题是否有被接受的答案
  final bool canHaveAnswer; // 话题是否可以有解决方案（用于显示未解决状态）

  // post-voting(问答)话题标记(插件字段,未装插件时不下发)
  final bool isPostVoting;

  Topic({
    required this.id,
    required this.title,
    required this.slug,
    required this.postsCount,
    required this.replyCount,
    required this.views,
    required this.likeCount,
    this.excerpt,
    this.imageUrl,
    this.createdAt,
    this.lastPostedAt,
    this.lastPosterUsername,
    required this.categoryId,
    this.pinned = false,
    this.visible = true,
    this.closed = false,
    this.archived = false,
    this.tags = const <Tag>[],
    this.posters = const [],
    this.unseen = false,
    this.unread = 0,
    this.newPosts = 0,
    this.lastReadPostNumber,
    this.highestPostNumber = 0,
    this.notificationLevel,
    this.bookmarkedPostNumber,
    this.bookmarkId,
    this.bookmarkName,
    this.bookmarkReminderAt,
    this.bookmarkableType,
    this.bookmarkableUrl,
    this.hasAcceptedAnswer = false,
    this.canHaveAnswer = false,
    this.isPostVoting = false,
  });

  Topic copyWith({
    bool? unseen,
    int? unread,
    int? newPosts,
    int? lastReadPostNumber,
    bool clearLastRead = false,
    int? highestPostNumber,
  }) {
    return Topic(
      id: id,
      title: title,
      slug: slug,
      postsCount: postsCount,
      replyCount: replyCount,
      views: views,
      likeCount: likeCount,
      excerpt: excerpt,
      imageUrl: imageUrl,
      createdAt: createdAt,
      lastPostedAt: lastPostedAt,
      lastPosterUsername: lastPosterUsername,
      categoryId: categoryId,
      pinned: pinned,
      visible: visible,
      closed: closed,
      archived: archived,
      tags: tags,
      posters: posters,
      unseen: unseen ?? this.unseen,
      unread: unread ?? this.unread,
      newPosts: newPosts ?? this.newPosts,
      lastReadPostNumber: clearLastRead
          ? null
          : (lastReadPostNumber ?? this.lastReadPostNumber),
      highestPostNumber: highestPostNumber ?? this.highestPostNumber,
      notificationLevel: notificationLevel,
      bookmarkedPostNumber: bookmarkedPostNumber,
      bookmarkId: bookmarkId,
      bookmarkName: bookmarkName,
      bookmarkReminderAt: bookmarkReminderAt,
      bookmarkableType: bookmarkableType,
      bookmarkableUrl: bookmarkableUrl,
      hasAcceptedAnswer: hasAcceptedAnswer,
      canHaveAnswer: canHaveAnswer,
      isPostVoting: isPostVoting,
    );
  }

  factory Topic.fromJson(
    Map<String, dynamic> json, {
    Map<int, TopicUser>? userMap,
  }) {
    return Topic(
      id: json['id'] as int,
      title: json['title'] as String? ?? '',
      slug: json['slug'] as String? ?? '',
      postsCount: json['posts_count'] as int? ?? 0,
      replyCount: json['reply_count'] as int? ?? 0,
      views: json['views'] as int? ?? 0,
      likeCount: json['like_count'] as int? ?? 0,
      excerpt: json['excerpt'] as String?,
      imageUrl: json['image_url'] as String?,
      createdAt: TimeUtils.parseUtcTime(json['created_at'] as String?),
      lastPostedAt: TimeUtils.parseUtcTime(json['last_posted_at'] as String?),
      lastPosterUsername: json['last_poster_username'] as String?,
      categoryId: (json['category_id'] ?? 0).toString(),
      // unpinned 表示用户读过后取消了个人置顶，站点本身仍置顶。
      // 首页通过折叠收纳已读置顶，避免读完后掉进普通话题流。
      pinned: json['pinned'] == true || json['unpinned'] == true,
      visible: json['visible'] as bool? ?? true,
      closed: json['closed'] as bool? ?? false,
      archived: json['archived'] as bool? ?? false,
      tags:
          (json['tags'] as List<dynamic>?)
              ?.map((e) => Tag.fromJson(e))
              .toList() ??
          const <Tag>[],
      posters:
          (json['posters'] as List<dynamic>?)
              ?.map(
                (e) => TopicPoster.fromJson(
                  e as Map<String, dynamic>,
                  userMap ?? {},
                ),
              )
              .toList() ??
          const [],
      unseen: json['unseen'] as bool? ?? false,
      unread: json['unread_posts'] as int? ?? 0,
      newPosts: json['new_posts'] as int? ?? 0,
      lastReadPostNumber: json['last_read_post_number'] as int?,
      highestPostNumber: json['highest_post_number'] as int? ?? 0,
      notificationLevel: json['notification_level'] as int?,
      bookmarkedPostNumber: json['_bookmarked_post_number'] as int?,
      bookmarkId: json['_bookmark_id'] as int?,
      bookmarkName: normalizeBookmarkName(json['_bookmark_name'] as String?),
      bookmarkReminderAt: TimeUtils.parseUtcTime(
        json['_bookmark_reminder_at'] as String?,
      ),
      bookmarkableType:
          (json['_bookmarkable_type'] ?? json['bookmarkable_type']) as String?,
      bookmarkableUrl:
          (json['_bookmarkable_url'] ?? json['bookmarkable_url']) as String?,
      hasAcceptedAnswer: json['has_accepted_answer'] as bool? ?? false,
      canHaveAnswer: json['can_have_answer'] as bool? ?? false,
      isPostVoting: json['is_post_voting'] as bool? ?? false,
    );
  }
}

/// 解析详情响应里的话题或私信推荐条目。
///
/// Discourse 的 SuggestedTopicSerializer 把用户对象放在 poster 里。
/// 摘要、标签和参与者都可能缺失，单条数据解析失败时继续处理其余条目。
List<Topic> parseSuggestedTopicList(dynamic raw) {
  if (raw is! List || raw.isEmpty) return const [];
  final result = <Topic>[];
  for (final item in raw) {
    if (item is! Map<String, dynamic>) continue;
    try {
      result.add(Topic.fromJson(item));
    } catch (_) {
      // 单条字段异常不影响其余条目
    }
  }
  return result;
}

/// 未下发时保留已加载的相关私信，明确返回空数组时清空列表。
List<Topic>? parseRelatedMessages(Map<String, dynamic> json) {
  final messages = json['related_messages'];
  return messages is List ? parseSuggestedTopicList(messages) : null;
}

/// 链接点击统计
class LinkCount {
  final String url;
  final bool internal;
  final bool reflection;
  final String? title;
  final int clicks;

  const LinkCount({
    required this.url,
    required this.internal,
    required this.reflection,
    this.title,
    required this.clicks,
  });

  factory LinkCount.fromJson(Map<String, dynamic> json) {
    return LinkCount(
      url: json['url'] as String? ?? '',
      internal: json['internal'] as bool? ?? false,
      reflection: json['reflection'] as bool? ?? false,
      title: json['title'] as String?,
      clicks: json['clicks'] as int? ?? 0,
    );
  }
}

/// 回复目标用户
class ReplyToUser {
  final String username;
  final String? name;
  final String avatarTemplate;

  const ReplyToUser({
    required this.username,
    this.name,
    required this.avatarTemplate,
  });

  factory ReplyToUser.fromJson(Map<String, dynamic> json) {
    return ReplyToUser(
      username: json['username'] as String? ?? '',
      name: json['name'] as String?,
      avatarTemplate: json['avatar_template'] as String? ?? '',
    );
  }
}

/// 被提及用户（含状态信息）
class MentionedUser {
  final int id;
  final String username;
  final String? name;
  final String? avatarTemplate;
  final String? statusEmoji;
  final String? statusDescription;

  const MentionedUser({
    required this.id,
    required this.username,
    this.name,
    this.avatarTemplate,
    this.statusEmoji,
    this.statusDescription,
  });

  factory MentionedUser.fromJson(Map<String, dynamic> json) {
    final status = json['status'] as Map<String, dynamic>?;
    return MentionedUser(
      id: json['id'] as int? ?? 0,
      username: json['username'] as String? ?? '',
      name: json['name'] as String?,
      avatarTemplate: json['avatar_template'] as String?,
      statusEmoji: status?['emoji'] as String?,
      statusDescription: status?['description'] as String?,
    );
  }
}

/// 帖子头部显示的徽章
class GrantedBadge {
  final int id;
  final String name; // 徽章内部名(英文,如 "Devotee")
  final String? description; // 徽章说明(真实站点 title 提示用的是这个,不是 name)
  final String? icon; // FontAwesome 图标名，如 "seedling"
  final String? imageUrl; // 图片 URL（与 icon 二选一）
  final String slug;
  final int badgeTypeId; // 1=Gold, 2=Silver, 3=Bronze

  const GrantedBadge({
    required this.id,
    required this.name,
    this.description,
    this.icon,
    this.imageUrl,
    required this.slug,
    this.badgeTypeId = 0,
  });

  factory GrantedBadge.fromJson(Map<String, dynamic> json) {
    final badge = json['badge'] as Map<String, dynamic>? ?? json;
    return GrantedBadge(
      id: badge['id'] as int? ?? 0,
      name: badge['name'] as String? ?? '',
      description: badge['description'] as String?,
      icon: badge['icon'] as String?,
      imageUrl: badge['image_url'] as String?,
      slug: badge['slug'] as String? ?? '',
      badgeTypeId: badge['badge_type_id'] as int? ?? 0,
    );
  }
}

/// 帖子回应（Reaction）
class PostReaction {
  final String id; // emoji 名称，如 "heart", "distorted_face"
  final String type;
  final int count;

  const PostReaction({
    required this.id,
    required this.type,
    required this.count,
  });

  factory PostReaction.fromJson(Map<String, dynamic> json) {
    return PostReaction(
      id: json['id'] as String? ?? '',
      type: json['type'] as String? ?? 'emoji',
      count: json['count'] as int? ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PostReaction &&
          id == other.id &&
          type == other.type &&
          count == other.count;

  @override
  int get hashCode => Object.hash(id, type, count);
}

/// 回应人信息
class ReactionUser {
  final String username;
  final String? name;
  final String avatarTemplate;

  const ReactionUser({
    required this.username,
    this.name,
    required this.avatarTemplate,
  });

  factory ReactionUser.fromJson(Map<String, dynamic> json) {
    return ReactionUser(
      username: json['username'] as String? ?? '',
      name: json['name'] as String?,
      avatarTemplate: json['avatar_template'] as String? ?? '',
    );
  }

  String getAvatarUrl({int size = 96}) {
    final template = AvatarUrl.resolve(avatarTemplate, size: size);
    return UrlHelper.resolveUrlWithCdn(template);
  }
}

/// 按回应类型分组的用户列表
class ReactionUsersGroup {
  final String id; // emoji 名称
  final int count;
  final List<ReactionUser> users;

  const ReactionUsersGroup({
    required this.id,
    required this.count,
    required this.users,
  });

  factory ReactionUsersGroup.fromJson(Map<String, dynamic> json) {
    return ReactionUsersGroup(
      id: json['id'] as String? ?? '',
      count: json['count'] as int? ?? 0,
      users:
          (json['users'] as List<dynamic>?)
              ?.map((e) => ReactionUser.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

/// 帖子（回复）数据模型
/// 帖子提示信息（新用户首发帖、回归用户、自定义通知）
class PostNotice {
  final String type; // "new_user" | "returning_user" | "custom"
  final String? lastPostedAt; // returning_user 类型的上次发帖时间
  final String? cooked; // custom 类型的 HTML 内容

  const PostNotice({required this.type, this.lastPostedAt, this.cooked});

  factory PostNotice.fromJson(Map<String, dynamic> json) {
    return PostNotice(
      type: json['type'] as String,
      lastPostedAt: json['last_posted_at'] as String?,
      cooked: json['cooked'] as String?,
    );
  }
}

class Post {
  final int id;
  final String? name;
  final String username;
  final String avatarTemplate;
  final String? animatedAvatar;
  final String cooked; // HTML 内容
  final int postNumber;
  final int postType;
  final DateTime updatedAt;
  final DateTime createdAt;
  final int likeCount;
  final int replyCount;
  final int replyToPostNumber;
  final ReplyToUser? replyToUser;
  final bool scoreHidden;
  final bool canEdit;
  final bool canDelete;
  final bool canRecover;
  final bool canWiki;
  final bool bookmarked;
  final int? bookmarkId; // 书签 ID（用于删除书签）
  final String? bookmarkName; // 书签名称
  final DateTime? bookmarkReminderAt; // 书签提醒时间
  final bool read; // 是否已读
  final List<dynamic>? actionsSummary;
  final List<LinkCount>? linkCounts; // 链接点击统计
  final List<PostReaction>? reactions; // 回应/表情
  final PostReaction? currentUserReaction; // 当前用户的回应
  final List<Poll>? polls; // 投票列表
  // 用户投票记录 {pollName: [optionId]}。非 final:投票落地(applyPollUpdate)
  // 需要原地写 —— 服务端只在用户已有投票记录时才下发 polls_votes,首次投票
  // 时该字段为 null,若不可写,投票结果无处落地,widget 重建后即丢投票状态。
  Map<String, List<String>>? pollsVotes;

  // post-voting(问答)话题字段(仅问答话题下发)
  final int postVotingVoteCount; // 帖子总票数(up-down,可为负)
  final String? postVotingUserVotedDirection; // 当前用户投票方向 'up'/'down'/null
  final bool postVotingHasVotes; // 是否有任何投票(投票人入口显隐)
  final List<PostVotingComment>? postVotingComments; // 预载评论(前5条)
  final int postVotingCommentsCount; // 评论总数

  // small_action 相关字段
  final String? actionCode; // 操作代码，如 "pinned.enabled", "closed.enabled"
  final String? actionCodeWho; // 操作执行者用户名
  final String? actionCodePath; // 操作关联的路径

  // Flair 徽章
  final String? flairUrl;
  final String? flairName;
  final String? flairBgColor;
  final String? flairColor;
  final int? flairGroupId;

  // 用户主要群组
  final String? primaryGroupName;

  // 被提及用户（含状态信息）
  final List<MentionedUser>? mentionedUsers;

  // 已解决问题相关
  final bool acceptedAnswer; // 此帖子是否是被接受的答案
  final bool canAcceptAnswer; // 当前用户是否可以接受此帖子为答案
  final bool canUnacceptAnswer; // 当前用户是否可以取消接受

  // 删除状态
  final DateTime? deletedAt; // 删除时间（不为空表示已删除）
  final bool userDeleted; // 是否是用户自己删除的

  // 用户头衔和状态
  final String? userTitle; // 用户头衔
  final UserStatus? userStatus; // 用户状态（emoji + 描述）

  // 帖子头部徽章
  final List<GrantedBadge>? badgesGranted; // 帖子头部显示的徽章

  // 纪念日 / 生日(纯日期,格式 "YYYY-MM-DD";birthdate 的年份可能是
  // 站点为保护隐私塞的假值——月/日判断不依赖年份,不当成真实 DateTime
  // 用,故不经 TimeUtils)
  final String? userCakedate; // 加入社区的纪念日(年份为真实注册年份)
  final String? userBirthdate; // 生日(年份可能是隐私假值)

  // Linux.do iOS App 帖子来源设备型号（服务端字段 ios_device_name）
  final String? iosDeviceName;

  // 用户 ID（用于打赏等功能）
  final int? userId;

  // 用户身份标识
  final bool moderator; // 用户是否为版主
  final bool admin; // 用户是否为管理员
  final bool groupModerator; // 用户是否为分类群组版主

  // 隐藏状态（举报隐藏）
  final bool hidden; // 帖子是否被隐藏
  final bool cookedHidden; // cooked 内容是否被替换为隐藏提示
  final bool canSeeHiddenPost; // 当前用户是否可以查看隐藏内容

  // 帖子提示信息
  final PostNotice? notice;

  // Boost（微反应气泡）
  final List<Boost>? boosts;
  final bool canBoost;

  // 用户签名（来自 user_custom_fields.signature_cooked）
  final String? signatureCooked;

  // 用户签名（discourse-signatures 插件的 post 顶层 user_signature 字段）：
  // advanced 模式下是 cooked HTML，普通模式下是图片 URL。
  final String? userSignature;

  /// 生效的签名内容:与网页端 PostSignature.shouldRender 同语义,
  /// **只认 post 顶层 user_signature**。
  ///
  /// 不回退 user_custom_fields.signature_cooked:用户被移出
  /// signatures_allowed_groups / 删除签名后,user_signature 立即变 null
  /// (网页立即隐藏),但 signature_cooked 要等该用户下次 user_updated
  /// 才被插件清理——期间是陈旧残留,回退会把网页上已隐藏的签名
  /// (常含已失效图片)复活出来。
  String? get effectiveSignature {
    final sig = userSignature;
    return (sig == null || sig.isEmpty) ? null : sig;
  }

  final PostCalendar? calendar;

  // Policy 插件（discourse-policy）：
  // 当前用户能否接受/撤销；接受/撤销状态；已/未接受用户摘要列表与计数。
  final bool policyAccepted;
  final bool policyRevoked;
  final bool policyCanAccept;
  final bool policyCanRevoke;
  final List<PolicyUser>? policyAcceptedBy;
  final List<PolicyUser>? policyNotAcceptedBy;
  final int? policyAcceptedByCount;
  final int? policyNotAcceptedByCount;

  // 编辑历史（post revisions）相关字段
  /// 帖子原始版本号（staff 可见），每次编辑递增；首次发布为 1。
  final int version;

  /// 对非 staff 暴露的版本号；当 staff 隐藏 revision 时会小于 [version]。
  /// 缺省回退到 [version]。
  final int? publicVersion;

  /// 当前用户能否查看编辑历史（含权限计算）。
  final bool canViewEditHistory;

  /// 是否为 wiki 帖（任何人可编辑）。
  final bool wiki;

  /// wiki 帖首楼最后编辑时间（仅 wiki && first post && 有 revisions 时返回）。
  final DateTime? lastWikiEdit;

  /// 最近一次编辑原因。
  final String? editReason;

  Post({
    required this.id,
    this.name,
    required this.username,
    required this.avatarTemplate,
    this.animatedAvatar,
    required this.cooked,
    required this.postNumber,
    required this.postType,
    required this.updatedAt,
    required this.createdAt,
    required this.likeCount,
    required this.replyCount,
    this.replyToPostNumber = 0,
    this.replyToUser,
    this.scoreHidden = false,
    this.canEdit = false,
    this.canDelete = false,
    this.canRecover = false,
    this.canWiki = false,
    this.bookmarked = false,
    this.bookmarkId,
    this.bookmarkName,
    this.bookmarkReminderAt,
    this.read = false,
    this.actionsSummary,
    this.linkCounts,
    this.reactions,
    this.currentUserReaction,
    this.polls,
    this.pollsVotes,
    this.postVotingVoteCount = 0,
    this.postVotingUserVotedDirection,
    this.postVotingHasVotes = false,
    this.postVotingComments,
    this.postVotingCommentsCount = 0,
    this.actionCode,
    this.actionCodeWho,
    this.actionCodePath,
    this.flairUrl,
    this.flairName,
    this.flairBgColor,
    this.flairColor,
    this.flairGroupId,
    this.primaryGroupName,
    this.mentionedUsers,
    this.acceptedAnswer = false,
    this.canAcceptAnswer = false,
    this.canUnacceptAnswer = false,
    this.deletedAt,
    this.userDeleted = false,
    this.userTitle,
    this.userStatus,
    this.badgesGranted,
    this.userCakedate,
    this.userBirthdate,
    this.iosDeviceName,
    this.userId,
    this.moderator = false,
    this.admin = false,
    this.groupModerator = false,
    this.hidden = false,
    this.cookedHidden = false,
    this.canSeeHiddenPost = false,
    this.notice,
    this.boosts,
    this.canBoost = false,
    this.signatureCooked,
    this.userSignature,
    this.calendar,
    this.policyAccepted = false,
    this.policyRevoked = false,
    this.policyCanAccept = false,
    this.policyCanRevoke = false,
    this.policyAcceptedBy,
    this.policyNotAcceptedBy,
    this.policyAcceptedByCount,
    this.policyNotAcceptedByCount,
    this.version = 1,
    this.publicVersion,
    this.canViewEditHistory = false,
    this.wiki = false,
    this.lastWikiEdit,
    this.editReason,
  });

  factory Post.fromJson(Map<String, dynamic> json) {
    final iosDeviceName = json['ios_device_name']?.toString().trim();

    return Post(
      id: json['id'] as int,
      name: json['name'] as String?,
      username: json['username'] as String? ?? 'Unknown',
      avatarTemplate: json['avatar_template'] as String? ?? '',
      animatedAvatar: json['animated_avatar'] as String?,
      cooked: json['cooked'] as String? ?? '',
      postNumber: json['post_number'] as int? ?? 0,
      postType: json['post_type'] as int? ?? 1,
      updatedAt:
          TimeUtils.parseUtcTime(json['updated_at'] as String?) ??
          DateTime.now(),
      createdAt:
          TimeUtils.parseUtcTime(json['created_at'] as String?) ??
          DateTime.now(),
      likeCount: json['like_count'] as int? ?? 0,
      replyCount: json['reply_count'] as int? ?? 0,
      replyToPostNumber: json['reply_to_post_number'] as int? ?? 0,
      replyToUser: json['reply_to_user'] != null
          ? ReplyToUser.fromJson(json['reply_to_user'] as Map<String, dynamic>)
          : null,
      scoreHidden: json['score_hidden'] as bool? ?? false,
      canEdit: json['can_edit'] as bool? ?? false,
      canDelete: json['can_delete'] as bool? ?? false,
      canRecover: json['can_recover'] as bool? ?? false,
      canWiki: json['can_wiki'] as bool? ?? false,
      bookmarked: json['bookmarked'] as bool? ?? false,
      bookmarkId: json['bookmark_id'] as int?,
      bookmarkName: normalizeBookmarkName(json['_bookmark_name'] as String?),
      bookmarkReminderAt: json['_bookmark_reminder_at'] != null
          ? TimeUtils.parseUtcTime(json['_bookmark_reminder_at'] as String?)
          : null,
      read: json['read'] as bool? ?? false,
      actionsSummary: json['actions_summary'] as List<dynamic>?,
      linkCounts: (json['link_counts'] as List<dynamic>?)
          ?.map((e) => LinkCount.fromJson(e as Map<String, dynamic>))
          .toList(),
      reactions: (json['reactions'] as List<dynamic>?)
          ?.map((e) => PostReaction.fromJson(e as Map<String, dynamic>))
          .toList(),
      currentUserReaction: json['current_user_reaction'] != null
          ? PostReaction.fromJson(
              json['current_user_reaction'] as Map<String, dynamic>,
            )
          : null,
      polls: (json['polls'] as List<dynamic>?)
          ?.map((e) => Poll.fromJson(e as Map<String, dynamic>))
          .toList(),
      pollsVotes: (json['polls_votes'] as Map<String, dynamic>?)?.map(
        (key, value) => MapEntry(
          key,
          (value as List<dynamic>).map((e) => e.toString()).toList(),
        ),
      ),
      postVotingVoteCount:
          (json['post_voting_vote_count'] as num?)?.toInt() ?? 0,
      postVotingUserVotedDirection:
          json['post_voting_user_voted_direction'] as String?,
      postVotingHasVotes: json['post_voting_has_votes'] as bool? ?? false,
      postVotingComments: (json['comments'] as List<dynamic>?)
          ?.whereType<Map<String, dynamic>>()
          .map(PostVotingComment.fromJson)
          .toList(),
      postVotingCommentsCount: (json['comments_count'] as num?)?.toInt() ?? 0,
      actionCode: json['action_code'] as String?,
      actionCodeWho: json['action_code_who'] as String?,
      actionCodePath: json['action_code_path'] as String?,
      flairUrl: json['flair_url'] as String?,
      flairName: json['flair_name'] as String?,
      flairBgColor: json['flair_bg_color'] as String?,
      flairColor: json['flair_color'] as String?,
      flairGroupId: json['flair_group_id'] as int?,
      primaryGroupName: json['primary_group_name'] as String?,
      mentionedUsers: (json['mentioned_users'] as List<dynamic>?)
          ?.map((e) => MentionedUser.fromJson(e as Map<String, dynamic>))
          .toList(),
      acceptedAnswer: json['accepted_answer'] as bool? ?? false,
      canAcceptAnswer: json['can_accept_answer'] as bool? ?? false,
      canUnacceptAnswer: json['can_unaccept_answer'] as bool? ?? false,
      deletedAt: json['deleted_at'] != null
          ? TimeUtils.parseUtcTime(json['deleted_at'] as String)
          : null,
      userDeleted: json['user_deleted'] as bool? ?? false,
      userTitle: (json['user_title'] as String?)?.isNotEmpty == true
          ? json['user_title'] as String
          : null,
      userStatus: json['user_status'] != null
          ? UserStatus.fromJson(json['user_status'] as Map<String, dynamic>)
          : null,
      badgesGranted: (json['badges_granted'] as List<dynamic>?)
          ?.map((e) => GrantedBadge.fromJson(e as Map<String, dynamic>))
          .toList(),
      userCakedate: json['user_cakedate'] as String?,
      userBirthdate: json['user_birthdate'] as String?,
      iosDeviceName: iosDeviceName?.isNotEmpty == true ? iosDeviceName : null,
      userId: json['user_id'] as int?,
      moderator: json['moderator'] as bool? ?? false,
      admin: json['admin'] as bool? ?? false,
      groupModerator: json['group_moderator'] as bool? ?? false,
      hidden: json['hidden'] as bool? ?? false,
      cookedHidden: json['cooked_hidden'] as bool? ?? false,
      canSeeHiddenPost: json['can_see_hidden_post'] as bool? ?? false,
      notice: json['notice'] != null
          ? PostNotice.fromJson(json['notice'] as Map<String, dynamic>)
          : null,
      boosts: (json['boosts'] as List<dynamic>?)
          ?.whereType<Map<String, dynamic>>()
          .map((e) => Boost.fromJson(e))
          .toList(),
      canBoost: json['can_boost'] as bool? ?? false,
      signatureCooked:
          (json['user_custom_fields']
                  as Map<String, dynamic>?)?['signature_cooked']
              as String?,
      userSignature: json['user_signature'] as String?,
      calendar: PostCalendar.fromPost(json),
      policyAccepted: json['policy_accepted'] as bool? ?? false,
      policyRevoked: json['policy_revoked'] as bool? ?? false,
      policyCanAccept: json['policy_can_accept'] as bool? ?? false,
      policyCanRevoke: json['policy_can_revoke'] as bool? ?? false,
      policyAcceptedBy: (json['policy_accepted_by'] as List<dynamic>?)
          ?.whereType<Map<String, dynamic>>()
          .map((e) => PolicyUser.fromJson(e))
          .toList(),
      policyNotAcceptedBy: (json['policy_not_accepted_by'] as List<dynamic>?)
          ?.whereType<Map<String, dynamic>>()
          .map((e) => PolicyUser.fromJson(e))
          .toList(),
      policyAcceptedByCount: json['policy_accepted_by_count'] as int?,
      policyNotAcceptedByCount: json['policy_not_accepted_by_count'] as int?,
      version: json['version'] as int? ?? 1,
      publicVersion: json['public_version'] as int?,
      canViewEditHistory: json['can_view_edit_history'] as bool? ?? false,
      wiki: json['wiki'] as bool? ?? false,
      lastWikiEdit: TimeUtils.parseUtcTime(json['last_wiki_edit'] as String?),
      editReason: (json['edit_reason'] as String?)?.isNotEmpty == true
          ? json['edit_reason'] as String
          : null,
    );
  }

  /// 获取头像 URL，优先使用动画头像（GIF）
  String getAvatarUrl({int size = 120}) {
    if (animatedAvatar != null && animatedAvatar!.isNotEmpty) {
      return UrlHelper.resolveUrlWithCdn(animatedAvatar!);
    }
    final template = AvatarUrl.resolve(avatarTemplate, size: size);
    return UrlHelper.resolveUrlWithCdn(template);
  }

  /// 帖子是否已被删除
  bool get isDeleted => deletedAt != null;

  /// 主时间字段：wiki 帖首楼有 [lastWikiEdit] 时显示最后编辑时间，
  /// 其它情况显示 [createdAt]。对齐 discourse 网页版 `displayDate` getter。
  DateTime get displayDate =>
      (wiki && lastWikiEdit != null) ? lastWikiEdit! : createdAt;

  /// 是否应展示编辑指示器（铅笔图标 + 编辑次数）。
  /// 对齐 discourse 网页版 `edits-indicator` 显示条件：version > 1 或 wiki。
  bool get showEditsIndicator => version > 1 || wiki;

  /// 编辑次数 = version - 1（首次发布不计入编辑次数）。
  int get editsCount => version > 1 ? version - 1 : 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Post &&
          id == other.id &&
          cooked == other.cooked &&
          calendar == other.calendar &&
          likeCount == other.likeCount &&
          replyCount == other.replyCount &&
          bookmarked == other.bookmarked &&
          bookmarkId == other.bookmarkId &&
          bookmarkName == other.bookmarkName &&
          bookmarkReminderAt == other.bookmarkReminderAt &&
          acceptedAnswer == other.acceptedAnswer &&
          canAcceptAnswer == other.canAcceptAnswer &&
          canUnacceptAnswer == other.canUnacceptAnswer &&
          deletedAt == other.deletedAt &&
          canEdit == other.canEdit &&
          canDelete == other.canDelete &&
          canRecover == other.canRecover &&
          read == other.read &&
          hidden == other.hidden &&
          cookedHidden == other.cookedHidden &&
          listEquals(reactions, other.reactions) &&
          currentUserReaction == other.currentUserReaction &&
          listEquals(boosts, other.boosts) &&
          canBoost == other.canBoost &&
          postVotingVoteCount == other.postVotingVoteCount &&
          postVotingUserVotedDirection == other.postVotingUserVotedDirection &&
          version == other.version &&
          publicVersion == other.publicVersion &&
          wiki == other.wiki &&
          lastWikiEdit == other.lastWikiEdit &&
          editReason == other.editReason &&
          iosDeviceName == other.iosDeviceName;

  @override
  int get hashCode => Object.hash(
    id,
    cooked,
    likeCount,
    bookmarked,
    acceptedAnswer,
    hidden,
    canBoost,
    version,
    wiki,
    iosDeviceName,
  );

  /// 复制并修改部分字段
  Post copyWith({
    int? id,
    String? name,
    String? username,
    String? avatarTemplate,
    String? animatedAvatar,
    String? cooked,
    int? postNumber,
    int? postType,
    DateTime? updatedAt,
    DateTime? createdAt,
    int? likeCount,
    int? replyCount,
    int? replyToPostNumber,
    ReplyToUser? replyToUser,
    bool? scoreHidden,
    bool? canEdit,
    bool? canDelete,
    bool? canRecover,
    bool? canWiki,
    bool? bookmarked,
    int? bookmarkId,
    String? bookmarkName,
    DateTime? bookmarkReminderAt,
    bool clearBookmarkId = false,
    bool clearBookmarkName = false,
    bool clearBookmarkReminderAt = false,
    bool? read,
    List<dynamic>? actionsSummary,
    List<LinkCount>? linkCounts,
    List<PostReaction>? reactions,
    PostReaction? currentUserReaction,
    List<Poll>? polls,
    Map<String, List<String>>? pollsVotes,
    int? postVotingVoteCount,
    String? postVotingUserVotedDirection,
    bool clearPostVotingDirection = false,
    bool? postVotingHasVotes,
    List<PostVotingComment>? postVotingComments,
    int? postVotingCommentsCount,
    String? actionCode,
    String? actionCodeWho,
    String? actionCodePath,
    String? flairUrl,
    String? flairName,
    String? flairBgColor,
    String? flairColor,
    int? flairGroupId,
    String? primaryGroupName,
    List<MentionedUser>? mentionedUsers,
    bool? acceptedAnswer,
    bool? canAcceptAnswer,
    bool? canUnacceptAnswer,
    DateTime? deletedAt,
    bool? userDeleted,
    String? userTitle,
    UserStatus? userStatus,
    List<GrantedBadge>? badgesGranted,
    String? userCakedate,
    String? userBirthdate,
    String? iosDeviceName,
    int? userId,
    bool? moderator,
    bool? admin,
    bool? groupModerator,
    bool? hidden,
    bool? cookedHidden,
    bool? canSeeHiddenPost,
    PostNotice? notice,
    List<Boost>? boosts,
    bool? canBoost,
    String? signatureCooked,
    String? userSignature,
    bool clearCurrentUserReaction = false,
    PostCalendar? calendar,
    bool? policyAccepted,
    bool? policyRevoked,
    bool? policyCanAccept,
    bool? policyCanRevoke,
    List<PolicyUser>? policyAcceptedBy,
    List<PolicyUser>? policyNotAcceptedBy,
    int? policyAcceptedByCount,
    int? policyNotAcceptedByCount,
    int? version,
    int? publicVersion,
    bool? canViewEditHistory,
    bool? wiki,
    DateTime? lastWikiEdit,
    bool clearLastWikiEdit = false,
    String? editReason,
    bool clearEditReason = false,
  }) {
    return Post(
      id: id ?? this.id,
      name: name ?? this.name,
      username: username ?? this.username,
      avatarTemplate: avatarTemplate ?? this.avatarTemplate,
      animatedAvatar: animatedAvatar ?? this.animatedAvatar,
      cooked: cooked ?? this.cooked,
      postNumber: postNumber ?? this.postNumber,
      postType: postType ?? this.postType,
      updatedAt: updatedAt ?? this.updatedAt,
      createdAt: createdAt ?? this.createdAt,
      likeCount: likeCount ?? this.likeCount,
      replyCount: replyCount ?? this.replyCount,
      replyToPostNumber: replyToPostNumber ?? this.replyToPostNumber,
      replyToUser: replyToUser ?? this.replyToUser,
      scoreHidden: scoreHidden ?? this.scoreHidden,
      canEdit: canEdit ?? this.canEdit,
      canDelete: canDelete ?? this.canDelete,
      canRecover: canRecover ?? this.canRecover,
      canWiki: canWiki ?? this.canWiki,
      bookmarked: bookmarked ?? this.bookmarked,
      bookmarkId: clearBookmarkId ? null : (bookmarkId ?? this.bookmarkId),
      bookmarkName: clearBookmarkName
          ? null
          : (bookmarkName ?? this.bookmarkName),
      bookmarkReminderAt: clearBookmarkReminderAt
          ? null
          : (bookmarkReminderAt ?? this.bookmarkReminderAt),
      read: read ?? this.read,
      actionsSummary: actionsSummary ?? this.actionsSummary,
      linkCounts: linkCounts ?? this.linkCounts,
      reactions: reactions ?? this.reactions,
      currentUserReaction: clearCurrentUserReaction
          ? null
          : (currentUserReaction ?? this.currentUserReaction),
      polls: polls ?? this.polls,
      pollsVotes: pollsVotes ?? this.pollsVotes,
      postVotingVoteCount: postVotingVoteCount ?? this.postVotingVoteCount,
      postVotingUserVotedDirection: clearPostVotingDirection
          ? null
          : (postVotingUserVotedDirection ??
              this.postVotingUserVotedDirection),
      postVotingHasVotes: postVotingHasVotes ?? this.postVotingHasVotes,
      postVotingComments: postVotingComments ?? this.postVotingComments,
      postVotingCommentsCount:
          postVotingCommentsCount ?? this.postVotingCommentsCount,
      actionCode: actionCode ?? this.actionCode,
      actionCodeWho: actionCodeWho ?? this.actionCodeWho,
      actionCodePath: actionCodePath ?? this.actionCodePath,
      flairUrl: flairUrl ?? this.flairUrl,
      flairName: flairName ?? this.flairName,
      flairBgColor: flairBgColor ?? this.flairBgColor,
      flairColor: flairColor ?? this.flairColor,
      flairGroupId: flairGroupId ?? this.flairGroupId,
      primaryGroupName: primaryGroupName ?? this.primaryGroupName,
      mentionedUsers: mentionedUsers ?? this.mentionedUsers,
      acceptedAnswer: acceptedAnswer ?? this.acceptedAnswer,
      canAcceptAnswer: canAcceptAnswer ?? this.canAcceptAnswer,
      canUnacceptAnswer: canUnacceptAnswer ?? this.canUnacceptAnswer,
      deletedAt: deletedAt ?? this.deletedAt,
      userDeleted: userDeleted ?? this.userDeleted,
      userTitle: userTitle ?? this.userTitle,
      userStatus: userStatus ?? this.userStatus,
      badgesGranted: badgesGranted ?? this.badgesGranted,
      userCakedate: userCakedate ?? this.userCakedate,
      userBirthdate: userBirthdate ?? this.userBirthdate,
      iosDeviceName: iosDeviceName ?? this.iosDeviceName,
      userId: userId ?? this.userId,
      moderator: moderator ?? this.moderator,
      admin: admin ?? this.admin,
      groupModerator: groupModerator ?? this.groupModerator,
      hidden: hidden ?? this.hidden,
      cookedHidden: cookedHidden ?? this.cookedHidden,
      canSeeHiddenPost: canSeeHiddenPost ?? this.canSeeHiddenPost,
      notice: notice ?? this.notice,
      boosts: boosts ?? this.boosts,
      canBoost: canBoost ?? this.canBoost,
      signatureCooked: signatureCooked ?? this.signatureCooked,
      userSignature: userSignature ?? this.userSignature,
      calendar: calendar ?? this.calendar,
      policyAccepted: policyAccepted ?? this.policyAccepted,
      policyRevoked: policyRevoked ?? this.policyRevoked,
      policyCanAccept: policyCanAccept ?? this.policyCanAccept,
      policyCanRevoke: policyCanRevoke ?? this.policyCanRevoke,
      policyAcceptedBy: policyAcceptedBy ?? this.policyAcceptedBy,
      policyNotAcceptedBy: policyNotAcceptedBy ?? this.policyNotAcceptedBy,
      policyAcceptedByCount:
          policyAcceptedByCount ?? this.policyAcceptedByCount,
      policyNotAcceptedByCount:
          policyNotAcceptedByCount ?? this.policyNotAcceptedByCount,
      version: version ?? this.version,
      publicVersion: publicVersion ?? this.publicVersion,
      canViewEditHistory: canViewEditHistory ?? this.canViewEditHistory,
      wiki: wiki ?? this.wiki,
      lastWikiEdit: clearLastWikiEdit
          ? null
          : (lastWikiEdit ?? this.lastWikiEdit),
      editReason: clearEditReason ? null : (editReason ?? this.editReason),
    );
  }

  /// [dateStr]("YYYY-MM-DD",年份可能是站点塞的假值)的月/日是否等于本机
  /// 今天的月/日。纯日历比较,不构造 DateTime,避免 CLAUDE.md 禁用的
  /// DateTime.parse 路径,也不受时区影响——纪念日/生日本来就该按"今天
  /// 是几月几号"判断,不是某个精确时间点。
  static bool _isTodayMonthDay(String? dateStr) {
    if (dateStr == null || dateStr.length < 10) return false;
    final month = int.tryParse(dateStr.substring(5, 7));
    final day = int.tryParse(dateStr.substring(8, 10));
    if (month == null || day == null) return false;
    final now = DateTime.now();
    return month == now.month && day == now.day;
  }

  /// 今天是否是用户加入社区的纪念日。官方 discourse-cakeday 的周年判定
  /// 是三条件:月/日相等且年份不等——注册当年不算周年(第一年没有
  /// "一周年"),cakedate 的年份是真实注册年份,可以参与比较。
  bool get isTodayCakeday {
    if (!_isTodayMonthDay(userCakedate)) return false;
    final year = int.tryParse(userCakedate!.substring(0, 4));
    return year != null && year != DateTime.now().year;
  }

  /// 今天是否是用户生日(birthdate 年份可能是隐私假值,只比月/日)
  bool get isTodayBirthday => _isTodayMonthDay(userBirthdate);

  /// 投票/撤票成功后把最新 poll 与我的选择落地到本实例(原地更新)。
  ///
  /// 投票交互在渲染层 _PollWidget 内完成,不走 provider:widget 自己 setState,
  /// 重建(滚出 cacheExtent 再滚回、重进话题)时从 post 现读 —— 所以必须在这里
  /// 落地,否则 State 销毁后投票状态丢失。
  ///
  /// - [updatedPoll] 覆盖 [polls] 中同名 poll(票数/状态);
  /// - [votes] 拷贝写入 [pollsVotes](防调用方后续 mutate 同一 List 污染 post);
  ///   服务端只在用户已有投票记录时才下发 polls_votes,首次投票时该字段为 null,
  ///   这里 ??= 初始化,修复「首投后滚出滚回丢投票状态」。
  ///
  /// copyWith 浅拷贝会带着这两个引用走,provider 后续换实例不丢已落地数据。
  void applyPollUpdate(String pollName, Poll updatedPoll, List<String> votes) {
    final list = polls;
    if (list != null) {
      final index = list.indexWhere((p) => p.name == pollName);
      if (index >= 0) list[index] = updatedPoll;
    }
    (pollsVotes ??= {})[pollName] = List.from(votes);
  }
}

/// Policy 用户摘要（精简字段：id / username / avatar_template）
class PolicyUser {
  final int id;
  final String username;
  final String avatarTemplate;

  const PolicyUser({
    required this.id,
    required this.username,
    required this.avatarTemplate,
  });

  factory PolicyUser.fromJson(Map<String, dynamic> json) {
    return PolicyUser(
      id: json['id'] as int? ?? 0,
      username: json['username'] as String? ?? '',
      avatarTemplate: json['avatar_template'] as String? ?? '',
    );
  }

  String getAvatarUrl({int size = 40}) {
    final template = AvatarUrl.resolve(avatarTemplate, size: size);
    return UrlHelper.resolveUrlWithCdn(template);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PolicyUser && id == other.id && username == other.username;

  @override
  int get hashCode => Object.hash(id, username);
}

/// Boost（微反应气泡）
class Boost {
  final int id;
  final String cooked; // 渲染后的 HTML
  final BoostUser user;
  final bool canDelete;
  final bool canFlag;
  final int? userFlagStatus;
  final List<String>? availableFlags;

  const Boost({
    required this.id,
    required this.cooked,
    required this.user,
    this.canDelete = false,
    this.canFlag = false,
    this.userFlagStatus,
    this.availableFlags,
  });

  factory Boost.fromJson(Map<String, dynamic> json) {
    return Boost(
      id: json['id'] as int,
      cooked: json['cooked'] as String? ?? '',
      user: json['user'] != null
          ? BoostUser.fromJson(json['user'] as Map<String, dynamic>)
          : const BoostUser(id: 0, username: '', avatarTemplate: ''),
      canDelete: json['can_delete'] as bool? ?? false,
      canFlag: json['can_flag'] as bool? ?? false,
      userFlagStatus: json['user_flag_status'] as int?,
      availableFlags: (json['available_flags'] as List<dynamic>?)
          ?.map((e) => e.toString())
          .toList(),
    );
  }

  Boost copyWith({
    bool? canDelete,
    bool? canFlag,
    int? userFlagStatus,
    List<String>? availableFlags,
  }) {
    return Boost(
      id: id,
      cooked: cooked,
      user: user,
      canDelete: canDelete ?? this.canDelete,
      canFlag: canFlag ?? this.canFlag,
      userFlagStatus: userFlagStatus ?? this.userFlagStatus,
      availableFlags: availableFlags ?? this.availableFlags,
    );
  }

  // Post 用列表相等性判断是否刷新，同一条 Boost 的正文和权限也可能变化。
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Boost &&
          id == other.id &&
          cooked == other.cooked &&
          user.id == other.user.id &&
          user.username == other.user.username &&
          user.name == other.user.name &&
          user.avatarTemplate == other.user.avatarTemplate &&
          canDelete == other.canDelete &&
          canFlag == other.canFlag &&
          userFlagStatus == other.userFlagStatus &&
          listEquals(availableFlags, other.availableFlags);

  @override
  int get hashCode => Object.hash(
    id,
    cooked,
    user.id,
    user.username,
    user.name,
    user.avatarTemplate,
    canDelete,
    canFlag,
    userFlagStatus,
    availableFlags == null ? null : Object.hashAll(availableFlags!),
  );
}

/// Boost 用户信息
class BoostUser {
  final int id;
  final String username;
  final String? name;
  final String avatarTemplate;

  const BoostUser({
    required this.id,
    required this.username,
    this.name,
    required this.avatarTemplate,
  });

  factory BoostUser.fromJson(Map<String, dynamic> json) {
    return BoostUser(
      id: json['id'] as int,
      username: json['username'] as String? ?? '',
      name: json['name'] as String?,
      avatarTemplate: json['avatar_template'] as String? ?? '',
    );
  }

  /// 获取头像 URL
  String getAvatarUrl({int size = 48}) {
    final template = AvatarUrl.resolve(avatarTemplate, size: size);
    return UrlHelper.resolveUrlWithCdn(template);
  }
}

/// 帖子流中的 gaps 数据：服务端过滤后被跳过的楼层索引（`{postId: [被跳过的 postId]}`）。
///
/// 来源不止一种，且结构本身不带来源标记。Discourse `TopicView` 里会置
/// `contains_gaps` 的分支包括：论坛原生忽略（ignored users）、`filter=summary`
/// （热门回复）、`username_filters`（只看某人）、`best`、只看某帖的回复、
/// 回复链上溯、staff 视角未展开的已删帖。
///
/// 所以不能把 gaps 当成「拉黑用户的帖子位置」处理——被跳过的楼层并不在
/// 本地，`_GapIndicator` 是它们唯一的加载入口（点击走 `fillGapBefore` /
/// `fillGapAfter` 去请求）。抹掉 gaps 等于让这些楼层永久不可达。
class PostStreamGaps {
  final Map<int, List<int>> before; // {postId: [gapPostIds]}
  final Map<int, List<int>> after; // {postId: [gapPostIds]}

  const PostStreamGaps({this.before = const {}, this.after = const {}});

  factory PostStreamGaps.fromJson(Map<String, dynamic> json) {
    Map<int, List<int>> parseGapMap(Map<String, dynamic>? raw) {
      if (raw == null) return const {};
      final result = <int, List<int>>{};
      for (final entry in raw.entries) {
        final postId = int.tryParse(entry.key);
        if (postId != null && entry.value is List) {
          result[postId] = (entry.value as List).cast<int>();
        }
      }
      return result;
    }

    return PostStreamGaps(
      before: parseGapMap(json['before'] as Map<String, dynamic>?),
      after: parseGapMap(json['after'] as Map<String, dynamic>?),
    );
  }

  bool get isEmpty => before.isEmpty && after.isEmpty;
}

/// 帖子流信息
class PostStream {
  final List<Post> posts;
  final List<int> stream; // 所有 post_id 的列表
  final PostStreamGaps? gaps; // 服务端过滤后被跳过的楼层，见 PostStreamGaps

  /// 长话题或私信的首屏可能省略推荐列表，翻页时服务端通过
  /// `/t/{id}/posts.json?include_suggested=true` 在顶层返回这些列表。
  final List<Topic> suggestedTopics;
  final List<Topic> relatedTopics;
  final List<Topic>? relatedMessages;

  PostStream({
    required this.posts,
    required this.stream,
    this.gaps,
    this.suggestedTopics = const [],
    this.relatedTopics = const [],
    this.relatedMessages,
  });

  factory PostStream.fromJson(Map<String, dynamic> json) {
    final gapsJson = json['gaps'] as Map<String, dynamic>?;
    return PostStream(
      posts: (json['posts'] as List<dynamic>? ?? [])
          .map((e) => Post.fromJson(e as Map<String, dynamic>))
          .toList(),
      stream: (json['stream'] as List<dynamic>? ?? [])
          .map((e) => e as int)
          .toList(),
      gaps: gapsJson != null ? PostStreamGaps.fromJson(gapsJson) : null,
    );
  }

  /// 从顶层 JSON 解析 users/badges 数据，注入到 posts 中
  /// [topLevelJson] 是包含 users、badges 字段的顶层响应 JSON
  static void injectBadges(
    List<Post> posts,
    Map<String, dynamic> topLevelJson,
    List<dynamic>? rawPosts,
  ) {
    // badge 数据在 topLevelJson['user_badges'] 下，包含 users 和 badges 两个子字典
    final userBadgesContainer =
        topLevelJson['user_badges'] as Map<String, dynamic>?;
    if (userBadgesContainer == null) return;

    final badgesMap = <int, GrantedBadge>{};
    final userBadgeIdsMap = <int, List<int>>{};

    // 解析 badges（支持 Map 和 List 两种格式）
    final badgesRaw = userBadgesContainer['badges'];
    if (badgesRaw is Map<String, dynamic>) {
      for (final entry in badgesRaw.entries) {
        final badgeId = int.tryParse(entry.key);
        if (badgeId != null && entry.value is Map<String, dynamic>) {
          badgesMap[badgeId] = GrantedBadge.fromJson(
            entry.value as Map<String, dynamic>,
          );
        }
      }
    } else if (badgesRaw is List) {
      for (final item in badgesRaw) {
        if (item is Map<String, dynamic>) {
          final badgeId = item['id'] as int?;
          if (badgeId != null) {
            badgesMap[badgeId] = GrantedBadge.fromJson(item);
          }
        }
      }
    }

    // 解析 users（支持 Map 和 List 两种格式）
    final usersRaw = userBadgesContainer['users'];
    if (usersRaw is Map<String, dynamic>) {
      for (final entry in usersRaw.entries) {
        final userId = int.tryParse(entry.key);
        if (userId != null && entry.value is Map<String, dynamic>) {
          final badgeIds = (entry.value['badge_ids'] as List<dynamic>?)
              ?.map((e) => e as int)
              .toList();
          if (badgeIds != null && badgeIds.isNotEmpty) {
            userBadgeIdsMap[userId] = badgeIds;
          }
        }
      }
    } else if (usersRaw is List) {
      for (final item in usersRaw) {
        if (item is Map<String, dynamic>) {
          final userId = item['id'] as int?;
          final badgeIds = (item['badge_ids'] as List<dynamic>?)
              ?.map((e) => e as int)
              .toList();
          if (userId != null && badgeIds != null && badgeIds.isNotEmpty) {
            userBadgeIdsMap[userId] = badgeIds;
          }
        }
      }
    }

    if (badgesMap.isEmpty || userBadgeIdsMap.isEmpty) return;

    // 从原始 post JSON 中获取 user_id 映射
    final postUserIdMap = <int, int>{};
    if (rawPosts != null) {
      for (final rawPost in rawPosts) {
        if (rawPost is Map<String, dynamic>) {
          final postId = rawPost['id'] as int?;
          final userId = rawPost['user_id'] as int?;
          if (postId != null && userId != null) {
            postUserIdMap[postId] = userId;
          }
        }
      }
    }

    for (int i = 0; i < posts.length; i++) {
      final post = posts[i];
      final userId = postUserIdMap[post.id];
      if (userId != null) {
        final badgeIds = userBadgeIdsMap[userId];
        if (badgeIds != null) {
          final badges = badgeIds
              .map((id) => badgesMap[id])
              .whereType<GrantedBadge>()
              .toList();
          if (badges.isNotEmpty) {
            posts[i] = post.copyWith(badgesGranted: badges);
          }
        }
      }
    }
  }
}

/// 单个被采纳答案的展示数据(对齐 Discourse 的 accepted_answers 数组元素)
///
/// 字段来源:
/// - 新版 `accepted_answers` 数组元素下发完整 `cooked` 与 `created_at`,
///   由展示端按 `solved_quote_length` 截高
/// - 旧版 `accepted_answer` 单对象只有截断后的 `excerpt`、不带时间,
///   createdAt 通过 postNumber 反查 PostStream 补齐
class AcceptedAnswer {
  final int postNumber;
  final String username;
  final String? name;
  final String? avatarTemplate;
  final String? cooked; // 答案 HTML;solved_quote_length=0 时为 null
  final DateTime? createdAt;
  final String? accepterUsername;
  final String? accepterName;

  const AcceptedAnswer({
    required this.postNumber,
    required this.username,
    this.name,
    this.avatarTemplate,
    this.cooked,
    this.createdAt,
    this.accepterUsername,
    this.accepterName,
  });

  /// 用于从 PostStream 中的 Post 反查并构造一个 AcceptedAnswer
  /// (本地接受答案后用,后端 payload 来不及返回时的兜底)
  factory AcceptedAnswer.fromPost(
    Post post, {
    String? accepterUsername,
    String? accepterName,
  }) {
    return AcceptedAnswer(
      postNumber: post.postNumber,
      username: post.username,
      name: post.name,
      avatarTemplate: post.avatarTemplate,
      cooked: post.cooked,
      createdAt: post.createdAt,
      accepterUsername: accepterUsername,
      accepterName: accepterName,
    );
  }

  /// 从 json 解析,缺 created_at 时可选地用 postStream 反查
  factory AcceptedAnswer.fromJson(
    Map<String, dynamic> json, {
    PostStream? postStream,
  }) {
    final pn = json['post_number'] as int;
    var createdAt = TimeUtils.parseUtcTime(json['created_at'] as String?);
    if (createdAt == null && postStream != null) {
      final post = postStream.posts
          .where((p) => p.postNumber == pn)
          .firstOrNull;
      createdAt = post?.createdAt;
    }
    return AcceptedAnswer(
      postNumber: pn,
      username: json['username'] as String? ?? '',
      name: json['name'] as String?,
      avatarTemplate: json['avatar_template'] as String?,
      cooked: json['cooked'] as String? ?? json['excerpt'] as String?,
      createdAt: createdAt,
      accepterUsername: json['accepter_username'] as String?,
      accepterName: json['accepter_name'] as String?,
    );
  }
}

/// 话题定时任务，时长单位与 Discourse 的 duration_minutes 保持一致。
class TopicTimer {
  final String statusType;
  final num durationMinutes;
  final DateTime? executeAt;
  final bool basedOnLastPost;
  final int? categoryId;

  const TopicTimer({
    required this.statusType,
    this.durationMinutes = 0,
    this.executeAt,
    this.basedOnLastPost = false,
    this.categoryId,
  });

  factory TopicTimer.fromJson(Map<String, dynamic> json) => TopicTimer(
    statusType: json['status_type'] as String? ?? '',
    durationMinutes: json['duration_minutes'] as num? ?? 0,
    executeAt: TimeUtils.parseUtcTime(json['execute_at'] as String?),
    basedOnLastPost: json['based_on_last_post'] == true,
    categoryId: json['category_id'] as int?,
  );
}

/// 话题详情统计区中的链接及点击量。
class TopicLink {
  final String url;
  final String title;
  final int clicks;

  /// 站内链接（指向本站话题、帖子等）
  final bool internal;

  /// 指向本站上传的附件
  final bool attachment;

  /// 链接域名，服务端未下发时从 [url] 解析
  final String domain;

  const TopicLink({
    required this.url,
    this.title = '',
    this.clicks = 0,
    this.internal = false,
    this.attachment = false,
    this.domain = '',
  });

  factory TopicLink.fromJson(Map<String, dynamic> json) {
    final url = json['url'] as String? ?? '';
    return TopicLink(
      url: url,
      title: json['title'] as String? ?? '',
      clicks: json['clicks'] as int? ?? 0,
      internal: json['internal'] as bool? ?? false,
      attachment: json['attachment'] as bool? ?? false,
      domain: json['domain'] as String? ?? Uri.tryParse(url)?.host ?? '',
    );
  }
}

/// 话题某一天的浏览量（`/t/:id/view-stats.json`）
class TopicViewStat {
  /// 服务端按 UTC 日期汇总；这里只用年月日，不代表具体时刻
  final DateTime day;
  final int views;

  const TopicViewStat({required this.day, required this.views});

  static TopicViewStat? fromJson(Map<String, dynamic> json) {
    final day = TimeUtils.parseUtcTime(json['viewed_at'] as String?);
    if (day == null) return null;
    return TopicViewStat(
      day: DateTime(day.year, day.month, day.day),
      views: (json['views'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 话题详情模型
class TopicDetail {
  final int id;
  final String title;
  final String slug;
  final int postsCount;
  final PostStream postStream;
  final int categoryId;
  final bool closed;
  final bool archived;
  final List<Tag>? tags;
  final int views;
  final int likeCount;
  final DateTime? createdAt;
  final bool visible;
  final int? lastReadPostNumber; // 最后阅读的帖子编号（从 API 获取）

  /// 最后阅读的帖子 id，用于在 stream 中定位上次阅读位置（未登录时为 null）
  final int? lastReadPostId;

  /// stream 位置 → 日期的稀疏查找表，进度与时间线据此显示任意位置的日期
  final TopicTimelineLookup timelineLookup;
  final int highestPostNumber; // 最高帖子编号（含小动作楼层，标记未读回退用）
  /// 服务端生成 TopicView 快照前记录的 `/topic/:id` 频道位点，用于无缝衔接 MessageBus
  final int? messageBusLastId;
  final int slowModeSeconds;
  final TopicTimer? topicTimer;
  final int visibilityReasonId;
  final bool isWarning;
  final int queuedPostsCount;
  final int wordCount;
  final int participantCount;
  final List<TopicUser> participants;
  final List<TopicLink> links;

  // 投票相关字段
  final bool canVote; // 是否可以投票
  final int voteCount; // 投票数
  final bool userVoted; // 当前用户是否已投票

  // 俺也一样 (discourse-solved shared_issue)
  final bool sharedIssueVisible; // 服务端是否暴露 "俺也一样" 入口
  final bool canCreateSharedIssue; // 当前用户是否可以点击 (自己的帖子等会是 false)
  final int sharedIssueCount; // 已表态人数
  final bool userCreatedSharedIssue; // 当前用户是否已表态

  // 创建者信息
  final TopicUser? createdBy;

  // AI 摘要相关字段
  final bool summarizable; // 话题是否可摘要（后端控制）
  final bool hasCachedSummary; // 是否有缓存的摘要

  // 热门回复相关字段
  final bool hasSummary; // 是否有足够的帖子/点赞来支持热门回复功能

  // 订阅级别
  final TopicNotificationLevel notificationLevel;

  // 话题类型
  final String archetype; // 'regular' 或 'private_message'
  final bool pmWithNonHumanUser; // 私信对象是否包含非真人用户

  // post-voting(问答)话题(插件字段,未装插件/普通话题不下发)
  final bool isPostVoting;

  // 话题权限（来自 details）
  final bool canEdit; // 是否可以编辑话题元数据（标题、分类、标签）

  /// 当前用户能否在本话题发帖回复（details.can_create_post）。
  /// 话题关闭、归档或权限不足时为 false；管理员在关闭话题里仍为 true。
  final bool canCreatePost;

  /// 该私信是否已被当前用户归档（顶层 `message_archived`，非 details；
  /// 服务端只在私信下发，见 TopicViewSerializer#include_message_archived?）。
  final bool messageArchived;

  // 私信成员与移除权限（来自 details）
  final List<TopicUser> allowedUsers;
  final List<TopicGroup> allowedGroups;
  final bool canRemoveAllowedUsers;
  final int? canRemoveSelfId;
  final bool canInviteTo;

  // 话题书签相关
  final bool bookmarked; // 话题是否已被书签（Topic 级别）
  final int? bookmarkId; // 话题书签 ID（用于删除书签）
  final String? bookmarkName; // 书签名称
  final DateTime? bookmarkReminderAt; // 书签提醒时间

  // 已解决问题相关
  // 所有被采纳答案的完整数据(单解决方案场景下长度为 0 或 1;
  // 多解决方案场景下长度可 > 1,对齐 Discourse 的 accepted_answers 数组)
  final List<AcceptedAnswer> acceptedAnswers;

  // 当前用户在本主题下的待审核回复(仅认证 + 站点启用审核队列时返回)
  final List<PendingPost> pendingPosts;

  /// 帖子流末尾的推荐话题(对齐网页版 more-topics 区)
  ///
  /// suggested = 服务端 TopicQuery 给的「建议话题」;related = discourse-ai
  /// 语义相关的「相关话题」(站点未开该插件时恒为空)。首屏未到话题末尾时
  /// 服务端不下发,由翻页请求补回,见 [PostStream.suggestedTopics]。
  final List<Topic> suggestedTopics;
  final List<Topic> relatedTopics;

  /// 私信末尾的相关会话。null 表示当前响应未携带该字段。
  final List<Topic>? relatedMessages;

  // 指定(discourse-assign 插件)相关字段。站点未装插件时恒为 null。
  final TopicUser? assignedToUser;
  final String? assignedToGroupName;
  final String? assignmentNote;
  final String? assignmentStatus;

  /// 帖子级(非整个话题)的指定——key 是 post.id。插件的
  /// `indirectly_assigned_to` 字段(见 DiscourseAssign::Helpers.
  /// build_indirectly_assigned_to),官方 Web 端"三个点→指定帖子"
  /// 指定的就是这个,跟上面几个话题级字段是两回事。
  final Map<int, PostAssignmentInfo> indirectlyAssignedTo;

  /// 站点插件扩展字段(话题详情顶层的非标准标量字段)
  ///
  /// 各社区自建的 Discourse 插件会往话题序列化里加自己的字段,
  /// 例如 linux.do `discourse-reply-cost` 的 `reply_cost`。这类字段不属于
  /// Discourse 标准能力,不为其单独扩充模型属性,统一收进这里由
  /// `lib/plugins` 下的站点插件自行解析。
  ///
  /// 只保留顶层标量(数字/布尔/字符串),不含 `post_stream` 等重型结构,
  /// 避免整份原始 JSON 常驻内存。
  final Map<String, dynamic> pluginExtras;

  bool get isAssigned => assignedToUser != null || assignedToGroupName != null;

  bool get hasAcceptedAnswer => acceptedAnswers.isNotEmpty;
  int? get acceptedAnswerPostNumber =>
      acceptedAnswers.isEmpty ? null : acceptedAnswers.first.postNumber;
  List<int> get acceptedAnswerPostNumbers =>
      acceptedAnswers.map((a) => a.postNumber).toList(growable: false);

  /// 是否为私信
  bool get isPrivateMessage => archetype == 'private_message';

  /// 下一次分页是否需要服务端附带页尾列表。
  bool get needsFooterTopics =>
      isPrivateMessage ? relatedMessages == null : suggestedTopics.isEmpty;

  TopicDetail({
    required this.id,
    required this.title,
    required this.slug,
    required this.postsCount,
    required this.postStream,
    required this.categoryId,
    required this.closed,
    required this.archived,
    this.tags,
    this.views = 0,
    this.likeCount = 0,
    this.createdAt,
    this.visible = true,
    this.lastReadPostNumber,
    this.lastReadPostId,
    this.timelineLookup = TopicTimelineLookup.empty,
    this.highestPostNumber = 0,
    this.messageBusLastId,
    this.slowModeSeconds = 0,
    this.topicTimer,
    this.visibilityReasonId = 99,
    this.isWarning = false,
    this.queuedPostsCount = 0,
    this.wordCount = 0,
    this.participantCount = 0,
    this.participants = const [],
    this.links = const [],
    this.canVote = false,
    this.voteCount = 0,
    this.userVoted = false,
    this.sharedIssueVisible = false,
    this.canCreateSharedIssue = false,
    this.sharedIssueCount = 0,
    this.userCreatedSharedIssue = false,
    this.createdBy,
    this.summarizable = false,
    this.hasCachedSummary = false,
    this.hasSummary = false,
    this.notificationLevel = TopicNotificationLevel.regular,
    this.archetype = 'regular',
    this.pmWithNonHumanUser = false,
    this.isPostVoting = false,
    this.canEdit = false,
    this.canCreatePost = true,
    this.messageArchived = false,
    this.allowedUsers = const [],
    this.allowedGroups = const [],
    this.canRemoveAllowedUsers = false,
    this.canRemoveSelfId,
    this.canInviteTo = false,
    this.bookmarked = false,
    this.bookmarkId,
    this.bookmarkName,
    this.bookmarkReminderAt,
    this.acceptedAnswers = const [],
    this.pendingPosts = const [],
    this.suggestedTopics = const [],
    this.relatedTopics = const [],
    this.relatedMessages,
    this.assignedToUser,
    this.assignedToGroupName,
    this.assignmentNote,
    this.assignmentStatus,
    this.indirectlyAssignedTo = const {},
    this.pluginExtras = const <String, dynamic>{},
  });

  /// 从话题详情原始 JSON 中挑出顶层标量字段,供站点插件读取
  static Map<String, dynamic> _extractPluginExtras(Map<String, dynamic> json) {
    final extras = <String, dynamic>{};
    for (final entry in json.entries) {
      final value = entry.value;
      if (value is num || value is bool || value is String) {
        extras[entry.key] = value;
      }
    }
    return Map.unmodifiable(extras);
  }

  factory TopicDetail.fromJson(Map<String, dynamic> json) {
    var postStream = PostStream.fromJson(
      json['post_stream'] as Map<String, dynamic>,
    );

    // 注入 topic 级别的 badges 数据到每个 post
    final rawPosts =
        (json['post_stream'] as Map<String, dynamic>)['posts']
            as List<dynamic>?;
    PostStream.injectBadges(postStream.posts, json, rawPosts);

    // 解析已采纳答案。优先级:
    // 1) 新版字段 accepted_answers 数组(discourse-solved 多解决方案分支)
    // 2) 旧版字段 accepted_answer 单对象(单解决方案)
    // 3) has_accepted_answer = true 时,从帖子流中按 acceptedAnswer 反查构造
    final acceptedAnswersList = json['accepted_answers'];
    final acceptedAnswerData = json['accepted_answer'];
    final acceptedAnswers = <AcceptedAnswer>[];

    if (acceptedAnswersList is List) {
      for (final a in acceptedAnswersList) {
        if (a is Map<String, dynamic> && a['post_number'] is int) {
          acceptedAnswers.add(
            AcceptedAnswer.fromJson(a, postStream: postStream),
          );
        }
      }
    } else if (acceptedAnswerData is Map<String, dynamic> &&
        acceptedAnswerData['post_number'] is int) {
      acceptedAnswers.add(
        AcceptedAnswer.fromJson(acceptedAnswerData, postStream: postStream),
      );
    }

    if (acceptedAnswers.isEmpty &&
        (json['has_accepted_answer'] as bool? ?? false)) {
      acceptedAnswers.addAll(
        postStream.posts
            .where((p) => p.acceptedAnswer)
            .map((p) => AcceptedAnswer.fromPost(p)),
      );
    }
    acceptedAnswers.sort((a, b) => a.postNumber.compareTo(b.postNumber));

    // 解析书签数组：分别提取话题书签和帖子书签
    bool topicBookmarked = false;
    int? topicBookmarkId;
    String? topicBookmarkName;
    DateTime? topicBookmarkReminderAt;
    bool topicBookmarkNameFieldSeen = false;
    // 帖子书签映射：bookmarkable_id -> bookmark data
    final postBookmarks = <int, Map<String, dynamic>>{};
    final bookmarksList = json['bookmarks'] as List<dynamic>?;
    if (bookmarksList != null) {
      for (final b in bookmarksList) {
        if (b is Map<String, dynamic>) {
          if (b['bookmarkable_type'] == 'Topic') {
            topicBookmarked = true;
            topicBookmarkId = b['id'] as int?;
            topicBookmarkNameFieldSeen = b.containsKey('name');
            topicBookmarkName = normalizeBookmarkName(b['name'] as String?);
            topicBookmarkReminderAt = TimeUtils.parseUtcTime(
              b['reminder_at'] as String?,
            );
          } else if (b['bookmarkable_type'] == 'Post') {
            final bookmarkableId = b['bookmarkable_id'] as int?;
            if (bookmarkableId != null) {
              postBookmarks[bookmarkableId] = b;
            }
          }
        }
      }
    }
    final topLevelBookmarkName = normalizeBookmarkName(
      (json['bookmark_name'] ?? json['_bookmark_name']) as String?,
    );
    final topLevelBookmarkReminderAt = TimeUtils.parseUtcTime(
      (json['bookmark_reminder_at'] ?? json['_bookmark_reminder_at'])
          as String?,
    );
    final topLevelBookmarked = json['bookmarked'] as bool? ?? false;
    if (!topicBookmarked &&
        (topLevelBookmarked ||
            json['bookmark_id'] != null ||
            topLevelBookmarkName != null ||
            topLevelBookmarkReminderAt != null)) {
      topicBookmarked = true;
      topicBookmarkId = json['bookmark_id'] as int?;
      topicBookmarkName = topLevelBookmarkName;
      topicBookmarkReminderAt = topLevelBookmarkReminderAt;
    } else if (topicBookmarked) {
      topicBookmarkId ??= json['bookmark_id'] as int?;
      // `bookmarks` 数组中的名称字段更接近用户真实输入。
      // 顶层 `bookmark_name` 在部分接口形态下可能退化成默认标题，
      // 只有数组里根本没有 `name` 字段时，才回退到顶层字段。
      if (!topicBookmarkNameFieldSeen) {
        topicBookmarkName ??= topLevelBookmarkName;
      }
      topicBookmarkReminderAt ??= topLevelBookmarkReminderAt;
    }

    // 注入帖子书签数据到对应的 Post
    if (postBookmarks.isNotEmpty) {
      final updatedPosts = postStream.posts.map((post) {
        final bm = postBookmarks[post.id];
        if (bm != null) {
          final bmName = normalizeBookmarkName(bm['name'] as String?);
          return post.copyWith(
            bookmarked: true,
            bookmarkId: bm['id'] as int?,
            bookmarkName: bmName,
            bookmarkReminderAt: TimeUtils.parseUtcTime(
              bm['reminder_at'] as String?,
            ),
          );
        }
        return post;
      }).toList();
      postStream = PostStream(
        posts: updatedPosts,
        stream: postStream.stream,
        gaps: postStream.gaps,
      );
    }

    final detailsJson = json['details'];
    final details = detailsJson is Map
        ? Map<String, dynamic>.from(detailsJson)
        : const <String, dynamic>{};

    return TopicDetail(
      id: json['id'] as int,
      title: json['title'] as String? ?? '',
      slug: json['slug'] as String? ?? '',
      postsCount: json['posts_count'] as int? ?? 0,
      postStream: postStream,
      categoryId: json['category_id'] as int? ?? 0,
      closed: json['closed'] as bool? ?? false,
      archived: json['archived'] as bool? ?? false,
      tags: (json['tags'] as List<dynamic>?)
          ?.map((e) => Tag.fromJson(e))
          .toList(),
      views: json['views'] as int? ?? 0,
      likeCount: json['like_count'] as int? ?? 0,
      createdAt: TimeUtils.parseUtcTime(json['created_at'] as String?),
      visible: json['visible'] as bool? ?? true,
      lastReadPostNumber: json['last_read_post_number'] as int?,
      lastReadPostId: json['last_read_post_id'] as int?,
      // 位于话题 JSON 顶层（PostStreamSerializerMixin 混入话题视图），
      // 不在 post_stream 内
      timelineLookup: TopicTimelineLookup.fromJson(
        json['timeline_lookup'],
        DateTime.now(),
      ),
      highestPostNumber: json['highest_post_number'] as int? ?? 0,
      messageBusLastId: (json['message_bus_last_id'] as num?)?.toInt(),
      slowModeSeconds: json['slow_mode_seconds'] as int? ?? 0,
      visibilityReasonId: json['visibility_reason_id'] as int? ?? 99,
      isWarning: json['is_warning'] == true,
      queuedPostsCount: json['queued_posts_count'] as int? ?? 0,
      wordCount: json['word_count'] as int? ?? 0,
      participantCount: json['participant_count'] as int? ?? 0,
      participants: (details['participants'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TopicUser.fromJson)
          .toList(growable: false),
      links: (details['links'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TopicLink.fromJson)
          .where((link) => link.url.isNotEmpty)
          .toList(growable: false),
      topicTimer: json['topic_timer'] is Map<String, dynamic>
          ? TopicTimer.fromJson(json['topic_timer'] as Map<String, dynamic>)
          : null,
      canVote: json['can_vote'] as bool? ?? false,
      voteCount: json['vote_count'] as int? ?? 0,
      userVoted: json['user_voted'] as bool? ?? false,
      sharedIssueVisible: json['shared_issue_visible'] as bool? ?? false,
      canCreateSharedIssue: json['can_create_shared_issue'] as bool? ?? false,
      sharedIssueCount: json['shared_issue_count'] as int? ?? 0,
      userCreatedSharedIssue:
          json['user_created_shared_issue'] as bool? ?? false,
      createdBy: details['created_by'] is Map
          ? TopicUser.fromJson(
              Map<String, dynamic>.from(details['created_by'] as Map),
            )
          : null,
      summarizable: json['summarizable'] as bool? ?? false,
      hasCachedSummary: json['has_cached_summary'] as bool? ?? false,
      hasSummary: json['has_summary'] as bool? ?? false,
      archetype: json['archetype'] as String? ?? 'regular',
      pmWithNonHumanUser: json['pm_with_non_human_user'] as bool? ?? false,
      isPostVoting: json['is_post_voting'] as bool? ?? false,
      notificationLevel: TopicNotificationLevel.fromValue(
        details['notification_level'] as int?,
      ),
      canEdit: details['can_edit'] as bool? ?? false,
      // 服务端只在为 true 时下发该键（TopicViewDetailsSerializer 的
      // include_can_create_post?），缺省即无权回复；整个 details 缺失时
      // 无从判断，按可回复处理，由发帖接口兜底报错
      canCreatePost: detailsJson is Map
          ? details['can_create_post'] == true
          : true,
      messageArchived: json['message_archived'] as bool? ?? false,
      allowedUsers: (details['allowed_users'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((user) => TopicUser.fromJson(Map<String, dynamic>.from(user)))
          .toList(growable: false),
      allowedGroups: (details['allowed_groups'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((group) => TopicGroup.fromJson(Map<String, dynamic>.from(group)))
          .toList(growable: false),
      canRemoveAllowedUsers: details['can_remove_allowed_users'] == true,
      canRemoveSelfId: (details['can_remove_self_id'] as num?)?.toInt(),
      canInviteTo: details['can_invite_to'] == true,
      bookmarked: topicBookmarked,
      bookmarkId: topicBookmarkId,
      bookmarkName: topicBookmarkName,
      bookmarkReminderAt: topicBookmarkReminderAt,
      acceptedAnswers: acceptedAnswers,
      pendingPosts: (json['pending_posts'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => PendingPost.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      suggestedTopics: parseSuggestedTopicList(json['suggested_topics']),
      relatedTopics: parseSuggestedTopicList(json['related_topics']),
      relatedMessages: parseRelatedMessages(json),
      assignedToUser: _tryParseAssignedToUser(json['assigned_to_user']),
      assignedToGroupName: _tryParseAssignedToGroupName(
        json['assigned_to_group'],
      ),
      assignmentNote: json['assignment_note'] as String?,
      assignmentStatus: json['assignment_status'] as String?,
      indirectlyAssignedTo: _tryParseIndirectlyAssignedTo(
        json['indirectly_assigned_to'],
      ),
      pluginExtras: _extractPluginExtras(json),
    );
  }

  /// discourse-assign 插件的 DiscourseAssign::Helpers.build_assigned_to_user
  /// 只吐 {username, name, avatar_template} 三个字段,没有 id——之前直接
  /// 套用通用的 TopicUser.fromJson(要求 json['id'] as int)必炸,炸了又被
  /// try/catch 悄悄吞掉,导致界面上"指定了但什么都不显示"。这里按插件
  /// 实际响应形状手动解析,id 该字段本来就拿不到,给个占位值。
  static TopicUser? _tryParseAssignedToUser(dynamic raw) {
    if (raw is! Map) return null;
    final username = raw['username'];
    if (username is! String || username.isEmpty) return null;
    return TopicUser(
      id: -1,
      username: username,
      name: raw['name'] as String?,
      avatarTemplate: raw['avatar_template'] as String? ?? '',
    );
  }

  static String? _tryParseAssignedToGroupName(dynamic raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    return name is String ? name : null;
  }

  /// `indirectly_assigned_to` 是个 {post_id字符串: {assigned_to, post_number,
  /// assignment_note, assignment_status}} 的 map(见插件 Helpers.
  /// build_indirectly_assigned_to),key 是字符串形式的 post id。
  static Map<int, PostAssignmentInfo> _tryParseIndirectlyAssignedTo(
    dynamic raw,
  ) {
    if (raw is! Map) return const {};
    final result = <int, PostAssignmentInfo>{};
    for (final entry in raw.entries) {
      final postId = int.tryParse(entry.key.toString());
      final value = entry.value;
      if (postId == null || value is! Map) continue;
      final assignedRaw = value['assigned_to'];
      TopicUser? assignedToUser;
      String? assignedToGroupName;
      if (assignedRaw is Map) {
        if (assignedRaw.containsKey('username')) {
          assignedToUser = _tryParseAssignedToUser(assignedRaw);
        } else {
          assignedToGroupName = _tryParseAssignedToGroupName(assignedRaw);
        }
      }
      if (assignedToUser == null && assignedToGroupName == null) continue;
      result[postId] = PostAssignmentInfo(
        postId: postId,
        postNumber: value['post_number'] as int?,
        assignedToUser: assignedToUser,
        assignedToGroupName: assignedToGroupName,
        note: value['assignment_note'] as String?,
        status: value['assignment_status'] as String?,
      );
    }
    return result;
  }

  /// 创建修改后的副本
  TopicDetail copyWith({
    int? id,
    String? title,
    String? slug,
    int? postsCount,
    PostStream? postStream,
    int? categoryId,
    bool? closed,
    bool? archived,
    List<Tag>? tags,
    int? views,
    int? likeCount,
    DateTime? createdAt,
    bool? visible,
    int? lastReadPostNumber,
    int? lastReadPostId,
    TopicTimelineLookup? timelineLookup,
    int? highestPostNumber,
    int? messageBusLastId,
    int? slowModeSeconds,
    TopicTimer? topicTimer,
    bool clearTopicTimer = false,
    int? visibilityReasonId,
    bool? isWarning,
    int? queuedPostsCount,
    int? wordCount,
    int? participantCount,
    List<TopicUser>? participants,
    List<TopicLink>? links,
    bool? canVote,
    int? voteCount,
    bool? userVoted,
    bool? sharedIssueVisible,
    bool? canCreateSharedIssue,
    int? sharedIssueCount,
    bool? userCreatedSharedIssue,
    TopicUser? createdBy,
    bool? summarizable,
    bool? hasCachedSummary,
    bool? hasSummary,
    TopicNotificationLevel? notificationLevel,
    String? archetype,
    bool? pmWithNonHumanUser,
    bool? isPostVoting,
    bool? canEdit,
    bool? canCreatePost,
    bool? messageArchived,
    List<TopicUser>? allowedUsers,
    List<TopicGroup>? allowedGroups,
    bool? canRemoveAllowedUsers,
    int? canRemoveSelfId,
    bool clearCanRemoveSelfId = false,
    bool? canInviteTo,
    bool? bookmarked,
    int? bookmarkId,
    bool clearBookmarkId = false,
    String? bookmarkName,
    DateTime? bookmarkReminderAt,
    bool clearBookmarkName = false,
    bool clearBookmarkReminderAt = false,
    List<AcceptedAnswer>? acceptedAnswers,
    List<PendingPost>? pendingPosts,
    List<Topic>? suggestedTopics,
    List<Topic>? relatedTopics,
    List<Topic>? relatedMessages,
  }) {
    return TopicDetail(
      id: id ?? this.id,
      title: title ?? this.title,
      slug: slug ?? this.slug,
      postsCount: postsCount ?? this.postsCount,
      postStream: postStream ?? this.postStream,
      categoryId: categoryId ?? this.categoryId,
      closed: closed ?? this.closed,
      archived: archived ?? this.archived,
      tags: tags ?? this.tags,
      views: views ?? this.views,
      likeCount: likeCount ?? this.likeCount,
      createdAt: createdAt ?? this.createdAt,
      visible: visible ?? this.visible,
      lastReadPostNumber: lastReadPostNumber ?? this.lastReadPostNumber,
      lastReadPostId: lastReadPostId ?? this.lastReadPostId,
      timelineLookup: timelineLookup ?? this.timelineLookup,
      highestPostNumber: highestPostNumber ?? this.highestPostNumber,
      messageBusLastId: messageBusLastId ?? this.messageBusLastId,
      slowModeSeconds: slowModeSeconds ?? this.slowModeSeconds,
      topicTimer: clearTopicTimer ? null : (topicTimer ?? this.topicTimer),
      visibilityReasonId: visibilityReasonId ?? this.visibilityReasonId,
      isWarning: isWarning ?? this.isWarning,
      queuedPostsCount: queuedPostsCount ?? this.queuedPostsCount,
      wordCount: wordCount ?? this.wordCount,
      participantCount: participantCount ?? this.participantCount,
      participants: participants ?? this.participants,
      links: links ?? this.links,
      canVote: canVote ?? this.canVote,
      voteCount: voteCount ?? this.voteCount,
      userVoted: userVoted ?? this.userVoted,
      sharedIssueVisible: sharedIssueVisible ?? this.sharedIssueVisible,
      canCreateSharedIssue: canCreateSharedIssue ?? this.canCreateSharedIssue,
      sharedIssueCount: sharedIssueCount ?? this.sharedIssueCount,
      userCreatedSharedIssue:
          userCreatedSharedIssue ?? this.userCreatedSharedIssue,
      createdBy: createdBy ?? this.createdBy,
      summarizable: summarizable ?? this.summarizable,
      hasCachedSummary: hasCachedSummary ?? this.hasCachedSummary,
      hasSummary: hasSummary ?? this.hasSummary,
      notificationLevel: notificationLevel ?? this.notificationLevel,
      archetype: archetype ?? this.archetype,
      pmWithNonHumanUser: pmWithNonHumanUser ?? this.pmWithNonHumanUser,
      isPostVoting: isPostVoting ?? this.isPostVoting,
      canEdit: canEdit ?? this.canEdit,
      canCreatePost: canCreatePost ?? this.canCreatePost,
      messageArchived: messageArchived ?? this.messageArchived,
      allowedUsers: allowedUsers ?? this.allowedUsers,
      allowedGroups: allowedGroups ?? this.allowedGroups,
      canRemoveAllowedUsers:
          canRemoveAllowedUsers ?? this.canRemoveAllowedUsers,
      canRemoveSelfId: clearCanRemoveSelfId
          ? null
          : (canRemoveSelfId ?? this.canRemoveSelfId),
      canInviteTo: canInviteTo ?? this.canInviteTo,
      bookmarked: bookmarked ?? this.bookmarked,
      bookmarkId: clearBookmarkId ? null : (bookmarkId ?? this.bookmarkId),
      bookmarkName: clearBookmarkName
          ? null
          : (bookmarkName ?? this.bookmarkName),
      bookmarkReminderAt: clearBookmarkReminderAt
          ? null
          : (bookmarkReminderAt ?? this.bookmarkReminderAt),
      acceptedAnswers: acceptedAnswers ?? this.acceptedAnswers,
      pendingPosts: pendingPosts ?? this.pendingPosts,
      suggestedTopics: suggestedTopics ?? this.suggestedTopics,
      relatedTopics: relatedTopics ?? this.relatedTopics,
      relatedMessages: relatedMessages ?? this.relatedMessages,
      // 指定字段不提供 copyWith 覆写(始终透传旧值):指定/取消指定后
      // 一律整页重拉(assign_sheet _refetch),本地不拼状态。
      assignedToUser: assignedToUser,
      assignedToGroupName: assignedToGroupName,
      assignmentNote: assignmentNote,
      assignmentStatus: assignmentStatus,
      indirectlyAssignedTo: indirectlyAssignedTo,
      // 插件扩展字段只有整页重拉才会变,本地局部更新一律透传旧值
      pluginExtras: pluginExtras,
    );
  }
}

/// 帖子级指定信息(discourse-assign 插件,`indirectly_assigned_to`)。
class PostAssignmentInfo {
  final int postId;
  final int? postNumber;
  final TopicUser? assignedToUser;
  final String? assignedToGroupName;
  final String? note;
  final String? status;

  const PostAssignmentInfo({
    required this.postId,
    this.postNumber,
    this.assignedToUser,
    this.assignedToGroupName,
    this.note,
    this.status,
  });

  String get displayName =>
      assignedToUser?.displayName ?? assignedToGroupName ?? '';
}

/// 话题 AI 摘要
class TopicSummary {
  final String summarizedText;
  final String? algorithm;
  final bool outdated;
  final bool canRegenerate;
  final int newPostsSinceSummary;
  final DateTime? updatedAt;
  final bool isStreaming;

  TopicSummary({
    required this.summarizedText,
    this.algorithm,
    required this.outdated,
    required this.canRegenerate,
    required this.newPostsSinceSummary,
    this.updatedAt,
    this.isStreaming = false,
  });

  factory TopicSummary.fromJson(Map<String, dynamic> json) {
    return TopicSummary(
      summarizedText: json['summarized_text'] as String? ?? '',
      algorithm: json['algorithm'] as String?,
      outdated: json['outdated'] as bool? ?? false,
      canRegenerate: json['can_regenerate'] as bool? ?? false,
      newPostsSinceSummary: json['new_posts_since_summary'] as int? ?? 0,
      updatedAt: TimeUtils.parseUtcTime(json['updated_at'] as String?),
      isStreaming: json['done'] == false,
    );
  }
}

/// 将 `/u/{username}/bookmarks.json` 接口里 `user_bookmark_list.bookmarks` 数组
/// 中的单条原始 JSON 规范化为 [Topic.fromJson] 可接受的 topic-like map。
///
/// 抽离自 [TopicListResponse.fromJson]，供 [BookmarksRepository] / 对账层直接
/// 使用：它们既要 [Topic] 实例显示，也要拿到包含书签 `updated_at` 的 normalized
/// map 作为本地缓存 payload。[userMap] 会被就地写入新发现的用户。
Map<String, dynamic> normalizeBookmarkListEntry(
  Map<String, dynamic> raw, {
  required Map<int, TopicUser> userMap,
}) {
  final map = Map<String, dynamic>.from(raw);

  // 提取书签元数据（必须在 id 被覆盖前取原始书签 ID）
  map['_bookmark_id'] = map['id'];

  // 保留书签自身 updated_at，供本地缓存对账使用（书签 name / reminder 改动会变）。
  if (map['updated_at'] != null) {
    map['_bookmark_updated_at'] = map['updated_at'];
  }

  // 书签对象中的 id 是书签 ID，topic_id 才是主题 ID
  if (map.containsKey('topic_id')) {
    map['id'] = map['topic_id'];
  }
  final bmName = normalizeBookmarkName(map['name'] as String?);
  if (bmName != null) {
    map['_bookmark_name'] = bmName;
  }
  if (map['reminder_at'] != null) {
    map['_bookmark_reminder_at'] = map['reminder_at'];
  }
  if (map['bookmarkable_type'] != null) {
    map['_bookmarkable_type'] = map['bookmarkable_type'];
  }
  if (map['bookmarkable_url'] != null) {
    map['_bookmarkable_url'] = map['bookmarkable_url'];
  }
  // chat 书签没有 topic_id,fancy_title 是频道名;excerpt 已是 cooked 摘要
  // 服务端 polymorphic_name 映射后是 'ChatMessage'(无冒号,
  // chat/message.rb polymorphic_class_mapping),不是 Ruby 类名 Chat::Message
  if (map['bookmarkable_type'] == 'ChatMessage' && map['title'] == null) {
    map['title'] = map['fancy_title'];
  }

  // 帖子书签：保留 linked_post_number 供跳转使用
  if (map['bookmarkable_type'] == 'Post') {
    final linkedPostNumber = map['linked_post_number'] as int?;
    if (linkedPostNumber != null) {
      map['_bookmarked_post_number'] = linkedPostNumber;
    }
  }

  // 映射关键字段以适配 TopicCard 显示
  // 1. 使用 highest_post_number 作为 posts_count
  if (map.containsKey('highest_post_number')) {
    map['posts_count'] = map['highest_post_number'];
    map['reply_count'] = (map['highest_post_number'] as int) - 1;
  }

  // 2. 使用 bumped_at 作为 last_posted_at
  if (map.containsKey('bumped_at') && !map.containsKey('last_posted_at')) {
    map['last_posted_at'] = map['bumped_at'];
  }

  // 3. 将 user 转换为 posters 数组格式（用于头像叠放）
  if (map.containsKey('user') && map['user'] != null) {
    final user = map['user'] as Map<String, dynamic>;
    final userId = user['id'] as int;

    // 添加 user 到 userMap（如果不存在）
    if (!userMap.containsKey(userId)) {
      userMap[userId] = TopicUser.fromJson(user);
    }

    // 创建 posters 数组，嵌入用户头像/昵称字段，确保从本地缓存反序列化
    // 时也能还原 avatar（此时没有 userMap）。
    map['posters'] = [
      {
        'user_id': userId,
        'description': 'Original Poster',
        'extras': 'latest',
        if (user.containsKey('avatar_template'))
          '_avatar_template': user['avatar_template'],
        if (user.containsKey('animated_avatar'))
          '_animated_avatar': user['animated_avatar'],
        if (user.containsKey('username')) '_username': user['username'],
        if (user.containsKey('name')) '_name': user['name'],
      },
    ];

    // 设置 last_poster_username
    if (user.containsKey('username')) {
      map['last_poster_username'] = user['username'];
    }
  }

  // 4. 如果没有 like_count，设置为 0（书签数据中可能没有这个字段）
  if (!map.containsKey('like_count')) {
    map['like_count'] = 0;
  }

  // 5. 如果没有 views，设置为 0
  if (!map.containsKey('views')) {
    map['views'] = 0;
  }

  return map;
}

/// 帖子列表响应
class TopicListResponse {
  final List<Topic> topics;
  final String? moreTopicsUrl;

  final List<Tag> tags;

  TopicListResponse({required this.topics, this.moreTopicsUrl, this.tags = const []});

  factory TopicListResponse.fromJson(Map<String, dynamic> json) {
    // Parse users map
    final usersJson = json['users'] as List<dynamic>? ?? [];
    final userMap = {
      for (var u in usersJson)
        (u['id'] as int): TopicUser.fromJson(u as Map<String, dynamic>),
    };

    final topicList = json['topic_list'] as Map<String, dynamic>?;
    List<dynamic> topicsJson = [];
    String? moreTopicsUrl;

    if (topicList != null) {
      topicsJson = topicList['topics'] as List<dynamic>? ?? [];
      moreTopicsUrl = topicList['more_topics_url'] as String?;
    } else if (json.containsKey('user_bookmark_list')) {
      // 处理 /u/{username}/bookmarks.json 格式
      final userBookmarkList =
          json['user_bookmark_list'] as Map<String, dynamic>?;
      if (userBookmarkList != null) {
        final bookmarks = userBookmarkList['bookmarks'] as List<dynamic>? ?? [];
        moreTopicsUrl = userBookmarkList['more_bookmarks_url'] as String?;
        topicsJson = bookmarks
            .map(
              (b) => normalizeBookmarkListEntry(
                Map<String, dynamic>.from(b as Map),
                userMap: userMap,
              ),
            )
            .toList();
      }
    } else if (json.containsKey('bookmarks')) {
      // 处理 /bookmarks.json 格式
      final bookmarks = json['bookmarks'] as List<dynamic>? ?? [];
      topicsJson = bookmarks.map((b) {
        final map = Map<String, dynamic>.from(b as Map);
        // 书签对象中的 id 是书签 ID，topic_id 才是主题 ID
        // 为了兼容 Topic.fromJson，我们将 topic_id 赋给 id
        if (map.containsKey('topic_id')) {
          map['id'] = map['topic_id'];
        }
        return map;
      }).toList();
    }

    return TopicListResponse(
      topics: topicsJson
          .map(
            (t) => Topic.fromJson(t as Map<String, dynamic>, userMap: userMap),
          )
          .toList(),
      moreTopicsUrl: moreTopicsUrl,
      tags: (topicList?['tags'] as List? ?? const []).map(Tag.fromJson).toList(),
    );
  }
}

/// 举报类型
class FlagType {
  final int id;
  final String nameKey;
  final String name;
  final String description;
  final String? shortDescription;
  final bool isFlag;
  final bool requireMessage;
  final bool enabled;
  final int position;
  final List<String> appliesTo;

  const FlagType({
    required this.id,
    required this.nameKey,
    required this.name,
    required this.description,
    this.shortDescription,
    required this.isFlag,
    this.requireMessage = false,
    this.enabled = true,
    this.position = 0,
    this.appliesTo = const ['Post', 'Chat::Message'],
  });

  factory FlagType.fromJson(Map<String, dynamic> json) {
    return FlagType(
      id: json['id'] as int,
      nameKey: json['name_key'] as String? ?? '',
      name: json['name'] as String? ?? '',
      description: json['description'] as String? ?? '',
      shortDescription: json['short_description'] as String?,
      isFlag: json['is_flag'] as bool? ?? false,
      requireMessage: json['require_message'] as bool? ?? false,
      enabled: json['enabled'] as bool? ?? true,
      position: json['position'] as int? ?? 0,
      appliesTo:
          (json['applies_to'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const ['Post', 'Chat::Message'],
    );
  }

  /// 是否适用于帖子
  bool get appliesToPost => appliesTo.contains('Post');

  /// 默认的举报类型列表（作为后备）
  static List<FlagType> get defaultTypes => [
    FlagType(
      id: 3,
      nameKey: 'off_topic',
      name: S.current.topic_flagOffTopic,
      description: S.current.topic_flagOffTopicDesc,
      isFlag: true,
      position: 1,
    ),
    FlagType(
      id: 4,
      nameKey: 'inappropriate',
      name: S.current.topic_flagInappropriate,
      description: S.current.topic_flagInappropriateDesc,
      isFlag: true,
      position: 2,
    ),
    FlagType(
      id: 8,
      nameKey: 'spam',
      name: S.current.topic_flagSpam,
      description: S.current.topic_flagSpamDesc,
      isFlag: true,
      position: 3,
    ),
    FlagType(
      id: 7,
      nameKey: 'notify_moderators',
      name: S.current.topic_flagOther,
      description: S.current.topic_flagOtherDesc,
      isFlag: true,
      requireMessage: true,
      position: 4,
    ),
  ];
}
