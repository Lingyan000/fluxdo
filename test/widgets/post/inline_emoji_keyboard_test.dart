import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:chat_bottom_container/constants.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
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
import 'package:fluxdo/widgets/markdown_editor/uploads/upload_task_panel.dart';
import 'package:fluxdo/widgets/post/inline_emoji_panel.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_input.dart';
import 'package:fluxdo/widgets/post/post_item/post_voting_comment_sheet.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRender;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';
import '../../helpers/memory_draft_store.dart';

Future<void> _pumpHost(
  WidgetTester tester,
  Widget home, {
  Map<String, Object> preferences = const {},
}) async {
  PlatformUtils.debugDesktopOverride = false;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 840);
  tester.view.viewPadding = const FakeViewPadding(bottom: 24);
  tester.view.padding = const FakeViewPadding(bottom: 24);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(preferences);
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
        child: AppWindow(
          navigatorKey: navigatorKey,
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

Future<void> _checkKeyboardDismiss(
  WidgetTester tester, {
  double safeBottomOutsideGrid = 0,
}) async {
  final picker = find.byType(EmojiPicker);
  expect(find.byTooltip(':smile:'), findsOneWidget);
  final panelRect = tester.getRect(picker);
  final inputRect = tester.getRect(find.byType(FluxTextField));
  expect(panelRect.height + safeBottomOutsideGrid, 320);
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
      expect(tester.getRect(find.byType(FluxTextField)), inputRect);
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

  testWidgets('快捷回复增删缩略图平滑让位，上传时锁定发送和展开，删除后保留文字和键盘', (tester) async {
    mockComposerMessage({});
    final session = await _openQuickReply(
      tester,
      target: Post.fromJson({'id': 73, 'post_number': 2, 'username': 'alice'}),
    );
    session.insertText('文字');
    await tester.pump();
    final field = find.byType(FluxTextField);
    final tiles = find.byType(UploadGridTile);
    final expand = find.ancestor(
      of: findAppIcon(AppIcons.expand),
      matching: find.byType(FluxIconButton),
    );
    final send = find.ancestor(
      of: find.text(S.current.common_send),
      matching: find.byType(FluxButton),
    );
    final top = tester.getTopLeft(field).dy;
    expect(find.byTooltip(S.current.editor_blockImage), findsOneWidget);
    final first = Completer<UploadResult>();
    session.addImage(
      path: 'a.png',
      name: 'a.png',
      execute: (_, _) => first.future,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final middle = tester.getTopLeft(field).dy;
    await tester.pump(const Duration(milliseconds: 200));
    expect(middle, lessThan(top));
    expect(middle, greaterThan(tester.getTopLeft(field).dy));
    expect(tester.widget<FluxIconButton>(expand).onPressed, isNull);
    expect(tester.widget<FluxButton>(send).onPressed, isNull);
    expect(tiles, findsOneWidget);
    final left = tester.getTopLeft(tiles).dx;
    session.addImage(
      path: 'b.png',
      name: 'b.png',
      execute: (_, _) async =>
          UploadResult(shortUrl: 'upload://b.png', originalFilename: 'b.png'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tiles, findsNWidgets(2));
    final thumbnail = tester.widget<Image>(
      find.descendant(of: tiles.last, matching: find.byType(Image)),
    );
    expect((thumbnail.image as ResizeImage).policy, ResizeImagePolicy.fit);
    expect(thumbnail.fit, BoxFit.cover);
    final right = tester.getTopLeft(tiles.last).dx;
    await tester.tap(
      find.descendant(of: tiles.first, matching: findAppIcon(AppIcons.close)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(tiles.last).dx, inExclusiveRange(left, right));
    first.complete(
      UploadResult(shortUrl: 'upload://a.png', originalFilename: 'a.png'),
    );
    await tester.pump(const Duration(milliseconds: 240));
    expect(tiles, findsOneWidget);
    expect(tester.getTopLeft(tiles).dx, left);
    expect(tester.widget<FluxIconButton>(expand).onPressed, isNotNull);
    expect(tester.widget<FluxButton>(send).onPressed, isNotNull);
    final remove = find.descendant(
      of: tiles,
      matching: findAppIcon(AppIcons.close),
    );
    final sending = Completer<bool>();
    final submitted = session.submit((_, _, _) => sending.future);
    await tester.pump();
    expect(remove.hitTestable(), findsNothing);
    sending.complete(false);
    await submitted;
    await tester.pump();
    expect(remove.hitTestable(), findsOneWidget);
    expect(session.content, contains('upload://b.png'));
    await tester.tap(remove);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tiles, findsNothing);
    expect(tester.getTopLeft(field).dy, top);
    expect(session.content, '文字');
    expect(tester.testTextInput.isVisible, isTrue);
    session.close();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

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
      lessThan(tester.getTopLeft(find.byType(FluxTextField)).dy),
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
    expect(findAppIcon(AppIcons.warning), findsOneWidget);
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
      matching: find.descendant(
        of: find.byType(ComposerMessageBanner),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(
      tester.getSize(scroll).height,
      lessThan(tester.getSize(body).height),
    );
    expect(
      tester.getBottomLeft(scroll).dy,
      lessThan(tester.getTopLeft(find.byType(FluxTextField)).dy),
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
    await tester.tap(findAppIcon(AppIcons.smile));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await _checkKeyboardDismiss(tester);

    await tester.tap(findAppIcon(AppIcons.keyboard));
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
    double inputTop() => tester.getTopLeft(find.byType(FluxTextField)).dy;
    final expanded = inputTop();
    final collapsed = expanded + 44;

    await tester.tap(findAppIcon(AppIcons.smile));
    await tester.pump();
    expect(inputTop(), expanded);
    await _keyboardFrame(tester, 240);
    final partial = inputTop();
    expect(partial, allOf(greaterThan(expanded), lessThan(collapsed)));

    await tester.tap(findAppIcon(AppIcons.keyboard));
    await tester.pump();
    expect(inputTop(), closeTo(partial, 0.01));
    await _keyboardFrame(tester, 320);
    expect(inputTop(), allOf(greaterThan(expanded), lessThan(partial)));
    await tester.pumpAndSettle();
    expect(inputTop(), expanded);

    await tester.tap(findAppIcon(AppIcons.smile));
    await tester.pump();
    await _keyboardFrame(tester, 0);
    await tester.pumpAndSettle();
    expect(inputTop(), collapsed);

    await tester.tap(find.byType(FluxTextField));
    await tester.pump();
    expect(inputTop(), collapsed);
    await _keyboardFrame(tester, 120);
    expect(inputTop(), allOf(greaterThan(expanded), lessThan(collapsed)));
    await _keyboardFrame(tester, 320);
    await tester.pumpAndSettle();
    expect(inputTop(), expanded);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Boost 首次展开按方向复用键盘高度，过滤浮动键盘和过渡帧', (tester) async {
    const portrait = ChatBottomContainerPrefKey.keyboardHeightPortrait;
    const landscape = ChatBottomContainerPrefKey.keyboardHeightLandscape;
    await _pumpHost(
      tester,
      FluxScaffold(
        body: Builder(
          builder: (context) => FluxButton(
            onPressed: () => showBoostInputSheet(context),
            child: const Text('Boost'),
          ),
        ),
      ),
      preferences: {portrait: 352.0, landscape: 80.0},
    );
    final prefs = await SharedPreferences.getInstance();
    await tester.tap(find.text('Boost'));
    await tester.pumpAndSettle();
    final panel = find.byType(InlineEmojiPanel);
    expect(tester.getSize(panel).height, 352);
    tester.view.physicalSize = const Size(840, 400);
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, 280 + 24);
    tester.view.physicalSize = const Size(400, 840);
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, 352);

    final input = find.byType(FluxInputShell);
    final start = tester.getRect(input);
    await tester.tap(findAppIcon(AppIcons.keyboard));
    await tester.pump();
    for (final h in [60.0, 214.0, 310.0]) {
      await _keyboardFrame(tester, h);
      expect(tester.getRect(input), start);
      expect(prefs.getDouble(portrait), 352);
    }
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(prefs.getDouble(portrait), 310);
    expect(prefs.getDouble(landscape), 80);
    final settled = tester.getRect(input);
    expect(settled.top, start.top + 42);
    await tester.tap(findAppIcon(AppIcons.smile));
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, 310);
    expect(tester.getRect(input), settled);
    await _keyboardFrame(tester, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Boost 点输入框可切换键盘，收键盘时不重建表情网格且切回键盘不塌底', (tester) async {
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = const Size(400, 840);
    addTearDown(tester.view.display.reset);
    await _pumpHost(
      tester,
      FluxScaffold(
        body: Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => showBoostInputSheet(context),
            child: const Text('Boost'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Boost'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FluxTextField));
    await tester.pump();
    await _keyboardFrame(tester, 320);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.byType(EmojiPicker), findsNothing);
    final inputRect = tester.getRect(find.byType(FluxTextField));
    await tester.tap(findAppIcon(AppIcons.smile));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await _checkKeyboardDismiss(tester, safeBottomOutsideGrid: 24);

    // 表情 → 键盘：键盘未升起前及升起中途输入栏稳稳停在 320 位不塌底。
    await tester.tap(findAppIcon(AppIcons.keyboard));
    await tester.pump();
    expect(find.byType(EmojiPicker), findsNothing);
    for (final height in [0.0, 80.0, 200.0, 320.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.getRect(find.byType(FluxTextField)), inputRect);
    }

    // 系统收起键盘后，保留正文、输入连接和两端留白，面板底色延伸到手势区。
    final editor = find.byType(EditableText);
    final state = tester.state<EditableTextState>(editor);
    await tester.enterText(editor, 'abc');
    for (final height in [260.0, 100.0, 12.0, 0.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.state<EditableTextState>(editor), same(state));
      final surface = tester.getRect(
        find
            .descendant(
              of: find.byType(FluxSheetSurface),
              matching: find.byType(FluxSurface),
            )
            .first,
      );
      final shell = tester.getRect(find.byType(FluxInputShell));
      expect(surface.left, 0);
      expect(surface.right, 400);
      expect(surface.bottom, 840 - height);
      expect(shell.center.dy, (surface.top + 840 - height.clamp(24, 320)) / 2);
      final toggle = tester.getRect(findAppIcon(AppIcons.smile));
      expect(shell.contains(toggle.center), isTrue);
      expect(tester.getTopLeft(editor).dx - shell.left, 46);
      expect(shell.right - tester.getTopRight(editor).dx, 14);
      expect(find.text('3/16'), findsNothing);
    }
    expect(state.widget.controller.text, 'abc');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('问答评论弹层表情与键盘互切对齐键盘高度、收键盘不重建网格且切回不塌底', (tester) async {
    await _pumpHost(
      tester,
      FluxScaffold(
        body: Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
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
    final inputRect = tester.getRect(find.byType(FluxTextField));

    await tester.tap(findAppIcon(AppIcons.smile));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await _checkKeyboardDismiss(tester);

    await tester.tap(findAppIcon(AppIcons.keyboard));
    await tester.pump();
    expect(find.byType(EmojiPicker), findsNothing);
    for (final height in [0.0, 80.0, 200.0, 320.0]) {
      await _keyboardFrame(tester, height);
      expect(tester.getRect(find.byType(FluxTextField)), inputRect);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
