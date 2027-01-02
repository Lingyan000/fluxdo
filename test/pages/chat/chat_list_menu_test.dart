import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/pages/chat/channel/chat_channel_page.dart';
import 'package:fluxdo/pages/chat/chat_browse_channels_page.dart';
import 'package:fluxdo/pages/chat/chat_channel_info_page.dart';
import 'package:fluxdo/pages/chat/chat_list_page.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/chat/chat_messages_provider.dart';
import 'package:fluxdo/providers/chat/chat_typing_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart'
    show sharedPreferencesProvider;
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Chat extends Fake implements DiscourseService {
  final reads = <(int, int?)>[];
  final leaves = <int>[];
  final pending = <Completer<void>>[];

  @override
  Future<List<ChatChannel>> browseChatChannels({
    String? filter,
    int offset = 0,
    int limit = 25,
  }) async => const [
    ChatChannel(
      id: 7,
      title: '新加入的频道',
      chatableType: 'Category',
      currentUserMembership: ChatChannelMembership(following: true),
    ),
  ];

  @override
  Future<List<ChatChannelMember>> getChatChannelMembers(
    int channelId, {
    int offset = 0,
    int limit = 50,
    String? username,
  }) async => const [];

  @override
  Future<void> leaveChatChannel(int channelId) {
    leaves.add(channelId);
    final request = Completer<void>();
    pending.add(request);
    return request.future;
  }

  @override
  Future<void> markChatChannelRead(int channelId, {int? messageId}) async {
    reads.add((channelId, messageId));
  }
}

const _channels = ChatChannelsState(
  publicChannels: [
    ChatChannel(
      id: 7,
      title: '开发调优',
      chatableType: 'Category',
      lastMessage: ChatMessage(id: 91, channelId: 7, message: '消息', cooked: ''),
    ),
  ],
  directMessageChannels: [
    ChatChannel(
      id: 9,
      title: 'Mori',
      chatableType: 'DirectMessage',
      currentUserMembership: ChatChannelMembership(muted: true, starred: true),
    ),
  ],
  tracking: {7: ChatChannelTracking(unreadCount: 3)},
);

Future<_Chat> _open(
  WidgetTester tester, {
  required bool desktop,
  Widget home = const ChatListPage(),
  ChatChannelsState channels = _channels,
  Future<ChatChannelsState>? pendingChannels,
  VoidCallback? onLoadChannels,
  ChatMessagesState messages = const ChatMessagesState(),
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = desktop
      ? const Size(1080, 700)
      : const Size(390, 844);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final service = _Chat();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(service),
        currentUserProvider.overrideWithBuild((_, _) => null),
        chatChannelsProvider.overrideWithBuild((_, _) {
          onLoadChannels?.call();
          return pendingChannels ?? Future.value(channels);
        }),
        chatMessagesProvider((
          channelId: 7,
          threadId: null,
          targetMessageId: null,
        )).overrideWithBuild((_, _) async => messages),
        chatTypingProvider(7).overrideWithBuild((_, _) => const []),
        emojiGroupsProvider.overrideWith((_) => Stream.value(const {})),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: home,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

Future<void> _rightClick(WidgetTester tester, Offset position) async {
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pump();
  expect(find.text(S.current.chat_mute), findsNothing);
  expect(find.text(S.current.chat_unmute), findsNothing);
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('会话列表分隔线与骨架和真实标题的起点一致', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final pending = Completer<ChatChannelsState>();
    await _open(tester, desktop: false, pendingChannels: pending.future);

    void checkRow(Finder row, Finder title) {
      final insets = tester.widget<FluxListItem>(row).dividerInsets;
      expect(
        tester.getTopLeft(row).dx + insets.start,
        tester.getTopLeft(title).dx,
      );
      expect(insets.end, FluxListGroup.defaultDividerInsets.end);
    }

    final skeleton = find.byType(FluxListItem).at(1);
    checkRow(
      skeleton,
      find.descendant(of: skeleton, matching: find.byType(SkeletonBox)).first,
    );
    pending.complete(
      _channels.copyWith(
        publicChannels: [
          ..._channels.publicChannels,
          const ChatChannel(id: 8, title: '技术分享', chatableType: 'Category'),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text('技术分享');
    checkRow(
      find.ancestor(of: title, matching: find.byType(FluxListItem)),
      title,
    );
  });

  testWidgets('手机频道和私信空列表都可以从插画下拉刷新一次', (tester) async {
    var loads = 0;
    await _open(
      tester,
      desktop: false,
      channels: const ChatChannelsState(),
      onLoadChannels: () => loads++,
    );
    final l = S.current;
    expect(loads, 1);
    for (final label in [l.chat_emptyChannels, l.chat_empty]) {
      if (label == l.chat_empty) {
        await tester.tap(find.text(l.chat_sectionDirect));
        await tester.pumpAndSettle();
      }
      final state = find.widgetWithText(FluxEmptyState, label);
      final icon = find.descendant(of: state, matching: find.byType(AppEmptyIcon));
      final before = loads;
      await tester.drag(icon, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(loads, before + 1);
      expect(state, findsOneWidget);
    }
  });

  testWidgets('桌面频道和私信空列表使用各自的插图，右栏不提示选择', (tester) async {
    await _open(tester, desktop: true, channels: const ChatChannelsState());
    final l = S.current;
    void checkList(String title, Object icon) {
      final state = find.widgetWithText(FluxEmptyState, title);
      final image = find.descendant(
        of: state,
        matching: find.byType(AppEmptyIcon),
      );
      expect(tester.widget<AppEmptyIcon>(image).icon, icon);
      expect(find.byType(AppStateIllustration), findsOneWidget);
      expect(find.text(l.chat_selectChannelHint), findsNothing);
    }

    checkList(l.chat_emptyChannels, AppIcons.hash);
    await tester.tap(find.text(l.chat_sectionDirect));
    await tester.pumpAndSettle();
    checkList(l.chat_empty, AppIcons.chat);
  });

  testWidgets('桌面仅在当前分段有可选会话时引导，空分段不影响已打开的会话', (tester) async {
    await _open(
      tester,
      desktop: true,
      channels: ChatChannelsState(publicChannels: _channels.publicChannels),
    );
    final l = S.current;
    final hint = find.text(l.chat_selectChannelHint);
    expect(hint, findsOneWidget);
    await tester.tap(find.text(l.chat_sectionDirect));
    await tester.pumpAndSettle();
    expect(find.text(l.chat_empty), findsOneWidget);
    expect(hint, findsNothing);
    await tester.tap(find.text(l.chat_sectionChannels));
    await tester.pumpAndSettle();
    expect(hint, findsOneWidget);

    await tester.tap(find.byType(ChatChannelAvatar));
    await tester.pumpAndSettle();
    final detail = find.byType(ChatChannelPage);
    final state = tester.state(detail);
    await tester.tap(find.text(l.chat_sectionDirect));
    await tester.pumpAndSettle();
    expect(find.text(l.chat_empty), findsOneWidget);
    expect(tester.state(detail), same(state));
    expect(hint, findsNothing);
  });

  testWidgets('公共频道菜单先确认，取消不发请求，等待时防连点，失败可原位重试', (tester) async {
    final service = await _open(tester, desktop: true);
    final l = S.current;
    Future<void> openDialog() async {
      await _rightClick(tester, tester.getCenter(find.byType(ChatChannelAvatar)));
      await tester.tap(find.text(l.chat_leaveChannel));
      await tester.pumpAndSettle();
      expect(find.text(l.chat_leaveNamedChannelConfirm('开发调优')), findsOneWidget);
      expect(find.text(l.chat_leaveChannelHint), findsOneWidget);
      expect(find.text(l.chat_leaveHint), findsNothing);
    }
    await openDialog();
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(service.leaves, isEmpty);
    await openDialog();
    final leave = find.text(l.chat_leaveChannel);
    await tester.tap(leave);
    await tester.tap(leave);
    await tester.pump();
    expect(service.leaves, [7]);
    expect(find.byType(FluxSpinner), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(FluxAlertDialog), findsOneWidget);
    service.pending.single.completeError(StateError('raw error'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('raw error'), findsNothing);
    expect(find.text(l.chat_leaveChannelFailed), findsOneWidget);
    await tester.tap(leave);
    await tester.pump();
    expect(service.leaves, [7, 7]);
    service.pending.last.complete();
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(find.byType(ChatListPage), findsOneWidget);
  });

  testWidgets('退出请求完成时只移除被覆盖的确认框，不关闭新打开的页面', (tester) async {
    final service = await _open(
      tester,
      desktop: false,
      home: const ChatChannelInfoPage(channelId: 7),
    );
    final leave = find.text(S.current.chat_leaveChannel);
    await tester.ensureVisible(leave);
    await tester.tap(leave);
    await tester.pumpAndSettle();
    await tester.tap(leave.last);
    await tester.pump();
    expect(service.leaves, [7]);
    final page = InteractionPageRoute<void>(
      builder: (_) => const Center(child: Text('新页面')),
    );
    unawaited(navigatorKey.currentState!.push(page));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    service.pending.single.complete();
    await tester.pump();
    expect(page.isCurrent, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsOneWidget);
    expect(find.byType(FluxAlertDialog, skipOffstage: false), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ChatChannelInfoPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('浏览页打开尚未同步的公共频道，保留标题、详情入口和正确的退出语义', (tester) async {
    final service = await _open(
      tester,
      desktop: false,
      channels: const ChatChannelsState(),
      home: const ChatBrowseChannelsPage(),
    );
    final l = S.current;
    await tester.tap(find.text(l.chat_enterChannel));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(FluxEmptyState, l.chat_noMessages),
      findsOneWidget,
    );
    final title = find.text('新加入的频道', findRichText: true);
    expect(title, findsOneWidget);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.byType(ChatChannelInfoPage), findsOneWidget);
    expect(title, findsOneWidget);
    await tester.ensureVisible(find.text(l.chat_leaveChannel));
    await tester.tap(find.text(l.chat_leaveChannel));
    await tester.pumpAndSettle();
    expect(find.text(l.chat_leaveNamedChannelConfirm('新加入的频道')), findsOneWidget);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(service.leaves, isEmpty);
    expect(find.byType(ChatChannelInfoPage), findsOneWidget);
  });

  testWidgets('消息详情补齐频道名，列表同步后仍以列表为准', (tester) async {
    const snapshot = ChatChannel(id: 7, title: '浏览快照', chatableType: 'Category');
    const remote = ChatChannel(id: 7, title: '服务端标题', chatableType: 'Category');
    final messages = const ChatMessagesState(channel: remote).copyWith(loadingPast: false);
    final pending = Completer<ChatChannelsState>();
    await _open(
      tester,
      desktop: false,
      home: const ChatChannelPage(channelId: 7, initialChannel: snapshot),
      pendingChannels: pending.future,
      messages: messages,
    );
    expect(find.text('服务端标题', findRichText: true), findsOneWidget);
    expect(find.text('浏览快照', findRichText: true), findsNothing);
    expect(find.text(S.current.chat_syncingChannel), findsOneWidget);
    pending.complete(_channels);
    await tester.pumpAndSettle();
    expect(find.text('开发调优', findRichText: true), findsOneWidget);
    expect(find.text('服务端标题', findRichText: true), findsNothing);
    expect(find.text(S.current.chat_syncingChannel), findsNothing);
  });

  testWidgets('私聊从手机菜单退出时保留历史提示，点遮罩取消', (tester) async {
    final service = await _open(tester, desktop: false);
    final l = S.current;
    await tester.tap(find.text(l.chat_sectionDirect));
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(ChatChannelAvatar));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.chat_leave));
    await tester.pumpAndSettle();
    expect(find.text(l.chat_leaveHint), findsOneWidget);
    expect(find.text(l.chat_leaveChannelHint), findsNothing);
    await tester.tapAt(const Offset(22, 80));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(service.leaves, isEmpty);
  });

  testWidgets('群聊取消关注只隐藏会话，不误导为退群', (tester) async {
    final service = await _open(
      tester,
      desktop: false,
      home: const ChatChannelInfoPage(
        channelId: 15,
        initialChannel: ChatChannel(id: 15, title: '同学群', chatableType: 'DirectMessage', isGroupDm: true),
      ),
    );
    final l = S.current;
    await tester.ensureVisible(find.text(l.chat_hideGroup));
    await tester.tap(find.text(l.chat_hideGroup));
    await tester.pumpAndSettle();
    expect(find.text(l.chat_hideGroupConfirm), findsOneWidget);
    expect(find.text(l.chat_hideGroupHint), findsOneWidget);
    expect(service.leaves, isEmpty);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
  });

  testWidgets('桌面右键在指针位置打开频道菜单，标为已读只提交一次最新消息', (tester) async {
    final service = await _open(tester, desktop: true);
    final avatar = tester.getCenter(find.byType(ChatChannelAvatar));
    final point = avatar + const Offset(84, 0);
    await _rightClick(tester, point);
    expect(find.byType(FluxSheetScaffold), findsNothing);
    final first = tester.getTopLeft(find.text(S.current.chat_star));
    expect(first.dx - point.dx, inInclusiveRange(0, 72));
    expect(first.dy - point.dy, inInclusiveRange(0, 42));
    expect(find.text(S.current.chat_mute), findsOneWidget);
    expect(find.text(S.current.chat_leaveChannel), findsOneWidget);
    await tester.tap(find.text(S.current.chat_markRead));
    await tester.pumpAndSettle();
    expect(service.reads, [(7, 91)]);
  });

  testWidgets('已读私信显示取消收藏、恢复通知和退出会话，点空白只收起菜单', (tester) async {
    final service = await _open(tester, desktop: true);
    await tester.tap(find.text(S.current.chat_sectionDirect));
    await tester.pumpAndSettle();
    await _rightClick(tester, tester.getCenter(find.byType(ChatChannelAvatar)));
    expect(find.text(S.current.chat_unstar), findsOneWidget);
    expect(find.text(S.current.chat_unmute), findsOneWidget);
    expect(find.text(S.current.chat_leave), findsOneWidget);
    expect(find.text(S.current.chat_markRead), findsNothing);
    await tester.tapAt(const Offset(680, 500));
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_unstar), findsNothing);
    expect(service.reads, isEmpty);
    expect(find.byType(ChatListPage), findsOneWidget);
  });

  testWidgets('手机长按继续使用底部操作面板', (tester) async {
    final service = await _open(tester, desktop: false);
    await tester.longPress(find.byType(ChatChannelAvatar));
    await tester.pumpAndSettle();
    expect(find.byType(FluxSheetScaffold), findsOneWidget);
    await tester.tap(find.text(S.current.chat_markRead));
    await tester.pumpAndSettle();
    expect(service.reads, [(7, 91)]);
  });
}
