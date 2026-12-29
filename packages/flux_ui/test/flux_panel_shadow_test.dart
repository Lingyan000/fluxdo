import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// 在透明画布上采样面板下沿，避免用背景色反推阴影浓度。
Future<({List<int> shadow, List<int> edge})> _profile(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  bool reduced = false,
  FluxMenuStyle style = const FluxMenuStyle(),
  Color? shadowColor,
}) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: WidgetsApp(
        color: testTheme.colors.surface,
        pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(reduceMotion: reduced),
          child: FluxTheme(
            data: testTheme.copyWith(
              brightness: brightness,
              extensions: [style],
            ),
            child: child!,
          ),
        ),
        home: Center(
          child: FluxMenuButton<int>(
            shadowColor: shadowColor,
            position: FluxMenuPosition.under,
            itemBuilder: (_) => const [
              FluxMenuItem(value: 1, child: Text('选项')),
            ],
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  final panel = find.byWidgetPredicate(
    (w) => w is FluxSurface && w.kind == FluxSurfaceKind.panel,
  );
  final bottom = tester.getBottomLeft(panel);
  final top = tester.getTopLeft(panel);
  final x = tester.getCenter(panel).dx.floor();
  final layer =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final image = await layer.toImage();
    try {
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return (
        shadow: [
          for (final distance in [1, 10, 24, 32])
            pixels.getUint8(
              ((bottom.dy.round() + distance) * image.width + x) * 4 + 3,
            ),
        ],
        // 在同一条直边上采样主光与背光，避开圆角与内容。
        edge: [
          for (final offset in [40, 160])
            pixels.getUint8(
              (top.dy.round() * image.width + top.dx.round() + offset) * 4,
            ),
        ],
      );
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  test('控件、菜单与高浮层按范围区分层级，保留主题透明度', () {
    final theme = testTheme.colors.shadow;
    final profiles = [
      FluxShadow.floating,
      FluxShadow.forElevation(1),
      FluxShadow.forElevation(FluxShadow.panelElevation),
      FluxShadow.forElevation(6),
    ];
    for (var i = 0; i < profiles.length; i++) {
      final profile = profiles[i];
      final shadow = profile.decoration(theme);
      expect(shadow.color.a, closeTo(theme.a * .10, .001));
      expect(profile.decoration(theme, opacity: 0).color.a, 0);
      expect(
        profile.outset,
        closeTo(3 * shadow.blurSigma + shadow.offset.dy, .01),
      );
      if (i > 0) expect(profile.outset, greaterThan(profiles[i - 1].outset));
    }
  });

  testWidgets('普通与形变菜单使用相同的浅色、深色轮廓投影，远端自然收尽', (tester) async {
    final light = (await _profile(tester)).shadow;
    final dark = (await _profile(tester, brightness: Brightness.dark)).shadow;
    final reduced = (await _profile(tester, reduced: true)).shadow;
    expect(light.first, inInclusiveRange(8, 15));
    expect(light[1], inInclusiveRange(1, 6));
    expect(light[2], lessThanOrEqualTo(1));
    expect(light.last, 0);
    expect(dark, light);
    expect(reduced, light);
  });

  testWidgets('无阴影主题与显式透明色都不会产生面板投影', (tester) async {
    expect(
      (await _profile(tester, style: const FluxMenuStyle(elevation: 0))).shadow,
      everyElement(0),
    );
    expect(
      (await _profile(tester, shadowColor: FluxSwatches.transparent)).shadow,
      everyElement(0),
    );
  });

  testWidgets('纯色菜单只画一层方向高光，正常展开和减少动态的最终亮度一致', (tester) async {
    const style = FluxMenuStyle(color: Color(0xff111111), elevation: 0);
    final animated = await _profile(tester, style: style);
    final reduced = await _profile(tester, style: style, reduced: true);
    expect(animated.edge.first, greaterThan(animated.edge.last + 6));
    expect(animated.edge, reduced.edge);
  });

  testWidgets('菜单展开后减弱高光，缩放保留方向，高对比度与主题实线优先', (tester) async {
    const radius = BorderRadius.all(Radius.circular(18));
    const background = Color(0xff111111);
    const outline = RoundedSuperellipseBorder(
      borderRadius: radius,
      side: BorderSide(color: Color(0xff767676)),
    );
    const style = FluxMenuStyle(
      shape: RoundedSuperellipseBorder(borderRadius: radius),
    );
    const anchor = SizedBox.shrink();
    await tester.pumpWidget(progressHost(anchor));
    final context = tester.element(find.byWidget(anchor));
    final bar = FluxEdgeBorder.resolve(
      context,
      borderRadius: radius,
      surface: background,
    );
    final edge = style.panelShape(context, background) as FluxEdgeBorder;
    expect(edge.side.color.a, closeTo(bar.side.color.a / 2, .001));
    expect(edge.scale(.5).borderRadius, radius * .5);
    expect(edge.scale(.5), isA<FluxEdgeBorder>());
    expect(
      ShapeBorder.lerp(const RoundedSuperellipseBorder(), edge, .5),
      isA<FluxEdgeBorder>(),
    );
    expect(
      style.copyWith(shape: outline).panelShape(context, background),
      same(outline),
    );
    await tester.pumpWidget(
      progressHost(
        const MediaQuery(
          data: MediaQueryData(highContrast: true),
          child: anchor,
        ),
      ),
    );
    final solid = style.panelShape(
      tester.element(find.byWidget(anchor)),
      background,
    );
    expect(solid, isNot(isA<FluxEdgeBorder>()));
    expect((solid as OutlinedBorder).side.style, BorderStyle.solid);
  });
}
