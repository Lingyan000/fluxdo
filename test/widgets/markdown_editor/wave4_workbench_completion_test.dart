/// 波次 4 回归测试：
/// - E15（P1-33）：block_completion_rules 多列表格/空表头、嵌套计数栈、大小写不敏感、跨容器 null 哨兵；
/// - E15（P2-09）：ComposerBlockHover 桌面端嵌套容器内段落把手对齐最外层统一 gutter；
/// - E9（P1-25）：ComposerWorkbench 共享 TapRegion(groupId: toolsAnchor) 防同帧互殴，
///   以及 MarkdownEditor 源码模式按 touchSlop 区分滑动与轻点防误弹键盘。
library;

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_block_hover.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_chrome.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_action.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_anchor.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/block_completion_rules.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

BlockCompletion? _at(List<String?> texts, [int? index]) =>
    detectBlockCompletion(texts, index ?? texts.length - 1);

void main() {
  // =========================================================================
  // 1. E15 (P1-33): block_completion_rules 多列表格/空表头/嵌套栈/大小写/null 哨兵
  // =========================================================================
  group('E15 block_completion_rules（P1-33）', () {
    test('表格支持 3 列、4 列与空表头/部分空列按管道分隔符准确算列数', () {
      final threeCols = _at(['| A | B | C |'])!;
      expect(threeCols.markdown, '| A | B | C |\n|---|---|---|\n|  |  |  |');

      final fourCols = _at(['| 1 | 2 | 3 | 4 |'])!;
      expect(
        fourCols.markdown,
        '| 1 | 2 | 3 | 4 |\n|---|---|---|---|\n|  |  |  |  |',
      );

      final emptyTwo = _at(['| | |'])!;
      expect(emptyTwo.markdown, '| | |\n|---|---|\n|  |  |');

      final emptyThree = _at(['| | | |'])!;
      expect(emptyThree.markdown, '| | | |\n|---|---|---|\n|  |  |  |');

      final mixedEmpty = _at(['| 左 | | 右 |'])!;
      expect(mixedEmpty.markdown, '| 左 | | 右 |\n|---|---|---|\n|  |  |  |');

      // 仍然拒绝单列与普通含竖线文本
      expect(_at(['| 单列 |']), isNull);
      expect(_at(['a | b | c']), isNull);
    });

    test('嵌套同类块级 HTML 与 BBCode 用深度计数栈准确配对外层开标签', () {
      final nestedHtml = _at([
        '前文',
        '<div class="outer">',
        '<div class="inner">',
        '内文',
        '</div>',
        '</div>',
      ])!;
      expect(nestedHtml.from, 1);
      expect(nestedHtml.to, 5);
      expect(nestedHtml.splitAfter, isFalse);

      // 中间夹单行写完的同类块级标签不误计深度
      final inlineSiblingHtml = _at([
        '<details>',
        '<details><summary>内</summary>文</details>',
        '</details>',
      ])!;
      expect(inlineSiblingHtml.from, 0);
      expect(inlineSiblingHtml.to, 2);

      // 嵌套 BBCode（details / quote）
      final nestedBb = _at([
        '前文',
        '[details="外层"]',
        '[details="内层"]',
        '内容',
        '[/details]',
        '[/details]',
      ])!;
      expect(nestedBb.from, 1);
      expect(nestedBb.to, 5);

      // 仅闭合内层时只命中内层，不误吞外层
      final innerOnly = _at([
        '[quote="outer"]',
        '[quote="inner"]',
        '内容',
        '[/quote]',
      ])!;
      expect(innerOnly.from, 1);
      expect(innerOnly.to, 3);
    });

    test('HTML 与 BBCode 块级/行内均大小写不敏感匹配', () {
      final upperHtml = _at(['<DETAILS>', '内容', '</details>'])!;
      expect(upperHtml.from, 0);
      expect(upperHtml.to, 2);

      final upperBb = _at(['[QUOTE="alice"]', '引用', '[/Quote]'])!;
      expect(upperBb.from, 0);
      expect(upperBb.to, 2);

      final singleBb = _at(['[QUOTE]单行引用[/QUOTE]'])!;
      expect(singleBb.from, 0);
      expect(singleBb.splitAfter, isFalse);

      expect(hasCompleteInlineHtml('按 <KBD>Esc</kbd> 退出'), isTrue);
      expect(hasCompleteInlineBbcode('这是 [B]粗体[/b]'), isTrue);
      expect(_at(['这是 [B]粗体[/B]'])!.splitAfter, isTrue);
    });

    test('跨容器 null 哨兵阻断 HTML 与 BBCode 回溯，绝不跨容器误吞', () {
      // 模拟：容器内写开标签，跨容器边界插入 null 哨兵，外层写闭标签
      expect(_at(['[quote]', '容器内', null, '[/quote]']), isNull);
      expect(_at(['<details>', '容器内', null, '</details>']), isNull);
      // 嵌套中只要通往外层开标签的路径夹了 null，也必须阻断
      expect(
        _at(['[details="外"]', null, '[details="内"]', '文', '[/details]', '[/details]']),
        isNull,
      );
    });
  });

  // =========================================================================
  // 2. E15 (P2-09): ComposerBlockHover 桌面端嵌套容器块把手对齐最外层统一 gutter
  // =========================================================================
  group('E15 ComposerBlockHover 嵌套容器把手对齐（P2-09）', () {
    testWidgets('桌面端双层嵌套容器内段落的悬停块把手左移对齐最外层统一 gutter，不压住左边框', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = true;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = EditorState(
        blocks: [
          TextBlock(
            id: 'top_p',
            content: EditableTextContent(text: '顶层段落内容'),
          ),
          TextBlock(
            id: 'nested_p',
            content: EditableTextContent(text: '双层嵌套容器内段落'),
            containers: const [
              QuoteFrame(groupId: 'q_outer'),
              DetailsFrame(groupId: 'd_inner', summary: '详情'),
            ],
          ),
        ],
      );
      addTearDown(state.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      final actions = FluxdoEditorContentActions();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComposerReadingGutter(
              leading: ComposerBlockHover.gutterFor(1000, desktop: true),
              trailing: ComposerBlockHover.gutterFor(1000, desktop: true),
              child: ComposerBlockHover(
                editor: state,
                contentActions: actions,
                focusNode: focusNode,
                topInset: 0,
                bottomInset: 0,
                desktop: true,
                onMenu: (_, _) async {},
                onPicker: (_, _) async {},
                child: SingleChildScrollView(
                  child: ComposerReadingPadding(
                    child: FluxdoEditor(
                      state: state,
                      focusNode: focusNode,
                      contentActions: actions,
                      onObjectSelectionChanged: (_) {},
                      onObjectMenuRequested: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 光标落入顶层段落，记录统一 gutter 下的把手水平坐标
      focusNode.requestFocus();
      state.updateSelection(
        EditorSelection.collapsed(
          const EditorPosition(blockId: 'top_p', offset: 0),
        ),
      );
      await tester.pumpAndSettle();

      final handleFinder = find.byKey(
        const ValueKey('composer-block-hover-handle-position'),
      );
      final topHandleRect = tester.getRect(handleFinder);
      final outerContainerRect = actions.objectBounds(
        const EditorContainerTarget('nested_p', 'q_outer'),
      )!;
      final nestedBlockRect = actions.objectBounds(
        const EditorBlockTarget('nested_p'),
      )!;
      expect(
        nestedBlockRect.left,
        greaterThan(outerContainerRect.left + 16),
        reason: '嵌套段落本体因两层容器壳而明显向右缩进',
      );

      // 2) 光标落入双层嵌套段落，把手必须左移对齐到顶层统一 gutter，且右缘在最外层容器左边框之外
      state.updateSelection(
        EditorSelection.collapsed(
          const EditorPosition(blockId: 'nested_p', offset: 0),
        ),
      );
      await tester.pumpAndSettle();

      final nestedHandleRect = tester.getRect(handleFinder);
      expect(
        nestedHandleRect.left,
        closeTo(topHandleRect.left, 1.0),
        reason: '嵌套容器内段落的块把手必须与顶层段落对齐最外层统一 gutter',
      );
      expect(
        nestedHandleRect.right,
        lessThanOrEqualTo(outerContainerRect.left),
        reason: '块把手绝不能向右压住最外层容器的左侧竖条/边框',
      );
    });
  });

  // =========================================================================
  // 3. E9 (P1-25): ComposerWorkbench 共享 TapRegion + 源码模式 touchSlop 防误弹键盘
  // =========================================================================
  group('E9 ComposerWorkbench 与源码模式手势交接（P1-25）', () {
    testWidgets('ComposerWorkbench 抽屉与正文共享 toolsAnchor TapRegion，点正文不触发 onTapOutside 互殴', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final anchor = ComposerToolsAnchor();
      addTearDown(anchor.dispose);
      var bodyTapCount = 0;

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            locale: const Locale('zh'),
            navigatorKey: navigatorKey,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  GestureDetector(
                    key: const ValueKey('outside-header'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: const SizedBox(
                      height: 80,
                      width: double.infinity,
                    ),
                  ),
                  Expanded(
                    child: TapRegion(
                      groupId: anchor,
                      child: GestureDetector(
                        key: const ValueKey('shared-body-area'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          bodyTapCount++;
                          if (anchor.presenting) anchor.collapse();
                        },
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                  ComposerWorkbench(
                    toolsAnchor: anchor,
                    controls: const [],
                    tools: const SizedBox(height: 44),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 展开抽屉
      anchor.expand([
        ComposerToolAction(
          id: 'bold',
          label: '粗体',
          icon: const Icon(Icons.format_bold),
          run: () {},
        ),
      ], const []);
      await tester.pumpAndSettle();
      expect(anchor.expanded, isTrue);

      // 点击共享 TapRegion 的正文区：不应被 workbench onTapOutside 抢调 dismiss(restoreInput=false)
      await tester.tap(find.byKey(const ValueKey('shared-body-area')));
      await tester.pump();
      expect(bodyTapCount, 1);
      expect(anchor.expanded, isFalse);
      expect(
        anchor.restoreInput,
        isTrue,
        reason: '点正文应走 collapse(restoreInput=true) 而非被 onTapOutside 抢调 dismiss(false)',
      );
      await tester.pumpAndSettle();

      // 再次展开抽屉，点击外部顶栏区域：应正常触发 onTapOutside → dismiss(restoreInput=false)
      anchor.expand([
        ComposerToolAction(
          id: 'bold',
          label: '粗体',
          icon: const Icon(Icons.format_bold),
          run: () {},
        ),
      ], const []);
      await tester.pumpAndSettle();
      expect(anchor.expanded, isTrue);

      await tester.tap(find.byKey(const ValueKey('outside-header')));
      await tester.pump();
      expect(anchor.expanded, isFalse);
      expect(
        anchor.restoreInput,
        isFalse,
        reason: '点抽屉与正文外的外部区域仍应通过 onTapOutside 静默 dismiss',
      );
      await tester.pumpAndSettle();
    });

    testWidgets('MarkdownEditor 源码模式：工具抽屉展开时滑动正文静默 dismiss 不弹键盘，轻点正文才 collapse 恢复输入', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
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
      final controller = TextEditingController(
        text: List.generate(30, (i) => '源码正文第 $i 行内容').join('\n'),
      );
      addTearDown(controller.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      final editorKey = GlobalKey<MarkdownEditorState>();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            emojiGroupsProvider.overrideWith(
              (ref) => Stream.value(<String, List<Emoji>>{}),
            ),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              navigatorKey: navigatorKey,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: Scaffold(
                body: MediaQuery(
                  data: const MediaQueryData(
                    size: Size(390, 760),
                    gestureSettings: DeviceGestureSettings(touchSlop: 8),
                  ),
                  child: MarkdownEditor(
                    key: editorKey,
                    controller: controller,
                    focusNode: focusNode,
                    expands: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 展开工具抽屉
      final toolsFuture = editorKey.currentState!.showTools();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-tools-grid-region')), findsOneWidget);

      // 在源码正文区向上分步滑动超过 touchSlop(8)：应静默 dismiss 抽屉而不弹键盘
      final bodyField = find.byType(TextField);
      final start = tester.getTopLeft(bodyField) + const Offset(40, 80);
      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(0, -12));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      await toolsFuture;

      expect(
        find.byKey(const ValueKey('composer-tools-grid-region')),
        findsNothing,
        reason: '滑动正文超过 touchSlop 应静默 dismiss 收起抽屉',
      );
      expect(
        focusNode.hasFocus,
        isFalse,
        reason: '滑动阅读源码正文绝不能误调用 resumeEditing 强抢焦点弹键盘',
      );

      // 再次展开工具抽屉并轻点正文（移动 <= touchSlop）：应走 collapse + resumeEditing 恢复输入聚焦
      final toolsFuture2 = editorKey.currentState!.showTools();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-tools-grid-region')), findsOneWidget);

      await tester.tapAt(tester.getTopLeft(bodyField) + const Offset(40, 40));
      await tester.pumpAndSettle();
      await toolsFuture2;

      expect(
        find.byKey(const ValueKey('composer-tools-grid-region')),
        findsNothing,
      );
      expect(
        focusNode.hasFocus,
        isTrue,
        reason: '轻点源码正文应恢复编辑焦点',
      );
    });
  });
}
