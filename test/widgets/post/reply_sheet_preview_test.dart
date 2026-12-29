import 'dart:async';
import 'dart:convert';

import '../../helpers/markdown_worker.dart';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/app_theme.dart' show AppThemeBridge;

import '../../support/flux_ui_finders.dart';

import 'package:flutter/rendering.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/pages/create_topic_page.dart';
import 'package:fluxdo/pages/topic_detail_page/controllers/topic_reply_session.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_docked_composer.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/draft_controller.dart';
import 'package:fluxdo/providers/draft_store_provider.dart';

import '../../helpers/memory_draft_store.dart';

import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_header_actions.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_message_banner.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_desktop_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/content_actions_button.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_renderer.dart';
import 'package:fluxdo/widgets/post/reply_sheet.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRender, ImageRun;
import 'package:shared_preferences/shared_preferences.dart';

enum _ReplyEntry { embedded, modal, quickReply }

Future<void> _pumpReply(
  WidgetTester tester, {
  bool rich = false,
  bool review = false,
  Widget? sheet,
  _ReplyEntry entry = _ReplyEntry.embedded,
  double? width,
  double scale = 1,
  bool dark = false,
  bool desktop = false,
  bool canCreateTopic = false,
  bool canInvite = false,
  Post? modalReplyToPost,
  Future<Draft?>? loadingDraft,
  void Function(String, Future<void>?)? onDraftClosed,
  Future<void> Function(Map)? onSaving,
  Draft? Function()? remoteDraft,
  MemoryDraftStore? draftStore,
  List<Map>? draftWrites,
  List<String>? requests,
  Map<String, dynamic>? composerMessage,
  List<Map<String, dynamic>>? messageQueries,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  if (width != null) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
  }
  addTearDown(tester.view.resetViewInsets);
  SharedPreferences.setMockInitialValues({
    'pref_use_rich_composer': rich,
    'pref_ai_post_review_enabled': review,
  });
  final prefs = await SharedPreferences.getInstance();
  FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
  final mock = InterceptorsWrapper(
    onRequest: (options, handler) async {
      requests?.add('${options.method} ${options.path}');
      if (options.path == '/composer_messages.json') {
        messageQueries?.add(options.queryParameters);
        handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'composer_messages': [?composerMessage],
            },
          ),
        );
        return;
      }
      final draft = remoteDraft?.call();
      if (options.method == 'POST' && options.path == '/drafts.json') {
        draftWrites?.add(Map.of(options.data as Map));
        if (draft != null &&
            (options.data as Map)['sequence'] != draft.sequence) {
          handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.badResponse,
              response: Response(
                requestOptions: options,
                statusCode: 409,
                data: {
                  'errors': ['sequence conflict'],
                },
              ),
            ),
          );
          return;
        }
        if (onSaving != null) await onSaving(options.data as Map);
      }
      handler.resolve(
        Response(
          requestOptions: options,
          data: {
            'success': 'OK',
            'draft': draft?.data.toJsonString(),
            'draft_sequence': draft?.sequence ?? 0,
          },
        ),
      );
    },
  );
  DiscourseService().dio.interceptors.insert(0, mock);
  addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
  await tester.runAsync(() async {
    final loaded = await PreloadedDataService().hydrateFromHtml(
      '<meta id="data-discourse-setup">'
      '<script id="data-preloaded" type="application/json">${jsonEncode({
        'currentUser': {'id': 1, 'username': 'tester', 'can_create_topic': canCreateTopic, 'can_invite_to_forum': canInvite},
        'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
        'site': {'categories': [], 'top_tags': []},
      })}</script>',
    );
    expect(loaded, isTrue);
    await DiscourseCookService().ensureInitialized();
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        localDraftStoreProvider.overrideWithValue(
          draftStore ?? MemoryDraftStore(),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(
            brightness: dark ? Brightness.dark : Brightness.light,
            platform: desktop ? TargetPlatform.macOS : TargetPlatform.android,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: AppThemeBridge(child: child!),
          ),
          home: FluxScaffold(
            body: entry != _ReplyEntry.embedded
                ? Builder(
                    builder: (context) => FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () => showReplySheet(
                        context: context,
                        topicId: 1,
                        topicTitle: '编辑器 [讨论]',
                        isPrivateMessageTopic: false,
                        categoryId: 7,
                        replyToPost: modalReplyToPost,
                        initialContentIsComplete: loadingDraft == null,
                        onDraftClosed: onDraftClosed,
                        morphFrom: entry == _ReplyEntry.quickReply
                            ? const Rect.fromLTWH(12, 280, 360, 160)
                            : null,
                        preloadedDraftFuture:
                            loadingDraft ?? Future.value(null),
                      ),
                      child: const Text('展开回复'),
                    ),
                  )
                : sheet ?? const ReplySheet(),
          ),
        ),
      ),
    ),
  );
  if (entry != _ReplyEntry.embedded) await tester.tap(find.text('展开回复'));
  await tester.pump();
  if (loadingDraft != null) {
    await tester.pump(const Duration(milliseconds: 380));
    return;
  }
  await tester.pump(const Duration(milliseconds: 600));
  // 草稿的本地存储读取需要让平台异步回调完成，再操作被遮罩覆盖的页头。
  for (
    var i = 0;
    i < 20 && find.byType(AppCloseButton).hitTestable().evaluate().isEmpty;
    i++
  ) {
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(AppCloseButton).hitTestable(), findsOneWidget);
}

Future<void> _waitForRichDraft(WidgetTester tester, String text) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    final editors = find.byType(FluxdoEditor).evaluate();
    if (editors.length == 1 &&
        docToMarkdown((editors.single.widget as FluxdoEditor).state.blocks)
                .trim() ==
            text) {
      return;
    }
  }
  fail('富文本内部文档没有同步到云端内容');
}

void main() {
  for (final (id, summary, html) in [
    (
      'too_many_replies',
      () => S.current.composer_replyLimit,
      '<p>新用户暂限回复 5 条。</p>',
    ),
    (
      'solved_topic',
      () => S.current.post_topicSolved,
      '<h3>已有解答</h3><p>有新问题请<a href="/new-topic">新建话题</a>。</p>',
    ),
  ]) {
    testWidgets('同为 education 模板的 $id 显示对应摘要，点开保留站点原文', (tester) async {
      await _pumpReply(
        tester,
        entry: _ReplyEntry.modal,
        width: 320,
        scale: 1.3,
        composerMessage: {'id': id, 'templateName': 'education', 'body': html},
      );
      final title = find.text(summary());
      final body = find.descendant(
        of: find.byType(ComposerMessageBanner),
        matching: find.byType(FluxdoRender),
      );
      expect(title.hitTestable(), findsOneWidget);
      expect(find.text(S.current.composer_replyTips), findsNothing);
      expect(body, findsNothing);
      await tester.tap(title);
      await tester.pump();
      expect(tester.widget<FluxdoRender>(body).cookedHtml, html);
      expect(
        tester.getRect(body).top,
        greaterThan(tester.getRect(title).bottom),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('举报摘要立即显示，展开原文、收起、关闭和切换预览都保留输入', (tester) async {
    const warning = '此帖子已经被举报过以引起版主注意。回复负面内容会可能会引发更多的负面行为 – 确定要继续吗？';
    const html = '<p>$warning</p><p>请查看<a href="/guidelines">社区准则</a></p>';
    final queries = <Map<String, dynamic>>[];
    await _pumpReply(
      tester,
      entry: _ReplyEntry.modal,
      width: 350,
      dark: true,
      modalReplyToPost: Post.fromJson({
        'id': 119,
        'post_number': 8,
        'username': 'alice',
      }),
      messageQueries: queries,
      composerMessage: const {
        'id': 'dont_feed_the_trolls',
        'templateName': 'education',
        'extraClass': 'urgent',
        'wait_for_typing': false,
        'body': html,
      },
    );
    final banner = find.byType(ComposerMessageBanner);
    final preview = find.text(S.current.composer_flaggedPostWarning);
    final body = find.descendant(
      of: banner,
      matching: find.byType(FluxdoRender),
    );
    expect(preview, findsOneWidget);
    expect(find.textContaining(warning), findsNothing);
    expect(body, findsNothing);
    final field = find.descendant(
      of: find.byType(MarkdownEditor),
      matching: find.byType(FluxTextField),
    );
    expect(tester.getTopLeft(banner).dy, lessThan(tester.getTopLeft(field).dy));
    await tester.enterText(field, '正在写的内容');
    final controller = tester.widget<FluxTextField>(field).controller!;
    controller.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    await tester.tap(preview);
    await tester.pump();
    expect(tester.widget<FluxdoRender>(body).cookedHtml, html);
    expect(
      tester.getRect(body).top,
      greaterThan(tester.getRect(preview).bottom),
    );
    await tester.tap(find.byTooltip(S.current.post_foldFullText));
    await tester.pump();
    expect(body, findsNothing);
    expect(preview, findsOneWidget);
    await tester.tap(
      find.descendant(
        of: banner,
        matching: find.byTooltip(S.current.common_close),
      ),
    );
    await tester.pump();
    expect(preview, findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(controller.selection.extentOffset, 2);
    expect(controller.text, '正在写的内容');
    Future<void> togglePreview() async {
      await tester.tap(find.byKey(const ValueKey('composer-header-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-header-preview')));
      await tester.pumpAndSettle();
    }

    await togglePreview();
    expect(find.byKey(const ValueKey('reply-preview')), findsOneWidget);
    await drainMarkdownWorker(tester);
    await togglePreview();
    expect(find.byType(MarkdownEditor), findsOneWidget);
    expect(controller.text, '正在写的内容');
    expect(preview, findsNothing);
    expect(queries, [
      {'composer_action': 'reply', 'topic_id': 1, 'post_id': 119},
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('富文本从草稿恢复不显示延迟提示，输入后出现私信入口', (tester) async {
    final queries = <Map<String, dynamic>>[];
    await _pumpReply(
      tester,
      rich: true,
      width: 390,
      sheet: ReplySheet(
        topicId: 1,
        replyToPost: Post.fromJson({
          'id': 53,
          'post_number': 3,
          'username': 'alice',
        }),
      ),
      remoteDraft: () => const Draft(
        draftKey: 'topic_1_post_3',
        data: DraftData(reply: '草稿', action: 'reply', replyToPostNumber: 3),
      ),
      messageQueries: queries,
      composerMessage: const {
        'id': 'get_a_room',
        'templateName': 'get-a-room',
        'wait_for_typing': true,
        'reply_username': 'alice',
        'body': '<p>建议私信</p>',
      },
    );
    await _waitForRichDraft(tester, '草稿');
    await tester.pump(const Duration(seconds: 1));
    final tips = find.text(S.current.composer_suggestPm);
    expect(tips, findsNothing);
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: editor.blocks.first.id, offset: 2),
      ),
    );
    editor.insertText('续写');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final message = find.descendant(
      of: find.byType(ComposerMessageBanner),
      matching: find.byType(FluxdoRender),
    );
    final mail = find.byTooltip(S.current.post_sendPmTitle('alice'));
    expect(tips, findsOneWidget);
    expect(message, findsNothing);
    expect(mail, findsOneWidget);
    await tester.tap(tips);
    await tester.pump();
    expect(tester.widget<FluxdoRender>(message).cookedHtml, '<p>建议私信</p>');
    expect(
      tester.getRect(mail).bottom,
      lessThanOrEqualTo(tester.getRect(message).top),
    );
    await tester.tap(mail);
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<ReplySheet>(find.byType(ReplySheet))
          .last
          .targetUsername,
      'alice',
    );
    expect(queries, hasLength(1), reason: '新建私信不再查询回复提示');
    expect(docToMarkdown(editor.blocks), contains('草稿续写'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('停靠回复按权限展示分享入口，插入引用后保留提示关闭状态', (tester) async {
    final controller = TopicDockedComposerController(
      confirmSwitch: (_, _) async => fail('插入引用不应切换回复目标'),
    );
    addTearDown(controller.dispose);
    await controller.open();
    final queries = <Map<String, dynamic>>[];
    await _pumpReply(
      tester,
      desktop: true,
      width: 920,
      canInvite: true,
      sheet: TopicDockedComposer(
        controller: controller,
        topicId: 1,
        onPosted: (_) {},
      ),
      messageQueries: queries,
      composerMessage: const {
        'id': 'dominating_topic',
        'templateName': 'dominating-topic',
        'wait_for_typing': true,
        'body': '<p>也听听其他人的看法</p>',
      },
    );
    final banner = find.byType(ComposerMessageBanner);
    final share = find.descendant(
      of: banner,
      matching: find.byTooltip(S.current.common_share),
    );
    expect(share, findsNothing);
    final editor = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
    editor.controller.text = '原正文';
    await tester.pump();
    expect(share, findsOneWidget);
    expect(find.text(S.current.composer_shareDiscussion), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: banner,
        matching: find.byTooltip(S.current.common_close),
      ),
    );
    await tester.pump();
    await controller.open(quote: '> 引文');
    await tester.pumpAndSettle();
    final next = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
    expect(next.controller.text, contains('原正文'));
    expect(next.controller.text, contains('> 引文'));
    expect(share, findsNothing);
    expect(queries, [
      {'composer_action': 'reply', 'topic_id': 1},
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  for (final entry in [_ReplyEntry.modal, _ReplyEntry.quickReply]) {
    testWidgets('全屏退场期间底栏可点时已经交回正文，卸载不会重复交回 $entry', (tester) async {
      final returned = <String>[];
      await _pumpReply(
        tester,
        width: 390,
        entry: entry,
        onDraftClosed: (content, _) => returned.add(content),
      );
      tester
              .widget<MarkdownEditor>(find.byType(MarkdownEditor))
              .controller
              .text =
          '正文';
      await tester.tap(find.byType(AppCloseButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(find.text('展开回复').hitTestable(), findsOneWidget);
      expect(returned, ['正文']);
      await tester.pumpAndSettle();
      expect(returned, ['正文']);
    });
  }

  testWidgets('普通全屏加载中输入后立即返回，快捷回复仍保留新输入和原稿', (tester) async {
    final store = MemoryDraftStore();
    final session = TopicReplySession(
      topicId: 1,
      localStore: store,
      confirmSwitch: (_, _) async => fail('不应切换回复对象'),
    );
    addTearDown(session.dispose);
    await session.releaseForFullEditor(target: null);
    final gate = Completer<Draft?>();
    const remote = Draft(
      draftKey: 'topic_1',
      data: DraftData(reply: '原稿'),
    );
    await _pumpReply(
      tester,
      width: 390,
      entry: _ReplyEntry.modal,
      draftStore: store,
      loadingDraft: gate.future,
      remoteDraft: () => remote,
      onDraftClosed: session.resumeFromFullEditor,
    );
    await tester.enterText(
      find
          .descendant(
            of: find.byType(MarkdownEditor),
            matching: find.byType(FluxTextField),
          )
          .first,
      '抢先输入',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(session.text.text, startsWith('抢先输入'));
    gate.complete(remote);
    await session.open();
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.text.text, '抢先输入\n\n原稿');
    session.close();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('全屏保存未完成时快捷回复继续输入，不误报冲突并按新序号保存', (tester) async {
    final store = MemoryDraftStore();
    final session = TopicReplySession(
      topicId: 1,
      localStore: store,
      confirmSwitch: (_, _) async => fail('不应切换回复对象'),
    );
    addTearDown(session.dispose);
    final handed = (await session.releaseForFullEditor(target: null))!;
    final gate = Completer<void>();
    final writes = <Map>[];
    Draft? remote;
    await _pumpReply(
      tester,
      draftStore: store,
      sheet: ReplySheet(
        topicId: 1,
        draftReleased: handed.released,
        onDraftClosed: session.resumeFromFullEditor,
      ),
      draftWrites: writes,
      remoteDraft: () => remote,
      onSaving: (body) async {
        await gate.future;
        remote = Draft(
          draftKey: 'topic_1',
          data: DraftData.fromJson(jsonDecode(body['data'] as String)),
          sequence: (body['sequence'] as int) + 1,
        );
      },
    );
    tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text =
        'A';
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 30));
    expect(writes, hasLength(1));
    await session.open();
    await tester.pump(const Duration(milliseconds: 30));
    session.insertText('B');
    await tester.pump(const Duration(milliseconds: 30));
    expect(session.text.text, 'AB');
    gate.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 3));
    await session.submit((content, target, controller) async {
      expect(content, 'AB');
      expect(controller?.hasConflict, isFalse);
      return false;
    });
    expect(writes.map((write) => write['sequence']), [0, 1]);
    expect(remote?.data.reply, 'AB');
    session.close();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('连续切换全屏和快捷回复时，上一份写入完成之前只交接正文', (tester) async {
    final store = MemoryDraftStore();
    final session = TopicReplySession(
      topicId: 1,
      localStore: store,
      confirmSwitch: (_, _) async => fail('不应切换回复对象'),
    );
    addTearDown(session.dispose);
    final gate = Completer<void>();
    final writes = <Map>[];
    Draft? remote;
    await _pumpReply(
      tester,
      draftStore: store,
      sheet: ReplySheet(
        topicId: 1,
        initialContent: 'A',
        initialContentIsComplete: true,
        draftReleased: gate.future,
        onDraftClosed: session.resumeFromFullEditor,
      ),
      draftWrites: writes,
      remoteDraft: () => remote,
      onSaving: (body) async {
        remote = Draft(
          draftKey: 'topic_1',
          data: DraftData.fromJson(jsonDecode(body['data'] as String)),
          sequence: (body['sequence'] as int) + 1,
        );
      },
    );
    tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text =
        'AB';
    await tester.pumpWidget(const SizedBox.shrink());
    expect(session.text.text, 'AB');
    await session.open();
    session.insertText('C');
    await tester.pump(const Duration(milliseconds: 50));
    expect(writes, isEmpty);
    expect(store.writes, 0);
    remote = const Draft(
      draftKey: 'topic_1',
      data: DraftData(reply: 'A'),
      sequence: 1,
    );
    gate.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 3));
    expect(writes.map((write) => write['sequence']), [1, 2]);
    expect(remote?.data.reply, 'ABC');
    expect(session.text.text, 'ABC');
    session.close();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('直接引用打开完整编辑器，关闭后快捷回复接回同一楼层的最新正文', (tester) async {
    final store = MemoryDraftStore();
    final session = TopicReplySession(
      topicId: 1,
      localStore: store,
      confirmSwitch: (_, _) async => fail('续写不应切换回复对象'),
    );
    addTearDown(session.dispose);
    final post = Post.fromJson({'id': 11, 'post_number': 2, 'username': 'a'});
    const quote = '[quote="a, post:2, topic:1"]\n原文\n[/quote]\n\n';
    final handed = (await session.releaseForFullEditor(
      target: post,
      quote: quote,
    ))!;
    await _pumpReply(
      tester,
      draftStore: store,
      sheet: ReplySheet(
        topicId: 1,
        replyToPost: post,
        initialContent: handed.content,
        initialContentIsComplete: handed.complete,
        onDraftClosed: session.resumeFromFullEditor,
      ),
    );
    final editor = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
    expect(editor.controller.text, quote);
    editor.controller.text += '全屏补充';
    await tester.pumpWidget(const SizedBox.shrink());
    expect(session.resumeTarget, post);
    expect(session.draftKey, Draft.postReplyKey(1, 2));
    await session.open(target: session.resumeTarget);
    expect(session.text.text, '$quote全屏补充');
    session.insertText('和快捷补充');
    final expanded = session.prepareHandOff();
    expect(expanded.target, post);
    expect(expanded.content, '$quote全屏补充和快捷补充');
    session.finishHandOff();
    await tester.pump(const Duration(seconds: 1));
    await expanded.released;
    expect(store.entry?.data.reply, expanded.content);
    expect(store.entry?.data.replyToPostNumber, 2);
  });

  for (final (canCreate, isPrivate) in [(false, false), (true, true)]) {
    testWidgets('私信或没有发帖权限时隐藏链接话题入口 $canCreate/$isPrivate', (tester) async {
      await _pumpReply(
        tester,
        canCreateTopic: canCreate,
        sheet: ReplySheet(
          topicId: 1,
          topicTitle: '原话题',
          isPrivateMessageTopic: isPrivate,
          preloadedDraftFuture: Future.value(null),
        ),
      );
      expect(find.byTooltip(S.current.post_switchReplyType), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
  for (final entry in [_ReplyEntry.modal, _ReplyEntry.quickReply]) {
    testWidgets('在回复标题菜单切换为链接话题，保留楼层和正文 $entry', (tester) async {
      final floor = entry == _ReplyEntry.quickReply
          ? Post.fromJson({'id': 11, 'post_number': 8, 'username': 'tester'})
          : null;
      await _pumpReply(
        tester,
        entry: entry,
        width: 390,
        canCreateTopic: true,
        modalReplyToPost: floor,
      );
      final field = find.descendant(
        of: find.byType(MarkdownEditor),
        matching: find.byType(FluxTextField),
      );
      tester.widget<FluxTextField>(field).controller!.text = '已经写好的内容';
      await tester.tap(find.byTooltip(S.current.post_switchReplyType));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.post_replyAsLinkedTopic));
      await tester.pumpAndSettle();
      final page = tester.widget<CreateTopicPage>(find.byType(CreateTopicPage));
      final path = floor == null ? '/t/topic/1' : '/t/topic/1/8';
      expect(
        page.initialContent,
        '从[编辑器 \\[讨论\\]](https://linux.do$path)继续讨论：\n\n已经写好的内容',
      );
      expect(page.initialCategoryId, 7);
      expect(page.draftKey, startsWith('new_topic_'));
      expect(find.byType(ReplySheet), findsNothing);
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('展开回复'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
  testWidgets('宽屏单行与窄屏双行回复标题都可清晰切换链接话题', (tester) async {
    final shortUser = Post.fromJson({
      'id': 11,
      'post_number': 8,
      'username': 'm1chael',
    });
    await _pumpReply(
      tester,
      width: 640,
      desktop: true,
      canCreateTopic: true,
      sheet: ReplySheet(
        topicId: 1,
        topicTitle: '原话题',
        isPrivateMessageTopic: false,
        replyToPost: shortUser,
        preloadedDraftFuture: Future.value(null),
      ),
    );
    expect(
      find.byKey(const ValueKey('reply-composer-recipient-row')),
      findsNothing,
    );
    final title = find.byKey(const ValueKey('reply-composer-title-text'));
    expect(
      tester.widget<Text>(title).data,
      S.current.post_replyToUser('m1chael'),
    );
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.text(S.current.post_replyAsLinkedTopic), findsOneWidget);
    await tester.tapAt(const Offset(2, 300));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    final longUser = Post.fromJson({
      'id': 12,
      'post_number': 9,
      'username': 'a_very_long_reply_recipient_username',
    });
    await _pumpReply(
      tester,
      width: 320,
      scale: 2,
      canCreateTopic: true,
      sheet: ReplySheet(
        topicId: 1,
        topicTitle: '原话题',
        isPrivateMessageTopic: false,
        replyToPost: longUser,
        preloadedDraftFuture: Future.value(null),
      ),
    );
    expect(
      find.byKey(const ValueKey('reply-composer-recipient-row')),
      findsOneWidget,
    );
    final recipient = find.byKey(const ValueKey('reply-composer-title-text'));
    expect(tester.widget<Text>(recipient).data, '@${longUser.username}');
    await tester.tap(find.byTooltip(S.current.post_switchReplyType));
    await tester.pumpAndSettle();
    expect(find.text(S.current.post_replyAsLinkedTopic), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
  for (final entry in [_ReplyEntry.modal, _ReplyEntry.quickReply]) {
    testWidgets('完整回复直接展开，键盘升起仍贴边，关闭整块下滑且底页保持原位 $entry', (tester) async {
      tester.view.display.devicePixelRatio = 1;
      tester.view.display.size = const Size(390, 760);
      addTearDown(tester.view.display.reset);
      const safe = FakeViewPadding(top: 47, bottom: 24);
      tester.view.padding = safe;
      tester.view.viewPadding = safe;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await _pumpReply(tester, width: 390, entry: entry);

      final sheet = find.descendant(
        of: find.byType(ReplySheet),
        matching: find.byType(FluxScaffold),
      );
      final canvas = find.byKey(const ValueKey('composer-writing-canvas'));
      final toolbar = find.byKey(const ValueKey('composer-island-surface'));
      final page = find.ancestor(
        of: find.text('展开回复'),
        matching: find.byType(FluxScaffold),
      );
      final surface = find
          .descendant(
            of: find.byType(FluxSheetSurface),
            matching: find.byType(FluxSurface),
          )
          .first;
      final full = tester.getRect(sheet);
      expect(full, const Rect.fromLTRB(0, 59, 390, 760));
      expect(tester.getRect(surface), full);
      expect(tester.getRect(canvas).bottom, 760);
      expect(tester.getRect(toolbar).bottom, lessThanOrEqualTo(760 - 24));
      final back = tester.getRect(page);
      expect(back, const Rect.fromLTWH(0, 0, 390, 760));

      tester.view.padding = const FakeViewPadding(top: 47);
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), full);
      expect(tester.getRect(toolbar).bottom, closeTo(760 - 320, .1));
      expect(tester.getRect(page), back);

      await tester.tap(find.byType(AppCloseButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final closing = tester.getRect(surface);
      expect(closing.left, 0);
      expect(closing.size, full.size);
      expect(closing.top, inExclusiveRange(full.top, full.bottom));
      expect(tester.getRect(page), back);
      await tester.pumpAndSettle();
      expect(find.byType(ReplySheet), findsNothing);
      expect(tester.getRect(page).width, 390);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
  testWidgets('回复预览缩放图片后，返回编辑与再次预览保留尺寸', (tester) async {
    await _pumpReply(tester);
    final field = find.descendant(
      of: find.byType(MarkdownEditor),
      matching: find.byType(FluxTextField),
    );
    final controller = tester.widget<FluxTextField>(field).controller!;
    controller.text =
        '![first|320x240](upload://first.png)\n\n'
        '![second|640x480](upload://second.png)';
    await tester.pump();
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pump();
    final preview = find.descendant(
      of: find.byKey(const ValueKey('reply-preview')),
      matching: find.byType(MarkdownBody),
    );
    final body = tester.widget<MarkdownBody>(preview);
    expect(body.onImageScaleChanged, isNotNull);
    // 使用 cook 回传的图片序号，确认重复操作只修改目标图片。
    body.onImageScaleChanged!(
      const ImageRun(src: 'upload://second.png', previewImageIndex: 1),
      50,
    );
    await tester.pump();
    expect(
      controller.text,
      '![first|320x240](upload://first.png)\n\n'
      '![second|640x480, 50%](upload://second.png)',
    );
    expect(tester.widget<MarkdownBody>(preview).data, controller.text);
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pump();
    expect(tester.widget<FluxTextField>(field).controller, same(controller));
    expect(controller.text, contains('640x480, 50%'));
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pump();
    expect(tester.widget<MarkdownBody>(preview).data, controller.text);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainMarkdownWorker(tester);
    await tester.pump(const Duration(seconds: 1));
  });

  for (final (width, scale, username) in [
    (320.0, 1.0, 'IG2018'),
    (390.0, 1.0, 'IG2018'),
    (390.0, 2.0, 'IG2018'),
    (320.0, 2.0, 'a_very_long_reply_recipient_username'),
    (700.0, 1.0, 'a_very_long_reply_recipient_username'),
  ]) {
    testWidgets('手机回复对象完整显示且不挤压操作按钮 $width/$scale/$username', (tester) async {
      await _pumpReply(
        tester,
        width: width,
        scale: scale,
        dark: scale == 2,
        review: true,
        sheet: ReplySheet(
          topicId: 1,
          preloadedDraftFuture: Future.value(null),
          replyToPost: Post(
            id: 2,
            username: username,
            avatarTemplate: '',
            cooked: '<p>reply target</p>',
            postNumber: 2,
            postType: 1,
            updatedAt: DateTime(2026),
            createdAt: DateTime(2026),
            likeCount: 0,
            replyCount: 0,
          ),
        ),
      );
      final title = find.byKey(const ValueKey('reply-composer-title-text'));
      void expectComplete() {
        expect(title, findsOneWidget);
        expect(tester.widget<Text>(title).data, contains('@$username'));
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: title, matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isFalse, reason: '回复对象不应被省略');
        final rect = tester.getRect(title);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        final send = find.byKey(const ValueKey('composer-header-submit'));
        expect(tester.getSize(send), const Size(48, 48));
        expect(tester.getSize(find.byType(AppCloseButton)), const Size(48, 48));
        final more = find.byKey(const ValueKey('composer-header-more'));
        if (more.evaluate().isNotEmpty &&
            find
                .byKey(const ValueKey('reply-composer-recipient-row'))
                .evaluate()
                .isEmpty) {
          expect(rect.right, lessThanOrEqualTo(tester.getRect(more).left));
        }
        expect(tester.takeException(), isNull);
      }

      expectComplete();
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump(const Duration(milliseconds: 300));
      expectComplete();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('富文本冲突菜单使用云端后重建实际文档，旧编辑器卸载不会回写本地版本', (tester) async {
    var remote = const Draft(
      draftKey: 'topic_1',
      sequence: 1,
      data: DraftData(reply: '共同正文', action: 'reply'),
    );
    final store = MemoryDraftStore();
    final writes = <Map>[];
    await _pumpReply(
      tester,
      rich: true,
      sheet: const ReplySheet(topicId: 1),
      remoteDraft: () => remote,
      draftStore: store,
      draftWrites: writes,
    );
    await _waitForRichDraft(tester, remote.data.reply!);
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: editor.blocks.first.id, offset: 0),
      ),
    );
    editor.insertText('本机修改');
    remote = const Draft(
      draftKey: 'topic_1',
      sequence: 2,
      data: DraftData(reply: '另一设备的最新版本', action: 'reply'),
    );
    tester
        .widget<ComposerHeaderActions>(find.byType(ComposerHeaderActions))
        .onRetryDraft!();
    await tester.pump();
    final status = tester
        .widget<ComposerHeaderActions>(find.byType(ComposerHeaderActions))
        .draftStatus!;
    for (var i = 0; i < 30 && status.value == DraftSaveStatus.saving; i++) {
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(status.value, DraftSaveStatus.conflict);
    await tester.tap(find.byKey(const ValueKey('composer-header-more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('composer-draft-status-item')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(S.current.composer_draftUseRemote));
    await tester.pump();
    await _waitForRichDraft(tester, remote.data.reply!);
    await tester.pump(const Duration(seconds: 3));
    expect(status.value, DraftSaveStatus.saved);
    expect(store.entry?.data.reply, remote.data.reply);
    expect(store.entry?.synced, isTrue);
    expect(writes, hasLength(1));
    expect(writes.single['force_save'], isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(writes, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  for (final rich in [false, true]) {
    testWidgets('回复草稿恢复不回写旧内容，回到前台同步另一设备正文 rich=$rich', (tester) async {
      var remote = const Draft(
        draftKey: 'topic_1',
        sequence: 1,
        data: DraftData(reply: '另一设备保存的正文', action: 'reply'),
      );
      final store = MemoryDraftStore();
      final writes = <Map>[];
      await _pumpReply(
        tester,
        rich: rich,
        sheet: const ReplySheet(topicId: 1),
        remoteDraft: () => remote,
        draftStore: store,
        draftWrites: writes,
      );
      Future<void> waitForDocument() async {
        if (!rich) return;
        await _waitForRichDraft(tester, remote.data.reply!);
      }

      await waitForDocument();
      await tester.pump(const Duration(seconds: 3));
      TextEditingController content() => rich
          ? tester
                .widget<RichComposerEditor>(find.byType(RichComposerEditor))
                .controller
          : tester
                .widget<MarkdownEditor>(find.byType(MarkdownEditor))
                .controller;
      expect(content().text, remote.data.reply);
      expect(writes, isEmpty, reason: '恢复不是用户编辑，不能产生重复保存');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      remote = const Draft(
        draftKey: 'topic_1',
        sequence: 2,
        data: DraftData(reply: '另一设备更新后的正文', action: 'reply'),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await waitForDocument();
      await tester.pump(const Duration(seconds: 3));
      expect(content().text, remote.data.reply);
      expect(store.entry?.data.reply, remote.data.reply);
      expect(store.entry?.sequence, 2);
      expect(writes, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  testWidgets('桌面回复使用实际可用空间切换侧栏和横栏，预览往返保留正文', (tester) async {
    await _pumpReply(tester, width: 1200, desktop: true);
    expect(find.byType(ComposerDesktopWorkbench), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-desktop-rail')), findsOneWidget);
    final field = find.byType(EditableText).first;
    await tester.enterText(field, 'desktop reply');
    await tester.pump();
    final controller = tester.widget<EditableText>(field).controller;
    await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('composer-tools-panel')), findsOneWidget);
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.text, 'desktop reply');
    expect(find.byKey(const ValueKey('composer-tools-panel')), findsNothing);
    tester.view.physicalSize = const Size(600, 760);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('composer-desktop-rail')), findsNothing);
    expect(find.byKey(const ValueKey('composer-format-row')), findsOneWidget);
    expect(controller.text, 'desktop reply');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainMarkdownWorker(tester);
  });

  for (final (width, scale, dark) in [
    (320.0, 1.0, false),
    (390.0, 1.0, false),
    (700.0, 1.0, true),
    (390.0, 2.0, false),
  ]) {
    testWidgets('回复页头统一尺寸、次级操作收纳且不收键盘 $width/$scale', (tester) async {
      await _pumpReply(
        tester,
        width: width,
        scale: scale,
        dark: dark,
        review: true,
        sheet: ReplySheet(topicId: 1, preloadedDraftFuture: Future.value(null)),
      );
      expect(tester.takeException(), isNull);
      final header = find.byKey(const ValueKey('reply-composer-header'));
      expect(tester.getSize(header).height, FluxPageBar.standardHeight);
      expect(find.byType(ComposerHeaderActions), findsOneWidget);
      expect(find.byType(AppCloseButton), findsOneWidget);
      final send = find.byKey(const ValueKey('composer-header-submit'));
      final more = find.byKey(const ValueKey('composer-header-more'));
      expect(tester.getSize(send), const Size(48, 48));
      expect(findFluxTooltip(S.current.common_send), findsOneWidget);
      if (width < 480) expect(tester.getSize(more), const Size(44, 44));
      expect(width - tester.getRect(send).right, 16);
      final lastAction = more;
      expect(tester.getRect(send).left - tester.getRect(lastAction).right, 8);
      expect(
        find.byType(ComposerPreviewButton),
        width >= 390 && scale == 1 ? findsOneWidget : findsNothing,
      );

      final field = find.descendant(
        of: find.byType(MarkdownEditor),
        matching: find.byType(FluxTextField),
      );
      if (width < 480) {
        await tester.showKeyboard(field);
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        await tester.pump();
        tester.testTextInput.log.clear();
        await tester.tap(more);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const ValueKey('composer-header-discard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('composer-header-review')),
          findsOneWidget,
        );
        expect(tester.widget<FluxTextField>(field).focusNode!.hasFocus, isTrue);
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.hide',
          ),
          isEmpty,
        );
        if (width >= 390 && scale == 1) {
          await tester.tapAt(const Offset(2, 300));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('composer-header-preview-inline')),
          );
        } else {
          await tester.tap(
            find.byKey(const ValueKey('composer-header-preview')),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const ValueKey('reply-preview')), findsOneWidget);
      } else {
        expect(more, findsOneWidget);
        expect(
          find.byKey(const ValueKey('composer-header-review-inline')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('composer-header-discard-inline')),
          findsNothing,
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('实际回复弹框：预览往返保留编辑器、选区和撤销历史', (tester) async {
    await _pumpReply(tester);
    final source = tester.state<MarkdownEditorState>(
      find.byType(MarkdownEditor),
    );
    final textField = find.descendant(
      of: find.byType(MarkdownEditor),
      matching: find.byType(FluxTextField),
    );
    await tester.showKeyboard(textField);
    await tester.pump(const Duration(milliseconds: 600));
    tester.testTextInput.enterText('hello');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    tester.testTextInput.enterText('hello world');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final controller = tester.widget<FluxTextField>(textField).controller!;
    controller.selection = const TextSelection.collapsed(offset: 5);
    await tester.pump();
    await tester.tap(find.byType(ComposerPreviewButton));
    // 转场期间保留编辑器子树，等弹簧结束后再验证它已离场。
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownEditor), findsNothing);
    expect(find.byKey(const ValueKey('reply-preview')), findsOneWidget);
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pumpAndSettle();
    expect(
      tester.state<MarkdownEditorState>(find.byType(MarkdownEditor)),
      same(source),
    );
    expect(controller.text, 'hello world');
    expect(controller.selection.extentOffset, 5);
    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.toolbar_undo));
    await tester.pumpAndSettle();
    expect(controller.text, 'hello');
    expect(find.text(S.current.toolbar_redo), findsOneWidget);
    await tester.tap(find.text(S.current.toolbar_redo));
    await tester.pumpAndSettle();
    expect(controller.text, 'hello world');
    await tester.pumpWidget(const SizedBox.shrink());
    await drainMarkdownWorker(tester);
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets('富文本失效时真实发送与预览按钮均停止消费旧镜像', (tester) async {
    final requests = <String>[];
    await _pumpReply(
      tester,
      rich: true,
      requests: requests,
      sheet: const ReplySheet(topicId: 1),
    );
    await _waitForRichDraft(tester, '');
    final host = tester.state<RichComposerEditorState>(
      find.byType(RichComposerEditor),
    );
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: editor.blocks.first.id, offset: 0),
      ),
    );
    editor.insertText('旧镜像正文');
    expect(host.flushToController(), isTrue);
    await tester.pump();
    editor.insertText('未同步的新内容');
    // 注入真实导出异常，保留语义树而不是退回旧镜像。
    RichComposerEditorState.debugBeforeExport = () =>
        throw StateError('测试导出失败');
    addTearDown(() => RichComposerEditorState.debugBeforeExport = null);
    requests.clear();
    await tester.tap(find.byKey(const ValueKey('composer-header-submit')));
    await tester.pump();
    expect(requests.where((request) => request.contains('/posts')), isEmpty);
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pump();
    expect(find.byKey(const ValueKey('reply-preview')), findsNothing);
    expect(find.byType(RichComposerEditor), findsOneWidget);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    final prefs = await SharedPreferences.getInstance();
    final backups = prefs.getStringList(
      RichComposerEditorState.recoveryStorageKey,
    );
    expect(backups, isNotEmpty);
    expect(backups!.join(), contains('未同步的新内容'));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('富文本关闭前同步 debounce 窗口中的最新草稿', (tester) async {
    final writes = <Map>[];
    String? returned;
    await _pumpReply(
      tester,
      rich: true,
      draftWrites: writes,
      sheet: ReplySheet(
        topicId: 1,
        onDraftClosed: (content, _) => returned = content,
      ),
    );
    await _waitForRichDraft(tester, '');
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: editor.blocks.first.id, offset: 0),
      ),
    );
    editor.insertText('关闭前尚未 debounce 的最新正文');
    await tester.tap(find.byType(AppCloseButton));
    await tester.pump();
    // 测试根路由不能被 pop，强制卸载模拟路由最终移除。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    expect(writes, isNotEmpty);
    expect(returned, contains('关闭前尚未 debounce 的最新正文'));
    expect(
      writes.map((write) => jsonDecode(write['data'] as String)['reply']),
      contains(contains('关闭前尚未 debounce 的最新正文')),
    );
  });

  testWidgets('从快捷回复展开后下拉手柄关闭，保存刚输入的正文', (tester) async {
    final store = MemoryDraftStore();
    await _pumpReply(
      tester,
      width: 390,
      draftStore: store,
      entry: _ReplyEntry.quickReply,
    );
    final field = find.descendant(
      of: find.byType(MarkdownEditor),
      matching: find.byType(FluxTextField),
    );
    await tester.enterText(field, '下拉前的正文');
    await tester.pumpAndSettle();
    final header = tester.getRect(
      find.byKey(const ValueKey('reply-composer-header')),
    );
    await tester.flingFrom(
      Offset(header.center.dx, header.top - 10),
      const Offset(0, 250),
      1600,
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(ReplySheet), findsNothing);
    expect(find.text('展开回复'), findsOneWidget);
    expect(store.entry?.data.reply, '下拉前的正文');
    // 弹层卸载后，草稿仍会异步确认服务端保存。
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('富文本实际回复：预览使用最新内容并保留内核历史', (tester) async {
    await _pumpReply(tester, rich: true);
    final host = tester.state<RichComposerEditorState>(
      find.byType(RichComposerEditor),
    );
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: editor.blocks.first.id, offset: 0),
      ),
    );
    editor.insertText('first');
    editor.sealHistory();
    editor.insertText(' second');
    editor.sealHistory();
    await tester.pump();
    await tester.tap(find.byType(ComposerPreviewButton));
    // 转场期间保留编辑器子树，等弹簧结束后再验证它已离场。
    await tester.pumpAndSettle();
    expect(find.byType(RichComposerEditor), findsNothing);
    expect(find.byKey(const ValueKey('reply-preview')), findsOneWidget);
    await tester.tap(find.byType(ComposerPreviewButton));
    await tester.pumpAndSettle();
    expect(
      tester.state<RichComposerEditorState>(find.byType(RichComposerEditor)),
      same(host),
    );
    expect(
      tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state,
      same(editor),
    );
    expect(docToMarkdown(editor.blocks), contains('first second'));
    await tester.tap(find.byType(ContentActionsButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(S.current.toolbar_undo));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(docToMarkdown(editor.blocks).trim(), 'first');
    await tester.pumpWidget(const SizedBox.shrink());
    await drainMarkdownWorker(tester);
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets('快捷面板搜索并执行格式，保持原正文选区', (tester) async {
    await _pumpReply(tester);
    final field = find.descendant(
      of: find.byType(MarkdownEditor),
      matching: find.byType(FluxTextField),
    );
    final controller = tester.widget<FluxTextField>(field).controller!;
    await tester.showKeyboard(field);
    tester.testTextInput.enterText('hello');
    await tester.pump();
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text(S.current.composer_quickPanel), findsOneWidget);
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is FluxTextField &&
          widget.decoration?.hintText == S.current.composer_searchTools,
    );
    await tester.enterText(search, S.current.toolPanel_bold);
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(FluxListRow, S.current.toolPanel_bold),
    );
    await tester.pumpAndSettle();
    expect(controller.text, '**hello**');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
