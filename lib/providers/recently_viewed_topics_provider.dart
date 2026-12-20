import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/topic.dart';
import 'core_providers.dart';
import 'theme_provider.dart';

final browsingAccount = currentUserProvider.select((value) {
  final user = value.value;
  return user == null ? null : (id: user.id, username: user.username);
});

/// 搜索空态只使用本机实际打开的话题，与服务端的浏览历史相互独立。
final recentlyViewedTopicsProvider =
    NotifierProvider<RecentlyViewedTopicsNotifier, List<Topic>>(
      RecentlyViewedTopicsNotifier.new,
    );

class RecentlyViewedTopicsNotifier extends Notifier<List<Topic>> {
  static const _key = 'recently_viewed_topics_v1';
  // 屏蔽作者后，仍可从稍早的记录中补足三条。
  static const _limit = 10;
  final _entries = <Map<String, dynamic>>[];
  ({int id, String username})? _owner;

  @override
  List<Topic> build() {
    final account = ref.watch(browsingAccount);
    _owner = account;
    _entries.clear();
    if (account == null) return const [];
    final prefs = ref.watch(sharedPreferencesProvider);
    try {
      final raw = prefs.getString(_key);
      if (raw == null) return const [];
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['userId'] != account.id ||
          data['username'] != account.username) {
        return const [];
      }
      _entries.addAll(
        (data['topics'] as List).cast<Map<String, dynamic>>().take(_limit),
      );
      return _topics();
    } catch (_) {
      // 本地缓存损坏不应影响搜索，下次浏览会覆盖。
      _entries.clear();
      return const [];
    }
  }

  List<Topic> _topics() => _entries.map(Topic.fromJson).toList(growable: false);

  /// 返回本次浏览的楼层更新入口。旧页面退出时不能覆盖同一话题的新访问。
  void Function(int)? record(TopicDetail detail, {int? postNumber}) {
    if (_owner == null || ref.read(browsingAccount) != _owner) return null;
    if (detail.isPrivateMessage ||
        !detail.visible ||
        detail.pluginExtras['deleted_at'] != null) {
      remove(detail.id);
      return null;
    }
    final entry = _snapshot(detail, postNumber);
    _entries.removeWhere((item) => item['id'] == detail.id);
    _entries.insert(0, entry);
    if (_entries.length > _limit) _entries.removeLast();
    _publish();

    final scope = ref;
    return (position) {
      if (!scope.mounted ||
          !_entries.contains(entry) ||
          position < 1 ||
          entry['last_read_post_number'] == position) {
        return;
      }
      entry['last_read_post_number'] = position;
      _publish();
    };
  }

  void remove(int id) {
    final length = _entries.length;
    _entries.removeWhere((item) => item['id'] == id);
    if (_entries.length != length) _publish();
  }

  Future<void> clearCache() {
    _entries.clear();
    state = const [];
    return _save();
  }

  void _publish() {
    state = _topics();
    unawaited(_save());
  }

  Future<void> _save() async {
    final prefs = ref.read(sharedPreferencesProvider);
    final user = _owner;
    try {
      if (_entries.isEmpty || user == null) {
        await prefs.remove(_key);
      } else {
        await prefs.setString(
          _key,
          jsonEncode({
            'userId': user.id,
            'username': user.username,
            'topics': _entries,
          }),
        );
      }
    } catch (_) {
      // 写入失败时，本次会话仍能使用内存中的记录。
    }
  }

  // 只保存普通话题卡片需要的字段，不保存帖子正文、回复或插件原始数据。
  Map<String, dynamic> _snapshot(TopicDetail detail, int? postNumber) {
    final author = detail.createdBy;
    final first = detail.postStream.posts.firstOrNull;
    final op = first?.postNumber == 1 ? first : null;
    final extra = detail.pluginExtras;
    final createdAt = detail.createdAt?.toUtc().toIso8601String();
    final replyCount = extra['reply_count'];
    final lastPostedAt = extra['last_posted_at'];
    return {
      'id': detail.id,
      'title': detail.title,
      'slug': detail.slug,
      'category_id': detail.categoryId,
      'posts_count': detail.postsCount,
      'reply_count': replyCount is int
          ? replyCount
          : (detail.postsCount - 1).clamp(0, detail.postsCount),
      'views': detail.views,
      'like_count': detail.likeCount,
      'created_at': createdAt,
      'last_posted_at': lastPostedAt is String ? lastPostedAt : createdAt,
      'last_read_post_number': postNumber ?? detail.lastReadPostNumber,
      'highest_post_number': detail.highestPostNumber,
      'closed': detail.closed,
      'archived': detail.archived,
      'has_accepted_answer': detail.hasAcceptedAnswer,
      'can_have_answer': extra['can_have_answer'] == true,
      'is_post_voting': detail.isPostVoting,
      'tags': [
        for (final tag in detail.tags ?? const <Tag>[])
          {'id': tag.id, 'name': tag.name, 'slug': tag.slug},
      ],
      if (author != null || op != null)
        'posters': [
          {
            'user': {
              'id': author?.id ?? op?.userId ?? 0,
              'username': author?.username ?? op?.username,
              'name': author?.name ?? op?.name,
              'avatar_template': author?.avatarTemplate ?? op?.avatarTemplate,
              'animated_avatar': author?.animatedAvatar ?? op?.animatedAvatar,
            },
          },
        ],
    };
  }
}
