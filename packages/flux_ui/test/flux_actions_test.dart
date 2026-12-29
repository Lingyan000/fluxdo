import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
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
  testWidgets('鼠标和键盘切换只影响轮廓，不转移焦点或丢失按压悬停', (tester) async {
    final node = FocusNode();
    final states = WidgetStatesController();
    addTearDown(node.dispose);
    addTearDown(states.dispose);
    var taps = 0;
    await tester.pumpWidget(
      FluxInputTracker(
        platform: TargetPlatform.windows,
        child: _host(
          FluxPressable(
            autofocus: true,
            focusNode: node,
            statesController: states,
            onTap: () => taps++,
            child: const SizedBox(height: 56),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(node.hasFocus, isTrue);
    expect(states.value, isNot(contains(WidgetState.focused)));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
    expect(states.value, contains(WidgetState.focused));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(FluxPressable)));
    await tester.pump();
    expect(node.hasFocus, isTrue);
    expect(states.value, contains(WidgetState.hovered));
    expect(states.value, isNot(contains(WidgetState.focused)));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(taps, 2);
    expect(states.value, contains(WidgetState.focused));
    await mouse.down(tester.getCenter(find.byType(FluxPressable)));
    await tester.pump(const Duration(milliseconds: 150));
    expect(states.value, contains(WidgetState.pressed));
    expect(states.value, isNot(contains(WidgetState.focused)));
    await mouse.up();
    await mouse.removePointer();
    expect(taps, 3);
  });

  testWidgets('触摸后鼠标只移入也能悬停，离开后键盘可继续操作', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final controller = WidgetStatesController();
    addTearDown(controller.dispose);
    var taps = 0;
    await tester.pumpWidget(
      _host(
        FluxPressable(
          focusNode: focus,
          statesController: controller,
          onTap: () => taps++,
          child: const SizedBox(height: 60),
        ),
      ),
    );
    final button = find.byType(FluxPressable);
    await tester.tap(button);
    await tester.pump();
    expect(taps, 1);
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(tester.getCenter(button));
    await tester.pump();
    expect(controller.value, contains(WidgetState.hovered));
    expect(controller.value, isNot(contains(WidgetState.focused)));
    await pointer.moveTo(Offset.zero);
    await tester.pump();
    expect(controller.value, isNot(contains(WidgetState.hovered)));
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(controller.value, contains(WidgetState.focused));
    expect(taps, 2);
    await pointer.removePointer();
  });

  testWidgets('表面的描边、投影和底色变化不会中断正在编辑的输入框', (tester) async {
    final controller = TextEditingController(text: '选中内容');
    addTearDown(controller.dispose);
    Widget host(bool active) => WidgetsApp(
      color: testTheme.colors.surface,
      pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
        settings: settings,
        pageBuilder: (context, _, _) => builder(context),
      ),
      home: FluxTheme(
        data: testTheme,
        child: Center(
          child: FluxSurface(
            shape: RoundedSuperellipseBorder(
              side: active ? const BorderSide() : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            elevation: active ? 2 : 0,
            color: active ? testTheme.colors.surface : testTheme.colors.panel,
            child: FluxTextField(controller: controller),
          ),
        ),
      ),
    );
    final field = find.byType(FluxTextField);
    final editable = find.byType(EditableText);
    await tester.pumpWidget(host(false));
    await tester.tap(field);
    await tester.pump();
    controller.selection = const TextSelection(baseOffset: 1, extentOffset: 3);
    await tester.pump();
    final state = tester.state<EditableTextState>(editable);
    final input = controller.value;
    tester.testTextInput.log.clear();
    for (final active in [true, false]) {
      await tester.pumpWidget(host(active));
      expect(tester.state<EditableTextState>(editable), same(state));
      expect(controller.value, input);
      expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
    }
    expect(
      tester.testTextInput.log.where(
        (event) =>
            event.method == 'TextInput.clearClient' ||
            event.method == 'TextInput.hide',
      ),
      isEmpty,
    );
  });

  testWidgets('小号悬浮按钮保留 40 的可见轮廓，手指可点中额外热区', (tester) async {
    var tapped = 0;
    Widget host(FluxDensity density) => _host(
      Center(
        child: FluxFloatingButton.small(
          tooltip: '回到顶部',
          onPressed: () => tapped++,
          child: const SizedBox.square(dimension: 24),
        ),
      ),
      theme: testTheme.copyWith(density: density),
    );
    final target = find.byType(FluxFloatingButton);
    final face = find.descendant(
      of: target,
      matching: find.byType(FluxSurface),
    );
    await tester.pumpWidget(host(FluxDensity.touch));
    expect(tester.getSize(target), const Size.square(48));
    expect(tester.getSize(face), const Size.square(40));
    expect(tester.getCenter(face), tester.getCenter(target));
    final edge = tester.getCenter(target) - const Offset(22, 0);
    await tester.tapAt(edge);
    expect(tapped, 1);
    await tester.pumpWidget(host(FluxDensity.compact));
    expect(tester.getSize(target), const Size.square(40));
    await tester.tapAt(edge);
    expect(tapped, 1);
    await tester.tap(target);
    expect(tapped, 2);
  });

  testWidgets('叠加表面保留标题的字号和省略规则', (tester) async {
    await tester.pumpWidget(
      _host(
        const DefaultTextStyle(
          style: TextStyle(fontSize: 22),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: FluxSurface(child: Text('标题')),
        ),
      ),
    );
    final style = DefaultTextStyle.of(tester.element(find.text('标题')));
    expect(style.style.fontSize, 22);
    expect(style.maxLines, 1);
    expect(style.overflow, TextOverflow.ellipsis);
  });

  testWidgets('图标按钮保留独立名称、固定热区和受控选中值，取消不提交', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var taps = 0;
    final icon = GlobalKey();
    Widget host({
      bool selected = false,
      bool enabled = true,
      bool compact = false,
    }) => _host(
      Center(
        child: FluxIconButton(
          label: '书签',
          focusNode: focus,
          selected: selected,
          icon: Semantics(
            key: icon,
            label: '图形',
            child: const SizedBox.square(dimension: 24),
          ),
          onPressed: enabled ? () => taps++ : null,
        ),
      ),
      theme: testTheme.copyWith(
        density: compact ? FluxDensity.compact : FluxDensity.touch,
      ),
      reduceMotion: compact,
    );
    final button = find.byType(FluxIconButton);
    await tester.pumpWidget(host());
    expect(tester.getSize(button), const Size.square(48));
    expect(find.semantics.byLabel('图形'), findsNothing);
    expect(find.semantics.byLabel('书签'), findsOne);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    final rect = tester.getRect(find.byKey(icon));
    final finger = await tester.startGesture(
      tester.getTopLeft(button) + const Offset(2, 2),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(icon)), rect);
    await finger.cancel();
    await tester.pumpAndSettle();
    expect(taps, 0);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(taps, 1);
    expect(
      tester.getSemantics(button),
      isSemantics(isButton: true, isSelected: false),
    );
    await tester.pumpWidget(host(selected: true, compact: true));
    expect(tester.getSize(button), const Size.square(40));
    expect(IconTheme.of(icon.currentContext!).fill, 1);
    expect(tester.getSemantics(button), isSemantics(isSelected: true));
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(
      host(selected: true, enabled: false, compact: true),
    );
    await tester.tap(button);
    expect(taps, 1);
    expect(
      tester.getSemantics(button),
      isSemantics(isEnabled: false, isSelected: true, hasTapAction: false),
    );
  });

  testWidgets('悬停图标展示提示，离开后停帧，提示不重复读屏名称', (tester) async {
    final entry = OverlayEntry(
      builder: (_) => Center(
        child: FluxIconButton(
          label: '查看',
          icon: const SizedBox.square(dimension: 24),
          onPressed: () {},
        ),
      ),
    );
    await tester.pumpWidget(_host(Overlay(initialEntries: [entry])));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: tester.getCenter(find.byType(FluxIconButton)),
    );
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pumpAndSettle();
    expect(find.text('查看'), findsOneWidget);
    expect(find.semantics.byLabel('查看'), findsOne);
    await mouse.removePointer();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('查看'), findsNothing);
    expect(find.semantics.byLabel('查看'), findsOne);
    expect(tester.hasRunningAnimations, isFalse);
    entry.remove();
    entry.dispose();
  });

  testWidgets('联排按钮按值定位，键盘请求等待宿主确认后才改变选中语义', (tester) async {
    final requests = <int>[];
    Widget group(List<int> values, int selected) => _host(
      FluxButtonGroup<int>(
        values: values,
        selected: selected,
        onSelected: requests.add,
        buttonBuilder: (_, index, active, onPressed) => FluxButton(
          onPressed: onPressed,
          variant: active ? FluxButtonVariant.filled : FluxButtonVariant.tonal,
          child: Text('选项${values[index]}'),
        ),
      ),
    );
    await tester.pumpWidget(group([1, 2], 1));
    final second = find.text('选项2');
    final focus = Focus.of(tester.element(second));
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(requests, [2]);
    expect(tester.getSemantics(second), isSemantics(isSelected: false));
    await tester.pumpWidget(group([2, 1], 2));
    expect(focus.hasFocus, isTrue);
    expect(
      tester.getSemantics(second),
      isSemantics(
        label: '选项2',
        isButton: true,
        isSelected: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
      ),
    );
    await tester.tap(find.text('选项1'));
    expect(requests, [2, 1]);
    await tester.pumpAndSettle();
  });

  testWidgets('滑杆行换行时保持阅读顺序，数值和读屏只用一份格式', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final changes = <double>[];
    final ends = <double>[];
    Widget row(double value, {bool enabled = true}) => _host(
      FluxSliderRow(
        title: '等待时间',
        subtitle: const Text('松开后生效'),
        focusNode: focus,
        value: value,
        max: 60,
        divisions: 6,
        formatValue: (v) => '${v.round()} 秒',
        onChanged: enabled ? changes.add : null,
        onChangeEnd: ends.add,
      ),
      width: 190,
      scale: 2,
    );
    await tester.pumpWidget(row(20));
    final slider = find.byType(FluxSlider);
    final title = tester.getRect(find.text('等待时间'));
    final value = tester.getRect(find.text('20 秒'));
    final note = tester.getRect(find.text('松开后生效'));
    expect(value.top, greaterThanOrEqualTo(title.bottom));
    expect(note.top, greaterThanOrEqualTo(value.bottom));
    expect(tester.getRect(slider).top, greaterThanOrEqualTo(note.bottom));
    expect(find.semantics.byLabel('等待时间'), findsOne);
    expect(find.semantics.byValue('20 秒'), findsOne);
    expect(find.semantics.byLabel('20 秒'), findsNothing);
    expect(find.semantics.byLabel('松开后生效'), findsOne);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(changes, [30]);
    expect(ends, [30]);
    expect(find.text('20 秒'), findsOneWidget);
    await tester.pumpWidget(row(30, enabled: false));
    expect(find.text('30 秒'), findsOneWidget);
    expect(
      tester.getSemantics(slider),
      isSemantics(
        label: '等待时间',
        value: '30 秒',
        isSlider: true,
        isEnabled: false,
        hasIncreaseAction: false,
        hasDecreaseAction: false,
      ),
    );
    await tester.tap(slider);
    expect(changes, [30]);
    expect(ends, [30]);
  });

  testWidgets('触控按钮有独立名称，热区满足 Android 和 iOS 的触控下限', (tester) async {
    for (final variant in FluxButtonVariant.values) {
      await tester.pumpWidget(
        _host(
          FluxButton(
            onPressed: () {},
            variant: variant,
            child: const Text('完成'),
          ),
        ),
      );
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    }
  });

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
      tester.getSemantics(find.text('自动播放')),
      isSemantics(
        hasToggledState: true,
        isToggled: false,
        isEnabled: false,
        hasTapAction: false,
      ),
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
