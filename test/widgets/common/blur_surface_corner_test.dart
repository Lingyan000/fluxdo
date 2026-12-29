import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('展开工具岛保持20dp圆角，外层合成不替换抗锯齿覆盖率', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 600);
    final boundaryKey = GlobalKey();
    const scene = ColoredBox(
      color: Color(0xFFFFF8EF),
      child: Center(
        child: FluxBlurSurface(
          radius: 20,
          child: SizedBox(width: 360, height: 132),
        ),
      ),
    );
    await tester.pumpWidget(
      AppWindow(
        home: RepaintBoundary(key: boundaryKey, child: scene),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    final clip = tester.widget<ClipRSuperellipse>(
      find
          .descendant(
            of: find.byType(FluxBlurSurface),
            matching: find.byType(ClipRSuperellipse),
          )
          .first,
    );
    expect(clip.borderRadius, BorderRadius.circular(20));
    expect(
      clip.clipBehavior,
      Clip.antiAlias,
      reason: '不能改为antiAliasWithSaveLayer，否则会隔断背景输入',
    );

    await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();
      final rect = tester.getRect(find.byType(FluxBlurSurface));
      final x = (rect.left * 2).round();
      final y = (rect.top * 2).round();
      // 四角矩形顶点位于圆角之外，必须保持页面颜色，不能泄露矩形背景层。
      for (final offset in [
        const Offset(1, 1),
        const Offset(718, 1),
        const Offset(1, 262),
        const Offset(718, 262),
      ]) {
        final index =
            ((y + offset.dy.toInt()) * image.width + x + offset.dx.toInt()) * 4;
        expect(data[index], greaterThan(240));
        expect(data[index + 1], greaterThan(230));
        expect(data[index + 3], 255);
      }
      image.dispose();
    });
    expect(tester.takeException(), isNull);
  });
}
