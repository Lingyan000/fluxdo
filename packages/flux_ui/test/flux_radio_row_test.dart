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
  Widget? list,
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
            child:
                list ??
                const Column(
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
  const choices = FluxListGroup(
    children: [
      FluxRadioRow.choice(value: 1, title: Text('跟随系统')),
      FluxRadioRow.choice(
        value: 2,
        title: Text('浅色'),
        subtitle: Text('始终选择明亮背景'),
      ),
      FluxRadioRow.choice(value: 3, title: Text('深色'), enabled: false),
    ],
  );
  final check = find.byWidgetPredicate(
    (w) => w is FluxGlyph && w.kind == FluxGlyphKind.check,
  );

  testWidgets('选中行四角舒展，右勾与主题底色联动，切换保留每行宽度和文字位置', (tester) async {
    final changes = <int?>[];
    Future<void> show(int value) =>
        tester.pumpWidget(_group(changes, value: value, list: choices));
    await show(1);
    await tester.pumpAndSettle();
    final middle = rows.at(1);
    final frame = tester.getRect(middle);
    final title = tester.getRect(find.text('浅色'));
    expect(frame.top - tester.getBottomLeft(rows.first).dy, choices.gap);
    expect(title.left, frame.left + 18);
    expect(check, findsOneWidget);
    expect(tester.getSemantics(find.byType(RadioGroup<int>)).childrenCount, 3);
    await tester.tap(rows.first);
    await tester.tap(find.text('始终选择明亮背景'));
    expect(changes, [2]);
    expect(tester.getSemantics(middle), isSemantics(isChecked: false));
    await show(2);
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getRect(middle), frame);
    expect(tester.getRect(find.text('浅色')), title);
    expect(check, findsNWidgets(2));
    await tester.pumpAndSettle();
    expect(check, findsOneWidget);
    expect(tester.getCenter(check), Offset(frame.right - 30, frame.center.dy));
    expect(tester.getRect(find.text('浅色')), title);
    expect(
      middle,
      paints..rsuperellipse(
        rsuperellipse: testTheme.shapes
            .borderRadius(20)
            .toRSuperellipse(Offset.zero & frame.size),
        color: testTheme.colors.selected.withValues(alpha: .09),
      ),
    );
    Color? ink(String text) =>
        DefaultTextStyle.of(tester.element(find.text(text))).style.color;
    expect(ink('浅色'), testTheme.colors.selected);
    expect(ink('始终选择明亮背景'), testTheme.colors.secondary);
    expect(
      tester.getSemantics(middle),
      isSemantics(isChecked: true, isInMutuallyExclusiveGroup: true),
    );
  });

  testWidgets('禁用选中项仍保留勾，方向键跳过禁用行，RTL 减少动画不延迟更新', (tester) async {
    final changes = <int?>[];
    Future<void> show(int value) => tester.pumpWidget(
      _group(
        changes,
        value: value,
        media: const MediaQueryData(disableAnimations: true),
        direction: TextDirection.rtl,
        list: choices,
      ),
    );
    await show(3);
    await tester.pumpAndSettle();
    expect(tester.widget<FluxGlyph>(check).color, testTheme.colors.disabled);
    expect(
      tester.getSemantics(rows.last),
      isSemantics(isChecked: true, isEnabled: false, hasTapAction: false),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(changes, [2]);
    await show(2);
    final frame = tester.getRect(rows.at(1));
    expect(tester.getCenter(check), Offset(frame.left + 30, frame.center.dy));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('窄屏大字下，尾部操作和整行点击各自响应且布局稳定', (tester) async {
    final changes = <int?>[];
    var taps = 0;
    final action = SizedBox(
      width: 96,
      height: 48,
      child: GestureDetector(
        onTap: () => taps++,
        behavior: HitTestBehavior.opaque,
        child: const Center(child: Text('下载')),
      ),
    );
    Future<void> show(int value) => tester.pumpWidget(
      _group(
        changes,
        value: value,
        media: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
        list: Center(
          child: SizedBox(
            width: 280,
            child: FluxListGroup(
              children: [
                FluxRadioRow.choice(value: 1, title: const Text('默认')),
                FluxRadioRow.choice(
                  value: 2,
                  title: const Text('字体和显示效果'),
                  secondary: action,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await show(1);
    final bounds = tester.getRect(find.byWidget(action));
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(changes, isEmpty);
    await tester.tap(find.text('字体和显示效果'));
    expect(changes, [2]);
    await show(2);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byWidget(action)), bounds);
    expect(tester.getTopRight(check).dx, lessThan(bounds.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('即时确认选项再点当前项仍提交，禁用项无动作，读屏维持单选语义', (tester) async {
    var calls = 0;
    final options = find.byType(FluxChoiceRow);
    await tester.pumpWidget(
      progressHost(
        FluxListGroup(
          children: [
            FluxChoiceRow(
              selected: true,
              title: const Text('当前'),
              onTap: () => calls++,
            ),
            FluxChoiceRow(
              selected: false,
              title: const Text('停用'),
              enabled: false,
              onTap: () => calls++,
            ),
          ],
        ),
      ),
    );
    expect(
      tester.getSemantics(options.first),
      isSemantics(
        isChecked: true,
        hasTapAction: true,
        isInMutuallyExclusiveGroup: true,
      ),
    );
    expect(
      tester.getSemantics(options.last),
      isSemantics(isEnabled: false, hasTapAction: false),
    );
    expect(check, findsOneWidget);
    await tester.tap(check);
    await tester.tap(options.last);
    expect(calls, 1);
  });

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
