import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  Path horizontal(double distance, {double smoothing = 18}) =>
      fluxCircleFusionPath(
        center: Offset.zero,
        radius: 46,
        satellite: Offset(distance, 0),
        satelliteRadius: 19,
        smoothing: smoothing,
      );

  test('相互吸引时两个圆端同时伸长，尚未接触时仍有两条闭合轮廓', () {
    final far = horizontal(90);
    expect(far.computeMetrics().length, 2);
    expect(far.contains(const Offset(47, 0)), isFalse);
    final near = horizontal(75);
    expect(near.computeMetrics().length, 2);
    expect(near.computeMetrics().every((m) => m.isClosed), isTrue);
    expect(near.contains(const Offset(47, 0)), isTrue);
    expect(near.contains(const Offset(55, 0)), isTrue);
    expect(near.contains(const Offset(51, 0)), isFalse);
  });

  test('间隙缩至平滑距离的一半时从一点连通，细颈随靠近变宽', () {
    expect(horizontal(74.01).computeMetrics().length, 2);
    expect(horizontal(74).computeMetrics().length, 1);
    var width = 0;
    for (final d in [73.99, 73.5, 71.0, 65.0]) {
      final path = horizontal(d);
      expect(path.computeMetrics().single.isClosed, isTrue);
      final next = [
        for (var y = 0.0; y < 25; y += .25)
          if (path.contains(Offset(50.5, y))) y,
      ].length;
      expect(next, greaterThan(width));
      if (d == 73.99) expect(next, lessThan(6));
      width = next;
    }
  });

  test('任意方位深度相交直至内切均没有内侧描边，两个圆的外端都保留', () {
    const center = Offset(24, -15);
    for (final dir in const [Offset(0, 1), Offset(-.6, -.8), Offset(.8, -.6)]) {
      for (final d in [70.0, 49.0, 38.0, 27.1, 27.0, 0.0]) {
        final satellite = center + dir * d;
        final path = fluxCircleFusionPath(
          center: center,
          radius: 46,
          satellite: satellite,
          satelliteRadius: 19,
          smoothing: 18,
        );
        expect(path.computeMetrics().single.isClosed, isTrue);
        expect(path.contains(center - dir * 45), isTrue);
        expect(path.contains(satellite + dir * 18), isTrue);
        if (d <= 27) {
          expect(path.getBounds(), Rect.fromCircle(center: center, radius: 46));
        }
      }
    }
  });

  test('头像靠近和融入时，主体的其余轮廓保持选中的形状', () {
    const center = Offset.zero;
    for (final kind in [
      FluxShape.cookie9Sided,
      FluxShape.square,
      FluxShape.clover4Leaf,
      FluxShape.gem,
      FluxShape.heart,
      FluxShape.sunny,
    ]) {
      final shape = kind.path(Rect.fromCircle(center: center, radius: 46));
      Path merge(Offset avatar, double radius) => fluxShapeFusionPath(
        shape: shape,
        center: center,
        satellite: avatar,
        satelliteRadius: radius,
        smoothing: 19,
      );
      expect(merge(center, 0), same(shape));
      for (final side in [-1.0, 1.0]) {
        for (final d in [92.0, 76.0, 65.0, 48.0, 35.0, 20.0, 10.0]) {
          final avatar = Offset(side * d, -6);
          final outline = merge(avatar, 20);
          expect(outline.contains(avatar), isTrue);
          final metrics = outline.computeMetrics().toList();
          expect(metrics.every((m) => m.isClosed), isTrue);
          if (d == 92) expect(metrics, hasLength(2));
          if (d <= 48) expect(metrics, hasLength(1), reason: '$kind $avatar');
          // 在没有发生接触的一侧检查原轮廓，覆盖凸起、凹口和收窄处。
          for (var x = 12.5; x < 48; x += 4) {
            for (var y = -45.5; y < 46; y += 5) {
              final p = Offset(-side * x, y);
              expect(
                outline.contains(p),
                shape.contains(p),
                reason: '$kind $avatar $p',
              );
            }
          }
        }
      }
    }
  });

  test('零平滑时保留自然交点，半径归零时只剩大圆', () {
    final union = horizontal(60, smoothing: 0);
    expect(union.computeMetrics().single.isClosed, isTrue);
    expect(union.contains(const Offset(45, 13)), isFalse);
    expect(horizontal(60).contains(const Offset(45, 13)), isTrue);
    const center = Offset(17, 20);
    final single = fluxCircleFusionPath(
      center: Offset.zero,
      radius: 0,
      satellite: center,
      satelliteRadius: 19,
      smoothing: 18,
    );
    expect(single.getBounds(), Rect.fromCircle(center: center, radius: 19));
  });
}
