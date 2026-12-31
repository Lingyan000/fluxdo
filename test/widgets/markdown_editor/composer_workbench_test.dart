import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:chat_bottom_container/constants.dart';
import 'package:chat_bottom_container/listener_manager.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:dio/dio.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/widgets/common/tag_selection_sheet.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/widgets/mention/mention_candidate_list.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_desktop_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_chrome.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_island.dart';
import 'package:fluxdo/widgets/markdown_editor/content_actions_button.dart';
import 'package:fluxdo/widgets/markdown_editor/cursor_swipe_control.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/ai_content_block.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_sticker_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/upload_task_panel.dart';
import 'package:fluxdo/widgets/topic/topic_editor_helpers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo_render/src/editor/widget/editor_caret.dart';
import 'package:fluxdo_render/src/editor/widget/editor_table_grid.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show ImageRun, ImageGridNode, LinkRun, TextRun, MentionRun, SelectionScope;
import '../../helpers/app_icon_finder.dart';
import '../../helpers/image_upload_dialog.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  double width = 390,
  double height = 760,
  double scale = 1,
  bool dark = false,
  bool desktop = false,
  bool disableAnimations = false,
  bool overlayAppBar = false,
  double? cachedKeyboardHeight,
  double? cachedPortraitKeyboardHeight,
  bool followViewSize = false,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  if (overlayAppBar) {
    tester.view.padding = const FakeViewPadding(top: 47);
    tester.view.viewPadding = const FakeViewPadding(top: 47);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
  }
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  // 本文件手动回报 IME 帧；原生拖拽通道在专门的交接测试中覆盖。
  const keyboardChannel = MethodChannel('com.fluxdo/interactive_keyboard');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    keyboardChannel,
    (call) async => call.method == 'begin' ? {'supported': false} : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      keyboardChannel,
      null,
    ),
  );
  SharedPreferences.setMockInitialValues({
    ChatBottomContainerPrefKey.keyboardHeightLandscape: ?cachedKeyboardHeight,
    ChatBottomContainerPrefKey.keyboardHeightPortrait:
        ?cachedPortraitKeyboardHeight,
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.runAsync(() async {
    if (!PreloadedDataService().isLoaded) {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}</script>',
      );
      await DiscourseCookService().ensureInitialized();
    }
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_EditorUser.new),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(<String, List<Emoji>>{}),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(
            platform: desktop ? TargetPlatform.macOS : TargetPlatform.android,
            colorScheme: buildSeedPalette(seedColor: const Color(0xff315fe7), brightness: dark ? Brightness.dark : Brightness.light),
          ),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: followViewSize ? null : Size(width, height),
                textScaler: TextScaler.linear(scale),
                disableAnimations: disableAnimations,
              ),
              child: RepaintBoundary(
                key: const ValueKey('capture-workbench'),
                child: FluxScaffold(
                  resizeToAvoidBottomInset: false,
                  extendBodyBehindAppBar: overlayAppBar,
                  appBar: FluxPageBar(title: const Text('新话题')),
                  body: child,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

class _TableFixtureCodec extends SemanticComposerCodec {
  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    if (raw != '表格测试草稿') {
      return super.import(raw, timeout: timeout, guarded: guarded);
    }
    SemanticNode cell(String text) => SemanticNode(
      'table_cell',
      attrs: {
        'header': true,
        'style': 'text-align:center',
        'unknownCell': '保留',
      },
      content: [SemanticNode('text', text: text)],
    );
    return ComposerImportResult.success(
      SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'table',
            attrs: {'unknownTable': '保留'},
            content: [
              SemanticNode(
                'table_row',
                attrs: {'unknownRow': '保留'},
                content: [cell('原单元格'), cell('旁列')],
              ),
              SemanticNode(
                'table_row',
                content: [
                  cell('正文').copy(attrs: {'header': false}),
                  cell('内容').copy(attrs: {'header': false}),
                ],
              ),
            ],
          ),
          SemanticNode('paragraph'),
        ],
      ),
    );
  }
}

class _DelayedDraftCodec extends SemanticComposerCodec {
  final loaded = Completer<ComposerImportResult<SemanticNode>>();

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) => loaded.future;
}

/// 编辑器沿用预载的测试身份，避免布局测试触发后台用户请求。
class _EditorUser extends CurrentUserNotifier {
  @override
  User build() => User.fromJson(PreloadedDataService().currentUserSync!);
}

class _NoCurrentUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async => null;
}

Finder get _keyboardIcon => find.byWidgetPredicate(
  (w) => w is AppIcon && w.icon == AppIcons.keyboard,
);

void main() {
  setUp(() => PlatformUtils.debugDesktopOverride = false);
  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  for (final (scale, keyboardHeight) in [
    (1.0, 0.0),
    (2.0, 0.0),
    (1.0, 620.0),
  ]) {
    testWidgets(
      '富文本提及上下选择滚动到完整可见，确认后立即收起 scale=$scale keyboard=$keyboardHeight',
      (tester) async {
        final controller = TextEditingController();
        final focus = FocusNode();
        await _pump(
          tester,
          RichComposerEditor(
            controller: controller,
            focusNode: focus,
            mentionDataSource: (_) async => MentionSearchResult(
              users: [
                for (var i = 0; i < 12; i++)
                  MentionUser(
                    username: 'user_$i',
                    name: i.isEven ? '社区用户 $i' : null,
                  ),
              ],
              groups: [],
            ),
          ),
          desktop: true,
          scale: scale,
        );
        await tester.pump(const Duration(milliseconds: 800));
        tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
        await tester.pump();
        final editor = tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state;
        focus.requestFocus();
        editor.insertText('@');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        final list = find.byType(MentionCandidateList);
        expect(tester.getRect(list).top, greaterThanOrEqualTo(8));
        expect(
          tester.getRect(list).bottom,
          lessThanOrEqualTo(760 - keyboardHeight),
        );
        final position = tester
            .state<ScrollableState>(
              find.descendant(of: list, matching: find.byType(Scrollable)),
            )
            .position;
        void expectVisible(int index) {
          final row = find
              .ancestor(
                of: find.text('@user_$index'),
                matching: find.byType(FluxPressable),
              )
              .first;
          final rect = tester.getRect(row);
          final viewport = tester.getRect(list);
          expect(rect.top, greaterThanOrEqualTo(viewport.top - 0.1));
          expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + 0.1));
        }

        for (var i = 1; i < 12; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expectVisible(i);
        }
        expect(position.pixels, greaterThan(0));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expectVisible(0);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expectVisible(11);
        for (var i = 10; i >= 0; i--) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
          expectVisible(i);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(list, findsNothing);
        final atom = editor.blocks
            .whereType<TextBlock>()
            .single
            .content
            .atoms
            .values
            .whereType<MentionRun>()
            .single;
        expect(atom.username, 'user_0');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        focus.dispose();
        controller.dispose();
      },
    );
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('富文本提及重试保持编辑焦点并可继续选中候选 $kind', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      final calls = <String>[];
      await _pump(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          mentionDataSource: (term) async {
            calls.add(term);
            if (calls.length == 1) throw StateError('断网');
            return const MentionSearchResult(
              users: [MentionUser(username: 'alice')],
              groups: [],
            );
          },
        ),
        desktop: kind == PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 800));
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      focus.requestFocus();
      editor.insertText('@al');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final retry = find.text(S.current.common_loadFailedTapRetry);
      final gesture = await tester.startGesture(
        tester.getCenter(retry),
        kind: kind,
      );
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      expect(retry, findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(calls, ['al', 'al']);
      expect(focus.hasFocus, isTrue);
      await tester.tap(find.text('@alice'), kind: kind);
      await tester.pump();
      expect(find.byType(MentionCandidateList), findsNothing);
      final block = editor.blocks.whereType<TextBlock>().single;
      expect(
        block.content.atoms.values.whereType<MentionRun>().single.username,
        'alice',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('富文本导入中允许沿用原文关闭，提交仍等待导入完成', (tester) async {
    final controller = TextEditingController(text: '尚在导入的原始正文');
    final codec = _DelayedDraftCodec();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(
      tester,
      ProviderScope(
        overrides: [currentUserProvider.overrideWith(_NoCurrentUser.new)],
        child: RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      ),
    );
    expect(key.currentState!.prepareToClose(), isTrue);
    expect(key.currentState!.flushToController(), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    codec.loaded.complete(
      ComposerImportResult.success(
        SemanticNode('doc', content: [SemanticNode('paragraph')]),
      ),
    );
    await tester.pump();
    expect(controller.text, '尚在导入的原始正文');
    expect(tester.takeException(), isNull);
    controller.dispose();
  });

  for (final missing in [false, true]) {
    for (final resolveFrame in [4, 16, 40]) {
      testWidgets('混合媒体草稿恢复后布局稳定 frame=$resolveFrame missing=$missing', (
        tester,
      ) async {
        final pendingUploads = <(RequestOptions, RequestInterceptorHandler)>[];
        final mock = InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path == '/uploads/lookup-urls') {
              pendingUploads.add((options, handler));
            } else {
              handler.resolve(
                Response(requestOptions: options, data: <String, dynamic>{}),
              );
            }
          },
        );
        DiscourseService().dio.interceptors.insert(0, mock);
        addTearDown(() => DiscourseService().dio.interceptors.remove(mock));
        // 每个时序独立解析，避免上个用例的 URL 缓存跳过加载态。
        final raw = File('test/fixtures/composer_mixed_media_draft.md')
            .readAsStringSync()
            .replaceAll(
              'upload://',
              'upload://case$resolveFrame${missing ? 'missing' : 'loaded'}',
            );
        final controller = TextEditingController(text: raw);
        final codec = _DelayedDraftCodec();
        final chrome = ComposerChromeController();
        await _pump(
          tester,
          ComposerChromeScope(
            controller: chrome,
            topInset: 131,
            child: RichComposerEditor(
              controller: controller,
              semanticCodec: codec,
              header: const SizedBox(height: 180),
            ),
          ),
          height: 900,
          overlayAppBar: true,
        );
        final result = await tester.runAsync(
          () => SemanticComposerCodec().import(raw),
        );
        codec.loaded.complete(result!);
        await tester.pump();
        await tester.pump();
        final scroll = tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!;
        final initialExtent =
            scroll.position.maxScrollExtent + scroll.position.viewportDimension;
        var resolved = false;
        for (var i = 0; i < 100; i++) {
          tester.view.viewInsets = FakeViewPadding(
            bottom: (i * 24.0).clamp(0, 360),
          );
          if (i >= resolveFrame && pendingUploads.isNotEmpty) {
            resolved = true;
            for (final (options, handler) in pendingUploads) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  data: [
                    if (!missing)
                      for (final url in options.data['short_urls'] as List)
                        {
                          'short_url': url,
                          'url': 'https://example.invalid/test.jpg',
                        },
                  ],
                ),
              );
            }
            pendingUploads.clear();
          }
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(resolved, isTrue);
        final tail = find.text('就反复');
        final surface = tester.getRect(
          find.byKey(const ValueKey('composer-island-surface')),
        );
        final loadedTail = tester.getRect(tail);
        final loadedCaret = tester.getRect(find.byType(EditorCaret));
        expect(
          scroll.position.maxScrollExtent + scroll.position.viewportDimension,
          closeTo(initialExtent, 1),
          reason: '有声明尺寸的图片解析成功或失败都不能改变正文高度',
        );
        expect(loadedTail.bottom, greaterThan(131));
        expect(loadedTail.top, lessThan(surface.top));
        expect(loadedCaret.top, closeTo(loadedTail.top, 1));
        expect(loadedCaret.bottom, lessThanOrEqualTo(surface.top));
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        chrome.dispose();
      });
    }
  }

  for (final keyboardFirst in [false, true]) {
    testWidgets('长草稿恢复后自动定位避开顶栏 keyboardFirst=$keyboardFirst', (tester) async {
      final controller = TextEditingController(
        text: List.filled(40, '正文内容').join('\n\n'),
      );
      final codec = _DelayedDraftCodec();
      final chrome = ComposerChromeController();
      await _pump(
        tester,
        ComposerChromeScope(
          controller: chrome,
          topInset: 131,
          child: RichComposerEditor(
            controller: controller,
            semanticCodec: codec,
            header: const SizedBox(height: 180),
          ),
        ),
        height: 640,
        overlayAppBar: true,
      );
      expect(find.byType(FluxdoEditor), findsNothing);
      if (keyboardFirst) {
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump();
      }
      codec.loaded.complete(
        ComposerImportResult.success(
          SemanticNode(
            'doc',
            content: [
              for (var i = 0; i < 40; i++)
                SemanticNode(
                  'paragraph',
                  content: [SemanticNode('text', text: '正文第 $i 段内容')],
                ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .focusNode!
            .hasFocus,
        isTrue,
      );
      for (final height
          in keyboardFirst ? <double>[] : [40.0, 120.0, 200.0, 300.0, 340.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
      }
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final caret = tester.getRect(find.byType(EditorCaret));
      final surface = tester.getRect(
        find.byKey(const ValueKey('composer-island-surface')),
      );
      expect(caret.top, greaterThanOrEqualTo(131), reason: '键盘弹起后光标不能藏进页面顶栏');
      expect(caret.bottom, lessThanOrEqualTo(surface.top));
      // 键盘已经打开后再移动光标，也必须使用同一有效视口。
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      editor.state.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.state.blocks.first.id, offset: 1),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final movedCaret = tester.getRect(find.byType(EditorCaret));
      expect(movedCaret.top, greaterThanOrEqualTo(131));
      expect(movedCaret.bottom, lessThanOrEqualTo(surface.top));
      expect(editor.state.blocks.length, 40);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      chrome.dispose();
    });
  }

  testWidgets('源码光标定位避开覆盖正文的顶栏', (tester) async {
    final text = List.filled(8, '正文内容').join('\n');
    final controller = TextEditingController(text: text)
      ..selection = TextSelection.collapsed(offset: text.length);
    final focus = FocusNode();
    final chrome = ComposerChromeController();
    await _pump(
      tester,
      ComposerChromeScope(
        controller: chrome,
        topInset: 131,
        child: MarkdownEditor(
          controller: controller,
          focusNode: focus,
          expands: true,
          header: const SizedBox(height: 180),
        ),
      ),
      height: 640,
      overlayAppBar: true,
    );
    focus.requestFocus();
    await tester.pump();
    for (final height in [40.0, 120.0, 200.0, 300.0, 340.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    Rect caretRect() {
      final render = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      final local = render.getLocalRectForCaret(controller.selection.extent);
      return render.localToGlobal(local.topLeft) & local.size;
    }

    final surface = tester.getRect(
      find.byKey(const ValueKey('composer-island-surface')),
    );
    expect(caretRect().top, greaterThanOrEqualTo(131));
    expect(caretRect().bottom, lessThanOrEqualTo(surface.top));
    controller.selection = const TextSelection.collapsed(offset: 1);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(caretRect().top, greaterThanOrEqualTo(131));
    expect(caretRect().bottom, lessThanOrEqualTo(surface.top));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    focus.dispose();
    chrome.dispose();
  });

  for (final lines in [1, 8, 40]) {
    for (final headerHeight in [0.0, 180.0]) {
      testWidgets('富文本自动聚焦键盘定位 lines=$lines header=$headerHeight', (
        tester,
      ) async {
        final controller = TextEditingController(
          text: List.generate(lines, (i) => '正文第 $i 段内容').join('\n\n'),
        );
        await _pump(
          tester,
          RichComposerEditor(
            controller: controller,
            header: SizedBox(height: headerHeight),
          ),
        );
        for (
          var i = 0;
          i < 40 && find.byType(FluxdoEditor).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump();
        final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
        expect(editor.focusNode!.hasFocus, isTrue);
        for (var cycle = 0; cycle < 3; cycle++) {
          for (final height in [40.0, 120.0, 200.0, 300.0, 360.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: height);
            await tester.pump(const Duration(milliseconds: 16));
          }
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          final caret = tester.getRect(find.byType(EditorCaret));
          final surface = tester.getRect(
            find.byKey(const ValueKey('composer-island-surface')),
          );
          expect(
            caret.top,
            greaterThanOrEqualTo(FluxPageBar.standardHeight),
            reason: '光标不能滚到视口上方',
          );
          expect(
            caret.bottom,
            lessThanOrEqualTo(surface.top),
            reason: '光标必须位于工具栏上方',
          );
          tester.view.viewInsets = const FakeViewPadding();
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump(const Duration(milliseconds: 200));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      });
    }
  }

  testWidgets('语义表格真实单元格编辑保留未知属性和来源对齐', (tester) async {
    final codec = _TableFixtureCodec();
    final controller = TextEditingController(text: '表格测试草稿');
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(
      tester,
      RichComposerEditor(
        key: key,
        controller: controller,
        semanticCodec: codec,
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('原单元格').first);
    await tester.pump();
    await tester.enterText(
      find
          .descendant(
            of: find.byType(EditorTableGrid),
            matching: find.byType(EditableText),
          )
          .first,
      '新单元格',
    );
    await tester.runAsync(() async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    key.currentState!.flushToController();
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    final tree =
        (editor.documentBindingState as SemanticEditorProjection).source;
    final table = tree.content.first;
    expect(table.attrs['unknownTable'], '保留');
    expect(table.content.first.attrs['unknownRow'], '保留');
    final cell = table.content.first.content.first;
    expect(cell.attrs['unknownCell'], '保留');
    expect(cell.attrs['style'], 'text-align:center');
    expect(controller.text, contains('新单元格'));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('手机表格保留格式行且列菜单不混入行操作', (tester) async {
    final controller = TextEditingController(text: '表格测试草稿');
    await _pump(
      tester,
      RichComposerEditor(
        controller: controller,
        semanticCodec: _TableFixtureCodec(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('原单元格').first);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final format = find.byKey(const ValueKey('table-format-tools'));
    expect(format, findsOneWidget);
    expect(
      find.ancestor(of: format, matching: find.byType(AbsorbPointer)),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('composer-format-row')),
        matching: find.byKey(const ValueKey('table-row-operations')),
      ),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('table-column-operations')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('table-action-columnBefore')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('table-action-rowBefore')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('table-action-columnAfter')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester
          .widget<EditorTableGrid>(find.byType(EditorTableGrid))
          .node
          .columnCount,
      3,
    );
    expect(find.byKey(const ValueKey('table-format-tools')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('手机表格插入前提交中文组合文本，撤销结构保留输入', (tester) async {
    final controller = TextEditingController(text: '表格测试草稿');
    await _pump(
      tester,
      RichComposerEditor(
        controller: controller,
        semanticCodec: _TableFixtureCodec(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('原单元格').first);
    await tester.pump();
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '中文输入',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('table-row-operations')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('table-action-rowBefore')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 800));
    });
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
    }
    final grid = tester.widget<EditorTableGrid>(find.byType(EditorTableGrid));
    expect(grid.node.rows.length, 3);
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.undo();
    await tester.pump();
    expect(
      tester
          .widget<EditorTableGrid>(find.byType(EditorTableGrid))
          .node
          .rows
          .length,
      2,
    );
    expect(find.text('中文输入'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    controller.dispose();
  });

  testWidgets('手机表格删除有内容行需确认，取消不修改', (tester) async {
    final controller = TextEditingController(text: '表格测试草稿');
    await _pump(
      tester,
      RichComposerEditor(
        controller: controller,
        semanticCodec: _TableFixtureCodec(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('原单元格').first);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('table-row-operations')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    final action = find.byKey(const ValueKey('table-action-deleteRow'));
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pump();
    expect(find.byKey(const ValueKey('table-confirm-delete')), findsOneWidget);
    expect(
      tester
          .widget<EditorTableGrid>(find.byType(EditorTableGrid))
          .node
          .rows
          .length,
      2,
    );
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(find.byKey(const ValueKey('table-confirm-delete')), findsNothing);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('table-confirm-delete')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester
          .widget<EditorTableGrid>(find.byType(EditorTableGrid))
          .node
          .rows
          .length,
      1,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('手机表格工具岛保留键盘并插入行，支持撤销', (tester) async {
    final controller = TextEditingController(text: '表格测试草稿');
    await _pump(
      tester,
      RichComposerEditor(
        controller: controller,
        semanticCodec: _TableFixtureCodec(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('原单元格').first);
    await tester.pump();
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    final grid = find.byType(EditorTableGrid);
    final before = tester.widget<EditorTableGrid>(grid).node.rows.length;
    await tester.tap(find.byKey(const ValueKey('table-row-operations')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    final field = find.descendant(
      of: grid,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    expect(tester.view.viewInsets.bottom, 300);
    await tester.tap(find.byKey(const ValueKey('table-action-rowBefore')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(tester.widget<EditorTableGrid>(grid).node.rows.length, before + 1);
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state.undo();
    await tester.pump();
    expect(tester.widget<EditorTableGrid>(grid).node.rows.length, before);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('真实宿主键盘下内容末尾表格完整避开工具岛', (tester) async {
    final controller = TextEditingController(text: '表格测试草稿');
    final focus = FocusNode();
    await _pump(
      tester,
      RichComposerEditor(
        controller: controller,
        focusNode: focus,
        semanticCodec: _TableFixtureCodec(),
        header: const SizedBox(height: 220),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    final cellText = find.text('原单元格').first;
    await tester.tap(cellText);
    await tester.pump();
    await tester.pump();
    final field = find.descendant(
      of: find.byType(EditorTableGrid),
      matching: find.byType(EditableText),
    );
    expect(field, findsOneWidget);
    for (final inset in [40.0, 100.0, 180.0, 260.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
    final surface = find.byKey(const ValueKey('composer-island-surface'));
    expect(surface, findsOneWidget);
    final fieldRect = tester.getRect(field);
    final surfaceRect = tester.getRect(surface);
    final scrollable = tester.state<ScrollableState>(
      find
          .ancestor(
            of: find.byType(FluxdoEditor),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(
      scrollable.position.pixels,
      greaterThan(0),
      reason: '应发生实际滚动而非仅改变布局',
    );
    expect(
      fieldRect.bottom,
      lessThanOrEqualTo(surfaceRect.top),
      reason: '编辑格必须完整位于真实工具岛上方',
    );

    // 用户主动往上翻文档后必须取消表格自动跟随。后续键盘/工具岛布局
    // 重建只能保持用户位置，不能把页面重新拉回聚焦 cell。
    final automaticPixels = scrollable.position.pixels;
    final gesture = await tester.startGesture(const Offset(200, 160));
    await gesture.moveBy(const Offset(0, 48));
    await tester.pump(const Duration(milliseconds: 80));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    final manualPixels = scrollable.position.pixels;
    expect(manualPixels, lessThan(automaticPixels));
    expect(
      tester.widget<EditableText>(field).focusNode.hasFocus,
      isTrue,
      reason: '滚动不应退出 cell 编辑态',
    );
    for (final inset in [260.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
    expect(
      scrollable.position.pixels,
      closeTo(manualPixels, 1),
      reason: '用户滚离后布局变化不能把页面拉回聚焦 cell',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    focus.dispose();
  });

  testWidgets('语义宿主粘贴回调在原选区插入并保留两侧正文', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(tester, RichComposerEditor(key: key, controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final widget = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
    final editor = widget.state;
    final id = editor.blocks.first.id;
    editor.updateSelection(
      EditorSelection.collapsed(EditorPosition(blockId: id, offset: 0)),
    );
    editor.insertText('前后');
    final selection = EditorSelection.collapsed(
      EditorPosition(blockId: id, offset: 1),
    );
    bool? handled;
    await tester.runAsync(() async {
      handled = await widget.semanticMarkdownInserter!('**粘贴**', selection);
    });
    await tester.pump();
    expect(handled, true);
    key.currentState!.flushToController();
    expect(controller.text, '前**粘贴**后');
    editor.undo();
    key.currentState!.flushToController();
    expect(controller.text, '前后');
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  for (final name in [
    '图片.png',
    '附件.pdf',
    '视频.mp4.xz',
    '音频.mp3.xz',
    '录音.m4a.xz',
  ]) {
    testWidgets('富文本上传只在正文展示一张卡片 $name', (tester) async {
      final controller = TextEditingController();
      final key = GlobalKey<RichComposerEditorState>();
      await _pump(tester, RichComposerEditor(key: key, controller: controller));
      await tester.pump(const Duration(milliseconds: 800));
      final completion = Completer<UploadResult>();
      var executions = 0;
      key.currentState!.queueUpload(
        '/模拟/$name',
        name,
        image: name.endsWith('.png'),
        execute: (_, _) {
          executions++;
          return completion.future;
        },
      );
      await tester.pump();
      expect(executions, 1);
      expect(find.byType(UploadTaskCard), findsOneWidget);
      expect(find.textContaining(S.current.editorUploads_title), findsNothing);
      expect(
        find.descendant(
          of: find.byType(FluxdoEditor),
          matching: find.byType(UploadTaskCard),
        ),
        findsOneWidget,
      );
      completion.completeError(StateError('模拟上传失败'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(UploadTaskCard), findsOneWidget);
      expect(find.byTooltip(S.current.common_retry), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  }

  testWidgets('富文本上传占位撤销后兜底，重做后去重，失败仍可重试取消', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(tester, RichComposerEditor(key: key, controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.insertText('保留正文');
    var completion = Completer<UploadResult>();
    var executions = 0;
    key.currentState!.queueUpload(
      '/模拟/图片.png',
      '撤销上传',
      image: true,
      execute: (_, _) {
        executions++;
        return completion.future;
      },
    );
    await tester.pump();
    expect(find.byType(UploadTaskCard), findsOneWidget);
    editor.undo();
    await tester.pump();
    expect(find.byType(UploadTaskCard), findsOneWidget);
    expect(find.textContaining(S.current.editorUploads_title), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(FluxdoEditor),
        matching: find.byType(UploadTaskCard),
      ),
      findsNothing,
    );
    completion.completeError(StateError('模拟上传失败'));
    await tester.pump();
    await tester.pump();
    completion = Completer<UploadResult>();
    await tester.tap(find.byTooltip(S.current.common_retry));
    await tester.pump();
    expect(executions, 2);
    editor.redo();
    await tester.pump();
    expect(find.byType(UploadTaskCard), findsOneWidget);
    expect(find.textContaining(S.current.editorUploads_title), findsNothing);
    expect(executions, 2);
    await tester.tap(find.byTooltip(S.current.common_cancel));
    await tester.pump();
    expect(key.currentState!.hasPendingUploads, false);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('富文本图片组追加失败只展示组内瓦片并可重试', (tester) async {
    final image = await createPickedImage(tester, '组内图片.png');
    const picker = MethodChannel('plugins.flutter.io/image_picker');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      picker,
      (_) async => [image.path],
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        picker,
        null,
      ),
    );
    final controller = TextEditingController();
    await _pump(tester, RichComposerEditor(controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
    editor.state.pasteBlocks([
      const IslandBlock(
        id: 'group',
        node: ImageGridNode(
          id: 'grid-node',
          images: [ImageRun(src: 'a', width: 120, height: 80)],
        ),
      ),
    ]);
    await tester.pump();
    final group = editor.state.blocks.whereType<IslandBlock>().single;
    editor.onAddGridImages!(group.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await pumpUntilImageUploadDialog(tester);
    Navigator.of(tester.element(find.byType(MultiImageUploadDialog))).pop([
      ImageUploadResult(path: '/模拟/组内图片.png', originalName: '组内图片.png'),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 文件不存在让真实上传入口在本地失败，无需发送网络请求。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.byType(UploadGridTile), findsOneWidget);
    expect(find.byType(UploadTaskCard), findsNothing);
    expect(find.textContaining(S.current.editorUploads_title), findsNothing);
    expect(find.text(S.current.common_retry), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(UploadGridTile),
        matching: findAppIcon(AppIcons.reload),
      ).last,
    );
    await tester.pump();
    expect(find.byTooltip(S.current.common_cancel), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('语义上传取消清理redo不复活占位且保留后来输入', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(tester, RichComposerEditor(key: key, controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: editor.blocks.first.id, offset: 0),
      ),
    );
    editor.insertText('保留');
    final completion = Completer<UploadResult>();
    key.currentState!.queueUpload(
      '/模拟/取消.png',
      '取消图片',
      image: true,
      execute: (_, _) => completion.future,
    );
    await tester.pump();
    editor.insertText('后来输入');
    await tester.pump();
    await tester.tap(find.byTooltip(S.current.common_cancel).first);
    await tester.pump();
    await tester.pump();
    key.currentState!.flushToController();
    expect(controller.text, contains('保留'));
    expect(controller.text, contains('后来输入'));
    expect(key.currentState!.hasPendingUploads, false);
    editor.undo();
    editor.redo();
    key.currentState!.flushToController();
    expect(controller.text, isNot(contains('pending_upload')));
    expect(controller.text, contains('后来输入'));
    completion.complete(
      UploadResult(
        shortUrl: 'upload://cancelled.png',
        originalFilename: '取消.png',
      ),
    );
    await tester.pump();
    key.currentState!.flushToController();
    expect(controller.text, isNot(contains('cancelled.png')));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('语义上传mock完成替换保留占位两侧输入且导出无临时节点', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(tester, RichComposerEditor(key: key, controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    final first = editor.blocks.first;
    editor.updateSelection(
      EditorSelection.collapsed(EditorPosition(blockId: first.id, offset: 0)),
    );
    editor.insertText('前后');
    editor.updateSelection(
      EditorSelection.collapsed(EditorPosition(blockId: first.id, offset: 1)),
    );
    final completion = Completer<UploadResult>();
    key.currentState!.queueUpload(
      '/模拟/图片.png',
      '模拟图片',
      image: true,
      execute: (_, _) => completion.future,
    );
    await tester.pump();
    key.currentState!.flushToController();
    expect(controller.text, isNot(contains('pending_upload')));
    expect(controller.text, contains('前'));
    expect(controller.text, contains('后'));
    editor.insertText('新增');
    completion.complete(
      UploadResult(
        shortUrl: 'upload://semantic-mock.png',
        originalFilename: '模拟图片.png',
        url: 'https://mock.example.test/semantic-mock.png',
      ),
    );
    await tester.pump();
    await tester.pump();
    key.currentState!.flushToController();
    expect(controller.text, contains('upload://semantic-mock.png'));
    expect(controller.text, contains('新增'));
    expect(key.currentState!.hasPendingUploads, false);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('语义宿主真实输入立即切源码与卸载均导出最新正文', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    String? switched;
    await _pump(
      tester,
      RichComposerEditor(
        key: key,
        controller: controller,
        onSwitchToSource: () => switched = controller.text,
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.byType(FluxdoEditor));
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: ' 真实输入',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await tester.pump();
    key.currentState!.flushToController();
    expect(controller.text, '真实输入');
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.insertText('未等防抖');
    // 源码模式回调沿用生产 flush 契约。
    await tester.pump();
    await tester.tap(
      find.byTooltip(
        '${S.current.composerView_switch}: ${S.current.composerView_source}',
      ),
    );
    await tester.pump();
    expect(switched, '真实输入未等防抖');
    editor.insertText('卸载');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(controller.text, '真实输入未等防抖卸载');
    controller.dispose();
  });

  testWidgets('原子链接真实点击打开宿主编辑对话框并保留标题附件来源', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(tester, RichComposerEditor(key: key, controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.insertAtom(
      const LinkRun(
        href: 'https://mock.example.test/file',
        children: [TextRun('模拟附件')],
        isAttachment: true,
        filename: '模拟附件',
        editorLinkTitle: '保留标题',
      ),
    );
    await tester.pump();
    final rendered = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains('模拟附件'),
    );
    await tester.tapAt(
      tester.getTopLeft(rendered.first) + const Offset(10, 10),
    );
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('编辑链接'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(FluxTextField, '模拟附件'), '修改名称');
    await tester.enterText(
      find.widgetWithText(FluxTextField, 'https://mock.example.test/file'),
      'https://mock.example.test/new',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    key.currentState!.flushToController();
    expect(controller.text, contains('修改名称|attachment'));
    expect(controller.text, contains('https://mock.example.test/new'));
    expect(controller.text, contains('保留标题'));
    editor.undo();
    await tester.pumpAndSettle();
    key.currentState!.flushToController();
    expect(controller.text, contains('模拟附件|attachment'));
    expect(controller.text, contains('https://mock.example.test/file'));
    expect(controller.text, contains('保留标题'));
    expect(controller.text, isNot(contains('修改名称')));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('链接展开期间自动镜像与卸载回写不能增加转义包装', (tester) async {
    final controller = TextEditingController();
    final key = GlobalKey<RichComposerEditorState>();
    await _pump(tester, RichComposerEditor(key: key, controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    editor.mode = EditorMode.ir;
    const url = 'https://github.com';
    const raw = '[$url]($url)';
    final id = editor.blocks.first.id;
    editor.updateSelection(
      EditorSelection.collapsed(EditorPosition(blockId: id, offset: 0)),
    );
    editor.pastePlainText(raw);
    editor.updateSelection(
      EditorSelection.collapsed(EditorPosition(blockId: id, offset: 4)),
    );
    void expectExpandedLink() {
      final block = editor.blocks.first as TextBlock;
      expect(block.content.text, url, reason: '浏览链接不应改写正文');
      expect(editor.displayBlockFor(block).content.text, raw);
    }

    expectExpandedLink();
    final selection = editor.selection;
    await tester.pump(const Duration(milliseconds: 1100));
    expect(controller.text, raw, reason: '光标仍驻留时定时镜像必须保留链接');
    expect(editor.selection, selection);
    expectExpandedLink();
    key.currentState!.flushToController();
    expect(controller.text, raw);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(controller.text, raw, reason: '卸载时最终回写同样不能毁掉链接');
    controller.dispose();
  });

  testWidgets('高图下方向上拖虚拟光标，宿主不能把视口拉回图片底部', (tester) async {
    final controller = TextEditingController();
    await _pump(tester, RichComposerEditor(controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final widget = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
    final state = widget.state;
    state.pastePlainText('above image');
    final above = state.selection!.extent.blockId;
    state.splitBlock();
    state.insertAtom(
      const ImageRun(
        src: 'https://example.com/tall.png',
        width: 240,
        height: 900,
      ),
    );
    state.splitBlock();
    state.insertText('below image');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView).first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final position = scrollable.position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    final pointer = widget.virtualPointer!;
    expect(pointer.start(), isTrue);
    pointer.moveBy(const Offset(0, -5000));
    var previous = position.pixels;
    for (var i = 0; i < 180; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        position.pixels,
        lessThanOrEqualTo(previous + 0.01),
        reason: '向上拖动时不能被光标避让反向拉回图片底部',
      );
      previous = position.pixels;
    }
    expect(position.pixels, closeTo(position.minScrollExtent, 0.01));
    expect(state.selection!.extent.blockId, above);
    pointer.end();
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  for (final width in [420.0, 1100.0]) {
    testWidgets('PC 右键子菜单靠右时向左展开，窄窗可逐级返回 width=$width', (tester) async {
      final controller = TextEditingController(text: 'desktop');
      await _pump(
        tester,
        MarkdownEditor(controller: controller, showPreviewButton: false),
        desktop: true,
        width: width,
      );
      final at =
          tester.getTopRight(find.byType(EditableText)) + const Offset(-20, 12);
      await tester.tapAt(
        at,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      Finder item(String id) => find.byKey(ValueKey('composer-context-$id'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final group = item('group.paragraph');
      Future<void> hover(Finder target) async {
        await mouse.moveTo(tester.getCenter(target));
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pumpAndSettle();
      }

      await hover(group);
      if (width == 420) {
        expect(item('heading'), findsNothing);
        await tester.tap(group, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(group, findsNothing);
        await tester.tap(item('heading'), kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(item('heading.2'), findsOneWidget);
        for (var i = 0; i < 2; i++) {
          await tester.tap(item('back'), kind: PointerDeviceKind.mouse);
          await tester.pumpAndSettle();
        }
      } else {
        await hover(item('heading'));
        expect(
          tester.getTopRight(item('heading')).dx,
          lessThan(tester.getTopLeft(group).dx),
        );
        expect(
          tester.getTopRight(item('heading.2')).dx,
          lessThan(tester.getTopLeft(item('heading')).dx),
        );
        expect(tester.getTopLeft(item('heading.2')).dx, isPositive);
        tester.view.physicalSize = const Size(640, 760);
        await tester.pumpAndSettle();
        expect(item('heading.2'), findsNothing);
        expect(tester.getTopRight(group).dx, lessThan(640));
      }
      final quick = item('quick-bold');
      await mouse.moveTo(tester.getCenter(quick));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      final tooltip = tester.widget<FluxIconButton>(quick).label!;
      expect(find.text(tooltip), findsOneWidget);
      await tester.tap(quick, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(group, findsNothing);
      expect(controller.text, contains('**'));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  for (final rich in [false, true]) {
    testWidgets('PC 展开工具保留选区高亮，右键菜单对原选区加粗 rich=$rich', (tester) async {
      final controller = TextEditingController(text: rich ? '' : 'desktop');
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller, focusNode: focus)
            : MarkdownEditor(
                controller: controller,
                focusNode: focus,
                showPreviewButton: false,
              ),
        desktop: true,
        width: 1200,
      );
      final editor = rich
          ? tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state
          : null;
      if (rich) {
        editor!.pastePlainText('desktop');
        editor.selectAll();
      } else {
        controller.selection = const TextSelection(
          baseOffset: 7,
          extentOffset: 0,
        );
      }
      focus.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final selection = rich ? editor!.selection : controller.selection;
      void expectHighlight() {
        expect(focus.hasPrimaryFocus, isTrue);
        expect(rich ? editor!.selection : controller.selection, selection);
        if (rich) {
          final scope = tester.widget<SelectionScope>(
            find.byType(SelectionScope),
          );
          expect(scope.controller.selection?.isCollapsed, isFalse);
        } else {
          final editable = tester.state<EditableTextState>(
            find.byType(EditableText).first,
          );
          expect(editable.renderEditable.selectionColor, isNotNull);
          expect(editable.renderEditable.selection, selection);
        }
      }

      expectHighlight();
      await tester.tap(
        find.byTooltip(S.current.composer_expandToolbar),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('composer-tools-panel')),
        findsOneWidget,
      );
      expectHighlight();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      final at =
          tester.getTopLeft(find.byType(rich ? FluxdoEditor : EditableText)) +
          const Offset(30, 12);
      Future<void> openMenu() async {
        await tester.tapAt(
          at,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
      }

      Finder item(String id) => find.byKey(ValueKey('composer-context-$id'));
      await openMenu();
      expectHighlight();
      for (final id in [
        'undo',
        'redo',
        'cut',
        'copy',
        'paste',
        'pastePlainText',
        'selectAll',
      ]) {
        expect(item(id), findsOneWidget);
      }
      expect(tester.widget<FluxButton>(item('copy')).onPressed, isNotNull);
      final quick = item('quick-bold');
      expect(tester.getCenter(quick).dy, tester.getCenter(item('undo')).dy);
      expect(
        tester.getCenter(quick).dy,
        lessThan(tester.getTopLeft(item('cut')).dy),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final format = item('group.format');
      await mouse.moveTo(tester.getCenter(format));
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        tester.getTopLeft(item('bold')).dx,
        greaterThan(tester.getTopRight(format).dx),
      );
      expect(item('highlight'), findsOneWidget);
      // 斜向移到子菜单时短暂掠过“插入”，仍可使用“格式”里的命令。
      await mouse.moveTo(tester.getCenter(item('group.insert')));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.moveTo(tester.getCenter(item('bold')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(item('bold'), findsOneWidget);
      expectHighlight();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(item('bold'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(item('bold'), findsOneWidget);
      expectHighlight();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(item('copy'), findsNothing);
      expectHighlight();
      await openMenu();
      await tester.tap(item('group.format'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expectHighlight();
      await tester.tap(item('bold'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(item('bold'), findsNothing);
      expect(
        (rich ? docToMarkdown(editor!.blocks) : controller.text).trim(),
        '**desktop**',
      );
      expect(focus.hasPrimaryFocus, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('PC 文末空白区右键支持纯文本粘贴，关闭菜单不改变文档 rich=$rich', (tester) async {
      final controller = TextEditingController();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller)
            : MarkdownEditor(controller: controller, showPreviewButton: false),
        desktop: true,
        width: 900,
      );
      final editor = rich
          ? tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state
          : null;
      await tester.pump();
      var clipboard = 'abc';
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': clipboard};
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final body = find.byType(rich ? FluxdoEditor : EditableText);
      final blank = tester.getTopLeft(body) + const Offset(40, 220);
      final paste = find.byKey(
        const ValueKey('composer-context-pastePlainText'),
      );
      Future<void> openMenu(Offset position) async {
        await tester.tapAt(
          position,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(paste, findsOneWidget);
        final cut = find.byKey(const ValueKey('composer-context-cut'));
        expect(tester.widget<FluxButton>(cut).onPressed, isNull);
      }

      // 空文档首次右键，方向键跳过不可用的历史、剪切和复制命令。
      await openMenu(tester.getTopLeft(body) + const Offset(30, 12));
      final all = find.byKey(const ValueKey('composer-context-selectAll'));
      expect(tester.widget<FluxButton>(all).onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        (rich ? docToMarkdown(editor!.blocks) : controller.text).trim(),
        'abc',
      );
      clipboard = ' paste';
      await openMenu(blank);
      await tester.tapAt(
        blank - const Offset(0, 80),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(paste, findsNothing);
      expect(rich ? editor!.blocks.length : controller.text, rich ? 1 : 'abc');
      await openMenu(blank);
      await tester.tap(paste, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        (rich ? docToMarkdown(editor!.blocks) : controller.text).trim(),
        'abc paste',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('PC 宽屏分列工具，缩窄保留正文、选区、撤销和已打开面板 rich=$rich', (tester) async {
      final controller = TextEditingController(text: rich ? '' : 'desktop');
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(
                controller: controller,
                focusNode: focus,
                onSwitchToSource: () {},
              )
            : MarkdownEditor(
                controller: controller,
                focusNode: focus,
                showPreviewButton: false,
                onSwitchToRich: () {},
              ),
        desktop: true,
        width: 1200,
      );
      // 原生 UndoHistory 以 500ms 合并编辑，先让初始文本快照落入历史。
      await tester.pump(const Duration(milliseconds: 800));
      final editor = rich
          ? tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state
          : null;
      if (rich) {
        editor!.pastePlainText('desktop');
        editor.selectAll();
      } else {
        controller.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: 7,
        );
      }
      focus.requestFocus();
      await tester.pump();
      // 初始 controller 的选区无效；有效选区也需要先形成撤销基线。
      await tester.pump(const Duration(milliseconds: 600));
      final rail = find.byKey(const ValueKey('composer-desktop-rail'));
      final history = find.byKey(const ValueKey('composer-desktop-history'));
      final document = find.byType(CustomScrollView).first;
      expect(rail, findsOneWidget);
      expect(history, findsOneWidget);
      expect(
        tester.getRect(document).left,
        greaterThan(tester.getRect(history).right),
      );
      expect(
        tester.getRect(document).right,
        lessThan(tester.getRect(rail).left),
      );
      expect(find.byType(CursorSwipeControl), findsNothing);
      await tester.tap(
        find.byTooltip(RegExp('^${RegExp.escape(S.current.toolPanel_bold)}')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        rich ? docToMarkdown(editor!.blocks) : controller.text,
        contains('**desktop**'),
      );
      expect(
        tester
            .widget<FluxIconButton>(
              find.byWidgetPredicate(
                (w) =>
                    w is FluxIconButton &&
                    (w.label ?? '').startsWith(S.current.toolbar_undo),
              ),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(
        find.byTooltip(RegExp('^${RegExp.escape(S.current.toolbar_undo)}')),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        (rich ? docToMarkdown(editor!.blocks) : controller.text).trim(),
        'desktop',
      );
      expect(focus.hasFocus, isTrue);
      final selection = rich ? editor!.selection : controller.selection;

      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final panel = find.byKey(const ValueKey('composer-tools-panel'));
      expect(panel, findsOneWidget);
      expect(tester.getRect(panel).right, lessThan(tester.getRect(rail).left));
      expect(tester.getRect(panel).top, greaterThanOrEqualTo(FluxPageBar.standardHeight));
      tester.view.physicalSize = const Size(700, 760);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(rail, findsNothing);
      expect(panel, findsOneWidget);
      expect(tester.getRect(panel).right, lessThanOrEqualTo(700));
      expect(rich ? editor!.selection : controller.selection, selection);
      if (rich) {
        expect(
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state,
          same(editor),
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(panel, findsNothing);
      expect(focus.hasFocus, isTrue);

      tester.view.physicalSize = const Size(390, 760);
      await tester.pump();
      expect(find.byType(ContentActionsButton), findsOneWidget);
      expect(
        find.byTooltip(RegExp('^${RegExp.escape(S.current.toolbar_undo)}')),
        findsNothing,
      );
      expect(
        find.byTooltip(S.current.composer_expandToolbar).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.byType(ContentActionsButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.byKey(const ValueKey('composer-content-actions-grid')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(2, 80));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      tester.view.physicalSize = const Size(1200, 760);
      await tester.pump();
      expect(rail, findsOneWidget);
      expect(
        (rich ? docToMarkdown(editor!.blocks) : controller.text).trim(),
        'desktop',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });

    testWidgets('PC 采用实际编辑区宽高，侧栏表情弹层随缩放避让 rich=$rich', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      Widget editor() => rich
          ? RichComposerEditor(controller: controller, focusNode: focus)
          : MarkdownEditor(
              controller: controller,
              focusNode: focus,
              showPreviewButton: false,
            );
      await _pump(
        tester,
        SizedBox(width: 600, child: editor()),
        desktop: true,
        width: 1300,
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('composer-desktop-rail')), findsNothing);
      expect(
        tester.getRect(find.byKey(const ValueKey('composer-format-row'))).right,
        lessThanOrEqualTo(600),
      );
      await _pump(tester, editor(), desktop: true, width: 1200, height: 400);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('composer-desktop-rail')), findsNothing);
      await _pump(tester, editor(), desktop: true, width: 1200);
      await tester.pump(const Duration(milliseconds: 400));
      focus.requestFocus();
      await tester.pump();
      final rail = find.byKey(const ValueKey('composer-desktop-rail'));
      expect(rail, findsOneWidget);
      await tester.tap(find.byTooltip(S.current.emoji_tab));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final popover = find.byKey(const ValueKey('composer-emoji-popover'));
      expect(popover, findsOneWidget);
      expect(
        tester.getRect(popover).right,
        lessThan(tester.getRect(rail).left),
      );
      tester.view.physicalSize = const Size(390, 760);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(popover, findsOneWidget);
      expect(tester.getRect(popover).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(popover).right, lessThanOrEqualTo(390));
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });
  }

  testWidgets('富文本持续输入也会定期生成最新草稿快照', (tester) async {
    final controller = TextEditingController();
    await _pump(tester, RichComposerEditor(controller: controller));
    await tester.pump(const Duration(milliseconds: 300));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    for (var i = 0; i < 8; i++) {
      editor.pastePlainText('字');
      await tester.pump(const Duration(milliseconds: 300));
      if (i >= 3) expect(controller.text, isNotEmpty);
    }
    await tester.pump(const Duration(milliseconds: 850));
    expect(controller.text, contains('字字字字字字字字'));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  for (final rich in [false, true]) {
    testWidgets('键盘开合保持工具栏高度、分类宽度和光标入口状态 rich=$rich', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      const metadata = SizedBox.expand(key: ValueKey('transition-metadata'));
      await _pump(
        tester,
        rich
            ? RichComposerEditor(
                controller: controller,
                focusNode: focus,
                metaBar: metadata,
                onSwitchToSource: () {},
              )
            : MarkdownEditor(
                controller: controller,
                focusNode: focus,
                metaBar: metadata,
                showPreviewButton: false,
                onSwitchToRich: () {},
              ),
      );
      focus.requestFocus();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final info = find.byKey(const ValueKey('transition-metadata'));
      final cursor = find.byType(CursorSwipeControl);
      final originalState = tester.state(cursor);
      final expandedWidth = tester.getSize(info).width;
      final surface = find.byKey(const ValueKey('composer-island-surface'));
      final toolbarHeight = tester.getSize(surface).height;

      tester.view.viewInsets = const FakeViewPadding(bottom: 32);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getSize(info).width, expandedWidth);
      expect(tester.getSize(surface).height, toolbarHeight);
      expect(cursor.hitTestable(), findsOneWidget);
      expect(tester.state(cursor), same(originalState));

      // 键盘动画中途反向也只改变位置。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getSize(info).width, expandedWidth);
      expect(cursor.hitTestable(), findsOneWidget);
      expect(tester.state(cursor), same(originalState));

      tester.view.viewInsets = const FakeViewPadding(bottom: 0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getSize(info).width, expandedWidth);
      expect(tester.getSize(surface).height, toolbarHeight);
      expect(cursor.hitTestable(), findsOneWidget);
      expect(focus.hasFocus, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });

    testWidgets('键盘直接切到零占位后立即展开工具，不复用旧键盘高度 rich=$rich', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller, focusNode: focus)
            : MarkdownEditor(controller: controller, focusNode: focus),
      );
      await tester.pump(const Duration(milliseconds: 300));
      focus.requestFocus();
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pump();
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pump();
      tester.testTextInput.log.clear();
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      final grid = find.byKey(const ValueKey('composer-tools-panel'));
      expect(grid, findsOneWidget);
      expect(tester.getSize(grid).height, greaterThan(200));
      await tester.tap(find.byTooltip(S.current.composer_collapseToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(grid, findsNothing);
      expect(
        tester.testTextInput.log.where(
          (call) => call.method == 'TextInput.show',
        ),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });

    testWidgets('自定义工具固定持久化并在底栏可用 rich=$rich', (tester) async {
      final controller = TextEditingController();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller)
            : MarkdownEditor(controller: controller),
        desktop: true,
        width: 1000,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text(S.current.toolPanel_customize));
      await tester.pump();
      final cell = find.byKey(const ValueKey('composer-tool-strikethrough'));
      await tester.ensureVisible(cell);
      await tester.pump();
      await tester.tap(cell);
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList(
          rich ? 'pref_rich_toolbar_tools' : 'pref_editor_toolbar_tools',
        ),
        contains('strikethrough'),
      );
      expect(controller.text, isEmpty, reason: '自定义只改工具栏，不执行格式操作');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final button = find.byWidgetPredicate(
        (w) =>
            w is FluxTooltip &&
            w.message.startsWith(S.current.toolPanel_strikethrough),
      );
      expect(button, findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ComposerDesktopWorkbench)),
      );
      expect(
        rich
            ? container.read(preferencesProvider).richToolbarTools
            : container.read(preferencesProvider).editorToolbarTools,
        contains('strikethrough'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('正文下拉不再唤起工具，滚动后工具入口仍可用 rich=$rich', (tester) async {
      final raw = List.generate(40, (i) => '正文第 $i 段').join('\n\n');
      final controller = TextEditingController(text: rich ? '' : raw);
      final chrome = ComposerChromeController();
      await _pump(
        tester,
        ComposerChromeScope(
          controller: chrome,
          child: rich
              ? RichComposerEditor(controller: controller)
              : MarkdownEditor(controller: controller),
        ),
      );
      await tester.pump();
      if (rich) {
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state
            .pastePlainText(raw);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView).first)
          .controller!;
      scroll.jumpTo(0);
      await tester.pump();
      final drag = await tester.startGesture(const Offset(10, 200));
      await drag.moveBy(const Offset(0, 180));
      await drag.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('composer-tools-panel')), findsNothing);
      scroll.jumpTo(scroll.position.maxScrollExtent / 2);
      await tester.pump();
      await tester.dragFrom(const Offset(10, 300), const Offset(0, -120));
      await tester.pump(const Duration(milliseconds: 300));
      expect(chrome.hidden, isTrue);
      expect(
        find.byTooltip(S.current.toolPanel_bold).hitTestable(),
        findsNothing,
      );
      await tester.dragFrom(const Offset(10, 250), const Offset(0, 100));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(chrome.hidden, isFalse);
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('composer-tools-panel')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip(S.current.composer_collapseToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      chrome.dispose();
    });
  }

  for (final rich in [false, true]) {
    testWidgets('滚到文末后向上阅读不被光标拉回，继续输入仍跟随 rich=$rich', (tester) async {
      final raw = List.generate(80, (i) => '正文第 $i 段，保持光标在文末。').join('\n\n');
      final controller = TextEditingController(text: rich ? '' : raw);
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller)
            : MarkdownEditor(controller: controller, focusNode: focus),
        desktop: true,
        width: 1000,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      if (rich) {
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state
            .pastePlainText(raw);
      } else {
        focus.requestFocus();
        controller.selection = TextSelection.collapsed(offset: raw.length);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final scrollFinder = find.byType(CustomScrollView).first;
      final scroll = tester.widget<CustomScrollView>(scrollFinder).controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final bottom = scroll.offset;
      expect(bottom, greaterThan(500));
      for (var i = 0; i < 2; i++) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(scrollFinder),
            scrollDelta: const Offset(0, -240),
          ),
        );
        final readingOffset = scroll.offset;
        expect(readingOffset, lessThan(bottom - 100));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump();
        expect(
          scroll.offset,
          closeTo(readingOffset, 1),
          reason: '停止滚动后也不能拉回文末',
        );
      }
      final readingOffset = scroll.offset;
      if (rich) {
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state
            .insertText('继续输入');
      } else {
        controller.value = TextEditingValue(
          text: '$raw继续输入',
          selection: TextSelection.collapsed(offset: raw.length + 4),
        );
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(scroll.offset, greaterThan(readingOffset + 100));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      controller.dispose();
      focus.dispose();
    });
  }

  for (final rich in [false, true]) {
    testWidgets('页头隐藏时编辑工具仍可见，继续输入恢复页头 rich=$rich', (tester) async {
      final chrome = ComposerChromeController();
      final controller = TextEditingController();
      await _pump(
        tester,
        ComposerChromeScope(
          controller: chrome,
          child: rich
              ? RichComposerEditor(controller: controller)
              : MarkdownEditor(controller: controller),
        ),
        desktop: true,
        width: 1000,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView).first)
            .controller!
            .position
            .maxScrollExtent,
        closeTo(0, .01),
      );
      chrome.hide();
      await tester.pump();
      expect(chrome.hidden, isTrue);
      expect(
        find
            .byTooltip(RegExp('^${RegExp.escape(S.current.toolPanel_bold)}'))
            .hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byTooltip(S.current.composer_expandToolbar).hitTestable(),
        findsOneWidget,
      );
      if (rich) {
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state
            .insertText('typed');
      } else {
        controller.value = const TextEditingValue(
          text: 'typed',
          selection: TextSelection.collapsed(offset: 5),
        );
      }
      await tester.pump();
      expect(chrome.hidden, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      chrome.dispose();
    });
  }

  for (final width in [320.0, 390.0, 1000.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('$width 宽、${scale}x 字体：实际编辑台无溢出、按钮保留触控空间', (tester) async {
        final controller = TextEditingController(
          text: '最近重新整理了自己的写作环境。\n\n常用的工具留在手边，需要的时候，它们都在。',
        );
        final focus = FocusNode();
        final category = Category.fromJson({
          'id': 1,
          'name': '软件与应用开发讨论',
          'color': '315fe7',
        });
        await _pump(
          tester,
          MarkdownEditor(
            controller: controller,
            focusNode: focus,
            expands: true,
            showPreviewButton: false,
            onSwitchToRich: () {},
            metaBar: ComposerMetaBar(
              category: category,
              categories: [category],
              onCategorySelected: (_) {},
              selectedTags: const ['flutter', 'design', 'experience'],
              allTags: const ['flutter', 'design', 'experience'],
              onTagsChanged: (_) {},
            ),
          ),
          width: width,
          scale: scale,
          dark: scale == 2,
        );
        focus.requestFocus();
        tester.view.viewInsets = const FakeViewPadding(bottom: 240);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.byType(ComposerWorkbench), findsOneWidget);
        final info = tester.getRect(
          find.byKey(const ValueKey('composer-context-row')),
        );
        final formats = tester.getRect(
          find.byKey(const ValueKey('composer-format-row')),
        );
        // 宽手机/平板仍是触控布局，不能因变宽而把分类与工具合为一行。
        expect(formats.top, greaterThanOrEqualTo(info.bottom));
        final island = tester.getRect(
          find.byKey(const ValueKey('composer-island-surface')),
        );
        final canvas = tester.getRect(
          find.byKey(const ValueKey('composer-writing-canvas')),
        );
        final viewport = tester.getRect(find.byType(CustomScrollView).first);
        expect(viewport.bottom, canvas.bottom);
        expect(viewport.bottom, greaterThan(island.top + 48));
        // 键盘弹起时底栏平贴键盘顶边并铺满全宽，消除底缝漏字。
        expect(island.left, canvas.left);
        expect(island.right, canvas.right);
        expect(island.bottom, canvas.bottom);
        expect(find.byType(FluxBlurSurface), findsOneWidget);
        final bold = find.byTooltip(S.current.toolPanel_bold);
        expect(tester.getSize(bold).width, greaterThanOrEqualTo(38));
        expect(tester.getSize(bold).height, greaterThanOrEqualTo(36));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
        controller.dispose();
        focus.dispose();
      });
    }
  }

  for (final rich in [false, true]) {
    testWidgets('光标与内容菜单保留键盘和选区 rich=$rich', (tester) async {
      final controller = TextEditingController(text: rich ? '' : 'hello world');
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller, focusNode: focus)
            : MarkdownEditor(controller: controller, focusNode: focus),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      focus.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final editor = rich
          ? tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state
          : null;
      if (rich) {
        editor!.pastePlainText('hello world');
        editor.selectAll();
      } else {
        controller.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: 5,
        );
      }
      await tester.pump();
      final selection = rich ? editor!.selection : controller.selection;
      expect(focus.hasFocus, isTrue);
      for (final control in [
        find.byType(ContentActionsButton),
        find.byType(CursorSwipeControl),
      ]) {
        tester.testTextInput.log.clear();
        await tester.tap(control);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(focus.hasFocus, isTrue, reason: '菜单路由不能抢正文焦点');
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.hide',
          ),
          isEmpty,
        );
        expect(rich ? editor!.selection : controller.selection, selection);
        final items = tester.widget(control) is ContentActionsButton
            ? find.byKey(const ValueKey('composer-content-actions-grid'))
            : find.byType(FluxMenuItem<int>);
        expect(items, findsWidgets);
        expect(tester.getRect(items.first).top, greaterThanOrEqualTo(0));
        expect(
          tester.getRect(items.last).bottom,
          lessThanOrEqualTo(500),
          reason: '操作菜单避开键盘',
        );
        await tester.tapAt(const Offset(2, 80));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(focus.hasFocus, isTrue);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });
  }

  for (final rich in [false, true]) {
    for (final cached in [false, true]) {
      testWidgets('平板微小键盘高度不压缩表情和附件面板 rich=$rich cached=$cached', (
        tester,
      ) async {
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.resetViewPadding);
        final controller = TextEditingController();
        final focus = FocusNode();
        await _pump(
          tester,
          Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 640,
              height: 700,
              child: rich
                  ? RichComposerEditor(
                      controller: controller,
                      focusNode: focus,
                    )
                  : MarkdownEditor(
                      controller: controller,
                      focusNode: focus,
                    ),
            ),
          ),
          width: 1200,
          height: 800,
          cachedKeyboardHeight: cached ? 24 : null,
        );
        await tester.pump(const Duration(milliseconds: 300));
        focus.requestFocus();
        await tester.pump();
        if (!cached) {
          // 浮动/外接键盘可能仅回报底部栏高度，也会被插件缓存。
          ChatBottomContainerListenerManager().flutterApi.keyboardHeight(48);
          await tester.pump();
        }
        final formats = find.byKey(const ValueKey('composer-format-row'));
        final emojiToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.emoji_tab),
        );
        await tester.tap(emojiToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final panel = find.byType(EmojiStickerPanel);
        expect(panel, findsOneWidget);
        expect(tester.getSize(panel).height, 280);
        expect(tester.getRect(panel).bottom, lessThanOrEqualTo(800));
        expect(tester.takeException(), isNull);

        // 返回浮动/外接键盘时不能继续占住兜底面板的 280 高度。
        final keyboardToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.topicDetail_quickReplyKeyboard),
        );
        await tester.tap(keyboardToggle);
        await tester.pump();
        ChatBottomContainerListenerManager().flutterApi.keyboardHeight(48);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(panel, findsNothing);
        expect(
          tester.getSize(
            find.byKey(const ValueKey('composer-keyboard-space')),
          ).height,
          0,
        );
        await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        final attachment = find.byKey(
          ValueKey(
            rich
                ? 'composer-tool-insert:file attachment'
                : 'composer-tool-attachment',
          ),
        );
        await tester.scrollUntilVisible(
          attachment,
          120,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('composer-tools-panel')),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pump();
        expect(attachment.hitTestable(), findsOneWidget);
        expect(tester.getRect(attachment).bottom, lessThanOrEqualTo(776));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        focus.dispose();
      });
    }

    testWidgets('键盘终态通知不抢跑位置，普通开合逐帧同步浮岛 rich=$rich', (tester) async {
      tester.view.viewPadding = const FakeViewPadding(bottom: 20);
      addTearDown(tester.view.resetViewPadding);
      final controller = TextEditingController(text: rich ? '' : '保留当前段落');
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller, focusNode: focus)
            : MarkdownEditor(controller: controller, focusNode: focus),
      );
      await tester.pump(const Duration(milliseconds: 300));
      if (rich) {
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state
            .insertText('保留当前段落');
        await tester.pump();
      }
      focus.requestFocus();
      await tester.pump();
      final space = find.byKey(const ValueKey('composer-keyboard-space'));
      final surface = find.byKey(const ValueKey('composer-island-surface'));
      final initial = tester.getRect(surface);
      final canvas = find.byKey(const ValueKey('composer-writing-canvas'));
      expect(tester.getRect(canvas).bottom, 760);
      expect(initial.bottom, 760 - 20 - kComposerIslandBottomGap);
      expect(tester.getSize(space).height, 0);

      // Android 的终态通知可以早于原生动画第一帧，不能拿它直接占位。
      ChatBottomContainerListenerManager().flutterApi.keyboardHeight(300);
      await tester.pump();
      expect(tester.getRect(surface), initial);
      for (final height in [20.0, 40.0, 60.0, 100.0, 160.0, 240.0, 300.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getSize(space).height, height);
        final expectedGap = height > 20.0 ? 0.0 : kComposerIslandBottomGap;
        expect(
          tester.getRect(surface).bottom,
          closeTo(760 - height - expectedGap, .1),
        );
        expect(tester.getSize(surface).height, initial.height);
      }
      final open = tester.getRect(surface);
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(surface), open, reason: '键盘到位后不能再补播另一段收放');

      ChatBottomContainerListenerManager().flutterApi.keyboardHeight(0);
      await tester.pump();
      expect(tester.getRect(surface), open, reason: '关闭通知不能提前清空仍在移动的键盘占位');
      for (final height in [240.0, 160.0, 100.0, 60.0, 40.0, 20.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
        final reserved = height < 20 ? 20.0 : height;
        expect(tester.getSize(space).height, height);
        final expectedGap = height > 20.0 ? 0.0 : kComposerIslandBottomGap;
        expect(
          tester.getRect(surface).bottom,
          closeTo(760 - reserved - expectedGap, .1),
        );
        expect(tester.getSize(surface).height, initial.height);
      }
      expect(tester.getRect(surface), initial);
      expect(find.byKey(const ValueKey('composer-format-row')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(surface), initial);
      expect(focus.hasFocus, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });

    testWidgets('表情与键盘往返及关闭后工具栏始终可用 rich=$rich', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      final sourceKey = GlobalKey<MarkdownEditorState>();
      final richKey = GlobalKey<RichComposerEditorState>();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(
                key: richKey,
                controller: controller,
                focusNode: focus,
              )
            : MarkdownEditor(
                key: sourceKey,
                controller: controller,
                focusNode: focus,
              ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      focus.requestFocus();
      await tester.pump();

      Future<void> keyboardHeight(double height) async {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        ChatBottomContainerListenerManager().flutterApi.keyboardHeight(height);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      final formats = find.byKey(const ValueKey('composer-format-row'));
      final emojiToggle = find.descendant(
        of: formats,
        matching: find.byTooltip(S.current.emoji_tab),
      );
      final keyboardToggle = find.descendant(
        of: formats,
        matching: find.byTooltip(S.current.topicDetail_quickReplyKeyboard),
      );
      expect(formats, findsOneWidget, reason: '没有软键盘也能使用格式工具');
      await keyboardHeight(260);
      final toolbarBottom = tester.getRect(formats).bottom;
      await tester.tap(emojiToggle);
      await tester.pump();
      expect(formats, findsOneWidget);
      await keyboardHeight(0);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(EmojiStickerPanel), findsOneWidget);
      expect(formats, findsOneWidget);
      expect(_keyboardIcon, findsOneWidget);
      expect(tester.getRect(formats).bottom, closeTo(toolbarBottom, .1));

      await tester.tap(keyboardToggle);
      await tester.pump();
      expect(formats, findsOneWidget, reason: '原生键盘高度回报前不能闪退');
      await tester.pump(const Duration(milliseconds: 160));
      expect(formats, findsOneWidget);
      for (final height in [25.0, 110.0, 220.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getRect(formats).bottom,
          closeTo(toolbarBottom, .1),
          reason: '表情切回键盘时不追随尚未到位的键盘跳到底部',
        );
      }
      await keyboardHeight(260);
      expect(find.byType(EmojiStickerPanel), findsNothing);
      expect(formats, findsOneWidget);
      expect(focus.hasFocus, isTrue);

      // 新键盘变矮且终态高度回报较晚，等高交接结束后仍须继续跟随真实帧。
      await tester.tap(emojiToggle);
      await tester.pump();
      await keyboardHeight(0);
      await tester.tap(keyboardToggle);
      await tester.pump();
      final keyboardSpace = find.byKey(
        const ValueKey('composer-keyboard-space'),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 220);
      await tester.pump();
      expect(tester.getSize(keyboardSpace).height, 260);
      ChatBottomContainerListenerManager().flutterApi.keyboardHeight(220);
      await tester.pump();
      await tester.pump();
      expect(tester.getSize(keyboardSpace).height, 220);
      tester.view.viewInsets = const FakeViewPadding(bottom: 110);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getSize(keyboardSpace).height, 110);
      await keyboardHeight(0);
      expect(formats, findsOneWidget, reason: '关闭键盘不隐藏编辑工具');

      await keyboardHeight(260);
      await tester.tap(emojiToggle);
      await tester.pump();
      await keyboardHeight(0);
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        find.byKey(const ValueKey('composer-tools-panel')),
        findsOneWidget,
      );
      if (rich) {
        richKey.currentState!.closeEmojiPanel();
      } else {
        sourceKey.currentState!.closeEmojiPanel();
      }
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 170));
      expect(find.byType(EmojiStickerPanel), findsNothing);
      expect(formats, findsOneWidget, reason: '关闭表情面板后保留编辑工具');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });

    testWidgets('工具接替键盘后保留展开，关闭输入后仍能再次展开 rich=$rich', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      final sourceKey = GlobalKey<MarkdownEditorState>();
      final richKey = GlobalKey<RichComposerEditorState>();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(
                key: richKey,
                controller: controller,
                focusNode: focus,
              )
            : MarkdownEditor(
                key: sourceKey,
                controller: controller,
                focusNode: focus,
              ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final island = find.byKey(const ValueKey('composer-workbench'));
      final surface = find.byKey(const ValueKey('composer-island-surface'));
      final grid = find.byKey(const ValueKey('composer-tools-panel'));
      final handle = find.byKey(const ValueKey('composer-tools-handle'));
      final formats = find.byKey(const ValueKey('composer-format-row'));
      final closedHeight = tester.getSize(surface).height;
      expect(handle, findsOneWidget);
      expect(formats, findsOneWidget);
      focus.requestFocus();
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 26);
      ChatBottomContainerListenerManager().flutterApi.keyboardHeight(260);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getSize(surface).height, closedHeight);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(tester.getSize(surface).height, closedHeight);
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(grid, findsOneWidget);
      final expandedTop = tester.getTopLeft(island).dy;
      tester.view.viewInsets = const FakeViewPadding();
      ChatBottomContainerListenerManager().flutterApi.keyboardHeight(0);
      await tester.pump();
      expect(
        tester.getTopLeft(island).dy,
        closeTo(expandedTop, .1),
        reason: '键盘让出的空间由面板向下接住，上沿不跳变',
      );
      expect(grid, findsOneWidget);
      if (rich) {
        richKey.currentState!.closeEmojiPanel();
      } else {
        sourceKey.currentState!.closeEmojiPanel();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(grid, findsNothing);
      expect(formats, findsOneWidget);
      expect(handle, findsOneWidget);
      expect(tester.getSize(surface).height, closedHeight);

      tester.testTextInput.log.clear();
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(grid, findsOneWidget, reason: '关闭输入后仍能打开更多工具');
      expect(tester.getSize(grid).height, greaterThan(200));
      await tester.tap(find.byTooltip(S.current.composer_collapseToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(grid, findsNothing);
      expect(tester.getSize(surface).height, closedHeight);
      expect(
        tester.testTextInput.log.where(
          (call) => call.method == 'TextInput.show',
        ),
        isEmpty,
        reason: '没有底部键盘时，展开和收起工具不主动唤起键盘',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });
  }

  for (final rich in [false, true]) {
    testWidgets('工具态点击正文重新接回键盘 rich=$rich', (tester) async {
      final controller = TextEditingController(text: rich ? '' : '继续编辑');
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(controller: controller, focusNode: focus)
            : MarkdownEditor(controller: controller, focusNode: focus),
      );
      await tester.pump(const Duration(milliseconds: 300));
      if (rich) {
        tester
            .widget<FluxdoEditor>(find.byType(FluxdoEditor))
            .state
            .pastePlainText('继续编辑');
      }
      focus.requestFocus();
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pump();
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('composer-tools-panel')),
        findsOneWidget,
      );
      tester.testTextInput.log.clear();
      await tester.tapAt(const Offset(70, 100));
      await tester.pump();
      expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isTrue,
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('composer-tools-panel')), findsNothing);
      expect(focus.hasFocus, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });
  }

  for (final rich in [false, true]) {
    for (final size in [
      const Size(390, 760),
      const Size(375, 500),
      const Size(600, 320),
    ]) {
      testWidgets('无软键盘占位时可编辑和展开工具 rich=$rich size=$size', (tester) async {
        tester.view.viewPadding = const FakeViewPadding(bottom: 20);
        addTearDown(tester.view.resetViewPadding);
        final compact = size.height < 760;
        final controller = TextEditingController();
        final focus = FocusNode();
        await _pump(
          tester,
          rich
              ? RichComposerEditor(controller: controller, focusNode: focus)
              : MarkdownEditor(
                  controller: controller,
                  focusNode: focus,
                  showPreviewButton: false,
                ),
          width: size.width,
          height: size.height,
          scale: size.width == 375 ? 2 : 1,
          dark: compact,
          disableAnimations: compact,
        );
        await tester.pump(const Duration(milliseconds: 300));
        final formats = find.byKey(const ValueKey('composer-format-row'));
        final cursor = find.byType(CursorSwipeControl);
        final island = find.byKey(const ValueKey('composer-island-surface'));
        final initial = tester.getRect(island);
        expect(formats, findsOneWidget);
        expect(cursor.hitTestable(), findsOneWidget);
        expect(initial.bottom, lessThanOrEqualTo(size.height - 20));

        // 首次输入前就能展开，不依赖一次软键盘高度回报。
        tester.testTextInput.log.clear();
        await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        final grid = find.byKey(const ValueKey('composer-tools-panel'));
        expect(grid, findsOneWidget);
        final boldCell = find.byKey(const ValueKey('composer-tool-bold'));
        await tester.ensureVisible(boldCell);
        await tester.pump();
        expect(boldCell.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(boldCell).bottom,
          lessThanOrEqualTo(tester.getRect(grid).bottom),
        );
        expect(
          tester.getRect(island).top,
          greaterThanOrEqualTo(FluxPageBar.standardHeight),
        );
        await tester.tap(find.byTooltip(S.current.composer_collapseToolbar));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(grid, findsNothing);
        expect(tester.getRect(island), initial);
        expect(
          tester.testTextInput.log.where(
            (call) => call.method == 'TextInput.show',
          ),
          isEmpty,
        );

        focus.requestFocus();
        await tester.pump();
        if (rich) {
          final editor = tester
              .widget<FluxdoEditor>(find.byType(FluxdoEditor))
              .state;
          editor.pastePlainText('外接键盘输入');
          editor.selectAll();
        } else {
          await tester.enterText(find.byType(EditableText), '浮动键盘输入');
          controller.selection = TextSelection(
            baseOffset: 0,
            extentOffset: controller.text.length,
          );
        }
        await tester.pump();
        expect(tester.view.viewInsets.bottom, 0);
        await tester.tap(find.byTooltip(S.current.toolPanel_bold));
        await tester.pump();
        final text = rich
            ? docToMarkdown(
                tester
                    .widget<FluxdoEditor>(find.byType(FluxdoEditor))
                    .state
                    .blocks,
              )
            : controller.text;
        expect(text, contains(rich ? '**外接键盘输入**' : '**浮动键盘输入**'));
        if (rich) {
          final bold = tester.widget<FluxIconButton>(
            find.byWidgetPredicate(
              (w) => w is FluxIconButton && w.label == S.current.toolPanel_bold,
            ),
          );
          expect(bold.selected, isTrue, reason: '选中态来自实际编辑器格式状态');
        }
        expect(focus.hasFocus, isTrue);
        expect(formats, findsOneWidget);
        expect(cursor.hitTestable(), findsOneWidget);
        expect(tester.getRect(island), initial);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        focus.dispose();
      });
    }
  }

  for (final desktop in [false, true]) {
    testWidgets('源码点击文末留白另起一行，不续列表、不替换选区、不重复加行 desktop=$desktop', (tester) async {
      const raw = '- [ ] 待办';
      final controller = TextEditingController(text: raw);
      final focus = FocusNode();
      await _pump(
        tester,
        MarkdownEditor(
          controller: controller,
          focusNode: focus,
          showPreviewButton: false,
        ),
        desktop: desktop,
        width: desktop ? 1000 : 390,
      );
      focus.requestFocus();
      controller.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final blank = tester.getBottomLeft(find.byType(EditableText)) +
          const Offset(40, 180);
      final kind = desktop ? PointerDeviceKind.mouse : PointerDeviceKind.touch;
      await tester.tapAt(blank, kind: kind);
      await tester.pump();
      expect(controller.text, '$raw\n');
      expect(focus.hasFocus, isTrue);
      expect(controller.selection, TextSelection.collapsed(offset: raw.length + 1));
      await tester.tapAt(blank, kind: kind);
      await tester.pump(const Duration(milliseconds: 600));
      expect(controller.text, '$raw\n');
      tester.widget<EditableText>(find.byType(EditableText)).undoController!.undo();
      await tester.pump();
      expect(controller.text, raw);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      focus.dispose();
    });

    testWidgets('富文本 AI 内容分级选择保留原选区 desktop=$desktop', (tester) async {
      final controller = TextEditingController();
      await _pump(
        tester,
        ProviderScope(
          overrides: [currentUserProvider.overrideWith(_NoCurrentUser.new)],
          child: RichComposerEditor(controller: controller),
        ),
        desktop: desktop,
        width: desktop ? 1000 : 390,
      );
      await tester.pumpAndSettle();
      final settings = PreloadedDataService().siteSettingsSync!;
      final previousDetails = settings['details_enabled'];
      settings['details_enabled'] = desktop;
      addTearDown(() => settings['details_enabled'] = previousDetails);
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.pastePlainText('before selected after');
      final blockId = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: 7),
          extent: EditorPosition(blockId: blockId, offset: 15),
        ),
      );
      final before = docToMarkdown(editor.blocks);
      await tester.pump();
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pumpAndSettle();
      final ai = find.byKey(
        const ValueKey('composer-tool-$kRichAiContentToolId'),
      );
      await tester.scrollUntilVisible(
        ai,
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('composer-tools-panel')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text(S.current.editor_aiCode), findsNothing);
      expect(find.text(S.current.editor_aiQuote), findsNothing);
      await tester.tap(ai);
      await tester.pumpAndSettle();
      expect(find.text(S.current.editor_aiCode), findsOneWidget);
      expect(find.text(S.current.editor_aiQuote), findsOneWidget);
      expect(
        find.text(S.current.editor_aiDetails),
        desktop ? findsOneWidget : findsNothing,
      );
      expect(docToMarkdown(editor.blocks), before);
      await tester.tap(find.byType(AppBackButton));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        ai,
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('composer-tools-panel')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(ai, findsOneWidget);
      expect(find.text(S.current.editor_aiQuote), findsNothing);
      await tester.tap(ai);
      await tester.pumpAndSettle();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 0)),
      );
      await tester.tap(find.text(S.current.editor_aiQuote));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 30 && !docToMarkdown(editor.blocks).contains('[!AI]');
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('composer-tools-panel')), findsNothing);
      expect(docToMarkdown(editor.blocks), contains('> [!AI]\n> selected'));
      expect(docToMarkdown(editor.blocks), contains('before'));
      expect(docToMarkdown(editor.blocks), contains('after'));
      editor.undo();
      await tester.pump();
      expect(docToMarkdown(editor.blocks), before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('富文本 AI 内容兼容旧固定记录并支持菜单与搜索 desktop=$desktop', (tester) async {
      final key = GlobalKey<RichComposerEditorState>();
      final controller = TextEditingController();
      await _pump(
        tester,
        ProviderScope(
          overrides: [currentUserProvider.overrideWith(_NoCurrentUser.new)],
          child: RichComposerEditor(key: key, controller: controller),
        ),
        desktop: desktop,
        width: desktop ? 1000 : 390,
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(RichComposerEditor)),
      );
      await container.read(preferencesProvider.notifier).setRichToolbarTools([
        'bold',
        for (final block in AiContentBlock.values) 'insert:ai ${block.name}',
      ]);
      await tester.pumpAndSettle();
      final ai = find.byTooltip(S.current.editor_aiContent);
      expect(ai, findsOneWidget);
      expect(find.byTooltip(S.current.editor_aiCode), findsNothing);
      expect(find.byTooltip(S.current.editor_aiQuote), findsNothing);
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.pastePlainText('selected');
      final blockId = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: 0),
          extent: EditorPosition(blockId: blockId, offset: 8),
        ),
      );
      final before = docToMarkdown(editor.blocks);
      await tester.pump();
      await tester.tap(ai);
      await tester.pumpAndSettle();
      expect(find.text(S.current.editor_aiCode), findsOneWidget);
      await tester.tap(find.text(S.current.editor_aiQuote));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 30 && !docToMarkdown(editor.blocks).contains('[!AI]');
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(docToMarkdown(editor.blocks), contains('> [!AI]\n> selected'));
      editor.undo();
      await tester.pump();
      expect(docToMarkdown(editor.blocks), before);

      unawaited(key.currentState!.showQuickPanel());
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('composer-tools-search')),
        'ai quote',
      );
      await tester.pumpAndSettle();
      expect(find.text(S.current.editor_aiQuote), findsOneWidget);
      expect(find.byType(FluxListRow), findsOneWidget);
      await tester.tap(find.text(S.current.editor_aiQuote));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 30 && !docToMarkdown(editor.blocks).contains('[!AI]');
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(docToMarkdown(editor.blocks), contains('> [!AI]\n> selected'));

      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.toolPanel_customize));
      await tester.pump();
      final aiCell = find.byKey(
        const ValueKey('composer-tool-$kRichAiContentToolId'),
      );
      await tester.tap(aiCell);
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('pref_rich_toolbar_tools'), ['bold']);
      await tester.tap(aiCell);
      await tester.pump();
      expect(prefs.getStringList('pref_rich_toolbar_tools'), [
        'bold',
        kRichAiContentToolId,
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  }

  testWidgets('富文本扩展动作直接列出插入块，不再叠加菜单', (tester) async {
    final controller = TextEditingController();
    await _pump(
      tester,
      RichComposerEditor(controller: controller, onSwitchToSource: () {}),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
    final before = docToMarkdown(editor.blocks);
    await tester.runAsync(() => DiscourseCookService().ensureInitialized());
    await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pump();
    expect(find.text(S.current.toolbar_moreTools), findsNothing);
    expect(find.byKey(const ValueKey('composer-tools-search')), findsNothing);
    final table = find.byKey(const ValueKey('composer-tool-insert:table'));
    await tester.scrollUntilVisible(
      table,
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('composer-tools-panel')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(table);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump(const Duration(milliseconds: 400));
    for (
      var i = 0;
      i < 30 && !docToMarkdown(editor.blocks).contains('|');
      i++
    ) {
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('composer-tools-panel')), findsNothing);
    expect(docToMarkdown(editor.blocks), contains('|'));
    editor.undo();
    await tester.pump();
    expect(docToMarkdown(editor.blocks), before);
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView).first)
        .controller!;
    expect(scroll.position.maxScrollExtent, closeTo(0, .01));
    editor.pastePlainText(List.generate(80, (i) => '长正文第 $i 段').join('\n\n'));
    await tester.pump();
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    editor.undo();
    await tester.pump();
    expect(scroll.position.maxScrollExtent, closeTo(0, .01));

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
  testWidgets('光标点按入口按字素移动，不拆开 emoji', (tester) async {
    final controller = TextEditingController(text: 'a😀b');
    final focus = FocusNode();
    await _pump(
      tester,
      MarkdownEditor(
        controller: controller,
        focusNode: focus,
        showPreviewButton: false,
      ),
    );
    focus.requestFocus();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('cursor-swipe-knob')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(S.current.composer_cursorLeft));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.selection.extentOffset, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    focus.dispose();
  });

  testWidgets('分类和标签恢复独立弹框，并保持正文选区', (tester) async {
    final controller = TextEditingController(text: 'abcdef');
    final focus = FocusNode();
    final categories = [
      Category.fromJson({
        'id': 1,
        'name': '开发',
        'color': '315fe7',
        'permission': 1,
      }),
      Category.fromJson({
        'id': 2,
        'name': '日常',
        'color': '315fe7',
        'permission': 1,
      }),
    ];
    Category? selected;
    await _pump(
      tester,
      MarkdownEditor(
        controller: controller,
        focusNode: focus,
        showPreviewButton: false,
        metaBar: ComposerMetaBar(
          category: categories.first,
          categories: categories,
          onCategorySelected: (value) => selected = value,
          selectedTags: const [],
          allTags: const [],
          onTagsChanged: (_) {},
        ),
      ),
    );
    focus.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    await tester.tap(find.text('开发'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ComposerWorkbench), findsOneWidget);
    expect(find.byType(FluxBottomSheet), findsOneWidget);
    await tester.tap(find.text('日常'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selected?.id, 2);
    expect(controller.selection.extentOffset, 3);
    final service = DiscourseService();
    final mock = InterceptorsWrapper(
      onRequest: (options, handler) => handler.resolve(
        Response(requestOptions: options, data: {'results': <Object>[]}),
      ),
    );
    service.dio.interceptors.insert(0, mock);
    addTearDown(() => service.dio.interceptors.remove(mock));
    await tester.tap(find.text(S.current.topic_addTags));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(FluxBottomSheet), findsOneWidget);
    expect(find.byType(TagSelectionSheet), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ComposerWorkbench),
        matching: find.byType(TagSelectionSheet),
      ),
      findsNothing,
    );
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.selection.extentOffset, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    focus.dispose();
  });
  for (final width in [390.0, 1000.0]) {
    for (final rich in [false, true]) {
      testWidgets(
        '真实 PC ${width.toInt()} 宽 ${rich ? "富文本" : "源码"}：属性在文档头部，光标手势不占桌面栏',
        (tester) async {
          final controller = TextEditingController();
          final category = Category.fromJson({
            'id': 1,
            'name': '开发',
            'color': '315fe7',
            'permission': 1,
          });
          final meta = ComposerMetaBar(
            category: category,
            categories: [category],
            onCategorySelected: (_) {},
            selectedTags: const ['flutter', 'design'],
            allTags: const ['flutter', 'design'],
            onTagsChanged: (_) {},
          );
          final header = Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Text('分享最近的开发体验', style: const TextStyle(fontSize: 24)),
          );
          await _pump(
            tester,
            rich
                ? RichComposerEditor(
                    controller: controller,
                    header: header,
                    metaBar: meta,
                    onSwitchToSource: () {},
                  )
                : MarkdownEditor(
                    controller: controller,
                    header: header,
                    metaBar: meta,
                    onSwitchToRich: () {},
                    showPreviewButton: false,
                  ),
            width: width,
            desktop: true,
            dark: true,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(PlatformUtils.isDesktop, isTrue);
          expect(find.byType(ContentActionsButton), findsOneWidget);
          expect(find.byType(CursorSwipeControl), findsNothing);
          expect(
            find.byKey(const ValueKey('composer-context-row')),
            findsNothing,
          );
          final attributes = find.byKey(
            const ValueKey('composer-document-metadata'),
          );
          expect(attributes, findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(ComposerIsland),
              matching: find.byType(ComposerMetaBar),
            ),
            findsNothing,
          );
          expect(
            tester.getRect(attributes).bottom,
            lessThan(tester.getRect(find.byType(ComposerIsland)).top),
          );
          expect(
            find.descendant(
              of: find.byType(ComposerIsland),
              matching: find.byType(FluxBlurSurface),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));
          controller.dispose();
        },
      );
    }
  }

  for (final rich in [false, true]) {
    for (final size in [const Size(390, 844), const Size(360, 520)]) {
      testWidgets('手机顶底栏同步阅读显隐，输入与零占位键盘保持显示 rich=$rich size=$size', (
        tester,
      ) async {
        final text = TextEditingController();
        final focus = FocusNode();
        final chrome = ComposerChromeController();
        await _pump(
          tester,
          ComposerChromeScope(
            controller: chrome,
            child: Column(
              children: [
                const ComposerChromeVisibility(
                  top: true,
                  child: SizedBox(height: 36, child: Text('TOP BAR')),
                ),
                Expanded(
                  child: rich
                      ? RichComposerEditor(controller: text, focusNode: focus)
                      : MarkdownEditor(controller: text, focusNode: focus),
                ),
              ],
            ),
          ),
          width: size.width,
          height: size.height,
        );
        await tester.pump(const Duration(milliseconds: 800));
        final raw = List.generate(50, (i) => '正文段落 $i').join('\n\n');
        final core = rich
            ? tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state
            : null;
        if (rich) {
          core!.pastePlainText(raw);
        } else {
          text.text = raw;
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final scroll = tester
            .widget<CustomScrollView>(find.byType(CustomScrollView).first)
            .controller!;
        Future<void> readDown() async {
          scroll.jumpTo(scroll.position.maxScrollExtent / 2);
          await tester.pump();
          final rect = tester.getRect(find.byType(CustomScrollView).first);
          await tester.dragFrom(
            rect.topLeft + const Offset(10, 90),
            const Offset(0, -75),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        await readDown();
        expect(chrome.hidden, isTrue);
        expect(find.text('TOP BAR').hitTestable(), findsNothing);
        expect(
          find.byTooltip(S.current.toolPanel_bold).hitTestable(),
          findsNothing,
        );
        tester.view.viewInsets = const FakeViewPadding(bottom: 180);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        await readDown();
        expect(chrome.hidden, isFalse);
        expect(find.text('TOP BAR').hitTestable(), findsOneWidget);
        expect(
          find.byTooltip(S.current.toolPanel_bold).hitTestable(),
          findsOneWidget,
        );
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        focus.requestFocus();
        await tester.pump();
        if (rich) {
          final block = core!.textBlockById(core.selection!.extent.blockId)!;
          tester.testTextInput.updateEditingValue(
            TextEditingValue(
              text: ' ${block.content.text}x',
              selection: TextSelection.collapsed(
                offset: block.content.length + 2,
              ),
            ),
          );
        } else {
          tester.testTextInput.updateEditingValue(
            TextEditingValue(
              text: '${text.text}x',
              selection: TextSelection.collapsed(offset: text.text.length + 1),
            ),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await readDown();
        expect(chrome.hidden, isFalse, reason: '浮动/外接键盘输入无底部占位也不能隐藏');
        ChatBottomContainerListenerManager().flutterApi.keyboardHeight(0);
        await tester.pump();
        await readDown();
        expect(chrome.hidden, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        text.dispose();
        focus.dispose();
        chrome.dispose();
      });
    }
  }

  for (final rich in [false, true]) {
    testWidgets('手机表情与展开工具面板锁定顶底栏，关闭后恢复阅读隐藏 rich=$rich', (tester) async {
      final text = TextEditingController();
      final chrome = ComposerChromeController();
      final source = GlobalKey<MarkdownEditorState>();
      final rendered = GlobalKey<RichComposerEditorState>();
      await _pump(
        tester,
        ComposerChromeScope(
          controller: chrome,
          child: rich
              ? RichComposerEditor(key: rendered, controller: text)
              : MarkdownEditor(key: source, controller: text),
        ),
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('composer-format-row')),
          matching: find.byTooltip(S.current.emoji_tab),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      chrome.hide();
      expect(chrome.hidden, isFalse);
      if (rich) {
        rendered.currentState!.closeEmojiPanel();
      } else {
        source.currentState!.closeEmojiPanel();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      chrome.hide();
      expect(chrome.hidden, isTrue);
      chrome.reveal();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      chrome.hide();
      expect(chrome.hidden, isFalse);
      await tester.tap(find.byTooltip(S.current.composer_collapseToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      chrome.hide();
      expect(chrome.hidden, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      text.dispose();
      chrome.dispose();
    });
  }

  for (final change in ['keyboard-open', 'keyboard-close', 'resize']) {
    testWidgets('富文本阅读上文时布局变化不追到文末 $change', (tester) async {
      final controller = TextEditingController();
      await _pump(
        tester,
        RichComposerEditor(controller: controller),
        desktop: change == 'resize',
        width: 600,
      );
      await tester.pump(const Duration(milliseconds: 800));
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      editor.state.pastePlainText(
        List.generate(60, (i) => '上文阅读段落 $i').join('\n\n'),
      );
      if (change == 'keyboard-close') {
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView).first)
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(scroll.offset, greaterThan(500));
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final selection = editor.state.selection;
      if (change == 'resize') {
        tester.view.physicalSize = const Size(600, 540);
      } else {
        tester.view.viewInsets = FakeViewPadding(
          bottom: change == 'keyboard-open' ? 300 : 0,
        );
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(editor.state.selection, selection);
      expect(scroll.offset, closeTo(0, 1), reason: '只变布局不能回到屏幕外的旧光标');
      editor.state.insertText('继续');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(scroll.offset, greaterThan(500));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  }

  testWidgets('富文本正在编辑时键盘连续升起，光标仍保持在浮岛上方', (tester) async {
    final controller = TextEditingController();
    await _pump(tester, RichComposerEditor(controller: controller));
    await tester.pump(const Duration(milliseconds: 800));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
    editor.state.pastePlainText(List.filled(50, '正文测试，检查浮岛避让。').join('\n\n'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    for (final inset in [50.0, 140.0, 240.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final caret = tester
        .widget<EditorCaret>(find.byType(EditorCaret))
        .caretRect!;
    final bottom =
        tester.getTopLeft(find.byType(FluxdoEditor)).dy + caret.bottom;
    final toolbar = tester.getRect(
      find.byKey(const ValueKey('composer-island-surface')),
    );
    expect(bottom, lessThan(toolbar.top));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('源码最后一行与光标可以滚到浮岛上方', (tester) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    await _pump(
      tester,
      MarkdownEditor(
        controller: controller,
        focusNode: focus,
        expands: true,
        showPreviewButton: false,
      ),
    );
    focus.requestFocus();
    await tester.pump();
    controller.value = TextEditingValue(
      text: List.filled(50, '正文测试，检查浮岛避让。').join('\n'),
      selection: TextSelection.collapsed(
        offset: List.filled(50, '正文测试，检查浮岛避让。').join('\n').length,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final editable = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    final rect = editable.getLocalRectForCaret(controller.selection.extent);
    final bottom = editable.localToGlobal(rect.bottomLeft).dy;
    final islandTop = tester
        .getRect(find.byKey(const ValueKey('composer-island-surface')))
        .top;
    expect(bottom, lessThan(islandTop));
    // 改变可用高度（窗口收窄、键盘出现）后仍需避让同一个浮岛。
    tester.view.physicalSize = const Size(390, 540);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final resizedCaret = editable.getLocalRectForCaret(
      controller.selection.extent,
    );
    expect(
      editable.localToGlobal(resizedCaret.bottomLeft).dy,
      lessThan(
        tester
            .getRect(find.byKey(const ValueKey('composer-island-surface')))
            .top,
      ),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    focus.dispose();
  });

  for (final rich in [false, true]) {
    testWidgets('表情与键盘互切全程保持贴底等高零抖动，快切与键盘变矮均不摔底不锁死 rich=$rich', (
      tester,
    ) async {
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.resetViewPadding);
      final controller = TextEditingController();
      final focus = FocusNode();
      await _pump(
        tester,
        rich
            ? RichComposerEditor(
                controller: controller,
                focusNode: focus,
                emojiPanelHeight: 350,
              )
            : MarkdownEditor(
                controller: controller,
                focusNode: focus,
                emojiPanelHeight: 350,
              ),
        width: 400,
        height: 840,
        // 刻意写入与当前真实键盘不一致的过时缓存高度，验证以当前真实 viewInsets 为准。
        cachedKeyboardHeight: 260,
      );
      await tester.pump(const Duration(milliseconds: 300));
      focus.requestFocus();
      tester.view.viewInsets = const FakeViewPadding(bottom: 305);
      await tester.pump();
      await tester.pump();

      final islandFinder = find.byKey(const ValueKey('composer-island-surface'));
      final spaceFinder = find.byKey(const ValueKey('composer-keyboard-space'));
      final baselineIsland = tester.getRect(islandFinder);
      expect(baselineIsland.left, 0);
      expect(baselineIsland.right, 400);
      expect(baselineIsland.bottom, closeTo(840 - 305, 0.5));

      final formats = find.byKey(const ValueKey('composer-format-row'));
      final emojiToggle = find.descendant(
        of: formats,
        matching: find.byTooltip(S.current.emoji_tab),
      );
      final keyboardToggle = find.descendant(
        of: formats,
        matching: _keyboardIcon,
      );

      // 1. 键盘(305) → 表情：面板严格取当前真实 305dp，收键盘逐帧不跳高不缩窄。
      await tester.tap(emojiToggle);
      await tester.pump();
      await tester.pump();
      expect(find.byType(EmojiStickerPanel), findsOneWidget);
      for (final h in [220.0, 100.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: h);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getRect(islandFinder), baselineIsland);
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));
      }

      // 2. 表情 → 键盘：键盘未弹出前(viewInsets=0)及升起途中，工具岛持续保持全宽贴底，
      // 绝不跳回圆角悬浮胶囊或上跳 10dp。
      await tester.tap(keyboardToggle);
      await tester.pump();
      expect(tester.getRect(islandFinder), baselineIsland);
      expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));
      for (final h in [0.0, 80.0, 200.0, 305.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: h);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getRect(islandFinder), baselineIsland);
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));
      }

      // 3. 快速连切（键盘下降途中 viewInsets=150 立刻切回键盘）：仍锁住 305dp 不摔底。
      await tester.tap(emojiToggle);
      await tester.pump();
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 150);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(keyboardToggle);
      await tester.pump();
      expect(tester.getRect(islandFinder), baselineIsland);
      expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));

      // 4. 若后续实际软键盘变矮（只弹到 260），900ms 超时兜底应平滑释放不锁死在 305。
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 950));
      expect(tester.getSize(spaceFinder).height, closeTo(260, 0.5));
      expect(tester.getRect(islandFinder).bottom, closeTo(840 - 260, 0.5));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      controller.dispose();
      focus.dispose();
    });

    testWidgets(
      '工具抽屉/表情/键盘穿插快切不叠加：收起途中切表情再 reopen 及锁高期展工具均不双倍占高 rich=$rich',
      (tester) async {
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.resetViewPadding);
        final controller = TextEditingController();
        final focus = FocusNode();
        await _pump(
          tester,
          rich
              ? RichComposerEditor(
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                )
              : MarkdownEditor(
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                ),
          width: 400,
          height: 840,
        );
        await tester.pump(const Duration(milliseconds: 300));
        focus.requestFocus();
        tester.view.viewInsets = const FakeViewPadding(bottom: 305);
        await tester.pump();
        await tester.pump();

        final appBarBottom = tester.getRect(find.byType(FluxPageBar)).bottom;
        final islandFinder = find.byKey(const ValueKey('composer-island-surface'));
        final spaceFinder = find.byKey(const ValueKey('composer-keyboard-space'));
        final handleFinder = find.byKey(const ValueKey('composer-tools-handle'));
        final formats = find.byKey(const ValueKey('composer-format-row'));
        final expandToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.composer_expandToolbar),
        );
        final emojiToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.emoji_tab),
        );
        final keyboardToggle = find.descendant(
          of: formats,
          matching: _keyboardIcon,
        );

        // 1. 键盘 → 展开工具抽屉（键盘退下）
        await tester.tap(expandToggle);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('composer-tools-panel')), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, 0);

        // 2a. 工具抽屉 → 点表情 → 60ms 收起途中点格式栏展开按钮 reopen：
        //     必须关闭刚刚打开的表情面板，绝不能同时显示表情面板与工具抽屉！
        await tester.tap(emojiToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(expandToggle);
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsNothing);
        expect(find.byKey(const ValueKey('composer-tools-panel')), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, 0);
        expect(tester.getRect(islandFinder).top, greaterThan(appBarBottom + 40));

        // 2b. 工具抽屉 → 点表情 → 60ms 收起途中点顶部横杠反向展开：
        //     同样必须关闭表情面板并清空底部占位！
        await tester.tap(emojiToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(handleFinder);
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsNothing);
        expect(find.byKey(const ValueKey('composer-tools-panel')), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, 0);
        expect(tester.getRect(islandFinder).top, greaterThan(appBarBottom + 40));

        // 2c. 工具抽屉 → 点表情 → 60ms 收起途中按住顶部横杠反向上拖超过阈值松手：
        //     同样必须关闭表情面板并清空底部占位！
        await tester.tap(emojiToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final reopenDrag = await tester.startGesture(
          tester.getCenter(handleFinder),
        );
        await reopenDrag.moveBy(const Offset(0, -24));
        await tester.pump();
        await reopenDrag.moveBy(const Offset(0, -30));
        await tester.pump();
        await reopenDrag.moveBy(const Offset(0, -40));
        await tester.pump();
        await reopenDrag.up();
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsNothing);
        expect(find.byKey(const ValueKey('composer-tools-panel')), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, 0);
        expect(tester.getRect(islandFinder).top, greaterThan(appBarBottom + 40));

        // 3. 表情(锁高 305) → 点键盘进入返键盘期 → 键盘半程升到 220dp 时反悔再点表情：
        //    必须复用既有 305dp 锁高，逐帧零下跳！
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));

        await tester.tap(keyboardToggle);
        await tester.pump();
        await tester.pump();
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));

        tester.view.viewInsets = const FakeViewPadding(bottom: 220);
        await tester.pump();
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));
        expect(tester.getRect(islandFinder).bottom, closeTo(840 - 305, 0.5));

        await tester.tap(emojiToggle);
        await tester.pump();
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(305, 0.5),
          reason: '键盘半程回升时反向切回表情首帧不得下跳到 220dp',
        );
        expect(tester.getRect(islandFinder).bottom, closeTo(840 - 305, 0.5));
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));
        expect(tester.getRect(islandFinder).bottom, closeTo(840 - 305, 0.5));

        // 4. 表情 → 点键盘进入 900ms 锁高过渡期(viewInsets 仍为 0) → 立刻点展开工具 →
        //    280ms 展开交接中途收到先前请求的迟到键盘首帧(120dp)：
        //    不得撤销刚点的展开，且必须发送 TextInput.hide 压制迟到键盘并清理锁高！
        await tester.tap(keyboardToggle);
        await tester.pump();
        await tester.pump();
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));

        final hideBeforeExpand = tester.testTextInput.log
            .where((c) => c.method == 'TextInput.hide')
            .length;
        await tester.tap(expandToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          tester.testTextInput.log
              .where((c) => c.method == 'TextInput.hide')
              .length,
          greaterThan(hideBeforeExpand),
          reason: '返键盘期直接切工具抽屉应取消在途的 TextInput.show',
        );

        final hideBeforeLateKeyboard = tester.testTextInput.log
            .where((c) => c.method == 'TextInput.hide')
            .length;
        tester.view.viewInsets = const FakeViewPadding(bottom: 120);
        await tester.pump();
        expect(
          tester.testTextInput.log
              .where((c) => c.method == 'TextInput.hide')
              .length,
          greaterThan(hideBeforeLateKeyboard),
          reason: '展开交接中收到迟到键盘首帧应压制键盘而非撤销展开',
        );
        expect(tester.getRect(islandFinder).top, greaterThan(appBarBottom + 40));
        // 系统响应 TextInput.hide 将迟到键盘撤回 0，工具抽屉必须保持展开完成。
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsNothing);
        expect(find.byKey(const ValueKey('composer-tools-panel')), findsOneWidget);
        expect(tester.getSize(spaceFinder).height, 0);
        expect(tester.getRect(islandFinder).top, greaterThan(appBarBottom + 40));

        // 5. 工具抽屉到达稳定展开态后，系统软键盘突然弹起 305dp：
        //    首帧不顶爆 AppBar，随后自动收起工具抽屉回到纯键盘态！
        tester.view.viewInsets = const FakeViewPadding(bottom: 305);
        await tester.pump();
        expect(tester.getRect(islandFinder).top, greaterThan(appBarBottom + 40));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('composer-tools-panel')), findsNothing);
        expect(tester.getSize(spaceFinder).height, closeTo(305, 0.5));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        controller.dispose();
        focus.dispose();
      },
    );

    testWidgets(
      '键盘关闭或切换动画经过 200dp 尾帧不污染稳态高度，表情面板绝不缩矮；真换矮键盘站稳后正常收敛 rich=$rich',
      (tester) async {
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.resetViewPadding);
        final controller = TextEditingController();
        final focus = FocusNode();
        final richKey = GlobalKey<RichComposerEditorState>();
        final sourceKey = GlobalKey<MarkdownEditorState>();
        await _pump(
          tester,
          rich
              ? RichComposerEditor(
                  key: richKey,
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                )
              : MarkdownEditor(
                  key: sourceKey,
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                ),
          width: 400,
          height: 840,
        );
        await tester.pump(const Duration(milliseconds: 300));
        focus.requestFocus();
        // 初始键盘稳态 340dp（还原真机常见键盘高度）
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump();
        await tester.pump();

        final spaceFinder = find.byKey(const ValueKey('composer-keyboard-space'));
        final formats = find.byKey(const ValueKey('composer-format-row'));
        final expandToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.composer_expandToolbar),
        );
        final emojiToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.emoji_tab),
        );

        // 1. 复现录屏：键盘(340) → 展开工具抽屉 → 键盘逐帧下落经过 205dp 归零 → 点表情面板：
        //    表情面板必须维持 340dp，绝不能被 205dp 下落尾帧污染缩矮！
        await tester.tap(expandToggle);
        await tester.pump();
        for (final h in [290.0, 240.0, 205.0, 120.0, 0.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: h);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsOneWidget);
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(340, 0.5),
          reason: '工具抽屉退键盘下落尾帧(205dp)不得污染稳态高度',
        );

        // 2. 切表情时的后台收键盘下落尾帧(205dp)也不得污染：关闭表情后再直接点表情仍维持 340dp。
        if (rich) {
          richKey.currentState!.closeEmojiPanel();
        } else {
          sourceKey.currentState!.closeEmojiPanel();
        }
        await tester.pumpAndSettle();
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(tester.getSize(spaceFinder).height, closeTo(340, 0.5));

        // 3. 键盘直接收起动画(340 → 260 → 204 → 120 → 0)后再点表情，仍维持 340dp。
        if (rich) {
          richKey.currentState!.closeEmojiPanel();
        } else {
          sourceKey.currentState!.closeEmojiPanel();
        }
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump();
        for (final h in [260.0, 204.0, 120.0, 0.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: h);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 220));
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(340, 0.5),
          reason: '普通收起键盘的下落尾帧(204dp)不得污染稳态高度',
        );

        // 4. 键盘下落半程(215dp)瞬间点表情：沿用稳态 340dp 不锁成 215dp。
        if (rich) {
          richKey.currentState!.closeEmojiPanel();
        } else {
          sourceKey.currentState!.closeEmojiPanel();
        }
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: 215);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.tap(emojiToggle);
        await tester.pump();
        await tester.pump();
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(340, 0.5),
          reason: '键盘下落半程 215dp 点表情不得缩到 215dp',
        );
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        expect(tester.getSize(spaceFinder).height, closeTo(340, 0.5));

        // 5. 若用户真的切换成更矮的键盘(260dp)并站稳 220ms，再点表情精准跟随 260dp。
        if (rich) {
          richKey.currentState!.closeEmojiPanel();
        } else {
          sourceKey.currentState!.closeEmojiPanel();
        }
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(260, 0.5),
          reason: '稳定变矮至 260dp 的真实键盘应在稳态确认后同步收敛表情高度',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        controller.dispose();
        focus.dispose();
      },
    );

    testWidgets(
      '首次半程升起点表情不锁低、交互式下拉停在 205dp 超时不断档、展开表情旋转作废旧方向锁高 rich=$rich',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.resetViewPadding);
        final controller = TextEditingController();
        final focus = FocusNode();
        final richKey = GlobalKey<RichComposerEditorState>();
        final sourceKey = GlobalKey<MarkdownEditorState>();
        await _pump(
          tester,
          rich
              ? RichComposerEditor(
                  key: richKey,
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                )
              : MarkdownEditor(
                  key: sourceKey,
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                ),
          width: 400,
          height: 840,
          cachedPortraitKeyboardHeight: 340,
          cachedKeyboardHeight: 220,
          followViewSize: true,
        );
        // 等待 ChatBottomPanelContainer.setup() 从 SharedPreferences 载入竖/横屏缓存高度。
        await tester.pump(const Duration(milliseconds: 300));
        focus.requestFocus();
        await tester.pump();

        final spaceFinder = find.byKey(const ValueKey('composer-keyboard-space'));
        final formats = find.byKey(const ValueKey('composer-format-row'));
        final handleFinder = find.byKey(const ValueKey('composer-tools-handle'));
        final emojiToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.emoji_tab),
        );

        // 1. 首次升起半程点表情：插件竖屏缓存为 340dp，首次仅收到 215dp 半程帧时点表情，
        //    不得把未确认的 215dp 锁成表情高度，必须沿用 340dp！
        tester.view.viewInsets = const FakeViewPadding(bottom: 215);
        await tester.pump();
        await tester.tap(emojiToggle);
        await tester.pump();
        await tester.pump();
        expect(find.byType(EmojiStickerPanel), findsOneWidget);
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(340, 0.5),
          reason: '首次升起半程 215dp 点表情应沿用可信竖屏缓存 340dp',
        );
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();

        // 2. 交互式下滑收键盘在 205dp 停住超过 180ms 再继续收到 0：
        //    冻结稳态采样，绝不把 205dp 写入稳态高度，下次开表情仍维持 340dp！
        if (rich) {
          richKey.currentState!.closeEmojiPanel();
        } else {
          sourceKey.currentState!.closeEmojiPanel();
        }
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump();
        await tester.pump();

        const keyboardChannel = MethodChannel('com.fluxdo/interactive_keyboard');
        var interactiveBegins = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          keyboardChannel,
          (call) async {
            if (call.method == 'begin') {
              interactiveBegins++;
              return {'supported': true, 'height': 340.0};
            }
            if (call.method == 'end') {
              tester.view.viewInsets = const FakeViewPadding();
            }
            return null;
          },
        );
        final dismissDrag = await tester.startGesture(
          tester.getCenter(handleFinder),
        );
        await dismissDrag.moveBy(const Offset(0, 24));
        await tester.pump();
        await dismissDrag.moveBy(const Offset(0, 111));
        tester.view.viewInsets = const FakeViewPadding(bottom: 205);
        await tester.pump();
        expect(interactiveBegins, 1, reason: '必须实际进入交互式收键盘会话');
        // 在 205dp 停住 260ms（超过 180ms 稳态阈值）
        await tester.pump(const Duration(milliseconds: 260));
        await dismissDrag.moveBy(const Offset(0, 120));
        await tester.pump();
        await dismissDrag.up();
        await tester.pumpAndSettle();
        expect(tester.view.viewInsets.bottom, 0);

        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(find.byType(EmojiStickerPanel), findsOneWidget);
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(340, 0.5),
          reason: '交互式收键盘在 205dp 停留超过 180ms 仍不得污染稳态高度',
        );

        // 3. 表情保持展开时从竖屏(400x840)旋转至横屏(840x400)：
        //    必须作废旧竖屏 340dp 锁高，立刻切换为横屏缓存高度 220dp！
        tester.view.physicalSize = const Size(840, 400);
        await tester.pump();
        await tester.pump();
        expect(find.byType(EmojiStickerPanel), findsOneWidget);
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(220, 0.5),
          reason: '展开表情时旋转屏幕必须作废旧竖屏 340dp 锁高并按横屏重算高度',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        controller.dispose();
        focus.dispose();
      },
    );

    testWidgets(
      '零缓存表情切回键盘 900ms 超时路过半程 205dp 不写入稳态，站稳 260dp 后正常收敛 rich=$rich',
      (tester) async {
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.resetViewPadding);
        final controller = TextEditingController();
        final focus = FocusNode();
        final richKey = GlobalKey<RichComposerEditorState>();
        final sourceKey = GlobalKey<MarkdownEditorState>();
        await _pump(
          tester,
          rich
              ? RichComposerEditor(
                  key: richKey,
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                )
              : MarkdownEditor(
                  key: sourceKey,
                  controller: controller,
                  focusNode: focus,
                  emojiPanelHeight: 350,
                ),
          width: 400,
          height: 840,
        );
        await tester.pump(const Duration(milliseconds: 300));
        focus.requestFocus();
        await tester.pump();

        final spaceFinder = find.byKey(const ValueKey('composer-keyboard-space'));
        final formats = find.byKey(const ValueKey('composer-format-row'));
        final emojiToggle = find.descendant(
          of: formats,
          matching: find.byTooltip(S.current.emoji_tab),
        );
        final keyboardToggle = find.descendant(
          of: formats,
          matching: _keyboardIcon,
        );

        // 1. 首次零缓存按默认 350dp 打开表情 → 切回键盘进入 900ms 交接锁。
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(tester.getSize(spaceFinder).height, closeTo(350, 0.5));

        await tester.tap(keyboardToggle);
        await tester.pump();
        await tester.pump();
        expect(tester.getSize(spaceFinder).height, closeTo(350, 0.5));

        // 2. 880ms 时先把 205dp 提交到 MediaQuery；跨过 900ms 超时释放布局锁但不得当场写入稳态，
        //    随后 180ms 内微跳到 206dp（触发普通 didChangeDependencies 采样）再归零仍维持 350dp！
        await tester.pump(const Duration(milliseconds: 880));
        tester.view.viewInsets = const FakeViewPadding(bottom: 205);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(tester.getSize(spaceFinder).height, closeTo(205, 0.5));

        tester.view.viewInsets = const FakeViewPadding(bottom: 206);
        await tester.pump(const Duration(milliseconds: 16));
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 220));
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(350, 0.5),
          reason: '900ms 超时后 205 → 206 → 0dp 不得跳过 180ms 稳态确认写入低值',
        );

        // 3. 再次切回键盘，900ms 超时后键盘稳稳停在 260dp 超过 180ms，再归零点表情正常收敛为 260dp。
        await tester.tap(keyboardToggle);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 880));
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(tester.getSize(spaceFinder).height, closeTo(260, 0.5));
        await tester.pump(const Duration(milliseconds: 220));
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pump();
        await tester.tap(emojiToggle);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(spaceFinder).height,
          closeTo(260, 0.5),
          reason: '超时后站稳 260dp 满 180ms 应正常收敛稳态高度',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        controller.dispose();
        focus.dispose();
      },
    );
  }
}
