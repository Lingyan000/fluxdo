import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/chat/chat_messages_provider.dart';
import 'package:fluxdo/providers/chat/chat_typing_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/message_bus_service_provider.dart';
import 'package:fluxdo/providers/message_bus/models.dart';
import 'package:fluxdo/providers/message_bus/topic_channel_provider.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/message_bus_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/storage/chat_cache_dao.dart';
import 'package:hive_ce/hive.dart';

class _SpyMessageBusService extends Fake implements MessageBusService {
  final Map<String, List<MessageBusCallback>> activeCallbacks = {};
  final Map<String, int> lastMessageIds = {};
  final List<String> unsubscribeLog = [];

  int callbackCount(String channel) => activeCallbacks[channel]?.length ?? 0;

  int get totalCallbackCount =>
      activeCallbacks.values.fold(0, (sum, list) => sum + list.length);

  @override
  void subscribe(
    String channel,
    MessageBusCallback callback, {
    int lastMessageId = -1,
  }) {
    activeCallbacks.putIfAbsent(channel, () => []).add(callback);
    lastMessageIds.putIfAbsent(channel, () => lastMessageId);
  }

  @override
  void subscribeWithMessageId(
    String channel,
    MessageBusCallback callback,
    int messageId,
  ) {
    activeCallbacks.putIfAbsent(channel, () => []).add(callback);
    final prev = lastMessageIds[channel];
    if (prev == null || messageId > prev) {
      lastMessageIds[channel] = messageId;
    }
  }

  @override
  void unsubscribe(String channel, [MessageBusCallback? callback]) {
    unsubscribeLog.add(channel);
    final list = activeCallbacks[channel];
    if (list == null) return;
    if (callback != null) {
      list.remove(callback);
      if (list.isEmpty) {
        activeCallbacks.remove(channel);
        lastMessageIds.remove(channel);
      }
    } else {
      activeCallbacks.remove(channel);
      lastMessageIds.remove(channel);
    }
  }

  @override
  int? lastMessageIdFor(String channel) => lastMessageIds[channel];

  @override
  void advanceLastMessageId(String channel, int messageId) {
    final prev = lastMessageIds[channel];
    if (prev != null && messageId > prev) {
      lastMessageIds[channel] = messageId;
    }
  }

  void emit(String channel, dynamic data, {int messageId = 1}) {
    final callbacks = List<MessageBusCallback>.from(
      activeCallbacks[channel] ?? const [],
    );
    final msg = MessageBusMessage(
      channel: channel,
      messageId: messageId,
      data: data,
    );
    for (final cb in callbacks) {
      cb(msg);
    }
  }
}

class _StubMessageBusInitNotifier extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _MutableCurrentUserNotifier extends CurrentUserNotifier {
  _MutableCurrentUserNotifier(this._initial);

  final User? _initial;

  @override
  Future<User?> build() async => _initial;

  void setUser(User? user) {
    state = AsyncData(user);
  }
}

class _PendingCurrentUserNotifier extends CurrentUserNotifier {
  _PendingCurrentUserNotifier(this._gate);

  final Completer<User?> _gate;

  @override
  Future<User?> build() => _gate.future;
}

class _StubChatChannelsNotifier extends ChatChannelsNotifier {
  @override
  Future<ChatChannelsState> build() async => const ChatChannelsState();
}

class _NoopChatCacheDao extends ChatCacheDao {
  @override
  Future<ChatCacheSnapshot?> readSnapshot(String accountId) async => null;

  @override
  Future<void> writeSnapshot(
    String accountId, {
    int? ownerUserId,
    required List<Map<String, dynamic>> channels,
    List<Map<String, dynamic>> publicChannels = const [],
    required Map<String, dynamic> tracking,
  }) async {}
}

class _MemoryChatCacheDao extends ChatCacheDao {
  final Map<String, ChatCacheSnapshot> _store = {};

  void seed(
    String accountId, {
    int? ownerUserId,
    required List<Map<String, dynamic>> channels,
    List<Map<String, dynamic>> publicChannels = const [],
    Map<String, dynamic> tracking = const {},
  }) {
    _store[accountId] = (
      ownerUserId: ownerUserId,
      channels: channels,
      publicChannels: publicChannels,
      tracking: tracking,
    );
  }

  @override
  Future<ChatCacheSnapshot?> readSnapshot(String accountId) async =>
      _store[accountId];

  @override
  Future<void> writeSnapshot(
    String accountId, {
    int? ownerUserId,
    required List<Map<String, dynamic>> channels,
    List<Map<String, dynamic>> publicChannels = const [],
    required Map<String, dynamic> tracking,
  }) async {
    _store[accountId] = (
      ownerUserId: ownerUserId,
      channels: channels,
      publicChannels: publicChannels,
      tracking: tracking,
    );
  }
}

class _InMemoryHiveBox extends Fake implements Box<Map> {
  final Map<dynamic, Map> _data = {};

  @override
  Map? get(dynamic key, {Map? defaultValue}) => _data[key] ?? defaultValue;

  @override
  Future<void> put(dynamic key, Map value) async {
    _data[key] = Map<dynamic, dynamic>.from(value);
  }

  @override
  Future<void> delete(dynamic key) async {
    _data.remove(key);
  }
}

class _FakeDiscourseService extends Fake implements DiscourseService {
  _FakeDiscourseService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  @override
  Dio get dio => _dio;

  final List<
    ({
      int channelId,
      String message,
      String? stagedId,
      int? inReplyToId,
      int? threadId,
      List<int>? uploadIds,
    })
  >
  sentChatRequests = [];

  Future<PresenceResponse> Function(int topicId)? onGetPresence;
  Future<ChatChannel> Function(int channelId)? onGetChatChannel;
  Future<ChatMessagesResponse> Function(int channelId)? onGetChatMessages;
  Future<ChatMessagesResponse> Function(int channelId, int threadId)?
  onGetChatThreadMessages;
  Future<int?> Function(
    int channelId, {
    required String message,
    String? stagedId,
  })?
  onSendChatMessage;
  Future<Map<String, dynamic>> Function()? onGetMyChatChannelsRaw;

  @override
  Future<PresenceResponse> getPresence(int topicId) =>
      onGetPresence!(topicId);

  @override
  Future<ChatChannel> getChatChannel(int channelId) =>
      onGetChatChannel!(channelId);

  @override
  Future<ChatMessagesResponse> getChatMessages(
    int channelId, {
    String? direction,
    int? targetMessageId,
    bool fetchFromLastRead = false,
    int pageSize = 50,
  }) => onGetChatMessages!(channelId);

  @override
  Future<ChatMessagesResponse> getChatThreadMessages(
    int channelId,
    int threadId, {
    String? direction,
    int? targetMessageId,
    bool fetchFromLastRead = false,
    int pageSize = 50,
  }) => onGetChatThreadMessages!(channelId, threadId);

  @override
  Future<int?> sendChatMessage(
    int channelId, {
    required String message,
    String? stagedId,
    int? inReplyToId,
    int? threadId,
    List<int>? uploadIds,
  }) {
    sentChatRequests.add((
      channelId: channelId,
      message: message,
      stagedId: stagedId,
      inReplyToId: inReplyToId,
      threadId: threadId,
      uploadIds: uploadIds == null ? null : List<int>.from(uploadIds),
    ));
    return onSendChatMessage!(channelId, message: message, stagedId: stagedId);
  }

  @override
  Future<Map<String, dynamic>> getMyChatChannelsRaw() =>
      onGetMyChatChannelsRaw!();
}

User _makeUser(int id, String username) =>
    User(id: id, username: username, trustLevel: 2);

Map<String, dynamic> _dmChannelJson(int id, {String? lastMessageText}) => {
  'id': id,
  'chatable_type': 'DirectMessage',
  'title': 'DM $id',
  if (lastMessageText != null)
    'last_message': {
      'id': id * 100,
      'chat_channel_id': id,
      'message': lastMessageText,
      'cooked': '<p>$lastMessageText</p>',
      'created_at': '2026-12-09T00:00:00.000Z',
    },
  'meta': {
    'message_bus_last_ids': {'new_messages': id * 10},
  },
};

Map<String, dynamic> _channelsPayload({
  List<int> dmIds = const [],
  List<int> publicIds = const [],
  Map<int, String> dmLastMessages = const {},
  Map<int, int> dmUnreadCounts = const {},
}) => {
  'direct_message_channels': [
    for (final id in dmIds)
      _dmChannelJson(id, lastMessageText: dmLastMessages[id]),
  ],
  'public_channels': [
    for (final id in publicIds)
      {
        'id': id,
        'chatable_type': 'Category',
        'title': 'Public $id',
        'meta': {
          'message_bus_last_ids': {'new_messages': id * 10},
        },
      },
  ],
  'tracking': {
    'channel_tracking': <String, dynamic>{
      for (final entry in dmUnreadCounts.entries)
        '${entry.key}': {'unread_count': entry.value, 'mention_count': 0},
    },
  },
  'global_presence_channel_state': <String, dynamic>{},
  'meta': {
    'message_bus_last_ids': {
      'channel_edits': 1,
      'new_channel': 2,
      'user_tracking_state': 3,
    },
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TopicChannelNotifier 异步竞态与退订', () {
    test('getPresence 飞行期间 dispose，恢复后绝不把回调重新挂回 MessageBus', () async {
      final bus = _SpyMessageBusService();
      final presenceGate = Completer<PresenceResponse>();
      final service = _FakeDiscourseService()
        ..onGetPresence = (_) => presenceGate.future;

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );

      const presenceChannel = '/presence/discourse-presence/reply/42';
      final sub = container.listen(topicChannelProvider(42), (_, _) {});
      expect(bus.callbackCount(presenceChannel), 1);

      // 在 getPresence 返回前销毁
      sub.close();
      container.dispose();
      expect(bus.totalCallbackCount, 0);

      // 延迟返回 presence 响应，绝不能重订阅
      presenceGate.complete(
        const PresenceResponse(
          users: [
            TypingUser(id: 2, username: 'bob', avatarTemplate: '/a/{size}.png'),
          ],
          messageId: 99,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(bus.callbackCount(presenceChannel), 0);
      expect(bus.totalCallbackCount, 0);
      expect(bus.lastMessageIdFor(presenceChannel), isNull);
    });

    test('getPresence 飞行期间 invalidate 重建，旧轮次晚返回绝不重挂旧回调', () async {
      final bus = _SpyMessageBusService();
      final gate1 = Completer<PresenceResponse>();
      final gate2 = Completer<PresenceResponse>();
      var call = 0;
      final service = _FakeDiscourseService()
        ..onGetPresence = (_) => (call++ == 0 ? gate1 : gate2).future;
      final notifier = TopicChannelNotifier(42);

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
          topicChannelProvider(42).overrideWith(() => notifier),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      const presenceChannel = '/presence/discourse-presence/reply/42';
      final sub = container.listen(topicChannelProvider(42), (_, _) {});
      expect(call, 1);
      expect(bus.callbackCount(presenceChannel), 1);

      // 触发同一 Notifier 实例重新 build（旧 onDispose 退订第 1 轮，新 build 发起第 2 轮）
      container.invalidate(topicChannelProvider(42));
      container.read(topicChannelProvider(42));
      expect(call, 2);
      expect(bus.callbackCount(presenceChannel), 1);

      // 第 2 轮先返回
      gate2.complete(
        const PresenceResponse(
          users: [
            TypingUser(
              id: 200,
              username: 'new_typer',
              avatarTemplate: '/b/{size}.png',
            ),
          ],
          messageId: 20,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.callbackCount(presenceChannel), 1);
      expect(bus.lastMessageIdFor(presenceChannel), 20);
      expect(
        container.read(topicChannelProvider(42)).typingUsers.map((u) => u.id),
        [200],
      );

      // 第 1 轮晚返回，绝不能覆盖状态或重挂第 1 轮旧回调
      gate1.complete(
        const PresenceResponse(
          users: [
            TypingUser(
              id: 100,
              username: 'stale_typer',
              avatarTemplate: '/a/{size}.png',
            ),
          ],
          messageId: 10,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.callbackCount(presenceChannel), 1);
      expect(
        container.read(topicChannelProvider(42)).typingUsers.map((u) => u.id),
        [200],
      );

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('初始 presence 发布 state 时 listener 同步 refresh，绝不把已退订回调重挂回总线', () async {
      final bus = _SpyMessageBusService();
      final gate1 = Completer<PresenceResponse>();
      final gate2 = Completer<PresenceResponse>();
      var call = 0;
      final service = _FakeDiscourseService();
      service.onGetPresence = (_) => (call++ == 0 ? gate1 : gate2).future;

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      const presenceChannel = '/presence/discourse-presence/reply/42';
      var refreshed = false;
      final sub = container.listen(topicChannelProvider(42), (_, next) {
        if (!refreshed && next.typingUsers.isNotEmpty) {
          refreshed = true;
          container.refresh(topicChannelProvider(42));
        }
      });
      expect(call, 1);
      expect(bus.callbackCount(presenceChannel), 1);

      gate1.complete(
        const PresenceResponse(
          users: [
            TypingUser(id: 2, username: 'bob', avatarTemplate: '/a/{size}.png'),
          ],
          messageId: 99,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(refreshed, isTrue);
      expect(call, 2);
      expect(bus.callbackCount(presenceChannel), 1);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });
  });

  group('ChatMessagesNotifier 异步竞态与 staged Timer 清理', () {
    const streamKey = (channelId: 10, threadId: null, targetMessageId: null);

    test('build 挂起在 Future.wait 期间被 dispose，返回后绝不订阅 MessageBus', () async {
      final bus = _SpyMessageBusService();
      final channelGate = Completer<ChatChannel>();
      final messagesGate = Completer<ChatMessagesResponse>();
      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) => channelGate.future;
      service.onGetChatMessages = (_) => messagesGate.future;

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );

      final sub = container.listen(chatMessagesProvider(streamKey), (_, _) {});
      await Future<void>.delayed(Duration.zero);

      sub.close();
      container.dispose();

      channelGate.complete(
        const ChatChannel(
          id: 10,
          chatableType: 'DirectMessage',
          busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 50),
        ),
      );
      messagesGate.complete(
        const ChatMessagesResponse(
          messages: [],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(bus.totalCallbackCount, 0);
    });

    test('build 期间 invalidate 重建，旧轮次晚返回绝不泄漏或覆写新订阅', () async {
      final bus = _SpyMessageBusService();
      final channelGates = [Completer<ChatChannel>(), Completer<ChatChannel>()];
      final msgGates = [
        Completer<ChatMessagesResponse>(),
        Completer<ChatMessagesResponse>(),
      ];
      var chCall = 0;
      var msgCall = 0;
      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) => channelGates[chCall++].future;
      service.onGetChatMessages = (_) => msgGates[msgCall++].future;

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(chatMessagesProvider(streamKey), (_, _) {});
      await Future<void>.delayed(Duration.zero);

      container.invalidate(chatMessagesProvider(streamKey));
      await Future<void>.delayed(Duration.zero);

      // 第 2 轮先完成
      channelGates[1].complete(
        const ChatChannel(
          id: 10,
          chatableType: 'DirectMessage',
          busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 200),
        ),
      );
      msgGates[1].complete(
        const ChatMessagesResponse(
          messages: [],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        ),
      );
      await container.read(chatMessagesProvider(streamKey).future);
      expect(bus.callbackCount('/chat/10'), 1);

      // 第 1 轮晚返回，不能新增回调也不能覆盖旧引用造成泄漏
      channelGates[0].complete(
        const ChatChannel(
          id: 10,
          chatableType: 'DirectMessage',
          busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 100),
        ),
      );
      msgGates[0].complete(
        const ChatMessagesResponse(
          messages: [],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.callbackCount('/chat/10'), 1);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    testWidgets('staged 10s 兜底 Timer 在广播对账与 dispose 时均正确取消', (
      tester,
    ) async {
      PreloadedDataService().debugSeed(loaded: true);
      addTearDown(PreloadedDataService().reset);

      final bus = _SpyMessageBusService();
      var nextId = 500;
      String? lastStagedId;
      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatMessages = (_) async => const ChatMessagesResponse(
        messages: [],
        canLoadMorePast: false,
        canLoadMoreFuture: false,
      );
      service.onSendChatMessage = (_, {required message, stagedId}) async {
        lastStagedId = stagedId;
        return ++nextId;
      };

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(chatMessagesProvider(streamKey), (_, _) {});
      await container.read(chatMessagesProvider(streamKey).future);
      final notifier = container.read(chatMessagesProvider(streamKey).notifier);

      // 第 1 条消息：收到 sent 广播对账后立即取消对应 10s 兜底 Timer
      await notifier.send('hello');
      expect(notifier.debugStagedFallbackTimerCount, 1);
      final firstStagedId = lastStagedId!;
      bus.emit('/chat/10', {
        'type': 'sent',
        'staged_id': firstStagedId,
        'chat_message': {
          'id': 501,
          'chat_channel_id': 10,
          'message': 'hello',
          'cooked': '<p>hello</p>',
        },
      });
      expect(notifier.debugStagedFallbackTimerCount, 0);

      // 第 2 条消息：未等到广播直接 dispose，onDispose 必须取消 10s Timer 且退订
      await notifier.send('world');
      expect(notifier.debugStagedFallbackTimerCount, 1);

      sub.close();
      disposed = true;
      container.dispose();
      expect(notifier.debugStagedFallbackTimerCount, 0);
      expect(bus.totalCallbackCount, 0);

      // 推进超过 10s 验证无残留 Timer、无 UnmountedRefException
      await tester.pump(const Duration(seconds: 11));
    });

    test('cook 挂起期间同账号刷新消息流，放行 cook 后仍精确发送 1 次 REST 且消息不丢失', () async {
      final bus = _SpyMessageBusService();
      final cookEntered = Completer<void>();
      final cookGate = Completer<String?>();
      var loadCount = 0;
      var sendCalls = 0;
      String? sentText;
      String? sentStagedId;

      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatMessages = (_) async {
        final current = ++loadCount;
        return ChatMessagesResponse(
          messages: current == 1
              ? const []
              : const [
                  ChatMessage(
                    id: 100,
                    channelId: 10,
                    message: 'history',
                    cooked: '<p>history</p>',
                  ),
                ],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        );
      };
      service.onSendChatMessage = (_, {required message, stagedId}) async {
        sendCalls++;
        sentText = message;
        sentStagedId = stagedId;
        return 901;
      };

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
          chatMessagesProvider(streamKey).overrideWith(
            () => ChatMessagesNotifier(
              streamKey,
              cook: (raw) {
                if (!cookEntered.isCompleted) cookEntered.complete();
                return cookGate.future;
              },
            ),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(chatMessagesProvider(streamKey), (_, _) {});
      await container.read(chatMessagesProvider(streamKey).future);
      final firstNotifier = container.read(
        chatMessagesProvider(streamKey).notifier,
      );

      // 发起发送并卡在 cook()
      final sendFuture = firstNotifier.send('important message');
      await cookEntered.future;

      // cook 挂起期间同账号刷新消息流（旧 Notifier 卸载、新 Notifier 接管）
      container.invalidate(chatMessagesProvider(streamKey));
      final refreshed = await container.read(
        chatMessagesProvider(streamKey).future,
      );
      expect(loadCount, 2);
      expect(refreshed.messages.map((m) => m.id), [100]);

      // 放行 cook：不得静默丢消息，必须发出 1 次 REST 并把 staged 挂到新活跃列表
      cookGate.complete('<p>important message</p>');
      await sendFuture;

      expect(sendCalls, 1);
      expect(sentText, 'important message');
      expect(sentStagedId, isNotNull);

      final activeState = container.read(chatMessagesProvider(streamKey)).value!;
      expect(
        activeState.messages.any(
          (m) =>
              m.stagedId == sentStagedId &&
              m.message == 'important message' &&
              m.sendState == ChatMessageSendState.staged,
        ),
        isTrue,
      );
      final activeNotifier = container.read(
        chatMessagesProvider(streamKey).notifier,
      );
      expect(activeNotifier.debugStagedFallbackTimerCount, 1);

      // 收到 sent 广播后原地转正并取消 10s 兜底 Timer
      bus.emit('/chat/10', {
        'type': 'sent',
        'staged_id': sentStagedId,
        'chat_message': {
          'id': 901,
          'chat_channel_id': 10,
          'message': 'important message',
          'cooked': '<p>important message</p>',
        },
      });
      expect(activeNotifier.debugStagedFallbackTimerCount, 0);
      expect(
        container
            .read(chatMessagesProvider(streamKey))
            .value!
            .messages
            .any((m) => m.id == 901 && m.sendState == ChatMessageSendState.sent),
        isTrue,
      );

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('cook 挂起期间同账号刷新且发送失败保留可重试态；切换账号则中止绝不跨号发送', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(1, 'alice'));
      final cookEntered1 = Completer<void>();
      final cookGate1 = Completer<String?>();
      final cookEntered2 = Completer<void>();
      final cookGate2 = Completer<String?>();
      var cookCalls = 0;
      var sendCalls = 0;

      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatMessages = (_) async => const ChatMessagesResponse(
        messages: [],
        canLoadMorePast: false,
        canLoadMoreFuture: false,
      );
      service.onSendChatMessage = (_, {required message, stagedId}) async {
        sendCalls++;
        throw Exception('send failed');
      };

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatMessagesProvider(streamKey).overrideWith(
            () => ChatMessagesNotifier(
              streamKey,
              cook: (raw) {
                final idx = cookCalls++;
                if (idx == 0) {
                  if (!cookEntered1.isCompleted) cookEntered1.complete();
                  return cookGate1.future;
                }
                if (!cookEntered2.isCompleted) cookEntered2.complete();
                return cookGate2.future;
              },
            ),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(chatMessagesProvider(streamKey), (_, _) {});
      await container.read(currentUserProvider.future);
      await container.read(chatMessagesProvider(streamKey).future);

      // 场景 1：同账号刷新 + REST 失败，新列表保留 failed 消息供用户重试
      final sendFuture1 = container
          .read(chatMessagesProvider(streamKey).notifier)
          .send('retry me');
      await cookEntered1.future;
      container.invalidate(chatMessagesProvider(streamKey));
      await container.read(chatMessagesProvider(streamKey).future);

      cookGate1.complete('<p>retry me</p>');
      await sendFuture1;

      expect(sendCalls, 1);
      final afterFail = container.read(chatMessagesProvider(streamKey)).value!;
      expect(
        afterFail.messages.any(
          (m) =>
              m.message == 'retry me' &&
              m.sendState == ChatMessageSendState.failed,
        ),
        isTrue,
      );

      // 场景 2：cook 挂起期间切换账号到 bob，放行 cook 后必须中止，绝不跨账号发送
      final sendFuture2 = container
          .read(chatMessagesProvider(streamKey).notifier)
          .send('alice secret');
      await cookEntered2.future;
      userNotifier.setUser(_makeUser(2, 'bob'));

      cookGate2.complete('<p>alice secret</p>');
      await sendFuture2;

      expect(sendCalls, 1);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('刷新挂起期间放行 cook 且 REST 先失败，随后刷新返回远端列表仍保留失败消息与重试态', () async {
      final bus = _SpyMessageBusService();
      final cookEntered = Completer<void>();
      final cookGate = Completer<String?>();
      final refreshEntered = Completer<void>();
      final refreshGate = Completer<ChatMessagesResponse>();
      var loadCount = 0;
      var sendCalls = 0;

      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatMessages = (_) {
        final current = ++loadCount;
        if (current == 1) {
          return Future.value(
            const ChatMessagesResponse(
              messages: [],
              canLoadMorePast: false,
              canLoadMoreFuture: false,
            ),
          );
        }
        if (current == 2) {
          if (!refreshEntered.isCompleted) refreshEntered.complete();
          return refreshGate.future;
        }
        return Future.value(
          const ChatMessagesResponse(
            messages: [
              ChatMessage(
                id: 200,
                channelId: 10,
                message: 'remote msg',
                cooked: '<p>remote msg</p>',
              ),
            ],
            canLoadMorePast: false,
            canLoadMoreFuture: false,
          ),
        );
      };
      service.onSendChatMessage = (_, {required message, stagedId}) async {
        sendCalls++;
        throw Exception('network timeout');
      };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
          chatMessagesProvider(streamKey).overrideWith(
            () => ChatMessagesNotifier(
              streamKey,
              cook: (_) {
                if (!cookEntered.isCompleted) cookEntered.complete();
                return cookGate.future;
              },
            ),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(chatMessagesProvider(streamKey), (_, _) {});
      await container.read(currentUserProvider.future);
      await container.read(chatMessagesProvider(streamKey).future);

      // 1. 发起发送并挂在 cook()
      final sendFuture = container
          .read(chatMessagesProvider(streamKey).notifier)
          .send('unsent draft');
      await cookEntered.future;

      // 2. 触发同账号刷新，但刷新请求先挂起在远端拉取中
      container.invalidate(chatMessagesProvider(streamKey));
      final refreshFuture = container.read(
        chatMessagesProvider(streamKey).future,
      );
      await refreshEntered.future;
      expect(container.read(chatMessagesProvider(streamKey)).isLoading, isTrue);

      // 3. 刷新尚未完成时放行 cook，且 REST 发送先失败
      cookGate.complete('<p>unsent draft</p>');
      await sendFuture;
      expect(sendCalls, 1);

      // 4. 随后放行刷新返回远端列表，失败消息（正文 + 重试态）必须被合并保留
      refreshGate.complete(
        const ChatMessagesResponse(
          messages: [
            ChatMessage(
              id: 200,
              channelId: 10,
              message: 'remote msg',
              cooked: '<p>remote msg</p>',
            ),
          ],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        ),
      );
      final finalState = await refreshFuture;
      expect(finalState.messages.any((m) => m.id == 200), isTrue);
      final failedMsg = finalState.messages
          .where(
            (m) =>
                m.message == 'unsent draft' &&
                m.sendState == ChatMessageSendState.failed,
          )
          .toList();
      expect(failedMsg, hasLength(1));
      expect(failedMsg.single.stagedId, isNotNull);

      // 5. 手动移除失败消息后再刷新，不再复活
      container
          .read(chatMessagesProvider(streamKey).notifier)
          .removeStaged(failedMsg.single.stagedId!);
      container.invalidate(chatMessagesProvider(streamKey));
      final afterRemove = await container.read(
        chatMessagesProvider(streamKey).future,
      );
      expect(
        afterRemove.messages.any((m) => m.message == 'unsent draft'),
        isFalse,
      );

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('初始 currentUserProvider 为 AsyncLoading 时先放行 cook 绝不抢发 REST，待解析登出/切号后彻底中止且无暂存泄漏', () async {
      // 子场景 A：先放行 cook()、保持用户查询门关闭 → REST 次数必须仍为 0；随后解析为登出 null → 仍为 0 且无暂存泄漏
      {
        final bus = _SpyMessageBusService();
        final userGate = Completer<User?>();
        final cookEntered = Completer<void>();
        final cookGate = Completer<String?>();
        var sendCalls = 0;

        final service = _FakeDiscourseService();
        service.onGetChatChannel = (_) async => const ChatChannel(
          id: 10,
          chatableType: 'DirectMessage',
          busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
        );
        service.onGetChatMessages = (_) async => const ChatMessagesResponse(
          messages: [],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        );
        service.onSendChatMessage = (_, {required message, stagedId}) async {
          sendCalls++;
          return 902;
        };

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            messageBusServiceProvider.overrideWithValue(bus),
            discourseServiceProvider.overrideWithValue(service),
            messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
            chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
            currentUserProvider.overrideWith(
              () => _PendingCurrentUserNotifier(userGate),
            ),
            chatMessagesProvider(streamKey).overrideWith(
              () => ChatMessagesNotifier(
                streamKey,
                cook: (_) {
                  if (!cookEntered.isCompleted) cookEntered.complete();
                  return cookGate.future;
                },
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final sub = container.listen(
          chatMessagesProvider(streamKey),
          (_, _) {},
        );
        addTearDown(sub.close);
        await container.read(chatMessagesProvider(streamKey).future);
        expect(container.read(currentUserProvider).isLoading, isTrue);
        expect(container.read(currentUserProvider).hasValue, isFalse);

        final sendFuture = container
            .read(chatMessagesProvider(streamKey).notifier)
            .send('from logged out');
        await cookEntered.future;

        // 先放行 cook()，同时保持 userGate 关闭：身份未解析前绝不发 REST、绝不写暂存池
        cookGate.complete('<p>from logged out</p>');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(sendCalls, 0);
        expect(debugPendingChatMessageCount(container), 0);

        // 再让用户查询解析为明确登出 null：sendFuture 正常中止，绝不发 REST 且无暂存泄漏
        userGate.complete(null);
        await sendFuture;
        expect(sendCalls, 0);
        expect(debugPendingChatMessageCount(container), 0);
      }

      // 子场景 B：先放行 cook()、保持用户查询门关闭 → 推进 AuthSession 切号并解析为新用户 B → 绝不跨号发 REST
      {
        final bus = _SpyMessageBusService();
        final userGate = Completer<User?>();
        final cookEntered = Completer<void>();
        final cookGate = Completer<String?>();
        var sendCalls = 0;

        final service = _FakeDiscourseService();
        service.onGetChatChannel = (_) async => const ChatChannel(
          id: 10,
          chatableType: 'DirectMessage',
          busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
        );
        service.onGetChatMessages = (_) async => const ChatMessagesResponse(
          messages: [],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        );
        service.onSendChatMessage = (_, {required message, stagedId}) async {
          sendCalls++;
          return 901;
        };

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            messageBusServiceProvider.overrideWithValue(bus),
            discourseServiceProvider.overrideWithValue(service),
            messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
            chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
            currentUserProvider.overrideWith(
              () => _PendingCurrentUserNotifier(userGate),
            ),
            chatMessagesProvider(streamKey).overrideWith(
              () => ChatMessagesNotifier(
                streamKey,
                cook: (_) {
                  if (!cookEntered.isCompleted) cookEntered.complete();
                  return cookGate.future;
                },
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final sub = container.listen(
          chatMessagesProvider(streamKey),
          (_, _) {},
        );
        addTearDown(sub.close);
        await container.read(chatMessagesProvider(streamKey).future);
        expect(container.read(currentUserProvider).isLoading, isTrue);

        final sendFuture = container
            .read(chatMessagesProvider(streamKey).notifier)
            .send('from old session');
        await cookEntered.future;

        cookGate.complete('<p>from old session</p>');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(sendCalls, 0);
        expect(debugPendingChatMessageCount(container), 0);

        AuthSession().advance();
        userGate.complete(_makeUser(202, 'bob'));
        await sendFuture;
        expect(sendCalls, 0);
        expect(debugPendingChatMessageCount(container), 0);
      }
    });

    test('A 发送失败并退出频道后登出，重开任何频道前暂存池立即清空且容器 dispose 后无监听残留', () async {
      for (final useAuthAdvance in [true, false]) {
        final baseListeners = debugPendingChatStoreGenerationListenerCount;
        final bus = _SpyMessageBusService();
        final userNotifier = _MutableCurrentUserNotifier(_makeUser(1, 'alice'));

        final service = _FakeDiscourseService();
        service.onGetChatChannel = (_) async => const ChatChannel(
          id: 10,
          chatableType: 'DirectMessage',
          busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
        );
        service.onGetChatMessages = (_) async => const ChatMessagesResponse(
          messages: [],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        );
        service.onSendChatMessage = (_, {required message, stagedId}) async {
          throw Exception('send failed');
        };

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            messageBusServiceProvider.overrideWithValue(bus),
            discourseServiceProvider.overrideWithValue(service),
            messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
            chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
            currentUserProvider.overrideWith(() => userNotifier),
            chatMessagesProvider(streamKey).overrideWith(
              () => ChatMessagesNotifier(
                streamKey,
                cook: (raw) async => '<p>$raw</p>',
              ),
            ),
          ],
        );

        final sub = container.listen(
          chatMessagesProvider(streamKey),
          (_, _) {},
        );
        await container.read(currentUserProvider.future);
        await container.read(chatMessagesProvider(streamKey).future);

        // 1. 发送失败，写入暂存池
        await container
            .read(chatMessagesProvider(streamKey).notifier)
            .send('secret failed draft');
        expect(debugPendingChatMessageCount(container), 1);
        expect(
          debugPendingChatMessageTexts(container),
          contains('secret failed draft'),
        );
        expect(
          debugPendingChatStoreGenerationListenerCount,
          baseListeners + 1,
        );

        // 2. 退出频道触发 autoDispose（不再持有 chatMessagesProvider）
        sub.close();
        await Future<void>.delayed(Duration.zero);
        expect(container.read(chatMessagesProvider(streamKey).exists), isFalse);
        expect(debugPendingChatMessageCount(container), 1);

        // 3. 触发登出（分别验证 AuthSession().advance() 与 currentUserProvider 置 null）
        if (useAuthAdvance) {
          AuthSession().advance();
        } else {
          userNotifier.setUser(null);
        }

        // 4. 在重新打开任何频道之前，直接断言暂存池已立即清空、不再持有 A 的失败正文
        expect(container.read(chatMessagesProvider(streamKey).exists), isFalse);
        expect(debugPendingChatMessageCount(container), 0);
        expect(debugPendingChatMessageTexts(container), isEmpty);

        // 5. 容器 dispose 后 AuthSession.generationChanges 监听彻底解绑，无残留
        container.dispose();
        expect(debugPendingChatStoreGenerationListenerCount, baseListeners);
        AuthSession().advance();
      }
    });

    test('携带 uploadIds 与 inReplyToId 的纯附件消息刷新期间失败，刷新恢复后 resend 原样携带全部参数且成功后清理暂存', () async {
      const threadStreamKey = (
        channelId: 10,
        threadId: 77,
        targetMessageId: null,
      );
      final bus = _SpyMessageBusService();
      final cookEntered = Completer<void>();
      final cookGate = Completer<String?>();
      final refreshEntered = Completer<void>();
      final refreshGate = Completer<ChatMessagesResponse>();
      var loadCount = 0;
      var attempt = 0;

      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatThreadMessages = (_, _) {
        final current = ++loadCount;
        if (current == 1) {
          return Future.value(
            const ChatMessagesResponse(
              messages: [],
              canLoadMorePast: false,
              canLoadMoreFuture: false,
            ),
          );
        }
        if (!refreshEntered.isCompleted) refreshEntered.complete();
        return refreshGate.future;
      };
      service.onSendChatMessage = (_, {required message, stagedId}) async {
        attempt++;
        if (attempt == 1) {
          throw Exception('first send failed');
        }
        return 955;
      };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
          chatMessagesProvider(threadStreamKey).overrideWith(
            () => ChatMessagesNotifier(
              threadStreamKey,
              cook: (_) {
                if (!cookEntered.isCompleted) cookEntered.complete();
                return cookGate.future;
              },
            ),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(
        chatMessagesProvider(threadStreamKey),
        (_, _) {},
      );
      await container.read(currentUserProvider.future);
      await container.read(chatMessagesProvider(threadStreamKey).future);

      // 1. 发送纯附件（空正文）+ 回复目标 55 + 附件 ID [101, 102]
      final mutableUploads = <int>[101, 102];
      final sendFuture = container
          .read(chatMessagesProvider(threadStreamKey).notifier)
          .send('', inReplyToId: 55, uploadIds: mutableUploads);
      await cookEntered.future;
      // 模拟输入组件在首次发送受理后立即清空外部附件列表
      mutableUploads.clear();

      // 2. 触发同账号刷新并挂起在远端拉取
      container.invalidate(chatMessagesProvider(threadStreamKey));
      final refreshFuture = container.read(
        chatMessagesProvider(threadStreamKey).future,
      );
      await refreshEntered.future;

      // 3. 刷新挂起期间放行 cook，首次 REST 失败
      cookGate.complete('');
      await sendFuture;
      expect(service.sentChatRequests, hasLength(1));

      // 4. 刷新完成，验证失败行被暂存恢复保留
      refreshGate.complete(
        const ChatMessagesResponse(
          messages: [
            ChatMessage(
              id: 300,
              channelId: 10,
              message: 'existing reply',
              cooked: '<p>existing reply</p>',
              threadId: 77,
            ),
          ],
          canLoadMorePast: false,
          canLoadMoreFuture: false,
        ),
      );
      final refreshedState = await refreshFuture;
      final failedRows = refreshedState.messages
          .where((m) => m.sendState == ChatMessageSendState.failed)
          .toList();
      expect(failedRows, hasLength(1));
      final stagedId = failedRows.single.stagedId!;

      // 5. 点击重试：第二次 REST 必须原样携带首次发送的 message / uploadIds / inReplyToId / threadId
      await container
          .read(chatMessagesProvider(threadStreamKey).notifier)
          .resend(stagedId);
      expect(service.sentChatRequests, hasLength(2));
      final firstReq = service.sentChatRequests[0];
      final secondReq = service.sentChatRequests[1];
      expect(secondReq.message, firstReq.message);
      expect(secondReq.message, '');
      expect(secondReq.uploadIds, [101, 102]);
      expect(secondReq.uploadIds, firstReq.uploadIds);
      expect(secondReq.inReplyToId, 55);
      expect(secondReq.inReplyToId, firstReq.inReplyToId);
      expect(secondReq.threadId, 77);
      expect(secondReq.threadId, firstReq.threadId);
      expect(secondReq.stagedId, stagedId);

      // 6. 收到 thread 通道 sent 广播对账后，消息转正且暂存条目与兜底 Timer 全部清理干净
      bus.emit('/chat/10/thread/77', {
        'type': 'sent',
        'staged_id': stagedId,
        'chat_message': {
          'id': 955,
          'chat_channel_id': 10,
          'thread_id': 77,
          'message': '',
          'cooked': '<p></p>',
        },
      });
      expect(debugPendingChatMessageCount(container), 0);
      expect(
        container
            .read(chatMessagesProvider(threadStreamKey).notifier)
            .debugStagedFallbackTimerCount,
        0,
      );
      expect(
        container
            .read(chatMessagesProvider(threadStreamKey))
            .value!
            .messages
            .any((m) => m.id == 955 && m.sendState == ChatMessageSendState.sent),
        isTrue,
      );

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('send 发布 staged 占位时监听器同步推进会话代，绝不发起 REST 且暂存池保持清空', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(101, 'alice'));
      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatMessages = (_) async => const ChatMessagesResponse(
        messages: [],
        canLoadMorePast: false,
        canLoadMoreFuture: false,
      );
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatMessagesProvider(streamKey).overrideWith(
            () => ChatMessagesNotifier(
              streamKey,
              cook: (raw) async => '<p>$raw</p>',
            ),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      var advancedOnStaged = false;
      final sub = container.listen(
        chatMessagesProvider(streamKey),
        (prev, next) {
          final hasStaged =
              next.value?.messages.any(
                (m) => m.sendState == ChatMessageSendState.staged,
              ) ??
              false;
          if (hasStaged && !advancedOnStaged) {
            advancedOnStaged = true;
            AuthSession().advance();
          }
        },
        fireImmediately: true,
      );
      await container.read(currentUserProvider.future);
      await container.read(chatMessagesProvider(streamKey).future);

      await container
          .read(chatMessagesProvider(streamKey).notifier)
          .send('sync-reenter-logout');

      expect(advancedOnStaged, isTrue);
      expect(service.sentChatRequests, isEmpty);
      expect(debugPendingChatMessageCount(container), 0);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('会话换代清池后对旧界面失败行调用 resend 绝不回写暂存池且绝不发起 REST', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(101, 'alice'));
      var shouldFail = true;
      final service = _FakeDiscourseService();
      service.onGetChatChannel = (_) async => const ChatChannel(
        id: 10,
        chatableType: 'DirectMessage',
        busLastIds: ChatChannelBusLastIds(channelMessageBusLastId: 10),
      );
      service.onGetChatMessages = (_) async => const ChatMessagesResponse(
        messages: [],
        canLoadMorePast: false,
        canLoadMoreFuture: false,
      );
      service.onSendChatMessage = (_, {required message, stagedId}) async {
        if (shouldFail) {
          throw Exception('network down');
        }
        return 700;
      };
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          chatChannelsProvider.overrideWith(_StubChatChannelsNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatMessagesProvider(streamKey).overrideWith(
            () => ChatMessagesNotifier(
              streamKey,
              cook: (raw) async => '<p>$raw</p>',
            ),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      final sub = container.listen(
        chatMessagesProvider(streamKey),
        (_, _) {},
        fireImmediately: true,
      );
      await container.read(currentUserProvider.future);
      await container.read(chatMessagesProvider(streamKey).future);

      // 1. A 发送携带附件的消息失败，界面与暂存池都留存该失败条目
      await container
          .read(chatMessagesProvider(streamKey).notifier)
          .send(
            'alice secret draft',
            uploadIds: [301, 302],
            inReplyToId: 88,
          );
      expect(service.sentChatRequests, hasLength(1));
      expect(debugPendingChatMessageCount(container), 1);
      final failedStagedId = container
          .read(chatMessagesProvider(streamKey))
          .value!
          .messages
          .singleWhere((m) => m.sendState == ChatMessageSendState.failed)
          .stagedId!;

      // 2. 推进会话代清空暂存池（模拟登出/切号，但旧频道界面行尚未被销毁）
      AuthSession().advance();
      expect(debugPendingChatMessageCount(container), 0);

      // 3. 此时即使对旧界面失败行点击 resend，也必须拒绝写回暂存池且绝不再发 REST
      shouldFail = false;
      await container
          .read(chatMessagesProvider(streamKey).notifier)
          .resend(failedStagedId);
      expect(service.sentChatRequests, hasLength(1));
      expect(debugPendingChatMessageCount(container), 0);
      expect(debugPendingChatMessageTexts(container), isEmpty);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });
  });

  group('ChatChannelsNotifier 精确退订与异步竞态', () {
    test('切换账号与登出时按保存的真实频道名精确退订 user-tracking-state', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(101, 'alice'));
      var currentPayload = _channelsPayload(dmIds: [11], publicIds: [22]);
      final service = _FakeDiscourseService()
        ..onGetMyChatChannelsRaw = () async => currentPayload;

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatChannelsProvider.overrideWith(
            () => ChatChannelsNotifier(cacheDao: _NoopChatCacheDao()),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(chatChannelsProvider, (_, _) {});
      addTearDown(sub.close);
      await container.read(chatChannelsProvider.future);

      expect(bus.callbackCount('/chat/user-tracking-state/101'), 1);
      expect(bus.callbackCount('/chat/new-channel'), 1);
      expect(bus.callbackCount('/chat/channel-edits'), 1);
      expect(bus.callbackCount('/chat/11/new-messages'), 1);
      expect(bus.callbackCount('/chat/22/new-messages'), 1);

      // 切换账号到 bob (id=202)：必须退订 101 的真实频道名而不是 202
      currentPayload = _channelsPayload(dmIds: [33]);
      userNotifier.setUser(_makeUser(202, 'bob'));
      await container.read(chatChannelsProvider.future);

      expect(bus.callbackCount('/chat/user-tracking-state/101'), 0);
      expect(bus.callbackCount('/chat/11/new-messages'), 0);
      expect(bus.callbackCount('/chat/22/new-messages'), 0);
      expect(bus.callbackCount('/chat/user-tracking-state/202'), 1);
      expect(bus.callbackCount('/chat/33/new-messages'), 1);

      // 登出（currentUser 变为 null）：仍按保存的真实频道名精确退订 202
      userNotifier.setUser(null);
      await container.read(chatChannelsProvider.future);

      expect(bus.callbackCount('/chat/user-tracking-state/202'), 0);
      expect(bus.totalCallbackCount, 0);
    });

    test('getMyChatChannelsRaw 在途期间登出，旧响应返回后绝不挂回订阅', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(101, 'alice'));
      final rawGate = Completer<Map<String, dynamic>>();
      final service = _FakeDiscourseService()
        ..onGetMyChatChannelsRaw = () => rawGate.future;

      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatChannelsProvider.overrideWith(
            () => ChatChannelsNotifier(cacheDao: _NoopChatCacheDao()),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(chatChannelsProvider, (_, _) {});
      addTearDown(sub.close);
      await Future<void>.delayed(Duration.zero);

      // 请求在途时登出
      userNotifier.setUser(null);
      await container.read(chatChannelsProvider.future);
      expect(bus.totalCallbackCount, 0);

      // 旧账号请求晚返回，绝不能把旧回调挂到 MessageBus
      rawGate.complete(_channelsPayload(dmIds: [11]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.totalCallbackCount, 0);
    });

    test('账号 A 加载私信后切到账号 B 且 B 网络失败，A 的私信频道与最后一条消息均不可见', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(101, 'alice'));
      var failNetwork = false;
      final service = _FakeDiscourseService();
      service.onGetMyChatChannelsRaw = () async {
        if (failNetwork) {
          throw Exception('network down');
        }
        return _channelsPayload(
          dmIds: [11],
          publicIds: [22],
          dmLastMessages: {11: 'alice-private-secret'},
          dmUnreadCounts: {11: 3},
        );
      };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatChannelsProvider.overrideWith(
            () => ChatChannelsNotifier(cacheDao: _NoopChatCacheDao()),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(chatChannelsProvider, (_, _) {});
      addTearDown(sub.close);

      // 账号 A 加载成功，包含私信频道 11、私密内容与未读数 3
      final aliceState = await container.read(chatChannelsProvider.future);
      expect(aliceState.accountKey, '101:alice');
      expect(aliceState.directMessageChannels.map((c) => c.id), [11]);
      expect(
        aliceState.directMessageChannels.single.lastMessage?.message,
        'alice-private-secret',
      );
      expect(container.read(chatTotalUnreadProvider), 3);

      // 切换到账号 B（无本地缓存）且 B 的网络请求失败
      failNetwork = true;
      userNotifier.setUser(_makeUser(202, 'bob'));
      await expectLater(
        container.read(chatChannelsProvider.future),
        throwsA(isA<Exception>()),
      );

      final bobAsync = container.read(chatChannelsProvider);
      expect(bobAsync.hasError, isTrue);
      expect(
        bobAsync.when(
          data: (_) => 'data',
          loading: () => 'loading',
          error: (_, _) => 'error',
        ),
        'error',
      );
      final leakedDms = bobAsync.value?.directMessageChannels ?? const [];
      final leakedPublics = bobAsync.value?.publicChannels ?? const [];
      expect(leakedDms, isEmpty);
      expect(leakedPublics, isEmpty);
      expect(
        leakedDms.any(
          (c) =>
              c.id == 11 || c.lastMessage?.message == 'alice-private-secret',
        ),
        isFalse,
      );
      expect(container.read(chatTotalUnreadProvider), 0);
      expect(bus.callbackCount('/chat/user-tracking-state/101'), 0);
      expect(bus.totalCallbackCount, 0);
    });

    test('账号 A 加载私信后切到账号 B（B 有本地快照）且 B 网络失败，仅回退展示 B 自己的快照', () async {
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(_makeUser(101, 'alice'));
      final cacheDao = _MemoryChatCacheDao()
        ..seed(
          'bob',
          ownerUserId: 202,
          channels: [_dmChannelJson(33, lastMessageText: 'bob-cached-msg')],
          tracking: {
            '33': {'unread_count': 2, 'mention_count': 0},
          },
        );

      final bobRequestAttempted = Completer<void>();
      var isBobPhase = false;
      final service = _FakeDiscourseService();
      service.onGetMyChatChannelsRaw = () async {
        if (isBobPhase) {
          if (!bobRequestAttempted.isCompleted) {
            bobRequestAttempted.complete();
          }
          throw Exception('offline');
        }
        return _channelsPayload(
          dmIds: [11],
          dmLastMessages: {11: 'alice-private-secret'},
          dmUnreadCounts: {11: 5},
        );
      };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatChannelsProvider.overrideWith(
            () => ChatChannelsNotifier(cacheDao: cacheDao),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(chatChannelsProvider, (_, _) {});
      addTearDown(sub.close);

      final aliceState = await container.read(chatChannelsProvider.future);
      expect(aliceState.directMessageChannels.map((c) => c.id), [11]);
      expect(container.read(chatTotalUnreadProvider), 5);

      // 切到 B：网络抛错，但 B 拥有自己的本地快照
      isBobPhase = true;
      userNotifier.setUser(_makeUser(202, 'bob'));
      await bobRequestAttempted.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final bobAsync = container.read(chatChannelsProvider);
      expect(bobAsync.hasError, isFalse);
      final bobState = bobAsync.requireValue;
      expect(bobState.accountKey, '202:bob');
      expect(bobState.directMessageChannels.map((c) => c.id), [33]);
      expect(
        bobState.directMessageChannels.single.lastMessage?.message,
        'bob-cached-msg',
      );
      expect(
        bobState.directMessageChannels.any(
          (c) =>
              c.id == 11 || c.lastMessage?.message == 'alice-private-secret',
        ),
        isFalse,
      );
      expect(container.read(chatTotalUnreadProvider), 2);
      expect(bus.callbackCount('/chat/user-tracking-state/101'), 0);
    });

    test('同名异号（A id=1 与 B id=2 同名 same_name）写入快照后切 B 且网络失败，加载期与失败后均不可见 A 私信', () async {
      final boxes = <String, _InMemoryHiveBox>{};
      final cacheDao = ChatCacheDao(
        boxFactory: (accountId) async =>
            boxes.putIfAbsent(accountId, _InMemoryHiveBox.new),
      );
      final bus = _SpyMessageBusService();
      final userNotifier = _MutableCurrentUserNotifier(
        _makeUser(1, 'same_name'),
      );
      final bobRequestArrived = Completer<void>();
      final bobNetworkGate = Completer<Map<String, dynamic>>();
      var isBobPhase = false;

      final service = _FakeDiscourseService();
      service.onGetMyChatChannelsRaw = () {
        if (isBobPhase) {
          if (!bobRequestArrived.isCompleted) {
            bobRequestArrived.complete();
          }
          return bobNetworkGate.future;
        }
        return Future.value(
          _channelsPayload(
            dmIds: [11],
            dmLastMessages: {11: 'alice-same-name-secret'},
            dmUnreadCounts: {11: 4},
          ),
        );
      };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(() => userNotifier),
          chatChannelsProvider.overrideWith(
            () => ChatChannelsNotifier(cacheDao: cacheDao),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(chatChannelsProvider, (_, _) {});
      addTearDown(sub.close);

      // 1. 用户 A（id=1, username='same_name'）加载成功并写入带 ownerUserId=1 的磁盘快照
      final aliceState = await container.read(chatChannelsProvider.future);
      expect(aliceState.accountKey, '1:same_name');
      expect(
        aliceState.directMessageChannels.single.lastMessage?.message,
        'alice-same-name-secret',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final persisted = await cacheDao.readSnapshot('same_name');
      expect(persisted, isNotNull);
      expect(persisted!.ownerUserId, 1);

      // 2. 切换为同名异号用户 B（id=2, username='same_name'），挂起 B 的网络请求
      isBobPhase = true;
      userNotifier.setUser(_makeUser(2, 'same_name'));
      final bobFuture = container.read(chatChannelsProvider.future);
      await bobRequestArrived.future;

      // 加载期：虽然磁盘上存在 'same_name' 快照，但 ownerUserId=1 != 2，绝不展示 A 私信
      final loadingAsync = container.read(chatChannelsProvider);
      expect(loadingAsync.isLoading, isTrue);
      final loadingDms = loadingAsync.value?.directMessageChannels ?? const [];
      expect(loadingDms, isEmpty);
      expect(
        loadingDms.any(
          (c) =>
              c.id == 11 ||
              c.lastMessage?.message == 'alice-same-name-secret',
        ),
        isFalse,
      );
      expect(container.read(chatTotalUnreadProvider), 0);

      // 3. B 的网络请求失败：失败后依然绝不展示 A 的私信频道与末条正文
      final expectFailure = expectLater(bobFuture, throwsA(isA<Exception>()));
      bobNetworkGate.completeError(Exception('bob offline'));
      await expectFailure;

      final failedAsync = container.read(chatChannelsProvider);
      expect(failedAsync.hasError, isTrue);
      final failedDms = failedAsync.value?.directMessageChannels ?? const [];
      expect(failedDms, isEmpty);
      expect(
        failedDms.any(
          (c) =>
              c.id == 11 ||
              c.lastMessage?.message == 'alice-same-name-secret',
        ),
        isFalse,
      );
      expect(container.read(chatTotalUnreadProvider), 0);

      // 4. 向下安全兼容：旧版本磁盘快照缺少 owner_user_id 时同样丢弃，绝不误标给当前用户
      await boxes['same_name']!.put('dm_channels_snapshot', {
        'channels': jsonEncode([
          _dmChannelJson(11, lastMessageText: 'legacy-unknown-owner-secret'),
        ]),
        'public_channels': '[]',
        'tracking': jsonEncode({
          '11': {'unread_count': 9, 'mention_count': 0},
        }),
        'cached_at': '2026-01-01T00:00:00.000Z',
      });
      final legacySnapshot = await cacheDao.readSnapshot('same_name');
      expect(legacySnapshot, isNotNull);
      expect(legacySnapshot!.ownerUserId, isNull);

      final legacyNetArrived = Completer<void>();
      final legacyNetGate = Completer<Map<String, dynamic>>();
      final legacyService = _FakeDiscourseService();
      legacyService.onGetMyChatChannelsRaw = () {
        if (!legacyNetArrived.isCompleted) legacyNetArrived.complete();
        return legacyNetGate.future;
      };
      final legacyContainer = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          messageBusServiceProvider.overrideWithValue(_SpyMessageBusService()),
          discourseServiceProvider.overrideWithValue(legacyService),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(2, 'same_name')),
          ),
          chatChannelsProvider.overrideWith(
            () => ChatChannelsNotifier(cacheDao: cacheDao),
          ),
        ],
      );
      addTearDown(legacyContainer.dispose);

      final legacySub = legacyContainer.listen(
        chatChannelsProvider,
        (_, _) {},
      );
      addTearDown(legacySub.close);
      final legacyFuture = legacyContainer.read(chatChannelsProvider.future);
      await legacyNetArrived.future;

      expect(
        legacyContainer.read(chatChannelsProvider).value?.directMessageChannels ??
            const [],
        isEmpty,
      );
      expect(legacyContainer.read(chatTotalUnreadProvider), 0);

      final expectLegacyErr = expectLater(
        legacyFuture,
        throwsA(isA<Exception>()),
      );
      legacyNetGate.completeError(Exception('legacy offline'));
      await expectLegacyErr;

      expect(legacyContainer.read(chatChannelsProvider).hasError, isTrue);
      expect(
        legacyContainer.read(chatChannelsProvider).value?.directMessageChannels ??
            const [],
        isEmpty,
      );
      expect(legacyContainer.read(chatTotalUnreadProvider), 0);
    });
  });

  group('ChatTypingNotifier 世代令牌竞态保护', () {
    test('_loadInitial 期间 invalidate 重建，旧轮次晚返回绝不把旧回调挂回 MessageBus', () async {
      final bus = _SpyMessageBusService();
      final gate1 = Completer<Map<String, dynamic>>();
      final gate2 = Completer<Map<String, dynamic>>();
      final req1Arrived = Completer<void>();
      final req2Arrived = Completer<void>();
      var reqCount = 0;

      final dio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            if (options.path == '/presence/get') {
              final current = reqCount++;
              if (current == 0 && !req1Arrived.isCompleted) {
                req1Arrived.complete();
              } else if (current == 1 && !req2Arrived.isCompleted) {
                req2Arrived.complete();
              }
              final data = await (current == 0 ? gate1 : gate2).future;
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: data,
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );
      addTearDown(() => dio.close(force: true));

      final service = _FakeDiscourseService(dio: dio);
      final notifier = ChatTypingNotifier(88);
      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
          chatTypingProvider(88).overrideWith(() => notifier),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      const channel = '/chat-reply/88';
      final sub = container.listen(chatTypingProvider(88), (_, _) {});
      await req1Arrived.future;
      expect(reqCount, 1);
      expect(bus.callbackCount(channel), 1);

      // 触发同一 Notifier 实例第 2 轮 build（若仅用 bool _disposed 会在此被重置为 false）
      container.invalidate(chatTypingProvider(88));
      container.read(chatTypingProvider(88));
      await req2Arrived.future;
      expect(reqCount, 2);
      expect(bus.callbackCount(channel), 1);

      // 第 2 轮先返回
      gate2.complete({
        channel: {
          'message_id': 20,
          'users': [
            {
              'id': 200,
              'username': 'new_user',
              'avatar_template': '/b/{size}.png',
            },
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.callbackCount(channel), 1);
      expect(bus.lastMessageIdFor(channel), 20);
      expect(container.read(chatTypingProvider(88)).map((u) => u.id), [200]);

      // 第 1 轮晚返回，因 gen != _generation 必须直接退出，绝不重挂第 1 轮回调
      gate1.complete({
        channel: {
          'message_id': 10,
          'users': [
            {
              'id': 100,
              'username': 'stale_user',
              'avatar_template': '/a/{size}.png',
            },
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.callbackCount(channel), 1);
      expect(container.read(chatTypingProvider(88)).map((u) => u.id), [200]);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });

    test('_loadInitial 期间 dispose，响应晚返回绝不把回调重新挂回 MessageBus', () async {
      final bus = _SpyMessageBusService();
      final gate = Completer<Map<String, dynamic>>();

      final dio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            if (options.path == '/presence/get') {
              final data = await gate.future;
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: data,
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );
      addTearDown(() => dio.close(force: true));

      final service = _FakeDiscourseService(dio: dio);
      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );

      const channel = '/chat-reply/88';
      final sub = container.listen(chatTypingProvider(88), (_, _) {});
      expect(bus.callbackCount(channel), 1);

      sub.close();
      container.dispose();
      expect(bus.totalCallbackCount, 0);

      gate.complete({
        channel: {
          'message_id': 50,
          'users': [
            {
              'id': 100,
              'username': 'stale_user',
              'avatar_template': '/a/{size}.png',
            },
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bus.callbackCount(channel), 0);
      expect(bus.totalCallbackCount, 0);
    });

    test('初始 presence 发布 state 时 listener 同步 refresh，绝不把已退订回调重挂回总线', () async {
      final bus = _SpyMessageBusService();
      final gate1 = Completer<Map<String, dynamic>>();
      final gate2 = Completer<Map<String, dynamic>>();
      final req1Arrived = Completer<void>();
      final req2Arrived = Completer<void>();
      var reqCount = 0;

      final dio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            if (options.path == '/presence/get') {
              final current = reqCount++;
              if (current == 0 && !req1Arrived.isCompleted) {
                req1Arrived.complete();
              } else if (current == 1 && !req2Arrived.isCompleted) {
                req2Arrived.complete();
              }
              final data = await (current == 0 ? gate1 : gate2).future;
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: data,
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );
      addTearDown(() => dio.close(force: true));

      final service = _FakeDiscourseService(dio: dio);
      final container = ProviderContainer(
        overrides: [
          messageBusServiceProvider.overrideWithValue(bus),
          discourseServiceProvider.overrideWithValue(service),
          messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
          currentUserProvider.overrideWith(
            () => _MutableCurrentUserNotifier(_makeUser(1, 'alice')),
          ),
        ],
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) container.dispose();
      });

      const channel = '/chat-reply/88';
      var refreshed = false;
      final sub = container.listen(chatTypingProvider(88), (_, next) {
        if (!refreshed && next.isNotEmpty) {
          refreshed = true;
          container.refresh(chatTypingProvider(88));
        }
      });
      await req1Arrived.future;
      expect(reqCount, 1);
      expect(bus.callbackCount(channel), 1);

      gate1.complete({
        channel: {
          'message_id': 50,
          'users': [
            {
              'id': 100,
              'username': 'typer_a',
              'avatar_template': '/a/{size}.png',
            },
          ],
        },
      });
      await req2Arrived.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(refreshed, isTrue);
      expect(reqCount, 2);
      expect(bus.callbackCount(channel), 1);

      sub.close();
      disposed = true;
      container.dispose();
      expect(bus.totalCallbackCount, 0);
    });
  });
}
