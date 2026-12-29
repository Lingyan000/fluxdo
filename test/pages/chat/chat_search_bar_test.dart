import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/models/chat/chat_user.dart';
import 'package:fluxdo/pages/chat/chat_browse_channels_page.dart';
import 'package:fluxdo/pages/chat/chat_channel_members_page.dart';
import 'package:fluxdo/pages/chat/chat_search_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

import '../../helpers/app_icon_finder.dart';

typedef _Results = ({List<ChatMessage> messages, bool hasMore});

class _Chat extends Fake implements DiscourseService {
  final searches = <Completer<_Results>>[];

  @override
  Future<_Results> searchChatMessages(
    String query, {
    int? channelId,
    int offset = 0,
    int limit = 20,
  }) {
    final request = Completer<_Results>();
    searches.add(request);
    return request.future;
  }

  @override
  Future<List<ChatChannel>> browseChatChannels({
    String? filter,
    int offset = 0,
    int limit = 25,
  }) async => [
    for (var i = 1; i <= 20; i++)
      ChatChannel(
        id: i,
        title: '频道 $i',
        chatableType: 'Category',
        currentUserMembership: const ChatChannelMembership(following: true),
      ),
  ];

  @override
  Future<List<ChatChannelMember>> getChatChannelMembers(
    int channelId, {
    int offset = 0,
    int limit = 50,
    String? username,
  }) async => [
    for (var i = 1; i <= 20; i++)
      ChatChannelMember(
        user: ChatUser(id: i, username: 'member$i'),
      ),
  ];
}

Future<_Chat> _open(WidgetTester tester, Widget page) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 720);
  tester.view.padding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
  final service = _Chat();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        discourseServiceProvider.overrideWithValue(service),
        currentUserProvider.overrideWithBuild((_, _) => null),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const SizedBox.shrink(),
        ),
      ),
    ),
  );
  navigatorKey.currentState!.push(
    InteractionPageRoute<void>(builder: (_) => page),
  );
  await tester.pumpAndSettle();
  return service;
}

void main() {
  testWidgets('清空保留聊天搜索页，重搜同一个词时忽略迟到的旧结果', (tester) async {
    final api = await _open(tester, const ChatSearchPage(channelId: 7));
    final field = find.byType(FluxSearchBar);
    final bar = find.byType(FluxPageBar);
    expect(tester.widget<FluxPageBar>(bar).mode, FluxPageBarMode.search);
    await tester.enterText(field, '聊天');
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.searches, hasLength(1));
    await tester.tap(findAppIconButton(AppIcons.cancelCircle));
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSearchBar>(field).controller!.text, isEmpty);
    expect(find.text(S.current.chat_searchPrompt), findsOneWidget);

    await tester.enterText(field, '聊天');
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.searches, hasLength(2));
    api.searches.last.complete((
      messages: [
        const ChatMessage(id: 1, channelId: 7, message: '新结果', cooked: ''),
      ],
      hasMore: false,
    ));
    await tester.pumpAndSettle();
    api.searches.first.complete((messages: <ChatMessage>[], hasMore: false));
    await tester.pumpAndSettle();
    expect(find.text('新结果'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(FluxListItem)).dy,
      tester.getRect(bar).bottom + 8,
    );
    await tester.tap(findAppIconButton(AppIcons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ChatSearchPage), findsNothing);
  });

  for (final (name, page) in [
    ('频道浏览', const ChatBrowseChannelsPage()),
    ('频道成员', const ChatChannelMembersPage(channelId: 7)),
  ]) {
    testWidgets('$name 搜索行固定在顶栏内，首行只避让一次', (tester) async {
      await _open(tester, page);
      final bar = find.byType(FluxPageBar);
      final field = find.descendant(
        of: bar,
        matching: find.byType(FluxSearchBar),
      );
      final initial = tester.getRect(field);
      final first = find.byType(FluxListItem).first;
      expect(tester.widget<FluxSearchBar>(field).autofocus, isFalse);
      expect(tester.getTopLeft(first).dy, tester.getRect(bar).bottom + 4);
      expect(FluxBarSurface.blurActiveOf(tester.element(field)), isFalse);
      Scrollable.of(tester.element(first)).position.jumpTo(80);
      await tester.pumpAndSettle();
      expect(tester.getRect(field), initial);
      expect(FluxBarSurface.blurActiveOf(tester.element(field)), isTrue);
    });
  }
}
