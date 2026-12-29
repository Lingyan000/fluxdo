import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/web_bookmark.dart';
import 'package:fluxdo/pages/chat/chat_channel_info_page.dart';
import 'package:fluxdo/pages/my_browser_page.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/sticker_favorites_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/web_bookmark_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/markdown_editor/sticker_manage_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ChatChannels extends ChatChannelsNotifier {
  @override
  Future<ChatChannelsState> build() async => const ChatChannelsState(
    directMessageChannels: [
      ChatChannel(
        id: 12,
        title: '群聊一',
        chatableType: 'DirectMessage',
        isGroupDm: true,
      ),
    ],
  );
}

class _Chat extends Fake implements DiscourseService {
  final attempts = <String?>[];

  @override
  Future<List<ChatChannelMember>> getChatChannelMembers(
    int channelId, {
    int offset = 0,
    int limit = 50,
    String? username,
  }) async => [];

  @override
  Future<void> updateChatChannel(
    int channelId, {
    String? name,
    String? description,
    bool? threadingEnabled,
  }) async {
    attempts.add(name);
    if (attempts.length == 1) throw Exception('保存失败');
  }
}

Future<ProviderContainer> _mount(
  WidgetTester tester,
  Widget page, {
  _Chat? chat,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      if (chat != null) ...[
        discourseServiceProvider.overrideWithValue(chat),
        chatChannelsProvider.overrideWith(_ChatChannels.new),
      ],
    ],
  );
  addTearDown(container.dispose);
  LocaleSettings.setLocale(AppLocale.zh);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: page,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is FluxIconButton && widget.label == label,
);

void main() {
  const desktop = TargetPlatformVariant({TargetPlatform.windows});

  testWidgets('网页收藏编辑留在原位，取消保留旧值，保存保留顺序和时间', (tester) async {
    final container = await _mount(tester, const WebBookmarkListPage());
    final list = container.read(webBookmarkProvider.notifier);
    final created = DateTime.now();
    for (final name in ['A', 'B']) {
      list.add(
        WebBookmark(
          url: 'https://example.org/$name',
          title: name,
          createdAt: created,
        ),
      );
    }
    await tester.pumpAndSettle();
    final edit = _action(S.current.myBrowser_editTitle).last;
    final field = find.byType(EditableText);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    await tester.enterText(field, '未保存');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(find.text('A'), findsOneWidget);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    await tester.enterText(field, '  C ');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    final items = container.read(webBookmarkProvider);
    expect(items.map((item) => item.title), ['B', 'C']);
    expect(items.last.createdAt, created);
    expect(items.last.url, 'https://example.org/A');
    final prefs = await SharedPreferences.getInstance();
    expect(WebBookmarkNotifier(prefs).state.last.title, 'C');
  }, variant: desktop);

  testWidgets('群聊改名拦截空白，失败保留输入，重试后更新原频道', (tester) async {
    final chat = _Chat();
    final container = await _mount(
      tester,
      const ChatChannelInfoPage(channelId: 12),
      chat: chat,
    );
    await tester.tap(_action(S.current.chat_renameGroup));
    await tester.pumpAndSettle();
    final field = find.byType(EditableText);
    await tester.enterText(field, ' ');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chat.attempts, isEmpty);
    expect(find.text(S.current.settings_requiredField), findsOneWidget);
    await tester.enterText(field, ' 新群名 ');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, ' 新群名 ');
    expect(find.text(S.current.settings_saveFailed), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chat.attempts, ['新群名', '新群名']);
    expect(field, findsNothing);
    expect(
      container
          .read(chatChannelsProvider)
          .requireValue
          .directMessageChannels
          .single
          .title,
      '新群名',
    );
  }, variant: desktop);

  testWidgets(
    '表情管理在桌面加入临时行，手机沿用对话框',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final container = await _mount(
        tester,
        FluxScaffold(body: StickerManageSheet(scrollController: controller)),
      );
      final isDesktop = defaultTargetPlatform.isDesktopPlatform;
      await tester.tap(find.text(S.current.sticker_newCategory));
      await tester.pumpAndSettle();
      expect(
        find.byType(FluxAlertDialog),
        isDesktop ? findsNothing : findsOneWidget,
      );
      await tester.enterText(find.byType(EditableText), ' 猫咪 ');
      await tester.tap(
        find.text(isDesktop ? S.current.common_save : S.current.common_confirm),
      );
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);
      expect(container.read(stickerFavoritesProvider).single.name, '猫咪');
      expect(find.text('猫咪'), findsOneWidget);
      await tester.tap(find.byType(FluxMenuButton<VoidCallback>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.sticker_renameCategory));
      await tester.pumpAndSettle();
      expect(
        find.byType(FluxAlertDialog),
        isDesktop ? findsNothing : findsOneWidget,
      );
      final field = find.byType(EditableText);
      expect(tester.widget<EditableText>(field).controller.text, '猫咪');
      await tester.enterText(field, '狗狗');
      await tester.tap(
        find.text(isDesktop ? S.current.common_save : S.current.common_confirm),
      );
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(container.read(stickerFavoritesProvider).single.name, '狗狗');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );
}
