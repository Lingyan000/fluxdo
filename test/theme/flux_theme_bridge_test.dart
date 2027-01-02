import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo_render/fluxdo_render.dart' as render;
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget home, {FluxThemeData? theme}) => AppWindow(
  theme: theme,
  builder: (_, child) => AppThemeBridge(child: child!),
  home: home,
);

void main() {
  test('实色控件配对使用宿主主题的前景，墨色控件跟随反色', () {
    for (final scheme in [
      FluxThemeData.standard().colorScheme,
      FluxThemeData.standard(brightness: Brightness.dark).colorScheme,
    ]) {
      final regular = FluxEmphasis.fallback(scheme).colorsFor(scheme);
      expect(regular.onAccent, scheme.onPrimary);
      expect(regular.onSelected, scheme.onPrimary);
      expect(regular.tonal, scheme.secondaryContainer);
      expect(regular.onTonal, scheme.onSecondaryContainer);
      expect(regular.inactiveTrack, scheme.secondaryContainer);
      expect(regular.progress, scheme.primary);
      expect(
        regular.blurTint,
        scheme.brightness == Brightness.dark
            ? scheme.surfaceContainer
            : scheme.surfaceContainerLowest,
      );
      expect(regular.inverseSurface, scheme.inverseSurface);
      expect(regular.onInverseSurface, scheme.onInverseSurface);
      final ink = FluxEmphasis(
        accent: scheme.onSurface,
        selected: scheme.onSurface,
      ).colorsFor(scheme);
      expect(ink.onAccent, scheme.surface);
      expect(ink.onSelected, scheme.surface);
    }
  });

  testWidgets('正文跟随就近主题的中间帧，多个段落共用一份快照', (tester) async {
    FluxThemeData endpoint(double scale, Color color) => FluxThemeData.standard(
      extensions: [
        UiShapes(scale: scale),
        FluxEmphasis(
          accent: color,
          selected: color,
          accentFill: FluxPalette.light.primary,
          selectedFill: FluxPalette.light.primary,
          link: color,
        ),
        AppColors.material(Brightness.light)
            .copyWith(render: render.FluxdoRenderPalette(blue: color)),
      ],
    );
    final a = endpoint(1, FluxSwatches.blue);
    final b = endpoint(.4, FluxSwatches.teal);
    final mixed = FluxThemeData.lerp(a, b, .25);
    final frames = <render.RenderThemeData>[];
    Widget paragraph() => Builder(
      builder: (context) {
        frames.add(render.RenderTheme.of(context));
        return const SizedBox.shrink();
      },
    );
    await tester.pumpWidget(
      _host(
        FluxTheme(
          data: mixed,
          child: Column(children: [paragraph(), paragraph()]),
        ),
        theme: a,
      ),
    );
    final frame = frames.last;
    expect(frames.first, same(frame));
    final foreground = Color.lerp(FluxSwatches.blue, FluxSwatches.teal, .25);
    expect(frame.linkColor, foreground);
    expect(mixed.colors.accentForeground, foreground);
    expect(mixed.colors.selectedForeground, foreground);
    expect(mixed.colors.accent, frame.colorScheme.primary);
    expect(mixed.colors.selected, frame.colorScheme.primary);
    expect(frame.extension<render.FluxdoRenderShapes>()!.resolve(20), 17);
    expect(
      frame.extension<render.FluxdoRenderPalette>()!.blue,
      Color.lerp(FluxSwatches.blue, FluxSwatches.teal, .25),
    );
  });

  testWidgets('局部配色、形状和字体在消费位置解析', (tester) async {
    final local = FluxThemeData.standard(
      brightness: Brightness.dark,
      density: FluxDensity.compact,
      inactiveTrack: FluxSwatches.blueGrey,
      textTheme: const FluxTypeScale(titleMedium: TextStyle(fontSize: 21)),
      extensions: const [
        UiShapes(scale: 0.2, max: 3),
        FluxEmphasis(accent: FluxSwatches.teal, selected: FluxSwatches.orange),
      ],
    );
    await tester.pumpWidget(
      _host(
        FluxTheme(
          data: local,
          child: const FluxEmptyState(
            icon: SizedBox(),
            title: '暂无结果',
            message: '稍后再试',
            animate: false,
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(FluxEmptyState));
    final theme = FluxTheme.of(context);
    expect(theme.brightness, Brightness.dark);
    expect(theme.density, FluxDensity.compact);
    expect(theme.colors.accent, FluxSwatches.teal);
    expect(theme.colors.selected, FluxSwatches.orange);
    expect(theme.colors.inactiveTrack, FluxSwatches.blueGrey);
    expect(theme.colors.progress, local.colorScheme.primary);
    expect(theme.colors.page, local.colors.page);
    expect(theme.colors.link, local.colorScheme.primary);
    expect(theme.shapes.resolve(24), 3);
    expect(tester.widget<Text>(find.text('暂无结果')).style?.fontSize, 21);
    expect(
      tester.widget<Text>(find.text('稍后再试')).style?.color,
      local.colorScheme.onSurfaceVariant,
    );
  });

  testWidgets('切换外层主题时沿用宿主插值，结束后不保留上一套颜色', (tester) async {
    final page = Builder(
      builder: (context) {
        final data = FluxTheme.of(context);
        final theme = FluxTheme.of(context);
        expect(data.brightness, theme.brightness);
        expect(data.colors.surface, theme.colorScheme.surface);
        expect(data.text.body, theme.textTheme.bodyMedium);
        return const SizedBox(key: ValueKey('content'));
      },
    );
    final light = FluxThemeData.standard();
    final dark = FluxThemeData.standard(brightness: Brightness.dark);
    Color surface() =>
        FluxTheme.of(tester.element(find.byKey(const ValueKey('content'))))
            .colors
            .surface;
    await tester.pumpWidget(_host(page, theme: light));
    expect(surface(), light.colorScheme.surface);
    await tester.pumpWidget(_host(page, theme: dark));
    await tester.pump(const Duration(milliseconds: 80));
    expect(surface(), isNot(light.colorScheme.surface));
    expect(surface(), isNot(dark.colorScheme.surface));
    await tester.pumpAndSettle();
    expect(surface(), dark.colorScheme.surface);
  });

  testWidgets('局部密度控制触控高度，控件的显式参数优先', (tester) async {
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => FluxTheme(
            data: FluxTheme.of(context).copyWith(density: FluxDensity.compact),
            child: const Column(
              children: [
                FluxSwitch(value: false, onChanged: null),
                FluxSwitch(
                  value: false,
                  onChanged: null,
                  style: FluxSwitchStyle(density: FluxDensity.touch),
                ),
              ],
            ),
          ),
        ),
        theme: FluxThemeData.standard(density: FluxDensity.touch),
      ),
    );
    expect(tester.getSize(find.byType(FluxSwitch).first).height, 40);
    expect(tester.getSize(find.byType(FluxSwitch).last).height, 48);
  });

  testWidgets('局部主题跨导航层传给弹窗和变形弹层的 builder', (tester) async {
    const origin = ValueKey('source');
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => FluxTheme(
            data: FluxTheme.of(context)
                .copyWith(shapes: const FluxShapes(max: 2)),
            child: const SizedBox(key: origin),
          ),
        ),
      ),
    );
    final source = tester.element(find.byKey(origin));
    final navigator = Navigator.of(source);
    Widget content(BuildContext context) =>
        Text(FluxTheme.of(context).shapes.resolve(16).toString());
    for (final open in [
      () => showAppDialog<void>(
        context: source,
        suspendDynamicContent: false,
        builder: content,
      ),
      () => showAppGeneralDialog<void>(
        context: source,
        suspendDynamicContent: false,
        pageBuilder: (context, _, _) => content(context),
      ),
      () => showAppMorphSheet<void>(
        context: source,
        fromRect: const Rect.fromLTWH(10, 10, 240, 80),
        suspendDynamicContent: false,
        builder: content,
      ),
    ]) {
      final closed = open();
      await tester.pumpAndSettle();
      expect(find.text('2.0'), findsOneWidget);
      navigator.pop();
      await tester.pumpAndSettle();
      await closed;
    }
  });
}
