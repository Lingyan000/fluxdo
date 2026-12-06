import 'dart:ui' show GestureSettings;

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart';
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
        child: MaterialApp(
          theme: ThemeData(extensions: [shapes]),
          home: Scaffold(
            body: SwipeActionCell(
              enableLongPressMenu: enableLongPressMenu,
              trailingActions: [
                SwipeAction(
                  icon: Icons.delete_outline,
                  color: Colors.red,
                  label: '删除',
                  onPressed: () {},
                ),
              ],
              child: const ListTile(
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
    final card = tester.widget<Material>(find
        .descendant(
            of: find.byType(SwipeActionCell), matching: find.byType(Material))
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
        child: MaterialApp(
          home: Scaffold(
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
                        icon: Icons.delete_outline,
                        color: Colors.red,
                        label: '删除',
                        onPressed: () {},
                      ),
                    ],
                    child: ListTile(title: Text('条目 $index')),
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
}
