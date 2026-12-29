import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/pages/chat/chat_list_page.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart'
    show sharedPreferencesProvider;
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Chat extends Fake implements DiscourseService {
  final reads = <(int, int?)>[];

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

Future<_Chat> _open(WidgetTester tester, {required bool desktop}) async {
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
        chatChannelsProvider.overrideWithBuild((_, _) async => _channels),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const ChatListPage(),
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
