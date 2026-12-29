import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_block_hover.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_chrome.dart';
import 'package:fluxdo_render/editor.dart';

void main() {
  group('ComposerBlockHover 转场缩放与局部坐标对齐', () {
    testWidgets('通过 ModalComposerPageRoute 入场且自动聚焦首行时，加号把手不偏移', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = true;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = EditorState(
        blocks: [
          TextBlock(id: 'empty_p', content: EditableTextContent(text: '')),
        ],
      );
      addTearDown(state.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      final actions = FluxdoEditorContentActions();
      final navigatorKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          home: const FluxScaffold(body: SizedBox.expand()),
        ),
      );

      // 模拟创建话题页通过 ModalComposerPageRoute（0.92 → 1.0 居中缩放）入场，
      // 且桌面端正文首帧 autofocus 立即触发把手定位。
      navigatorKey.currentState!.push<void>(
        ModalComposerPageRoute(
          builder: (_) => FluxScaffold(
            body: ComposerReadingGutter(
              leading: ComposerBlockHover.gutterFor(1200, desktop: true),
              trailing: ComposerBlockHover.gutterFor(1200, desktop: true),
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 120),
                      ComposerReadingPadding(
                        child: FluxdoEditor(
                          state: state,
                          autofocus: true,
                          focusNode: focusNode,
                          contentActions: actions,
                          emptyParagraphHint: '正文内容',
                          onObjectSelectionChanged: (_) {},
                          onObjectMenuRequested: (_) {},
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // 首帧（scale = 0.92）挂载路由，随后逐帧推进穿过 170ms 缩放转场
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));

      final handleFinder = find.byKey(
        const ValueKey('composer-block-hover-handle-position'),
      );
      expect(find.byKey(const ValueKey('composer-block-add')), findsOneWidget);

      // 转场中（scale < 1.0）加号把手即应位于正文左侧，而非压到首字
      final midBlockRect = actions.objectBounds(
        const EditorBlockTarget('empty_p'),
      )!;
      final midHandleRect = tester.getRect(handleFinder);
      expect(
        midHandleRect.right,
        lessThan(midBlockRect.left),
        reason: '转场缩放期间加号把手也应保持在正文左侧，不能向右偏移压住正文',
      );

      // 推进至转场完全结束（scale = 1.0），不触发任何额外悬停/输入/滚动
      await tester.pumpAndSettle();

      final blockRect = actions.objectBounds(
        const EditorBlockTarget('empty_p'),
      )!;
      final handleRect = tester.getRect(handleFinder);

      expect(
        handleRect.right,
        closeTo(blockRect.left - 8, 1.0),
        reason: '加号把手应稳定落在正文左侧 8px 间距处，不得压到光标或首字',
      );
      expect(
        handleRect.top,
        closeTo(blockRect.top + 4, 1.0),
        reason: '加号把手顶边应与空段落首行对齐，不得随缩放转场向下漂移',
      );
    });

    testWidgets('外层存在静态缩放变换时，把手仍与块在同一局部坐标系内对齐', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = EditorState(
        blocks: [
          TextBlock(id: 'empty_p', content: EditableTextContent(text: '')),
        ],
      );
      addTearDown(state.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      final actions = FluxdoEditorContentActions();

      await tester.pumpWidget(
        AppWindow(
          home: Transform.scale(
            scale: 0.92,
            child: FluxScaffold(
              body: ComposerReadingGutter(
                leading: ComposerBlockHover.gutterFor(1200, desktop: true),
                trailing: ComposerBlockHover.gutterFor(1200, desktop: true),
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 120),
                        ComposerReadingPadding(
                          child: FluxdoEditor(
                            state: state,
                            autofocus: true,
                            focusNode: focusNode,
                            contentActions: actions,
                            emptyParagraphHint: '正文内容',
                            onObjectSelectionChanged: (_) {},
                            onObjectMenuRequested: (_) {},
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final blockRect = actions.objectBounds(
        const EditorBlockTarget('empty_p'),
      )!;
      final handleFinder = find.byKey(
        const ValueKey('composer-block-hover-handle-position'),
      );
      final handleRect = tester.getRect(handleFinder);

      // 外层统一缩放 0.92 时，屏幕空间上的间距也应等比缩放为 8 * 0.92 与 4 * 0.92
      expect(handleRect.right, closeTo(blockRect.left - 8 * 0.92, 1.0));
      expect(handleRect.top, closeTo(blockRect.top + 4 * 0.92, 1.0));
    });
  });
}
