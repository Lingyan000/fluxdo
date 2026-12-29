import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';

// 按图标的 24 单位画布取样，检查实际渲染后的透明度。
Future<int Function(double, double)> _alpha(
  AppCustomIcon icon,
  int scale, {
  double fill = 1,
}) async {
  final size = 24 * scale;
  final recorder = ui.PictureRecorder();
  icon
      .painterBuilder(
        color: const ui.Color(0xff000000),
        fill: fill,
        strokeWidth: 2,
      )
      .paint(ui.Canvas(recorder), ui.Size.square(size.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  picture.dispose();
  final bytes = (await image.toByteData())!;
  image.dispose();
  return (double x, double y) => bytes.getUint8(
    4 * ((y * scale).floor() * size + (x * scale).floor()) + 3,
  );
}

void main() {
  for (final scale in [1, 2, 4]) {
    testWidgets('回应的右眼与加号留白分离（$scale 倍）', (tester) async {
      await tester.runAsync(() async {
        final outline = await _alpha(AppIcons.react, scale, fill: 0);
        final filled = await _alpha(AppIcons.react, scale);
        for (final x in [8.22, 14.48]) {
          expect(outline(x, 10.88), greaterThan(170));
          expect(filled(x, 10.88), lessThan(80));
        }
        expect(filled(15.7, 9.38), greaterThan(200));
        expect(filled(19.4, 4.7), greaterThan(200));
        // 加号左下方只挖出横竖笔画的间隙，保留两笔之间的脸部。
        expect(filled(16.35, 7.55), greaterThan(200));
        // 在一倍像素下，6 到 7 之间的单个像素跨过了留白的下边缘。
        expect(filled(16.5, 6.1), lessThan(scale == 1 ? 145 : 75));
        expect(filled(18.05, 7.6), lessThan(scale == 1 ? 140 : 70));
        expect(filled(19.4, 8.9), lessThan(scale == 1 ? 128 : 70));
        expect(filled(11.35, 16.77), lessThan(70));
      });
    });

    testWidgets('破图的断缝贯通相框并保留图案（$scale 倍）', (tester) async {
      await tester.runAsync(() async {
        final filled = await _alpha(AppIcons.imageBroken, scale);
        expect(filled(8.15, 8.84), lessThan(70));
        expect(filled(5.4, 14.9), lessThan(90));
        expect(filled(10.8, 11.5), greaterThan(200));
        expect(filled(19.2, 11.5), greaterThan(200));
        for (var row = 3 * scale; row < 21 * scale; row++) {
          final y = row / scale;
          expect(
            [
              for (var x = 12 * scale; x < 18 * scale; x++)
                filled(x / scale, y),
            ],
            contains(lessThan(100)),
            reason: '断缝在 y=$y 处被填平',
          );
        }
      });
    });

    testWidgets('隐藏图标的斜杠两侧保留瞳孔与虹膜间隙（$scale 倍）', (tester) async {
      await tester.runAsync(() async {
        final filled = await _alpha(AppIcons.visibilityOff, scale);
        expect(filled(12, 12), greaterThan(200));
        for (final sign in [-1, 1]) {
          int diagonal(double delta) =>
              filled(12.25 + sign * delta, 12.25 - sign * delta);
          expect(diagonal(1), lessThan(80));
          expect(diagonal(2), greaterThan(160));
          expect(diagonal(3), lessThan(80));
        }
      });
    });
  }
}
