import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('设置图标填充时保持折线开口、箭头连续和主体内的透明间隙', (tester) async {
    await tester.runAsync(() async {
      final icons = [
        AppIcons.corner,
        AppIcons.traffic,
        AppIcons.download,
        AppIcons.upload,
        AppIcons.cloudUpload,
        AppIcons.exportHistory,
        AppIcons.login,
        AppIcons.logout,
      ];
      // 每个画布单位取四个像素，避免边缘抗锯齿影响间隙判断。
      const size = 96;
      for (final fill in [0.0, .5, 1.0]) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        for (final icon in icons) {
          icon
              .painterBuilder(
                color: const Color(0xff000000),
                fill: fill,
                strokeWidth: 2,
              )
              .paint(canvas, const Size.square(96));
          canvas.translate(size.toDouble(), 0);
        }
        final picture = recorder.endRecording();
        final width = size * icons.length;
        final image = await picture.toImage(width, size);
        picture.dispose();
        final data = (await image.toByteData())!;
        image.dispose();
        int ink(AppCustomIcon icon, double x, double y) {
          final column = icons.indexOf(icon) * size + (x * 4).floor();
          return data.getUint8(((y * 4).floor() * width + column) * 4 + 3);
        }

        expect(ink(AppIcons.corner, 15, 8), 0);
        expect(ink(AppIcons.traffic, 6.25, 7), 0);
        expect(ink(AppIcons.traffic, 17.75, 17), 0);
        // 箭头方向相反，选中时只填托盘，凹口与箭头之间留白。
        expect(ink(AppIcons.download, 7.95, 8.5), greaterThan(230));
        expect(ink(AppIcons.upload, 7.82, 6.96), greaterThan(230));
        expect(ink(AppIcons.download, 10, 8.5), 0);
        expect(ink(AppIcons.upload, 10, 6.96), 0);
        for (final icon in [AppIcons.download, AppIcons.upload]) {
          expect(ink(icon, 12, 2.78), greaterThan(230));
          expect(ink(icon, 12, 12.55), greaterThan(230));
          expect(ink(icon, 12, 14.48), 0);
          expect(ink(icon, 6, 14.48), greaterThan(230));
          expect(ink(icon, 12, 17.1), greaterThan(230));
          expect(ink(icon, 12, 20.95), greaterThan(230));
          expect(ink(icon, 12, 19), closeTo(fill * 255, 1));
          expect(ink(icon, 5, 16), closeTo(fill * 255, 1));
        }

        // 在每个箭头穿过主体边缘的位置检查笔画和两侧的开口。
        for (final (icon, x, y, gapX, gapY) in [
          (AppIcons.cloudUpload, 12.0, 18.0, 13.5, 17.0),
          (AppIcons.exportHistory, 13.0, 11.0, 12.0, 10.0),
          (AppIcons.login, 13.0, 12.0, 13.0, 8.5),
          (AppIcons.logout, 11.0, 12.0, 10.0, 10.5),
        ]) {
          expect(ink(icon, x, y), greaterThan(230));
          expect(ink(icon, gapX, gapY), 0);
        }
        expect(ink(AppIcons.cloudUpload, 9, 13.5), greaterThan(230));
        expect(ink(AppIcons.login, 14.5, 12), greaterThan(230));
        expect(ink(AppIcons.cloudUpload, 7, 12), closeTo(fill * 255, 1));
      }
    });
  });
}
