import 'dart:ui' show GestureSettings;

import 'package:common_ui/common_ui.dart'
    show DirectionalHorizontalDragGestureRecognizer;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_keyboard_dismiss.dart';
import 'package:fluxdo/widgets/markdown_editor/cursor_swipe_control.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrapApp(Widget body) => TranslationProvider(
  child: MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: AppLocaleUtils.supportedLocales,
    home: Scaffold(body: body),
  ),
);

void main() {
  group('E10 (P2-07②): 真实 DirectionalHorizontalDragGestureRecognizer 联调', () {
    testWidgets(
      'Android 未聚焦单指右滑让路 common_ui 侧滑返回，已聚焦右滑移光标',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      (tester) async {
        tester.view.gestureSettings = GestureSettings(
          physicalTouchSlop: 8 * tester.view.devicePixelRatio,
        );
        addTearDown(tester.view.resetGestureSettings);

        final focus = FocusNode(debugLabel: 'host-android-editor');
        final state = EditorState.fromTexts(['hello world sample text']);
        addTearDown(() {
          focus.dispose();
          state.dispose();
        });

        var outerStarts = 0;
        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (ctx) => RawGestureDetector(
                behavior: HitTestBehavior.translucent,
                gestures: {
                  DirectionalHorizontalDragGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        DirectionalHorizontalDragGestureRecognizer
                      >(
                        () => DirectionalHorizontalDragGestureRecognizer(
                          debugOwner: 'route-back',
                        ),
                        (r) => r
                          ..startDirection = AxisDirection.right
                          ..gestureSettings = MediaQuery.maybeGestureSettingsOf(
                            ctx,
                          )
                          ..onStart = (_) {
                            outerStarts++;
                          },
                      ),
                },
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: FluxdoEditor(state: state, focusNode: focus),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final para = tester.getRect(find.textContaining('hello').first);
        final start = Offset(para.left + 12, para.center.dy);

        // 未聚焦分步右滑 → 真实 DirectionalHorizontalDragGestureRecognizer 胜出
        final g = await tester.startGesture(
          start,
          kind: PointerDeviceKind.touch,
        );
        for (var i = 0; i < 6; i++) {
          await g.moveBy(const Offset(6, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await tester.pump();

        expect(outerStarts, 1);
        expect(focus.hasPrimaryFocus, isFalse);
        expect(state.selection, isNull);

        // 轻点聚焦后等待越过双击窗再右滑 → 编辑器接管移动光标，外层不触发
        await tester.tapAt(start, kind: PointerDeviceKind.touch);
        await tester.pump();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        await tester.pump(const Duration(milliseconds: 500));

        outerStarts = 0;
        final beforeOff = state.selection!.extent.offset;
        final g2 = await tester.startGesture(
          start,
          kind: PointerDeviceKind.touch,
        );
        for (var i = 0; i < 8; i++) {
          await g2.moveBy(const Offset(10, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g2.up();
        await tester.pump();

        expect(outerStarts, 0);
        expect(state.selection!.extent.offset, greaterThan(beforeOff));
      },
    );
  });

  group('E10 (P2-07③): CursorSwipeControl 隔离 PointerCancelEvent', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(const {
        'cursor_swipe_hint_move_left': 0,
        'cursor_swipe_hint_select_left': 0,
      });
    });

    testWidgets('菜单模式收到 PointerCancelEvent 不误弹快捷方向菜单，正常点击仍弹出', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: CursorSwipeControl(
              onMove: (_, {required extend}) {},
              onMoveVertical: (_, {required extend}) {},
            ),
          ),
        ),
      );
      await tester.pump();

      final knob = tester.getCenter(
        find.byKey(const ValueKey('cursor-swipe-knob')),
      );
      final canceled = await tester.startGesture(
        knob,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      await canceled.cancel();
      await tester.pumpAndSettle();

      expect(
        find.byType(PopupMenuItem<int>),
        findsNothing,
        reason: 'PointerCancelEvent 绝不得误弹方向菜单',
      );

      // 正常单击松手仍弹出菜单
      await tester.tapAt(knob, kind: PointerDeviceKind.touch);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<int>), findsWidgets);
    });

    testWidgets('选择开关与指针模式收到 PointerCancelEvent 不翻转 _selecting，且正常收尾虚拟指针', (
      tester,
    ) async {
      final extendsLog = <bool>[];
      var pointerEnded = 0;
      await tester.pumpWidget(
        _wrapApp(
          Center(
            child: CursorSwipeControl(
              onPointerStart: ({required extend}) {
                extendsLog.add(extend);
                return true;
              },
              onPointerMove: (_) {},
              onPointerEnd: () => pointerEnded++,
            ),
          ),
        ),
      );
      await tester.pump();

      final knob = tester.getCenter(
        find.byKey(const ValueKey('cursor-swipe-knob')),
      );

      // 1. 未越过 tapSlop 时被系统取消 → 不翻转 _selecting（仍保持 false）
      final cancelTap = await tester.startGesture(
        knob,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      await cancelTap.cancel();
      await tester.pump();

      // 2. 开始拖动进入指针模式后被系统取消 → 必须调用 onPointerEnd 收尾，且 extend 仍为 false
      final cancelDrag = await tester.startGesture(
        knob,
        kind: PointerDeviceKind.touch,
      );
      await cancelDrag.moveBy(const Offset(24, 0));
      await tester.pump();
      await cancelDrag.cancel();
      await tester.pump();

      expect(extendsLog, [false], reason: '前置 cancel 不得把 _selecting 翻成 true');
      expect(pointerEnded, 1, reason: '拖动中被 cancel 仍须调 onPointerEnd 清理虚拟指针');

      // 3. 再次拖动确认第二次 cancel 也没翻转 _selecting
      final dragAfter = await tester.startGesture(
        knob,
        kind: PointerDeviceKind.touch,
      );
      await dragAfter.moveBy(const Offset(24, 0));
      await tester.pump();
      await dragAfter.up();
      await tester.pump();

      expect(extendsLog, [false, false]);
      expect(pointerEnded, 2);
    });
  });

  group('E9 (P3-01④): ComposerKeyboardDismissController 1.5px 方向死区防抖', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('下滑超阈值后松手前微抖 <=1.5px 仍关闭，真反向回拉 >1.5px 才回弹 ($platform)', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 760);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.reset);

        final calls = <MethodCall>[];
        const channel = MethodChannel('com.fluxdo/interactive_keyboard');
        Future<Object?> handle(MethodCall call) async {
          calls.add(call);
          return call.method == 'begin' ? {'supported': true} : null;
        }

        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, handle);
        messenger.setMockMethodCallHandler(SystemChannels.textInput, handle);
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(SystemChannels.textInput, null);
        });

        bool lastDismissResult() {
          if (platform == TargetPlatform.android) {
            final endCall = calls.lastWhere((c) => c.method == 'end');
            return (endCall.arguments as Map)['dismiss'] == true;
          }
          // iOS 结束时发送末次微移：dismiss 为 +0.1，回弹为 -0.1
          final moves = calls
              .where(
                (c) =>
                    c.method == 'TextInput.onPointerMoveForInteractiveKeyboard',
              )
              .toList();
          final up = calls.lastWhere(
            (c) => c.method == 'TextInput.onPointerUpForInteractiveKeyboard',
          );
          final prevY = (moves[moves.length - 2].arguments as Map)['pointerY']
              as num;
          final upY = (up.arguments as Map)['pointerY'] as num;
          return upY > prevY;
        }

        final controller = ComposerKeyboardDismissController(
          vsync: tester,
          platform: platform,
        );
        addTearDown(controller.dispose);

        // 1. 下滑 60px，松手前最后 1 帧微抖 -0.1px（<=1.5px 死区）→ 必须关闭键盘
        expect(controller.begin(tester.view), isTrue);
        await tester.pump();
        controller.update(60);
        await tester.pump();
        controller.update(-0.1);
        final end1 = controller.end(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 200));
        await end1;
        expect(lastDismissResult(), isTrue, reason: '-0.1px 微抖不得把键盘弹回');

        // 2. 下滑 60px，连续三帧小抖累计 1.2px（<=1.5px）→ 仍关闭键盘
        calls.clear();
        expect(controller.begin(tester.view), isTrue);
        await tester.pump();
        controller.update(60);
        await tester.pump();
        controller.update(-0.4);
        controller.update(-0.4);
        controller.update(-0.4);
        final end2 = controller.end(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 200));
        await end2;
        expect(lastDismissResult(), isTrue, reason: '累计 1.2px 仍在 1.5px 死区内');

        // 3. 下滑 60px 后缓慢回拉累计 2.0px（>1.5px）→ 判定反悔，回弹保留键盘
        calls.clear();
        expect(controller.begin(tester.view), isTrue);
        await tester.pump();
        controller.update(60);
        await tester.pump();
        controller.update(-1.0);
        controller.update(-1.0);
        final end3 = controller.end(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 200));
        await end3;
        expect(lastDismissResult(), isFalse, reason: '累计回拉超过 1.5px 应回弹保留键盘');

        // 4. 回拉触发向上趋势后再顺势下滑 2.0px（>1.5px）→ 重新判定关闭键盘
        calls.clear();
        expect(controller.begin(tester.view), isTrue);
        await tester.pump();
        controller.update(60);
        await tester.pump();
        controller.update(-3.0);
        controller.update(2.0);
        final end4 = controller.end(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 200));
        await end4;
        expect(lastDismissResult(), isTrue, reason: '重新下滑超 1.5px 应恢复关闭趋势');
      });
    }
  });
}
