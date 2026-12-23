import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/pages/create_topic_page.dart';
import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/providers/draft_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_message_banner.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/topics/topics_fab.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRender;
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/memory_draft_store.dart';

Future<void> _hydratePreloaded({int? defaultCategoryId}) async {
  await PreloadedDataService().hydrateFromHtml(
    '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">${jsonEncode({
      'currentUser': {'id': 1, 'username': 'tester', 'can_tag_topics': true},
      'siteSettings': {
        'min_topic_title_length': 6,
        'min_first_post_length': 10,
        'max_post_length': 10000,
        'tagging_enabled': true,
        'default_composer_category': ?defaultCategoryId,
      },
      'site': {'categories': [], 'top_tags': []},
    })}</script>',
  );
}

void main() {
  testWidgets('分类与草稿未返回时，首帧即展示完整编辑器且无全屏转圈（富文本与源码）', (tester) async {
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
      final categories = Completer<List<Category>>();
      final draftGate = Completer<void>();

      final interceptor = InterceptorsWrapper(
        onRequest: (request, handler) async {
          if (request.method == 'GET' && request.path.startsWith('/drafts/')) {
            await draftGate.future;
          }
          handler.resolve(
            Response(
              requestOptions: request,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      final service = DiscourseService();
      service.dio.interceptors.insert(0, interceptor);
      await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 1));

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          categoriesProvider.overrideWith((_) => categories.future),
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
              home: CreateTopicPage(draftKey: 'instant_open_$useRich'),
            ),
          ),
        ),
      );
      // 第 1 帧即上屏，无需等待 categories 或草稿网络返回
      expect(find.byType(LoadingSpinner), findsNothing);
      expect(find.byType(TextFormField), findsOneWidget);
      if (useRich) {
        expect(find.byType(FluxdoEditor), findsOneWidget);
      } else {
        expect(find.byType(MarkdownEditor), findsOneWidget);
      }

      draftGate.complete();
      categories.complete([
        Category.fromJson({
          'id': 1,
          'name': '开发调优',
          'color': '4b73e6',
          'permission': 1,
        }),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
      service.dio.interceptors.remove(interceptor);
    }
  });

  testWidgets('草稿返回前抢先输入，无草稿时补救保存且绝不丢字', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final prefs = await SharedPreferences.getInstance();
    final draftGate = Completer<void>();
    final writes = <DraftData>[];

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) async {
        if (request.method == 'GET' && request.path.startsWith('/drafts/')) {
          await draftGate.future;
        }
        if (request.method == 'POST' && request.path == '/drafts.json') {
          writes.add(
            DraftData.fromJson(
              jsonDecode((request.data as Map)['data'] as String)
                  as Map<String, dynamic>,
            ),
          );
        }
        handler.resolve(
          Response(
            requestOptions: request,
            data: {'success': 'OK', 'draft': null, 'draft_sequence': 1},
          ),
        );
      },
    );
    final service = DiscourseService();
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));
    await tester.runAsync(() => _hydratePreloaded());

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
        categoriesProvider.overrideWith((_) async => const []),
        tagsProvider.overrideWith((_) async => const []),
        canTagTopicsProvider.overrideWith((_) async => false),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const CreateTopicPage(draftKey: 'early_input_no_draft'),
          ),
        ),
      ),
    );
    await tester.pump();

    // 草稿核对尚未完成，用户直接开始写标题和正文
    await tester.enterText(find.byType(TextFormField), '抢先输入的标题');
    tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text =
        '抢先输入的正文内容';
    await tester.pump(const Duration(seconds: 3));
    expect(writes, isEmpty, reason: '草稿核对完成前不得提前覆写云端');

    // 草稿核对返回「无草稿」，自动补救保存用户抢先输入的内容
    draftGate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(writes, isNotEmpty);
    expect(writes.last.title, '抢先输入的标题');
    expect(writes.last.reply, '抢先输入的正文内容');
  });

  testWidgets('草稿返回前抢先输入，有旧草稿时不覆盖并弹出顶部提示条；丢弃后保存新内容', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final prefs = await SharedPreferences.getInstance();
    final draftGate = Completer<void>();
    final writes = <DraftData>[];
    var deletes = 0;

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) async {
        if (request.method == 'GET' && request.path.startsWith('/drafts/')) {
          await draftGate.future;
          handler.resolve(
            Response(
              requestOptions: request,
              data: {
                'success': 'OK',
                'draft': jsonEncode({
                  'title': '旧云端标题',
                  'reply': '旧云端正文',
                  'action': 'createTopic',
                }),
                'draft_sequence': 2,
              },
            ),
          );
          return;
        }
        if (request.method == 'POST' && request.path == '/drafts.json') {
          writes.add(
            DraftData.fromJson(
              jsonDecode((request.data as Map)['data'] as String)
                  as Map<String, dynamic>,
            ),
          );
        }
        if (request.method == 'DELETE') {
          deletes++;
        }
        handler.resolve(
          Response(
            requestOptions: request,
            data: {'success': 'OK', 'draft': null, 'draft_sequence': 3},
          ),
        );
      },
    );
    final service = DiscourseService();
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));
    await tester.runAsync(() => _hydratePreloaded());

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
        categoriesProvider.overrideWith((_) async => const []),
        tagsProvider.overrideWith((_) async => const []),
        canTagTopicsProvider.overrideWith((_) async => false),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const CreateTopicPage(draftKey: 'early_input_with_draft'),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(find.byType(TextFormField), '刚写的新标题');
    tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text =
        '刚写的新正文';

    draftGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 不弹窗阻塞，改为顶部轻量提示条，且绝不覆盖用户刚写的标题正文
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.byKey(const ValueKey('create-topic-draft-banner')),
      findsOneWidget,
    );
    expect(find.text('刚写的新标题'), findsOneWidget);
    expect(
      tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text,
      '刚写的新正文',
    );
    expect(writes, isEmpty, reason: '提示条未决定前不得自动覆写旧草稿');

    // 点「丢弃」旧草稿后，保留并保存用户的新内容，不能 DELETE
    await tester.tap(find.byKey(const ValueKey('create-topic-draft-discard')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(
      find.byKey(const ValueKey('create-topic-draft-banner')),
      findsNothing,
    );
    expect(deletes, 0);
    expect(writes, isNotEmpty);
    expect(writes.last.title, '刚写的新标题');
    expect(writes.last.reply, '刚写的新正文');
  });

  testWidgets('存在顶部草稿提示条但用户未输入直接返回时，不得删除云端旧草稿', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final prefs = await SharedPreferences.getInstance();
    var deletes = 0;

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        if (request.method == 'DELETE') deletes++;
        handler.resolve(
          Response(
            requestOptions: request,
            data: {
              'success': 'OK',
              'draft': request.method == 'GET'
                  ? jsonEncode({
                      'title': '保留的草稿',
                      'reply': '保留的正文',
                      'action': 'createTopic',
                    })
                  : null,
              'draft_sequence': 1,
            },
          ),
        );
      },
    );
    final service = DiscourseService();
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));
    await tester.runAsync(() => _hydratePreloaded());

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
        categoriesProvider.overrideWith((_) async => const []),
        tagsProvider.overrideWith((_) async => const []),
        canTagTopicsProvider.overrideWith((_) async => false),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const Scaffold(body: Text('首页')),
          ),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const CreateTopicPage(draftKey: 'keep_pending_draft'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('create-topic-draft-banner')),
      findsOneWidget,
    );

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(deletes, 0, reason: '未操作草稿提示条直接退出时不能删掉原有云端草稿');
  });

  testWidgets('异步分类到达后：正文为空温和填模板，正文已输入不被模板覆盖', (tester) async {
    for (final typedBeforeReady in [false, true]) {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final categories = Completer<List<Category>>();
      var writes = 0;
      final messageQueries = <Map<String, dynamic>>[];

      final interceptor = InterceptorsWrapper(
        onRequest: (request, handler) {
          if (request.path == '/composer_messages.json') {
            messageQueries.add(request.queryParameters);
            handler.resolve(
              Response(
                requestOptions: request,
                data: {
                  'composer_messages': [
                    {
                      'id': 'education',
                      'wait_for_typing': true,
                      'body':
                          '<p>发帖前请先选择分类</p>'
                          '<p>请查看<a href="/guidelines">社区准则</a></p>',
                    },
                  ],
                },
              ),
            );
            return;
          }
          if (request.method == 'POST' && request.path == '/drafts.json') {
            writes++;
          }
          handler.resolve(
            Response(
              requestOptions: request,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      final service = DiscourseService();
      service.dio.interceptors.insert(0, interceptor);
      await tester.runAsync(() => _hydratePreloaded(defaultCategoryId: 7));
      expect(PreloadedDataService().defaultComposerCategoryIdSync, 7);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
          categoriesProvider.overrideWith((_) => categories.future),
          tagsProvider.overrideWith((_) async => const []),
          canTagTopicsProvider.overrideWith((_) async => false),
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
              home: CreateTopicPage(
                draftKey: 'async_template_$typedBeforeReady',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final editor = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
      if (typedBeforeReady) {
        editor.controller.text = '我抢先写下的正文';
      }

      categories.complete([
        Category.fromJson({
          'id': 7,
          'name': '默认提问',
          'color': '4b73e6',
          'permission': 1,
          'topic_template': '### 模板标题\n请描述问题',
        }),
      ]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));

      expect(find.text('默认提问'), findsOneWidget);
      expect(messageQueries, [
        {'composer_action': 'createTopic'},
      ]);
      final guidance = find.text(S.current.composer_postingTips);
      if (typedBeforeReady) {
        expect(editor.controller.text, '我抢先写下的正文');
        expect(guidance, findsOneWidget);
      } else {
        expect(editor.controller.text, '### 模板标题\n请描述问题');
        expect(writes, 0, reason: '系统自动填入分类模板不应触发无意义的草稿上传');
        expect(guidance, findsNothing, reason: '填入分类模板不算用户输入');
        editor.controller.text += '我的问题';
        await tester.pump();
        expect(guidance, findsOneWidget);
      }
      expect(
        tester.getTopLeft(guidance).dy,
        greaterThan(tester.getTopLeft(find.byType(TextFormField)).dy),
      );
      final banner = find.byType(ComposerMessageBanner);
      final body = find.descendant(
        of: banner,
        matching: find.byType(FluxdoRender),
      );
      final close = find.descendant(
        of: banner,
        matching: find.byTooltip(S.current.common_close),
      );
      expect(body, findsNothing);
      final closeRect = tester.getRect(close);
      await tester.tap(guidance);
      await tester.pump();
      expect(
        tester.widget<FluxdoRender>(body).cookedHtml,
        contains('/guidelines'),
      );
      expect(tester.getRect(close), closeRect);
      expect(tester.getRect(body).top, greaterThanOrEqualTo(closeRect.bottom));
      expect(tester.getRect(body).right, greaterThan(closeRect.left));
      await tester.tap(find.byTooltip(S.current.post_foldFullText));
      await tester.pump();
      expect(body, findsNothing);
      expect(guidance, findsOneWidget);
      await tester.tap(close);
      await tester.pump();
      expect(guidance, findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
      service.dio.interceptors.remove(interceptor);
    }
  });

  testWidgets('TopicsFab 展开创作菜单时触发预热回调', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    var prepared = 0;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: Scaffold(
              floatingActionButton: TopicsFab(
                onRefresh: () {},
                onCreateTopic: () {},
                onOpenDrafts: () {},
                onPrepareCreateTopic: () => prepared++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('topics-create-menu')));
    await tester.pump();
    expect(prepared, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    container.dispose();
  });

  testWidgets('从草稿箱传入 initialDraft 直进时，首帧直接恢复且不弹草稿提示条', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final prefs = await SharedPreferences.getInstance();
    var writes = 0;

    const draft = Draft(
      draftKey: 'new_topic_from_list',
      sequence: 4,
      data: DraftData(
        title: '草稿箱直进标题',
        reply: '草稿箱直进正文内容',
        categoryId: 3,
        tags: ['记录'],
        action: 'createTopic',
      ),
    );

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        if (request.method == 'POST' && request.path == '/drafts.json') {
          writes++;
        }
        handler.resolve(
          Response(
            requestOptions: request,
            data: {
              'success': 'OK',
              'draft': draft.data.toJsonString(),
              'draft_sequence': 4,
            },
          ),
        );
      },
    );
    final service = DiscourseService();
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));
    await tester.runAsync(() => _hydratePreloaded());

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
        categoriesProvider.overrideWith(
          (_) async => [
            Category.fromJson({
              'id': 3,
              'name': '开发日记',
              'color': '4b73e6',
              'permission': 1,
            }),
          ],
        ),
        tagsProvider.overrideWith((_) async => const ['记录']),
        canTagTopicsProvider.overrideWith((_) async => true),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
    });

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
              draftKey: 'new_topic_from_list',
              initialDraft: draft,
            ),
          ),
        ),
      ),
    );
    // 第 1 帧直接呈现草稿内容，无需恢复提示条
    expect(find.text('草稿箱直进标题'), findsOneWidget);
    expect(
      tester.widget<MarkdownEditor>(find.byType(MarkdownEditor)).controller.text,
      '草稿箱直进正文内容',
    );
    expect(
      find.byKey(const ValueKey('create-topic-draft-banner')),
      findsNothing,
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('开发日记'), findsOneWidget);
    expect(find.text('记录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('create-topic-draft-banner')),
      findsNothing,
      reason: '从草稿箱直接进入不应再弹恢复草稿提示',
    );
    expect(writes, 0, reason: '直进后未改动不应触发多余草稿写入');
  });

  testWidgets('移动端草稿提示独立悬浮在工具岛上方且左右对齐，无标题时展示正文首句且按钮达到 36dp', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final prefs = await SharedPreferences.getInstance();

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        handler.resolve(
          Response(
            requestOptions: request,
            data: {
              'success': 'OK',
              'draft': request.method == 'GET'
                  ? jsonEncode({
                      'title': '',
                      'reply': '这是一段无标题的草稿首句\n第二行正文',
                      'action': 'createTopic',
                    })
                  : null,
              'draft_sequence': 1,
            },
          ),
        );
      },
    );
    final service = DiscourseService();
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));
    await tester.runAsync(() => _hydratePreloaded());

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
        categoriesProvider.overrideWith((_) async => const []),
        tagsProvider.overrideWith((_) async => const []),
        canTagTopicsProvider.overrideWith((_) async => false),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const CreateTopicPage(draftKey: 'floating_preview_draft'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final banner = find.byKey(const ValueKey('create-topic-draft-banner'));
    final island = find.byKey(const ValueKey('composer-island-surface'));
    final restoreBtn = find.widgetWithText(
      FilledButton,
      S.current.common_restore,
    );
    expect(banner, findsOneWidget);
    expect(island, findsOneWidget);
    expect(find.text('这是一段无标题的草稿首句 第二行正文'), findsOneWidget);

    // 确认草稿卡独立悬浮在工具岛上方（隔开 8dp）且左右边缘与工具岛对齐
    final titleRect = tester.getRect(find.byType(TextFormField));
    final bannerRect = tester.getRect(banner);
    final islandRect = tester.getRect(island);
    final restoreRect = tester.getRect(restoreBtn);
    expect(bannerRect.top, greaterThan(titleRect.bottom));
    expect(bannerRect.bottom, lessThan(islandRect.top));
    expect((bannerRect.left - islandRect.left).abs(), lessThanOrEqualTo(1.0));
    expect((bannerRect.right - islandRect.right).abs(), lessThanOrEqualTo(1.0));
    expect(restoreRect.height, greaterThanOrEqualTo(36.0));

    // 正文字数不足提示（0 / 10）应随悬浮卡自动抬升，不压在草稿卡上
    final bodyCount = find.textContaining('0 / 10');
    expect(bodyCount, findsOneWidget);
    final bodyCountRect = tester.getRect(bodyCount);
    expect(bodyCountRect.bottom, lessThanOrEqualTo(bannerRect.top));
  });
}
