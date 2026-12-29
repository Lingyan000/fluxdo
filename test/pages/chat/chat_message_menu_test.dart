import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/models/chat/chat_user.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/pages/chat/channel/chat_message_menu.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chat_reactions.dart';

const _message = ChatMessage(
  id: 42,
  channelId: 7,
  message: '明天见',
  cooked: '<p>明天见</p>',
  user: ChatUser(id: 1, username: 'alice', name: 'Alice'),
  availableFlags: ['spam'],
  bookmark: ChatMessageBookmark(id: 5),
  pinned: true,
);
const _moderated = ChatChannel(
  id: 7,
  chatableType: 'Category',
  canManagePins: true,
  canDeleteSelf: true,
);
const _source = ValueKey('message-source');
const _preview = ValueKey('message-preview');
final _more = find.byWidgetPredicate(
  (w) => w is AppIcon && w.icon == AppIcons.add,
);

Future<List<ChatMessageMenuResult?>> _host(
  WidgetTester tester, {
  ChatMessage message = _message,
  bool self = false,
  ChatChannel? channel,
  List<String> quickReactions = const [],
  Size size = const Size(390, 844),
  String? content,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await cacheChatReactions(tester, quickReactions);

  final results = <ChatMessageMenuResult?>[];
  final caps = ChatMessageCaps.compute(
    message: message,
    isSelf: self,
    channel: channel,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(const <String, List<Emoji>>{}),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: Center(
              child: FluxContextMenuSource(
                key: _source,
                onShowMenu: (source, press) async {
                  if (press.secondary) {
                    results.add(
                      await showChatMessageContextMenu(
                        context: source,
                        globalPosition: press.position!,
                        message: message,
                        caps: caps,
                        quickReactions: quickReactions,
                      ),
                    );
                    return;
                  }
                  final result = await showChatMessageActionsOverlay(
                    context: source,
                    press: press,
                    message: message,
                    caps: caps,
                    quickReactions: quickReactions,
                    bubbleBuilder: (_) =>
                        Text(content ?? message.message, key: _preview),
                  );
                  results.add(result);
                },
                child: SizedBox(
                  width: 212,
                  height: 52,
                  child: Center(child: Text(message.message)),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return results;
}

Future<void> _open(WidgetTester tester) async {
  await tester.longPress(find.byKey(_source));
  await tester.pumpAndSettle();
  expect(
    FluxContextMenu.activeSource.value,
    same(tester.element(find.byKey(_source))),
  );
  expect(find.byKey(_preview), findsOneWidget);
}

void main() {
  testWidgets('本人消息根据频道权限提供编辑、删除和取消置顶，菜单退场后返回一次结果', (tester) async {
    final results = await _host(tester, self: true, channel: _moderated);
    await _open(tester);
    final s = S.current;
    expect(find.text(s.chat_menuEdit), findsOneWidget);
    final delete = find.text(s.chat_menuDelete);
    final trash = find.byWidgetPredicate(
      (widget) => widget is AppIcon && widget.icon == AppIcons.trash,
    );
    expect(tester.getRect(trash).right, lessThan(tester.getRect(delete).left));
    final iconContext = tester.element(trash);
    expect(
      IconTheme.of(iconContext).color,
      FluxTheme.of(iconContext).colors.danger,
    );
    expect(find.text(s.chat_menuRemoveBookmark), findsOneWidget);
    expect(find.text(s.chat_menuFlag), findsNothing);
    expect(find.text(s.chat_menuPin), findsNothing);
    await tester.tap(find.text(s.chat_menuUnpin));
    await tester.pump();
    expect(results, isEmpty);
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(results, [(ChatMessageAction.unpin, null)]);
  });

  testWidgets('他人消息可举报，不显示本人操作，点遮罩取消后可以再次长按', (tester) async {
    final results = await _host(tester);
    await _open(tester);
    final s = S.current;
    expect(find.text(s.chat_menuFlag), findsOneWidget);
    expect(find.text(s.chat_menuEdit), findsNothing);
    expect(find.text(s.chat_menuDelete), findsNothing);
    expect(find.text(s.chat_menuUnpin), findsNothing);
    await tester.tapAt(const Offset(5, 42));
    await tester.pumpAndSettle();
    expect(results, [null]);
    expect(FluxContextMenu.activeSource.value, isNull);
    await _open(tester);
    await tester.tap(find.text(s.chat_menuReply));
    await tester.pumpAndSettle();
    expect(results, [null, (ChatMessageAction.reply, null)]);
  });

  // 已删除的内容不能复制或选择，能否恢复另看消息所属和频道权限。
  for (final self in [true, false]) {
    testWidgets('已删除的${self ? '本人' : '他人'}消息按权限展示恢复，隐藏反应和原文操作', (tester) async {
      final results = await _host(
        tester,
        message: _message.copyWith(deletedAt: DateTime.utc(2026, 1, 1)),
        self: self,
        channel: _moderated,
        quickReactions: const ['heart'],
      );
      await _open(tester);
      final s = S.current;
      expect(find.text(s.chat_menuCopyLink), findsOneWidget);
      expect(find.text(s.chat_menuCopy), findsNothing);
      expect(find.text(s.chat_menuSelect), findsNothing);
      expect(find.text(s.chat_menuReply), findsNothing);
      expect(find.text(s.chat_menuEdit), findsNothing);
      expect(find.image(chatReactionImage('heart')), findsNothing);
      expect(_more, findsNothing);
      expect(
        find.text(s.chat_menuRestore),
        self ? findsOneWidget : findsNothing,
      );
      await tester.tap(
        find.text(self ? s.chat_menuRestore : s.chat_menuCopyLink),
      );
      await tester.pumpAndSettle();
      expect(results, [
        (self ? ChatMessageAction.restore : ChatMessageAction.copyLink, null),
      ]);
    });
  }

  testWidgets('快捷表情在预览上方，点选后只返回表情名', (tester) async {
    final results = await _host(
      tester,
      quickReactions: const ['heart', 'laughing'],
    );
    await _open(tester);
    final reaction = find.image(chatReactionImage('laughing'));
    expect(
      tester.getBottomLeft(reaction).dy,
      lessThan(tester.getTopLeft(find.byKey(_preview)).dy),
    );
    await tester.tap(reaction);
    await tester.pump();
    expect(results, isEmpty);
    await tester.pumpAndSettle();
    expect(results, [(null, 'laughing')]);
    expect(FluxContextMenu.activeSource.value, isNull);
  });

  testWidgets('更多表情等长按菜单收起后再展示，关闭选择器不会留下第二层菜单', (tester) async {
    final results = await _host(tester, quickReactions: const ['heart']);
    await _open(tester);
    await tester.tap(_more);
    await tester.pump();
    expect(find.byType(EmojiPicker), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(find.byType(EmojiPicker), findsOneWidget);
    expect(results, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(EmojiPicker), findsNothing);
    expect(results, [null]);
    expect(find.byKey(_source).hitTestable(), findsOneWidget);
  });

  testWidgets('桌面右键只打开锚点菜单，点快捷表情正确返回', (tester) async {
    final results = await _host(
      tester,
      size: const Size(1280, 850),
      quickReactions: const ['heart', '+1', 'laughing', 'eyes', 'wave'],
    );
    await tester.tap(
      find.byKey(_source),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(find.text(S.current.chat_menuFlag), findsOneWidget);
    await tester.tap(find.image(chatReactionImage('heart')));
    await tester.pumpAndSettle();
    expect(results, [(null, 'heart')]);
    expect(find.text(S.current.chat_menuFlag), findsNothing);
  });

  testWidgets('窄屏长消息预览可独立滚动，反应条及菜单动作仍可用', (tester) async {
    final results = await _host(
      tester,
      self: true,
      channel: _moderated,
      size: const Size(320, 568),
      content: List.filled(80, '这是一条很长的消息').join('\n'),
      quickReactions: const [
        'heart',
        '+1',
        'laughing',
        'eyes',
        'wave',
        'fire',
        'tada',
      ],
    );
    await _open(tester);
    final scrollable = Scrollable.of(tester.element(find.byKey(_preview)));
    final viewport = tester.getRect(find.byWidget(scrollable.widget));
    expect(viewport.left, greaterThanOrEqualTo(0));
    expect(viewport.right, lessThanOrEqualTo(320));
    expect(viewport.height, greaterThan(0));
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    final reaction = find.image(chatReactionImage('heart'));
    final before = tester.getCenter(reaction);
    await tester.dragFrom(viewport.center, const Offset(0, -75));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(tester.getCenter(reaction), before);
    final morePosition = tester.getCenter(_more);
    await tester.drag(reaction, const Offset(-135, 0));
    await tester.pumpAndSettle();
    expect(find.image(chatReactionImage('tada')).hitTestable(), findsOneWidget);
    expect(tester.getCenter(_more), morePosition);
    final delete = find.text(S.current.chat_menuDelete);
    await tester.ensureVisible(delete);
    await tester.pumpAndSettle();
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(results, [(ChatMessageAction.delete, null)]);
  });
}
