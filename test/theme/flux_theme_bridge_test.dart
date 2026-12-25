import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

Widget _host(Widget home, {ThemeData? theme}) => MaterialApp(
  theme: theme,
  builder: (_, child) => AppThemeBridge(child: child!),
  home: home,
);

void main() {
  test('实色控件配对使用宿主主题的前景，墨色控件跟随反色', () {
    for (final scheme in [
      ThemeData.light().colorScheme,
      ThemeData.dark().colorScheme,
    ]) {
      final regular = UiEmphasis.fallback(scheme).colorsFor(scheme);
      expect(regular.onAccent, scheme.onPrimary);
      expect(regular.onSelected, scheme.onPrimary);
      expect(regular.tonal, scheme.secondaryContainer);
      expect(regular.onTonal, scheme.onSecondaryContainer);
      final ink = UiEmphasis(
        accent: scheme.onSurface,
        selected: scheme.onSurface,
      ).colorsFor(scheme);
      expect(ink.onAccent, scheme.surface);
      expect(ink.onSelected, scheme.surface);
    }
  });

  testWidgets('旧主题的局部配色、形状和字体在消费位置解析', (tester) async {
    final local = ThemeData(
      brightness: Brightness.dark,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textTheme: const TextTheme(titleMedium: TextStyle(fontSize: 21)),
      extensions: const [
        UiShapes(scale: 0.2, max: 3),
        UiEmphasis(accent: Colors.teal, selected: Colors.orange),
      ],
    );
    await tester.pumpWidget(
      _host(
        Theme(
          data: local,
          child: const AppEmptyState(
            icon: SizedBox(),
            title: '暂无结果',
            message: '稍后再试',
            animate: false,
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(AppEmptyState));
    final theme = FluxTheme.of(context);
    expect(theme.brightness, Brightness.dark);
    expect(theme.density, FluxDensity.compact);
    expect(theme.colors.accent, Colors.teal);
    expect(theme.colors.selected, Colors.orange);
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
        final theme = Theme.of(context);
        expect(data.brightness, theme.brightness);
        expect(data.colors.surface, theme.colorScheme.surface);
        expect(data.text.body, theme.textTheme.bodyMedium);
        return const SizedBox(key: ValueKey('content'));
      },
    );
    final light = ThemeData.light();
    final dark = ThemeData.dark();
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
                M3eSwitch(value: false, onChanged: null),
                M3eSwitch(
                  value: false,
                  onChanged: null,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                ),
              ],
            ),
          ),
        ),
        theme: ThemeData(materialTapTargetSize: MaterialTapTargetSize.padded),
      ),
    );
    expect(tester.getSize(find.byType(M3eSwitch).first).height, 40);
    expect(tester.getSize(find.byType(M3eSwitch).last).height, 48);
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
        blur: false,
        suspendDynamicContent: false,
        builder: content,
      ),
      () => showAppGeneralDialog<void>(
        context: source,
        blur: false,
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
