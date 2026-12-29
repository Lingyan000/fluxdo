import 'dart:convert';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_adapter.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_onebox_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

class _FixedDocCodec extends SemanticComposerCodec {
  _FixedDocCodec(this.initialDoc);
  final SemanticNode initialDoc;
  int importCalls = 0;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    importCalls++;
    if (importCalls == 1) {
      return ComposerImportResult.success(initialDoc);
    }
    return ComposerImportResult.success(
      SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: raw.isEmpty ? const [] : [SemanticNode('text', text: raw)],
          ),
        ],
      ),
    );
  }
}

Future<void> _pumpHost(
  WidgetTester tester,
  Widget child, {
  bool desktop = false,
  Size size = const Size(390, 760),
  int maxOneboxesPerPost = 20,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);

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

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.runAsync(() async {
    await PreloadedDataService().hydrateFromHtml(
      '<meta id="data-discourse-setup">'
      '<script id="data-preloaded" type="application/json">'
      '${jsonEncode({
        'currentUser': {'id': 1, 'username': 'tester'},
        'siteSettings': {
          'min_post_length': 1,
          'max_post_length': 10000,
          'max_oneboxes_per_post': maxOneboxesPerPost,
        },
        'site': {'categories': [], 'top_tags': []},
      })}'
      '</script>',
    );
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_TestUser.new),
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
            platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
          ),
          home: FluxScaffold(resizeToAvoidBottomInset: false, body: child),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('I12 卡片对象能力：OneboxNode / QuoteCardNode / LazyVideoNode 复制链接与移除预览', () {
    testWidgets('三类预览卡片统一暴露「复制链接」和「移除预览」，且优先调用语义回调 onRemovePreview', (
      tester,
    ) async {
      String? clipboardText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final editor = EditorState(
        blocks: [
          const IslandBlock(
            id: 'ob_1',
            node: OneboxNode(
              id: 'ob_1',
              kind: OneboxKind.github,
              url: 'https://linux.do/t/onebox/1',
              title: 'Onebox 标题',
            ),
          ),
          const IslandBlock(
            id: 'qc_1',
            node: QuoteCardNode(
              id: 'qc_1',
              username: 'alice',
              titleText: '引用话题标题',
              oneboxUrl: 'https://linux.do/t/quote/2',
            ),
          ),
          const IslandBlock(
            id: 'lv_1',
            node: LazyVideoNode(
              id: 'lv_1',
              provider: LazyVideoProvider.youtube,
              videoId: 'abc123',
              title: '演示视频',
              url: 'https://youtu.be/abc123',
            ),
          ),
        ],
      );
      addTearDown(editor.dispose);

      late BuildContext savedContext;
      await _pumpHost(
        tester,
        Builder(
          builder: (context) {
            savedContext = context;
            return const SizedBox.shrink();
          },
        ),
      );

      final removedCalls = <(String, String, String?)>[];
      final controller = ComposerObjectController(
        context: () => savedContext,
        editor: () => editor,
        contentActions: FluxdoEditorContentActions(),
        resumeEditing: () {},
        focusEditor: () {},
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
        onRemovePreview: (blockId, url, title) {
          removedCalls.add((blockId, url, title));
          return true;
        },
      );
      addTearDown(controller.dispose);

      for (final (blockId, expectedUrl, expectedTitle) in const [
        ('ob_1', 'https://linux.do/t/onebox/1', 'Onebox 标题'),
        ('qc_1', 'https://linux.do/t/quote/2', '引用话题标题'),
        ('lv_1', 'https://youtu.be/abc123', '演示视频'),
      ]) {
        final target = EditorBlockTarget(blockId);
        final resolved = resolveEditorObject(editor, target)!;
        final adapter = ComposerObjectAdapter.forObject(resolved);
        expect(adapter.commands, contains(ComposerObjectCommand.copyLink));
        expect(adapter.commands, contains(ComposerObjectCommand.removePreview));

        final sel = controller.presentation(target)!;
        sel.actions.firstWhere((a) => a.label == '复制链接').run!();
        expect(clipboardText, expectedUrl);

        sel.actions.firstWhere((a) => a.label == '移除预览').run!();
        expect(
          removedCalls.last,
          (blockId, expectedUrl, expectedTitle),
        );
      }
      // 消耗复制成功 Toast 的 3 秒自动关闭定时器
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('E15 对象菜单防重入与 _presentBlockPicker 早退不卡死', () {
    testWidgets('showComposerObjectMenu 快速连点只弹出单层菜单，关闭后恢复可再次打开', (
      tester,
    ) async {
      var openChanges = <bool>[];
      final selection = ComposerObjectSelection(
        label: '段落',
        rect: const Rect.fromLTWH(20, 100, 120, 40),
        dismiss: () {},
        after: () {},
        onMenuVisibilityChanged: openChanges.add,
        actions: [
          ComposerObjectAction('测试项', AppIcons.check, () {}),
        ],
      );

      late BuildContext buttonContext;
      await _pumpHost(
        tester,
        Center(
          child: Builder(
            builder: (context) {
              buttonContext = context;
              return const SizedBox(width: 80, height: 40);
            },
          ),
        ),
        desktop: true,
        size: const Size(800, 600),
      );

      // 连续两次同步重入调用，第二路被防重入守卫直接拦截
      final f1 = showComposerObjectMenu(buttonContext, selection);
      final f2 = showComposerObjectMenu(buttonContext, selection);
      await tester.pumpAndSettle();

      expect(find.text('测试项'), findsOneWidget);
      expect(openChanges, [true]);

      Navigator.of(buttonContext).pop();
      await tester.pumpAndSettle();
      await Future.wait([f1, f2]);
      expect(openChanges, [true, false]);

      // 关闭后再次打开仍正常工作
      final f3 = showComposerObjectMenu(buttonContext, selection);
      await tester.pumpAndSettle();
      expect(find.text('测试项'), findsOneWidget);
      Navigator.of(buttonContext).pop();
      await tester.pumpAndSettle();
      await f3;
    });

    testWidgets('_presentBlockPicker 期间会话替换早退后，endContextMenu 幂等释放不卡死对象工具条', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [SemanticNode('text', text: '段落正文')],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _FixedDocCodec(doc),
        ),
        desktop: true,
        size: const Size(800, 600),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final actions = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .contentActions!;
      final blockId = editor.blocks.first.id;

      // 通过对象菜单「切换块类型」进入非 slash 的 _presentBlockPicker（内部调用 beginContextMenu）
      actions.selectObject(EditorBlockTarget(blockId), showMenu: true);
      await tester.pumpAndSettle();
      expect(find.text('切换块类型'), findsOneWidget);
      await tester.tap(find.text('切换块类型'));
      await tester.pumpAndSettle();

      // 弹窗仍打开期间外部触发原地替换文档（使 _isSessionLive 返回 false 触发早退分支）
      final replaceFuture = key.currentState!.replaceDocumentFromRaw('替换后的新段落');
      // 取消块选择器让 await picker.show 返回，命中早退并由 finally 调 endContextMenu 释放 _transient
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await replaceFuture, isTrue);

      // 替换后再次选中新段落并打开菜单：对象工具条与上下文菜单未卡死
      final newEditor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      actions.selectObject(
        EditorBlockTarget(newEditor.blocks.first.id),
        showMenu: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('切换块类型'), findsOneWidget);
      Navigator.of(tester.element(find.text('切换块类型'))).pop();
      await tester.pumpAndSettle();
    });

    testWidgets('跨容器块补全不误吞外层成对标签（P1-33 null 哨兵）', (tester) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'blockquote',
            content: [
              SemanticNode(
                'paragraph',
                content: [SemanticNode('text', text: '[details="外部"]')],
              ),
            ],
          ),
          SemanticNode(
            'paragraph',
            content: [SemanticNode('text', text: '[/details]')],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _FixedDocCodec(doc),
        ),
        desktop: true,
        size: const Size(800, 600),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final secondBlock = editor.blocks[1] as TextBlock;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(
            blockId: secondBlock.id,
            offset: secondBlock.content.length,
          ),
        ),
      );
      await tester.pump();

      // 在顶层段落 `[/details]` 行尾按 Enter：因跨容器有 null 哨兵，绝不吞掉 blockquote 内的 `[details="外部"]`
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(editor.blocks.first, isA<TextBlock>());
      expect((editor.blocks.first as TextBlock).containers, isNotEmpty);
      expect((editor.blocks.first as TextBlock).content.text, '[details="外部"]');
    });
  });

  group('E9 移动端抽屉展开时轻点与滑动正文行为隔离 (P1-25)', () {
    testWidgets('抽屉展开时滑动正文收起抽屉不弹键盘；轻点正文折叠抽屉并恢复编辑', (tester) async {
      final doc = SemanticNode(
        'doc',
        content: [
          for (var i = 0; i < 6; i++)
            SemanticNode(
              'paragraph',
              content: [SemanticNode('text', text: '第 $i 段正文内容用于测试滚动')],
            ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _FixedDocCodec(doc),
        ),
        desktop: false,
        size: const Size(390, 760),
      );

      // 展开工具抽屉
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byTooltip(S.current.composer_collapseToolbar), findsOneWidget);

      tester.testTextInput.log.clear();
      // 1. 在正文区滑动超过 touchSlop → 抽屉 dismiss 但不调用 TextInput.show
      final bodyCenter = tester.getCenter(find.text('第 1 段正文内容用于测试滚动'));
      final drag = await tester.startGesture(bodyCenter);
      await drag.moveBy(const Offset(0, -60));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        tester.testTextInput.log.where((c) => c.method == 'TextInput.show'),
        isEmpty,
      );
      expect(find.byTooltip(S.current.composer_collapseToolbar), findsNothing);

      // 2. 再次展开抽屉后轻点正文 → collapse 并调用 TextInput.show 恢复键盘编辑
      await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byTooltip(S.current.composer_collapseToolbar), findsOneWidget);
      tester.testTextInput.log.clear();

      await tester.tapAt(bodyCenter);
      await tester.pumpAndSettle();
      expect(
        tester.testTextInput.log.where((c) => c.method == 'TextInput.show'),
        isNotEmpty,
      );
      expect(focusNode.hasFocus, isTrue);
    });
  });

  group('I12 端到端闭环：加载预览 ↔ 移除预览转 <url> ↔ 再次加载预览 + 非脏自动展开', () {
    const sampleOneboxHtml =
        '<aside class="onebox allowlistedgeneric" data-onebox-src="https://linux.do/t/demo/100">'
        '<header class="source"><a href="https://linux.do/t/demo/100">linux.do</a></header>'
        '<article class="onebox-body"><h3><a href="https://linux.do/t/demo/100">测试帖子标题</a></h3>'
        '<p>帖子摘要内容</p></article></aside>';

    testWidgets('桌面端完整闭环：加载预览展开 OneboxNode 并文末补段 → 复制链接 & 移除预览转 <url> → 再次加载预览', (
      tester,
    ) async {
      String? clipboardText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'text',
                text: 'https://linux.do/t/demo/100',
                marks: [
                  SemanticMark('link', {
                    'href': 'https://linux.do/t/demo/100',
                    'markup': 'linkify',
                  }),
                ],
              ),
            ],
          ),
        ],
      );
      final fetchCalls = <bool>[];
      final oneboxController = ComposerOneboxController(
        maxOneboxesPerPost: 20,
        fetchOneboxHtml: (url, {refresh = false, categoryId, topicId}) async {
          fetchCalls.add(refresh);
          return sampleOneboxHtml;
        },
        fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
      );
      addTearDown(oneboxController.dispose);

      final controller = TextEditingController(text: 'https://linux.do/t/demo/100');
      final focusNode = FocusNode();
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _FixedDocCodec(doc),
          oneboxController: oneboxController,
        ),
        desktop: true,
        size: const Size(900, 760),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 8)),
      );
      await tester.pump();
      await tester.pump();

      // 1. 点击链接工具栏「加载预览」→ 展开为 OneboxNode，且文末自动补空段
      expect(find.byTooltip('加载预览'), findsOneWidget);
      await tester.tap(find.byTooltip('加载预览'));
      await tester.pumpAndSettle();

      expect(fetchCalls, [true]);
      final oneboxIsland = editor.blocks.whereType<IslandBlock>().single;
      expect(oneboxIsland.node, isA<OneboxNode>());
      expect(editor.blocks.length, 2);
      expect(editor.blocks.last, isA<TextBlock>());
      expect((editor.blocks.last as TextBlock).content.text, isEmpty);

      // 2. 选中 OneboxNode 打开对象菜单 → 复制链接 & 移除预览转为 <url>
      final actions = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .contentActions!;
      actions.selectObject(EditorBlockTarget(oneboxIsland.id), showMenu: true);
      await tester.pumpAndSettle();

      expect(find.text('复制链接'), findsOneWidget);
      await tester.tap(find.text('复制链接'));
      await tester.pumpAndSettle();
      expect(clipboardText, 'https://linux.do/t/demo/100');

      actions.selectObject(EditorBlockTarget(oneboxIsland.id), showMenu: true);
      await tester.pumpAndSettle();
      expect(find.text('移除预览'), findsOneWidget);
      await tester.tap(find.text('移除预览'));
      await tester.pumpAndSettle();

      expect(editor.blocks.whereType<IslandBlock>(), isEmpty);
      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text.trim(), '<https://linux.do/t/demo/100>');

      // 3. 光标重新落入 <url> 尖括号自动链 → 再次出现「加载预览」并可重新展开为 OneboxNode
      final autolinkBlock = editor.blocks.first as TextBlock;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: autolinkBlock.id, offset: 0),
          extent: EditorPosition(blockId: autolinkBlock.id, offset: 1),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byTooltip('加载预览'), findsOneWidget);
      await tester.tap(find.byTooltip('加载预览'));
      await tester.pumpAndSettle();

      expect(fetchCalls, [true, true]);
      expect(editor.blocks.whereType<IslandBlock>().length, 1);
      expect(editor.blocks.whereType<IslandBlock>().single.node, isA<OneboxNode>());
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('裸网址光标离开自动展开不入撤销栈、不标脏草稿；行内预览可移除；失败/超限保原链', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'text',
                text: 'https://linux.do/t/demo/100',
                marks: [
                  SemanticMark('link', {
                    'href': 'https://linux.do/t/demo/100',
                    'markup': 'linkify',
                  }),
                ],
              ),
            ],
          ),
          SemanticNode(
            'paragraph',
            content: [SemanticNode('text', text: '另一段正文')],
          ),
        ],
      );
      var shouldFail = false;
      final oneboxController = ComposerOneboxController(
        maxOneboxesPerPost: 20,
        debounceDuration: const Duration(milliseconds: 20),
        fetchOneboxHtml: (url, {refresh = false, categoryId, topicId}) async {
          if (shouldFail) return null;
          return sampleOneboxHtml;
        },
        fetchInlineOneboxTitles: (urls, {categoryId, topicId}) async => {
          for (final u in urls) u: (title: '行内标题预览', cssClass: null),
        },
      );
      addTearDown(oneboxController.dispose);

      const initialRaw = 'https://linux.do/t/demo/100\n\n另一段正文';
      final controller = TextEditingController(text: initialRaw);
      var draftDirtyNotifications = 0;
      controller.addListener(() {
        if (controller.text != initialRaw) draftDirtyNotifications++;
      });
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _FixedDocCodec(doc),
          oneboxController: oneboxController,
        ),
        desktop: true,
        size: const Size(900, 760),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      // 光标放在第二段（离开裸网址段落），等待自动扫描防抖完成
      final secondId = editor.blocks[1].id;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: secondId, offset: 2)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpAndSettle();

      // 已自动展开为 OneboxNode，但绝不入撤销栈、绝不触发草稿脏变更
      expect(editor.blocks.first, isA<IslandBlock>());
      expect((editor.blocks.first as IslandBlock).node, isA<OneboxNode>());
      expect(editor.canUndo, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(draftDirtyNotifications, 0);

      // 测试失败与超限场景：单独挂载含裸链且返回 null / max=0 的编辑器
      shouldFail = true;
      final failController = ComposerOneboxController(
        maxOneboxesPerPost: 0,
        fetchOneboxHtml: (_, {refresh = false, categoryId, topicId}) async =>
            null,
        fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
      );
      addTearDown(failController.dispose);

      final limitDoc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode('text', text: '行内顶级域名 '),
              SemanticNode(
                'text',
                text: 'https://google.com/',
                marks: [
                  SemanticMark('link', {
                    'href': 'https://google.com/',
                    'markup': 'linkify',
                  }),
                ],
              ),
            ],
          ),
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'text',
                text: 'https://linux.do/t/fail/2',
                marks: [
                  SemanticMark('link', {
                    'href': 'https://linux.do/t/fail/2',
                    'markup': 'linkify',
                  }),
                ],
              ),
            ],
          ),
        ],
      );
      final c2 = TextEditingController(text: 'init');
      final f2 = FocusNode();
      addTearDown(c2.dispose);
      addTearDown(f2.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: const ValueKey('limit-editor'),
          controller: c2,
          focusNode: f2,
          semanticCodec: _FixedDocCodec(limitDoc),
          oneboxController: failController,
        ),
        desktop: true,
        size: const Size(900, 760),
      );

      final editor2 = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      f2.requestFocus();
      await tester.pump();
      // 行内顶级域名不显示「加载预览」
      editor2.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor2.blocks.first.id, offset: 12),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(find.byTooltip('加载预览'), findsNothing);

      // 独行链接超限点击「加载预览」→ 保留原链不变并弹上限提示
      editor2.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor2.blocks[1].id, offset: 5),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('加载预览'), findsOneWidget);
      await tester.tap(find.byTooltip('加载预览'));
      await tester.pumpAndSettle();
      expect(editor2.blocks[1], isA<TextBlock>());
      expect(
        (editor2.blocks[1] as TextBlock).content.text,
        'https://linux.do/t/fail/2',
      );
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('行内非顶级域名加载为 onebox_inline 后可通过链接浮条移除预览转为 <url> 并保外层粗体', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode('text', text: '参考 '),
              SemanticNode(
                'text',
                text: 'https://linux.do/t/guide/9',
                marks: [
                  SemanticMark('strong'),
                  SemanticMark('link', {
                    'href': 'https://linux.do/t/guide/9',
                    'markup': 'linkify',
                  }),
                ],
              ),
              SemanticNode('text', text: ' 详情'),
            ],
          ),
        ],
      );
      final inlineController = ComposerOneboxController(
        maxOneboxesPerPost: 20,
        // 避免首帧未落光标时自动展开抢跑，精确覆盖手动点击「加载预览」→ 行内「移除预览」闭环
        debounceDuration: const Duration(hours: 1),
        fetchOneboxHtml: (_, {refresh = false, categoryId, topicId}) async =>
            null,
        fetchInlineOneboxTitles: (urls, {categoryId, topicId}) async => {
          for (final u in urls) u: (title: '开发指南', cssClass: null),
        },
      );
      addTearDown(inlineController.dispose);

      final c = TextEditingController(text: 'init');
      final f = FocusNode();
      final k = GlobalKey<RichComposerEditorState>();
      addTearDown(c.dispose);
      addTearDown(f.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: k,
          controller: c,
          focusNode: f,
          semanticCodec: _FixedDocCodec(doc),
          oneboxController: inlineController,
        ),
        desktop: true,
        size: const Size(900, 760),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      f.requestFocus();
      await tester.pump();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 8)),
      );
      await tester.pump();
      await tester.pump();

      // 1. 点击「加载预览」→ 转为行内 onebox_inline (LinkRun(isOneboxLink: true)) 且保留粗体
      expect(find.byTooltip('加载预览'), findsOneWidget);
      await tester.tap(find.byTooltip('加载预览'));
      await tester.pumpAndSettle();

      final blockAfterLoad = editor.textBlockById(blockId)!;
      final atomEntry = blockAfterLoad.content.atoms.entries.single;
      expect(atomEntry.value, isA<LinkRun>());
      expect((atomEntry.value as LinkRun).isOneboxLink, isTrue);
      expect(
        blockAfterLoad.content.marks.any(
          (m) =>
              m.kind == MarkKind.strong &&
              m.start <= atomEntry.key &&
              atomEntry.key < m.end,
        ),
        isTrue,
      );

      // 2. 选中该行内 onebox_inline → 链接浮条展示「移除预览」，点击转为 <url> 并保留外层粗体
      f.requestFocus();
      await tester.pump();
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: atomEntry.key),
          extent: EditorPosition(blockId: blockId, offset: atomEntry.key + 1),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byTooltip('移除预览'), findsOneWidget);
      expect(find.byTooltip('移除链接'), findsNothing);
      await tester.tap(find.byTooltip('移除预览'));
      await tester.pumpAndSettle();

      expect(k.currentState!.flushToController(), isTrue);
      expect(c.text, contains('**<https://linux.do/t/guide/9>**'));
      await tester.pump(const Duration(seconds: 4));
    });
  });
}
