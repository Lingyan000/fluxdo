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
      final touch = await tester.startGesture(bounds.center);
      await tester.pumpAndSettle();
      expect(painted.last.center.dx, closeTo(center(tester, 1), .01));
      expect(painted.last.height, lessThan(resting.height));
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
