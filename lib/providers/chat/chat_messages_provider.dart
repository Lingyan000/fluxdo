import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../models/chat/chat_channel.dart';
import '../../models/chat/chat_message.dart';
import '../../models/chat/chat_user.dart';
import '../../services/auth_session.dart';
import '../../services/discourse_cook_service.dart';
import '../../services/message_bus_service.dart';
import '../discourse_providers.dart';
import '../message_bus/message_bus_service_provider.dart';
import '../message_bus/topic_tracking_providers.dart';
import '../bookmark_sync_controller.dart';
import 'chat_channels_provider.dart';

/// 单频道消息窗口状态
class ChatMessagesState {
  /// 首屏与消息并行获取的频道信息，供会话列表尚未同步时使用。
  final ChatChannel? channel;

  /// 升序(旧→新);staged 消息追加在尾部
  final List<ChatMessage> messages;
  final bool canLoadMorePast;
  final bool canLoadMoreFuture;
  final bool loadingPast;
  final bool loadingFuture;

  /// 进入会话时的已读位,气泡流据此画"以下为新消息"分隔线
  final int? initialLastReadId;

  const ChatMessagesState({
    this.channel,
    this.messages = const [],
    this.canLoadMorePast = false,
    this.canLoadMoreFuture = false,
    this.loadingPast = false,
    this.loadingFuture = false,
    this.initialLastReadId,
  });

  ChatMessagesState copyWith({
    List<ChatMessage>? messages,
    bool? canLoadMorePast,
    bool? canLoadMoreFuture,
    bool? loadingPast,
    bool? loadingFuture,
    int? initialLastReadId,
  }) {
    return ChatMessagesState(
      channel: channel,
      messages: messages ?? this.messages,
      canLoadMorePast: canLoadMorePast ?? this.canLoadMorePast,
      canLoadMoreFuture: canLoadMoreFuture ?? this.canLoadMoreFuture,
      loadingPast: loadingPast ?? this.loadingPast,
      loadingFuture: loadingFuture ?? this.loadingFuture,
      initialLastReadId: initialLastReadId ?? this.initialLastReadId,
    );
  }
}

/// 消息流定位:频道主流(threadId=null)或 thread 子流;
/// [targetMessageId] 非空时首屏围绕锚点加载(通知/链接直达)
typedef ChatStreamKey = ({int channelId, int? threadId, int? targetMessageId});

class _PendingStagedEntry {
  const _PendingStagedEntry({
    required this.message,
    this.confirmedMessageId,
    this.inReplyToId,
    this.uploadIds = const [],
  });

  final ChatMessage message;
  final int? confirmedMessageId;
  final int? inReplyToId;
  final List<int> uploadIds;

  _PendingStagedEntry copyWith({
    ChatMessage? message,
    int? confirmedMessageId,
    int? inReplyToId,
    List<int>? uploadIds,
  }) {
    return _PendingStagedEntry(
      message: message ?? this.message,
      confirmedMessageId: confirmedMessageId ?? this.confirmedMessageId,
      inReplyToId: inReplyToId ?? this.inReplyToId,
      uploadIds: uploadIds ?? this.uploadIds,
    );
  }
}

/// 容器级的待对账 / 发送失败消息暂存池：
/// 跨 `ChatMessagesNotifier` 同账号刷新（invalidate / rebuild）保留已受理的
/// staged 与 failed 消息及附件/回复元数据，避免刷新在途时覆盖丢失用户输入与重试入口；
/// 严格绑定会话代与登录用户 ID，并主动监听会话变更/登出，退出频道后登出也立即释放。
class _PendingChatMessagesStore {
  int _sessionGen = AuthSession().generation;
  int? _ownerUserId;
  final Map<ChatStreamKey, Map<String, _PendingStagedEntry>> _byStream = {};

  int get debugEntryCount =>
      _byStream.values.fold(0, (sum, map) => sum + map.length);

  List<String> get debugMessageTexts => [
    for (final map in _byStream.values)
      for (final entry in map.values) entry.message.message,
  ];

  void syncSession({
    required int sessionGen,
    required int? userId,
    required bool isLoggedOut,
  }) {
    if (sessionGen != _sessionGen || isLoggedOut) {
      clear();
      _sessionGen = sessionGen;
      _ownerUserId = null;
      return;
    }
    if (userId != null) {
      if (_ownerUserId != null && _ownerUserId != userId) {
        clear();
      }
      _ownerUserId = userId;
    }
  }

  void put(
    ChatStreamKey key,
    ChatMessage message, {
    int? confirmedMessageId,
    int? inReplyToId,
    List<int>? uploadIds,
  }) {
    final stagedId = message.stagedId;
    if (stagedId == null) return;
    final map = _byStream.putIfAbsent(key, () => {});
    final prev = map[stagedId];
    map[stagedId] = _PendingStagedEntry(
      message: message,
      confirmedMessageId: confirmedMessageId ?? prev?.confirmedMessageId,
      inReplyToId: inReplyToId ?? prev?.inReplyToId,
      uploadIds: uploadIds != null
          ? List<int>.unmodifiable(uploadIds)
          : (prev?.uploadIds ?? const []),
    );
  }

  _PendingStagedEntry? entryFor(ChatStreamKey key, String stagedId) =>
      _byStream[key]?[stagedId];

  void markConfirmedId(ChatStreamKey key, String stagedId, int messageId) {
    final map = _byStream[key];
    if (map == null) return;
    final entry = map[stagedId];
    if (entry == null) return;
    map[stagedId] = entry.copyWith(confirmedMessageId: messageId);
  }

  void remove(ChatStreamKey key, String stagedId) {
    final map = _byStream[key];
    if (map == null) return;
    map.remove(stagedId);
    if (map.isEmpty) _byStream.remove(key);
  }

  void removeByConfirmedId(ChatStreamKey key, int messageId) {
    final map = _byStream[key];
    if (map == null) return;
    map.removeWhere((_, entry) => entry.confirmedMessageId == messageId);
    if (map.isEmpty) _byStream.remove(key);
  }

  List<_PendingStagedEntry> reconcileFor(
    ChatStreamKey key, {
    required List<ChatMessage> serverMessages,
  }) {
    final map = _byStream[key];
    if (map == null || map.isEmpty) return const [];
    final serverIds = <int>{for (final m in serverMessages) m.id};
    final serverStagedIds = <String>{
      for (final m in serverMessages)
        if (m.stagedId != null) m.stagedId!,
    };
    map.removeWhere((stagedId, entry) {
      if (serverStagedIds.contains(stagedId)) return true;
      final confirmedId = entry.confirmedMessageId;
      return confirmedId != null && serverIds.contains(confirmedId);
    });
    if (map.isEmpty) {
      _byStream.remove(key);
      return const [];
    }
    return map.values.toList(growable: false);
  }

  void clear() {
    _byStream.clear();
  }
}

int _debugPendingStoreGenerationListenerCount = 0;

@visibleForTesting
int get debugPendingChatStoreGenerationListenerCount =>
    _debugPendingStoreGenerationListenerCount;

@visibleForTesting
int debugPendingChatMessageCount(ProviderContainer container) {
  if (!container.read(_pendingChatMessagesStoreProvider.exists)) return 0;
  return container.read(_pendingChatMessagesStoreProvider).debugEntryCount;
}

@visibleForTesting
List<String> debugPendingChatMessageTexts(ProviderContainer container) {
  if (!container.read(_pendingChatMessagesStoreProvider.exists)) {
    return const [];
  }
  return container.read(_pendingChatMessagesStoreProvider).debugMessageTexts;
}

final _pendingChatMessagesStoreProvider = Provider<_PendingChatMessagesStore>((
  ref,
) {
  final store = _PendingChatMessagesStore();
  final authSession = AuthSession();

  void onGenerationChanged() {
    store.syncSession(
      sessionGen: authSession.generation,
      userId: null,
      isLoggedOut: true,
    );
  }

  authSession.generationChanges.addListener(onGenerationChanged);
  _debugPendingStoreGenerationListenerCount++;

  // 主动监听登录态变化：即使已退出所有聊天频道，登出或切号时也立即清空暂存失败正文
  ref.listen(currentUserProvider, (_, next) {
    final user = next.value;
    store.syncSession(
      sessionGen: authSession.generation,
      userId: user?.id,
      isLoggedOut: !next.isLoading && user == null,
    );
  });

  ref.onDispose(() {
    authSession.generationChanges.removeListener(onGenerationChanged);
    _debugPendingStoreGenerationListenerCount--;
    store.clear();
  });
  return store;
});

/// 单频道/单 thread 消息流:首屏定位未读 + 双向分页 + MessageBus 实时 + 乐观发送
class ChatMessagesNotifier extends AsyncNotifier<ChatMessagesState> {
  ChatMessagesNotifier(this.streamKey, {this._cook});

  static const _uuid = Uuid();

  final ChatStreamKey streamKey;
  final Future<String?> Function(String raw)? _cook;

  int get channelId => streamKey.channelId;
  int? get threadId => streamKey.threadId;
  bool get isThread => threadId != null;

  MessageBusService? _bus;
  MessageBusCallback? _onChannelMessage;
  String? _channelBusName;
  int _buildGeneration = 0;

  /// staged 消息 10s 兜底转正计时器（key = stagedId），dispose/对账时统一清理
  final Map<String, Timer> _stagedFallbackTimers = {};

  @visibleForTesting
  int get debugStagedFallbackTimerCount => _stagedFallbackTimers.length;

  /// 已上报的最高已读位(去抖:可视上报只增不减,避免重复请求)
  int _reportedReadId = 0;

  @override
  Future<ChatMessagesState> build() async {
    final gen = ++_buildGeneration;
    ref.watch(messageBusInitProvider);
    final service = ref.read(discourseServiceProvider);

    _teardown();
    ref.onDispose(() {
      if (_buildGeneration == gen) {
        _buildGeneration++;
      }
      _teardown();
    });

    // 频道详情与消息并行:详情给 bus 起始位点 + membership 已读位
    final targetId = streamKey.targetMessageId;
    final results = await Future.wait([
      service.getChatChannel(channelId),
      isThread
          ? service.getChatThreadMessages(
              channelId,
              threadId!,
              targetMessageId: targetId,
              fetchFromLastRead: targetId == null,
            )
          : service.getChatMessages(
              channelId,
              targetMessageId: targetId,
              fetchFromLastRead: targetId == null,
            ),
    ]);
    if (!ref.mounted || gen != _buildGeneration) {
      return const ChatMessagesState();
    }
    final channel = results[0] as ChatChannel;
    final page = results[1] as ChatMessagesResponse;

    final messages = [...page.messages]
      ..sort((a, b) => a.id.compareTo(b.id));

    // 合并同账号下仍待对账或已发送失败的本地消息，避免刷新在途时丢失输入与重试入口
    final pendingStore = _syncPendingStoreFromRef();
    final pendingEntries = pendingStore.reconcileFor(
      streamKey,
      serverMessages: messages,
    );
    if (pendingEntries.isNotEmpty) {
      messages.addAll(pendingEntries.map((e) => e.message));
    }

    _subscribe(channel, gen);

    for (final entry in pendingEntries) {
      final stagedId = entry.message.stagedId;
      if (stagedId != null &&
          entry.message.isStaged &&
          entry.confirmedMessageId != null) {
        _scheduleStagedFallback(stagedId, entry.confirmedMessageId, gen);
      }
    }

    _reportedReadId = channel.currentUserMembership?.lastReadMessageId ?? 0;

    return ChatMessagesState(
      channel: channel,
      messages: messages,
      canLoadMorePast: page.canLoadMorePast,
      canLoadMoreFuture: page.canLoadMoreFuture,
      initialLastReadId:
          isThread ? null : channel.currentUserMembership?.lastReadMessageId,
    );
  }

  void _subscribe(ChatChannel channel, int gen) {
    if (!ref.mounted || gen != _buildGeneration) return;
    _unsubscribeBus();
    final bus = ref.read(messageBusServiceProvider);
    _bus = bus;
    // thread 子流走 /chat/:id/thread/:tid 通道,与主流隔离
    _channelBusName = isThread
        ? '/chat/$channelId/thread/$threadId'
        : '/chat/$channelId';

    void onMessage(MessageBusMessage message) {
      if (!ref.mounted || gen != _buildGeneration) return;
      final data = message.data;
      if (data is! Map<String, dynamic>) return;
      final type = data['type'] as String?;
      switch (type) {
        case 'sent':
          _handleSent(data);
        case 'edit':
        case 'processed':
        case 'refresh':
        case 'restore':
          _handleUpsert(data);
        case 'delete':
          _handleDelete(data);
        case 'bulk_delete':
          _handleBulkDelete(data);
        case 'reaction':
          _handleReaction(data);
        case 'pin':
          _handlePin(data, pinned: true);
        case 'unpin':
          _handlePin(data, pinned: false);
        case 'thread_created':
        case 'update_thread_original_message':
          _handleThreadUpdate(data);
        default:
          debugPrint('[ChatMessages#$channelId] 未处理类型: $type');
      }
    }

    _onChannelMessage = onMessage;
    // thread 通道的起始位点服务端在 thread meta 里;这里用 -1(只收新)
    // ——thread 面板打开时首屏已拉全量,漏旧消息无害
    bus.subscribeWithMessageId(
      _channelBusName!,
      onMessage,
      isThread ? -1 : (channel.busLastIds.channelMessageBusLastId ?? -1),
    );
  }

  /// thread_created / 原消息 preview 更新:刷新主流里串首消息的回复数
  void _handleThreadUpdate(Map<String, dynamic> data) {
    if (isThread) return;
    final message = _parseMessage(data);
    if (message == null) return;
    _handleUpsertMessage(message);
  }

  void _unsubscribeBus() {
    if (_bus != null && _onChannelMessage != null && _channelBusName != null) {
      _bus!.unsubscribe(_channelBusName!, _onChannelMessage);
    }
    _bus = null;
    _onChannelMessage = null;
    _channelBusName = null;
  }

  void _teardown() {
    _unsubscribeBus();
    for (final timer in _stagedFallbackTimers.values) {
      timer.cancel();
    }
    _stagedFallbackTimers.clear();
  }

  ChatMessage? _parseMessage(Map<String, dynamic> data) {
    final raw = data['chat_message'] as Map<String, dynamic>?;
    if (raw == null) return null;
    try {
      return ChatMessage.fromJson(raw, fallbackChannelId: channelId);
    } catch (e) {
      debugPrint('[ChatMessages#$channelId] 消息解析失败: $e');
      return null;
    }
  }

  void _handleSent(Map<String, dynamic> data) {
    final message = _parseMessage(data);
    if (message == null) return;
    // 主流上收到 thread 回复(threading 关闭时官方也发主通道):丢弃,
    // 回复只在 thread 面板里显示;thread_created 会另行刷新串首
    if (!isThread && message.threadId != null && data['type'] == 'sent') {
      // 例外:串首消息自身带 thread_id,但它已在主流(id 已存在),去重兜住
    }
    final stagedId = data['staged_id']?.toString();
    final current = state.value;
    if (current == null) return;

    final list = [...current.messages];
    final pendingStore = ref.read(_pendingChatMessagesStoreProvider);
    // 乐观对账:自己发的消息广播回来带 staged_id,原地替换临时消息
    if (stagedId != null) {
      _stagedFallbackTimers.remove(stagedId)?.cancel();
      pendingStore.remove(streamKey, stagedId);
      final index = list.indexWhere((m) => m.stagedId == stagedId);
      if (index >= 0) {
        list[index] = message;
        state = AsyncData(current.copyWith(messages: list));
        if (!isThread) _bumpChannelList(message);
        return;
      }
    }
    pendingStore.removeByConfirmedId(streamKey, message.id);
    // 去重(积压回放可能与首屏拉取重叠)
    if (list.any((m) => m.id == message.id)) return;
    // 窗口不在最新页(往上翻历史后来了新消息)时丢弃,回底部会重新拉
    if (current.canLoadMoreFuture) return;
    list.add(message);
    state = AsyncData(current.copyWith(messages: list));
    if (!isThread) _bumpChannelList(message);
  }

  void _handleUpsert(Map<String, dynamic> data) {
    final message = _parseMessage(data);
    if (message == null) return;
    _handleUpsertMessage(message);
  }

  void _handleUpsertMessage(ChatMessage message) {
    final current = state.value;
    if (current == null) return;
    final list = [...current.messages];
    final index = list.indexWhere((m) => m.id == message.id);
    if (index < 0) return;
    final wasDeleted = list[index].isDeleted;
    list[index] = message;
    state = AsyncData(current.copyWith(messages: list));
    // 恢复消息(restore 广播)可能重新成为"最后一条"
    if (wasDeleted && !message.isDeleted) {
      _syncChannelListAfterDelete(list);
    }
  }

  /// 删除消息对本人可见性(官方 handleDeleteMessage 口径):
  /// staff / 可管理频道 / 消息作者 → 保留软删占位(可展开/恢复);
  /// 其余人直接移除(服务端拉取时也不会给他们返回已删消息)
  bool _canSeeDeleted(ChatMessage message) {
    final user = ref.read(currentUserProvider).value;
    if (user == null) return false;
    if (user.admin || user.moderator) return true;
    if (state.value?.channel?.canModerate ?? false) return true;
    return message.user?.id == user.id;
  }

  void _handleDelete(Map<String, dynamic> data) {
    final deletedId = data['deleted_id'] as int?;
    if (deletedId == null) return;
    final current = state.value;
    if (current == null) return;
    final list = [...current.messages];
    final index = list.indexWhere((m) => m.id == deletedId);
    if (index < 0) return;
    if (_canSeeDeleted(list[index])) {
      list[index] = list[index].copyWith(deletedAt: DateTime.now());
    } else {
      list.removeAt(index);
    }
    state = AsyncData(current.copyWith(messages: list));
    _syncChannelListAfterDelete(list);
  }

  /// 删除/恢复后会话列表的"最后一条"预览可能指向已删消息,
  /// 用窗口内最新未删消息回填(官方列表不显示已删消息摘要)
  void _syncChannelListAfterDelete(List<ChatMessage> list) {
    if (isThread) return;
    final latestVisible = list.lastWhere(
      (m) => !m.isDeleted && !m.isStaged,
      orElse: () => list.isEmpty ? _placeholderMessage : list.last,
    );
    if (latestVisible.isDeleted || latestVisible.id == 0) return;
    _bumpChannelList(latestVisible);
  }

  static const _placeholderMessage = ChatMessage(
    id: 0,
    channelId: 0,
    message: '',
    cooked: '',
  );

  void _handleBulkDelete(Map<String, dynamic> data) {
    final ids = (data['deleted_ids'] as List<dynamic>? ?? [])
        .whereType<int>()
        .toSet();
    if (ids.isEmpty) return;
    final current = state.value;
    if (current == null) return;
    final now = DateTime.now();
    state = AsyncData(
      current.copyWith(
        messages: [
          for (final m in current.messages)
            if (!ids.contains(m.id))
              m
            else if (_canSeeDeleted(m))
              m.copyWith(deletedAt: now),
        ],
      ),
    );
    _syncChannelListAfterDelete(state.value?.messages ?? const []);
  }

  void _handleReaction(Map<String, dynamic> data) {
    final messageId = data['chat_message_id'] as int?;
    final emoji = data['emoji'] as String?;
    final action = data['action'] as String?;
    final userRaw = data['user'] as Map<String, dynamic>?;
    if (messageId == null || emoji == null || action == null) return;
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;

    final currentUserId = ref.read(currentUserProvider).value?.id;
    final actingUserId = userRaw?['id'] as int?;
    final isSelf = actingUserId != null && actingUserId == currentUserId;

    final message = current.messages[index];
    final reactions = [...message.reactions];
    final rIndex = reactions.indexWhere((r) => r.emoji == emoji);
    if (action == 'add') {
      if (rIndex >= 0) {
        final r = reactions[rIndex];
        // 自己的 add 广播:本地乐观更新已落地(reacted=true),幂等跳过
        if (isSelf && r.reacted) return;
        reactions[rIndex] = ChatMessageReaction(
          emoji: emoji,
          count: r.count + 1,
          reacted: r.reacted || isSelf,
          users: r.users,
        );
      } else {
        reactions.add(
          ChatMessageReaction(emoji: emoji, count: 1, reacted: isSelf),
        );
      }
    } else if (rIndex >= 0) {
      final r = reactions[rIndex];
      // 自己的 remove 广播:本地已翻转(reacted=false),幂等跳过
      if (isSelf && !r.reacted) return;
      final newCount = r.count - 1;
      if (newCount <= 0) {
        reactions.removeAt(rIndex);
      } else {
        reactions[rIndex] = ChatMessageReaction(
          emoji: emoji,
          count: newCount,
          reacted: isSelf ? false : r.reacted,
          users: r.users,
        );
      }
    }
    final list = [...current.messages];
    list[index] = message.copyWith(reactions: reactions);
    state = AsyncData(current.copyWith(messages: list));
  }

  /// 新消息同步到会话列表(最后一条 + 重排)
  void _bumpChannelList(ChatMessage message) {
    ref.read(chatChannelsProvider.notifier).bumpChannel(
      message.channelId,
      update: (ch) => ch.copyWith(lastMessage: message),
    );
  }

  // ========== 分页 ==========

  /// 分页拉取:按流身份分发到频道/thread 端点
  /// [direction] 为 null 时是"锚点窗口"用法:服务端取 [targetMessageId]
  /// 前后各半页(见 _chat.dart 的三种用法说明)
  Future<ChatMessagesResponse> _fetchPage({
    String? direction,
    required int targetMessageId,
  }) {
    final service = ref.read(discourseServiceProvider);
    return isThread
        ? service.getChatThreadMessages(
            channelId,
            threadId!,
            direction: direction,
            targetMessageId: targetMessageId,
          )
        : service.getChatMessages(
            channelId,
            direction: direction,
            targetMessageId: targetMessageId,
          );
  }

  Future<void> loadPast() async {
    final current = state.value;
    if (current == null || current.loadingPast || !current.canLoadMorePast) {
      return;
    }
    // 游标取最老的非 staged 消息(staged 消息 id 是本地占位,不能作游标)
    final anchor = current.messages
        .where((m) => !m.isStaged)
        .firstOrNull;
    if (anchor == null) return;
    final gen = _buildGeneration;
    state = AsyncData(current.copyWith(loadingPast: true));
    try {
      final page = await _fetchPage(
        direction: 'past',
        targetMessageId: anchor.id,
      );
      if (!ref.mounted || gen != _buildGeneration) return;
      final fresh = state.value;
      if (fresh == null) return;
      final existing = fresh.messages.map((m) => m.id).toSet();
      final older = page.messages.where((m) => !existing.contains(m.id)).toList()
        ..sort((a, b) => a.id.compareTo(b.id));
      state = AsyncData(
        fresh.copyWith(
          messages: [...older, ...fresh.messages],
          canLoadMorePast: page.canLoadMorePast,
          loadingPast: false,
        ),
      );
    } catch (e) {
      debugPrint('[ChatMessages#$channelId] loadPast 失败: $e');
      if (!ref.mounted || gen != _buildGeneration) return;
      final fresh = state.value;
      if (fresh != null) {
        state = AsyncData(fresh.copyWith(loadingPast: false));
      }
    }
  }

  Future<void> loadFuture() async {
    final current = state.value;
    if (current == null ||
        current.loadingFuture ||
        !current.canLoadMoreFuture) {
      return;
    }
    final anchor = current.messages
        .where((m) => !m.isStaged)
        .lastOrNull;
    if (anchor == null) return;
    final gen = _buildGeneration;
    state = AsyncData(current.copyWith(loadingFuture: true));
    try {
      final page = await _fetchPage(
        direction: 'future',
        targetMessageId: anchor.id,
      );
      if (!ref.mounted || gen != _buildGeneration) return;
      final fresh = state.value;
      if (fresh == null) return;
      final existing = fresh.messages.map((m) => m.id).toSet();
      final newer = page.messages.where((m) => !existing.contains(m.id)).toList()
        ..sort((a, b) => a.id.compareTo(b.id));
      state = AsyncData(
        fresh.copyWith(
          messages: [...fresh.messages, ...newer],
          canLoadMoreFuture: page.canLoadMoreFuture,
          loadingFuture: false,
        ),
      );
    } catch (e) {
      debugPrint('[ChatMessages#$channelId] loadFuture 失败: $e');
      if (!ref.mounted || gen != _buildGeneration) return;
      final fresh = state.value;
      if (fresh != null) {
        state = AsyncData(fresh.copyWith(loadingFuture: false));
      }
    }
  }

  /// 原地把消息窗口换成以 [messageId] 为中心的一页(跳转定位用)
  ///
  /// 不换 provider key:key 里带锚点会造出全新 notifier 实例,连带
  /// 重订阅 MessageBus、重拉频道详情、重置已读位、丢弃未发出的 staged
  /// 消息 —— 跳转不该付这些代价。目标已在窗口内时零成本返回。
  ///
  /// 返回 true = 目标在新窗口内(调用方可以去测几何了)。
  /// 失败时抛给调用方,旧窗口保持不动。
  Future<bool> loadWindowAround(int messageId) async {
    final current = state.value;
    if (current == null) return false;
    if (current.messages.any((m) => m.id == messageId)) return true;
    final gen = _buildGeneration;

    final page = await _fetchPage(targetMessageId: messageId);
    if (!ref.mounted || gen != _buildGeneration) return false;
    final fresh = state.value;
    if (fresh == null) return false;
    // 整体替换而非并集:锚点窗口与旧窗口之间可能隔着大段未加载消息,
    // 拼起来会得到一条中间有空洞的假连续消息流
    final messages = [...page.messages]..sort((a, b) => a.id.compareTo(b.id));
    // 未发出的乐观消息不属于任何服务端窗口,跟到新窗口尾部免得丢草稿
    final staged = fresh.messages.where((m) => m.isStaged);
    state = AsyncData(
      fresh.copyWith(
        messages: [...messages, ...staged],
        canLoadMorePast: page.canLoadMorePast,
        canLoadMoreFuture: page.canLoadMoreFuture,
        // 窗口整体换掉,原窗口的分页在途标志不再适用
        loadingPast: false,
        loadingFuture: false,
      ),
    );
    return messages.any((m) => m.id == messageId);
  }

  // ========== 发送(乐观) ==========

  _PendingChatMessagesStore _syncPendingStoreFromRef() {
    final store = ref.read(_pendingChatMessagesStoreProvider);
    final userState = ref.read(currentUserProvider);
    store.syncSession(
      sessionGen: AuthSession().generation,
      userId: userState.value?.id,
      isLoggedOut: !userState.isLoading && userState.value == null,
    );
    return store;
  }

  void _appendStagedIfReady(ChatMessage staged) {
    if (!ref.mounted || state.isLoading) return;
    final current = state.value;
    if (current == null) return;
    if (current.messages.any((m) => m.stagedId == staged.stagedId)) return;
    state = AsyncData(
      current.copyWith(messages: [...current.messages, staged]),
    );
  }

  void _markStagedOrInsertFailed(ChatMessage failed) {
    if (!ref.mounted || state.isLoading) return;
    final current = state.value;
    if (current == null) return;
    final list = [...current.messages];
    final index = list.indexWhere((m) => m.stagedId == failed.stagedId);
    if (index >= 0) {
      list[index] = list[index].copyWith(
        sendState: ChatMessageSendState.failed,
      );
    } else {
      list.add(failed.copyWith(sendState: ChatMessageSendState.failed));
    }
    state = AsyncData(current.copyWith(messages: list));
  }

  void _scheduleStagedFallbackForCurrentGen(String stagedId, int? messageId) {
    if (!ref.mounted) return;
    _scheduleStagedFallback(stagedId, messageId, _buildGeneration);
  }

  /// 发送消息:本地 cook 立即上屏(staged),服务端 sent 广播对账替换
  Future<void> send(
    String raw, {
    int? inReplyToId,
    List<int> uploadIds = const [],
  }) async {
    final text = raw.trim();
    if (text.isEmpty && uploadIds.isEmpty) return;
    final current = state.value;
    if (current == null) return;

    // 入口即捕获全局会话代、账号态、容器与 service：页面调用 send() 前已清空输入框，
    // 同账号下的列表刷新（rebuild / invalidate）不应静默吞掉已受理的消息；
    // 但在身份未解析前绝不发 REST，会话切换/登出或容器销毁时绝不跨账号误发。
    final sessionGen = AuthSession().generation;
    final container = ref.container;
    final service = ref.read(discourseServiceProvider);
    final initialUserState = ref.read(currentUserProvider);
    var user = initialUserState.value;
    var lockedSenderUserId = user?.id;
    final initialUserPending =
        initialUserState.isLoading && !initialUserState.hasValue;
    final stagedId = _uuid.v4();
    final capturedUploadIds = uploadIds.isEmpty
        ? const <int>[]
        : List<int>.unmodifiable(uploadIds);

    bool isSameAccountSession() {
      if (!AuthSession().isValid(sessionGen)) return false;
      final expectedUserId = lockedSenderUserId;
      if (expectedUserId == null) return false;
      try {
        return container.read(currentUserProvider).value?.id == expectedUserId;
      } catch (_) {
        return false;
      }
    }

    _PendingChatMessagesStore? syncStoreInContainer() {
      try {
        final store = container.read(_pendingChatMessagesStoreProvider);
        final userState = container.read(currentUserProvider);
        store.syncSession(
          sessionGen: AuthSession().generation,
          userId: lockedSenderUserId ?? userState.value?.id,
          isLoggedOut: !userState.isLoading && userState.value == null,
        );
        return store;
      } catch (_) {
        return null;
      }
    }

    ChatMessagesNotifier? resolveActiveNotifier() {
      if (ref.mounted) return this;
      try {
        final provider = chatMessagesProvider(streamKey);
        if (!container.read(provider.exists)) return null;
        final active = container.read(provider.notifier);
        return active.ref.mounted ? active : null;
      } catch (_) {
        return null;
      }
    }

    String cooked;
    try {
      final cooker = _cook ?? DiscourseCookService().cook;
      final result = await cooker(text).timeout(const Duration(seconds: 2));
      cooked = result ?? '<p>${const HtmlEscape().convert(text)}</p>';
    } catch (_) {
      // cook 超时/失败降级为纯文本段落,不阻塞发送
      cooked = '<p>${const HtmlEscape().convert(text)}</p>';
    }

    if (!AuthSession().isValid(sessionGen)) return;

    // 入口处于无值 AsyncLoading 时，必须在暂存与发 REST 前等待身份解析完成，
    // 禁止在身份未确定前抢发 REST（防止用户查询最终解析为登出 null 或切号）。
    if (lockedSenderUserId == null) {
      if (!initialUserPending) return;
      try {
        final resolved = await container.read(currentUserProvider.future);
        if (!AuthSession().isValid(sessionGen) || resolved == null) return;
        user = resolved;
        lockedSenderUserId = resolved.id;
      } catch (_) {
        return;
      }
    }

    // 仅在切换账号/登出或容器已彻底销毁时中止发送，防止跨账号误发
    if (!isSameAccountSession()) return;

    final resolvedUser = user;
    final staged = ChatMessage(
      // 本地占位 id 用负 hash,不与服务端正 id 冲突,替换靠 stagedId
      id: -stagedId.hashCode.abs(),
      channelId: channelId,
      message: text,
      cooked: cooked,
      createdAt: DateTime.now(),
      user: resolvedUser == null
          ? null
          : ChatUser(
              id: resolvedUser.id,
              username: resolvedUser.username,
              name: resolvedUser.name,
              avatarTemplate: resolvedUser.avatarTemplate,
            ),
      stagedId: stagedId,
      sendState: ChatMessageSendState.staged,
    );

    syncStoreInContainer()?.put(
      streamKey,
      staged,
      inReplyToId: inReplyToId,
      uploadIds: capturedUploadIds,
    );
    resolveActiveNotifier()?._appendStagedIfReady(staged);
    // 发布 staged 占位会同步通知状态监听器；若监听器在此期间推进会话代或切号，
    // 必须立即中止，绝不继续发起 REST，同时确保不向暂存池残留条目。
    if (!isSameAccountSession()) {
      syncStoreInContainer()?.remove(streamKey, stagedId);
      return;
    }

    try {
      final messageId = await service.sendChatMessage(
        channelId,
        message: text,
        stagedId: stagedId,
        inReplyToId: inReplyToId,
        threadId: threadId,
        uploadIds: capturedUploadIds.isEmpty ? null : capturedUploadIds,
      );
      if (!isSameAccountSession()) return;
      if (messageId != null) {
        syncStoreInContainer()?.markConfirmedId(streamKey, stagedId, messageId);
      }
      // 正常靠 MessageBus sent 广播带 staged_id 回来替换;但回复被服务端
      // 归入 thread 时广播只发子通道,主流对账不到——10s 兜底:直接用
      // REST 返回的 message_id 就地转正,避免永久转圈
      resolveActiveNotifier()?._scheduleStagedFallbackForCurrentGen(
        stagedId,
        messageId,
      );
    } catch (e) {
      debugPrint('[ChatMessages#$channelId] 发送失败: $e');
      if (!isSameAccountSession()) return;
      final failed = staged.copyWith(sendState: ChatMessageSendState.failed);
      syncStoreInContainer()?.put(
        streamKey,
        failed,
        inReplyToId: inReplyToId,
        uploadIds: capturedUploadIds,
      );
      resolveActiveNotifier()?._markStagedOrInsertFailed(failed);
    }
  }

  /// staged 兜底转正:10s 内没等到 sent 广播(如回复被归入 thread,
  /// 广播只发子通道),用 REST 返回的 message_id 就地把临时消息转正
  void _scheduleStagedFallback(String stagedId, int? messageId, int gen) {
    if (messageId == null || !ref.mounted || gen != _buildGeneration) return;
    _stagedFallbackTimers.remove(stagedId)?.cancel();
    _stagedFallbackTimers[stagedId] = Timer(const Duration(seconds: 10), () {
      _stagedFallbackTimers.remove(stagedId);
      if (!ref.mounted || gen != _buildGeneration) return;
      ref.read(_pendingChatMessagesStoreProvider).remove(streamKey, stagedId);
      final current = state.value;
      if (current == null) return;
      final index = current.messages.indexWhere(
        (m) => m.stagedId == stagedId && m.isStaged,
      );
      if (index < 0) return; // 广播已对账,无事
      final list = [...current.messages];
      list[index] = list[index].copyWith(
        id: messageId,
        sendState: ChatMessageSendState.sent,
      );
      state = AsyncData(current.copyWith(messages: list));
    });
  }

  /// 重发失败消息（原样携带首次发送的附件 ID 与回复目标）
  Future<void> resend(String stagedId) async {
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.stagedId == stagedId);
    if (index < 0) return;
    final message = current.messages[index];
    if (message.sendState != ChatMessageSendState.failed) return;
    final sessionGen = AuthSession().generation;
    final container = ref.container;
    final senderUserId = ref.read(currentUserProvider).value?.id;
    // 未登录或身份未就绪时不允许重发，避免以未知身份越界发送。
    if (senderUserId == null) return;
    final gen = _buildGeneration;

    final pendingStore = _syncPendingStoreFromRef();
    // 必须存在属于当前会话且仍为失败态的暂存条目；若会话变更已清池，绝不回退读旧界面行写回重发。
    final pendingEntry = pendingStore.entryFor(streamKey, stagedId);
    if (pendingEntry == null ||
        pendingEntry.message.sendState != ChatMessageSendState.failed) {
      return;
    }
    final replyToId = pendingEntry.inReplyToId;
    final uploadIds = pendingEntry.uploadIds;
    final messageText = pendingEntry.message.message;

    bool isSameResendSession() {
      if (!AuthSession().isValid(sessionGen)) return false;
      try {
        return container.read(currentUserProvider).value?.id == senderUserId;
      } catch (_) {
        return false;
      }
    }

    ChatMessagesNotifier? resolveActiveNotifier() {
      if (ref.mounted && gen == _buildGeneration) return this;
      try {
        final provider = chatMessagesProvider(streamKey);
        if (!container.read(provider.exists)) return null;
        final active = container.read(provider.notifier);
        return active.ref.mounted ? active : null;
      } catch (_) {
        return null;
      }
    }

    final stagedCopy = pendingEntry.message.copyWith(
      sendState: ChatMessageSendState.staged,
    );
    final list = [...current.messages];
    list[index] = stagedCopy;
    state = AsyncData(current.copyWith(messages: list));
    // state 赋值会同步触发监听器；若监听器在此期间推进会话代或切号，立即中止且不回写暂存池、不发 REST。
    if (!isSameResendSession()) return;
    pendingStore.put(
      streamKey,
      stagedCopy,
      inReplyToId: replyToId,
      uploadIds: uploadIds,
    );

    try {
      final service = ref.read(discourseServiceProvider);
      final messageId = await service.sendChatMessage(
        channelId,
        message: messageText,
        stagedId: stagedId,
        inReplyToId: replyToId,
        threadId: threadId,
        uploadIds: uploadIds.isEmpty ? null : uploadIds,
      );
      if (!isSameResendSession()) return;
      if (messageId != null) {
        try {
          container
              .read(_pendingChatMessagesStoreProvider)
              .markConfirmedId(streamKey, stagedId, messageId);
        } catch (_) {
          return;
        }
        resolveActiveNotifier()?._scheduleStagedFallbackForCurrentGen(
          stagedId,
          messageId,
        );
      }
    } catch (e) {
      if (!isSameResendSession()) return;
      final failedCopy = message.copyWith(
        sendState: ChatMessageSendState.failed,
      );
      try {
        container
            .read(_pendingChatMessagesStoreProvider)
            .put(
              streamKey,
              failedCopy,
              inReplyToId: replyToId,
              uploadIds: uploadIds,
            );
      } catch (_) {
        return;
      }
      resolveActiveNotifier()?._markStagedOrInsertFailed(failedCopy);
    }
  }

  /// 移除失败的 staged 消息
  void removeStaged(String stagedId) {
    _stagedFallbackTimers.remove(stagedId)?.cancel();
    ref.read(_pendingChatMessagesStoreProvider).remove(streamKey, stagedId);
    final current = state.value;
    if (current == null) return;
    state = AsyncData(
      current.copyWith(
        messages: current.messages
            .where((m) => m.stagedId != stagedId)
            .toList(),
      ),
    );
  }

  // ========== 已读回执 ==========

  /// 可视消息上报已读(只增不减,服务端同样单调)
  Future<void> markReadUpTo(int messageId) async {
    if (messageId <= _reportedReadId) return;
    _reportedReadId = messageId;
    try {
      final service = ref.read(discourseServiceProvider);
      if (isThread) {
        await service.markChatThreadRead(channelId, threadId!);
      } else {
        await service.markChatChannelRead(channelId, messageId: messageId);
      }
    } catch (e) {
      debugPrint('[ChatMessages#$channelId] 已读上报失败: $e');
    }
  }

  // ========== 消息动作(reaction/编辑/删除) ==========

  /// 切换表情回应:本地乐观翻转,请求失败回滚
  /// (成功后的广播对同一 emoji 是幂等更新,不会二次跳变)
  Future<void> toggleReaction(int messageId, String emoji) async {
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;
    final message = current.messages[index];
    final existing = message.reactions
        .where((r) => r.emoji == emoji)
        .firstOrNull;
    final isRemove = existing?.reacted ?? false;
    final gen = _buildGeneration;

    _applyLocalReaction(messageId, emoji, add: !isRemove);
    try {
      final service = ref.read(discourseServiceProvider);
      await service.reactChatMessage(
        channelId,
        messageId,
        emoji: emoji,
        reactAction: isRemove ? 'remove' : 'add',
      );
    } catch (e) {
      debugPrint('[ChatMessages#$channelId] reaction 失败回滚: $e');
      if (!ref.mounted || gen != _buildGeneration) return;
      _applyLocalReaction(messageId, emoji, add: isRemove);
    }
  }

  /// 本地 reaction 翻转(乐观/回滚共用);只动 reacted 与 count
  void _applyLocalReaction(int messageId, String emoji, {required bool add}) {
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;
    final message = current.messages[index];
    final reactions = [...message.reactions];
    final rIndex = reactions.indexWhere((r) => r.emoji == emoji);
    if (add) {
      if (rIndex >= 0) {
        final r = reactions[rIndex];
        if (r.reacted) return; // 已是目标态(广播先到),幂等
        reactions[rIndex] = ChatMessageReaction(
          emoji: emoji,
          count: r.count + 1,
          reacted: true,
          users: r.users,
        );
      } else {
        reactions.add(
          ChatMessageReaction(emoji: emoji, count: 1, reacted: true),
        );
      }
    } else {
      if (rIndex < 0) return;
      final r = reactions[rIndex];
      if (!r.reacted) return;
      final newCount = r.count - 1;
      if (newCount <= 0) {
        reactions.removeAt(rIndex);
      } else {
        reactions[rIndex] = ChatMessageReaction(
          emoji: emoji,
          count: newCount,
          reacted: false,
          users: r.users,
        );
      }
    }
    final list = [...current.messages];
    list[index] = message.copyWith(reactions: reactions);
    state = AsyncData(current.copyWith(messages: list));
  }

  /// 编辑消息:请求成功即本地更新 raw(cooked 等 edit 广播覆盖)
  Future<void> edit(int messageId, String newRaw) async {
    final text = newRaw.trim();
    if (text.isEmpty) return;
    final gen = _buildGeneration;
    final service = ref.read(discourseServiceProvider);
    await service.editChatMessage(channelId, messageId, message: text);
    if (!ref.mounted || gen != _buildGeneration) return;
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;
    final list = [...current.messages];
    list[index] = list[index].copyWith(message: text, edited: true);
    state = AsyncData(current.copyWith(messages: list));
  }

  /// 删除消息(软删占位由 delete 广播落地;这里先行本地标记)
  Future<void> delete(int messageId) async {
    final gen = _buildGeneration;
    final service = ref.read(discourseServiceProvider);
    await service.deleteChatMessage(channelId, messageId);
    if (!ref.mounted || gen != _buildGeneration) return;
    _handleDelete({'deleted_id': messageId});
  }

  /// 恢复自己删除的消息
  Future<void> restore(int messageId) async {
    final service = ref.read(discourseServiceProvider);
    await service.restoreChatMessage(channelId, messageId);
  }

  /// pin/unpin 广播:更新消息 pinned 位(官方 handlePinMessage 口径)
  void _handlePin(Map<String, dynamic> data, {required bool pinned}) {
    final messageId = data['chat_message_id'] as int?;
    if (messageId == null) return;
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;
    final list = [...current.messages];
    list[index] = list[index].copyWith(pinned: pinned);
    state = AsyncData(current.copyWith(messages: list));
  }

  /// 置顶/取消置顶(广播回来 _handlePin 落地;这里先行本地乐观标记)
  Future<void> togglePin(int messageId, {required bool pin}) async {
    final gen = _buildGeneration;
    final service = ref.read(discourseServiceProvider);
    if (pin) {
      await service.pinChatMessage(channelId, messageId);
    } else {
      await service.unpinChatMessage(channelId, messageId);
    }
    if (!ref.mounted || gen != _buildGeneration) return;
    _handlePin({'chat_message_id': messageId}, pinned: pin);
  }

  /// 收藏/取消收藏(无广播事件,本地乐观落地)
  Future<void> toggleBookmark(int messageId) async {
    final current = state.value;
    if (current == null) return;
    final index = current.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;
    final message = current.messages[index];
    final gen = _buildGeneration;
    final service = ref.read(discourseServiceProvider);

    void apply(ChatMessageBookmark? bookmark) {
      final latest = state.value;
      if (latest == null) return;
      final i = latest.messages.indexWhere((m) => m.id == messageId);
      if (i < 0) return;
      final list = [...latest.messages];
      list[i] = list[i].copyWith(bookmark: bookmark);
      state = AsyncData(latest.copyWith(messages: list));
    }

    final existing = message.bookmark;
    if (existing != null) {
      await service.deleteBookmark(existing.id);
      if (!ref.mounted || gen != _buildGeneration) return;
      apply(null);
      // 写穿透:书签列表 Hive 缓存同步删除(全入口统一收口)
      await ref
          .read(bookmarkSyncControllerProvider.notifier)
          .purgeLocal(existing.id);
    } else {
      final id = await service.bookmarkChatMessage(messageId);
      if (!ref.mounted || gen != _buildGeneration) return;
      apply(ChatMessageBookmark(id: id));
      // 写穿透:静默拉书签列表第一页,新书签立刻进本地缓存
      unawaited(
        ref.read(bookmarkSyncControllerProvider.notifier).pullFirstPage(),
      );
    }
  }
}

final chatMessagesProvider = AsyncNotifierProvider.family
    .autoDispose<ChatMessagesNotifier, ChatMessagesState, ChatStreamKey>(
      ChatMessagesNotifier.new,
    );
