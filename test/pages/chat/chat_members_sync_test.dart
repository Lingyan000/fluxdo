import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/chat/chat_user.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/chat/chat_channel_info_page.dart';
import 'package:fluxdo/pages/chat/chat_channel_members_page.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/common/smart_avatar.dart';

import '../../helpers/app_icon_finder.dart';

class _Group extends Fake implements DiscourseService {
  _Group(int size)
    : users = [
        for (var id = 1; id <= size; id++)
          ChatUser(id: id, username: 'user$id'),
      ];

  final List<ChatUser> users;
  final removal = Completer<void>();
  final offsets = <int>[];
  Completer<List<ChatChannelMember>>? firstPage;
  Completer<List<ChatChannelMember>>? nextPage;

  ChatChannel get group => ChatChannel(
    id: 7,
    title: '讨论组',
    chatableType: 'DirectMessage',
    isGroupDm: true,
    membershipsCount: users.length,
    dmUsers: users.skip(1).toList(),
    canRemoveMembers: true,
  );

  @override
  Future<ChatChannel> getChatChannel(int channelId) async => group;

  @override
  Future<List<ChatChannelMember>> getChatChannelMembers(
    int channelId, {
    int offset = 0,
    int limit = 50,
    String? username,
  }) async {
    offsets.add(offset);
    if (offsets.length == 1 && firstPage != null) return firstPage!.future;
    if (offset == 50 && nextPage != null) return nextPage!.future;
    return [
      for (final user in users.skip(offset).take(limit))
        ChatChannelMember(user: user),
    ];
  }

  @override
  Future<void> removeChatChannelMember(int channelId, int userId) async {
    await removal.future;
    users.removeWhere((user) => user.id == userId);
  }

  @override
  Future<void> addChatChannelMembers(
    int channelId,
    List<String> usernames,
  ) async {
    users.add(ChatUser(id: users.length + 1, username: usernames.single));
  }

  @override
  Future<MentionSearchResult> searchUsers({
    required String term,
    int? topicId,
    int? categoryId,
    bool includeGroups = true,
    bool includeMessageableGroups = false,
    bool throwOnError = false,
    int limit = 6,
  }) async => MentionSearchResult(
    users: [MentionUser(username: 'newuser')],
    groups: const [],
  );
}

Future<ProviderContainer> _open(WidgetTester tester, _Group api) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  final initial = api.group;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        discourseServiceProvider.overrideWithValue(api),
        currentUserProvider.overrideWithBuild(
          (_, _) => User(id: 1, username: 'user1', trustLevel: 1),
        ),
        chatChannelsProvider.overrideWithBuild(
          (_, _) => ChatChannelsState(directMessageChannels: [initial]),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const ChatChannelInfoPage(channelId: 7),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byType(ChatChannelInfoPage)),
    listen: false,
  );
}

Future<void> _add(WidgetTester tester) async {
  await tester.tap(find.text(S.current.chat_addMembers));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(EditableText), 'newuser');
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
  await tester.tap(find.text('newuser').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text(S.current.chat_addMembersConfirm(1)));
  await tester.pumpAndSettle();
}

Future<void> _remove(WidgetTester tester) async {
  await tester.tap(find.text(S.current.chat_viewMembers));
  await tester.pumpAndSettle();
  expect(find.byType(ChatChannelMembersPage), findsOneWidget);
  await tester.tap(findAppIconButton(AppIcons.removeUser).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(S.current.chat_removeMember));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('添加后详情和列表共用新人数与头像，旧预览迟到不覆盖', (tester) async {
    final api = _Group(3)..firstPage = Completer();
    final container = await _open(tester, api);
    final stale = [for (final user in api.users) ChatChannelMember(user: user)];
    await _add(tester);
    api.firstPage!.complete(stale);
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_memberCount(4)), findsNWidgets(2));
    expect(
      tester
          .widgetList<SmartAvatar>(find.byType(SmartAvatar))
          .map((avatar) => avatar.fallbackText),
      contains('newuser'),
    );
    final group = container
        .read(chatChannelsProvider)
        .requireValue
        .channelById(7)!;
    expect(group.membershipsCount, 4);
    expect(group.dmUsers.map((user) => user.username), [
      'user2',
      'user3',
      'newuser',
    ]);
  });

  testWidgets('移除请求完成前已从成员页返回，群头像和成员预览均不再显示旧成员', (tester) async {
    final api = _Group(4);
    final container = await _open(tester, api);
    await _remove(tester);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_memberCount(4)), findsNWidgets(2));
    api.removal.complete();
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_memberCount(3)), findsNWidgets(2));
    final group = container
        .read(chatChannelsProvider)
        .requireValue
        .channelById(7)!;
    expect(group.dmUsers.map((user) => user.username), ['user3', 'user4']);
    expect(
      tester
          .widgetList<SmartAvatar>(find.byType(SmartAvatar))
          .map((avatar) => avatar.fallbackText),
      isNot(contains('user2')),
    );
  });

  testWidgets('成员超过一页，添加后按频道总数显示，两处都不使用第一页人数', (tester) async {
    final api = _Group(63);
    await _open(tester, api);
    expect(find.text(S.current.chat_memberCount(63)), findsNWidgets(2));
    await _add(tester);
    expect(find.text(S.current.chat_memberCount(64)), findsNWidgets(2));
    expect(find.text(S.current.chat_memberCount(50)), findsNothing);
  });

  testWidgets('翻页期间移除前页成员，按新偏移补齐下一页首条', (tester) async {
    final api = _Group(53)..nextPage = Completer();
    await _open(tester, api);
    await _remove(tester);
    final scroll = Scrollable.of(
      tester.element(find.byType(FluxListItem).first),
    );
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.offsets.last, 50);
    api.removal.complete();
    await tester.pumpAndSettle();
    expect(api.offsets, contains(49));
    api.nextPage!.complete([]);
    await tester.pumpAndSettle();
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('user51'), findsOneWidget);
    expect(find.text('user53'), findsOneWidget);
  });
}
