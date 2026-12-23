import 'package:app_icons/app_icons.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/topic_detail_page/controllers/topic_reply_session.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_quick_reply.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_message_banner.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_picker.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_input.dart';
import 'package:fluxdo/widgets/post/post_item/post_voting_comment_sheet.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRender;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/memory_draft_store.dart';

Future<void> _pumpHost(WidgetTester tester, Widget home) async {
  PlatformUtils.debugDesktopOverride = false;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 840);
  tester.view.viewPadding = const FakeViewPadding(bottom: 24);
  tester.view.padding = const FakeViewPadding(bottom: 24);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value({
            'smileys': [
              for (final name in ['smile', 'wave', 'heart'])
                Emoji(
                  name: name,
                  url: '/images/emoji/$name.png',
                  group: 'smileys',
                ),
            ],
          }),
        ),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: home,
        ),
      ),
    ),
  );
}

Future<void> _keyboardFrame(WidgetTester tester, double height) async {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  tester.view.padding = FakeViewPadding(
    bottom: (24.0 - height).clamp(0.0, 24.0),
  );
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump();
}

Future<void> _checkKeyboardDismiss(WidgetTester tester) async {
  final picker = find.byType(EmojiPicker);
  expect(find.byTooltip(':smile:'), findsOneWidget);
  final panelRect = tester.getRect(picker);
  final inputRect = tester.getRect(find.byType(TextField));
  expect(panelRect.height, 320);
  var pickerBuilds = 0;
  final previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    previous?.call(element, builtOnce);
    if (element.widget is EmojiPicker) pickerBuilds++;
  };
  try {
    for (final height in [240.0, 120.0, 12.0, 0.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.getRect(picker), panelRect);
      expect(tester.getRect(find.byType(TextField)), inputRect);
    }
    expect(pickerBuilds, 0);
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
}

Future<TopicReplySession> _openQuickReply(
  WidgetTester tester, {
  String? recentEmoji,
  Post? target,
}) async {
  final source = GlobalKey();
  final session = TopicReplySession(
    topicId: 1,
    localStore: MemoryDraftStore(),
    confirmSwitch: (_, _) async => null,
  );
  addTearDown(session.dispose);
  await _pumpHost(
    tester,
    Stack(
      children: [
        Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(key: source, width: 60, height: 40),
        ),
        Positioned.fill(
          child: TopicQuickReplyLayer(
            session: session,
            sourceKey: source,
            hint: '回复',
            onSend: () {},
            onExpand: (_) {},
          ),
        ),
      ],
    ),
  );
  if (recentEmoji != null) await recordRecentEmoji(recentEmoji);
  if (target == null) {
    session.activeNotifier.value = true;
    session.focusNode.requestFocus();
  } else {
    await session.open(target: target);
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _keyboardFrame(tester, 320);
  return session;
}

void main() {
  void mockComposerMessage(Map<String, dynamic> message) {
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final dio = DiscourseService().dio;
    final mock = InterceptorsWrapper(
      onRequest: (request, handler) {
        handler.resolve(
          Response(
            requestOptions: request,
            data: {
              if (request.path == '/composer_messages.json')
                'composer_messages': [message],
              'draft': null,
              'draft_sequence': 0,
            },
          ),
        );
      },
    );
    dio.interceptors.insert(0, mock);
    addTearDown(() => dio.interceptors.remove(mock));
  }

  testWidgets('快捷回复在输入框上方展示举报摘要，展开短原文和关闭后保留键盘', (tester) async {
    const html = '<p>该楼层已被举报</p>';
    mockComposerMessage({
      'id': 'dont_feed_the_trolls',
      'extraClass': 'urgent',
      'body': html,
    });
    final session = await _openQuickReply(
      tester,
      target: Post.fromJson({'id': 73, 'post_number': 2, 'username': 'alice'}),
    );
    final message = find.text(S.current.composer_flaggedPostWarning);
    final body = find.descendant(
      of: find.byType(ComposerMessageBanner),
      matching: find.byType(FluxdoRender),
    );
    expect(message.hitTestable(), findsOneWidget);
    expect(body, findsNothing);
    expect(
      tester.getBottomLeft(message).dy,
      lessThan(tester.getTopLeft(find.byType(TextField)).dy),
    );
    await tester.tap(message);
    await tester.pump();
    expect(tester.widget<FluxdoRender>(body).cookedHtml, html);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.byTooltip(S.current.common_close));
    await tester.pump();
    expect(message, findsNothing);
    expect(body, findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('继续写');
    expect(session.text.text, '继续写');
    session.close();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('插件的紧急提示直接显示原文，不误标为帖子被举报', (tester) async {
    mockComposerMessage({
      'id': 'plugin_notice',
      'extraClass': 'education-message urgent',
      'body': '<p>此话题即将关闭</p>',
    });
    final session = await _openQuickReply(
      tester,
      target: Post.fromJson({'id': 73, 'post_number': 2, 'username': 'alice'}),
    );
    expect(find.text('此话题即将关闭'), findsOneWidget);
    expect(find.text(S.current.composer_flaggedPostWarning), findsNothing);
    expect(find.byIcon(Symbols.warning_rounded), findsOneWidget);
    expect(find.byTooltip(S.current.post_unfoldFullText), findsNothing);
    session.close();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  final longNotice = '请在发帖前阅读版规。' * 12;
  for (final (name, html, preview) in [
    ('短链接', '<p>查看<a href="/guidelines">规则</a></p>', '查看规则'),
    ('长文', '<p>$longNotice</p>', longNotice),
  ]) {
    testWidgets('未知插件的$name使用原文摘要并可展开', (tester) async {
      mockComposerMessage({'id': 'plugin_notice', 'body': html});
      final session = await _openQuickReply(
        tester,
        target: Post.fromJson({
          'id': 73,
          'post_number': 2,
          'username': 'alice',
        }),
      );
      final banner = find.byType(ComposerMessageBanner);
      final title = find.descendant(of: banner, matching: find.text(preview));
      expect(tester.widget<Text>(title).maxLines, 1);
      await tester.tap(title);
      await tester.pump();
      final body = find.descendant(
        of: banner,
        matching: find.byType(FluxdoRender),
      );
      expect(tester.widget<FluxdoRender>(body).cookedHtml, html);
      expect(tester.testTextInput.isVisible, isTrue);
      session.close();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('快捷回复点提示标题展开长文，收起和关闭都保留键盘与正文', (tester) async {
    mockComposerMessage({
      'id': 'education',
      'body': List.filled(8, '<p>请友善对待社区成员。</p>').join(),
    });
    final session = await _openQuickReply(
      tester,
      target: Post.fromJson({'id': 73, 'post_number': 2, 'username': 'alice'}),
    );
    final title = find.text(S.current.composer_replyTips);
    final body = find.descendant(
      of: find.byType(ComposerMessageBanner),
      matching: find.byType(FluxdoRender),
    );
    tester.testTextInput.enterText('继续写');
    await tester.pump();
    expect(body, findsNothing);
    await tester.tap(title);
    await tester.pump();
    expect(body, findsOneWidget);
    final scroll = find.ancestor(
      of: body,
      matching: find.byType(SingleChildScrollView),
    );
    expect(
      tester.getSize(scroll).height,
      lessThan(tester.getSize(body).height),
    );
    expect(
      tester.getBottomLeft(scroll).dy,
      lessThan(tester.getTopLeft(find.byType(TextField)).dy),
    );
    await tester.tap(title);
    await tester.pump();
    expect(body, findsNothing);
    await tester.tap(find.byTooltip(S.current.common_close));
    await tester.pump();
    expect(title, findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(session.text.text, '继续写');
    session.close();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('快捷回复切换面板时保持输入连接，收键盘时不重建表情网格', (tester) async {
    final session = await _openQuickReply(tester);
    final field = tester.state(find.byType(EditableText));
    await tester.tap(find.byIcon(Symbols.mood_rounded));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await _checkKeyboardDismiss(tester);

    await tester.tap(find.byIcon(Symbols.keyboard_rounded));
    await tester.pump();
    for (final height in [80.0, 200.0, 320.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.state(find.byType(EditableText)), same(field));
      expect(tester.testTextInput.isVisible, isTrue);
    }
    expect(find.byType(EmojiPicker), findsNothing);
    tester.testTextInput.enterText('继续回复');
    expect(session.text.text, '继续回复');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('最近表情随面板切换连续收展，中途切回也从当前位置展开', (tester) async {
    await _openQuickReply(tester, recentEmoji: 'wave');
    double inputTop() => tester.getTopLeft(find.byType(TextField)).dy;
    final expanded = inputTop();
    final collapsed = expanded + 44;

    await tester.tap(find.byIcon(Symbols.mood_rounded));
    await tester.pump();
    expect(inputTop(), expanded);
    await _keyboardFrame(tester, 240);
    final partial = inputTop();
    expect(partial, allOf(greaterThan(expanded), lessThan(collapsed)));

    await tester.tap(find.byIcon(Symbols.keyboard_rounded));
    await tester.pump();
    expect(inputTop(), closeTo(partial, 0.01));
    await _keyboardFrame(tester, 320);
    expect(inputTop(), allOf(greaterThan(expanded), lessThan(partial)));
    await tester.pumpAndSettle();
    expect(inputTop(), expanded);

    await tester.tap(find.byIcon(Symbols.mood_rounded));
    await tester.pump();
    await _keyboardFrame(tester, 0);
    await tester.pumpAndSettle();
    expect(inputTop(), collapsed);

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(inputTop(), collapsed);
    await _keyboardFrame(tester, 120);
    expect(inputTop(), allOf(greaterThan(expanded), lessThan(collapsed)));
    await _keyboardFrame(tester, 320);
    await tester.pumpAndSettle();
    expect(inputTop(), expanded);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Boost 点输入框可切换键盘，收键盘时不重建表情网格且切回键盘不塌底', (tester) async {
    await _pumpHost(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBoostInputSheet(context),
            child: const Text('Boost'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Boost'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await _keyboardFrame(tester, 320);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.byType(EmojiPicker), findsNothing);
    final inputRect = tester.getRect(find.byType(TextField));
    await tester.tap(find.byIcon(Symbols.emoji_emotions_rounded));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await _checkKeyboardDismiss(tester);

    // 表情 → 键盘：键盘未升起前及升起中途输入栏稳稳停在 320 位不塌底。
    await tester.tap(find.byIcon(Symbols.keyboard_rounded));
    await tester.pump();
    expect(find.byType(EmojiPicker), findsNothing);
    for (final height in [0.0, 80.0, 200.0, 320.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.getRect(find.byType(TextField)), inputRect);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('问答评论弹层表情与键盘互切对齐键盘高度、收键盘不重建网格且切回不塌底', (tester) async {
    await _pumpHost(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showPostVotingCommentSheet(
              context,
              postId: 1,
              replyToUsername: 'alice',
            ),
            child: const Text('Comment'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();
    await _keyboardFrame(tester, 320);
    final inputRect = tester.getRect(find.byType(TextField));

    await tester.tap(find.byIcon(Symbols.emoji_emotions_rounded));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await _checkKeyboardDismiss(tester);

    await tester.tap(find.byIcon(Symbols.keyboard_rounded));
    await tester.pump();
    expect(find.byType(EmojiPicker), findsNothing);
    for (final height in [0.0, 80.0, 200.0, 320.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.getRect(find.byType(TextField)), inputRect);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
