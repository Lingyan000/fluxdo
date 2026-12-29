import 'dart:ui' show PathMetric;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  test('轮廓等比居中，插值时每条曲线都闭合且不越界', () {
    const box = Rect.fromLTWH(16, 8, 200, 100);
    final limit = Rect.fromCenter(
      center: box.center,
      width: 100,
      height: 100,
    ).inflate(.05);
    for (final shape in FluxShape.values) {
      for (final t in [0.0, .25, .5, .75, 1.0]) {
        final path = shape.path(box, progress: t);
        final PathMetric metric = path.computeMetrics().single;
        expect(metric.isClosed, isTrue, reason: shape.name);
        expect(metric.length, greaterThan(100), reason: shape.name);
        for (var i = 0; i < 128; i++) {
          final p = metric
              .getTangentForOffset(metric.length * i / 128)!
              .position;
          expect(limit.contains(p), isTrue, reason: '$shape t=$t $p');
        }
      }
    }
  });

  test('调用方可以修改返回的路径，不影响绘制缓存和其他调用方', () {
    const rect = Rect.fromLTWH(0, 0, 40, 40);
    const shape = FluxShape.cookie6Sided;
    shape.path(rect).reset();
    expect(shape.path(rect).contains(rect.center), isTrue);
    expect(
      shape.path(rect, progress: 0).getBounds(),
      FluxShape.circle.path(rect).getBounds(),
    );
    expect(
      shape.path(rect, progress: .5).getBounds(),
      isNot(equals(shape.path(rect).getBounds())),
    );
    expect(shape.path(Rect.zero).computeMetrics(), isEmpty);
  });

  testWidgets('形状进度只控制底图，不移动图标或创建计时器', (tester) async {
    const mark = ValueKey('mark');
    for (final value in [0.0, .5, 1.0]) {
      await tester.pumpWidget(
        FluxTheme(
          data: FluxThemeData.standard(),
          child: Center(
            child: FluxShapeView(
              shape: FluxShape.cookie6Sided,
              size: 28,
              progress: value,
              child: const SizedBox.square(key: mark, dimension: 17),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byKey(mark)), const Size.square(17));
      expect(
        tester.getCenter(find.byKey(mark)),
        tester.getCenter(find.byType(FluxShapeView)),
      );
      expect(tester.binding.transientCallbackCount, 0);
    }
  });
}
