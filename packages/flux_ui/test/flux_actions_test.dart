import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(
  Widget child, {
  FluxThemeData theme = testTheme,
  double scale = 1,
  double width = 300,
  bool reduceMotion = false,
}) => WidgetsApp(
  color: theme.colors.surface,
  builder: (_, _) => MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(scale),
      reduceMotion: reduceMotion,
    ),
    child: FluxTheme(
      data: theme,
      child: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('主次按钮响应指针和键盘，禁用时保留名称与角色且不激活', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var count = 0;
    for (final variant in FluxButtonVariant.values) {
      Widget button(bool enabled) => _host(
        FluxButton(
          focusNode: focus,
          onPressed: enabled ? () => count++ : null,
          variant: variant,
          child: const Text('完成'),
        ),
      );
      final before = count;
      await tester.pumpWidget(button(true));
      final control = find.byType(FluxButton);
      await tester.tap(control);
      focus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(count, before + 3);
      expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
      await tester.pumpWidget(button(false));
      await tester.tap(control);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(count, before + 3);
      expect(
        tester.getSemantics(control),
        isSemantics(
          label: '完成',
          isButton: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
    }
  });

  testWidgets('主按钮撑满分配的宽度，按压变形不影响热区与标签位置', (tester) async {
    final button = find.byType(FluxButton);
    final fill = find
        .descendant(of: button, matching: find.byType(DecoratedBox))
        .last;
    double radius() {
      final decoration =
          tester.widget<DecoratedBox>(fill).decoration as ShapeDecoration;
      final shape = decoration.shape as RoundedSuperellipseBorder;
      return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
    }

    for (final reduced in [false, true]) {
      await tester.pumpWidget(
        _host(
          FluxButton(onPressed: () {}, child: const Text('完成')),
          reduceMotion: reduced,
        ),
      );
      final label = tester.getRect(find.text('完成'));
      expect(tester.getSize(button), const Size(300, 48));
      expect(tester.getSize(fill), const Size(300, 40));
      expect(radius(), 20);
      final gesture = await tester.startGesture(tester.getCenter(button));
      await tester.pump(const Duration(milliseconds: 120));
      if (reduced) {
        expect(radius(), 8);
      } else {
        await tester.pump(const Duration(milliseconds: 90));
        expect(radius(), inExclusiveRange(8, 20));
        await tester.pumpAndSettle();
        expect(radius(), 8);
      }
      expect(tester.getSize(button), const Size(300, 48));
      expect(tester.getRect(find.text('完成')), label);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(radius(), 20);
    }
  });

  testWidgets('当前值自动换行，长说明和放大文字撑高行，禁用后不可点击', (tester) async {
    const title = Text('打开方式');
    const value = Text('在独立窗口中打开');
    var calls = 0;
    Widget row(bool enabled) => FluxListRow(
      title: title,
      value: value,
      enabled: enabled,
      onTap: () => calls++,
    );
    await tester.pumpWidget(_host(row(true), width: 460));
    final heading = find.byWidget(title);
    final current = find.byWidget(value);
    expect(
      tester.getRect(current).top,
      lessThan(tester.getRect(heading).bottom),
    );
    await tester.tap(current);
    expect(calls, 1);
    await tester.pumpWidget(_host(row(false), width: 180, scale: 2));
    expect(
      tester.getRect(current).top,
      greaterThanOrEqualTo(tester.getRect(heading).bottom),
    );
    await tester.tap(heading);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开关行共用一个焦点和开关语义，点文字、点尾部、拖动和键盘各提交一次', (tester) async {
    final changes = <bool>[];
    final focus = FocusNode();
    addTearDown(focus.dispose);
    Widget row(bool enabled) => FluxSwitchRow(
      title: const Text('自动播放'),
      subtitle: const Text('滚动时暂停'),
      value: false,
      onChanged: enabled ? changes.add : null,
      focusNode: focus,
    );
    await tester.pumpWidget(_host(row(true)));
    final tile = find.byType(FluxSwitchRow);
    final node = tester.getSemantics(tile);
    expect(
      node,
      isSemantics(hasToggledState: true, isToggled: false, hasTapAction: true),
    );
    expect(node.childrenCount, 0);
    expect(node.label, contains('自动播放'));
    await tester.tap(find.text('自动播放'));
    await tester.tap(find.byType(FluxSwitch));
    await tester.drag(find.byType(FluxSwitch), const Offset(36, 0));
    await tester.pumpAndSettle();
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(changes, [true, true, true, true]);
    await tester.pumpWidget(_host(row(false)));
    await tester.tap(tile);
    await tester.tap(find.byType(FluxSwitch));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(changes.length, 4);
    expect(
      tester.getSemantics(tile),
      isSemantics(isEnabled: false, hasTapAction: false),
    );
  });

  testWidgets('单行和双行保持各自的基准高度，操作区与阅读方向的末端对齐', (tester) async {
    for (final density in FluxDensity.values) {
      final theme = testTheme.copyWith(density: density);
      await tester.pumpWidget(
        _host(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FluxListRow(
                title: Text('方式'),
                trailing: SizedBox.square(dimension: 20),
              ),
              FluxSwitchRow(title: Text('开关'), value: true, onChanged: null),
              FluxSwitchRow(
                title: Text('项目'),
                subtitle: Text('说明'),
                value: true,
                onChanged: null,
              ),
            ],
          ),
          theme: theme,
        ),
      );
      final rows = find.byType(FluxListRow);
      final heights = density == FluxDensity.touch
          ? [56, 56, 72]
          : [48, 48, 64];
      for (final (i, height) in heights.indexed) {
        final row = rows.at(i);
        expect(tester.getSize(row).height, height);
        final trailing = tester.widget<FluxListRow>(row).trailing!;
        expect(
          tester.getRect(find.byWidget(trailing)).right,
          tester.getRect(row).right - FluxSpacing.large,
        );
      }
    }
  });
}
