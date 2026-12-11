import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../constants.dart';
import '../l10n/s.dart';
import '../models/topic.dart';
import '../models/mention_user.dart';
import '../models/pending_post.dart';
import '../models/user.dart';
import '../modules/mini_apps/mini_app_providers.dart';
import '../modules/mini_apps/mini_app_url.dart';
import '../plugins/plugins.dart';
import '../services/preloaded_data_service.dart';
import 'bookmark_sync_controller.dart';
import 'core_providers.dart';
import 'message_bus/models.dart';
import 'selected_topic_provider.dart';
import 'topic_session_provider.dart';

part 'topic_detail/_loading_methods.dart';
part 'topic_detail/_filter_methods.dart';
part 'topic_detail/_post_updates.dart';
part 'topic_detail/_gap_methods.dart';

/// 话题详情参数
/// 使用 instanceId 确保每次打开页面都是独立的 provider 实例
/// 解决：打开话题 -> 点击用户 -> 再进入同一话题时应该是新的页面状态
class TopicDetailParams {
  final int topicId;
  final int? postNumber;
  /// 唯一实例 ID，确保每次打开页面都创建新的 provider 实例
  /// 默认为空字符串，用于 MessageBus 等不需要精确匹配的场景
  final String instanceId;

  const TopicDetailParams(this.topicId, {this.postNumber, this.instanceId = ''});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TopicDetailParams &&
          topicId == other.topicId &&
          instanceId == other.instanceId;

  @override
  int get hashCode => Object.hash(topicId, instanceId);
}

/// 话题详情 Notifier (支持双向加载)
class TopicDetailNotifier extends AsyncNotifier<TopicDetail> {
  TopicDetailNotifier(this.arg);
  final TopicDetailParams arg;
  static const postPageSize = 20;
  int _postWindowRevision = 0;
  int _buildGeneration = 0;

  bool _isCurrentWindow(int revision) =>
      ref.mounted && revision == _postWindowRevision;

  /// 活跃实例注册表:topicId → 该话题当前存活的 provider 参数(后注册在后)。
  ///
  /// 页面实例的 params 携带 UUID instanceId,深层组件(帖脚的 boost/
  /// reaction 本地操作落地)只知道 topicId —— 直接 new 一个空 instanceId
  /// 的 params 与页面实例不相等,只会凭空创建并 fetch 一个孤儿实例,
  /// 更新永远落不到在显示的那份数据上。经注册表找回真实实例。
  static final Map<int, List<TopicDetailParams>> _activeParams = {};

  /// 该话题最近激活的 provider 参数(同话题叠开多页时取最上层);无活跃
  /// 实例(如个人页等无话题上下文)返回 null,调用方自行跳过同步。
  static TopicDetailParams? activeParamsFor(int topicId) =>
      _activeParams[topicId]?.lastOrNull;

  bool _hasMoreAfter = true;
  bool _hasMoreBefore = true;

  /// 分页状态改由 ValueNotifier 驱动:加载指示器/重试按钮由列表内
  /// ValueListenableBuilder 就地切换,分页起止不再发射
  /// AsyncLoading.copyWithPrevious(那会触发整页 rebuild,滚动中掉帧)。
  final ValueNotifier<bool> loadingPreviousListenable = ValueNotifier(false);
  final ValueNotifier<bool> loadingMoreListenable = ValueNotifier(false);
  final ValueNotifier<bool> loadMoreFailedListenable = ValueNotifier(false);
  final ValueNotifier<bool> loadPreviousFailedListenable = ValueNotifier(false);

  // 私有 getter/setter 对:既有赋值点(_isLoadingMore = true 等)零改动。
  bool get _isLoadingPrevious => loadingPreviousListenable.value;
  set _isLoadingPrevious(bool v) => loadingPreviousListenable.value = v;
  bool get _isLoadingMore => loadingMoreListenable.value;
  set _isLoadingMore(bool v) => loadingMoreListenable.value = v;
  bool get _isLoadMoreFailed => loadMoreFailedListenable.value;
  set _isLoadMoreFailed(bool v) => loadMoreFailedListenable.value = v;
  bool get _isLoadPreviousFailed => loadPreviousFailedListenable.value;
  set _isLoadPreviousFailed(bool v) => loadPreviousFailedListenable.value = v;

  /// 按当前话题保留页尾列表，供未携带推荐数据的筛选或跳楼响应复用。
  List<Topic> _cachedSuggestedTopics = const [];
  List<Topic> _cachedRelatedTopics = const [];
  List<Topic>? _cachedRelatedMessages;

  String? _filter;  // 当前过滤模式（如 'summary' 表示热门回复）
  String? _usernameFilter;  // 当前用户名过滤（如只看题主）
  bool _filterTopLevelReplies = false;  // 只看顶层回复
  /// 待加载的新帖子 ID 队列（对齐 Discourse _newPostsInStream）
  final List<int> _pendingNewPostIds = [];
  /// 详情处于 loading 期间收到的新帖 ID，待新 state 落地后回放
  final List<int> _deferredCreatedPostIds = [];
  bool _isLoadingNewPosts = false;

  bool get hasMoreAfter => _hasMoreAfter;
  bool get hasMoreBefore => _hasMoreBefore;
  bool get isLoadingPrevious => _isLoadingPrevious;
  bool get isLoadingMore => _isLoadingMore;
  bool get isLoadMoreFailed => _isLoadMoreFailed;
  bool get isLoadPreviousFailed => _isLoadPreviousFailed;
  bool get isSummaryMode => _filter == 'summary';
  bool get isActivityMode => _filter == 'activity';
  bool get isAuthorOnlyMode => _usernameFilter != null;
  /// 当前按用户过滤的用户名(null = 未启用)。isAuthorOnlyMode 历史上
  /// 只用于楼主,现已泛化为任意参与者,靠这个字段区分过滤对象。
  String? get usernameFilter => _usernameFilter;
  bool get isTopLevelMode => _filterTopLevelReplies;
  bool get _isFilteredMode => _filter != null || _usernameFilter != null || _filterTopLevelReplies;

  /// 记录已扫描过小程序嵌入的帖子内容签名，避免重复扫描 cooked HTML。
  final Map<int, int> _miniAppScanSignatures = {};

  /// 根据 posts 和 stream 统一计算边界状态
  ///
  /// 所有需要更新 hasMoreBefore/hasMoreAfter 的地方都应该调用此方法，
  /// 确保判断逻辑的一致性。
  void _updateBoundaryState(List<Post> posts, List<int> stream) {
    _prefetchMiniAppEmbeds(posts);
    if (posts.isEmpty || stream.isEmpty) {
      _hasMoreBefore = false;
      _hasMoreAfter = false;
      return;
    }

    final firstPostId = posts.first.id;
    final firstIndex = stream.indexOf(firstPostId);
    _hasMoreBefore = firstIndex > 0;

    final lastPostId = posts.last.id;
    final lastIndex = stream.indexOf(lastPostId);
    _hasMoreAfter = lastIndex != -1 && lastIndex < stream.length - 1;
  }

  /// 对新落地帖子中包含的小程序嵌入提前后台预取详情，减少滑到卡片时的加载等待。
  void _prefetchMiniAppEmbeds(List<Post> posts) {
    if (!ref.mounted || posts.isEmpty) return;
    final ids = <String>[];
    for (final post in posts) {
      final cooked = post.cooked;
      final sig = Object.hash(cooked.length, cooked.hashCode);
      if (_miniAppScanSignatures[post.id] == sig) continue;
      _miniAppScanSignatures[post.id] = sig;
      final found = MiniAppUrl.extractEmbedIds(cooked, AppConstants.baseUrl);
      if (found.isNotEmpty) {
        ids.addAll(found);
      }
    }
    if (ids.isEmpty) return;
    scheduleMicrotask(() {
      if (!ref.mounted) return;
      ref.read(miniAppDetailsPrefetcherProvider).prefetch(ids);
    });
  }

  /// 用缓存补齐详情里的推荐话题(新响应带了就刷新缓存,没带就回填)
  TopicDetail _withSuggestedCache(TopicDetail detail) {
    if (detail.suggestedTopics.isNotEmpty) {
      _cachedSuggestedTopics = detail.suggestedTopics;
    }
    if (detail.relatedTopics.isNotEmpty) {
      _cachedRelatedTopics = detail.relatedTopics;
    }
    if (detail.relatedMessages != null || !detail.isPrivateMessage) {
      _cachedRelatedMessages = detail.relatedMessages;
    }
    final needSuggested =
        detail.suggestedTopics.isEmpty && _cachedSuggestedTopics.isNotEmpty;
    final needRelated =
        detail.relatedTopics.isEmpty && _cachedRelatedTopics.isNotEmpty;
    final needMessages =
        detail.relatedMessages == null && _cachedRelatedMessages != null;
    if (!needSuggested && !needRelated && !needMessages) return detail;
    return detail.copyWith(
      suggestedTopics: needSuggested ? _cachedSuggestedTopics : null,
      relatedTopics: needRelated ? _cachedRelatedTopics : null,
      relatedMessages: _cachedRelatedMessages,
    );
  }

  /// 更新单个帖子的辅助方法
  void _updatePostById(int postId, Post Function(Post) updater) {
    final currentDetail = state.value;
    if (currentDetail == null) return;

    final currentPosts = currentDetail.postStream.posts;
    final index = currentPosts.indexWhere((p) => p.id == postId);
    if (index == -1) return;

    final oldPost = currentPosts[index];
    final newPost = updater(oldPost);

    // 数据没变则跳过，避免触发不必要的 rebuild
    if (oldPost == newPost) return;

    final newPosts = [...currentPosts];
    newPosts[index] = newPost;

    state = AsyncValue.data(currentDetail.copyWith(
      postStream: PostStream(posts: newPosts, stream: currentDetail.postStream.stream, gaps: currentDetail.postStream.gaps),
    ));
  }

  /// 将成员移出当前私信，并同步会话成员名单。
  Future<void> removePrivateMessageParticipant(TopicUser participant) async {
    final currentDetail = state.value;
    if (currentDetail == null || !currentDetail.isPrivateMessage) return;

    final service = ref.read(discourseServiceProvider);
    await service.removePrivateMessageParticipant(
      currentDetail.id,
      participant.username,
    );

    // 请求期间可能收到新回复或其他 MessageBus 更新，必须基于
    // 最新 detail 删成员，否则会用请求前的快照把新状态整体覆盖掉。
    final latestDetail = state.value;
    if (latestDetail == null || latestDetail.id != currentDetail.id) return;

    state = AsyncValue.data(
      latestDetail.copyWith(
        allowedUsers: latestDetail.allowedUsers
            .where((user) => user.id != participant.id)
            .toList(growable: false),
        clearCanRemoveSelfId: latestDetail.canRemoveSelfId == participant.id,
      ),
    );
  }

  /// 将群组移出当前私信，并同步成员面板。
  Future<void> removePrivateMessageGroup(TopicGroup group) async {
    final currentDetail = state.value;
    if (currentDetail == null || !currentDetail.isPrivateMessage) return;

    final service = ref.read(discourseServiceProvider);
    await service.removePrivateMessageGroup(currentDetail.id, group.name);

    final latestDetail = state.value;
    if (latestDetail == null || latestDetail.id != currentDetail.id) return;

    state = AsyncValue.data(
      latestDetail.copyWith(
        allowedGroups: latestDetail.allowedGroups
            .where((item) => item.name != group.name)
            .toList(growable: false),
      ),
    );
  }

  /// 按收件人类型逐项邀请，每次成功立即并入当前名单。
  Future<void> invitePrivateMessageRecipient(MentionItem recipient) async {
    final detail = state.requireValue;
    if (!detail.isPrivateMessage || !detail.canInviteTo) {
      throw StateError('当前会话不可邀请成员');
    }
    final service = ref.read(discourseServiceProvider);
    final group = recipient.group;
    if (group != null) {
      bool hasGroup(TopicDetail value) => value.allowedGroups.any(
        (item) => item.name.toLowerCase() == group.name.toLowerCase(),
      );
      if (hasGroup(detail)) return;
      await service.invitePrivateMessageGroup(detail.id, group.name);
      if (!ref.mounted) return;
      final latest = state.value;
      if (latest == null || latest.id != detail.id || hasGroup(latest)) return;
      state = AsyncData(
        latest.copyWith(allowedGroups: [
          ...latest.allowedGroups,
          TopicGroup(name: group.name, fullName: group.fullName),
        ]),
      );
      return;
    }

    final candidate = recipient.user!;
    bool hasUser(TopicDetail value) => value.allowedUsers.any(
      (user) => user.username.toLowerCase() == candidate.username.toLowerCase(),
    );
    if (hasUser(detail)) return;
    final invited = await service.invitePrivateMessageUser(
      detail.id,
      candidate.username,
    );
    if (!ref.mounted) return;
    final latest = state.value;
    if (latest == null || latest.id != detail.id || hasUser(latest)) return;
    // 兼容只回成功状态的站点，搜索命中的用户也携带身份信息。
    final candidateId = candidate.id;
    final user = invited ??
        (candidateId == null
            ? null
            : TopicUser(
                id: candidateId,
                username: candidate.username,
                name: candidate.name,
                avatarTemplate: candidate.avatarTemplate ?? '',
              ));
    if (user != null) {
      state = AsyncData(
        latest.copyWith(allowedUsers: [...latest.allowedUsers, user]),
      );
    }
  }

  /// 归档 / 取消归档当前私信，并把 `message_archived` 同步进 detail。
  ///
  /// 返回操作后的归档态。调用方据此决定是留在页面还是退回私信列表。
  Future<bool> toggleArchivePrivateMessage() async {
    final currentDetail = state.value;
    if (currentDetail == null || !currentDetail.isPrivateMessage) {
      return false;
    }

    final service = ref.read(discourseServiceProvider);
    final archive = !currentDetail.messageArchived;
    if (archive) {
      await service.archivePrivateMessage(currentDetail.id);
    } else {
      await service.movePrivateMessageToInbox(currentDetail.id);
    }

    // 同 removePrivateMessageParticipant:请求期间可能有别的更新落到 state。
    final latestDetail = state.value;
    if (latestDetail == null || latestDetail.id != currentDetail.id) {
      return archive;
    }

    state = AsyncValue.data(latestDetail.copyWith(messageArchived: archive));
    return archive;
  }

  /// MessageBus 的 archived / move_to_inbox 通知（在别的端归档时会收到）
  /// 落到 detail 上，让菜单里的双态入口跟着翻。
  void applyMessageArchived(bool archived) {
    final currentDetail = state.value;
    if (currentDetail == null ||
        !currentDetail.isPrivateMessage ||
        currentDetail.messageArchived == archived) {
      return;
    }
    state = AsyncValue.data(currentDetail.copyWith(messageArchived: archived));
  }

  @override
  Future<TopicDetail> build() async {
    debugPrint('[TopicDetailNotifier] build called with topicId=${arg.topicId}, postNumber=${arg.postNumber}');
    final generation = ++_buildGeneration;
    var disposed = false;

    // 随当前话题详情实例（含 30s 宽限期）保活对应滚动位置与会话态：
    // 平行视界挪槽或短时退栈返回不丢状态，详情彻底销毁后自动释放。
    if (arg.instanceId.isNotEmpty) {
      ref.listen<int?>(
        detailScrollPositionProvider((
          topicId: arg.topicId,
          instanceId: arg.instanceId,
        )),
        (_, _) {},
      );
    }
    ref.listen<TopicSessionState>(
      topicSessionProvider(arg.topicId),
      (_, _) {},
    );

    // 注册活跃实例(见 _activeParams);autoDispose 时反注册。
    // build 重跑(refresh)会重复进入,先去重再追加保持"最近激活在尾"。
    final registered = _activeParams.putIfAbsent(arg.topicId, () => []);
    registered.remove(arg);
    registered.add(arg);
    ref.onDispose(() {
      disposed = true;
      if (_buildGeneration == generation) {
        _buildGeneration++;
      }
      final list = _activeParams[arg.topicId];
      if (list == null) return;
      list.remove(arg);
      if (list.isEmpty) {
        _activeParams.remove(arg.topicId);
        // 该话题已无存活实例，同步丢弃插件扩展字段缓存
        TopicPluginData.forget(arg.topicId);
      }
    });

    // 保持存活，防止布局切换的短暂间隙被 autoDispose 清理
    // 使用 onCancel/onResume 模式：最后一个 watcher 移除后才开始倒计时
    final link = ref.keepAlive();
    Timer? disposeTimer;
    ref.onCancel(() {
      // 最后一个 watcher 移除后，延迟 30 秒再允许 dispose
      disposeTimer = Timer(const Duration(seconds: 30), link.close);
    });
    ref.onResume(() {
      // 新的 watcher 出现，取消清理定时器
      disposeTimer?.cancel();
    });
    ref.onDispose(() {
      disposeTimer?.cancel();
    });

    _hasMoreAfter = true;
    _hasMoreBefore = true;
    _isLoadMoreFailed = false;
    _isLoadPreviousFailed = false;
    _miniAppScanSignatures.clear();
    final service = ref.read(discourseServiceProvider);
    final detail = await service.getTopicDetail(arg.topicId, postNumber: arg.postNumber, trackVisit: true);
    if (disposed || !ref.mounted || generation != _buildGeneration) {
      return detail;
    }

    _updateBoundaryState(detail.postStream.posts, detail.postStream.stream);

    // 记录话题级插件扩展字段，供分散在深层组件里的回复入口按 topicId 取用
    // （如 linux.do 回复扣积分的 reply_cost）
    TopicPluginData.put(arg.topicId, detail.pluginExtras);

    if (_deferredCreatedPostIds.isNotEmpty) {
      // build 返回后 state 才会切到 AsyncData，在微任务边界回放加载期暂存的新帖
      scheduleMicrotask(() {
        if (!disposed && ref.mounted && generation == _buildGeneration) {
          _drainDeferredCreatedPosts();
        }
      });
    }

    return _withSuggestedCache(detail);
  }

  /// 回放加载期暂存的新帖 ID（已在最新 stream 内的会被幂等过滤）
  void _drainDeferredCreatedPosts() {
    if (_deferredCreatedPostIds.isEmpty) return;
    if (state.isLoading || state.value == null) return;
    final buffered = List<int>.of(_deferredCreatedPostIds);
    _deferredCreatedPostIds.clear();
    for (final postId in buffered) {
      onNewPostCreated(postId);
    }
  }
}

final topicDetailProvider = AsyncNotifierProvider.family.autoDispose<TopicDetailNotifier, TopicDetail, TopicDetailParams>(
  TopicDetailNotifier.new,
);

/// 话题内「只看某用户」请求(用户卡片/头像长按菜单发起,话题详情页消费)。
///
/// 发起方是深层弹层组件,不持有页面 State,没法直接调页面的过滤 action
/// (那里除了改 notifier 还要做整套 UI 复位:退出嵌套视图/跳 1 楼/切换
/// spinner)。经此桥广播,由当前活跃的详情页实例 ref.listen 消费。
/// [username] 为 null 表示取消过滤;[seq] 单调递增,保证连续两次相同
/// 请求也能触发 listener。
class TopicUserFilterRequest {
  final int seq;
  final int topicId;
  final String? username;

  const TopicUserFilterRequest({
    required this.seq,
    required this.topicId,
    this.username,
  });
}

class TopicUserFilterRequestNotifier extends Notifier<TopicUserFilterRequest?> {
  int _seq = 0;

  @override
  TopicUserFilterRequest? build() => null;

  void request({required int topicId, String? username}) {
    state = TopicUserFilterRequest(
      seq: ++_seq,
      topicId: topicId,
      username: username,
    );
  }
}

final topicUserFilterRequestProvider =
    NotifierProvider<TopicUserFilterRequestNotifier, TopicUserFilterRequest?>(
      TopicUserFilterRequestNotifier.new,
    );

/// 话题 AI 摘要 Provider。
///
/// 普通展开优先复用 Discourse AI 的缓存摘要；没有缓存时服务层才会触发生成。
final topicSummaryProvider = StreamProvider.autoDispose
    .family<TopicSummary?, int>((ref, topicId) {
  final service = ref.read(discourseServiceProvider);
  return service.watchTopicSummary(topicId);
});

/// 话题 AI 摘要重新生成 Provider。
///
/// 与普通加载分开，确保「重新生成」明确携带 skip_age_check=true，而不是
/// 仅 invalidate 普通 Provider 后再次读回旧缓存。
final topicSummaryRegenerationProvider = StreamProvider.autoDispose
    .family<TopicSummary?, int>((ref, topicId) {
  final service = ref.read(discourseServiceProvider);
  return service.watchTopicSummary(topicId, skipAgeCheck: true);
});
