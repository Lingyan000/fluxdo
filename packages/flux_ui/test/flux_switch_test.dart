import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart' show kPressTimeout;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(
  Widget child, {
  FluxThemeData theme = testTheme,
  TextDirection direction = TextDirection.ltr,
  MediaQueryData media = const MediaQueryData(),
}) => Directionality(
  textDirection: direction,
  child: MediaQuery(
    data: media,
    child: FluxTheme(
      data: theme,
      child: Center(child: child),
    ),
  ),
);

void main() {
  final control = find.byType(FluxSwitch);
  final parts = find.descendant(
    of: control,
    matching: find.byType(DecoratedBox),
  );
  final track = parts.first;
  final thumb = parts.last;

  BoxDecoration decoration(WidgetTester tester, Finder part) =>
      tester.widget<DecoratedBox>(part).decoration as BoxDecoration;

  testWidgets('两态滑块等大，密度只改变热区，颜色与圆角来自局部主题', (tester) async {
    for (final density in FluxDensity.values) {
      final theme = testTheme.copyWith(
        shapes: const FluxShapes(max: 3),
        density: density,
      );
      for (final value in [true, false]) {
        await tester.pumpWidget(
          _host(
            FluxSwitch(value: value, onChanged: (_) {}),
            theme: theme,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.getSize(track), const Size(52, 32));
        expect(tester.getSize(thumb), const Size.square(24));
        expect(tester.getSize(control), Size(60, density.minTarget));
        expect(tester.getRect(track).right, tester.getRect(control).right - 4);
        expect(
          decoration(tester, track).color,
          value ? theme.colors.selected : theme.colors.panelHighest,
        );
        expect(
          decoration(tester, track).borderRadius,
          theme.shapes.borderRadius(FluxShapes.fullThreshold),
        );
        expect(
          decoration(tester, thumb).color,
          value ? theme.colors.onSelected : theme.colors.outline,
        );
      }
    }
  });

  testWidgets('按压只拉伸滑块，取消复原，切换位置沿用快速空间弹簧', (tester) async {
    Widget build(bool value) =>
        _host(FluxSwitch(value: value, onChanged: (_) {}));
    await tester.pumpWidget(build(false));
    final start = tester.getCenter(thumb);
    final gesture = await tester.startGesture(start);
    await tester.pump(kPressTimeout);
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.getSize(thumb), const Size(32, 30));
    expect(tester.getSize(track), const Size(52, 32));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getSize(thumb), const Size.square(24));

    await tester.pumpWidget(build(true));
    await tester.pump(const Duration(milliseconds: 40));
    final curve = FluxMotion.fastSpatial.curveFor(
      const Duration(milliseconds: 320),
    );
    expect(
      tester.getCenter(thumb).dx - start.dx,
      closeTo(20 * curve.transform(40 / 320), .01),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(thumb).dx, start.dx + 20);
  });

  testWidgets('宿主只覆盖显式设置的状态色、内边距和密度', (tester) async {
    final style = FluxSwitchStyle(
      density: FluxDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? testTheme.colors.link
            : null,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? testTheme.colors.border
            : null,
      ),
    );
    await tester.pumpWidget(
      _host(FluxSwitch(value: true, onChanged: null, style: style)),
    );
    expect(tester.getSize(control), const Size(56, 40));
    expect(decoration(tester, track).color, testTheme.colors.link);
    expect(decoration(tester, thumb).color, testTheme.colors.border);
    await tester.pumpWidget(
      _host(FluxSwitch(value: false, onChanged: (_) {}, style: style)),
    );
    await tester.pumpAndSettle();
    expect(decoration(tester, track).color, testTheme.colors.panelHighest);
    expect(decoration(tester, thumb).color, testTheme.colors.outline);
  });

  testWidgets('反向布局拖动松手提交一次，宿主拒绝或系统取消均回到原位', (tester) async {
    final changes = <bool>[];
    await tester.pumpWidget(
      _host(
        FluxSwitch(value: false, onChanged: changes.add),
        direction: TextDirection.rtl,
        media: const MediaQueryData(reduceMotion: true),
      ),
    );
    expect(tester.getRect(track).left, tester.getRect(control).left + 4);
    final before = tester.getRect(thumb);
    for (final cancel in [true, false]) {
      final gesture = await tester.startGesture(tester.getCenter(control));
      await gesture.moveBy(const Offset(-26, 0));
      await tester.pump();
      expect(tester.getRect(thumb).left, lessThan(before.left));
      expect(changes, isEmpty);
      if (cancel) {
        await gesture.cancel();
      } else {
        await gesture.up();
      }
      await tester.pumpAndSettle();
      expect(tester.getRect(thumb), before);
    }
    expect(changes, [true]);
  });

  testWidgets('独立开关响应键盘，禁用时停止激活并保留开关语义', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final changes = <bool>[];
    Widget build(bool enabled) => _host(
      FluxSwitch(
        focusNode: focus,
        value: true,
        semanticLabel: '设置',
        onChanged: enabled ? changes.add : null,
      ),
    );
    await tester.pumpWidget(build(true));
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(changes, [false, false]);
    await tester.pumpWidget(build(false));
    await tester.pumpAndSettle();
    await tester.tap(control);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(changes, [false, false]);
    expect(
      tester.getSemantics(find.bySemanticsLabel('设置')),
      matchesSemantics(
        label: '设置',
        hasEnabledState: true,
        isEnabled: false,
        hasToggledState: true,
        isToggled: true,
        hasTapAction: false,
      ),
    );
  });

  testWidgets('两种减弱动效信号均可中断滑块过渡，不影响新值显示', (tester) async {
    for (final media in const [
      MediaQueryData(reduceMotion: true),
      MediaQueryData(disableAnimations: true),
    ]) {
      Widget build(
        bool value, [
        MediaQueryData data = const MediaQueryData(),
      ]) => _host(
        FluxSwitch(value: value, onChanged: (_) {}),
        media: data,
      );
      await tester.pumpWidget(build(false));
      await tester.pumpAndSettle();
      final start = tester.getCenter(thumb);
      await tester.pumpWidget(build(true));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(build(true, media));
      expect(tester.getCenter(thumb).dx, greaterThan(start.dx));
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(build(false, media));
      expect(tester.getCenter(thumb), start);
      expect(tester.hasRunningAnimations, isFalse);
    }
  });
}
