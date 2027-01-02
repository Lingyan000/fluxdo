import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

Widget _host(
  Widget child, {
  double ratio = 2,
  bool contrast = false,
  TextDirection direction = TextDirection.ltr,
  FluxThemeData theme = testTheme,
}) => Directionality(
  textDirection: direction,
  child: MediaQuery(
    data: MediaQueryData(devicePixelRatio: ratio, highContrast: contrast),
    child: FluxTheme(
      data: theme,
      child: Center(child: SizedBox(width: 200, child: child)),
    ),
  ),
);

void main() {
  testWidgets('列表线、菜单组线和分栏线保留各自占位，线宽随窗口缩放更新', (tester) async {
    for (final ratio in [1.0, 1.5, 2.0, 3.0]) {
      await tester.pumpWidget(
        _host(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FluxDivider.list(indent: 64, endIndent: 16),
              FluxMenuDivider(),
              SizedBox(
                height: 40,
                child: FluxDivider.region(axis: Axis.vertical),
              ),
            ],
          ),
          ratio: ratio,
          direction: TextDirection.rtl,
        ),
      );
      final lines = find.byType(FluxDivider);
      final ink = find.descendant(of: lines, matching: find.byType(ColoredBox));
      expect(tester.getSize(lines.at(0)), const Size(200, 1));
      expect(tester.getSize(lines.at(1)), const Size(200, 10));
      expect(tester.getSize(lines.at(2)), const Size(1, 40));
      expect(
        tester.getRect(ink.first).left,
        tester.getRect(lines.first).left + 16,
      );
      expect(tester.getSize(ink.first).width, 120);
      expect(tester.getSize(ink.at(1)).width, 168);
      expect(tester.getSize(ink.first).height * ratio, closeTo(1, .001));
      expect(tester.getSize(ink.at(1)).height * ratio, closeTo(1, .001));
      expect(tester.getSize(ink.last).width * ratio, closeTo(1, .001));
      for (var i = 0; i < 3; i++) {
        expect(
          ink.at(i),
          paints..rect(
            color: testTheme.colors.border.withValues(alpha: i == 2 ? .8 : .65),
          ),
        );
      }
    }
  });

  testWidgets('普通标签行独立时画区域线，嵌入栏面时只由外层处理边界', (tester) async {
    final controller = FluxTabController(length: 2, vsync: tester);
    addTearDown(controller.dispose);
    Widget tabs({double? width}) => FluxTabBar(
      controller: controller,
      tabs: const [
        FluxTab(text: '一'),
        FluxTab(text: '二'),
      ],
      dividerHeight: width,
    );

    BorderSide? bottom() {
      final box = find.descendant(
        of: find.byType(FluxTabBar),
        matching: find.byType(DecoratedBox),
      );
      final decoration = tester.widget<DecoratedBox>(box.first).decoration;
      return (decoration as BoxDecoration).border?.bottom;
    }

    for (final ratio in [1.0, 1.5, 3.0]) {
      await tester.pumpWidget(_host(tabs(), ratio: ratio, contrast: true));
      expect(bottom()?.width, 1 / ratio);
      expect(bottom()?.color, testTheme.colors.outline);
    }
    await tester.pumpWidget(_host(tabs(width: 0)));
    expect(bottom(), isNull);
    for (final mode in FluxBarBackground.values) {
      await tester.pumpWidget(_host(FluxBarSurface(mode: mode, child: tabs())));
      expect(bottom(), isNull, reason: mode.name);
    }
    await tester.pumpWidget(
      _host(
        FluxBarSurface(mode: FluxBarBackground.solid, child: tabs(width: 2)),
      ),
    );
    expect(bottom()?.width, 2);
  });

  testWidgets('高对比度增强默认线，显式样式和局部主题仍有优先权', (tester) async {
    const dividers = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FluxDivider(),
        FluxDivider(color: Color(0xffabcdef), thickness: 2),
      ],
    );
    final boxes = find.byType(ColoredBox);
    await tester.pumpWidget(_host(dividers, contrast: true));
    expect(boxes.first, paints..rect(color: testTheme.colors.outline));
    expect(tester.getSize(boxes.first).height, .5);
    await tester.pumpWidget(
      _host(
        dividers,
        contrast: true,
        theme: testTheme.copyWith(
          extensions: const [
            FluxDividerStyle(
              color: Color(0x66556677),
              thickness: 1.25,
              space: 12,
            ),
          ],
        ),
      ),
    );
    expect(boxes.first, paints..rect(color: const Color(0x66556677)));
    expect(tester.getSize(boxes.first).height, 1.25);
    expect(tester.getSize(find.byType(FluxDivider).first).height, 12);
    expect(boxes.last, paints..rect(color: const Color(0xffabcdef)));
    expect(tester.getSize(boxes.last).height, 2);
  });

  testWidgets('静态组和懒加载行只在第二行起笔，方向、像素和分段留白一致', (tester) async {
    const insets = EdgeInsetsDirectional.only(start: 64, end: 16);
    const row = SizedBox(width: 200, height: 32);
    final key = GlobalKey();
    for (final mode in [
      FluxListMode.flat,
      FluxListMode.segmented,
      FluxListMode.outlined,
    ]) {
      for (final direction in TextDirection.values) {
        await tester.pumpWidget(
          _host(
            RepaintBoundary(
              key: key,
              child: FluxListGroupStyleScope(
                style: FluxListGroupStyle(
                  mode: mode,
                  dividerColor: const Color(0xffff0000),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const FluxListGroup(
                      dividerInsets: insets,
                      children: [row, row],
                    ),
                    for (var i = 0; i < 2; i++)
                      FluxListItem(
                        index: i,
                        count: 2,
                        gap: FluxListGroup.defaultGap,
                        dividerInsets: insets,
                        child: row,
                      ),
                    const FluxDivider.list(
                      indent: 64,
                      endIndent: 16,
                      color: Color(0xffff0000),
                    ),
                  ],
                ),
              ),
            ),
            direction: direction,
          ),
        );
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final segmented = mode == FluxListMode.segmented;
        expect(boundary.size.height, segmented ? 133 : 129);
        final rows = <int, List<int>>{};
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            for (var y = 0; y < image.height; y++) {
              for (var x = 0; x < image.width; x++) {
                if (data.getUint32((y * image.width + x) * 4) == 0xff0000ff) {
                  (rows[y] ??= []).add(x);
                }
              }
            }
          } finally {
            image.dispose();
          }
        });
        // 独立细线在 2 像素留白中居中，仍应当恰好染满一行像素。
        expect(
          rows.keys.last,
          anyOf(segmented ? 264 : 256, segmented ? 265 : 257),
        );
        expect(
          rows.keys.toList()..removeLast(),
          segmented ? <int>[] : [64, 192],
        );
        final start = direction == TextDirection.ltr ? 128 : 32;
        for (final pixels in rows.values) {
          expect(pixels, List.generate(240, (i) => start + i));
        }
      }
    }
  });
}
