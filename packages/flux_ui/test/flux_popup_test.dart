import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(
  Widget body, {
  bool reduced = true,
  double scale = 1,
  FluxDensity? density,
}) => WidgetsApp(
  color: testTheme.colors.surface,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(reduceMotion: reduced, textScaler: TextScaler.linear(scale)),
    child: FluxTheme(
      data: density == null ? testTheme : testTheme.copyWith(density: density),
      child: FluxControlLabels(
        back: '返回',
        close: '关闭',
        delete: '删除',
        dismiss: '取消',
        menu: '菜单',
        showMenu: '打开菜单',
        dismissMenu: '关闭菜单',
        child: child!,
      ),
    ),
  ),
  home: Center(child: body),
);

void _expectSelectionLabels(
  WidgetTester tester,
  Finder selected,
  Finder other,
) {
  final check = find.byWidgetPredicate(
    (w) => w is FluxGlyph && w.kind == FluxGlyphKind.check,
  );
  expect(tester.getSize(check), const Size.square(16));
  expect(tester.widget<FluxGlyph>(check).color, testTheme.colors.selected);
  expect(
    tester.getCenter(check).dy,
    closeTo(tester.getCenter(selected).dy, .5),
  );
  expect(tester.getTopLeft(selected).dx, tester.getTopLeft(other).dx);
  for (final label in [selected, other]) {
    expect(
      tester.getTopLeft(check).dx - tester.getTopRight(label).dx,
      greaterThanOrEqualTo(12),
    );
    final text = find.descendant(of: label, matching: find.byType(RichText));
    expect(
      tester.widget<RichText>(text).text.style!.color,
      label == selected
          ? testTheme.colors.selected
          : testTheme.colors.foreground,
    );
  }
}

Widget _shortDropdown({FocusNode? focusNode}) => FluxDropdown<int>(
  focusNode: focusNode,
  value: 2,
  selectedItemBuilder: (_, _) => const Text('触发器'),
  onChanged: (_) {},
  items: const [
    FluxDropdownItem(value: 1, label: '第一项', subtitle: '补充说明'),
    FluxDropdownItem(value: 2, label: '当前项', subtitle: '当前项说明'),
    FluxDropdownItem(value: 3, label: '单行项'),
  ],
);

void main() {
  testWidgets('菜单行跟随输入密度，单独指定的高度优先', (tester) async {
    for (final density in FluxDensity.values) {
      await tester.pumpWidget(
        _host(
          FluxMenuButton<int>(
            itemBuilder: (_) => const [
              FluxMenuItem<int>(child: Text('默认')),
              FluxSubmenuEntry<int>(
                icon: FluxGlyph(FluxGlyphKind.more),
                label: '子项',
                children: [],
              ),
              FluxMenuItem<int>(height: 56, child: Text('自定义')),
            ],
            child: const Text('打开'),
          ),
          density: density,
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final rows = find.byType(FluxMenuItem<int>);
      expect(tester.getSize(rows.first).height, density.minTarget);
      expect(
        tester.getSize(find.byType(FluxSubmenuEntry<int>)).height,
        density.minTarget,
      );
      expect(tester.getSize(rows.last).height, 56);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });
  testWidgets('带快捷操作的长菜单按可用高度展开，只有实际放不下时才滚动', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        FluxMenuButton<int>(
          headerActions: [
            for (var i = 0; i < 5; i++)
              FluxMenuAction(
                icon: const FluxGlyph(FluxGlyphKind.check),
                onTap: () {},
              ),
          ],
          itemBuilder: (_) => [
            for (var i = 0; i < 8; i++)
              FluxMenuItem(value: i, child: Text('操作$i')),
            const FluxMenuDivider(),
            const FluxMenuItem(value: 8, child: Text('设置')),
          ],
          child: const Text('打开'),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final first = find.text('操作0');
    final last = find.text('设置');
    final scroll = Scrollable.of(tester.element(first)).position;
    expect(DefaultTextStyle.of(tester.element(first)).style.fontSize, 15);
    expect(scroll.maxScrollExtent, 0);
    expect(last.hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(390, 340);
    await tester.pumpAndSettle();
    expect(scroll.maxScrollExtent, greaterThan(0));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
  });

  testWidgets('表单下拉菜单与操作菜单共用轮廓与留白，当前值和按压反馈独立', (tester) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 240,
          child: FluxDropdown<int>(
            label: '状态',
            value: 1,
            selectedItemBuilder: (_, _) => const Text('字段'),
            onChanged: (_) {},
            items: const [
              FluxDropdownItem(value: 1, label: '当前'),
              FluxDropdownItem(value: 2, label: '候选'),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('字段'));
    await tester.pumpAndSettle();
    final selected = find.text('当前');
    final next = find.text('候选');
    final surfaces = find.ancestor(
      of: selected,
      matching: find.byType(FluxSurface),
    );
    final panel = tester.getRect(surfaces.last);
    final shape =
        tester.widget<FluxSurface>(surfaces.last).shape
            as RoundedSuperellipseBorder;
    expect(
      shape.borderRadius,
      testTheme.shapes.borderRadius(FluxMenuStyle.panelRadius),
    );
    expect(panel.width, lessThan(240));
    Rect row(Finder label) => tester.getRect(
      find.ancestor(of: label, matching: find.byType(FluxPressable)).first,
    );
    expect(row(selected).left - panel.left, FluxMenuStyle.rowInset);
    expect(panel.right - row(selected).right, FluxMenuStyle.rowInset);
    expect(row(selected).top - panel.top, FluxMenuStyle.verticalInset);
    expect(panel.bottom - row(next).bottom, FluxMenuStyle.verticalInset);
    expect(row(selected).bottom, row(next).top);
    expect(
      row(selected).center.dy,
      closeTo(tester.getCenter(find.text('字段')).dy, 1),
    );
    _expectSelectionLabels(tester, selected, next);
    expect(tester.widget<FluxSurface>(surfaces.first).color, isNull);
    expect(
      tester.getTopLeft(selected).dx - panel.left,
      FluxMenuStyle.contentInset,
    );
    final check = find.byWidgetPredicate(
      (w) => w is FluxGlyph && w.kind == FluxGlyphKind.check,
    );
    expect(
      panel.right - tester.getTopRight(check).dx,
      FluxMenuStyle.contentInset,
    );

    final press = await tester.startGesture(tester.getCenter(next));
    await tester.pump(const Duration(milliseconds: 150));
    final layer = find.ancestor(of: next, matching: find.byType(DecoratedBox));
    final feedback =
        tester.widget<DecoratedBox>(layer.first).decoration as ShapeDecoration;
    expect(feedback.color!.a, greaterThan(0));
    expect(
      (feedback.shape as RoundedSuperellipseBorder).borderRadius,
      testTheme.shapes.borderRadius(FluxMenuStyle.rowRadius),
    );
    await press.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(surfaces.last), panel);
  });

  testWidgets('勾选菜单文字靠左，行尾勾与当前文字使用同一强调色', (tester) async {
    await tester.pumpWidget(
      _host(
        FluxMenuButton<int>(
          itemBuilder: (_) => const [
            FluxCheckedMenuItem(value: 1, checked: true, child: Text('当前')),
            FluxCheckedMenuItem(value: 2, checked: false, child: Text('候选')),
          ],
          child: const Text('打开'),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    _expectSelectionLabels(tester, find.text('当前'), find.text('候选'));
  });

  testWidgets('鼠标打开下拉只保留选中勾，键盘接管和鼠标移入不改变选择', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      FluxInputTracker(
        platform: TargetPlatform.windows,
        child: _host(_shortDropdown(focusNode: focus)),
      ),
    );
    BorderSide edge(String label) {
      final surface = find
          .ancestor(of: find.text(label), matching: find.byType(FluxSurface))
          .first;
      return (tester.widget<FluxSurface>(surface).shape
              as RoundedSuperellipseBorder)
          .side;
    }

    final trigger = find.byType(FluxDropdown<int>);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final origin = tester.getCenter(trigger);
    await mouse.addPointer(location: origin);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await mouse.down(origin);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(edge('当前项'), BorderSide.none);
    expect(
      find.byWidgetPredicate(
        (w) => w is FluxGlyph && w.kind == FluxGlyphKind.check,
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(edge('当前项'), BorderSide.none);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(edge('单行项').color, testTheme.colors.selected);
    expect(
      tester.getSemantics(find.text('单行项')).flagsCollection.isFocused,
      Tristate.isTrue,
    );
    await mouse.moveTo(tester.getCenter(find.text('第一项')));
    await tester.pumpAndSettle();
    expect(edge('单行项'), BorderSide.none);
    expect(edge('第一项'), BorderSide.none);
    expect(
      tester.getSemantics(find.text('当前项')).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(edge('当前项').color, testTheme.colors.selected);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('单行项'), findsNothing);
    await mouse.removePointer();
  });

  testWidgets('触屏、键盘和鼠标展开时都按真实行高原位替代当前项', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(_host(_shortDropdown(focusNode: focus)));
    final trigger = find.byType(FluxDropdown<int>);
    final anchor = tester.getRect(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    Rect row(String label) => tester.getRect(
      find
          .ancestor(of: find.text(label), matching: find.byType(FluxPressable))
          .first,
    );
    expect(row('第一项').height, greaterThan(row('单行项').height));
    expect(row('当前项').center.dy, closeTo(anchor.center.dy, .01));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(row('当前项').center.dy, closeTo(anchor.center.dy, .01));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(trigger, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(row('当前项').center.dy, closeTo(anchor.center.dy, .01));
    tester.view.physicalSize = const Size(960, 720);
    await tester.pumpAndSettle();
    expect(row('当前项').center.dy, closeTo(tester.getCenter(trigger).dy, .01));
  });

  testWidgets('触屏与鼠标展开时都将原位菜单限制在底部安全区内', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _shortDropdown(),
          ),
        ),
      ),
    );
    final trigger = find.byType(FluxDropdown<int>);
    final panel = find
        .ancestor(of: find.text('当前项'), matching: find.byType(FluxSurface))
        .last;
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(panel).dy,
      closeTo(
        tester.view.physicalSize.height - 24 - FluxMenuStyle.safeMargin,
        .01,
      ),
    );
    expect(find.text('当前项').hitTestable(), findsOneWidget);
    final bounds = tester.getRect(panel);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(trigger, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(tester.getRect(panel), bounds);
    expect(find.text('当前项').hitTestable(), findsOneWidget);
  });

  testWidgets('长列表的禁用当前值仍在原位，键盘只会提交可用项', (tester) async {
    final chosen = <int?>[];
    await tester.pumpWidget(
      _host(
        FluxDropdown<int>(
          value: 50,
          selectedItemBuilder: (_, _) => const Text('入口'),
          items: List.generate(
            100,
            (i) => FluxDropdownItem(value: i, label: '选项$i', enabled: i != 50),
          ),
          onChanged: chosen.add,
        ),
      ),
    );
    final trigger = find.byType(FluxDropdown<int>);
    final origin = tester.getCenter(trigger);
    await tester.tap(trigger, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('选项50')).dy, closeTo(origin.dy, .01));
    await tester.tap(find.text('选项50'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(chosen, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chosen, [51]);
  });

  testWidgets('上千项不逐个构建，选中项、跨禁用项与首尾跳转均能定位到真实行', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final built = <int>{};
    final chosen = <int?>[];
    final options = List.generate(
      1000,
      (i) => FluxDropdownItem<int>(
        value: i,
        label: '序号$i',
        enabled: i != 501 && i != 0 && i != 999,
        subtitle: i.isEven ? '这一项有补充说明' : null,
        child: Builder(
          builder: (_) {
            built.add(i);
            return Text('选择$i');
          },
        ),
      ),
    );
    await tester.pumpWidget(
      _host(
        FluxDropdown<int>(
          focusNode: focus,
          value: 500,
          items: options,
          selectedItemBuilder: (context, item) => Text(item.label),
          onChanged: chosen.add,
        ),
        scale: 1.35,
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.enter);
    expect(find.text('选择500').hitTestable(), findsOneWidget);
    final currentRow = find
        .ancestor(of: find.text('选择500'), matching: find.byType(FluxPressable))
        .first;
    expect(
      tester.getCenter(currentRow).dy,
      closeTo(tester.getCenter(find.byType(FluxDropdown<int>)).dy, .01),
    );
    expect(built, isNot(contains(0)));
    expect(built.length, lessThan(30));
    await press(LogicalKeyboardKey.end);
    expect(find.text('选择998').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.home);
    expect(find.text('选择1').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.arrowUp);
    expect(find.text('选择998').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(chosen, isEmpty);
    expect(focus.hasFocus, isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    expect(find.text('选择502').hitTestable(), findsOneWidget);
    final current = tester.getSemantics(find.text('选择502')).flagsCollection;
    expect(current.isFocused, Tristate.isTrue);
    expect(current.isSelected, Tristate.isFalse);
    final surfaces = find.ancestor(
      of: find.text('选择502'),
      matching: find.byType(FluxSurface),
    );
    final outline =
        tester.widget<FluxSurface>(surfaces.first).shape
            as RoundedSuperellipseBorder;
    expect(
      tester.getBottomLeft(surfaces.first).dy,
      lessThanOrEqualTo(tester.getBottomLeft(surfaces.last).dy + .01),
    );
    expect(outline.side.color, testTheme.colors.selected);
    expect(
      outline.borderRadius,
      testTheme.shapes.borderRadius(FluxMenuStyle.rowRadius),
    );
    expect(
      tester.getTopLeft(find.text('选择502')).dx -
          tester.getTopLeft(surfaces.last).dx,
      closeTo(FluxMenuStyle.contentInset, .01),
    );
    expect(chosen, isEmpty);
    await press(LogicalKeyboardKey.enter);
    expect(chosen, [502]);
    expect(focus.hasFocus, isTrue);
    expect(built.length, lessThan(80));
  });

  testWidgets('窗口缩放后浮层重新贴合触发器，并保持选择', (tester) async {
    tester.view.physicalSize = const Size(940, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 225,
          child: FluxDropdown<int>(
            isExpanded: true,
            value: 1,
            onChanged: (_) {},
            items: const [
              FluxDropdownItem(value: 1, label: '当前'),
              FluxDropdownItem(value: 2, label: '其他'),
            ],
          ),
        ),
      ),
    );
    final trigger = find.byType(FluxDropdown<int>);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final surface = find
        .ancestor(of: find.text('其他'), matching: find.byType(FluxSurface))
        .last;
    void verifyPosition() {
      final anchor = tester.getRect(trigger);
      final panel = tester.getRect(surface);
      expect(panel.left, closeTo(anchor.left, 1));
      expect(panel.width, closeTo(anchor.width, 1));
      expect(panel.top, closeTo(anchor.bottom + 6, 1));
      expect(find.text('当前'), findsNWidgets(2));
    }

    verifyPosition();
    tester.view.physicalSize = const Size(430, 530);
    await tester.pumpAndSettle();
    verifyPosition();
  });

  testWidgets('独立标题栏可以切换栏目、打开已选栏目的菜单并更新筛选', (tester) async {
    final controller = FluxTabController(length: 2, vsync: tester);
    addTearDown(controller.dispose);
    final selected = <int>[];
    await tester.pumpWidget(
      _host(
        FluxMenuTabBar<int>(
          controller: controller,
          items: [
            const FluxMenuTabItem(label: '全部'),
            FluxMenuTabItem(
              label: '消息',
              badgeCount: 2,
              menuBuilder: (_) => const [
                FluxMenuItem(value: 1, child: Text('提及')),
              ],
              onSelected: selected.add,
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('消息'));
    await tester.pumpAndSettle();
    expect(controller.index, 1);
    expect(find.text('提及'), findsNothing);
    await tester.tap(find.text('消息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提及'));
    await tester.pumpAndSettle();
    expect(selected, [1]);
  });

  testWidgets('禁用拖动时不留下可关闭的外层拖柄', (tester) async {
    var closed = 0;
    await tester.pumpWidget(
      _host(
        FluxBottomSheet(
          enableDrag: false,
          showDragHandle: true,
          animationController: null,
          onClosing: () => closed++,
          builder: (_) =>
              const SizedBox(width: 360, height: 180, child: Text('内容')),
        ),
      ),
    );
    expect(find.byType(FluxSheetGrip), findsNothing);
    await tester.drag(find.text('内容'), const Offset(0, 240));
    expect(closed, 0);
  });

  testWidgets('短输入框将底部安全区留在面板内，工具栏交回键盘时不重复占位', (tester) async {
    const input = SizedBox(height: 48, width: 320, key: ValueKey('input'));
    var handedOff = 0;
    Future<double> position({
      double keyboard = 0,
      bool panel = false,
      double? held,
    }) async {
      await tester.pumpWidget(
        _host(
          Align(
            alignment: Alignment.bottomCenter,
            child: MediaQuery(
              data: MediaQueryData(
                size: const Size(800, 600),
                padding: EdgeInsets.only(bottom: keyboard > 0 ? 0 : 24),
                viewInsets: EdgeInsets.only(bottom: keyboard),
              ),
              child: FluxInputSheet(
                panel: panel ? const SizedBox(height: 280) : null,
                heldHeight: held,
                onHandoffComplete: () => handedOff++,
                child: input,
              ),
            ),
          ),
        ),
      );
      return tester.getBottomLeft(find.byKey(input.key!)).dy;
    }

    final idle = await position();
    expect(tester.getBottomLeft(find.byType(FluxSurface)).dy, 600);
    expect(idle, 600 - 24 - FluxSpacing.small);
    final open = await position(panel: true, keyboard: 260);
    expect(idle - open, 280 - 24);
    expect(await position(held: 280), open);
    expect(await position(held: 280, keyboard: 130), open);
    expect(handedOff, 0);
    expect(await position(held: 280, keyboard: 280), open);
    expect(handedOff, 1);
    expect(await position(keyboard: 280), open);
  });

  testWidgets('普通面板独立使用与外层已避让时的可用高度相同，短内容按需占位', (tester) async {
    Future<Rect> show({required bool safeParent, double height = 900}) async {
      final panel = Align(
        alignment: Alignment.bottomCenter,
        child: FluxSheetScaffold(
          title: '搜索',
          child: SingleChildScrollView(
            child: SizedBox(width: 320, height: height),
          ),
        ),
      );
      await tester.pumpWidget(
        _host(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 600),
              padding: EdgeInsets.only(top: 52),
              viewPadding: EdgeInsets.only(top: 52),
              viewInsets: EdgeInsets.only(bottom: 220),
            ),
            child: safeParent ? SafeArea(bottom: false, child: panel) : panel,
          ),
        ),
      );
      return tester.getRect(find.byType(FluxSheetSurface));
    }

    final full = await show(safeParent: false);
    expect(full.top, 52 + 12);
    expect(full.bottom, 600 - 220);
    expect(await show(safeParent: true), full);
    final short = await show(safeParent: true, height: 48);
    expect(short.top, greaterThan(full.top));
    expect(short.bottom, full.bottom);
    expect(tester.getRect(find.byType(FluxSheetScaffold)).top, short.top);
  });

  testWidgets('底部表单保留操作区，定高模式由外层处理键盘', (tester) async {
    const sheet = FluxSheetScaffold(
      expandToFill: true,
      style: FluxSheetVariant.card,
      title: '设置',
      footer: SizedBox(height: 40, child: Text('完成')),
      child: SizedBox.expand(),
    );
    await tester.pumpWidget(
      _host(
        const MediaQuery(
          data: MediaQueryData(
            size: Size(400, 600),
            viewInsets: EdgeInsets.only(bottom: 240),
          ),
          child: SizedBox(width: 400, height: 300, child: sheet),
        ),
      ),
    );
    expect(find.byTooltip('关闭'), findsOneWidget);
    expect(tester.getSize(find.text('完成')).width, 400);
    expect(
      tester.getBottomLeft(find.text('完成')).dy,
      tester.getBottomLeft(find.byType(FluxSheetScaffold)).dy,
    );
  });

  testWidgets('独立菜单走手势入口并读到局部主题，选中时只关闭菜单', (tester) async {
    final values = <int>[];
    final local = testTheme.copyWith(shapes: const FluxShapes(scale: .4));
    await tester.pumpWidget(
      _host(
        FluxTheme(
          data: local,
          child: FluxMenuButton<int>(
            itemBuilder: (_) => const [
              FluxMenuItem(value: 2, child: Text('保存')),
            ],
            onSelected: values.add,
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    expect(FluxTheme.of(tester.element(find.text('保存'))), same(local));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(values, [2]);
    expect(find.byType(FluxMenuButton<int>), findsOneWidget);
  });
}
