import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_anchor.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';

import 'composer_interaction_test.dart' show pumpApp;

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final cancel in [false, true]) {
      testWidgets('工具接管键盘空间，上拉反向与回键盘连续 $platform cancel=$cancel', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 760);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        tester.view.viewPadding = const FakeViewPadding(bottom: 20);
        addTearDown(tester.view.reset);
        final calls = <MethodCall>[];
        const native = MethodChannel('com.fluxdo/interactive_keyboard');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (
          call,
        ) async {
          calls.add(call);
          if (call.method == 'begin') {
            return {'supported': true, 'height': 300.0};
          }
          if (call.method == 'end') {
            tester.view.viewInsets = FakeViewPadding(
              bottom: (call.arguments as Map)['dismiss'] == true ? 0 : 300,
            );
          }
          return null;
        });
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.textInput,
          (call) async {
            calls.add(call);
            if (call.method ==
                'TextInput.onPointerMoveForInteractiveKeyboard') {
              tester.view.viewInsets = const FakeViewPadding();
            }
            if (call.method == 'TextInput.onPointerUpForInteractiveKeyboard') {
              final y = (call.arguments as Map)['pointerY'] as double;
              tester.view.viewInsets = FakeViewPadding(
                bottom: y > 760 ? 0 : 300,
              );
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            native,
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.textInput,
            null,
          );
        });
        final text = TextEditingController(text: 'draft stays here')
          ..selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        final focus = FocusNode();
        final anchor = ComposerToolsAnchor();
        var resumes = 0;
        await pumpApp(
          tester,
          FluxScaffold(
            resizeToAvoidBottomInset: false,
            body: Builder(
              builder: (context) => ComposerEditorLayout(
                onResumeKeyboard: () {
                  resumes++;
                  SystemChannels.textInput.invokeMethod<void>('TextInput.show');
                },
                bodyBuilder: (_, _, _) => SizedBox.expand(
                  key: const ValueKey('draft-viewport'),
                  child: FluxTextField(controller: text, focusNode: focus),
                ),
                toolbar: ComposerWorkbench(
                  toolsAnchor: anchor,
                  onExpandTools: () => showComposerTools(context, [
                    ComposerToolAction(
                      id: 'bold',
                      label: '粗体',
                      icon: const Icon(Symbols.format_bold),
                      run: () {},
                    ),
                  ], anchor: anchor),
                  controls: const [],
                  tools: const SizedBox(height: 48),
                ),
                panel: const ComposerKeyboardSpace(),
              ),
            ),
          ),
          desktop: false,
        );
        focus.requestFocus();
        await tester.pump();
        final selection = text.selection;
        final handle = find.byKey(const ValueKey('composer-tools-handle'));
        final island = find.byKey(const ValueKey('composer-workbench'));
        final space = find.byKey(const ValueKey('composer-keyboard-space'));
        final body = find.byKey(const ValueKey('draft-viewport'));
        final initialBody = tester.getRect(body);
        final initialIsland = tester.getRect(island);
        final gesture = await tester.startGesture(tester.getCenter(handle));
        await gesture.moveBy(const Offset(0, -24));
        await tester.pump();
        await gesture.moveBy(const Offset(0, -28));
        await tester.pump();
        await tester.pump();
        final first = tester.getRect(island);
        final placeholder = find.descendant(
          of: space,
          matching: find.byType(ColoredBox),
        );
        expect(
          tester.widget<ColoredBox>(placeholder).color,
          FluxTheme.of(tester.element(island)).colors.blurTint,
          reason: '系统键盘先移开时应露出面板底色',
        );
        expect(first.top, lessThan(initialIsland.top));
        expect(
          first.bottom,
          greaterThan(initialIsland.bottom),
          reason: '下沿接住键盘让出的空间',
        );
        expect(tester.getRect(body), initialBody, reason: '交接不重新布局正文');
        await gesture.moveBy(const Offset(0, -12));
        await tester.pump();
        expect(
          first.top - tester.getRect(island).top,
          closeTo(12, .5),
          reason: '上沿在受限距离内一比一跟手',
        );
        await gesture.moveBy(const Offset(0, 12));
        await tester.pump();
        expect(tester.getRect(island).top, closeTo(first.top, .5));
        if (cancel) {
          await gesture.cancel();
        } else {
          await gesture.moveBy(const Offset(0, -200));
          await tester.pump();
          expect(
            calls.where(
              (c) =>
                  c.method == 'end' ||
                  c.method == 'TextInput.onPointerUpForInteractiveKeyboard',
            ),
            isEmpty,
            reason: '手指未松开时，即使拖到终点也保留反向控制权',
          );
          // 原生键盘仍有控制权，但面板背景此时就应接管手势区。
          final surface = find.byKey(const ValueKey('composer-island-surface'));
          final toolbar = find.byKey(const ValueKey('composer-toolbar-region'));
          final toolbarRect = tester.getRect(toolbar);
          void checkDocked() {
            expect(tester.getRect(surface).bottom, 760);
            expect(tester.getSize(space).height, 0);
            expect(tester.getRect(toolbar), toolbarRect);
            expect(toolbarRect.bottom, lessThanOrEqualTo(760 - 20));
            expect(tester.getRect(body), initialBody);
          }

          checkDocked();
          await gesture.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          checkDocked();
          await tester.pump(const Duration(milliseconds: 220));
          checkDocked();
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
        expect(text.text, 'draft stays here');
        expect(text.selection, selection);
        expect(focus.hasFocus, isTrue);
        expect(tester.getRect(body), initialBody);
        if (cancel) {
          expect(anchor.presenting, isFalse);
          expect(tester.getSize(space).height, 300);
          expect(tester.getRect(island), initialIsland);
        } else {
          expect(anchor.presenting, isTrue);
          expect(tester.getSize(space).height, 0);
          expect(
            tester.getRect(island).top,
            greaterThan(160),
            reason: '展开后仍有正文空间',
          );
          anchor.collapse();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(resumes, 1);
          expect(anchor.presenting, isTrue, reason: '键盘回报前保留工具占位');
          final beforeReturn = tester.getRect(island);
          for (final height in [60.0, 180.0, 300.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: height);
            await tester.pump();
            await tester.pump();
            expect(
              tester.getRect(island).top,
              closeTo(beforeReturn.top, .5),
              reason: '键盘上升和工具缩短互相补偿',
            );
          }
          await tester.pump();
          expect(anchor.presenting, isFalse);
          expect(tester.getRect(island), initialIsland);
          expect(tester.getRect(body), initialBody);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        text.dispose();
        focus.dispose();
        anchor.dispose();
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }
  for (final size in [const Size(375, 667), const Size(760, 390)]) {
    testWidgets('小屏和横屏接管、表情切换与键盘不可用兜底 size=$size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      tester.view.viewPadding = const FakeViewPadding(bottom: 20);
      addTearDown(tester.view.reset);
      const native = MethodChannel('com.fluxdo/interactive_keyboard');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (
        call,
      ) async {
        return call.method == 'begin' ? {'supported': false} : null;
      });
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        (call) async {
          calls.add(call);
          if (call.method == 'TextInput.hide') {
            tester.view.viewInsets = const FakeViewPadding();
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          native,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.textInput,
          null,
        );
      });
      final anchor = ComposerToolsAnchor();
      late StateSetter rebuild;
      var emoji = false;
      var resumes = 0;
      await pumpApp(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                textScaler: TextScaler.linear(size.width < 400 ? 3 : 1),
              ),
              child: FluxScaffold(
                resizeToAvoidBottomInset: false,
                appBar: FluxPageBar(title: const Text('写作')),
                body: Builder(
                  builder: (context) => ComposerEditorLayout(
                    customPanelVisible: emoji,
                    onResumeKeyboard: () => resumes++,
                    bodyBuilder: (_, _, _) => const SizedBox.expand(),
                    toolbar: ComposerWorkbench(
                      toolsAnchor: anchor,
                      onExpandTools: () {
                        rebuild(() => emoji = false);
                        showComposerTools(context, [
                          ComposerToolAction(
                            id: 'bold',
                            label: '粗体',
                            icon: const Icon(Symbols.format_bold),
                            run: () {},
                          ),
                        ], anchor: anchor);
                      },
                      controls: const [],
                      tools: const SizedBox(height: 48),
                    ),
                    panel: emoji
                        ? const SizedBox(
                            height: 200,
                            child: ColoredBox(color: FluxSwatches.blue),
                          )
                        : const ComposerKeyboardSpace(),
                  ),
                ),
              ),
            );
          },
        ),
        desktop: false,
      );
      final handle = find.byKey(const ValueKey('composer-tools-handle'));
      final island = find.byKey(const ValueKey('composer-workbench'));
      final space = find.byKey(const ValueKey('composer-keyboard-space'));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(anchor.expanded, isTrue);
      expect(tester.getSize(space).height, 0);
      expect(
        tester.getRect(island).top,
        greaterThanOrEqualTo(tester.getRect(find.byType(FluxPageBar)).bottom),
      );
      expect(
        calls.any((call) => call.method == 'TextInput.hide'),
        isTrue,
        reason: '不支持跟手控制时仍能完成切换',
      );
      tester.view.physicalSize = const Size(760, 240);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '旋转或分屏缩小视口时，正文约束不能变成负数');
      tester.view.physicalSize = size;
      await tester.pump();

      // 键盘尚未唤起时再次系统返回，应结束输入，不能留下空面板。
      anchor.collapse();
      await tester.pump();
      expect(resumes, 1);
      expect(anchor.presenting, isTrue);
      anchor.dismiss();
      await tester.pumpAndSettle();
      expect(anchor.presenting, isFalse);
      expect(tester.getSize(space).height, 0);

      // 从表情展开，再切回表情，共用同一块空间。
      rebuild(() => emoji = true);
      await tester.pumpAndSettle();
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(anchor.presenting, isTrue);
      rebuild(() => emoji = true);
      await tester.pump();
      anchor.dismiss();
      await tester.pumpAndSettle();
      expect(anchor.presenting, isFalse);
      expect(tester.getSize(space).height, 200);
      expect(resumes, 1, reason: '切回表情不唤起键盘');

      await tester.tap(handle);
      await tester.pumpAndSettle();
      anchor.collapse();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pumpAndSettle();
      expect(anchor.presenting, isFalse, reason: '键盘拒绝唤起时最终释放占位');
      expect(tester.getSize(space).height, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      anchor.dispose();
    });
  }

  testWidgets('表情切入工具抽屉后若软键盘弹起：不双倍算账且自动收起工具抽屉让位', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.viewPadding = const FakeViewPadding(bottom: 20);
    addTearDown(tester.view.reset);

    const native = MethodChannel('com.fluxdo/interactive_keyboard');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      native,
      (call) async => call.method == 'begin' ? {'supported': false} : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        native,
        null,
      ),
    );

    final anchor = ComposerToolsAnchor();
    late StateSetter rebuild;
    var emoji = true;
    double? heldHeight;
    await pumpApp(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return FluxScaffold(
            resizeToAvoidBottomInset: false,
            appBar: FluxPageBar(title: const Text('创建话题')),
            body: Builder(
              builder: (context) => ComposerEditorLayout(
                customPanelVisible: emoji,
                heldKeyboardHeight: heldHeight,
                bodyBuilder: (_, _, _) => const SizedBox.expand(),
                toolbar: ComposerWorkbench(
                  toolsAnchor: anchor,
                  onExpandTools: () {
                    rebuild(() {
                      emoji = false;
                      // 模拟表情切回键盘过渡锁高尚未清空的极端交叉场景
                      heldHeight = 300;
                    });
                    showComposerTools(context, [
                      ComposerToolAction(
                        id: 'bold',
                        label: '粗体',
                        icon: const Icon(Symbols.format_bold),
                        run: () {},
                      ),
                    ], anchor: anchor);
                  },
                  controls: const [],
                  tools: const SizedBox(height: 48),
                ),
                panel: emoji
                    ? const SizedBox(
                        height: 300,
                        child: ColoredBox(color: FluxSwatches.blue),
                      )
                    : ComposerKeyboardSpace(heldHeight: heldHeight),
              ),
            ),
          );
        },
      ),
      desktop: false,
    );

    final handle = find.byKey(const ValueKey('composer-tools-handle'));
    final island = find.byKey(const ValueKey('composer-workbench'));
    final space = find.byKey(const ValueKey('composer-keyboard-space'));
    final appBarBottom = tester.getRect(find.byType(FluxPageBar)).bottom;

    // 1) 从表情面板展开工具抽屉：即使残留 heldKeyboardHeight，底部绝不双倍占位。
    await tester.tap(handle);
    await tester.pumpAndSettle();
    expect(anchor.expanded, isTrue);
    expect(tester.getSize(space).height, 0);
    expect(tester.getRect(island).top, greaterThan(appBarBottom + 40));

    // 2) 工具抽屉展开稳定后，模拟系统软键盘突然弹起 300dp：
    //    首帧绝不与工具抽屉双倍叠高顶到 AppBar，随后自动收起工具抽屉回到纯键盘态！
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(
      tester.getRect(island).top,
      greaterThan(appBarBottom + 40),
      reason: '键盘弹起首帧不得与工具抽屉双倍算账顶爆顶部区域',
    );
    await tester.pumpAndSettle();
    expect(anchor.presenting, isFalse, reason: '键盘弹起后工具抽屉必须自动收起让位');
    expect(tester.getSize(space).height, 300);
    expect(tester.getRect(island).top, greaterThan(appBarBottom + 100));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    anchor.dispose();
  });

  testWidgets('工具抽屉退出内联搜索时收起键盘，不与工具网格叠在一起', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.viewPadding = const FakeViewPadding(bottom: 20);
    addTearDown(tester.view.reset);

    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        calls.add(call);
        if (call.method == 'TextInput.show') {
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        } else if (call.method == 'TextInput.hide') {
          tester.view.viewInsets = const FakeViewPadding();
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      ),
    );

    final anchor = ComposerToolsAnchor();
    await pumpApp(
      tester,
      FluxScaffold(
        resizeToAvoidBottomInset: false,
        body: Builder(
          builder: (context) => ComposerEditorLayout(
            bodyBuilder: (_, _, _) => const SizedBox.expand(),
            toolbar: ComposerWorkbench(
              toolsAnchor: anchor,
              onExpandTools: () => showComposerTools(context, [
                ComposerToolAction(
                  id: 'bold',
                  label: '粗体',
                  icon: const Icon(Symbols.format_bold),
                  run: () {},
                ),
              ], anchor: anchor),
              controls: const [],
              tools: ComposerCompactTools(
                anchor: anchor,
                onSearch: () {},
                child: const SizedBox(width: double.infinity, height: 48),
              ),
            ),
            panel: const ComposerKeyboardSpace(),
          ),
        ),
      ),
      desktop: false,
    );

    await tester.tap(find.byKey(const ValueKey('composer-tools-handle')));
    await tester.pumpAndSettle();
    expect(anchor.expanded, isTrue);

    // 打开内联工具搜索 → 搜索键盘弹起，工具抽屉保持展开。
    anchor.setSearching(true);
    await tester.pump();
    await tester.pump();
    expect(anchor.searching, isTrue);
    expect(tester.view.viewInsets.bottom, 300);
    expect(anchor.expanded, isTrue);

    // 退出内联搜索 → 完整收尾后总计恰好发送 1 次 TextInput.hide，工具抽屉回到正常无键盘态。
    calls.clear();
    anchor.setSearching(false);
    await tester.pumpAndSettle();
    expect(anchor.searching, isFalse);
    expect(anchor.expanded, isTrue);
    expect(calls.where((c) => c.method == 'TextInput.hide').length, 1);
    expect(
      tester.getSize(find.byKey(const ValueKey('composer-keyboard-space'))).height,
      0,
    );

    // 浮动键盘场景（底部 viewInsets 始终为 0）：
    // 点 ×、按 Esc、直接 setSearching(false) 以及无活跃输入连接时退出，
    // 完整收尾后 TextInput.hide 总数均必须严格等于 1 且抽屉保持展开。
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        calls.add(call);
        return null;
      },
    );

    // 1) 点 × 取消按钮退出搜索
    anchor.setSearching(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.view.viewInsets.bottom, 0);
    calls.clear();
    await tester.tap(find.byTooltip(S.current.common_cancel));
    await tester.pumpAndSettle();
    expect(anchor.searching, isFalse);
    expect(anchor.expanded, isTrue);
    expect(
      calls.where((c) => c.method == 'TextInput.hide').length,
      1,
      reason: '浮动键盘下点 × 取消搜索收尾总计应恰好发 1 次 TextInput.hide',
    );

    // 2) 按 Escape 键退出搜索
    anchor.setSearching(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    calls.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(anchor.searching, isFalse);
    expect(anchor.expanded, isTrue);
    expect(
      calls.where((c) => c.method == 'TextInput.hide').length,
      1,
      reason: '浮动键盘下按 Esc 退出搜索收尾总计应恰好发 1 次 TextInput.hide',
    );

    // 3) 直接调用 setSearching(false) 退出搜索
    anchor.setSearching(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    calls.clear();
    anchor.setSearching(false);
    await tester.pumpAndSettle();
    expect(anchor.searching, isFalse);
    expect(anchor.expanded, isTrue);
    expect(
      calls.where((c) => c.method == 'TextInput.hide').length,
      1,
      reason: '浮动键盘下 setSearching(false) 收尾总计应恰好发 1 次 TextInput.hide',
    );

    // 4) 搜索框已无活跃输入连接可关闭时退出搜索：由工作台兜底补发恰好 1 次 TextInput.hide。
    anchor.setSearching(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(anchor.hasActiveSearchInput, isFalse);
    calls.clear();
    anchor.setSearching(false);
    await tester.pumpAndSettle();
    expect(anchor.searching, isFalse);
    expect(anchor.expanded, isTrue);
    expect(
      calls.where((c) => c.method == 'TextInput.hide').length,
      1,
      reason: '无活跃输入连接可关闭时工作台应兜底补发恰好 1 次 TextInput.hide',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    anchor.dispose();
  });

  testWidgets('无键盘态上拖工具期间迟到软键盘升起，松手确立展开后压制键盘不叠高', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.viewPadding = const FakeViewPadding(bottom: 20);
    addTearDown(tester.view.reset);

    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        calls.add(call);
        if (call.method == 'TextInput.hide') {
          tester.view.viewInsets = const FakeViewPadding();
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      ),
    );

    final anchor = ComposerToolsAnchor();
    await pumpApp(
      tester,
      FluxScaffold(
        resizeToAvoidBottomInset: false,
        appBar: FluxPageBar(title: const Text('创建话题')),
        body: Builder(
          builder: (context) => ComposerEditorLayout(
            bodyBuilder: (_, _, _) => const SizedBox.expand(),
            toolbar: ComposerWorkbench(
              toolsAnchor: anchor,
              onExpandTools: () => showComposerTools(context, [
                ComposerToolAction(
                  id: 'bold',
                  label: '粗体',
                  icon: const Icon(Symbols.format_bold),
                  run: () {},
                ),
              ], anchor: anchor),
              controls: const [],
              tools: const SizedBox(width: double.infinity, height: 48),
            ),
            panel: const ComposerKeyboardSpace(),
          ),
        ),
      ),
      desktop: false,
    );

    final handle = find.byKey(const ValueKey('composer-tools-handle'));
    final island = find.byKey(const ValueKey('composer-workbench'));
    final space = find.byKey(const ValueKey('composer-keyboard-space'));
    final appBarBottom = tester.getRect(find.byType(FluxPageBar)).bottom;

    // 1) 从无键盘态(inset=0)按住顶部横杠向上拖超过展开阈值(progress > 0.16)，手指保持按下。
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(anchor.presenting, isTrue);

    // 2) 手指仍按住期间，迟到的系统软键盘升起至 120dp。
    calls.clear();
    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    await tester.pump();

    // 3) 松手确立展开：必须压制拖拽期间冒出的键盘，工具抽屉正常完成展开且不叠高。
    await gesture.up();
    await tester.pump();
    expect(
      calls.where((c) => c.method == 'TextInput.hide').length,
      1,
      reason: '拖拽期间出现迟到软键盘且松手确立展开时必须补发 TextInput.hide 压制键盘',
    );
    await tester.pumpAndSettle();
    expect(anchor.expanded, isTrue);
    expect(tester.getSize(space).height, 0);
    expect(tester.getRect(island).top, greaterThan(appBarBottom + 40));

    // 4) 稳定展开后若软键盘再次从 0 弹起至 300dp：自动收起工具抽屉让位给软键盘。
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(anchor.presenting, isFalse);
    expect(tester.getSize(space).height, 300);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    anchor.dispose();
  });

  testWidgets('Android 快速上拖松手在控制权待定期间延续已拖高度不回弹一帧', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.view.viewPadding = const FakeViewPadding(bottom: 20);
    addTearDown(tester.view.reset);

    final pendingBegin = Completer<Map<String, dynamic>>();
    const native = MethodChannel('com.fluxdo/interactive_keyboard');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (
      call,
    ) async {
      if (call.method == 'begin') return pendingBegin.future;
      return null;
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        if (call.method == 'TextInput.hide') {
          tester.view.viewInsets = const FakeViewPadding();
        }
        return null;
      },
    );
    addTearDown(() {
      if (!pendingBegin.isCompleted) pendingBegin.complete({'supported': false});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        native,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      );
    });

    final anchor = ComposerToolsAnchor();
    await pumpApp(
      tester,
      FluxScaffold(
        resizeToAvoidBottomInset: false,
        body: Builder(
          builder: (context) => ComposerEditorLayout(
            bodyBuilder: (_, _, _) => const SizedBox.expand(),
            toolbar: ComposerWorkbench(
              toolsAnchor: anchor,
              onExpandTools: () => showComposerTools(context, [
                ComposerToolAction(
                  id: 'bold',
                  label: '粗体',
                  icon: const Icon(Symbols.format_bold),
                  run: () {},
                ),
              ], anchor: anchor),
              controls: const [],
              tools: const SizedBox(height: 48),
            ),
            panel: const ComposerKeyboardSpace(),
          ),
        ),
      ),
      desktop: false,
    );

    final handle = find.byKey(const ValueKey('composer-tools-handle'));
    final island = find.byKey(const ValueKey('composer-workbench'));
    final initialHeight = tester.getSize(island).height;

    // 按住顶部横杠向上拖超过展开阈值，控制权尚未授予，但浮岛已跟手拉出高度。
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    final heightBeforeUp = tester.getSize(island).height;
    expect(heightBeforeUp, greaterThan(initialHeight + 20));

    // 松手后控制权仍待定：紧邻两帧绝不能回弹回 initialHeight！
    await gesture.up();
    await tester.pump();
    final heightFrame1 = tester.getSize(island).height;
    expect(
      heightFrame1,
      greaterThanOrEqualTo(heightBeforeUp - 0.5),
      reason: '上拖松手首帧应保留手指刚拖出的高度，不得因等待控制权回弹一帧',
    );
    await tester.pump(const Duration(milliseconds: 16));
    final heightFrame2 = tester.getSize(island).height;
    expect(
      heightFrame2,
      greaterThanOrEqualTo(heightFrame1 - 0.5),
      reason: '上拖松手次帧应继续向目标展开，不得回弹',
    );

    // 160ms 超时退回系统动画并收起键盘后完整展开。
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(anchor.expanded, isTrue);
    expect(tester.getSize(island).height, greaterThan(initialHeight + 200));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    anchor.dispose();
  });

  testWidgets('Android 点按展开等待控制权期间不提前撑出空白空壳，超时退回后正常展开', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.view.viewPadding = const FakeViewPadding(bottom: 20);
    addTearDown(tester.view.reset);

    final pendingBegin = Completer<Map<String, dynamic>>();
    const native = MethodChannel('com.fluxdo/interactive_keyboard');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (
      call,
    ) async {
      if (call.method == 'begin') return pendingBegin.future;
      return null;
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        if (call.method == 'TextInput.hide') {
          tester.view.viewInsets = const FakeViewPadding();
        }
        return null;
      },
    );
    addTearDown(() {
      if (!pendingBegin.isCompleted) pendingBegin.complete({'supported': false});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        native,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      );
    });

    final anchor = ComposerToolsAnchor();
    await pumpApp(
      tester,
      FluxScaffold(
        resizeToAvoidBottomInset: false,
        body: Builder(
          builder: (context) => ComposerEditorLayout(
            bodyBuilder: (_, _, _) => const SizedBox.expand(),
            toolbar: ComposerWorkbench(
              toolsAnchor: anchor,
              onExpandTools: () => showComposerTools(context, [
                ComposerToolAction(
                  id: 'bold',
                  label: '粗体',
                  icon: const Icon(Symbols.format_bold),
                  run: () {},
                ),
              ], anchor: anchor),
              controls: const [],
              tools: const SizedBox(height: 48),
            ),
            panel: const ComposerKeyboardSpace(),
          ),
        ),
      ),
      desktop: false,
    );

    final handle = find.byKey(const ValueKey('composer-tools-handle'));
    final island = find.byKey(const ValueKey('composer-workbench'));
    final initialHeight = tester.getSize(island).height;

    // 点按展开：原生 begin 尚未答复（< 160ms）期间键盘没动，浮岛高度不得提前撑出空壳！
    await tester.tap(handle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      tester.getSize(island).height,
      closeTo(initialHeight, 0.5),
      reason: '点按展开等待 Android IME 控制权期间，键盘未退前不得先用 _mobileLift 撑出空灰条',
    );

    // 160ms 超时退回系统动画并收起键盘后，工具抽屉完整展开。
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(anchor.expanded, isTrue);
    expect(tester.getSize(island).height, greaterThan(initialHeight + 200));
    expect(
      tester.getSize(find.byKey(const ValueKey('composer-keyboard-space'))).height,
      0,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    anchor.dispose();
  });
}
