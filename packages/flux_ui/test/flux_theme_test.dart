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
