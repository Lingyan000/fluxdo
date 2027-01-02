import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';

import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../support/chat_reactions.dart';
import '../../support/flux_ui_finders.dart';

import 'package:fluxdo/widgets/markdown_editor/composer_submit_button.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/models/chat/chat_user.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/chat/channel/chat_channel_page.dart';
import 'package:fluxdo/pages/chat/channel/chat_message_menu.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/chat/chat_messages_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart'
    show sharedPreferencesProvider;
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/height_reporter.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_sticker_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ImagePicker extends ImagePickerPlatform {
  _ImagePicker(this.paths);
  final List<String> paths;
  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => paths.map(XFile.new).toList();
}

const _pastLoading = ValueKey('chat_loading_past');
const _futureLoading = ValueKey('chat_loading_future');

class _ChannelService extends Fake implements DiscourseService {
  final deleted = <List<int>>[];
  final quoted = <List<int>>[];
  final quoteResult = Completer<String>();

  @override
  Future<void> deleteChatMessages(int channelId, List<int> messageIds) async {
    deleted.add(messageIds);
  }

  @override
  Future<String> quoteChatMessages(int channelId, List<int> messageIds) {
    quoted.add(messageIds);
    return quoteResult.future;
  }

  @override
  Future<List<ChatMessage>> getChannelPins(int channelId) async => [
    ChatMessage(id: 1, channelId: channelId, message: '频道公告', cooked: ''),
  ];

  @override
  Future<void> markChannelPinsRead(int channelId) async {}
}

class _CurrentUser extends CurrentUserNotifier {
  _CurrentUser(this.user);
  final User? user;

  @override
  Future<User?> build() async => user;
}

class _Channels extends ChatChannelsNotifier {
  @override
  Future<ChatChannelsState> build() async => const ChatChannelsState();
}

List<ChatMessage> _messages(
  int first,
  int last, {
  bool variedHeights = false,
  ChatUser? sender,
}) => [
  for (var id = first; id <= last; id++)
    ChatMessage(
      id: id,
      user: sender,
      channelId: 1,
      message: '消息 $id',
      cooked:
          '<p>${List.filled(variedHeights ? id % 5 + 1 : 1, '消息 $id').join('<br>')}</p>',
      createdAt: variedHeights
          ? DateTime.utc(2026, 9, 15).add(Duration(minutes: id * 8))
          : null,
    ),
];

class _Messages extends ChatMessagesNotifier {
  _Messages({
    int count = 40,
    int? threadId = 1,
    ChatUser? sender,
    this.variedHeights = false,
    bool canLoadMoreFuture = true,
  }) : initial = ChatMessagesState(
         messages: _messages(
           101,
           100 + count,
           variedHeights: variedHeights,
           sender: sender,
         ),
         canLoadMorePast: true,
         canLoadMoreFuture: canLoadMoreFuture,
       ),
       super((channelId: 1, threadId: threadId, targetMessageId: null));

  final ChatMessagesState initial;
  final bool variedHeights;
  int pastCalls = 0;
  int futureCalls = 0;
  Completer<void>? _pastRequest;
  Completer<void>? _futureRequest;

  Completer<void>? sendRequest;
  int sendCalls = 0;
  @override
  Future<void> send(
    String raw, {
    int? inReplyToId,
    List<int> uploadIds = const [],
  }) async {
    sendCalls++;
    await sendRequest!.future;
  }

  Completer<ChatMessagesState>? reloadRequest;
  @override
  Future<ChatMessagesState> build() async =>
      reloadRequest == null ? initial : await reloadRequest!.future;

  @override
  Future<void> loadPast() async {
    pastCalls++;
    state = AsyncData(state.requireValue.copyWith(loadingPast: true));
    _pastRequest = Completer<void>();
    await _pastRequest!.future;
  }

  @override
  Future<void> loadFuture() async {
    futureCalls++;
    state = AsyncData(state.requireValue.copyWith(loadingFuture: true));
    _futureRequest = Completer<void>();
    await _futureRequest!.future;
  }

  void finishPast({int count = 0, bool hasMore = true}) {
    final current = state.requireValue;
    final first = current.messages.first.id;
    state = AsyncData(
      current.copyWith(
        messages: [
          ..._messages(first - count, first - 1, variedHeights: variedHeights),
          ...current.messages,
        ],
        loadingPast: false,
        canLoadMorePast: hasMore,
      ),
    );
    _pastRequest?.complete();
    _pastRequest = null;
  }

  void finishFuture({int count = 0, bool hasMore = true}) {
    final current = state.requireValue;
    final last = current.messages.last.id;
    state = AsyncData(
      current.copyWith(
        messages: [
          ...current.messages,
          ..._messages(last + 1, last + count, variedHeights: variedHeights),
        ],
        loadingFuture: false,
        canLoadMoreFuture: hasMore,
      ),
    );
    _futureRequest?.complete();
    _futureRequest = null;
  }

  void receiveMessage() {
    final current = state.requireValue;
    final id = current.messages.last.id + 1;
    state = AsyncData(
      current.copyWith(
        messages: [
          ...current.messages,
          ..._messages(id, id, variedHeights: variedHeights),
        ],
      ),
    );
  }

  void addReplyReference(int messageId, int targetId) {
    final current = state.requireValue;
    state = AsyncData(
      current.copyWith(
        messages: [
          for (final message in current.messages)
            if (message.id == messageId)
              ChatMessage(
                id: message.id,
                channelId: message.channelId,
                message: message.message,
                cooked: message.cooked,
                inReplyTo: ChatMessageReplyRef(
                  id: targetId,
                  excerpt: '定位到消息 $targetId',
                ),
              )
            else
              message,
        ],
      ),
    );
  }

  Completer<void>? windowRequest;
  int olderWindowCount = 25;

  @override
  Future<bool> loadWindowAround(int messageId) async {
    if (state.requireValue.messages.any((m) => m.id == messageId)) {
      return true;
    }
    windowRequest = Completer<void>();
    await windowRequest!.future;
    state = AsyncData(
      ChatMessagesState(
        messages: _messages(
          messageId - olderWindowCount,
          messageId + 25,
          variedHeights: true,
        ),
        canLoadMorePast: true,
        canLoadMoreFuture: true,
      ),
    );
    return true;
  }

  void removeMessage(int id) {
    state = AsyncData(
      state.requireValue.copyWith(
        messages: state.requireValue.messages.where((m) => m.id != id).toList(),
      ),
    );
  }
}

Future<ScrollController> _pumpPage(
  WidgetTester tester,
  _Messages messages, {
  TargetPlatform platform = TargetPlatform.android,
  FluxThemeData? theme,
  TextScaler textScaler = TextScaler.noScaling,
  int? initialMessageId,
  bool highContrast = false,
  bool blurEnabled = true,
  User? user,
  _ChannelService? service,
}) async {
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(const <String, List<Emoji>>{}),
        ),
        currentUserProvider.overrideWith(() => _CurrentUser(user)),
        chatChannelsProvider.overrideWith(_Channels.new),
        if (!messages.isThread || service != null)
          discourseServiceProvider.overrideWithValue(
            service ?? _ChannelService(),
          ),
        chatMessagesProvider((
          channelId: 1,
          threadId: messages.threadId,
          targetMessageId: initialMessageId,
        )).overrideWith(() => messages),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          theme: theme ?? FluxThemeData.standard(platform: platform),
          builder: (context, child) => BlurSettingsScope(
            settings: BlurSettings(enabled: blurEnabled),
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: textScaler, highContrast: highContrast),
              child: child!,
            ),
          ),
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: ChatChannelPage(
            channelId: 1,
            threadId: messages.threadId,
            initialMessageId: initialMessageId,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester
      .widget<CustomScrollView>(find.byType(CustomScrollView))
      .controller!;
}

Future<void> _disposePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _historyStart(
  WidgetTester tester,
  ScrollController controller,
) async {
  // 变高消息物化后，最老一行可能超出初次估算的滚动范围。
  for (var i = 0; i < 3 && controller.position.extentAfter > 0; i++) {
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
  }
}

Future<void> _nearHistory(
  WidgetTester tester,
  ScrollController controller,
) async {
  // 先布局最老的行，让变高列表的预估范围收敛到实际范围。
  controller.jumpTo(controller.position.maxScrollExtent);
  await tester.pumpAndSettle();
  controller.jumpTo(controller.position.maxScrollExtent - 320);
  await tester.pumpAndSettle();
}

Finder _visibleMessage(WidgetTester tester) {
  final top = tester.getBottomLeft(find.byType(FluxPageBar)).dy;
  final bottom = tester.getTopLeft(find.byType(FluxTextField)).dy;
  final visible = find
      .byWidgetPredicate(
        (widget) =>
            widget is KeyedSubtree &&
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith('chat_msg_'),
      )
      .evaluate()
      .firstWhere((element) {
        final rect = tester.getRect(find.byKey(element.widget.key!));
        return rect.top >= top && rect.bottom <= bottom;
      });
  return find.byKey(visible.widget.key!);
}

Future<void> _messageAction(
  WidgetTester tester,
  int id,
  String action,
) async {
  final row = find.byKey(ValueKey('chat_msg_$id'));
  final press = await tester.startGesture(
    tester.getCenter(row),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pump(const Duration(milliseconds: 130));
  await press.up();
  await tester.pumpAndSettle();
  await tester.tap(find.text(action));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlatformUtils.debugDesktopOverride = false;
  });

  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  group('消息多选', () {
    final toolbar = find.byType(FluxFloatingToolbar);
    final editor = find.byType(FluxTextField);
    Finder row(int id) => find.byKey(ValueKey('chat_msg_$id'));
    Finder mark(int id) => find.descendant(
      of: row(id),
      matching: find.byType(FluxCheckboxIndicator),
    );
    Finder tool(String label) => find.descendant(
      of: toolbar,
      matching: find.byWidgetPredicate(
        (widget) => widget is FluxIconButton && widget.label == label,
      ),
    );

    testWidgets('长按进入，整行和尾部复选标记都可切换，系统返回先恢复草稿', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.reset);
      await cacheChatReactions(tester, await loadQuickReactions());
      await _pumpPage(tester, _Messages(count: 6, canLoadMoreFuture: false));
      final l = S.current;
      tester.widget<FluxTextField>(editor).controller!.text = '未发送的消息';
      await tester.pumpAndSettle();
      await tester.longPress(
        find.descendant(
          of: row(103),
          matching: find.byType(FluxContextMenuSource),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chat_menuSelect));
      await tester.pumpAndSettle();
      expect(editor, findsNothing);
      expect(find.text(l.chat_selectedCount(1)), findsOneWidget);
      expect(tester.widget<FluxCheckboxIndicator>(mark(103)).value, isTrue);
      expect(tester.getCenter(mark(103)).dx, greaterThan(340));
      final bar = tester.getRect(toolbar);
      expect(bar.width, lessThan(390));
      expect(bar.center.dx, closeTo(195, 1));
      expect(bar.bottom, lessThan(844 - 24));
      expect(tester.getRect(row(106)).bottom, lessThan(bar.top));
      expect(find.text(l.chat_selectionQuote), findsOneWidget);
      expect(find.text(l.chat_menuCopy), findsOneWidget);
      expect(
        tester.widget<FluxIconButton>(tool(l.chat_menuDelete)).onPressed,
        isNull,
      );
      await tester.tap(row(104));
      await tester.pumpAndSettle();
      expect(find.text(l.chat_selectedCount(2)), findsOneWidget);
      await tester.tap(mark(103));
      await tester.pumpAndSettle();
      expect(find.text(l.chat_selectedCount(1)), findsOneWidget);
      expect(tester.widget<FluxCheckboxIndicator>(mark(103)).value, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FluxCheckboxIndicator), findsNothing);
      expect(tool(l.chat_menuDelete), findsNothing);
      expect(tester.widget<FluxTextField>(editor).controller!.text, '未发送的消息');
      await _disposePage(tester);
    });

    testWidgets('桌面取消末项退出，旧引用请求完成不影响新选择', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      final service = _ChannelService();
      await _pumpPage(
        tester,
        _Messages(count: 4),
        service: service,
        platform: TargetPlatform.windows,
      );
      final l = S.current;
      await _messageAction(tester, 103, l.chat_menuSelect);
      await tester.tap(row(102));
      await tester.pumpAndSettle();
      await tester.tap(tool(l.chat_selectionQuote));
      await tester.pump();
      expect(service.quoted, [
        [102, 103],
      ]);
      expect(
        tester.widget<FluxIconButton>(tool(l.chat_selectionQuote)).onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip(l.common_cancel));
      await tester.pumpAndSettle();
      await _messageAction(tester, 104, l.chat_menuSelect);
      service.quoteResult.complete('旧的引用');
      await tester.pumpAndSettle();
      expect(tester.widget<FluxCheckboxIndicator>(mark(104)).value, isTrue);
      await tester.tap(mark(104));
      await tester.pumpAndSettle();
      expect(editor, findsOneWidget);
      await _disposePage(tester);
    });

    testWidgets('桌面 Tab 按消息行移动，空格勾选，复制按消息顺序拼接', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      final messenger = tester.binding.defaultBinaryMessenger;
      final clipboard = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _pumpPage(
        tester,
        _Messages(count: 4),
        platform: TargetPlatform.windows,
      );
      final l = S.current;
      await _messageAction(tester, 104, l.chat_menuSelect);
      Focus.of(tester.element(mark(101))).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(mark(102))).hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(find.text(l.chat_selectedCount(2)), findsOneWidget);
      await tester.tap(tool(l.chat_menuCopy));
      await tester.pumpAndSettle();
      expect(clipboard, ['消息 102\n\n消息 104']);
      expect(editor, findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await _disposePage(tester);
    });

    testWidgets('历史窗口多选保留阅读位置，窄窗放大文字时工具栏收纳操作', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      final controller = await _pumpPage(
        tester,
        _Messages(),
        platform: TargetPlatform.windows,
        textScaler: TextScaler.linear(1.6),
      );
      await _nearHistory(tester, controller);
      final visible = _visibleMessage(tester);
      final key = tester.widget<KeyedSubtree>(visible).key! as ValueKey<String>;
      final id = int.parse(key.value.substring('chat_msg_'.length));
      final before = tester.getTopLeft(visible);
      final l = S.current;
      await _messageAction(tester, id, l.chat_menuSelect);
      expect(tester.getTopLeft(visible).dy, closeTo(before.dy, 1));
      await tester.tap(mark(id));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(visible).dy, closeTo(before.dy, 1));
      await _messageAction(tester, id, l.chat_menuSelect);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(174, 800);
      addTearDown(tester.view.reset);
      await tester.pumpAndSettle();
      expect(tester.getRect(toolbar).width, lessThanOrEqualTo(174));
      expect(find.text(l.common_more), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _disposePage(tester);
    });

    testWidgets('删除只提交确认过的消息，确认期间移除消息会使旧确认失效', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      final service = _ChannelService();
      final messages = _Messages(
        count: 4,
        sender: const ChatUser(id: 3, username: 'tester'),
      );
      await _pumpPage(
        tester,
        messages,
        service: service,
        user: User(
          id: 3,
          username: 'tester',
          trustLevel: 1,
          hidePresence: true,
        ),
        platform: TargetPlatform.windows,
      );
      final l = S.current;
      await _messageAction(tester, 102, l.chat_menuSelect);
      await tester.tap(row(103));
      await tester.pumpAndSettle();
      final delete = tool(l.chat_menuDelete);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.text(l.chat_deleteSelectedConfirm(2)), findsOneWidget);
      expect(service.deleted, isEmpty);
      messages.removeMessage(103);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chat_menuDelete).last);
      await tester.pumpAndSettle();
      expect(service.deleted, isEmpty);
      expect(find.text(l.chat_selectedCount(1)), findsOneWidget);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.text(l.chat_deleteSelectedConfirm(1)), findsOneWidget);
      await tester.tap(find.text(l.chat_menuDelete).last);
      await tester.pumpAndSettle();
      expect(service.deleted, [
        [102],
      ]);
      expect(editor, findsOneWidget);
      await _disposePage(tester);
    });
  });

  testWidgets('倒序消息首屏贴底即有顶栏模糊，到历史起点恢复实色', (tester) async {
    final controller = await _pumpPage(tester, _Messages());
    final bar = find.byType(FluxPageBar);
    final surface = find.descendant(
      of: bar,
      matching: find.byType(FluxBarSurface),
    );
    final viewport = tester.getRect(find.byType(CustomScrollView));
    expect(viewport.top, tester.getRect(bar).top);
    expect(tester.widget<FluxBarSurface>(surface).mode, FluxBarBackground.blur);

    await _historyStart(tester, controller);
    expect(
      tester.widget<FluxBarSurface>(surface).mode,
      FluxBarBackground.solid,
    );
    final first = find.byKey(const ValueKey('chat_msg_101'));
    expect(
      tester.getTopLeft(first).dy,
      closeTo(tester.getRect(bar).bottom + 8, 1),
    );
    controller.jumpTo(controller.position.maxScrollExtent - 64);
    await tester.pumpAndSettle();
    expect(tester.widget<FluxBarSurface>(surface).mode, FluxBarBackground.blur);
    await _disposePage(tester);
  });

  testWidgets('短消息列表不模糊，历史补齐后无需手动滚动就能开启', (tester) async {
    final messages = _Messages(count: 1);
    final controller = await _pumpPage(tester, messages);
    final surface = find.descendant(
      of: find.byType(FluxPageBar),
      matching: find.byType(FluxBarSurface),
    );
    expect(
      tester.widget<FluxBarSurface>(surface).mode,
      FluxBarBackground.solid,
    );
    messages.finishPast(count: 40);
    await tester.pumpAndSettle();
    expect(controller.position.extentBefore, 0);
    expect(tester.widget<FluxBarSurface>(surface).mode, FluxBarBackground.blur);
    await _disposePage(tester);
  });

  for (final (highContrast, blurEnabled) in [
    (false, true),
    (true, true),
    (false, false),
  ]) {
    testWidgets('频道置顶横幅和消息各避让一次 高对比度=$highContrast 模糊=$blurEnabled', (
      tester,
    ) async {
      final controller = await _pumpPage(
        tester,
        _Messages(threadId: null),
        highContrast: highContrast,
        blurEnabled: blurEnabled,
      );
      final bar = tester.getRect(find.byType(FluxPageBar));
      final banner = tester.getRect(
        find.ancestor(
          of: find.text(S.current.chat_pinnedBanner),
          matching: find.byType(HeightReporter),
        ),
      );
      final viewport = tester.getRect(find.byType(CustomScrollView));
      expect(viewport.top, highContrast || !blurEnabled ? bar.bottom : bar.top);
      expect(banner.top, bar.bottom);
      await _historyStart(tester, controller);
      final first = find.byKey(const ValueKey('chat_msg_101'));
      expect(tester.getTopLeft(first).dy, closeTo(banner.bottom + 8, 1));
      await _disposePage(tester);
    });
  }

  testWidgets('通知从历史消息进入时准确定位且不触发分页', (tester) async {
    final messages = _Messages(count: 200, variedHeights: true);
    await _pumpPage(tester, messages, initialMessageId: 120);
    final target = find.byKey(const ValueKey('chat_msg_120'));
    expect(target, findsOneWidget);
    final bar = tester.getRect(find.byType(FluxPageBar));
    expect(tester.getTopLeft(target).dy, closeTo(bar.bottom, 1));
    expect(messages.pastCalls, 0);
    expect(messages.futureCalls, 0);
    await _disposePage(tester);
  });

  testWidgets('引用定位与新消息同帧到达时仍落到原目标', (tester) async {
    final messages = _Messages(
      count: 200,
      variedHeights: true,
      canLoadMoreFuture: false,
    );
    await _pumpPage(tester, messages);
    messages.addReplyReference(300, 120);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat_msg_120')), findsNothing);
    await tester.tap(find.text('定位到消息 120'));
    await tester.pump();
    messages.receiveMessage();
    await tester.pump();
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('chat_msg_120'));
    expect(target, findsOneWidget);
    expect(
      tester
          .getRect(find.byType(CustomScrollView))
          .contains(tester.getCenter(target)),
      isTrue,
    );
    expect(messages.pastCalls, 0);
    expect(messages.futureCalls, 0);
    await _disposePage(tester);
  });

  testWidgets('聊天附件在手机上首排提供拍照、相册和文件，插入操作在下方同组', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await _pumpPage(tester, _Messages());
    final s = S.current;
    await tester.tap(find.byTooltip(s.chat_attach));
    await tester.pumpAndSettle();

    final camera = tester.getCenter(find.text(s.chat_attachCamera));
    final gallery = tester.getCenter(find.text(s.chat_attachGallery));
    final file = tester.getCenter(find.text(s.chat_attachFile));
    expect(camera.dx, lessThan(gallery.dx));
    expect(gallery.dx, lessThan(file.dx));
    expect(camera.dy, gallery.dy);
    expect(file.dy, gallery.dy);
    final insert = find.widgetWithText(FluxListGroup, s.chat_insertTemplate);
    expect(tester.getTopLeft(insert).dy, greaterThan(file.dy));
    expect(
      find.descendant(of: insert, matching: find.text(s.chat_insertDateTime)),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _disposePage(tester);
  });

  testWidgets('聊天附件在桌面保留四项菜单和组间分隔线', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await _pumpPage(tester, _Messages(), platform: TargetPlatform.windows);
    final s = S.current;
    await tester.tap(find.byTooltip(s.chat_attach));
    await tester.pumpAndSettle();

    expect(find.text(s.chat_attachCamera), findsNothing);
    expect(find.byType(FluxMenuDivider), findsOneWidget);
    for (final label in [
      s.chat_attachGallery,
      s.chat_attachFile,
      s.chat_insertTemplate,
      s.chat_insertDateTime,
    ]) {
      expect(find.widgetWithText(FluxMenuItem<String>, label), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _disposePage(tester);
  });

  for (final count in [1, 2]) {
    testWidgets('聊天选图进入共用确认框，取消不创建附件 count=$count', (tester) async {
      final dir = Directory.systemTemp.createTempSync('chat-images');
      final image = File('${dir.path}/image.gif');
      image.writeAsBytesSync(
        base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
      );
      final original = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _ImagePicker(
        List.filled(count, image.path),
      );
      addTearDown(() async {
        ImagePickerPlatform.instance = original;
        dir.deleteSync(recursive: true);
      });
      await _pumpPage(tester, _Messages());
      await tester.tap(find.byTooltip(S.current.chat_attach));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.chat_attachGallery));
      await tester.pumpAndSettle();
      expect(
        find.byType(count == 1 ? ImageUploadDialog : MultiImageUploadDialog),
        findsOneWidget,
      );
      await tester.tap(find.text(S.current.common_cancel));
      await tester.pumpAndSettle();
      expect(find.byType(ImageUploadDialog), findsNothing);
      expect(find.byType(MultiImageUploadDialog), findsNothing);
      expect(find.text('image.gif'), findsNothing);
      await _disposePage(tester);
    });
  }

  testWidgets('消息菜单取消保留草稿，长按滑选回复绑定原消息', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await cacheChatReactions(tester, await loadQuickReactions());
    await _pumpPage(tester, _Messages(count: 6));
    final field = find.byType(FluxTextField);
    final input = tester.widget<FluxTextField>(field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, '没写完的草稿');
    await tester.pumpAndSettle();
    expect(input.controller!.text, '没写完的草稿');
    final row = find.descendant(
      of: find.byKey(const ValueKey('chat_msg_103')),
      matching: find.byType(FluxContextMenuSource),
    );
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_menuReply), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(input.focusNode!.hasFocus, isTrue);
    expect(input.controller!.text, '没写完的草稿');

    final gesture = await tester.startGesture(tester.getCenter(row));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await gesture.moveTo(tester.getCenter(find.text(S.current.chat_menuReply)));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(find.text(S.current.chat_replyingTo('')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-composer-surface')),
        matching: find.text('消息 103', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(input.controller!.text, '没写完的草稿');
    await _disposePage(tester);
  });

  testWidgets('消息菜单取消后回到原表情面板', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await cacheChatReactions(tester, await loadQuickReactions());
    await _pumpPage(tester, _Messages(count: 6));
    await tester.tap(find.byTooltip(S.current.chat_emoji));
    await tester.pumpAndSettle();
    expect(find.byType(EmojiStickerPanel), findsOneWidget);
    await tester.longPress(
      find.descendant(
        of: find.byKey(const ValueKey('chat_msg_104')),
        matching: find.byType(FluxContextMenuSource),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_menuReply), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(find.byType(EmojiStickerPanel), findsOneWidget);
    expect(
      tester.widget<FluxTextField>(find.byType(FluxTextField)).readOnly,
      isTrue,
    );
    await _disposePage(tester);
  });

  testWidgets('输入框失焦与重新聚焦时输入条不上下跳', (tester) async {
    await _pumpPage(tester, _Messages());
    final surface = find.byKey(const ValueKey('chat-composer-surface'));
    final field = find.byType(FluxTextField);
    final focusNode = tester.widget<FluxTextField>(field).focusNode!;
    // 进页 autofocus:聚焦但键盘未弹
    expect(focusNode.hasFocus, isTrue);
    final focusedBottom = tester.getRect(surface).bottom;

    // 打开菜单/大图时焦点被新路由抢走
    focusNode.unfocus();
    await tester.pumpAndSettle();
    expect(tester.getRect(surface).bottom, focusedBottom);

    // 菜单关闭后焦点回来
    focusNode.requestFocus();
    await tester.pumpAndSettle();
    expect(tester.getRect(surface).bottom, focusedBottom);
    await _disposePage(tester);
  });

  testWidgets('聊天输入条复用工具栏背景，发送中不重复提交', (tester) async {
    final messages = _Messages()..sendRequest = Completer<void>();
    await _pumpPage(tester, messages);
    final surface = tester.widget<FluxBlurSurface>(
      find.byKey(const ValueKey('chat-composer-surface')),
    );
    expect(surface.recipe, FluxBlurRecipe.toolbar);
    tester.widget<FluxTextField>(find.byType(FluxTextField)).controller!.text =
        '测试发送';
    await tester.pumpAndSettle();
    final submit = find.byType(ComposerSubmitButton);
    expect(tester.getSize(submit), const Size.square(48));
    expect(
      tester.getSize(findFluxButtonFace(submit)),
      const Size.square(36),
      reason: '圆形外观仍紧凑，只恢复触控区域',
    );
    final fieldRect = tester.getRect(find.byType(FluxTextField));
    expect(
      (tester.getCenter(submit).dy - fieldRect.center.dy).abs(),
      lessThanOrEqualTo(3),
    );
    await tester.tap(submit);
    await tester.pump();
    expect(messages.sendCalls, 1);
    expect(tester.widget<ComposerSubmitButton>(submit).busy, true);
    await tester.tap(submit);
    await tester.pump();
    expect(messages.sendCalls, 1);
    messages.sendRequest!.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<ComposerSubmitButton>(submit).busy, false);
    await _disposePage(tester);
  });

  for (final (platform, size) in [
    (TargetPlatform.android, const Size(400, 870)),
    (TargetPlatform.iOS, const Size(375, 812)),
    (TargetPlatform.macOS, const Size(900, 600)),
    (TargetPlatform.android, const Size(870, 400)),
  ]) {
    for (final scale in [1.0, 1.4, 2.0]) {
      testWidgets('聊天按钮单多行中线对齐 $platform $size scale=$scale', (tester) async {
        final desktop = platform == TargetPlatform.macOS;
        PlatformUtils.debugDesktopOverride = desktop;
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final theme = FluxThemeData.standard(
          platform: platform,
          brightness: desktop ? Brightness.dark : Brightness.light,
          density: desktop ? FluxDensity.compact : FluxDensity.touch,
          textTheme: const FluxTypeScale(
            bodyLarge: TextStyle(fontSize: 16, height: 1.5),
          ),
        );
        await _pumpPage(
          tester,
          _Messages(),
          theme: theme,
          textScaler: TextScaler.linear(scale),
        );
        final field = find.byType(FluxTextField);
        final send = find.byType(ComposerSubmitButton);
        final emoji = find.byTooltip(S.current.chat_emoji);
        final attachment = find.byTooltip(S.current.chat_attach);

        void expectAligned() {
          expect(
            tester.getCenter(send).dy,
            closeTo(tester.getCenter(emoji).dy, 0.5),
          );
          expect(
            tester.getCenter(send).dy,
            closeTo(tester.getCenter(attachment).dy, 0.5),
          );
          expect(tester.takeException(), isNull);
        }

        expectAligned();
        expect(
          tester.getCenter(send).dy,
          closeTo(tester.getCenter(field).dy, 0.5),
        );
        // 底色由装饰内部容器绘制，需与输入框外框一致，否则底色偏上
        final fill = find.descendant(
          of: field,
          matching: find.byType(FluxInputDecorator),
        );
        expect(
          tester.getRect(fill).top,
          closeTo(tester.getRect(field).top, 0.5),
        );
        expect(
          tester.getRect(fill).bottom,
          closeTo(tester.getRect(field).bottom, 0.5),
          reason: '单行时输入框底色撑满操作区高度，与按钮同一中线',
        );
        final distanceFromBottom =
            tester.getBottomLeft(field).dy - tester.getCenter(send).dy;
        tester.widget<FluxTextField>(field).controller!.text = '第一行\n第二行\n第三行';
        await tester.pumpAndSettle();
        expectAligned();
        expect(
          tester.getBottomLeft(field).dy - tester.getCenter(send).dy,
          closeTo(distanceFromBottom, 0.5),
          reason: '多行输入时操作键仍跟随最下一行，不浮到输入框中间',
        );
        await _disposePage(tester);
      });
    }
  }

  testWidgets('首屏布局和程序定位不触发分页', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);

    expect(messages.pastCalls, 0);
    expect(messages.futureCalls, 0);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    controller.jumpTo(0);
    await tester.pumpAndSettle();

    expect(messages.pastCalls, 0);
    expect(messages.futureCalls, 0);
    await _disposePage(tester);
  });

  testWidgets('提前加载历史时提示可见，慢请求内不重复加载', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    await _nearHistory(tester, controller);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();

    expect(messages.pastCalls, 1);
    expect(messages.futureCalls, 0);
    expect(find.byKey(_pastLoading), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(_pastLoading)).dy,
      tester.getRect(find.byType(FluxPageBar)).bottom,
    );
    final viewport = tester.getRect(find.byType(CustomScrollView));
    expect(
      viewport.contains(tester.getCenter(find.byKey(_pastLoading))),
      isTrue,
    );

    await gesture.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(seconds: 1));
    expect(messages.pastCalls, 1);

    messages.finishPast(count: 20);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(_pastLoading), findsNothing);
    expect(messages.pastCalls, 1);
    await gesture.up();
    await _disposePage(tester);
  });

  testWidgets('短页保持在边缘时一轮拖动只加载一次，新手势可以重试', (tester) async {
    final messages = _Messages(count: 2);
    await _pumpPage(tester, messages);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    expect(messages.pastCalls, 1);
    messages.finishPast();
    await tester.pump();
    await tester.pump();

    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    expect(messages.pastCalls, 1);
    expect(messages.futureCalls, 0);
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 80));
    await tester.pump();
    expect(messages.pastCalls, 2);
    messages.finishPast(hasMore: false);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 80));
    await tester.pumpAndSettle();
    expect(messages.pastCalls, 2);
    await _disposePage(tester);
  });

  testWidgets('向最新消息滚动只加载未来页，并在输入条上方显示提示', (tester) async {
    final messages = _Messages(count: 2);
    await _pumpPage(tester, messages);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -80));
    await tester.pump();
    expect(messages.futureCalls, 1);
    expect(messages.pastCalls, 0);
    expect(find.byKey(_futureLoading), findsOneWidget);
    expect(find.byKey(_pastLoading), findsNothing);
    expect(
      tester.getBottomLeft(find.byKey(_futureLoading)).dy,
      lessThan(tester.getTopLeft(find.byType(FluxTextField)).dy),
    );

    messages.finishFuture();
    await tester.pumpAndSettle();
    await _disposePage(tester);
  });

  testWidgets('历史页落地及 loading 显隐不挪动当前消息', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    await _nearHistory(tester, controller);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    expect(messages.pastCalls, 1);
    final visibleMessage = find.byKey(const ValueKey('chat_msg_110'));
    expect(visibleMessage, findsOneWidget);
    final before = tester.getTopLeft(visibleMessage);
    final offset = controller.offset;

    messages.finishPast(count: 20);
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(visibleMessage), before);
    expect(controller.offset, offset);
    expect(messages.pastCalls, 1);
    await gesture.up();
    await _disposePage(tester);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final past in [true, false]) {
      testWidgets('拖到分页边界后加载${past ? '历史' : '后续'}消息保留原位 $platform', (
        tester,
      ) async {
        final messages = _Messages(variedHeights: true);
        final controller = await _pumpPage(
          tester,
          messages,
          platform: platform,
        );
        if (past) await _nearHistory(tester, controller);
        final list = find.byType(CustomScrollView);
        final gesture = await tester.startGesture(tester.getCenter(list));
        await gesture.moveBy(Offset(0, past ? 20 : -20));
        await gesture.moveBy(Offset(0, past ? 500 : -120));
        await tester.pump();
        expect(past ? messages.pastCalls : messages.futureCalls, 1);
        expect(
          past
              ? controller.position.extentAfter
              : controller.position.extentBefore,
          0,
        );
        final message = _visibleMessage(tester);
        final before = tester.getTopLeft(message);
        if (past) {
          messages.finishPast(count: 50);
        } else {
          messages.finishFuture(count: 50);
        }
        await tester.pump();
        await tester.pump();
        expect(message, findsOneWidget);
        expect(tester.getTopLeft(message).dy, closeTo(before.dy, 1));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(past ? messages.pastCalls : messages.futureCalls, 1);
        await _disposePage(tester);
      });
    }
  }

  testWidgets('频道轻滑到底后追加一页，松手时的消息留在原位，再轻滑不连翻', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 870));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messages = _Messages(threadId: null, count: 50, variedHeights: true);
    final controller = await _pumpPage(tester, messages);
    expect(find.text(S.current.chat_pinnedBanner), findsOneWidget);
    final list = find.byType(CustomScrollView);
    Future<void> swipe() => tester.timedDrag(
      list,
      const Offset(0, -36),
      const Duration(milliseconds: 900),
    );

    await swipe();
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.position.isScrollingNotifier.value, isFalse);
    expect(find.byKey(_futureLoading), findsOneWidget);
    expect(messages.futureCalls, 1);
    final message = _visibleMessage(tester);
    final before = tester.getTopLeft(message).dy;

    messages.finishFuture(count: 50);
    await tester.pump();
    final firstFrameY = message.evaluate().isEmpty
        ? null
        : tester.getTopLeft(message).dy;
    await tester.pumpAndSettle();
    await swipe();
    await tester.pump();

    expect(
      messages.futureCalls,
      1,
      reason: '追加后原消息的纵坐标从 $before 变为 $firstFrameY',
    );
    expect(firstFrameY, closeTo(before, 1));
    expect(
      tester.getTopLeft(message).dy,
      inInclusiveRange(before - 37, before),
    );
    expect(messages.pastCalls, 0);
    await _disposePage(tester);
  });

  testWidgets('较新消息分页后仍停留在原消息，不跳到最新一页', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(250);
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await gesture.moveBy(const Offset(0, -20));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(messages.futureCalls, 1);

    final visibleMessage = find.byKey(const ValueKey('chat_msg_136'));
    expect(visibleMessage, findsOneWidget);
    final before = tester.getTopLeft(visibleMessage);

    messages.finishFuture(count: 50);
    await tester.pump();
    await tester.pump();
    expect(visibleMessage, findsOneWidget);
    expect(tester.getTopLeft(visibleMessage), before);
    expect(messages.futureCalls, 1);
    await gesture.up();
    await _disposePage(tester);
  });

  testWidgets('长短消息混排时，分页保留响应到达时的位置并允许继续翻页', (tester) async {
    final messages = _Messages(variedHeights: true);
    final controller = await _pumpPage(tester, messages);

    for (var page = 1; page <= 2; page++) {
      controller.jumpTo(controller.position.minScrollExtent + 250);
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(CustomScrollView)),
      );
      await gesture.moveBy(const Offset(0, -20));
      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(messages.futureCalls, page);

      // 网络等待期间继续滑动，不能恢复成请求发出时的旧位置。
      await gesture.moveBy(const Offset(0, -50));
      await tester.pump();
      final message = _visibleMessage(tester);
      final before = tester.getTopLeft(message);
      messages.finishFuture(count: 50);
      await tester.pump();
      await tester.pump();

      expect(message, findsOneWidget);
      expect(tester.getTopLeft(message), before);
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();
      expect(tester.getTopLeft(message).dy, closeTo(before.dy - 40, 1));
      expect(messages.futureCalls, page);
      await gesture.up();
      await tester.pumpAndSettle();
    }
    await _disposePage(tester);
  });

  testWidgets('向旧翻页同时收到实时新消息，不会把阅读位置拉到底部', (tester) async {
    final messages = _Messages(variedHeights: true, canLoadMoreFuture: false);
    final controller = await _pumpPage(tester, messages);
    await _nearHistory(tester, controller);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    expect(messages.pastCalls, 1);

    final message = _visibleMessage(tester);
    final before = tester.getTopLeft(message);
    messages.receiveMessage();
    await tester.pump();
    expect(tester.getTopLeft(message), before);

    messages.finishPast(count: 50);
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(message), before);
    expect(messages.pastCalls, 1);
    await gesture.up();
    await _disposePage(tester);
  });

  testWidgets('分页到最新后，回到底部按钮使用实际下边界', (tester) async {
    final messages = _Messages(variedHeights: true);
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(250);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pump();
    expect(messages.futureCalls, 1);

    messages.finishFuture(count: 50, hasMore: false);
    await tester.pumpAndSettle();
    expect(controller.position.maxScrollExtent, greaterThan(600));
    expect(controller.position.extentBefore, greaterThan(600));
    await tester.tap(find.byType(FluxFloatingButton));
    await tester.pumpAndSettle();

    expect(controller.position.extentBefore, closeTo(0, 1));
    expect(find.byKey(const ValueKey('chat_msg_190')), findsOneWidget);
    expect(messages.futureCalls, 1);
    await _disposePage(tester);
  });

  testWidgets('实时消息仅在贴底时跟随，阅读历史时保持原位', (tester) async {
    final messages = _Messages(variedHeights: true, canLoadMoreFuture: false);
    final controller = await _pumpPage(tester, messages);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 800));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    final message = _visibleMessage(tester);
    final before = tester.getTopLeft(message);
    messages.receiveMessage();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(message), before);

    controller.jumpTo(controller.position.minScrollExtent);
    await tester.pumpAndSettle();
    messages.receiveMessage();
    await tester.pumpAndSettle();
    expect(controller.position.extentBefore, closeTo(0, 1));
    expect(find.byKey(const ValueKey('chat_msg_142')), findsOneWidget);
    await _disposePage(tester);
  });

  testWidgets('分页接缝没有输入条占位造成的空白', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(250);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pump();
    messages.finishFuture(count: 2);
    await tester.pumpAndSettle();
    controller.jumpTo(100);
    await tester.pumpAndSettle();

    final older = tester.getRect(find.byKey(const ValueKey('chat_msg_140')));
    final newer = tester.getRect(find.byKey(const ValueKey('chat_msg_141')));
    expect(older.bottom, closeTo(newer.top, 0.01));
    await _disposePage(tester);
  });

  testWidgets('分页后点击引用仍能定位到新页中尚未渲染的消息', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(250);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pump();
    messages.finishFuture(count: 50);
    await tester.pumpAndSettle();
    messages.addReplyReference(136, 185);
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('chat_msg_185'));
    expect(target, findsNothing);

    await tester.tap(find.text('定位到消息 185'));
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
    final viewport = tester.getRect(find.byType(CustomScrollView));
    expect(viewport.contains(tester.getCenter(target)), isTrue);
    expect(messages.futureCalls, 1);
    await _disposePage(tester);
  });

  testWidgets('回到底部需要重载时显示 loading，完成后显示最新窗口', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(1000);
    await tester.pumpAndSettle();
    messages.reloadRequest = Completer<ChatMessagesState>();

    await tester.tap(find.byType(FluxFloatingButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CustomScrollView), findsNothing);
    expect(find.byType(FluxSpinner), findsOneWidget);

    messages.reloadRequest!.complete(
      ChatMessagesState(messages: _messages(201, 240), canLoadMorePast: true),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(FluxSpinner), findsNothing);
    expect(find.byKey(const ValueKey('chat_msg_240')), findsOneWidget);
    expect(controller.position.extentBefore, closeTo(0, 1));
    await _disposePage(tester);
  });

  testWidgets('定位加载期间回底不重入，定位完成后回底能结束 loading', (tester) async {
    final messages = _Messages(variedHeights: true);
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(1800);
    await tester.pumpAndSettle();
    final visible = tester.widget<KeyedSubtree>(_visibleMessage(tester));
    final visibleId = int.parse(
      (visible.key! as ValueKey<String>).value.substring('chat_msg_'.length),
    );
    messages.addReplyReference(visibleId, 50);
    await tester.pumpAndSettle();
    await tester.tap(find.text('定位到消息 50'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CustomScrollView), findsNothing);
    // 定位尚未结束时回底不能重建 provider 或启动第二个窗口请求。
    await tester.tap(find.byType(FluxFloatingButton));
    await tester.pump();
    expect(messages.windowRequest!.isCompleted, isFalse);
    messages.windowRequest!.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('chat_msg_50'));
    expect(target, findsOneWidget);
    final viewport = tester.getRect(find.byType(CustomScrollView));
    expect(viewport.contains(tester.getCenter(target)), isTrue);
    expect(messages.pastCalls, 0);
    expect(messages.futureCalls, 0);

    messages.reloadRequest = Completer<ChatMessagesState>();
    await tester.tap(find.byType(FluxFloatingButton));
    await tester.pump();
    expect(find.byType(FluxSpinner), findsOneWidget);
    messages.reloadRequest!.complete(
      ChatMessagesState(messages: _messages(201, 240), canLoadMorePast: true),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(FluxSpinner), findsNothing);
    expect(find.byKey(const ValueKey('chat_msg_240')), findsOneWidget);
    await _disposePage(tester);
  });

  testWidgets('定位接近历史起点后，上边界没有整屏空白', (tester) async {
    final messages = _Messages()..olderWindowCount = 0;
    final controller = await _pumpPage(tester, messages);
    messages.addReplyReference(140, 50);
    await tester.pumpAndSettle();
    await tester.tap(find.text('定位到消息 50'));
    await tester.pump();
    messages.windowRequest!.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    await _historyStart(tester, controller);
    final first = find.byKey(const ValueKey('chat_msg_50'));
    expect(first, findsOneWidget);
    final bar = tester.getRect(find.byType(FluxPageBar));
    expect(tester.getTopLeft(first).dy - bar.bottom, closeTo(8, 1));
    await _disposePage(tester);
  });

  testWidgets('固定原点消息被删除后仍留在相邻历史消息', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(tester, messages);
    controller.jumpTo(250);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pump();
    messages.finishFuture(count: 50);
    await tester.pumpAndSettle();
    final message = _visibleMessage(tester);
    final before = tester.getTopLeft(message);

    messages.removeMessage(140);
    await tester.pumpAndSettle();
    expect(message, findsOneWidget);
    expect((tester.getTopLeft(message).dy - before.dy).abs(), lessThan(100));
    expect(find.byKey(const ValueKey('chat_msg_190')), findsNothing);
    await _disposePage(tester);
  });

  testWidgets('短列表回弹不触发相反方向分页', (tester) async {
    final messages = _Messages(count: 2);
    await _pumpPage(tester, messages, platform: TargetPlatform.iOS);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 120));
    await tester.pump();
    expect(messages.pastCalls, 1);
    messages.finishPast();
    await tester.pumpAndSettle();
    expect(messages.pastCalls, 1);
    expect(messages.futureCalls, 0);
    await _disposePage(tester);
  });

  testWidgets('鼠标滚轮接近历史边缘也能分页', (tester) async {
    final messages = _Messages();
    final controller = await _pumpPage(
      tester,
      messages,
      platform: TargetPlatform.windows,
    );
    await _nearHistory(tester, controller);

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(CustomScrollView)),
        scrollDelta: const Offset(0, -100),
      ),
    );
    await tester.pump();
    expect(messages.pastCalls, 1);
    expect(messages.futureCalls, 0);
    messages.finishPast(count: 20);
    await tester.pumpAndSettle();
    await _disposePage(tester);
  });
}
