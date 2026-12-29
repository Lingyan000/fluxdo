import 'dart:ui' show GestureSettings;

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> pumpCell(
    WidgetTester tester, {
    required bool enableLongPressMenu,
    UiShapes shapes = UiShapes.standard,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [aiSharedPreferencesProvider.overrideWithValue(prefs)],
        child: AppWindow(
          theme: FluxThemeData.standard(extensions: [shapes]),
          home: FluxScaffold(
            body: SwipeActionCell(
              enableLongPressMenu: enableLongPressMenu,
              trailingActions: [
                SwipeAction(
                  icon: Symbols.delete_outline,
                  color: FluxSwatches.red,
                  label: '删除',
                  onPressed: () {},
                ),
              ],
              child: const FluxListRow(
                title: Text('供应商'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('long press menu is shown when enabled', (tester) async {
    await pumpCell(tester, enableLongPressMenu: true);

    await tester.longPress(find.text('供应商'));
    await tester.pumpAndSettle();

    expect(find.text('删除'), findsOneWidget);
  });

  testWidgets('long press menu is not shown when disabled', (tester) async {
    await pumpCell(tester, enableLongPressMenu: false);

    await tester.longPress(find.text('供应商'));
    await tester.pumpAndSettle();

    expect(find.text('删除'), findsNothing);
  });

  testWidgets('sharp theme keeps swipe clip and card corners aligned',
      (tester) async {
    const shapes = UiShapes(scale: .2, max: 3);
    await pumpCell(tester, enableLongPressMenu: true, shapes: shapes);
    final clip = tester.widget<ClipRSuperellipse>(find
        .descendant(
            of: find.byType(SwipeActionCell),
            matching: find.byType(ClipRSuperellipse))
        .first);
    expect(clip.borderRadius, shapes.borderRadius(16));
    final card = tester.widget<FluxSurface>(find
        .descendant(
            of: find.byType(SwipeActionCell), matching: find.byType(FluxSurface))
        .first);
    expect((card.shape as RoundedSuperellipseBorder).borderRadius,
        clip.borderRadius);
    await tester.drag(
      find.byType(SwipeActionCell),
      const Offset(-150, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android 小触摸阈值下，斜向竖滑不拉出操作按钮且右滑不拦截外层手势，明确左滑可展开', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final list = ScrollController(initialScrollOffset: 100);
    addTearDown(list.dispose);
    var outerRightDragged = false;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [aiSharedPreferencesProvider.overrideWithValue(prefs)],
        child: AppWindow(
          home: FluxScaffold(
            body: RawGestureDetector(
              gestures: {
                DirectionalHorizontalDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      DirectionalHorizontalDragGestureRecognizer
                    >(
                      DirectionalHorizontalDragGestureRecognizer.new,
                      (instance) {
                        instance
                          ..gestureSettings = const DeviceGestureSettings(
                            touchSlop: 8,
                          )
                          ..startDirection = AxisDirection.right
                          ..onUpdate = (d) {
                            if ((d.primaryDelta ?? 0) > 0) {
                              outerRightDragged = true;
                            }
                          };
                      },
                    ),
              },
              child: SwipeActionScope(
                child: ListView.builder(
                  controller: list,
                  itemCount: 20,
                  itemBuilder: (_, index) => SwipeActionCell(
                    key: ValueKey('cell-$index'),
                    trailingActions: [
                      SwipeAction(
                        icon: Symbols.delete_outline,
                        color: FluxSwatches.red,
                        label: '删除',
                        onPressed: () {},
                      ),
                    ],
                    child: FluxListRow(title: Text('条目 $index')),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 2.4:1 斜向竖滑：由外层列表滚走，不拉出删除按钮。
    final before = list.offset;
    final target = tester.getCenter(find.text('条目 3'));
    final diagonal = await tester.startGesture(target);
    await diagonal.moveBy(const Offset(-12, -5));
    await diagonal.moveBy(const Offset(-12, -5));
    await diagonal.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(list.offset, greaterThan(before + 60));
    expect(find.text('删除'), findsNothing);
    await diagonal.cancel();
    await tester.pumpAndSettle();

    // 2. 折叠态向右滑：不拦截外层右滑手势（全屏返回）。
    final rightSwipe = await tester.startGesture(
      tester.getCenter(find.text('条目 5')),
    );
    await rightSwipe.moveBy(const Offset(28, 0));
    await rightSwipe.moveBy(const Offset(80, 0));
    await tester.pump();
    expect(outerRightDragged, isTrue);
    expect(find.text('删除'), findsNothing);
    await rightSwipe.up();
    await tester.pumpAndSettle();

    // 3. 明确向左滑：展开右侧删除按钮。
    final leftSwipe = await tester.startGesture(
      tester.getCenter(find.text('条目 5')),
    );
    await leftSwipe.moveBy(const Offset(-28, -4));
    await leftSwipe.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(find.text('删除'), findsOneWidget);
    await leftSwipe.up();
    await tester.pumpAndSettle();
  });

  group('L-P1-20 SwipeActionCell 动画与监听器泄漏回归', () {
    Future<void> pumpLeakCell(
      WidgetTester tester, {
      required VoidCallback onDelete,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 812);
      tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [aiSharedPreferencesProvider.overrideWithValue(prefs)],
          child: AppWindow(
            home: FluxScaffold(
              body: SwipeActionCell(
                trailingActions: [
                  SwipeAction(
                    icon: Symbols.delete_outline,
                    color: FluxSwatches.red,
                    label: '删除',
                    onPressed: onDelete,
                  ),
                ],
                child: const FluxListRow(title: Text('供应商卡片')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('多次侧滑展开与回弹不累积 CurvedAnimation，动画结束后零残留', (
      tester,
    ) async {
      await pumpLeakCell(tester, onDelete: () {});

      final createdSwipeCurves = <CurvedAnimation>[];
      final disposedSwipeCurves = <CurvedAnimation>{};

      void onAllocation(ObjectEvent event) {
        if (event is ObjectCreated &&
            event.object is CurvedAnimation &&
            (event.object as CurvedAnimation).curve == Curves.easeOutCubic) {
          createdSwipeCurves.add(event.object as CurvedAnimation);
        } else if (event is ObjectDisposed && event.object is CurvedAnimation) {
          disposedSwipeCurves.add(event.object as CurvedAnimation);
        }
      }

      FlutterMemoryAllocations.instance.addListener(onAllocation);
      addTearDown(
        () => FlutterMemoryAllocations.instance.removeListener(onAllocation),
      );

      final center = tester.getCenter(find.text('供应商卡片'));

      for (var i = 0; i < 6; i++) {
        // 左滑展开（无论起手 28px 是否计入 update，总位移均落在 42~70px：必展开到 -74 且不触发扩展）
        final openGesture = await tester.startGesture(center);
        await openGesture.moveBy(const Offset(-28, 0));
        await openGesture.moveBy(const Offset(-42, 0));
        await tester.pump();
        await openGesture.up();
        await tester.pumpAndSettle();

        expect(
          createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
          isEmpty,
        );

        // 右滑关闭回弹至 0（剩余位移 4~32px，必触发回弹动画到 0）
        final closeGesture = await tester.startGesture(center);
        await closeGesture.moveBy(const Offset(28, 0));
        await closeGesture.moveBy(const Offset(42, 0));
        await tester.pump();
        await closeGesture.up();
        await tester.pumpAndSettle();

        expect(
          createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
          isEmpty,
        );
      }

      expect(createdSwipeCurves.length, greaterThanOrEqualTo(12));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      expect(
        createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('全划回弹动画中途被手势打断时移除旧 statusListener，不误触发 onPressed', (
      tester,
    ) async {
      var triggerCount = 0;
      await pumpLeakCell(tester, onDelete: () => triggerCount++);

      final createdSwipeCurves = <CurvedAnimation>[];
      final disposedSwipeCurves = <CurvedAnimation>{};

      void onAllocation(ObjectEvent event) {
        if (event is ObjectCreated &&
            event.object is CurvedAnimation &&
            (event.object as CurvedAnimation).curve == Curves.easeOutCubic) {
          createdSwipeCurves.add(event.object as CurvedAnimation);
        } else if (event is ObjectDisposed && event.object is CurvedAnimation) {
          disposedSwipeCurves.add(event.object as CurvedAnimation);
        }
      }

      FlutterMemoryAllocations.instance.addListener(onAllocation);
      addTearDown(
        () => FlutterMemoryAllocations.instance.removeListener(onAllocation),
      );

      final center = tester.getCenter(find.text('供应商卡片'));

      // 1. 深度左滑超过 actionWidth(74) 触发扩展态，松手后启动带 onComplete 的回弹动画
      final expandGesture = await tester.startGesture(center);
      await expandGesture.moveBy(const Offset(-28, 0));
      await expandGesture.moveBy(const Offset(-120, 0));
      await tester.pump();
      await expandGesture.up();

      // 先 pump() 启动 Ticker 基准帧，再推进 120ms（总时长 300ms，此时动画进行到 40%，
      // _dragExtent 已从约 -120~-148 回弹到约 -26~-32，且尚未 completed）
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(triggerCount, 0);
      expect(
        createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
        hasLength(1),
      );

      // 2. 动画中途再次拖拽打断，并在非扩展区间（abs < 74）松手走完普通回弹动画
      final interruptGesture = await tester.startGesture(center);
      await interruptGesture.moveBy(const Offset(28, 0));
      await tester.pump();
      // 打断瞬间即应清理旧 CurvedAnimation 与监听器
      expect(
        createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
        isEmpty,
      );
      await interruptGesture.moveBy(const Offset(-16, 0));
      await tester.pump();
      await interruptGesture.up();
      await tester.pumpAndSettle();

      // 确认第 2 次普通动画确实启动并完成，而旧 statusListener 已被移除，绝不幽灵触发 onPressed
      expect(createdSwipeCurves.length, 2);
      expect(triggerCount, 0);
      expect(
        createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
        isEmpty,
      );

      // 3. 完整全划不被打断时，仍正常触发一次 onPressed
      final normalExpand = await tester.startGesture(center);
      await normalExpand.moveBy(const Offset(-28, 0));
      await normalExpand.moveBy(const Offset(-120, 0));
      await tester.pump();
      await normalExpand.up();
      await tester.pumpAndSettle();

      expect(triggerCount, 1);
      expect(
        createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
        isEmpty,
      );
    });

    testWidgets('回弹动画进行中卸载组件不触发已卸载 setState 或 onPressed 且零泄漏', (
      tester,
    ) async {
      var triggerCount = 0;
      await pumpLeakCell(tester, onDelete: () => triggerCount++);

      final createdSwipeCurves = <CurvedAnimation>[];
      final disposedSwipeCurves = <CurvedAnimation>{};

      void onAllocation(ObjectEvent event) {
        if (event is ObjectCreated &&
            event.object is CurvedAnimation &&
            (event.object as CurvedAnimation).curve == Curves.easeOutCubic) {
          createdSwipeCurves.add(event.object as CurvedAnimation);
        } else if (event is ObjectDisposed && event.object is CurvedAnimation) {
          disposedSwipeCurves.add(event.object as CurvedAnimation);
        }
      }

      FlutterMemoryAllocations.instance.addListener(onAllocation);
      addTearDown(
        () => FlutterMemoryAllocations.instance.removeListener(onAllocation),
      );

      final center = tester.getCenter(find.text('供应商卡片'));
      final expandGesture = await tester.startGesture(center);
      await expandGesture.moveBy(const Offset(-28, 0));
      await expandGesture.moveBy(const Offset(-120, 0));
      await tester.pump();
      await expandGesture.up();

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(triggerCount, 0);

      // 动画中途直接卸载组件
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 400));

      expect(tester.takeException(), isNull);
      expect(triggerCount, 0);
      expect(
        createdSwipeCurves.where((c) => !disposedSwipeCurves.contains(c)),
        isEmpty,
      );
    });
  });
}
