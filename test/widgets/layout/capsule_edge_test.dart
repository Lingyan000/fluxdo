import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  testWidgets('浮层只绘制一圈随方向变化的细边，关闭描边时保留内容', (tester) async {
    final key = GlobalKey();
    Widget scene(bool border) => AppWindow(
      home: Center(
        child: RepaintBoundary(
          key: key,
          child: FluxBlurSurface(
            radius: 28,
            enabled: false,
            drawBorder: border,
            tintColor: FluxSwatches.black,
            child: const SizedBox(width: 300, height: 56, child: Text('内容')),
          ),
        ),
      ),
    );
    await tester.pumpWidget(scene(true));
    final content = tester.element(find.text('内容'));
    Finder edges() => find.descendant(
      of: find.byKey(key),
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).shape is FluxEdgeBorder,
      ),
    );
    expect(edges(), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        int red(int x, int y) => data.getUint8((image.width * y + x) * 4);
        expect(red(100, 0), greaterThan(red(500, 0)));
        expect(red(100, 0), greaterThan(red(100, 6)));
      } finally {
        image.dispose();
      }
    });
    await tester.pumpWidget(scene(false));
    expect(edges(), findsNothing);
    expect(tester.element(find.text('内容')), same(content));
  });
}
