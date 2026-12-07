import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/create_topic_page.dart';
import 'package:fluxdo/pages/edit_topic_page.dart';
import 'package:fluxdo/pages/topic_detail_page/controllers/topic_reply_session.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_docked_composer.dart';
import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/providers/draft_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/draft_controller.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_renderer.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo/widgets/post/reply_sheet.dart';
import 'package:fluxdo/widgets/topic/topic_editor_helpers.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/memory_draft_store.dart';

class _FakeDraftServer extends Fake implements DiscourseService {
  _FakeDraftServer(this.draft);

  Draft? draft;

  @override
  Future<Draft?> getDraft(String key) async => draft;

  @override
  Future<int> saveDraft({
    required String draftKey,
    required DraftData data,
    int sequence = 0,
    bool forceSave = false,
  }) async {
    final next = draft == null ? sequence : draft!.sequence + 1;
    draft = Draft(draftKey: draftKey, data: data, sequence: next);
    return next;
  }

  @override
  Future<void> deleteDraft(String key, {int sequence = 0}) async {
    if (draft?.sequence == sequence) draft = null;
  }
}

Future<void> _hydratePreloaded({
  int minTopicTitleLength = 4,
  int minFirstPostLength = 5,
  int minPostLength = 1,
  int? defaultCategoryId,
}) async {
  await PreloadedDataService().hydrateFromHtml(
    '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">${jsonEncode({
      'currentUser': {
        'id': 1,
        'username': 'tester',
        'can_tag_topics': true,
        'can_create_topic': true,
      },
      'siteSettings': {
        'min_topic_title_length': minTopicTitleLength,
        'min_first_post_length': minFirstPostLength,
        'min_post_length': minPostLength,
        'max_post_length': 10000,
        'tagging_enabled': true,
        'default_composer_category': ?defaultCategoryId,
      },
      'site': {'categories': [], 'top_tags': []},
    })}</script>',
  );
  await DiscourseCookService().ensureInitialized();
}

Future<void> _waitForRichReady(
  WidgetTester tester, {
  String? expectedContains,
}) async {
  for (var i = 0; i < 120; i++) {
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    final richStates = find.byType(RichComposerEditor).evaluate();
    final editors = find.byType(FluxdoEditor).evaluate();
    if (richStates.length == 1 && editors.length == 1) {
      final state = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      if (!state.isMirrorSyncBlocked) {
        if (expectedContains == null) return;
        final text = docToMarkdown(
          (editors.single.widget as FluxdoEditor).state.blocks,
        );
        if (text.contains(expectedContains)) return;
      }
    }
  }
  fail('富文本编辑器未在预期时间内就绪');
}

Future<void> _drainAndDispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.pump(const Duration(seconds: 7));
}

TopicDetail _buildTopicDetail({
  int id = 100,
  String title = '原有话题标题测试',
  int categoryId = 1,
  bool canEdit = true,
}) {
  return TopicDetail.fromJson({
    'id': id,
    'title': title,
    'slug': 'test-topic',
    'posts_count': 1,
    'category_id': categoryId,
    'closed': false,
    'archived': false,
    'details': {'can_edit': canEdit},
    'post_stream': {
      'stream': [1001],
      'posts': [
        {
          'id': 1001,
          'post_number': 1,
          'username': 'tester',
          'cooked': '<p>原始内容</p>',
          'can_edit': canEdit,
        },
      ],
    },
  });
}

class _FakeReplyComposer extends StatefulWidget {
  const _FakeReplyComposer({
    super.key,
    required this.onReady,
  });

  final void Function(_FakeReplyComposerState state) onReady;

  @override
  State<_FakeReplyComposer> createState() => _FakeReplyComposerState();
}

class _FakeReplyComposerState extends State<_FakeReplyComposer>
    implements ReplyComposerHandle {
  bool pendingUploads = false;
  bool contentPresent = false;
  Future<String?> Function({required bool deleteDraft})? detachHandler;
  int detachCalls = 0;

  @override
  void initState() {
    super.initState();
    widget.onReady(this);
  }

  @override
  bool get hasPendingUploads => pendingUploads;

  @override
  bool get hasContent => contentPresent;

  @override
  Future<String?> detachContent({required bool deleteDraft}) async {
    detachCalls++;
    if (detachHandler != null) {
      return detachHandler!(deleteDraft: deleteDraft);
    }
    if (pendingUploads) return null;
    return '现有正文';
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

void main() {
  group('P0-16② & #H2 DraftController 远端采用守卫', () {
    const key = 'topic_guard_1';
    const d1 = DraftData(reply: '初始草稿', action: 'reply');
    const d2 = DraftData(reply: '远端更新草稿', action: 'reply');

    testWidgets('未传 currentEditorData 时保持既有契约照常采用远端', (tester) async {
      final server = _FakeDraftServer(
        const Draft(draftKey: key, data: d1, sequence: 1),
      );
      DraftData? adopted;
      final controller = DraftController(
        draftKey: key,
        service: server,
        localStore: MemoryDraftStore(),
        accountIdResolver: () async => 'alice',
        connectionStream: const Stream.empty(),
        isConnected: () => true,
        onRemoteDraftChanged: (data) => adopted = data,
      );
      addTearDown(controller.dispose);

      final load = controller.loadDraft();
      await tester.pump();
      await load;

      server.draft = const Draft(draftKey: key, data: d2, sequence: 2);
      final refresh = controller.retryPending();
      await tester.pump();
      await refresh;

      expect(adopted?.reply, d2.reply);
      expect(controller.hasConflict, isFalse);
      expect(controller.status, DraftSaveStatus.saved);
    });

    testWidgets('currentEditorData 返回 null 时阻断采用；同指纹不冲突，新内容置 conflict', (
      tester,
    ) async {
      final server = _FakeDraftServer(
        const Draft(draftKey: key, data: d1, sequence: 1),
      );
      DraftData? adopted;
      final controller = DraftController(
        draftKey: key,
        service: server,
        localStore: MemoryDraftStore(),
        accountIdResolver: () async => 'alice',
        connectionStream: const Stream.empty(),
        isConnected: () => true,
        currentEditorData: () => null,
        onRemoteDraftChanged: (data) => adopted = data,
      );
      addTearDown(controller.dispose);

      final load = controller.loadDraft();
      await tester.pump();
      await load;

      // 远端指纹未变（仍是 d1），即便编辑器尚未就绪也不误判为冲突，也不触发覆盖。
      final sameRefresh = controller.retryPending();
      await tester.pump();
      await sameRefresh;
      expect(adopted, isNull);
      expect(controller.hasConflict, isFalse);

      // 远端变为新内容 d2：编辑器返回 null 阻断 _adoptRemote，进入 conflict。
      server.draft = const Draft(draftKey: key, data: d2, sequence: 2);
      final diffRefresh = controller.retryPending();
      await tester.pump();
      await diffRefresh;
      expect(adopted, isNull);
      expect(controller.hasConflict, isTrue);
      expect(controller.status, DraftSaveStatus.conflict);
    });

    testWidgets('canAdoptRemote 返回 false 阻断覆盖，恢复 true 后可正常采用远端', (
      tester,
    ) async {
      final server = _FakeDraftServer(
        const Draft(draftKey: key, data: d1, sequence: 1),
      );
      var allowAdopt = false;
      DraftData? adopted;
      final controller = DraftController(
        draftKey: key,
        service: server,
        localStore: MemoryDraftStore(),
        accountIdResolver: () async => 'alice',
        connectionStream: const Stream.empty(),
        isConnected: () => true,
        currentEditorData: () => d1,
        canAdoptRemote: () => allowAdopt,
        onRemoteDraftChanged: (data) => adopted = data,
      );
      addTearDown(controller.dispose);

      final load = controller.loadDraft();
      await tester.pump();
      await load;

      server.draft = const Draft(draftKey: key, data: d2, sequence: 2);
      final blockedRefresh = controller.retryPending();
      await tester.pump();
      await blockedRefresh;

      expect(adopted, isNull);
      expect(controller.hasConflict, isTrue);
      expect(controller.status, DraftSaveStatus.conflict);

      // 条件解除后再次核对，应正常采用远端草稿并解除冲突。
      allowAdopt = true;
      final allowedRefresh = controller.retryPending();
      await tester.pump();
      await allowedRefresh;

      expect(adopted?.reply, d2.reply);
      expect(controller.hasConflict, isFalse);
      expect(controller.status, DraftSaveStatus.saved);
    });

    testWidgets('本地已有修改且编辑器就绪时，canAdoptRemote=false 下远端无冲突可继续保存，远端变更则置 conflict 不覆盖', (
      tester,
    ) async {
      final server = _FakeDraftServer(
        const Draft(draftKey: key, data: d1, sequence: 1),
      );
      DraftData? adopted;
      var editorData = d1;
      final controller = DraftController(
        draftKey: key,
        service: server,
        localStore: MemoryDraftStore(),
        accountIdResolver: () async => 'alice',
        connectionStream: const Stream.empty(),
        isConnected: () => true,
        currentEditorData: () => editorData,
        canAdoptRemote: () => false,
        onRemoteDraftChanged: (data) => adopted = data,
      );
      addTearDown(controller.dispose);

      final load = controller.loadDraft();
      await tester.pump();
      await load;

      // 模拟上传进行中（canAdoptRemote=false）但用户输入了新文字（_dirty=true），远端仍为 d1（无冲突）
      const dLocal = DraftData(reply: '上传图片时补充的文字', action: 'reply');
      editorData = dLocal;
      final save = controller.saveNow(dLocal);
      await tester.pump();
      await save;

      expect(adopted, isNull);
      expect(server.draft?.data.reply, dLocal.reply);
      expect(controller.hasConflict, isFalse);
      expect(controller.status, DraftSaveStatus.saved);

      // 此时远端被另一设备改为 d2，再有本地修改时必须置 conflict 且绝不触发 onRemoteDraftChanged
      server.draft = const Draft(draftKey: key, data: d2, sequence: 9);
      const dLocal2 = DraftData(reply: '再次本地修改', action: 'reply');
      editorData = dLocal2;
      final retry = controller.retryPending();
      await tester.pump();
      await retry;

      expect(adopted, isNull);
      expect(controller.hasConflict, isTrue);
      expect(controller.status, DraftSaveStatus.conflict);
    });
  });

  group('P0-16① CreateTopicPage 草稿箱加载窗内清空不被复活', () {
    testWidgets('initialDraft 核对完成前在富文本 800ms 窗口内清空正文，不被旧草稿复活', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final draftGate = Completer<void>();

      const oldDraft = Draft(
        draftKey: 'new_topic_box_clear',
        sequence: 1,
        data: DraftData(
          title: '旧草稿标题测试',
          reply: '旧草稿正文需要被清空',
          categoryId: 1,
          action: 'createTopic',
        ),
      );
      final interceptor = InterceptorsWrapper(
        onRequest: (request, handler) async {
          if (request.method == 'GET' && request.path.startsWith('/drafts/')) {
            await draftGate.future;
          }
          handler.resolve(
            Response(
              requestOptions: request,
              data: {
                'success': 'OK',
                'draft': oldDraft.data.toJsonString(),
                'draft_sequence': 1,
              },
            ),
          );
        },
      );
      final service = DiscourseService();
      service.dio.interceptors.insert(0, interceptor);
      addTearDown(() => service.dio.interceptors.remove(interceptor));
      await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 1));

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          categoriesProvider.overrideWith(
            (_) async => [
              Category.fromJson({
                'id': 1,
                'name': '分类 1',
                'color': '4b73e6',
                'permission': 1,
              }),
            ],
          ),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: const CreateTopicPage(
                draftKey: 'new_topic_box_clear',
                initialDraft: oldDraft,
              ),
            ),
          ),
        ),
      );

      await _waitForRichReady(tester, expectedContains: '旧草稿正文需要被清空');

      // 此时 /drafts/ GET 仍阻塞（_isLoadingDraft == true），在 800ms debounce 窗口内清空富文本正文。
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      editor.selectAll();
      editor.deleteSelection();
      await tester.pump(const Duration(milliseconds: 50));
      expect(docToMarkdown(editor.blocks).trim(), isEmpty);

      // 立刻放行草稿核对返回：必须先同步富文本缓冲再解除 _isLoadingDraft，不能把旧草稿复活。
      draftGate.complete();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      final currentEditor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      expect(
        docToMarkdown(currentEditor.blocks).trim(),
        isEmpty,
        reason: '草稿核对返回时不能复活已被用户清空的旧正文',
      );
      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });
  });

  group('P0-16③ ReplySheet 源码模式加载窗口抢先输入保护（选项 A）', () {
    Future<void> pumpReplyWithPendingDraft(
      WidgetTester tester, {
      required Completer<Draft?> draftCompleter,
      Draft? remoteDraft,
      MemoryDraftStore? store,
    }) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {
                'success': 'OK',
                'draft': remoteDraft?.data.toJsonString(),
                'draft_sequence': remoteDraft?.sequence ?? 0,
              },
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(
              store ?? MemoryDraftStore(),
            ),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              navigatorKey: navigatorKey,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: Scaffold(
                body: ReplySheet(
                  topicId: 88,
                  topicTitle: '抢先输入测试',
                  preloadedDraftFuture: draftCompleter.future,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('450ms 加载窗内抢先输入，旧草稿到达不覆盖并弹恢复条，点丢弃保留新输入', (
      tester,
    ) async {
      final draftCompleter = Completer<Draft?>();
      const oldDraft = Draft(
        draftKey: 'topic_88',
        sequence: 2,
        data: DraftData(reply: '云端旧草稿内容', action: 'reply'),
      );
      await pumpReplyWithPendingDraft(
        tester,
        draftCompleter: draftCompleter,
        remoteDraft: oldDraft,
      );

      // 在草稿返回前（<450ms，遮罩尚未盖住）直接往源码编辑框抢先输入。
      final field = find.descendant(
        of: find.byType(MarkdownEditor),
        matching: find.byType(TextField),
      );
      expect(field, findsOneWidget);
      tester.widget<TextField>(field).controller!.text = '用户抢先输入的新回复';
      await tester.pump();

      // 放行旧草稿返回
      draftCompleter.complete(oldDraft);
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(tester.widget<TextField>(field).controller!.text, '用户抢先输入的新回复');
      expect(find.byKey(const ValueKey('reply-draft-banner')), findsOneWidget);

      // 点击丢弃：关闭横幅，保留用户抢先输入
      await tester.tap(find.byKey(const ValueKey('reply-draft-discard')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('reply-draft-banner')), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, '用户抢先输入的新回复');
      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });

    testWidgets('450ms 加载窗内抢先输入后点恢复条的「恢复」，正确应用旧草稿', (
      tester,
    ) async {
      final draftCompleter = Completer<Draft?>();
      const oldDraft = Draft(
        draftKey: 'topic_88',
        sequence: 2,
        data: DraftData(reply: '云端旧草稿内容', action: 'reply'),
      );
      await pumpReplyWithPendingDraft(
        tester,
        draftCompleter: draftCompleter,
        remoteDraft: oldDraft,
      );

      final field = find.descendant(
        of: find.byType(MarkdownEditor),
        matching: find.byType(TextField),
      );
      tester.widget<TextField>(field).controller!.text = '临时新内容';
      await tester.pump();

      draftCompleter.complete(oldDraft);
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('reply-draft-banner')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reply-draft-restore')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('reply-draft-banner')), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, '云端旧草稿内容');
      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });
  });

  group('P1-59 预览态富文本禁缩放、源码态保留缩放', () {
    testWidgets('CreateTopicPage 富文本预览禁用 onImageScaleChanged，源码预览保留', (
      tester,
    ) async {
      for (final useRich in [true, false]) {
        PlatformUtils.debugDesktopOverride = false;
        addTearDown(() => PlatformUtils.debugDesktopOverride = null);
        SharedPreferences.setMockInitialValues({
          'pref_use_rich_composer': useRich,
        });
        FlutterSecureStorage.setMockInitialValues({
          'linux_do_username': 'tester',
        });
        final prefs = await SharedPreferences.getInstance();
        final mock = InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
              ),
            );
          },
        );
        DiscourseService().dio.interceptors.insert(0, mock);
        addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
        await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 1));

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
            categoriesProvider.overrideWith(
              (_) async => [
                Category.fromJson({
                  'id': 1,
                  'name': '分类 1',
                  'color': '4b73e6',
                  'permission': 1,
                }),
              ],
            ),
            tagsProvider.overrideWith((_) async => const []),
            canTagTopicsProvider.overrideWith((_) async => true),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: MaterialApp(
                navigatorKey: navigatorKey,
                locale: const Locale('zh'),
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                supportedLocales: AppLocaleUtils.supportedLocales,
                home: const CreateTopicPage(
                  initialTitle: '预览测试标题',
                  initialContent: '![demo|600x400](https://example.com/a.png)',
                ),
              ),
            ),
          ),
        );

        if (useRich) {
          await _waitForRichReady(tester);
        } else {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
        }

        await tester.tap(find.byType(ComposerPreviewButton));
        await tester.pump();
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
        if (useRich) {
          expect(markdown.onImageScaleChanged, isNull);
        } else {
          expect(markdown.onImageScaleChanged, isNotNull);
        }

        expect(tester.takeException(), isNull);
        await _drainAndDispose(tester);
        container.dispose();
        DiscourseService().dio.interceptors.remove(mock);
      }
    });

    testWidgets('EditTopicPage 富文本预览禁用 onImageScaleChanged，源码预览保留', (
      tester,
    ) async {
      for (final useRich in [true, false]) {
        PlatformUtils.debugDesktopOverride = false;
        addTearDown(() => PlatformUtils.debugDesktopOverride = null);
        SharedPreferences.setMockInitialValues({
          'pref_use_rich_composer': useRich,
        });
        FlutterSecureStorage.setMockInitialValues({
          'linux_do_username': 'tester',
        });
        final prefs = await SharedPreferences.getInstance();
        final mock = InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.method == 'GET' && options.path == '/posts/1001.json') {
              handler.resolve(
                Response(
                  requestOptions: options,
                  data: {
                    'id': 1001,
                    'raw': '![demo|600x400](https://example.com/a.png)',
                  },
                ),
              );
              return;
            }
            handler.resolve(
              Response(requestOptions: options, data: {'success': 'OK'}),
            );
          },
        );
        DiscourseService().dio.interceptors.insert(0, mock);
        addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
        await tester.runAsync(() => _hydratePreloaded());

        final topic = _buildTopicDetail();
        final firstPost = topic.postStream.posts.first;

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            categoriesProvider.overrideWith(
              (_) async => [
                Category.fromJson({
                  'id': 1,
                  'name': '分类 1',
                  'color': '4b73e6',
                  'permission': 1,
                }),
              ],
            ),
            tagsProvider.overrideWith((_) async => const []),
            canTagTopicsProvider.overrideWith((_) async => true),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: MaterialApp(
                navigatorKey: navigatorKey,
                locale: const Locale('zh'),
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                supportedLocales: AppLocaleUtils.supportedLocales,
                home: EditTopicPage(topicDetail: topic, firstPost: firstPost),
              ),
            ),
          ),
        );

        if (useRich) {
          await _waitForRichReady(tester);
        } else {
          await tester.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
        }

        await tester.tap(find.byType(ComposerPreviewButton));
        await tester.pump();
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
        if (useRich) {
          expect(markdown.onImageScaleChanged, isNull);
        } else {
          expect(markdown.onImageScaleChanged, isNotNull);
        }

        expect(tester.takeException(), isNull);
        await _drainAndDispose(tester);
        container.dispose();
        DiscourseService().dio.interceptors.remove(mock);
      }
    });
  });

  group('P1-60 & #H2 TopicDockedComposerController 与 ReplyComposerHandle 守卫', () {
    final postA = Post.fromJson({'id': 1, 'post_number': 1, 'username': 'u1'});
    final postB = Post.fromJson({'id': 2, 'post_number': 2, 'username': 'u2'});

    Future<void> pumpDockedHarness(
      WidgetTester tester, {
      required TopicDockedComposerController controller,
      required void Function(_FakeReplyComposerState state) onHandle,
    }) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: Scaffold(
              body: ListenableBuilder(
                listenable: controller,
                builder: (context, _) {
                  if (!controller.isOpen) return const SizedBox.shrink();
                  return _FakeReplyComposer(
                    key: controller.editorKey,
                    onReady: onHandle,
                  );
                },
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('上传中切目标前置拦截，不弹确认框、不切目标也不重建编辑器', (tester) async {
      var confirmCalls = 0;
      final controller = TopicDockedComposerController(
        confirmSwitch: (_, _) async {
          confirmCalls++;
          return ReplyTargetSwitch.saveAndStartNew;
        },
      );
      addTearDown(controller.dispose);
      _FakeReplyComposerState? activeHandle;

      await pumpDockedHarness(
        tester,
        controller: controller,
        onHandle: (s) => activeHandle = s,
      );

      await controller.open(target: postA);
      await tester.pump();
      expect(activeHandle, isNotNull);
      final oldKey = controller.editorKey;

      activeHandle!
        ..pendingUploads = true
        ..contentPresent = true;

      await controller.open(target: postB);
      await tester.pump();

      expect(confirmCalls, 0);
      expect(controller.target?.id, postA.id);
      expect(controller.editorKey, same(oldKey));
      await _drainAndDispose(tester);
    });

    testWidgets('confirmSwitch 异步期间关闭编辑器后，过期回调安全忽略', (tester) async {
      final confirmGate = Completer<ReplyTargetSwitch?>();
      final controller = TopicDockedComposerController(
        confirmSwitch: (_, _) => confirmGate.future,
      );
      addTearDown(controller.dispose);
      _FakeReplyComposerState? activeHandle;

      await pumpDockedHarness(
        tester,
        controller: controller,
        onHandle: (s) => activeHandle = s,
      );

      await controller.open(target: postA);
      await tester.pump();
      activeHandle!.contentPresent = true;

      final switchFuture = controller.open(target: postB);
      await tester.pump();

      // 用户在确认弹窗返回前直接关闭编辑器
      controller.handleClosed();
      await tester.pump();

      confirmGate.complete(ReplyTargetSwitch.keepContent);
      await switchFuture;
      await tester.pump();

      expect(controller.isOpen, isFalse);
      expect(controller.target, isNull);
      expect(activeHandle!.detachCalls, 0);
      await _drainAndDispose(tester);
    });

    testWidgets('quote 与 keepContent 时 detachContent 返回 null 会中止重建', (
      tester,
    ) async {
      final controller = TopicDockedComposerController(
        confirmSwitch: (_, _) async => ReplyTargetSwitch.keepContent,
      );
      addTearDown(controller.dispose);
      _FakeReplyComposerState? activeHandle;

      await pumpDockedHarness(
        tester,
        controller: controller,
        onHandle: (s) => activeHandle = s,
      );

      await controller.open(target: postA);
      await tester.pump();
      final oldKey = controller.editorKey;
      activeHandle!
        ..contentPresent = true
        ..detachHandler = ({required bool deleteDraft}) async => null;

      // 插入引用遇到 detachContent == null
      await controller.open(target: postA, quote: '[quote]测试[/quote]');
      await tester.pump();
      expect(controller.editorKey, same(oldKey));
      expect(controller.initialContent, isNull);

      // keepContent 切目标遇到 detachContent == null
      await controller.open(target: postB);
      await tester.pump();
      expect(controller.target?.id, postA.id);
      expect(controller.editorKey, same(oldKey));
      await _drainAndDispose(tester);
    });

    testWidgets('saveAndStartNew 在 confirmSwitch 返回前出现新上传，中止切目标', (
      tester,
    ) async {
      final confirmGate = Completer<ReplyTargetSwitch?>();
      final controller = TopicDockedComposerController(
        confirmSwitch: (_, _) => confirmGate.future,
      );
      addTearDown(controller.dispose);
      _FakeReplyComposerState? activeHandle;

      await pumpDockedHarness(
        tester,
        controller: controller,
        onHandle: (s) => activeHandle = s,
      );

      await controller.open(target: postA);
      await tester.pump();
      final oldKey = controller.editorKey;
      activeHandle!.contentPresent = true;

      final switchFuture = controller.open(target: postB);
      await tester.pump();

      // 弹窗等待期间新上传开始
      activeHandle!.pendingUploads = true;
      confirmGate.complete(ReplyTargetSwitch.saveAndStartNew);
      await switchFuture;
      await tester.pump();

      expect(controller.target?.id, postA.id);
      expect(controller.editorKey, same(oldKey));
      await _drainAndDispose(tester);
    });

    testWidgets('真实 ReplySheet 富文本上传挂起时 handle.hasPendingUploads=true 且 detachContent 返回 null', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded());

      final sheetKey = GlobalKey();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              navigatorKey: navigatorKey,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: Scaffold(
                body: ReplySheet(
                  key: sheetKey,
                  topicId: 99,
                  preloadedDraftFuture: Future.value(null),
                ),
              ),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester);

      final uploadGate = Completer<UploadResult>();
      final richState = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      richState.queueUpload(
        '/tmp/demo.png',
        'demo.png',
        image: true,
        execute: (_, _) => uploadGate.future,
      );
      await tester.pump();

      final handle = sheetKey.currentState! as ReplyComposerHandle;
      expect(handle.hasPendingUploads, isTrue);
      final detached = await handle.detachContent(deleteDraft: false);
      expect(detached, isNull);
      await tester.pump();

      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });

    testWidgets('真实 ReplySheet 富文本 800ms 防抖窗口内输入内容后，handle.hasContent 先 flush 返回 true', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded());

      final sheetKey = GlobalKey();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              navigatorKey: navigatorKey,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: Scaffold(
                body: ReplySheet(
                  key: sheetKey,
                  topicId: 99,
                  preloadedDraftFuture: Future.value(null),
                ),
              ),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester);

      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 0),
        ),
      );
      editor.insertText('刚打的字还没到800ms');
      await tester.pump(const Duration(milliseconds: 50));

      final handle = sheetKey.currentState! as ReplyComposerHandle;
      expect(handle.hasContent, isTrue);

      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });
  });

  group('P0-15、P1-53、P2-12③ 上传守卫、分类模板保护与异步提交卸载安全', () {
    testWidgets('CreateTopicPage 富文本上传挂起时：切源码被阻断且切带模板分类不覆盖正文', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 1));

      final cat1 = Category.fromJson({
        'id': 1,
        'name': '无模板分类',
        'color': '4b73e6',
        'permission': 1,
      });
      final cat2 = Category.fromJson({
        'id': 2,
        'name': '带模板分类',
        'color': '10b981',
        'permission': 1,
        'topic_template': '这是分类2的强制模板内容',
      });
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          categoriesProvider.overrideWith((_) async => [cat1, cat2]),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: const CreateTopicPage(draftKey: 'new_topic_upload_guard'),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester);

      final uploadGate = Completer<UploadResult>();
      final richState = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      richState.queueUpload(
        '/tmp/photo.png',
        'photo.png',
        image: true,
        execute: (_, _) => uploadGate.future,
      );
      await tester.pump();
      expect(richState.hasPendingUploads, isTrue);

      // P1-53：点击模式切换按钮尝试切源码，必须被阻断，仍保持 RichComposerEditor。
      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(RichComposerEditor), findsOneWidget);
      expect(find.byType(MarkdownEditor), findsNothing);

      // P0-15：切换到带模板的分类 2，必须拦截模板替换，不覆盖当前正文也不销毁富文本会话。
      final metaBar = tester.widget<ComposerMetaBar>(
        find.byType(ComposerMetaBar),
      );
      metaBar.onCategorySelected(cat2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final currentRichState = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      expect(identical(currentRichState, richState), isTrue);
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      expect(docToMarkdown(editor.blocks), isNot(contains('这是分类2的强制模板内容')));

      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });

    testWidgets('EditTopicPage 富文本上传挂起时切换源码模式被阻断', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.method == 'GET' && options.path == '/posts/1001.json') {
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'id': 1001, 'raw': '原有帖子内容很长一段'},
              ),
            );
            return;
          }
          handler.resolve(
            Response(requestOptions: options, data: {'success': 'OK'}),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded());

      final topic = _buildTopicDetail();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoriesProvider.overrideWith(
            (_) async => [
              Category.fromJson({
                'id': 1,
                'name': '分类 1',
                'color': '4b73e6',
                'permission': 1,
              }),
            ],
          ),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: EditTopicPage(
                topicDetail: topic,
                firstPost: topic.postStream.posts.first,
              ),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester, expectedContains: '原有帖子内容很长一段');

      final uploadGate = Completer<UploadResult>();
      final richState = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      richState.queueUpload(
        '/tmp/edit.png',
        'edit.png',
        image: true,
        execute: (_, _) => uploadGate.future,
      );
      await tester.pump();

      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(RichComposerEditor), findsOneWidget);
      expect(find.byType(MarkdownEditor), findsNothing);
      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });

    testWidgets('ReplySheet 富文本上传挂起时切换源码模式被阻断', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              navigatorKey: navigatorKey,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: Scaffold(
                body: ReplySheet(
                  topicId: 77,
                  preloadedDraftFuture: Future.value(null),
                ),
              ),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester);

      final uploadGate = Completer<UploadResult>();
      final richState = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      richState.queueUpload(
        '/tmp/reply.png',
        'reply.png',
        image: true,
        execute: (_, _) => uploadGate.future,
      );
      await tester.pump();

      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(RichComposerEditor), findsOneWidget);
      expect(find.byType(MarkdownEditor), findsNothing);
      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });

    testWidgets('源码模式上传挂起时：CreateTopicPage 切富文本与切分类模板被阻断，EditTopicPage/ReplySheet 切富文本被阻断', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      // 启用富文本偏好，但在页面启动后降级或由用户位于源码态（或者先点切源码再发起上传）
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': true});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.method == 'GET' && options.path == '/posts/1001.json') {
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'id': 1001, 'raw': '源码模式编辑测试内容'},
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, mock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
      await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 1));

      final cat1 = Category.fromJson({
        'id': 1,
        'name': '无模板分类',
        'color': '4b73e6',
        'permission': 1,
      });
      final cat2 = Category.fromJson({
        'id': 2,
        'name': '带模板分类',
        'color': '10b981',
        'permission': 1,
        'topic_template': '源码态不应被写入的模板',
      });

      // 1) CreateTopicPage：先切到源码态，挂起上传，再尝试切回富文本 & 切带模板分类
      final createContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          categoriesProvider.overrideWith((_) async => [cat1, cat2]),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(createContainer.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: createContainer,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: const CreateTopicPage(draftKey: 'new_topic_source_upload'),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester);
      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MarkdownEditor), findsOneWidget);

      final createGate = Completer<UploadResult>();
      final createUploads = tester
          .state<MarkdownToolbarState>(find.byType(MarkdownToolbar))
          .debugUploads;
      createUploads.enqueue(
        createUploads.allocateId(),
        UploadTaskRequest(
          path: '/tmp/src1.png',
          name: 'src1.png',
          isImage: true,
          execute: (_, _) => createGate.future,
        ),
      );
      await tester.pump();

      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(MarkdownEditor), findsOneWidget);
      expect(find.byType(RichComposerEditor), findsNothing);

      tester
          .widget<ComposerMetaBar>(find.byType(ComposerMetaBar))
          .onCategorySelected(cat2);
      await tester.pump();
      expect(
        tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text,
        isNot(contains('源码态不应被写入的模板')),
      );
      await _drainAndDispose(tester);

      // 2) EditTopicPage：切到源码态后挂起上传，再尝试切回富文本
      final topic = _buildTopicDetail();
      final editContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoriesProvider.overrideWith((_) async => [cat1]),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(editContainer.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: editContainer,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: EditTopicPage(
                topicDetail: topic,
                firstPost: topic.postStream.posts.first,
              ),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester, expectedContains: '源码模式编辑测试内容');
      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MarkdownEditor), findsOneWidget);

      final editGate = Completer<UploadResult>();
      final editUploads = tester
          .state<MarkdownToolbarState>(find.byType(MarkdownToolbar))
          .debugUploads;
      editUploads.enqueue(
        editUploads.allocateId(),
        UploadTaskRequest(
          path: '/tmp/src2.png',
          name: 'src2.png',
          isImage: true,
          execute: (_, _) => editGate.future,
        ),
      );
      await tester.pump();

      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(MarkdownEditor), findsOneWidget);
      expect(find.byType(RichComposerEditor), findsNothing);
      await _drainAndDispose(tester);

      // 3) ReplySheet：切到源码态后挂起上传，再尝试切回富文本
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              navigatorKey: navigatorKey,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: Scaffold(
                body: ReplySheet(
                  topicId: 78,
                  preloadedDraftFuture: Future.value(null),
                ),
              ),
            ),
          ),
        ),
      );
      await _waitForRichReady(tester);
      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MarkdownEditor), findsOneWidget);

      final replyGate = Completer<UploadResult>();
      final replyUploads = tester
          .state<MarkdownToolbarState>(find.byType(MarkdownToolbar))
          .debugUploads;
      replyUploads.enqueue(
        replyUploads.allocateId(),
        UploadTaskRequest(
          path: '/tmp/src3.png',
          name: 'src3.png',
          isImage: true,
          execute: (_, _) => replyGate.future,
        ),
      );
      await tester.pump();

      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(MarkdownEditor), findsOneWidget);
      expect(find.byType(RichComposerEditor), findsNothing);
      expect(tester.takeException(), isNull);
      await _drainAndDispose(tester);
    });

    testWidgets('CreateTopicPage 与 EditTopicPage 在提交异步等待期间卸载页面不抛异常', (
      tester,
    ) async {
      // 1) CreateTopicPage：在 POST /posts.json 挂起期间直接卸载页面
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final createGate = Completer<void>();
      var createRequested = false;
      final createMock = InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (options.method == 'POST' && options.path == '/posts.json') {
            createRequested = true;
            await createGate.future;
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'topic_id': 555, 'id': 999},
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, createMock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(createMock));
      await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 1));

      final createContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          categoriesProvider.overrideWith(
            (_) async => [
              Category.fromJson({
                'id': 1,
                'name': '分类 1',
                'color': '4b73e6',
                'permission': 1,
              }),
            ],
          ),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(createContainer.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: createContainer,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: const CreateTopicPage(
                initialTitle: '异步卸载测试标题',
                initialContent: '这是一段足够长的异步提交卸载测试正文内容',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byKey(const ValueKey('composer-header-submit')));
      await tester.pump();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(createRequested, isTrue);

      // 提交请求仍在飞行中直接卸载页面，再放行请求
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      createGate.complete();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 7));
      expect(tester.takeException(), isNull);
      DiscourseService().dio.interceptors.remove(createMock);

      // 2) EditTopicPage：在更新请求挂起期间直接卸载页面
      final editGate = Completer<void>();
      var editRequested = false;
      final editMock = InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (options.method == 'GET' && options.path == '/posts/1001.json') {
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'id': 1001, 'raw': '原有帖子内容足够长'},
              ),
            );
            return;
          }
          if (options.method == 'PUT') {
            editRequested = true;
            await editGate.future;
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'post': {
                    'id': 1001,
                    'post_number': 1,
                    'username': 'tester',
                    'cooked': '<p>更新后内容</p>',
                    'can_edit': true,
                  },
                },
              ),
            );
            return;
          }
          handler.resolve(
            Response(requestOptions: options, data: {'success': 'OK'}),
          );
        },
      );
      DiscourseService().dio.interceptors.insert(0, editMock);
      addTearDown(() => DiscourseService().dio.interceptors.remove(editMock));

      final topic = _buildTopicDetail();
      final editContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoriesProvider.overrideWith(
            (_) async => [
              Category.fromJson({
                'id': 1,
                'name': '分类 1',
                'color': '4b73e6',
                'permission': 1,
              }),
            ],
          ),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => true),
        ],
      );
      addTearDown(editContainer.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: editContainer,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: EditTopicPage(
                topicDetail: topic,
                firstPost: topic.postStream.posts.first,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      tester
          .widget<MarkdownEditor>(find.byType(MarkdownEditor))
          .controller
          .text = '编辑后的新正文内容足够长';
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('composer-header-submit')));
      await tester.pump();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(editRequested, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      editGate.complete();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 7));
      expect(tester.takeException(), isNull);
    });
  });
}
