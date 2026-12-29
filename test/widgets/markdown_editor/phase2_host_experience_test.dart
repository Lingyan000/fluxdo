import 'dart:convert';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/content/plugin_block_preview.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_context_toolbar_coordinator.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_onebox_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_selection_format_bar.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show CalloutKind, CodeBlockNode, ImageRun, LinkRun, MathBlockNode, PluginBlockNode;
import 'package:fluxdo_render/semantic_editor.dart';

import 'diagram_test_utils.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

/// 支持数学块、Mermaid 代码块与原始 HTML 块的轻量测试语义编解码器（零外部进程依赖）。
class _Phase2SemanticCodec extends SemanticComposerCodec {
  _Phase2SemanticCodec({this.initialDoc});

  final SemanticNode? initialDoc;
  int importCalls = 0;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    importCalls++;
    if (importCalls == 1 && initialDoc != null) {
      return ComposerImportResult.success(initialDoc!);
    }
    final trimmed = raw.trim();
    if (trimmed.startsWith(r'$$') && trimmed.endsWith(r'$$') && trimmed.length >= 4) {
      final latex = trimmed.substring(2, trimmed.length - 2).trim();
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'math_block',
              content: latex.isEmpty ? const [] : [SemanticNode('text', text: latex)],
            ),
          ],
        ),
      );
    }
    if (trimmed.startsWith('```')) {
      final lines = trimmed.split('\n');
      final lang = lines.first.substring(3).trim();
      final body = lines.length >= 3
          ? lines.sublist(1, lines.length - 1).join('\n')
          : '';
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'code_block',
              attrs: {if (lang.isNotEmpty) 'params': lang},
              content: body.isEmpty ? const [] : [SemanticNode('text', text: body)],
            ),
          ],
        ),
      );
    }
    if ((trimmed.startsWith('<') && trimmed.endsWith('>')) ||
        PluginBlockNode.fromSource('test', trimmed) != null) {
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'html_block',
              content: [SemanticNode('text', text: trimmed)],
            ),
          ],
        ),
      );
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
  required bool desktop,
  Size? size,
  bool settle = true,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize =
      size ?? (desktop ? const Size(1100, 760) : const Size(390, 760));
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
    if (!PreloadedDataService().isLoaded) {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup">'
        '<script id="data-preloaded" type="application/json">'
        '${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}'
        '</script>',
      );
    }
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
            colorScheme: buildSeedPalette(seedColor: const Color(0xff315fe7)),
          ),
          home: FluxScaffold(resizeToAvoidBottomInset: false, body: child),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WP2-3A ComposerContextToolbarCoordinator 归属锁与竞态防护', () {
    test('旧 owner 迟到的 clearToolbar 绝不误清已切换的新 owner 工具栏', () {
      final coordinator = ComposerContextToolbarCoordinator();
      addTearDown(coordinator.dispose);

      var notifications = 0;
      coordinator.addListener(() => notifications++);

      final linkOwner = Object();
      final objectOwner = Object();
      final linkSpec = ComposerReplacedToolbarSpec(
        id: 'link',
        builder: (_) => const SizedBox.shrink(),
      );
      final objectSpec = ComposerReplacedToolbarSpec(
        id: 'object',
        showBackButton: false,
        builder: (_) => const SizedBox.shrink(),
      );

      // 1. 链接插件替换工具栏
      coordinator.replaceToolbar(linkSpec, owner: linkOwner);
      expect(coordinator.isReplaced, isTrue);
      expect(coordinator.activeOwner, linkOwner);
      expect(coordinator.activeSpec?.id, 'link');
      expect(notifications, 1);

      // 2. 用户直切图片/Onebox，对象插件接管归属权
      coordinator.replaceToolbar(objectSpec, owner: objectOwner);
      expect(coordinator.activeOwner, objectOwner);
      expect(coordinator.activeSpec?.id, 'object');
      expect(notifications, 2);

      // 3. 链接插件晚到一帧调 clearToolbar → 归属锁拦截，返回 false 且绝不误清对象工具栏
      expect(coordinator.clearToolbar(owner: linkOwner), isFalse);
      expect(coordinator.isReplaced, isTrue);
      expect(coordinator.activeOwner, objectOwner);
      expect(coordinator.activeSpec?.id, 'object');
      expect(notifications, 2);

      // 4. 旧 owner 的局部刷新通知同样被归属锁忽略
      coordinator.notifyToolbarChanged(owner: linkOwner);
      expect(notifications, 2);

      // 5. 当前 owner 释放时正常清空并恢复主工具栏
      expect(coordinator.clearToolbar(owner: objectOwner), isTrue);
      expect(coordinator.isReplaced, isFalse);
      expect(coordinator.activeOwner, isNull);
      expect(coordinator.activeSpec, isNull);
      expect(notifications, 3);
    });

    testWidgets('移动端光标进链接原地替换底部主工具栏、绝不弹正文浮层，点 < 返回不失焦', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode('text', text: '阅读 '),
              SemanticNode(
                'text',
                text: '技术文档',
                marks: [
                  SemanticMark('link', {'href': 'https://example.com/guide'}),
                ],
              ),
              SemanticNode('text', text: ' 获取帮助'),
            ],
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
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: false,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      await tester.pump();

      // 光标进入链接文字
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 5)),
      );
      await tester.pump();
      await tester.pump();

      // 链接操作条位于 ComposerWorkbench 底部原地替换区域内，而非正文上方悬浮层
      final workbenchFinder = find.byType(ComposerWorkbench);
      final replacedFinder = find.byKey(
        const ValueKey('composer-replaced-toolbar-link'),
      );
      expect(replacedFinder, findsOneWidget);
      expect(
        find.descendant(of: workbenchFinder, matching: replacedFinder),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('composer-context-toolbar-back')),
        findsOneWidget,
      );
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(find.byTooltip('复制链接'), findsOneWidget);
      expect(find.byTooltip('移除链接'), findsOneWidget);
      expect(find.byTooltip('访问链接'), findsOneWidget);
      // 验证动作条在屏幕底部工具栏区域（不在正文顶部区域遮字）
      final workbenchRect = tester.getRect(workbenchFinder);
      final editBtnRect = tester.getRect(find.byTooltip('编辑链接'));
      expect(editBtnRect.top, greaterThanOrEqualTo(workbenchRect.top));

      // 点击最左侧 `<` 返回键：退回主工具栏且保持正文焦点不丢失
      await tester.tap(
        find.byKey(const ValueKey('composer-context-toolbar-back')),
      );
      await tester.pump();
      await tester.pump();

      expect(replacedFinder, findsNothing);
      expect(find.byTooltip('编辑链接'), findsNothing);
      expect(focusNode.hasFocus, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('移动端链接直切图片对象受归属锁保护，旧链接退出不误清对象工具栏', (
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
                text: '点此链接',
                marks: [
                  SemanticMark('link', {'href': 'https://example.com/a'}),
                ],
              ),
            ],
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
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: false,
      );

      final fluxdo = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final editor = fluxdo.state;
      final firstId = editor.blocks.first.id;
      // 紧接着插一段含图片原子的段落
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: firstId, offset: 4),
        ),
      );
      editor.splitBlock();
      final imageBlockId = editor.selection!.extent.blockId;
      editor.insertAtom(
        const ImageRun(
          src: 'https://example.com/demo.png',
          alt: 'demo',
          width: 240,
          height: 160,
        ),
      );
      await tester.pump();

      // 1. 先让光标进链接，替换出链接工具栏
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: firstId, offset: 2)),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('composer-replaced-toolbar-link')),
        findsOneWidget,
      );

      // 2. 立即切换到图片对象选中态 → 对象工具栏接管归属锁，旧链接离开绝不误清对象工具栏
      fluxdo.contentActions!.selectObject(
        EditorImageTarget(imageBlockId, 0, 'https://example.com/demo.png'),
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('composer-replaced-toolbar-link')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('composer-object-toolbar')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('移动端光标进入行内 Onebox 原地替换底部主工具栏并展示移除预览，不弹正文浮层', (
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
                'onebox_inline',
                attrs: {
                  'url': 'https://linux.do/t/topic/99',
                  'title': '行内预览标题',
                },
              ),
              SemanticNode('text', text: ' 结尾'),
            ],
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
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: false,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      await tester.pump();

      // 选中行内 Onebox 原子（位于偏移 3..4）
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: 3),
          extent: EditorPosition(blockId: blockId, offset: 4),
        ),
      );
      await tester.pump();
      await tester.pump();

      final workbenchFinder = find.byType(ComposerWorkbench);
      final replacedFinder = find.byKey(
        const ValueKey('composer-replaced-toolbar-link'),
      );
      expect(
        find.descendant(of: workbenchFinder, matching: replacedFinder),
        findsOneWidget,
      );
      expect(find.byTooltip('移除预览'), findsOneWidget);
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(find.byTooltip('访问链接'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('composer-context-toolbar-back')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('WP2-3B 桌面端上下文浮条 Tab 穿梭与 ←/→ Roving 漫游', () {
    testWidgets('桌面端链接浮条：裸 Tab 进入、←/→ 跳过分隔符循环漫游、Tab 越界与 Esc 秒回正文焦点', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode('text', text: '查看 '),
              SemanticNode(
                'text',
                text: '链接文字',
                marks: [
                  SemanticMark('link', {'href': 'https://example.com/docs'}),
                ],
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode(debugLabel: 'EditorBody');
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      await tester.pump();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 5)),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(find.byKey(const ValueKey('link-toolbar-divider')), findsOneWidget);

      bool isFocusedTooltip(String tooltip) {
        final primary = FocusManager.instance.primaryFocus;
        if (primary == null) return false;
        final tooltipElement = tester.element(find.byTooltip(tooltip));
        var cur = primary.context;
        while (cur != null) {
          if (identical(cur, tooltipElement)) return true;
          Element? parent;
          cur.visitAncestorElements((ancestor) {
            parent = ancestor;
            return false;
          });
          cur = parent;
        }
        return false;
      }

      // 1. 正文裸 Tab → 焦点进入链接浮条首个按钮（「编辑链接」），编辑器失焦但浮条不误拆
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(isFocusedTooltip('编辑链接'), isTrue);

      // 2. 按 → 漫游：编辑链接 → 复制链接 → 移除链接 → (跳过分隔符) 访问链接 → 循环回编辑链接
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(isFocusedTooltip('复制链接'), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(isFocusedTooltip('移除链接'), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(isFocusedTooltip('访问链接'), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(isFocusedTooltip('编辑链接'), isTrue);

      // 3. 按 ← 反向循环回「访问链接」
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(isFocusedTooltip('访问链接'), isTrue);

      // 4. 在末尾按钮按 Tab → 立即还回正文焦点
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      // 5. 再次裸 Tab 进入浮条后按 Esc → 关闭浮条并秒回正文焦点
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(isFocusedTooltip('编辑链接'), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsNothing);
      expect(focusNode.hasFocus, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('桌面端 ComposerObjectToolbar：裸 Tab 进入、←/→ 跳过禁用按钮漫游、Esc 秒回正文焦点', (
      tester,
    ) async {
      final editorFocus = FocusNode(debugLabel: 'MockEditor');
      final toolbarScope = FocusScopeNode(debugLabel: 'MockObjectToolbar');
      addTearDown(editorFocus.dispose);
      addTearDown(toolbarScope.dispose);

      var dismissed = false;
      final selection = ComposerObjectSelection(
        label: '卡片预览',
        rect: const Rect.fromLTWH(20, 120, 320, 80),
        dismiss: () => dismissed = true,
        after: () {},
        // 故意置 null 作为禁用主操作按钮，验证 Roving 自动跳过
        primary: ComposerObjectAction('已禁用', AppIcons.block, null),
        actions: [
          ComposerObjectAction('复制链接', AppIcons.link, () {}),
        ],
      );

      await _pumpHost(
        tester,
        Column(
          children: [
            Focus(
              focusNode: editorFocus,
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.tab) {
                  if (focusFirstRovingToolbarItem(toolbarScope)) {
                    return KeyEventResult.handled;
                  }
                }
                return KeyEventResult.ignored;
              },
              child: const SizedBox(width: 200, height: 40, child: Text('正文')),
            ),
            SizedBox(
              width: 420,
              height: 48,
              child: ComposerObjectToolbar(
                selection: selection,
                focusScopeNode: toolbarScope,
                onReturnToEditor: editorFocus.requestFocus,
              ),
            ),
          ],
        ),
        desktop: true,
      );

      editorFocus.requestFocus();
      await tester.pump();
      expect(editorFocus.hasFocus, isTrue);

      bool isFocusedFinder(Finder target) {
        final primary = FocusManager.instance.primaryFocus;
        if (primary == null) return false;
        final targetEl = tester.element(target);
        var cur = primary.context;
        while (cur != null) {
          if (identical(cur, targetEl)) return true;
          Element? parent;
          cur.visitAncestorElements((ancestor) {
            parent = ancestor;
            return false;
          });
          cur = parent;
        }
        return false;
      }

      // 裸 Tab 送焦点进入首个可操作按钮（「退出选中」）
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(isFocusedFinder(find.byWidgetPredicate(
          (widget) => widget is FluxIconButton && widget.label == '退出选中',
        )), isTrue);

      // 按 → 跳过文本标签和禁用主按钮，直接落到「在后面输入」
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(isFocusedFinder(find.byTooltip('在后面输入')), isTrue);

      // 再按 → 落到「更多」
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(
        isFocusedFinder(find.byKey(const ValueKey('composer-object-more'))),
        isTrue,
      );

      // 按 ← 回到「在后面输入」
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(isFocusedFinder(find.byTooltip('在后面输入')), isTrue);

      // 按 Esc 退出对象选中并秒回正文焦点
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(dismissed, isTrue);
      expect(editorFocus.hasFocus, isTrue);
    });
  });

  group('WP2-3C 桌面端轻量选区悬浮格式气泡条 ComposerSelectionFormatBar', () {
    test('computeSelectionFormatBarLayout 优先选区上方，顶部空间不足自动翻至下方且窄窗安全', () {
      final above = computeSelectionFormatBarLayout(
        screenSize: const Size(1200, 800),
        viewPadding: EdgeInsets.zero,
        viewInsets: EdgeInsets.zero,
        boundsGlobal: const Rect.fromLTWH(300, 260, 120, 24),
      );
      expect(above.placedAbove, isTrue);
      expect(above.top, lessThan(260));

      final below = computeSelectionFormatBarLayout(
        screenSize: const Size(1200, 800),
        viewPadding: const EdgeInsets.only(top: 24),
        viewInsets: EdgeInsets.zero,
        boundsGlobal: const Rect.fromLTWH(300, 40, 120, 24),
      );
      expect(below.placedAbove, isFalse);
      expect(below.top, greaterThanOrEqualTo(64));

      final narrow = computeSelectionFormatBarLayout(
        screenSize: const Size(180, 500),
        viewPadding: EdgeInsets.zero,
        viewInsets: EdgeInsets.zero,
        boundsGlobal: const Rect.fromLTWH(160, 200, 20, 20),
      );
      expect(narrow.alignX, inInclusiveRange(-1.0, 1.0));
      expect(narrow.top, greaterThanOrEqualTo(8.0));
    });

    testWidgets(
      '桌面端拖选文本浮出 6 键格式气泡条，点击粗体与清除格式即时生效且不丢选区',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [SemanticNode('text', text: 'Hello World Format Test')],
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
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final textRect = tester.getRect(find.textContaining('Hello World').first);

      // 桌面端真实鼠标拖选一段正文松手
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.down(Offset(textRect.left + 4, textRect.center.dy));
      await tester.pump();
      await mouse.moveTo(Offset(textRect.left + 80, textRect.center.dy));
      await tester.pump();
      await mouse.up();
      await tester.pump();
      await tester.pump();

      expect(editor.selection, isNotNull);
      expect(editor.selection!.isCollapsed, isFalse);

      // 验证 6 键气泡条出现且位于选区上方
      final barFinder = find.byKey(
        const ValueKey('composer-selection-format-bar'),
      );
      expect(barFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('selection-format-bold')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('selection-format-italic')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('selection-format-inlineCode')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('selection-format-strikethrough')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('selection-format-link')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('selection-format-clearFormatting')),
        findsOneWidget,
      );

      // 点击「粗体」：生效、选区不丢、激活态高亮
      await tester.tap(find.byKey(const ValueKey('selection-format-bold')));
      await tester.pump();
      await tester.pump();
      final blockBold = editor.blocks.first as TextBlock;
      expect(
        blockBold.content.marks.any((m) => m.kind == MarkKind.strong),
        isTrue,
      );
      expect(editor.selection!.isCollapsed, isFalse);
      final boldBtn = tester.widget<FluxIconButton>(
        find.byKey(const ValueKey('selection-format-bold')),
      );
      expect(boldBtn.selected, isTrue);
      expect((boldBtn.icon as AppIcon).fill, 1);

      // 点击「清除格式」：移除粗体
      await tester.tap(
        find.byKey(const ValueKey('selection-format-clearFormatting')),
      );
      await tester.pump();
      await tester.pump();
      final blockCleared = editor.blocks.first as TextBlock;
      expect(
        blockCleared.content.marks.any((m) => m.kind == MarkKind.strong),
        isFalse,
      );

      final clearedBoldBtn = tester.widget<FluxIconButton>(
        find.byKey(const ValueKey('selection-format-bold')),
      );
      expect((clearedBoldBtn.icon as AppIcon).fill, 0);

      // 按 Esc 立即收起气泡条
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(barFinder, findsNothing);

      // 重新拖选唤出后，开始打字折叠选区并出现斜杠菜单时气泡条自动让路隐藏
      final mouse2 = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse2.down(Offset(textRect.left + 4, textRect.center.dy));
      await tester.pump();
      await mouse2.moveTo(Offset(textRect.left + 80, textRect.center.dy));
      await tester.pump();
      await mouse2.up();
      await tester.pump();
      await tester.pump();
      expect(barFinder, findsOneWidget);

      editor.insertText('/h1');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(barFinder, findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('移动端恒不启用、不显示桌面选区格式气泡条', (tester) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [SemanticNode('text', text: '移动端正文选中测试')],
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
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: false,
      );

      final fluxdo = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      expect(fluxdo.onDesktopSelectionFormatBarChanged, isNull);

      final editor = fluxdo.state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: 0),
          extent: EditorPosition(blockId: blockId, offset: 5),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('composer-selection-format-bar')),
        findsNothing,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('WP2-4B [!type] 内联直建 Callout 去弹窗 + 复杂岛原地源码编辑', () {
    testWidgets('手打 [!note] 原地直建 CalloutFrame 容器段落，不弹 CalloutEditDialog 且光标直落正文首行', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      final editorKey = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: editorKey,
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _Phase2SemanticCodec(),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      focusNode.requestFocus();
      await tester.pump();
      final firstId = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: firstId, offset: 0)),
      );
      await tester.pump();

      // 模拟真实 IME 输入 `[!note] `（前导哨兵空格由 EditorImeClient 维护）
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' [!note]',
          selection: TextSelection.collapsed(offset: 8),
        ),
      );
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' [!note] ',
          selection: TextSelection.collapsed(offset: 9),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 绝不弹出 CalloutEditDialog
      expect(find.text('标注(Callout)'), findsNothing);
      expect(find.byType(FluxAlertDialog), findsNothing);

      // 当前块已原地包装为 CalloutFrame(note)，光标落在首行 offset 0，可直接续打正文
      final calloutBlock = editor.blocks.first as TextBlock;
      expect(calloutBlock.containers, hasLength(1));
      final frame = calloutBlock.containers.single as CalloutFrame;
      expect(frame.kind, CalloutKind.note);
      expect(frame.typeRaw, 'note');
      expect(editor.selection?.extent.blockId, calloutBlock.id);
      expect(editor.selection?.extent.offset, 0);

      // 直接连续打字并导出验证 Markdown 完整无损
      editor.insertText('内联直建正文内容');
      await tester.pump();
      expect(editorKey.currentState!.flushToController(), isTrue);
      expect(controller.text, contains('> [!note]'));
      expect(controller.text, contains('内联直建正文内容'));

      // 点击已有 Callout 标题栏仍正常保留 CalloutEditDialog 属性配置弹窗
      await tester.tap(find.text('Note'));
      await tester.pumpAndSettle();
      expect(find.text('标注(Callout)'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('先打 > 进引用后再打 [!warning] 平滑升级为单层 CalloutFrame 不叠加多余引用', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _Phase2SemanticCodec(),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      focusNode.requestFocus();
      await tester.pump();
      editor.toggleQuote();
      await tester.pump();

      // 在单段引用内手打 `[!warning] `
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' [!warning]',
          selection: TextSelection.collapsed(offset: 11),
        ),
      );
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' [!warning] ',
          selection: TextSelection.collapsed(offset: 12),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('标注(Callout)'), findsNothing);
      final block = editor.blocks.first as TextBlock;
      expect(block.containers, hasLength(1));
      expect(block.containers.single, isA<CalloutFrame>());
      expect((block.containers.single as CalloutFrame).kind, CalloutKind.warning);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('点正文脚注编号打开就近编辑，点击旁边的文字不会误触', (tester) async {
      final doc = footnoteFragment([
        SemanticNode('paragraph', content: [SemanticNode('text', text: '说明')]),
      ]);
      final first = doc.content.first;
      final source = doc.copy(
        content: [
          first.copy(
            content: [
              SemanticNode('text', text: '正文位置'),
              ...first.content,
              SemanticNode('text', text: '继续输入'),
            ],
          ),
          doc.content.last,
        ],
      );
      final controller = TextEditingController(text: 'init');
      addTearDown(controller.dispose);
      await _pumpHost(tester, RichComposerEditor(
        controller: controller,
        semanticCodec: _Phase2SemanticCodec(initialDoc: source),
      ), desktop: true);
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final label = find.text('[1]').first;
      final rect = tester.getRect(label);
      await tester.tapAt(rect.centerRight + const Offset(10, 0));
      await tester.pumpAndSettle();
      expect(find.byType(FluxdoEditor), findsOneWidget);
      await tester.tapAt(rect.center);
      await tester.pumpAndSettle();
      expect(find.byType(FluxdoEditor), findsNWidgets(2));
      final noteEditor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor).last).state;
      expect(noteEditor.exportMarkdown(), '说明');
      noteEditor.insertText('补充');
      await tester.pump();
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pumpAndSettle();
      expect(editor.exportMarkdown(), '正文位置^[说明补充]继续输入');
      editor.undo();
      expect(editor.exportMarkdown(), '正文位置^[说明]继续输入');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('群组时区只读，日历可直接打开预填表单并撤销修改', (tester) async {
      const zones = '[timezones group="staff" size="auto"]\n[/timezones]';
      const calendar = '[calendar defaultTimezone="Asia/Shanghai" hiddenDays="3"]\n[/calendar]';
      final controller = TextEditingController(text: '$zones\n\n$calendar');
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _Phase2SemanticCodec(
            initialDoc: SemanticNode('doc', content: [
              for (final raw in [zones, calendar])
                SemanticNode('html_block', content: [SemanticNode('text', text: raw)]),
            ]),
          ),
        ),
        desktop: true,
      );
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      expect(find.byType(PluginBlockPreview), findsNWidgets(2));
      expect(find.textContaining('@staff'), findsOneWidget);
      expect(find.textContaining('[calendar'), findsNothing);
      expect(find.byKey(kPreviewSourceTextFieldKey), findsNothing);
      expect(find.byTooltip(S.current.editor_calendarEdit), findsOneWidget);
      final group = editor.blocks.whereType<IslandBlock>().first;
      focus.requestFocus();
      editor.updateSelection(EditorSelection(
        base: EditorPosition(blockId: group.id, offset: 0),
        extent: EditorPosition(blockId: group.id, offset: 1),
      ));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(FluxAlertDialog), findsNothing);
      await tester.tap(find.byTooltip(S.current.editor_calendarEdit));
      await tester.pumpAndSettle();
      final input = find.descendant(of: find.byType(FluxAlertDialog), matching: find.byType(FluxTextField)).first;
      expect(tester.widget<FluxTextField>(input).controller!.text, 'Asia/Shanghai');
      expect(find.text('编辑源码'), findsNothing);
      await tester.enterText(input, 'Asia/Tokyo');
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pumpAndSettle();
      List<String?> sources() => editor.blocks.whereType<IslandBlock>()
          .map((b) => (b.node as PluginBlockNode).source).toList();
      expect(sources(), [zones, calendar.replaceFirst('Asia/Shanghai', 'Asia/Tokyo')]);
      editor.undo();
      await tester.pumpAndSettle();
      expect(sources(), [zones, calendar]);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('公式 / Mermaid / HTML 岛原地预览源码双态编辑并无损替换，不弹编辑源码对话框', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'math_block',
            content: [SemanticNode('text', text: 'E = mc^2')],
          ),
          SemanticNode(
            'code_block',
            attrs: {'params': 'mermaid'},
            content: [SemanticNode('text', text: 'graph TD\nA-->B')],
          ),
          SemanticNode(
            'html_block',
            content: [SemanticNode('text', text: '<div class="box">hi</div>')],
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
          semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
        ),
        desktop: true,
        settle: false,
      );
      final chart = mermaidWithLabel('A');
      await waitForDiagram(tester, chart);
      await tester.pumpAndSettle();
      await tester.ensureVisible(chart);
      await tester.tap(chart);
      await tester.pumpAndSettle();
      expect(find.byType(ImageViewerPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      expect(editor.blocks.whereType<IslandBlock>().length, 3);
      final mathIsland = editor.blocks[0] as IslandBlock;
      final mermaidIsland = editor.blocks[1] as IslandBlock;
      final htmlIsland = editor.blocks[2] as IslandBlock;
      expect(mathIsland.node, isA<MathBlockNode>());
      expect((mermaidIsland.node as CodeBlockNode).language, 'mermaid');
      expect((htmlIsland.node as CodeBlockNode).rawHtml, isTrue);

      // 1. 选中数学块按 Enter → 原地展开 EditorPreviewSourceBlock（绝不弹「编辑源码」弹窗）
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: mathIsland.id, offset: 0),
          extent: EditorPosition(blockId: mathIsland.id, offset: 1),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();

      expect(find.byType(FluxAlertDialog), findsNothing);
      expect(find.byKey(kPreviewSourceTextFieldKey), findsOneWidget);
      expect(find.byKey(kPreviewSourceFrozenPreviewKey), findsOneWidget);

      // 修改公式并点击「应用」→ 经 onPreviewSourceCommit 原子替换并切回预览态
      await tester.enterText(
        find.byKey(kPreviewSourceTextFieldKey),
        r'$$' '\na^2 + b^2 = c^2\n' r'$$',
      );
      await tester.pump();
      await tester.tap(find.byKey(kPreviewSourceApplyButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(kPreviewSourceTextFieldKey), findsNothing);
      final updatedMath = editor.blocks.first as IslandBlock;
      expect(updatedMath.node, isA<MathBlockNode>());
      expect((updatedMath.node as MathBlockNode).latex, 'a^2 + b^2 = c^2');

      // 2. Mermaid 块通过 onPreviewSourceCommit 替换内容
      final fluxdo = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final mermaidSource = fluxdo.previewSourceExtractor!(mermaidIsland);
      expect(mermaidSource, contains('mermaid'));
      expect(mermaidSource, contains('A-->B'));
      final mermaidCommitted = await fluxdo.onPreviewSourceCommit!(
        mermaidIsland,
        '```mermaid\ngraph LR\nX-->Y\n```',
      );
      await waitForDiagram(tester, mermaidWithLabel('X'));
      expect(mermaidWithLabel('A'), findsNothing);
      await tester.pumpAndSettle();
      expect(mermaidCommitted, isTrue);
      final updatedMermaid = editor.blocks
          .whereType<IslandBlock>()
          .firstWhere(
            (b) => b.node is CodeBlockNode && (b.node as CodeBlockNode).language == 'mermaid',
          );
      expect((updatedMermaid.node as CodeBlockNode).code, contains('X-->Y'));

      // 3. HTML 块通过 onPreviewSourceCommit 替换并在提交空源码时原子删除
      final currentHtml = editor.blocks
          .whereType<IslandBlock>()
          .firstWhere(
            (b) => b.node is CodeBlockNode && (b.node as CodeBlockNode).rawHtml,
          );
      final htmlSource = fluxdo.previewSourceExtractor!(currentHtml);
      expect(htmlSource, contains('<div class="box">hi</div>'));
      final htmlCommitted = await fluxdo.onPreviewSourceCommit!(
        currentHtml,
        '<section>updated</section>',
      );
      await tester.pumpAndSettle();
      expect(htmlCommitted, isTrue);
      final updatedHtml = editor.blocks
          .whereType<IslandBlock>()
          .firstWhere(
            (b) => b.node is CodeBlockNode && (b.node as CodeBlockNode).rawHtml,
          );
      expect((updatedHtml.node as CodeBlockNode).code, '<section>updated</section>');

      final deleted = await fluxdo.onPreviewSourceCommit!(updatedHtml, '   ');
      await tester.pumpAndSettle();
      expect(deleted, isTrue);
      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is CodeBlockNode && (b.node as CodeBlockNode).rawHtml,
        ),
        isEmpty,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('斜杠命令元数据内聚：行内命令不拆段，块级命令保留前文拆段', () {
    testWidgets('行中触发 /date 打开日期弹窗且不拆分原段落', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _Phase2SemanticCodec(),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      focusNode.requestFocus();
      await tester.pump();
      editor.insertText('截止日期 /date');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      // 日期对话框弹出，且原段落未被拆成两段
      expect(find.byType(FluxAlertDialog), findsOneWidget);
      expect(editor.blocks.length, 1);
      expect((editor.blocks.first as TextBlock).content.text, '截止日期 ');

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('IR 活跃块源坐标系回归（Bug D-1 / D-2 / D-3）', () {
    testWidgets(
      'Bug D-1：IR 模式下前置 **bold** 后的自动链与行内 Onebox 工具栏不消失且移除预览坐标准确',
      (tester) async {
        final doc = SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'paragraph',
              content: [
                SemanticNode(
                  'text',
                  text: 'bold',
                  marks: [SemanticMark('strong')],
                ),
                SemanticNode('text', text: ' '),
                SemanticNode(
                  'text',
                  text: 'https://linux.do/t/demo/1',
                  marks: [
                    SemanticMark('link', {
                      'href': 'https://linux.do/t/demo/1',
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
                  text: 'bold',
                  marks: [SemanticMark('strong')],
                ),
                SemanticNode('text', text: ' '),
                SemanticNode(
                  'onebox_inline',
                  attrs: {
                    'url': 'https://linux.do/t/demo/2',
                    'title': '行内预览卡',
                  },
                ),
              ],
            ),
          ],
        );
        final controller = TextEditingController(text: 'init');
        final focusNode = FocusNode();
        final oneboxController = ComposerOneboxController(
          fetchOneboxHtml: (_, {refresh = false, categoryId, topicId}) async =>
              null,
          fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
        );
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(oneboxController.dispose);

        await _pumpHost(
          tester,
          RichComposerEditor(
            controller: controller,
            focusNode: focusNode,
            semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
            oneboxController: oneboxController,
          ),
          desktop: true,
        );

        final editor =
            tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
        editor.mode = EditorMode.ir;
        await tester.pump();

        // 1. 段落 0：`**bold** https://linux.do/t/demo/1`
        // 源坐标下 `**bold** ` 占 9 字符，URL 从 9 开始（大于 L1 折叠长度 30? 末尾 34 > L1 30）
        final p0Id = editor.blocks[0].id;
        focusNode.requestFocus();
        editor.updateSelection(
          EditorSelection.collapsed(EditorPosition(blockId: p0Id, offset: 0)),
        );
        await tester.pump();
        final p0Display = editor.displayBlockFor(editor.textBlockById(p0Id)!);
        final urlStart = p0Display.content.text.indexOf('https://');
        expect(urlStart, greaterThan(5)); // 含前置 `**` 定界符，偏移右移 4 字符
        editor.updateSelection(
          EditorSelection.collapsed(
            EditorPosition(blockId: p0Id, offset: urlStart + 5),
          ),
        );
        await tester.pump();
        await tester.pump();

        // 工具栏完整出现且正确识别为自动链（显示「加载预览」，隐藏「移除链接」）
        expect(find.byTooltip('编辑链接'), findsOneWidget);
        expect(find.byTooltip('加载预览'), findsOneWidget);
        expect(find.byTooltip('移除链接'), findsNothing);

        // 2. 段落 1：`**bold** \uFFFC`（行内 Onebox 在源坐标 offset 9，L1 坐标 offset 5）
        final p1Id = editor.blocks[1].id;
        editor.updateSelection(
          EditorSelection.collapsed(EditorPosition(blockId: p1Id, offset: 0)),
        );
        await tester.pump();
        final p1Display = editor.displayBlockFor(editor.textBlockById(p1Id)!);
        final atomOffset = p1Display.content.text.indexOf('\uFFFC');
        expect(atomOffset, greaterThan(5));
        editor.updateSelection(
          EditorSelection(
            base: EditorPosition(blockId: p1Id, offset: atomOffset),
            extent: EditorPosition(blockId: p1Id, offset: atomOffset + 1),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byTooltip('移除预览'), findsOneWidget);
        await tester.tap(find.byTooltip('移除预览'));
        await tester.pumpAndSettle();

        // 行内 Onebox 成功降级为 <url> 且前置 bold 文本与粗体样式完好保留
        final p1After = editor.textBlockById(p1Id)!;
        expect(p1After.content.text.startsWith('bold '), isTrue);
        expect(
          p1After.content.isRangeFullyMarked(0, 4, MarkKind.strong),
          isTrue,
        );
        expect(
          p1After.content.atoms.values.any(
            (a) => a is LinkRun && a.isOneboxLink,
          ),
          isFalse,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Bug D-2：IR 模式下前置 **bold** 后触发 /date 仅删触发片段，绝不误删前文粗体',
      (tester) async {
        final doc = SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'paragraph',
              content: [
                SemanticNode(
                  'text',
                  text: 'bold',
                  marks: [SemanticMark('strong')],
                ),
                SemanticNode('text', text: ' '),
              ],
            ),
          ],
        );
        final controller = TextEditingController(text: 'init');
        final focusNode = FocusNode();
        final oneboxController = ComposerOneboxController(
          fetchOneboxHtml: (_, {refresh = false, categoryId, topicId}) async =>
              null,
          fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
        );
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(oneboxController.dispose);

        await _pumpHost(
          tester,
          RichComposerEditor(
            controller: controller,
            focusNode: focusNode,
            semanticCodec: _Phase2SemanticCodec(initialDoc: doc),
            oneboxController: oneboxController,
          ),
          desktop: true,
        );

        final editor =
            tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
        editor.mode = EditorMode.ir;
        await tester.pump();

        final blockId = editor.blocks.first.id;
        focusNode.requestFocus();
        editor.updateSelection(
          EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 0)),
        );
        await tester.pump();
        final display = editor.displayBlockFor(editor.textBlockById(blockId)!);
        editor.updateSelection(
          EditorSelection.collapsed(
            EditorPosition(blockId: blockId, offset: display.content.length),
          ),
        );
        editor.insertText('/date');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(find.byType(FluxAlertDialog), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        editor.flushIrActiveBlock();
        final afterBlock = editor.textBlockById(blockId)!;
        expect(afterBlock.content.text, 'bold ');
        expect(
          afterBlock.content.isRangeFullyMarked(0, 4, MarkKind.strong),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test('Bug D-3：selectionHasActiveLinkMark 在 IR 活跃块源坐标系下精准折算 L1 判定链接', () {
      final state = EditorState(
        blocks: [
          TextBlock(
            id: 'b1',
            content: EditableTextContent(
              text: 'bold docs tail',
              marks: const [
                MarkSpan(start: 0, end: 4, kind: MarkKind.strong),
                MarkSpan(
                  start: 5,
                  end: 9,
                  kind: MarkKind.link,
                  attr: 'https://example.com',
                  isAutoLink: false,
                ),
              ],
            ),
          ),
        ],
      )..mode = EditorMode.ir;
      addTearDown(state.dispose);

      // 进入 IR 活跃块：display 内容展开为 `**bold** [docs](https://example.com) tail`
      state.updateSelection(
        const EditorSelection.collapsed(EditorPosition(blockId: 'b1', offset: 0)),
      );
      final display = state.displayBlockFor(state.textBlockById('b1')!);
      final docsStart = display.content.text.indexOf('docs');
      final tailStart = display.content.text.indexOf('tail');
      expect(docsStart, greaterThan(5));

      // 在源坐标下选中 `docs` → 经 toFoldedPosition 折算回 L1 后精准命中 MarkKind.link
      state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: 'b1', offset: docsStart),
          extent: EditorPosition(blockId: 'b1', offset: docsStart + 4),
        ),
      );
      expect(selectionHasActiveLinkMark(state), isTrue);

      // 在源坐标下选中 `tail`（非链接区域）→ 精准返回 false
      state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: 'b1', offset: tailStart),
          extent: EditorPosition(blockId: 'b1', offset: tailStart + 4),
        ),
      );
      expect(selectionHasActiveLinkMark(state), isFalse);
    });
  });
}
