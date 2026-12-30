import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../l10n/s.dart';
import '../../services/message_bus_service.dart';
import '../../services/local_notification_service.dart';
import '../../models/notification.dart';
import '../discourse_providers.dart';
import '../preferences_provider.dart';
import '../../utils/blocked_user_filter.dart';
import 'models.dart';
import 'message_bus_service_provider.dart';
import 'session_channel_providers.dart';
import 'topic_tracking_providers.dart';

/// 通知计数 Notifier
/// 优先使用 MessageBus 推送的实时计数，初始值从 currentUser 获取。
///
/// 关键：收到第一条实时更新(update/markAllRead)之前,采纳 currentUser
/// 每次 emit 的服务端计数;之后服务端值不再回刷实时值。
///
/// 两头都有翻车史,改动前对齐:
/// - 只 watch user.id(e957fffe):refreshSilently 的 preloaded 计数是
///   会话级缓存(过期),曾把 MessageBus 累积的实时徽章刷回初值;
/// - 但 id 门控挡掉了冷启动渐进 emit(缓存用户→preloaded→接口终态):
///   缓存用户不含计数字段(toCacheJson),先到即把计数钉死 0,后续
///   带真实计数的 emit 因 id 未变被无视 —— 移动端首帧即 watch 必中,
///   桌面 preloaded 同步快路径几乎必不中,表现为「手机不显示数量」。
class NotificationCountNotifier extends Notifier<NotificationCountState> {
  bool _liveUpdateReceived = false;
  int? _lastUserId;

  @override
  NotificationCountState build() {
    final user = ref.watch(currentUserProvider).value;
    if (user == null) {
      _liveUpdateReceived = false;
      _lastUserId = null;
      return const NotificationCountState();
    }
    final identityChanged = user.id != _lastUserId;
    _lastUserId = user.id;
    if (identityChanged) {
      _liveUpdateReceived = false;
    }
    // 已有实时值且同一用户:保留实时计数,忽略服务端(可能过期)值
    if (_liveUpdateReceived) {
      return state;
    }
    return NotificationCountState(
      allUnread: user.allUnreadNotificationsCount,
      unread: user.unreadNotifications,
      highPriority: user.unreadHighPriorityNotifications,
      grouped: user.groupedUnreadNotifications,
    );
  }

  void update({
    int? allUnread,
    int? unread,
    int? highPriority,
    Map<int, int>? grouped,
  }) {
    _liveUpdateReceived = true;
    state = state.copyWith(
      allUnread: allUnread,
      unread: unread,
      highPriority: highPriority,
      grouped: grouped,
    );
  }

  void markTypesRead(Set<int> typeIds) {
    // 未看过的数量可能小于未读数。缺少分组统计时由推送校准，
    // 不从总数扣除可能早已看过的通知。
    if (!state.grouped.keys.any(typeIds.contains)) return;
    final grouped = Map.of(state.grouped)
      ..removeWhere((id, _) => typeIds.contains(id));
    final remaining = grouped.values.fold(0, (sum, count) => sum + count);
    update(
      grouped: grouped,
      allUnread: state.allUnread.clamp(0, remaining),
      unread: state.unread.clamp(0, remaining),
      highPriority: state.highPriority.clamp(0, remaining),
    );
  }

  /// 标记所有已读后重置计数(视为实时事实,服务端旧值不得复活徽章)
  void markAllRead() {
    _liveUpdateReceived = true;
    state = const NotificationCountState();
  }
}

final notificationCountStateProvider =
    NotifierProvider<NotificationCountNotifier, NotificationCountState>(() {
  return NotificationCountNotifier();
});

/// 快捷面板、侧栏和历史页共享一次写入。关闭面板不取消同步，切换账号则丢弃旧回执。
class NotificationReadNotifier extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(currentUserProvider.select((user) => user.value?.id));
    return false;
  }

  Future<void> markRead(NotificationPanelTab tab) async {
    if (state) return;
    final requestRef = ref;
    final siteTypes = tab == NotificationPanelTab.all
        ? const <String, int>{}
        : ref.read(siteNotificationTypesProvider).value ?? const <String, int>{};
    final types = tab.typeNames(siteTypes);
    if (types != null && types.isEmpty) return;
    final typeIds = types == null
        ? null
        : {for (final name in types) siteTypes[name]!};
    final before = ref.read(notificationCountStateProvider);
    final service = ref.read(discourseServiceProvider);

    // 只处理点击时已加载的通知，避免把等待回执时推送的新通知一并清掉。
    final lists = [
      recentNotificationsProvider,
      for (final category in NotificationPanelTab.values)
        if (category != NotificationPanelTab.all &&
            (types == null || category == tab))
          categorizedNotificationsProvider(category),
      for (final filter in NotificationReadFilter.values)
        notificationListProvider(filter),
    ];
    final snapshots = {
      for (final provider in lists)
        if (ref.read(provider.exists))
          provider: ref.read(provider.notifier).unreadIds(typeIds),
    };

    state = true;
    try {
      if (types == null) {
        await service.markAllNotificationsRead();
      } else {
        await service.markNotificationsReadByTypes(types);
      }
      if (!requestRef.mounted) return;
      // 推送可能比写入回执先到。服务端的新计数优先，不再重复扣减。
      if (identical(before, ref.read(notificationCountStateProvider))) {
        final counts = ref.read(notificationCountStateProvider.notifier);
        if (typeIds == null) {
          counts.markAllRead();
        } else {
          counts.markTypesRead(typeIds);
        }
      }
      for (final provider in lists) {
        if (ref.read(provider.exists)) {
          ref.read(provider.notifier).markLocalRead(snapshots[provider]);
        }
      }
    } finally {
      if (requestRef.mounted) state = false;
    }
  }
}

final notificationReadProvider = NotifierProvider<NotificationReadNotifier, bool>(
  NotificationReadNotifier.new,
);

/// 通知频道监听器
/// 当收到通知消息时更新计数并刷新通知列表
/// 复刻 Discourse 逻辑：通过增量更新（插入新通知 + recent 同步已读状态）保持列表同步
class NotificationChannelNotifier extends Notifier<void> {
  String? _subscribedChannel;
  MessageBusCallback? _callback;

  @override
  void build() {
    // 确保 MessageBus 已 configure（域名配置），避免用主站域名轮询
    ref.watch(messageBusInitProvider);
    final messageBus = ref.watch(messageBusServiceProvider);
    // 只认身份与起始位点：整份 watch 会在每次 currentUser 刷新时重订，
    // 位点倒回预加载值重放积压。缓存用户的位点是 -1，preloaded 到达后
    // 位点变化会触发一次重订补上空窗，这是唯一需要的重订。
    final subscription = ref.watch(
      currentUserProvider.select((value) {
        final user = value.value;
        if (user == null) return null;
        return (id: user.id, position: user.notificationChannelPosition);
      }),
    );

    // 清理之前的订阅
    if (_subscribedChannel != null && _callback != null) {
      debugPrint('[NotificationChannel] 清理旧订阅: $_subscribedChannel');
      messageBus.unsubscribe(_subscribedChannel!, _callback);
      _subscribedChannel = null;
      _callback = null;
    }

    if (subscription == null) {
      debugPrint('[NotificationChannel] 用户未登录，跳过订阅');
      return;
    }

    final channel = '/notification/${subscription.id}';
    final initialMessageId = subscription.position;
    
    debugPrint('[NotificationChannel] 订阅频道: $channel, 初始 messageId: $initialMessageId');
    
    void onMessage(MessageBusMessage message) {
      final data = message.data;
      if (data is Map<String, dynamic>) {
        final allUnreadCount = data['all_unread_notifications_count'] as int?;
        final unreadCount = data['unread_notifications'] as int?;
        final unreadHighPriority = data['unread_high_priority_notifications'] as int?;
        final rawGrouped = data['grouped_unread_notifications'];
        final grouped = rawGrouped == null ? null : parseGroupedUnread(rawGrouped);

        debugPrint('[Notification] 计数更新: allUnread=$allUnreadCount, unread=$unreadCount, highPriority=$unreadHighPriority');

        // 更新通知计数
        if (allUnreadCount != null ||
            unreadCount != null ||
            unreadHighPriority != null ||
            grouped != null) {
          ref.read(notificationCountStateProvider.notifier).update(
            allUnread: allUnreadCount,
            unread: unreadCount,
            highPriority: unreadHighPriority,
            grouped: grouped,
          );
        }

        // 新通知（last_notification）与 recent 已读状态，供各列表增量同步
        DiscourseNotification? newNotification;
        final lastNotification = data['last_notification'];
        if (lastNotification is Map<String, dynamic>) {
          final notification = lastNotification['notification'];
          if (notification is Map<String, dynamic>) {
            try {
              final parsed = DiscourseNotification.fromJson(notification);
              final blockedUsernames = ref
                  .read(preferencesProvider)
                  .normalizedBlockedUsernames;
              if (!BlockedUserFilter.isBlockedNotification(
                parsed,
                blockedUsernames,
              )) {
                newNotification = parsed;
              }
            } catch (e) {
              debugPrint('[Notification] 解析新通知失败: $e');
            }
          }
        }
        final readStatusMap = <int, bool>{};
        final recent = data['recent'];
        if (recent is List) {
          for (final entry in recent) {
            if (entry is List && entry.length >= 2) {
              final id = entry[0] as int?;
              final read = entry[1] as bool?;
              if (id != null && read != null) {
                readStatusMap[id] = read;
              }
            }
          }
        }

        // 仅在通知列表已加载（面板已打开过）时做增量更新，
        // 避免 ref.read() 意外触发 build() 发起 API 请求
        if (ref.read(recentNotificationsProvider.exists)) {
          final recentState = ref.read(recentNotificationsProvider);
          if (recentState.hasValue) {
            final recentNotifier = ref.read(recentNotificationsProvider.notifier);
            if (newNotification != null) {
              debugPrint('[Notification] 添加新通知到列表: id=${newNotification.id}');
              recentNotifier.addNotification(newNotification);
            }
            // 使用 recent 字段同步通知列表（复刻 Discourse 逻辑）
            // recent 同时承担：更新已读状态 + 移除过期通知
            if (readStatusMap.isNotEmpty) {
              recentNotifier.syncWithRecent(readStatusMap);
            }
          }
        }

        // 面板分类列表：按类型并入新通知、同步已读状态
        for (final tab in NotificationPanelTab.values) {
          if (tab == NotificationPanelTab.all) continue;
          final provider = categorizedNotificationsProvider(tab);
          if (!ref.read(provider.exists)) continue;
          final notifier = ref.read(provider.notifier);
          if (newNotification != null) notifier.addIfMatches(newNotification);
          if (readStatusMap.isNotEmpty) notifier.applyReadStatus(readStatusMap);
        }
      }
    }
    
    _subscribedChannel = channel;
    _callback = onMessage;
    
    messageBus.subscribeWithMessageId(channel, onMessage, initialMessageId);
    
    ref.onDispose(() {
      if (_subscribedChannel != null && _callback != null) {
        debugPrint('[NotificationChannel] 取消订阅频道: $_subscribedChannel');
        messageBus.unsubscribe(_subscribedChannel!, _callback);
      }
    });
  }
}

final notificationChannelProvider = NotifierProvider<NotificationChannelNotifier, void>(
  NotificationChannelNotifier.new,
);

/// 通知提醒频道监听器（复刻 Discourse 官方实现）
/// 订阅 /notification-alert/{userId} 频道，用于触发系统通知
class NotificationAlertChannelNotifier extends Notifier<void> {
  String? _subscribedChannel;
  MessageBusCallback? _callback;

  @override
  void build() {
    // 确保 MessageBus 已 configure（域名配置），避免用主站域名轮询
    ref.watch(messageBusInitProvider);
    final messageBus = ref.watch(messageBusServiceProvider);
    // 只认身份（同 NotificationChannelNotifier）：重订会以 -1 起订，
    // 退订到重订之间到达的提醒直接丢失，系统通知就漏了
    final currentUserId = ref.watch(
      currentUserProvider.select((value) => value.value?.id),
    );
    
    // 清理之前的订阅
    if (_subscribedChannel != null && _callback != null) {
      debugPrint('[NotificationAlert] 清理旧订阅: $_subscribedChannel');
      messageBus.unsubscribe(_subscribedChannel!, _callback);
      _subscribedChannel = null;
      _callback = null;
    }
    
    if (currentUserId == null) {
      debugPrint('[NotificationAlert] 用户未登录，跳过订阅');
      return;
    }
    
    // Discourse 官方使用 /notification-alert/{userId} 频道触发桌面通知
    final channel = '/notification-alert/$currentUserId';
    
    debugPrint('[NotificationAlert] 订阅频道: $channel');
    
    void onAlert(MessageBusMessage message) {
      final data = message.data;
      debugPrint('[NotificationAlert] 收到提醒: $data');
      
      if (data is Map<String, dynamic>) {
        // Discourse payload 格式:
        // {
        //   notification_type: int,
        //   post_number: int,
        //   topic_title: String,
        //   topic_id: int,
        //   excerpt: String,
        //   username: String,
        //   post_url: String,
        // }
        final topicTitle = data['topic_title'] as String? ?? '';
        final topicId = data['topic_id'] as int?;
        final postNumber = data['post_number'] as int?;
        final excerpt = data['excerpt'] as String? ?? '';
        final username = data['username'] as String? ?? '';
        final notificationType = data['notification_type'] as int?;

        final blockedUsernames = ref
            .read(preferencesProvider)
            .normalizedBlockedUsernames;
        if (BlockedUserFilter.isBlockedUsername(username, blockedUsernames)) {
          return;
        }

        // 勿扰模式（服务端 /do-not-disturb/:id 推的结束时间）内不弹本地通知。
        // 在别的端开启勿扰也能立即生效。
        if (ref.read(doNotDisturbProvider.notifier).isActive) {
          debugPrint('[NotificationAlert] 勿扰模式中，跳过本地通知');
          return;
        }

        // 构建通知标题（参考 desktop-notifications.js 的 i18nKey 逻辑）
        String title = topicTitle;
        if (title.isEmpty) {
          title = _getNotificationTypeLabel(notificationType);
        }

        // 构建通知内容
        String body = excerpt;
        if (body.isEmpty && username.isNotEmpty) {
          body = username;
        }

        debugPrint('[NotificationAlert] 发送系统通知: title=$title, body=$body, topicId=$topicId, postNumber=$postNumber');

        final parsedType = notificationType != null
            ? NotificationType.fromId(notificationType)
            : null;
        LocalNotificationService().show(
          title: title,
          body: body,
          id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
          topicId: topicId,
          postNumber: postNumber,
          isPrivateMessage:
              parsedType == NotificationType.privateMessage ||
              parsedType == NotificationType.invitedToPrivateMessage,
          // 单聊排版:首行仍是话题标题、正文仍是摘要,只是发送者头像
          // 占左侧图标位。不用群聊排版 —— 它会在摘要前加「发送者:」,
          // 而点赞等通知的摘要是自己的帖子,会被误读成对方说的话。
          conversation: topicId != null && username.isNotEmpty
              ? NotificationConversation(
                  id: 'topic_${topicId}_${username.toLowerCase()}',
                  title: title,
                  senderUsername: username,
                  selfName: ref.read(currentUserProvider).value?.username ?? '',
                  isGroup: false,
                )
              : null,
        );
      }
    }
    
    _subscribedChannel = channel;
    _callback = onAlert;
    
    messageBus.subscribe(channel, onAlert);
    
    ref.onDispose(() {
      if (_subscribedChannel != null && _callback != null) {
        debugPrint('[NotificationAlert] 取消订阅频道: $_subscribedChannel');
        messageBus.unsubscribe(_subscribedChannel!, _callback);
      }
    });
  }
  
  /// 获取通知类型标签
  String _getNotificationTypeLabel(int? type) {
    if (type == null) return S.current.notification_newNotification;
    final notificationType = NotificationType.fromId(type);
    return notificationType.label;
  }
}

final notificationAlertChannelProvider = NotifierProvider<NotificationAlertChannelNotifier, void>(
  NotificationAlertChannelNotifier.new,
);
