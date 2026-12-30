import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/notification.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/notification_providers.dart';
import 'package:fluxdo/providers/recent_notifications_provider.dart';
import 'package:fluxdo/providers/notification_list_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';

/// 通知计数 provider:冷启动渐进 emit(缓存用户无计数 → 接口终态带
/// 计数)下徽章不得被首个 emit 钉死;实时更新后服务端旧值不得回刷。
class _FakeCurrentUser extends CurrentUserNotifier {
  _FakeCurrentUser(this._initial);
  final User? _initial;

  @override
  Future<User?> build() async => _initial;

  void emit(User? user) => state = AsyncValue.data(user);
}

User _user({required int id, int allUnread = 0}) => User(
  id: id,
  username: 'u$id',
  trustLevel: 1,
  allUnreadNotificationsCount: allUnread,
  unreadNotifications: allUnread,
);

class _NotificationsService extends Fake implements DiscourseService {
  final firstCategory = Completer<NotificationListResponse>();
  final firstRecent = Completer<NotificationListResponse>();
  final categoryRequested = Completer<void>();
  final nextHistoryPage = Completer<NotificationListResponse>();
  bool markedAll = false;
  final recentSilent = <bool>[];
  final markedTypes = <List<String>>[];
  Completer<void>? write;

  NotificationListResponse response({required bool read}) =>
      NotificationListResponse.fromJson({
        'notifications': [
          {'id': 1, 'user_id': 1, 'notification_type': 2, 'read': read},
          if (read)
            {'id': 2, 'user_id': 1, 'notification_type': 2, 'read': false},
        ],
      });

  @override
  Future<NotificationListResponse> getRecentNotifications({
    List<String>? types,
    bool silent = false,
    bool allowCoalescing = false,
  }) async {
    if (types == null) {
      recentSilent.add(silent);
      if (recentSilent.length == 1) return firstRecent.future;
    } else if (!categoryRequested.isCompleted) {
      categoryRequested.complete();
      return firstCategory.future;
    }
    return response(read: true);
  }

  @override
  Future<void> markAllNotificationsRead() async {
    await write?.future;
    markedAll = true;
  }

  @override
  Future<NotificationListResponse> getNotifications({
    int? offset,
    String? filter,
    bool allowCoalescing = false,
  }) async {
    if (offset != null) return nextHistoryPage.future;
    final page = response(read: markedAll);
    return NotificationListResponse(
      notifications: page.notifications,
      totalRowsNotifications: 2,
      seenNotificationId: 1,
    );
  }

  @override
  Future<void> markNotificationsReadByTypes(List<String> types) async {
    markedTypes.add(types);
    await write?.future;
  }
}

void main() {
  test('分类只提交一次，失败不改计数，重试成功同步面板和历史并保留其他分类', () async {
    final service = _NotificationsService()..write = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(() => _FakeCurrentUser(_user(id: 1))),
        discourseServiceProvider.overrideWithValue(service),
        siteNotificationTypesProvider.overrideWith(
          (ref) async => {'replied': 2, 'liked': 5},
        ),
      ],
    );
    addTearDown(container.dispose);
    final history = notificationListProvider(NotificationReadFilter.all);
    final replies = categorizedNotificationsProvider(
      NotificationPanelTab.replies,
    );
    container.listen(replies, (_, _) {});
    container.listen(history, (_, _) {});
    service.firstCategory.complete(service.response(read: false));
    service.firstRecent.complete(
      NotificationListResponse.fromJson({
        'notifications': [
          {'id': 1, 'user_id': 1, 'notification_type': 2, 'read': false},
          {'id': 2, 'user_id': 1, 'notification_type': 5, 'read': false},
        ],
      }),
    );
    await container.read(currentUserProvider.future);
    await container.read(replies.future);
    await container.read(history.future);
    await container.read(recentNotificationsProvider.future);
    container
        .read(notificationCountStateProvider.notifier)
        .update(allUnread: 6, grouped: {2: 4, 5: 2});
    final action = container.read(notificationReadProvider.notifier);
    final pending = action.markRead(NotificationPanelTab.replies);
    await action.markRead(NotificationPanelTab.all);
    expect(service.markedTypes, [
      ['replied'],
    ]);
    expect(service.markedAll, isFalse);
    expect(container.read(notificationReadProvider), isTrue);
    expect(container.read(notificationCountStateProvider).totalUnread, 6);
    service.write!.completeError(StateError('未成功'));
    await expectLater(pending, throwsStateError);
    expect(container.read(notificationReadProvider), isFalse);
    expect(container.read(notificationCountStateProvider).totalUnread, 6);
    expect(container.read(replies).requireValue.single.read, isFalse);
    service.write = null;
    await action.markRead(NotificationPanelTab.replies);
    expect(service.markedTypes, [
      ['replied'],
      ['replied'],
    ]);
    expect(container.read(notificationCountStateProvider).grouped, {5: 2});
    expect(container.read(notificationCountStateProvider).allUnread, 2);
    expect(container.read(history).requireValue.single.read, isTrue);
    expect(container.read(replies).requireValue.single.read, isTrue);
    expect(
      container
          .read(recentNotificationsProvider)
          .requireValue
          .map((n) => n.read),
      [true, false],
    );
    await action.markRead(NotificationPanelTab.messages);
    expect(service.markedTypes.length, 2);
    expect(service.markedAll, isFalse);
  });

  test('全部已读回执不清掉中途推送的新通知和新计数', () async {
    final service = _NotificationsService()..write = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          () => _FakeCurrentUser(_user(id: 1, allUnread: 4)),
        ),
        discourseServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    service.firstRecent.complete(service.response(read: false));
    await container.read(recentNotificationsProvider.future);
    final pending = container
        .read(notificationReadProvider.notifier)
        .markRead(NotificationPanelTab.all);
    container
        .read(recentNotificationsProvider.notifier)
        .addNotification(service.response(read: true).notifications.last);
    container
        .read(notificationCountStateProvider.notifier)
        .update(allUnread: 1, grouped: {2: 1});
    service.write!.complete();
    await pending;
    expect(service.markedAll, isTrue);
    expect(container.read(notificationCountStateProvider).totalUnread, 1);
    expect(
      {
        for (final n
            in container.read(recentNotificationsProvider).requireValue)
          n.id: n.read,
      },
      {1: true, 2: false},
    );
  });

  test('旧列表先于标记回执返回时仍静默重查，不能把旧未读重新显示出来', () async {
    final service = _NotificationsService()..write = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(() => _FakeCurrentUser(_user(id: 1))),
        discourseServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    await container.read(currentUserProvider.future);
    final loading = container.read(recentNotificationsProvider.future);
    final pending = container
        .read(notificationReadProvider.notifier)
        .markRead(NotificationPanelTab.all);
    service.firstRecent.complete(service.response(read: false));
    await loading;
    service.write!.complete();
    await pending;
    final latest = await container.read(recentNotificationsProvider.future);
    expect(service.recentSilent, [false, true]);
    expect([for (final n in latest) (n.id, n.read)], [(1, true), (2, false)]);
  });

  test('看过面板后仍按全部分类统计未读，缺少分类数据时回退', () async {
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          () => _FakeCurrentUser(_user(id: 1, allUnread: 4)),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(currentUserProvider.future);
    expect(container.read(notificationCountStateProvider).totalUnread, 4);
    final counts = container.read(notificationCountStateProvider.notifier);
    counts.update(allUnread: 0, grouped: {2: 50, 5: 3});
    expect(container.read(notificationCountStateProvider).totalUnread, 53);
    counts.markAllRead();
    expect(container.read(notificationCountStateProvider).totalUnread, 0);
  });

  test('历史页全部已读后，晚到的分页响应不会覆盖新通知', () async {
    final service = _NotificationsService();
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(() => _FakeCurrentUser(_user(id: 1))),
        discourseServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    final history = notificationListProvider(NotificationReadFilter.all);
    container.listen(history, (_, _) {});
    await container.read(currentUserProvider.future);
    await container.read(history.future);
    final pending = container.read(history.notifier).loadMore();
    await container
        .read(notificationReadProvider.notifier)
        .markRead(NotificationPanelTab.all);
    await container.read(history.future);
    service.nextHistoryPage.complete(service.response(read: false));
    await pending;
    expect(
      [for (final n in container.read(history).requireValue) (n.id, n.read)],
      [(1, true), (2, false)],
    );
    expect(service.recentSilent, isEmpty);
  });

  for (final global in [true, false]) {
    test('${global ? "全部" : "分类"}标已读时丢弃晚到的旧响应，保留随后新增的未读', () async {
      final service = _NotificationsService();
      final container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWith(
            () => _FakeCurrentUser(_user(id: 1)),
          ),
          discourseServiceProvider.overrideWithValue(service),
          siteNotificationTypesProvider.overrideWith(
            (ref) async => {'replied': 2},
          ),
        ],
      );
      addTearDown(container.dispose);
      final replies = categorizedNotificationsProvider(
        NotificationPanelTab.replies,
      );
      container.listen(replies, (_, _) {});
      container.listen(recentNotificationsProvider, (_, _) {});
      await service.categoryRequested.future;
      await container.read(currentUserProvider.future);
      await container
          .read(notificationReadProvider.notifier)
          .markRead(
            global ? NotificationPanelTab.all : NotificationPanelTab.replies,
          );
      await container.pump();
      final category = await container.read(replies.future);
      final recent = await container.read(recentNotificationsProvider.future);
      service.firstCategory.complete(service.response(read: false));
      service.firstRecent.complete(service.response(read: false));
      await container.pump();
      for (final list in [
        category,
        recent,
        container.read(replies).requireValue,
        container.read(recentNotificationsProvider).requireValue,
      ]) {
        expect(
          [for (final item in list) (item.id, item.read)],
          [(1, true), (2, false)],
        );
      }
      expect(service.recentSilent, [false, true]);
    }, timeout: const Timeout(Duration(seconds: 10)));
  }

  test('冷启动渐进 emit:缓存用户(计数0)后到达的真实计数生效', () async {
    final fake = _FakeCurrentUser(_user(id: 1, allUnread: 0));
    final container = ProviderContainer(
      overrides: [currentUserProvider.overrideWith(() => fake)],
    );
    addTearDown(container.dispose);

    await container.read(currentUserProvider.future);
    expect(container.read(notificationCountStateProvider).allUnread, 0);

    // 同一 id,接口终态带真实计数(渐进 emit 第二拍)
    fake.emit(_user(id: 1, allUnread: 7));
    await container.pump();
    expect(container.read(notificationCountStateProvider).allUnread, 7);
  });

  test('实时更新后,服务端过期值不再回刷徽章', () async {
    final fake = _FakeCurrentUser(_user(id: 1, allUnread: 3));
    final container = ProviderContainer(
      overrides: [currentUserProvider.overrideWith(() => fake)],
    );
    addTearDown(container.dispose);

    await container.read(currentUserProvider.future);
    expect(container.read(notificationCountStateProvider).allUnread, 3);

    // MessageBus 实时推送 5
    container
        .read(notificationCountStateProvider.notifier)
        .update(allUnread: 5);
    expect(container.read(notificationCountStateProvider).allUnread, 5);

    // refreshSilently 带过期值 3 → 不得覆盖实时值
    fake.emit(_user(id: 1, allUnread: 3));
    await container.pump();
    expect(container.read(notificationCountStateProvider).allUnread, 5);
  });

  test('markAllRead 后服务端旧值不复活徽章;换账号重置', () async {
    final fake = _FakeCurrentUser(_user(id: 1, allUnread: 9));
    final container = ProviderContainer(
      overrides: [currentUserProvider.overrideWith(() => fake)],
    );
    addTearDown(container.dispose);

    await container.read(currentUserProvider.future);
    container.read(notificationCountStateProvider.notifier).markAllRead();
    expect(container.read(notificationCountStateProvider).allUnread, 0);

    fake.emit(_user(id: 1, allUnread: 9));
    await container.pump();
    expect(container.read(notificationCountStateProvider).allUnread, 0);

    // 切换账号:新账号服务端计数生效
    fake.emit(_user(id: 2, allUnread: 4));
    await container.pump();
    expect(container.read(notificationCountStateProvider).allUnread, 4);
  });
}
