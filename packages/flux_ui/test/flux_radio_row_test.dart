import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _group(
  List<int?> changes, {
  int value = 1,
  TextDirection direction = TextDirection.ltr,
  MediaQueryData media = const MediaQueryData(),
}) => WidgetsApp(
  color: testTheme.colors.surface,
  builder: (_, _) => MediaQuery(
    data: media,
    child: Directionality(
      textDirection: direction,
      child: FluxTheme(
        data: testTheme,
        child: FocusScope(
          autofocus: true,
          child: RadioGroup<int>(
            groupValue: value,
            onChanged: changes.add,
            child: const Column(
              children: [
                FluxRadioRow(value: 1, title: Text('跟随系统')),
                FluxRadioRow(value: 2, title: Text('浅色'), enabled: false),
                FluxRadioRow(
                  value: 3,
                  title: Text('深色'),
                  subtitle: Text('深色背景'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  final rows = find.byType(FluxRadioRow<int>);

  testWidgets('前置圆环居中，圆心和标题距行起点分别为 36 和 72', (tester) async {
    await tester.pumpWidget(_group([]));
    final row = tester.getRect(rows.first);
    final selected = tester.widget<FluxListRow>(find.byType(FluxListRow).first);
    final leading = find.byWidget(selected.leading!);
    expect(tester.getSize(leading), const Size.square(40));
    expect(tester.getCenter(leading), Offset(row.left + 36, row.center.dy));
    expect(tester.getTopLeft(find.text('跟随系统')).dx, row.left + 72);
    expect(
      leading,
      paints
        ..circle(radius: 8, strokeWidth: 2, color: testTheme.colors.selected)
        ..circle(radius: 4.5, color: testTheme.colors.selected),
    );
    final unselected = tester.widget<FluxListRow>(
      find.byType(FluxListRow).last,
    );
    expect(
      find.byWidget(unselected.leading!),
      paints
        ..circle(radius: 8, strokeWidth: 2, color: testTheme.colors.secondary),
    );
  });

  testWidgets('整行只有一个单选语义，点击空白处和说明都只请求一次，宿主决定选中值', (tester) async {
    final changes = <int?>[];
    await tester.pumpWidget(_group(changes));
    expect(tester.getSemantics(find.byType(RadioGroup<int>)).childrenCount, 3);
    expect(
      tester.getSemantics(rows.last),
      isSemantics(
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        isChecked: false,
        hasTapAction: true,
      ),
    );
    await tester.tap(rows.first);
    await tester.tapAt(tester.getCenter(rows.at(1)));
    expect(changes, isEmpty);
    await tester.tap(rows.last);
    await tester.pumpAndSettle();
    expect(changes, [3]);
    expect(tester.getSemantics(rows.first), isSemantics(isChecked: true));
    await tester.tap(find.text('深色背景'));
    expect(changes, [3, 3]);
    await tester.pumpWidget(_group(changes, value: 3));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(rows.last), isSemantics(isChecked: true));
  });

  testWidgets('选中的行被禁用时仍可用 Tab 进入，方向键跳过禁用行', (tester) async {
    final changes = <int?>[];
    await tester.pumpWidget(_group(changes, value: 2));
    expect(
      tester.getSemantics(rows.at(1)),
      isSemantics(isChecked: true, isEnabled: false, hasTapAction: false),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(rows.first), isSemantics(isFocused: true));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(changes, [3]);
    expect(tester.getSemantics(rows.last), isSemantics(isFocused: true));
  });

  testWidgets('RTL 前置圆环在右，两个减弱动效信号下切换均立即完成', (tester) async {
    for (final media in const [
      MediaQueryData(disableAnimations: true),
      MediaQueryData(reduceMotion: true),
    ]) {
      Future<void> show(int value) => tester.pumpWidget(
        _group([], value: value, media: media, direction: TextDirection.rtl),
      );
      await show(1);
      await tester.pumpAndSettle();
      await show(3);
      final row = tester.widget<FluxListRow>(find.byType(FluxListRow).last);
      final bounds = tester.getRect(rows.last);
      expect(
        tester.getCenter(find.byWidget(row.leading!)),
        Offset(bounds.right - 36, bounds.center.dy),
      );
      expect(tester.getTopRight(find.text('深色')).dx, bounds.right - 72);
      expect(tester.getSemantics(rows.last), isSemantics(isChecked: true));
      expect(tester.hasRunningAnimations, isFalse);
    }
  });
}
