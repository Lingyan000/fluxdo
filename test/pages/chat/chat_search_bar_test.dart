import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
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
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/message_bus_providers.dart'
    show messageBusInitProvider;
import 'package:fluxdo/widgets/common/paged_list_footer.dart';
import 'package:fluxdo/widgets/common/relative_time_text.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/desktop_refresh_indicator.dart';
import 'package:fluxdo/widgets/user/activity_card_layout.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart'
    show sharedPreferencesProvider;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/exceptions/api_exception.dart';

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

class _JoinChat extends _Chat {
  final joins = <int>[];
  final requests = <Completer<void>>[];

  @override
  Future<List<ChatChannel>> browseChatChannels({
    String? filter,
    int offset = 0,
    int limit = 25,
  }) async => [
    for (final id in filter == null ? [1, 2] : [2, 1])
      ChatChannel(id: id, title: '频道 $id', chatableType: 'Category'),
  ];

  @override
  Future<void> joinChatChannel(int channelId) {
    joins.add(channelId);
    final request = Completer<void>();
    requests.add(request);
    return request.future;
  }
}

class _BrowseChat extends _Chat {
  final requests = <(String?, int)>[];
  final pages = <Completer<List<ChatChannel>>>[];

  @override
  Future<List<ChatChannel>> browseChatChannels({
    String? filter,
    int offset = 0,
    int limit = 25,
  }) async {
    requests.add((filter, offset));
    if (requests.length == 1) return _channels(1, 25);
    final page = Completer<List<ChatChannel>>();
    pages.add(page);
    return page.future;
  }
}

List<ChatChannel> _channels(int first, int count) => [
  for (var i = first; i < first + count; i++)
    ChatChannel(
      id: i,
      title: '频道 $i',
      chatableType: 'Category',
      currentUserMembership: const ChatChannelMembership(following: true),
    ),
];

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

Future<void> _toEnd(WidgetTester tester, {Finder? row}) async {
  final scroll = Scrollable.of(
    tester.element((row ?? find.byType(FluxListItem)).first),
  );
  scroll.position.jumpTo(scroll.position.maxScrollExtent);
  await tester.pump();
}

Future<_Chat> _open(WidgetTester tester, Widget page, {_Chat? fake}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 720);
  tester.view.padding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
  final service = fake ?? _Chat();
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        messageBusInitProvider.overrideWithBuild((_, _) {}),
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
  testWidgets('频道在窗口放大后无需手动滚动即可补满，短页停止加载', (tester) async {
    final api = _BrowseChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    tester.view.physicalSize = const Size(390, 2500);
    await tester.pump();
    expect(api.requests, [(null, 0), (null, 25)]);
    api.pages.single.complete(_channels(26, 1));
    await tester.pumpAndSettle();
    expect(find.text('频道 26'), findsOneWidget);
    expect(api.requests, hasLength(2));
  });

  testWidgets('公共频道翻页失败后重试原偏移，去重不改变下一页偏移，整页重复则停止', (tester) async {
    final api = _BrowseChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    await _toEnd(tester);
    expect(api.requests, [(null, 0), (null, 25)]);
    api.pages.single.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    expect(find.text('频道 25'), findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(api.requests.last, (null, 25));
    api.pages.last.complete(_channels(25, 25));
    await tester.pumpAndSettle();
    expect(find.text('频道 25'), findsOneWidget);
    await _toEnd(tester);
    expect(api.requests.last, (null, 50));
    api.pages.last.complete(_channels(25, 25));
    await tester.pumpAndSettle();
    expect(find.text('频道 49'), findsOneWidget);
    expect(
      tester.widget<PagedListFooter>(find.byType(PagedListFooter)).hasMore,
      isFalse,
    );
    expect(api.requests, hasLength(4));
  });

  testWidgets('频道搜索和刷新废弃在途分页，新查询从首屏开始，空结果仍可刷新', (tester) async {
    final api = _BrowseChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    await _toEnd(tester);
    await tester.enterText(find.byType(FluxSearchBar), '  tag ');
    api.pages.first.completeError(StateError('old'));
    await tester.pump();
    expect(find.text(S.current.common_loadFailedTapRetry), findsNothing);
    await tester.pump(const Duration(milliseconds: 320));
    expect(api.requests.last, ('tag', 0));
    api.pages.last.complete(_channels(100, 25));
    await tester.pumpAndSettle();
    expect(find.text('频道 100'), findsOneWidget);
    await _toEnd(tester);
    expect(api.requests.last, ('tag', 25));
    final pending = api.pages.last;
    Future<void> refresh() => tester
        .widget<DesktopRefreshIndicator>(find.byType(DesktopRefreshIndicator))
        .onRefresh();
    final refreshing = refresh();
    await tester.pump();
    expect(api.requests.last, ('tag', 0));
    expect(find.text('频道 124'), findsOneWidget);
    api.pages.last.complete([]);
    await refreshing;
    await tester.pumpAndSettle();
    pending.complete(_channels(125, 3));
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsOneWidget);
    final again = refresh();
    api.pages.last.complete(_channels(200, 1));
    await again;
    await tester.pumpAndSettle();
    expect(find.text('频道 200'), findsOneWidget);
    expect(api.requests, [
      (null, 0),
      (null, 25),
      ('tag', 0),
      ('tag', 25),
      ('tag', 0),
      ('tag', 0),
    ]);
  });

  testWidgets('加入频道防连点，搜索重排后能独立重试，成功切换为进入', (tester) async {
    final api = _JoinChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    final s = S.current;
    final join = find.text(s.chat_joinChannel);
    await tester.tap(join.first);
    await tester.tap(join.first);
    await tester.pumpAndSettle();
    expect(api.joins, [1]);
    expect(find.text(s.chat_joiningChannel), findsOneWidget);
    await tester.tap(join);
    await tester.pumpAndSettle();
    expect(api.joins, [1, 2]);
    await tester.enterText(find.byType(EditableText), '频道');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    api.requests[1].complete();
    api.requests[0].completeError(StateError('raw server response'));
    await tester.pumpAndSettle();
    Finder inRow(int index, String label) => find.descendant(
      of: find.byType(FluxListItem).at(index),
      matching: find.text(label),
    );
    expect(inRow(0, s.chat_enterChannel), findsOneWidget);
    expect(inRow(1, s.chat_joinChannelFailed), findsOneWidget);
    expect(find.textContaining('raw server response'), findsNothing);
    await tester.tap(inRow(1, s.common_retry));
    await tester.pumpAndSettle();
    expect(api.joins, [1, 2, 1]);
    expect(find.text(s.chat_joinChannelFailed), findsNothing);
    api.requests.last.complete();
    await tester.pumpAndSettle();
    expect(find.text(s.chat_enterChannel), findsNWidgets(2));
  });

  testWidgets('加入频道时权限不足不提示重试，网络故障和超时可原位重试', (tester) async {
    final api = _JoinChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    final s = S.current;
    final request = RequestOptions(path: '/chat');
    final join = find.text(s.chat_joinChannel);
    await tester.tap(join.first);
    api.requests.single.completeError(
      DioException.badResponse(
        statusCode: 403,
        requestOptions: request,
        response: Response(requestOptions: request, statusCode: 403),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(s.network_forbidden), findsOneWidget);
    expect(find.text(s.common_retry), findsNothing);
    await tester.tap(join.first, warnIfMissed: false);
    expect(api.joins, [1]);
    await tester.tap(join.last);
    api.requests.last.completeError(
      DioException(
        requestOptions: request,
        type: DioExceptionType.connectionError,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(s.error_networkUnavailable), findsOneWidget);
    await tester.tap(find.text(s.common_retry));
    api.requests.last.completeError(TimeoutException('timeout'));
    await tester.pumpAndSettle();
    expect(api.joins, [1, 2, 2]);
    expect(
      find.text(s.chat_actionTimeout(s.chat_joinChannelFailed)),
      findsOneWidget,
    );
    expect(find.text(s.common_retry), findsOneWidget);
    expect(find.text(s.network_forbidden), findsOneWidget);
  });

  testWidgets('加入频道限流等待跨搜索生效，时间到后恢复加入，关闭页面时取消计时', (tester) async {
    final api = _JoinChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    final s = S.current;
    final join = find.text(s.chat_joinChannel);
    await tester.tap(join.first);
    api.requests.single.completeError(RateLimitException(12));
    await tester.pumpAndSettle();
    final wait = find.text(s.network_rateLimitedWait(s.time_seconds(12)));
    expect(wait, findsOneWidget);
    expect(find.text(s.common_retry), findsNothing);
    await tester.enterText(find.byType(EditableText), '频道');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(wait, findsOneWidget);
    await tester.tap(join.last, warnIfMissed: false);
    expect(api.joins, [1]);
    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    expect(wait, findsNothing);
    await tester.tap(join.last);
    expect(api.joins, [1, 1]);
    api.requests.last.completeError(RateLimitException(120));
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 120));
    expect(tester.takeException(), isNull);
  });

  testWidgets('离开频道列表后加入失败不再更新界面', (tester) async {
    final api = _JoinChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    await tester.tap(find.text(S.current.chat_joinChannel).first);
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    api.requests.single.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(S.current.chat_joinChannelFailed), findsNothing);
  });

  testWidgets('离开浏览页后加入成功，仍会刷新会话列表', (tester) async {
    final api = _JoinChat();
    await _open(tester, const ChatBrowseChannelsPage(), fake: api);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatBrowseChannelsPage)),
      listen: false,
    );
    var refreshed = false;
    final sub = container.listen(chatChannelsProvider, (_, next) {
      if (next.isRefreshing) refreshed = true;
    });
    addTearDown(sub.close);
    await tester.tap(find.text(S.current.chat_joinChannel).first);
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(refreshed, isFalse);
    api.requests.single.complete();
    await tester.pumpAndSettle();
    expect(refreshed, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final (page, name, service) in [
    (const ChatBrowseChannelsPage(), '频道 2', _BrowseChat.new),
    (const ChatChannelMembersPage(channelId: 7), 'initial2', _DelayedMembers.new),
  ]) {
    testWidgets('${page.runtimeType} 分隔线跳过头像，与名称对齐', (tester) async {
      await _open(tester, page, fake: service());
      final title = find.text(name);
      final row = find.ancestor(of: title, matching: find.byType(FluxListItem));
      final insets = tester.widget<FluxListItem>(row).dividerInsets;
      expect(
        tester.getTopLeft(row).dx + insets.start,
        tester.getTopLeft(title).dx,
      );
      expect(insets.end, FluxListGroup.defaultDividerInsets.end);
    });
  }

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
    expect(
      find.widgetWithText(FluxEmptyState, S.current.chat_noMatchingMembers),
      findsOneWidget,
    );
    expect(
      tester.widget<AppEmptyIcon>(find.byType(AppEmptyIcon)).icon,
      AppIcons.searchEmpty,
    );
  });

  testWidgets('聊天搜索在键盘弹出时区分输入提示、加载中和无匹配结果', (tester) async {
    final api = await _open(tester, const ChatSearchPage(channelId: 7));
    tester.view.viewInsets = const FakeViewPadding(bottom: 420);
    await tester.pumpAndSettle();
    final icon = find.byType(AppEmptyIcon);
    expect(tester.widget<AppEmptyIcon>(icon).icon, AppIcons.magnifier);
    final field = find.byType(FluxSearchBar);
    await tester.enterText(field, '未匹配');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(FluxEmptyState), findsNothing);
    api.searches.single.complete((messages: <ChatMessage>[], hasMore: false));
    await tester.pumpAndSettle();
    expect(tester.widget<AppEmptyIcon>(icon).icon, AppIcons.searchEmpty);
    final title = find.text(S.current.chat_searchNoResults);
    expect(
      tester.getTopLeft(icon).dy,
      greaterThan(tester.getBottomLeft(field).dy),
    );
    final keyboardTop =
        tester.view.physicalSize.height - tester.view.viewInsets.bottom;
    expect(tester.getBottomLeft(title).dy, lessThanOrEqualTo(keyboardTop));
  });

  testWidgets('聊天消息加载和摘要沿用同一信息流卡面，显示作者、时间和命中内容', (tester) async {
    final api = await _open(tester, const ChatSearchPage());
    await tester.enterText(find.byType(FluxSearchBar), '收到');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 420));
    expect(find.byType(Skeleton), findsOneWidget);
    final cards = find.byType(ActivityCardFrame);
    final first = tester.getTopLeft(cards.first);
    final avatar = tester.getRect(find.byType(SkeletonCircle).first);
    final leading = tester.widget<ActivityCardFrame>(cards.first).leadingWidth;
    expect(avatar.left + leading, tester.getTopLeft(find.byType(SkeletonBox).first).dx);
    expect(tester.widget<ActivityCardFrame>(cards.first).onTap, isNull);
    api.searches.single.complete((
      messages: [
        ChatMessage(
          id: 1,
          channelId: 7,
          user: const ChatUser(id: 2, username: 'bob'),
          createdAt: DateTime.utc(2026),
          message: '未截取的原文',
          cooked: '',
          excerpt: '<b>收到</b>',
        ),
      ],
      hasMore: false,
    ));
    await tester.pumpAndSettle();
    expect(find.byType(Skeleton), findsNothing);
    expect(find.byType(FluxListItem), findsNothing);
    expect(tester.getTopLeft(cards), first);
    expect(tester.getRect(find.byType(SmartAvatar)), avatar);
    expect(tester.widget<ActivityCardFrame>(cards).onTap, isNotNull);
    expect(tester.widget<ActivityCardFrame>(cards).leadingWidth, leading);
    expect(avatar.left + leading, tester.getTopLeft(find.text('bob')).dx);
    expect(find.byType(RelativeTimeText), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    expect(
      find.descendant(of: cards, matching: find.text('收到')),
      findsOneWidget,
    );
    expect(find.text('未截取的原文'), findsNothing);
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
    await _toEnd(tester, row: find.byType(ActivityCardFrame));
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
      tester.getTopLeft(find.byType(ActivityCardFrame)).dy,
      tester.getRect(bar).bottom + 12,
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
