import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('表情和视图开关在同一颜色下有可见的填充变化', (tester) async {
    expect(AppIcons.smileyOutline, same(AppIcons.smile));
    await tester.runAsync(() async {
      for (final icon in [
        AppIcons.smile,
        AppIcons.nestedView,
        AppIcons.topLevelOnly,
      ]) {
        const size = 22;
        Future<int> coverage(double fill) async {
          final recorder = ui.PictureRecorder();
          icon
              .painterBuilder(color: Colors.black, fill: fill, strokeWidth: 2)
              .paint(Canvas(recorder), const Size.square(22));
          final picture = recorder.endRecording();
          final image = await picture.toImage(size, size);
          picture.dispose();
          final bytes = await image.toByteData();
          image.dispose();
          var alpha = 0;
          for (var i = 3; i < bytes!.lengthInBytes; i += 4) {
            alpha += bytes.getUint8(i);
          }
          return alpha;
        }

        expect(await coverage(1), greaterThan(await coverage(0)));
      }
    });
  });

  for (final (name, icon) in [
    ('表情', AppIcons.smile),
    ('表情包', AppIcons.stickerOutline),
  ]) {
    testWidgets('$name 标签切换选中状态时重绘并保持尺寸和中心', (tester) async {
      for (final size in [16.0, 18.0, 48.0]) {
        CustomPainter? previous;
        for (final fill in [0.0, 1.0, 0.0]) {
          await tester.pumpWidget(
            Center(
              child: AppIcon(icon, size: size, color: Colors.black, fill: fill),
            ),
          );
          final paint = find.byType(CustomPaint);
          expect(tester.getSize(paint), Size.square(size));
          expect(
            tester.getCenter(paint),
            tester.getCenter(find.byType(Center).first),
          );
          final painter = tester.widget<CustomPaint>(paint).painter!;
          if (previous != null) {
            expect(painter.shouldRepaint(previous), isTrue);
          }
          previous = painter;
        }
      }
    });
  }
}
