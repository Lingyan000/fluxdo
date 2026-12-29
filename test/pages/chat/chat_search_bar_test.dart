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
import 'package:fluxdo/widgets/common/paged_list_footer.dart';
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

class _DelayedMembers extends _Chat {
  final queries = <String?>[];
  final offsets = <int>[];
  final pages = <Completer<List<ChatChannelMember>>>[];

  @override
  Future<List<ChatChannelMember>> getChatChannelMembers(
    int channelId, {
    int offset = 0,
    int limit = 50,
    String? username,
  }) async {
    queries.add(username);
    offsets.add(offset);
    if (queries.length == 1) return _members('initial', 50);
    final page = Completer<List<ChatChannelMember>>();
    pages.add(page);
    return page.future;
  }
}

List<ChatChannelMember> _members(String name, int n, {int offset = 0}) => [
  for (var i = 1; i <= n; i++)
    ChatChannelMember(
      user: ChatUser(id: offset + i, username: '$name$i'),
    ),
];

Future<void> _toEnd(WidgetTester tester) async {
  final scroll = Scrollable.of(tester.element(find.byType(FluxListItem).first));
  scroll.position.jumpTo(scroll.position.maxScrollExtent);
  await tester.pump();
}

Future<_Chat> _open(WidgetTester tester, Widget page, {_Chat? fake}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 720);
  tester.view.padding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
  final service = fake ?? _Chat();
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
  testWidgets('成员按需创建，翻页失败原位重试，输入变化后旧页不能写回', (tester) async {
    final api = _DelayedMembers();
    await _open(tester, const ChatChannelMembersPage(channelId: 7), fake: api);
    expect(find.text('initial1'), findsOneWidget);
    expect(find.text('initial50'), findsNothing);
    await _toEnd(tester);
    expect(api.offsets, [0, 50]);
    api.pages.single.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    expect(api.offsets, [0, 50]);
    await tester.tap(retry);
    await tester.pump();
    expect(api.offsets, [0, 50, 50]);

    final field = find.byType(FluxSearchBar);
    await tester.enterText(field, 'a');
    await tester.pump(const Duration(milliseconds: 320));
    await tester.enterText(field, 'ab');
    await tester.pump(const Duration(milliseconds: 320));
    expect(api.queries, [null, null, null, 'a', 'ab']);
    api.pages.last.complete(_members('ab', 1));
    await tester.pumpAndSettle();
    api.pages[2].complete(_members('old', 1, offset: 5));
    api.pages[1].complete(_members('stale', 1, offset: 50));
    await tester.pumpAndSettle();
    expect(find.text('ab1'), findsOneWidget);
    expect(find.text('old1'), findsNothing);
    expect(find.text('stale1'), findsNothing);
    expect(find.byType(FluxListItem), findsOneWidget);

    await tester.enterText(field, 'empty');
    await tester.pump(const Duration(milliseconds: 320));
    api.pages.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_noMatchingMembers), findsOneWidget);
  });

  testWidgets('聊天消息翻页失败保留原列表，重试成功后继续显示', (tester) async {
    final api = await _open(tester, const ChatSearchPage(channelId: 7));
    await tester.enterText(find.byType(FluxSearchBar), 'test');
    await tester.pump(const Duration(milliseconds: 400));
    api.searches.first.complete((
      messages: List<ChatMessage>.unmodifiable([
        for (var i = 1; i <= 20; i++)
          ChatMessage(id: i, channelId: 7, message: 'result$i', cooked: ''),
      ]),
      hasMore: true,
    ));
    await tester.pumpAndSettle();
    await _toEnd(tester);
    expect(api.searches, hasLength(2));
    api.searches.last.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    expect(find.text('result20'), findsOneWidget);
    expect(api.searches, hasLength(2));
    await tester.tap(retry);
    await tester.pump();
    expect(api.searches, hasLength(3));
    api.searches.last.complete((
      messages: [
        const ChatMessage(
          id: 21,
          channelId: 7,
          message: 'result21',
          cooked: '',
        ),
      ],
      hasMore: false,
    ));
    await tester.pumpAndSettle();
    expect(find.text('result21'), findsOneWidget);
    expect(
      tester.widget<PagedListFooter>(find.byType(PagedListFooter)).hasMore,
      isFalse,
    );
  });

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
