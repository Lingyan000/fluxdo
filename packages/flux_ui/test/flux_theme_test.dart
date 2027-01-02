import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  testWidgets('独立主题无需应用外壳，等值替换不通知消费者', (tester) async {
    final seen = <FluxDensity>[];
    final child = Builder(
      builder: (context) {
        seen.add(FluxTheme.of(context).density);
        return const SizedBox();
      },
    );
    for (final data in [
      testTheme,
      testTheme.copyWith(),
      testTheme.copyWith(density: FluxDensity.compact),
    ]) {
      await tester.pumpWidget(FluxTheme(data: data, child: child));
    }
    expect(seen, [FluxDensity.touch, FluxDensity.compact]);
  });

  test('禁用优先于选中，顶栏和普通操作的默认前景分离', () {
    final colors = testTheme.colors;
    expect(colors.iconColor({}), colors.secondary);
    expect(colors.iconColor({}, prominent: true), colors.accent);
    expect(colors.iconColor({WidgetState.selected}), colors.selected);
    expect(
      colors.iconColor({
        WidgetState.disabled,
        WidgetState.selected,
      }, prominent: true),
      colors.disabled,
    );
  });

  testWidgets('文字按钮与选中图标使用前景色，实心按钮使用原色对', (tester) async {
    final scheme = FluxPalette.dark;
    final theme = FluxThemeData.standard(
      colorScheme: scheme,
      extensions: [
        FluxEmphasis(
          accent: scheme.onSurface,
          selected: scheme.onSurfaceVariant,
          accentFill: scheme.primary,
          selectedFill: scheme.primary,
        ),
      ],
    );
    final colors = theme.colors;
    expect(colors.iconColor({}, prominent: true), scheme.onSurface);
    expect(colors.iconColor({WidgetState.selected}), scheme.onSurfaceVariant);
    expect(colors.selected, scheme.primary);
    expect(colors.accent, scheme.primary);
    await tester.pumpWidget(
      progressHost(
        FluxTheme(
          data: theme,
          child: Row(
            children: [
              FluxButton(
                onPressed: () {},
                variant: FluxButtonVariant.plain,
                child: const Text('全部'),
              ),
              FluxButton(onPressed: () {}, child: const Text('确认')),
            ],
          ),
        ),
      ),
    );
    Color? ink(String text) =>
        DefaultTextStyle.of(tester.element(find.text(text))).style.color;
    expect(ink('全部'), scheme.onSurface);
    expect(ink('确认'), scheme.onPrimary);
  });

  test('形状风格按设计半径换算，胶囊只受上限约束', () {
    const compact = FluxShapes(scale: 0.6);
    const sharp = FluxShapes(scale: 0.2, max: 3);
    expect(compact.resolve(10), 6);
    expect(compact.resolve(100), 100);
    expect(sharp.resolve(100), 3);
    expect(sharp.resolve(10), 2);
    expect(sharp.circle(), isA<RoundedSuperellipseBorder>());
  });
}
