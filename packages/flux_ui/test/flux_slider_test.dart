import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

Widget _host(
  Widget child, {
  double width = 264,
  FluxThemeData theme = testTheme,
  TextDirection direction = TextDirection.ltr,
  MediaQueryData media = const MediaQueryData(),
}) => Directionality(
  textDirection: direction,
  child: MediaQuery(
    data: media,
    child: FluxTheme(
      data: theme,
      child: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

void main() {
  final slider = find.byType(FluxSlider);

  testWidgets('居中刻度按起手点相对拖动，重建不累加偏移，点按中心保持当前值', (tester) async {
    double value = .25;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, update) => FluxSlider(
            value: value,
            relativeExtent: 400,
            divisions: 100,
            onChanged: (v) => update(() => value = v),
          ),
        ),
      ),
    );
    final center = tester.getCenter(slider);
    final drag = await tester.startGesture(center + const Offset(30, 0));
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(value, closeTo(.35, .0001));
    await drag.moveBy(const Offset(20, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(value, closeTo(.4, .0001));
    await tester.tapAt(center);
    expect(value, closeTo(.4, .0001));
    await tester.tapAt(center - const Offset(40, 0));
    expect(value, closeTo(.3, .0001));
  });

  testWidgets('连续值按轨道位置换算，触控两端可达，宿主拒绝后仍显示原值', (tester) async {
    final values = <double>[];
    await tester.pumpWidget(
      _host(FluxSlider(min: -1, max: 1, value: 0, onChanged: values.add)),
    );
    final bounds = tester.getRect(slider);
    await tester.tapAt(bounds.centerLeft + const Offset(1, 0));
    await tester.tapAt(bounds.center + const Offset(37, 0));
    await tester.tapAt(bounds.centerRight - const Offset(1, 0));
    await tester.pumpAndSettle();
    expect(values, [-1, closeTo(.37, .0001), 1]);
    expect(
      tester.getSemantics(slider),
      isSemantics(value: '50%', isSlider: true),
    );
  });

  testWidgets('逐档拖动过滤重复值，同帧反向拖回原档只结束一次', (tester) async {
    final changes = <double>[], starts = <double>[], ends = <double>[];
    await tester.pumpWidget(
      _host(
        FluxSlider(
          min: 0,
          max: 4,
          divisions: 4,
          value: 2,
          onChangeStart: starts.add,
          onChanged: changes.add,
          onChangeEnd: ends.add,
        ),
      ),
    );
    final center = tester.getCenter(slider);
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(50, 0));
    await gesture.moveBy(const Offset(5, 0));
    await gesture.moveTo(center);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(starts, [2]);
    expect(changes, [3, 2]);
    expect(ends, [2]);
  });

  testWidgets('横拖实时跟随，第二根手指不接管，取消不误报松手', (tester) async {
    var value = .5;
    var cancellations = 0;
    final ends = <double>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => FluxSlider(
            value: value,
            onChanged: (v) => setState(() => value = v),
            onChangeEnd: ends.add,
            onChangeCancel: () => cancellations++,
          ),
        ),
        direction: TextDirection.rtl,
      ),
    );
    final center = tester.getCenter(slider);
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(-50, 0));
    await tester.pump();
    expect(value, .75);
    expect(tester.getSemantics(slider), isSemantics(value: '75%'));
    await tester.tapAt(center + const Offset(74, 0));
    await tester.pump();
    expect(value, .75);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(cancellations, 1);
    expect(ends, isEmpty);
    expect(value, .75);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('滚动列表与长按说明不改值，横拖按当前设备阈值接管', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final changes = <double>[];
    var help = 0;
    await tester.pumpWidget(
      _host(
        ListView(
          controller: controller,
          children: [
            const SizedBox(height: 200),
            GestureDetector(
              onLongPress: () => help++,
              child: FluxSlider(value: .5, onChanged: changes.add),
            ),
            const SizedBox(height: 1200),
          ],
        ),
        media: const MediaQueryData(
          gestureSettings: DeviceGestureSettings(touchSlop: 4),
        ),
      ),
    );
    await tester.longPress(slider);
    expect(help, 1);
    final scroll = await tester.startGesture(
      tester.getCenter(slider) + const Offset(60, 0),
    );
    await tester.pump(kPressTimeout);
    await scroll.moveBy(const Offset(1, -6));
    await scroll.moveBy(const Offset(1, -36));
    await tester.pump();
    await scroll.cancel();
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(controller.offset, greaterThan(0));
    final offset = controller.offset;
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(3, 1));
    await tester.pump();
    expect(changes, isEmpty);
    await drag.moveBy(const Offset(3, 0));
    await tester.pump();
    expect(changes.single, closeTo(.53, .001));
    await drag.moveBy(const Offset(20, -36));
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.offset, offset);
  });

  testWidgets('拖动中禁用清除按压状态，原指针松手不会补交', (tester) async {
    final changes = <double>[], ends = <double>[];
    Widget host(bool enabled) => _host(
      FluxSlider(
        value: .5,
        onChanged: enabled ? changes.add : null,
        onChangeEnd: ends.add,
      ),
    );
    await tester.pumpWidget(host(true));
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(50, 0));
    await tester.pumpAndSettle();
    expect(changes, [.75]);
    await tester.pumpWidget(host(false));
    await gesture.moveBy(const Offset(50, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(changes, [.75]);
    expect(ends, isEmpty);
    await tester.pumpWidget(host(true));
    await tester.tapAt(tester.getCenter(slider) - const Offset(50, 0));
    expect(ends, [.25]);
  });

  testWidgets('键盘与读屏共用精确档位和单位，左右随阅读方向，端点不重复提交', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var value = 1.0;
    final changes = <double>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => FluxSlider(
            focusNode: focus,
            semanticLabel: '字号',
            value: value,
            min: .8,
            max: 1.4,
            divisions: 12,
            formatValue: (v) => '${(v * 100).round()}%',
            onChanged: (v) {
              changes.add(v);
              setState(() => value = v);
            },
          ),
        ),
        direction: TextDirection.rtl,
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(slider),
      isSemantics(
        isSlider: true,
        value: '100%',
        increasedValue: '105%',
        decreasedValue: '95%',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    Future<void> key(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await key(LogicalKeyboardKey.arrowLeft);
    expect(value, closeTo(1.05, .0001));
    await key(LogicalKeyboardKey.arrowRight);
    expect(value, 1);
    tester.semantics.increase(find.semantics.byLabel('字号'));
    await tester.pumpAndSettle();
    expect(value, closeTo(1.05, .0001));
    await key(LogicalKeyboardKey.home);
    await key(LogicalKeyboardKey.arrowDown);
    expect(value, .8);
    expect(tester.getSemantics(slider), isSemantics(hasDecreaseAction: false));
    await key(LogicalKeyboardKey.end);
    await key(LogicalKeyboardKey.arrowUp);
    expect(value, 1.4);
    expect(tester.getSemantics(slider), isSemantics(hasIncreaseAction: false));
    expect(changes, hasLength(5));
  });

  testWidgets('禁用与零跨度保留读屏名称和数值，不能拖动或用键盘激活', (tester) async {
    final changes = <double>[];
    for (final fixed in [true, false]) {
      await tester.pumpWidget(
        _host(
          FluxSlider(
            semanticLabel: '限制',
            min: 1,
            max: fixed ? 1 : 8,
            value: 1,
            formatValue: (v) => '${v.round()}秒',
            onChanged: fixed ? changes.add : null,
          ),
        ),
      );
      await tester.tap(slider);
      await tester.drag(slider, const Offset(40, 0));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      expect(
        tester.getSemantics(slider),
        isSemantics(
          label: '限制',
          value: '1秒',
          isSlider: true,
          isEnabled: false,
          hasIncreaseAction: false,
          hasDecreaseAction: false,
        ),
      );
    }
  });

  testWidgets('紧凑密度和局部圆角生效，刻度过密仍能逐格调节', (tester) async {
    final theme = testTheme.copyWith(
      density: FluxDensity.compact,
      shapes: const FluxShapes(max: 3),
    );
    final changes = <double>[];
    await tester.pumpWidget(
      _host(
        FluxSlider(
          value: 50000,
          max: 100000,
          divisions: 100000,
          semanticLabel: '上限',
          formatValue: (v) => v.round().toString(),
          onChanged: changes.add,
        ),
        theme: theme,
      ),
    );
    expect(tester.getSize(slider), const Size(264, 40));
    expect(
      slider,
      paints
        ..clipRRect(
          rrect: RRect.fromRectAndRadius(
            const Rect.fromLTRB(24, 12, 240, 28),
            const Radius.circular(3),
          ),
        )
        ..rrect()
        ..rrect()
        ..rrect(color: theme.colors.selected),
    );
    tester.semantics.increase(find.semantics.byLabel('上限'));
    expect(changes, [50001]);
  });

  testWidgets('鼠标拖动字号时，提示按内容收紧并跟随手柄，不覆盖设置面板', (tester) async {
    var value = 1.0;
    final entry = OverlayEntry(
      builder: (_) => Center(
        child: SizedBox(
          width: 304,
          child: StatefulBuilder(
            builder: (context, setState) => FluxSlider(
              value: value,
              min: .8,
              max: 1.4,
              divisions: 12,
              horizontalPadding: 0,
              formatValue: (v) => '${(v * 100).round()}%',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      _host(
        SizedBox(height: 320, child: Overlay(initialEntries: [entry])),
        width: 480,
      ),
    );
    final bounds = tester.getRect(slider);
    // 轨道两端各留半个轨道高度，十二档之间相隔 24。
    final start = bounds.center - const Offset(48, 0);
    final drag = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    for (final (dx, label) in [(24.0, '105%'), (-24.0, '95%')]) {
      final pointer = start + Offset(dx, 0);
      await drag.moveTo(pointer);
      await tester.pump();
      final bubble = tester.getRect(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(bubble.width, lessThan(bounds.width));
      expect(bubble.bottom, lessThan(bounds.top));
      expect(bubble.center.dx, closeTo(pointer.dx, .01));
      expect(tester.getRect(slider), bounds);
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('95%'), findsNothing);
    entry.remove();
    entry.dispose();
  });

  testWidgets('减弱动效保留手柄反馈和热区，拖动提示跟随宿主值且不重复读屏', (tester) async {
    for (final media in const [
      MediaQueryData(reduceMotion: true),
      MediaQueryData(disableAnimations: true),
    ]) {
      var value = 2.0;
      final entry = OverlayEntry(
        builder: (_) => _host(
          StatefulBuilder(
            builder: (context, setState) => FluxSlider(
              semanticLabel: '时间',
              value: value,
              max: 4,
              divisions: 4,
              formatValue: (v) => '${v.round()}秒',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
          media: media,
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(initialEntries: [entry]),
        ),
      );
      final bounds = tester.getRect(slider);
      final drag = await tester.startGesture(bounds.center);
      await drag.moveBy(const Offset(50, 0));
      await tester.pump();
      expect(tester.getRect(slider), bounds);
      expect(tester.hasRunningAnimations, isFalse);
      expect(find.text('3秒'), findsOneWidget);
      expect(find.semantics.byValue('3秒'), findsOne);
      expect(find.semantics.byLabel('3秒'), findsNothing);
      await drag.up();
      await tester.pump();
      expect(find.text('3秒'), findsNothing);
      entry.remove();
      entry.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
