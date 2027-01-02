import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

/// 记录主题轮廓实际收到的绘制区域，避免把宿主选中值当成滑块位置。
class _Marker extends RoundedRectangleBorder {
  const _Marker(this.rects);

  final List<Rect> rects;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    rects.add(rect);
    super.paint(canvas, rect, textDirection: textDirection);
  }
}

void main() {
  final buttons = find.byType(FluxPressable);
  final painted = <Rect>[];
  final calls = <int>[];
  final theme = testTheme.copyWith(
    extensions: [
      FluxNavigationStyle(
        indicatorShape: _Marker(painted),
        indicatorColor: testTheme.colors.tonal,
      ),
    ],
  );

  setUp(() {
    painted.clear();
    calls.clear();
  });

  // 滑块在选项行的局部坐标系绘制。左右留白和安全区不计入选项。
  double center(WidgetTester tester, int index) {
    final row = tester
        .getRect(buttons.first)
        .expandToInclude(tester.getRect(buttons.last));
    return tester.getCenter(buttons.at(index)).dx - row.left;
  }

  testWidgets('浅底选中项只在悬浮时跟随外框圆角，方正主题保留圆角上限', (tester) async {
    for (final shapes in const [
      FluxShapes(scale: .6),
      FluxShapes(scale: .2, max: 3),
    ]) {
      final tint = testTheme.colors.tonal;
      final style = FluxNavigationStyle(
        indicatorColor: tint,
        indicatorShape: RoundedSuperellipseBorder(
          borderRadius: shapes.borderRadius(10),
        ),
      );
      for (final floating in [true, false]) {
        await tester.pumpWidget(
          progressHost(
            FluxTheme(
              data: testTheme.copyWith(shapes: shapes, extensions: [style]),
              child: FluxNavigationBar(
                floating: floating,
                selectedIndex: 0,
                onDestinationSelected: (_) {},
                destinations: const [
                  FluxDestination(icon: SizedBox.shrink(), label: '首页'),
                  FluxDestination(icon: SizedBox.shrink(), label: '聊天'),
                ],
              ),
            ),
          ),
        );
        final radius = shapes.radius(floating ? FluxShapes.fullThreshold : 10);
        expect(
          find.byType(FluxNavigationBar),
          paints..something(
            (method, args) =>
                method == #drawRSuperellipse &&
                (args.last as Paint).color.toARGB32() == tint.toARGB32() &&
                (args.first as RSuperellipse).tlRadius == radius,
          ),
        );
      }
    }
  });

  for (final direction in TextDirection.values) {
    testWidgets('嵌入工具栏横滑不触发选择，切换和缩窄后完整显示当前项 $direction', (tester) async {
      Widget strip(int selected, double width) => WidgetsApp(
        color: theme.colors.surface,
        builder: (_, _) => Directionality(
          textDirection: direction,
          child: FluxTheme(
            data: theme,
            child: Center(
              child: SizedBox(
                width: width,
                child: FluxNavigationBar.strip(
                  selectedIndex: selected,
                  onDestinationSelected: calls.add,
                  minItemWidth: 84,
                  destinations: [
                    for (var i = 0; i < 6; i++)
                      FluxDestination(icon: const SizedBox(), label: '工具$i'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final bar = find.byType(FluxNavigationBar);
      void checkVisible(int i) {
        final viewport = tester.getRect(bar);
        final rect = tester.getRect(buttons.at(i));
        expect(rect.width, greaterThanOrEqualTo(84));
        expect(rect.left, greaterThanOrEqualTo(viewport.left));
        expect(rect.right, lessThanOrEqualTo(viewport.right));
        expect(painted.last.center.dx, closeTo(center(tester, i), .01));
      }

      await tester.pumpWidget(strip(2, 375));
      await tester.pumpAndSettle();
      checkVisible(2);
      expect(buttons.last.hitTestable(), findsNothing);
      await tester.drag(
        bar,
        Offset(direction == TextDirection.ltr ? -180 : 180, 0),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(buttons.last);
      expect(calls, [5]);
      await tester.pumpWidget(strip(5, 375));
      await tester.pumpAndSettle();
      checkVisible(5);
      await tester.pumpWidget(strip(5, 250));
      await tester.pumpAndSettle();
      checkVisible(5);
      await tester.pumpWidget(strip(0, 250));
      await tester.pumpAndSettle();
      checkVisible(0);
    });
  }

  testWidgets('按实际格宽为长标签预留两行，选中项变化不改变悬浮栏高度', (tester) async {
    const label = '收藏夹页';
    Widget host(int index, double width) => WidgetsApp(
      color: theme.colors.surface,
      builder: (_, _) => MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
        child: FluxTheme(
          data: theme,
          child: Center(
            child: SizedBox(
              width: width,
              child: FluxNavigationBar(
                floating: true,
                selectedIndex: index,
                labelMode: FluxNavigationLabelMode.selected,
                onDestinationSelected: calls.add,
                destinations: [
                  for (final text in ['首页', label, '我的'])
                    FluxDestination(label: text, icon: const SizedBox()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(host(0, 250));
    final slot = tester.getSize(buttons.first);
    expect(slot.height, greaterThan(60));
    await tester.pumpWidget(host(1, 250));
    await tester.pumpAndSettle();
    expect(tester.getSize(buttons.first), slot);
    expect(tester.getSize(find.text(label)).height, greaterThan(30));
    await tester.pumpWidget(host(1, 360));
    await tester.pumpAndSettle();
    expect(tester.getSize(buttons.first).height, 60);
    expect(tester.getSize(find.text(label)).height, lessThan(30));
    expect(tester.takeException(), isNull);
  });

  for (final floating in [true, false]) {
    Widget host(
      int index, {
      int count = 3,
      bool reduced = false,
      bool custom = true,
    }) => WidgetsApp(
      color: theme.colors.surface,
      builder: (_, _) => Directionality(
        textDirection: floating ? TextDirection.ltr : TextDirection.rtl,
        child: MediaQuery(
          data: MediaQueryData(
            reduceMotion: reduced,
            gestureSettings: const DeviceGestureSettings(touchSlop: 8),
          ),
          child: FluxTheme(
            data: custom
                ? theme
                : testTheme.copyWith(
                    extensions: [
                      FluxNavigationStyle(indicatorShape: _Marker(painted)),
                    ],
                  ),
            child: Center(
              child: SizedBox(
                width: 320,
                child: FluxNavigationBar(
                  floating: floating,
                  selectedIndex: index,
                  onDestinationSelected: calls.add,
                  labelMode: floating
                      ? FluxNavigationLabelMode.always
                      : FluxNavigationLabelMode.selected,
                  destinations: [
                    for (var i = 0; i < count; i++)
                      FluxDestination(
                        icon: const SizedBox.square(dimension: 20),
                        label: '入口$i',
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('默认主题仅悬浮底栏绘制胶囊，按下和横拖均保持同一规则 floating=$floating', (
      tester,
    ) async {
      await tester.pumpWidget(host(0, custom: false));
      expect(painted.isNotEmpty, floating);
      final target = tester.getCenter(buttons.last);
      final drag = await tester.startGesture(tester.getCenter(buttons.first));
      await tester.pumpAndSettle();
      expect(painted.isNotEmpty, floating);
      await drag.moveTo(target);
      await tester.pumpAndSettle();
      expect(painted.isNotEmpty, floating);
      if (floating) {
        expect(painted.last.center.dx, closeTo(center(tester, 2), .01));
      } else {
        expect(
          tester
              .widget<AnimatedOpacity>(
                find
                    .descendant(
                      of: buttons.last,
                      matching: find.byType(AnimatedOpacity),
                    )
                    .first,
              )
              .opacity,
          lessThan(1),
        );
      }
      expect(calls, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(calls, [2]);
      expect(painted.isNotEmpty, floating);
    });

    testWidgets('主题标记常驻，连续切换从当前位置折返，减少动态直接就位 floating=$floating', (
      tester,
    ) async {
      await tester.pumpWidget(host(0));
      expect(painted, hasLength(1));
      final start = center(tester, 0);
      final end = center(tester, 2);
      expect(painted.last.center.dx, closeTo(start, .01));
      await tester.pumpWidget(host(2));
      expect(painted.last.center.dx, closeTo(start, .01));
      await tester.pump(const Duration(milliseconds: 50));
      final mid = painted.last.center.dx;
      expect((mid - start) / (end - start), inExclusiveRange(0, 1));
      await tester.pumpWidget(host(0));
      expect(painted.last.center.dx, closeTo(mid, .01));
      await tester.pumpAndSettle();
      expect(painted.last.center.dx, closeTo(start, .01));
      await tester.pumpWidget(host(2, reduced: true));
      expect(painted.last.center.dx, closeTo(end, .01));
    });

    testWidgets('按下收紧滑块，宿主未切页就回到原位 floating=$floating', (tester) async {
      await tester.pumpWidget(host(0));
      final resting = painted.last;
      final bounds = tester.getRect(buttons.at(1));
      if (floating) {
        expect(bounds.size, const Size(82, 54));
        expect(resting.size, const Size(92, 48));
      }
      final touch = await tester.startGesture(bounds.center);
      await tester.pumpAndSettle();
      expect(painted.last.center.dx, closeTo(center(tester, 1), .01));
      expect(painted.last.height, lessThan(resting.height));
      if (floating) {
        expect(painted.last.width, closeTo(resting.width * .9, .001));
        expect(painted.last.height, closeTo(resting.height * .9, .001));
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.descendant(
                  of: buttons.at(1),
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          .6,
        );
      }
      expect(tester.getRect(buttons.at(1)), bounds);
      expect(calls, isEmpty);
      await touch.up();
      await tester.pumpAndSettle();
      expect(calls, [1]);
      expect(painted.last, resting);
    });

    testWidgets('横拖预览不提交，取消后归位，单项也保持居中 floating=$floating', (tester) async {
      await tester.pumpWidget(host(0));
      final start = tester.getCenter(buttons.at(1));
      final end = tester.getCenter(buttons.last);
      final drag = await tester.startGesture(start);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final from = center(tester, 0);
      final step = center(tester, 1) - from;
      expect((painted.last.center.dx - from) / step, inExclusiveRange(0, 1));
      expect(calls, isEmpty);
      await drag.moveBy((end - start) * .4);
      await tester.pump();
      await drag.moveTo(end);
      await tester.pumpAndSettle();
      expect(painted.last.center.dx, closeTo(center(tester, 2), .01));
      expect(calls, isEmpty);
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(painted.last.center.dx, closeTo(center(tester, 0), .01));
      expect(calls, isEmpty);
      await tester.pumpWidget(host(0, count: 1));
      expect(buttons, findsOneWidget);
      expect(painted.last.center.dx, closeTo(center(tester, 0), .01));
    });
  }
}
