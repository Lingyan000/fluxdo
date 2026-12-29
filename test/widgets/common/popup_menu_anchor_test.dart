import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_icon_finder.dart';

Future<Color> _pixelAt(
  WidgetTester tester,
  GlobalKey boundaryKey,
  Offset position,
) async {
  return (await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage();
    try {
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final index =
          (position.dy.floor() * image.width + position.dx.floor()) * 4;
      return Color.fromARGB(
        pixels.getUint8(index + 3),
        pixels.getUint8(index),
        pixels.getUint8(index + 1),
        pixels.getUint8(index + 2),
      );
    } finally {
      image.dispose();
    }
  }))!;
}

Widget _submenuHost({
  Alignment alignment = Alignment.topCenter,
  TextDirection direction = TextDirection.ltr,
  ValueChanged<int>? onSelected,
  List<FluxSubmenuItem<int>> items = const [
    FluxSubmenuItem(value: 2, icon: AppIcon(Symbols.star), label: 'Child'),
  ],
}) => AppWindow(
  builder: (context, navigator) =>
      Directionality(textDirection: direction, child: navigator!),
  home: FluxScaffold(
    body: Align(
      alignment: alignment,
      child: FluxMenuButton<int>(
        position: FluxMenuPosition.under,
        onSelected: onSelected,
        itemBuilder: (_) => [
          const FluxMenuItem(value: 1, child: Text('Parent')),
          FluxSubmenuEntry<int>(
            icon: const AppIcon(Symbols.sort),
            label: 'Sort',
            children: items,
          ),
        ],
        child: const Text('Open'),
      ),
    ),
  ),
);

void main() {
  testWidgets('快捷筛选从圆形按钮原位展开，中途返回、反复开合时图标和底色连续', (tester) async {
    final screen = GlobalKey();
    const filter = ValueKey('filter-action');
    const headerIcon = ValueKey('filter-header-icon');
    var selections = 0;
    await tester.pumpWidget(
      RepaintBoundary(
        key: screen,
        child: AppWindow(
          home: FluxScaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: FluxBarActionGroup.actions([
                FluxMenuButton<int>(
                  headerActions: [
                    for (var i = 0; i < 4; i++)
                      FluxMenuAction(
                        icon: AppIcon(AppIcons.bookmark),
                        onTap: () {},
                      ),
                    FluxMenuAction(
                      tooltip: 'Filter topics',
                      active: true,
                      icon: const Center(
                        key: filter,
                        child: SizedBox.square(
                          dimension: 12,
                          child: ColoredBox(color: FluxSwatches.red),
                        ),
                      ),
                      submenu: FluxMenuActionSubmenu(
                        icon: const SizedBox.square(
                          key: headerIcon,
                          dimension: 20,
                          child: ColoredBox(color: FluxSwatches.red),
                        ),
                        label: 'Filter',
                        children: [
                          FluxMenuActionItem(
                            icon: AppIcon(AppIcons.bookmark),
                            label: 'Saved',
                            onTap: () => selections++,
                          ),
                        ],
                      ),
                    ),
                  ],
                  itemBuilder: (_) => const [
                    FluxMenuItem(value: 1, child: Text('Parent')),
                  ],
                ),
              ]),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FluxMenuButton<int>));
    await tester.pumpAndSettle();
    final trigger = find.byKey(filter);
    final origin = tester.getCenter(trigger);
    Future<Color> icon() => _pixelAt(tester, screen, origin);
    Future<Color> circle() =>
        _pixelAt(tester, screen, origin + const Offset(12, 0));
    final tone = await circle();
    final title = find.text('Filter');

    for (final quickBack in [true, false]) {
      await tester.tap(trigger);
      await tester.pump();
      expect(title, findsOneWidget);
      expect((await icon()).toARGB32(), FluxSwatches.red.toARGB32());
      expect(await circle(), tone);
      await tester.pump(const Duration(milliseconds: 8));
      expect((await icon()).r, greaterThan(.8));
      // 交接期间在标题图标的实际中心取样，不能闪出一帧纯底色。
      await tester.pump(const Duration(milliseconds: 25));
      final landing = tester.getCenter(find.byKey(headerIcon));
      final pixel = await _pixelAt(tester, screen, landing);
      expect(pixel.r - pixel.g, greaterThan(.3));
      if (quickBack) {
        await tester.pump(const Duration(milliseconds: 55));
        final before = tester.getCenter(title);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(tester.getCenter(title), before);
        await tester.pump(const Duration(milliseconds: 48));
      } else {
        await tester.pumpAndSettle();
        await tester.tap(title);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(title, findsOneWidget);
      expect((await icon()).r, greaterThan(.8));
      await tester.pumpAndSettle();
      expect(title, findsNothing);
      expect((await icon()).toARGB32(), FluxSwatches.red.toARGB32());
      expect(await circle(), tone);
      expect(trigger.hitTestable(), findsOneWidget);
    }
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(title);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(trigger);
    await tester.pump();
    expect(title, findsOneWidget, reason: '退场中再次点击不能叠加两份子面板');
    await tester.pumpAndSettle();
    expect(title, findsOneWidget, reason: '退场中的点按应在归位后重新展开');
    await tester.tap(find.text('Saved'));
    await tester.pumpAndSettle();
    expect(selections, 1);
    expect(find.text('Parent'), findsNothing);
  });

  testWidgets('工具栏整组前景随菜单移出，退场时显示最新图标且原位不重影', (tester) async {
    final key = GlobalKey();
    final tone = ValueNotifier<Color>(FluxSwatches.red);
    addTearDown(tone.dispose);
    const left = ValueKey('group-mark');
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: AppWindow(
          home: FluxScaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 20, top: 50),
                child: FluxBarActionGroup.actions([
                  SizedBox.square(
                    dimension: 48,
                    child: Center(
                      child: ValueListenableBuilder<Color>(
                        valueListenable: tone,
                        builder: (_, color, _) => SizedBox.square(
                          key: left,
                          dimension: 12,
                          child: ColoredBox(color: color),
                        ),
                      ),
                    ),
                  ),
                  FluxMenuButton<int>(
                    itemBuilder: (_) => [
                      for (var i = 0; i < 6; i++)
                        FluxMenuItem(value: i, child: Text('item $i')),
                    ],
                  ),
                ], color: FluxSwatches.green),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final original = tester.getCenter(find.byKey(left));
    Future<Color> probe() => _pixelAt(tester, key, original);
    expect((await probe()).toARGB32(), FluxSwatches.red.toARGB32());
    await tester.tap(find.byType(FluxMenuButton<int>));
    await tester.pump();
    expect((await probe()).toARGB32(), FluxSwatches.red.toARGB32());
    await tester.pump(const Duration(milliseconds: 40));
    final moving = await probe();
    expect(moving.g, greaterThan(moving.r), reason: '旧位置只能看到同一块底色');
    await tester.pumpAndSettle();
    tone.value = FluxSwatches.blue;
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pumpAndSettle();
    expect((await probe()).toARGB32(), FluxSwatches.blue.toARGB32());
  });

  testWidgets('单面板收回时经过按钮与菜单之间，原按钮保持可见', (tester) async {
    final screenKey = GlobalKey();
    const anchorKey = ValueKey('return-anchor');
    await tester.pumpWidget(
      RepaintBoundary(
        key: screenKey,
        child: AppWindow(
          home: FluxScaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 60),
                child: FluxMenuButton<int>(
                  position: FluxMenuPosition.under,
                  offset: const Offset(0, 96),
                  color: FluxSwatches.green,
                  itemBuilder: (_) => const [
                    FluxMenuItem(value: 1, child: Text('Choose')),
                  ],
                  child: SizedBox(
                    key: anchorKey,
                    width: 120,
                    height: 40,
                    child: ColoredBox(color: FluxSwatches.red),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(anchorKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose'));
    await tester.pump();
    final anchor = tester.getRect(find.byKey(anchorKey));
    final midpoint = Offset(anchor.center.dx, anchor.bottom + 48);
    var crossed = false;
    for (var frame = 0; frame < 12 && !crossed; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final color = await _pixelAt(tester, screenKey, midpoint);
      crossed = color.g - color.r > .15;
      expect(
        (await _pixelAt(tester, screenKey, anchor.center)).toARGB32(),
        FluxSwatches.red.toARGB32(),
      );
    }
    expect(crossed, isTrue, reason: '收回途中应有一帧经过菜单与按钮的中点');
    await tester.pumpAndSettle();
    expect(find.text('Choose'), findsNothing);
  });

  testWidgets('展开时内容随轮廓宽度等比放大', (tester) async {
    const anchorKey = ValueKey('grow-anchor');
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 60),
              child: FluxMenuButton<int>(
                position: FluxMenuPosition.under,
                itemBuilder: (_) => const [
                  FluxMenuItem(value: 1, child: Text('Choose')),
                ],
                child: const SizedBox(
                  key: anchorKey,
                  width: 40,
                  height: 40,
                  child: Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(anchorKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final early = tester.getRect(find.text('Choose'));
    await tester.pumpAndSettle();
    final settled = tester.getRect(find.text('Choose'));
    expect(early.width / settled.width, lessThan(.9), reason: '内容应随轮廓宽度缩放');
    expect(
      early.height / early.width,
      closeTo(settled.height / settled.width, .01),
      reason: '内容必须等比缩放，不能拉伸',
    );
  });

  for (final wide in [true, false]) {
    testWidgets('入口${wide ? '比菜单宽' : '比菜单高'}时外框不超出内容，不留第二道边框', (tester) async {
      final screenKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: screenKey,
          child: AppWindow(
            home: FluxScaffold(
              backgroundColor: FluxSwatches.white,
              body: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.only(top: 60),
                  child: FluxMenuButton<int>(
                    position: FluxMenuPosition.under,
                    color: FluxSwatches.green,
                    constraints: wide
                        ? null
                        : const BoxConstraints(minWidth: 280, maxWidth: 280),
                    itemBuilder: (_) => const [
                      FluxMenuItem(value: 1, child: Text('A')),
                      FluxMenuItem(value: 2, child: Text('B')),
                    ],
                    child: SizedBox(
                      width: wide ? 420 : 40,
                      height: wide ? 40 : 120,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(FluxMenuButton<int>));
      await tester.pump();
      final menu = find.byWidgetPredicate(
        (w) => w is FluxSurface && w.color == FluxSwatches.green,
      );
      for (var frame = 0; frame < 16; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final content = tester.getRect(menu);
        // 外框若比内容大，多出的一条会露出菜单色，形成第二道边框。
        final probe = wide
            ? Offset(content.right + 12, content.center.dy)
            : Offset(content.center.dx, content.top - 12);
        final color = await _pixelAt(tester, screenKey, probe);
        expect(
          color.g - color.r,
          lessThan(.15),
          reason: '第 $frame 帧内容之外不应再有菜单外框',
        );
      }
      await tester.pumpAndSettle();
    });
  }

  testWidgets('向下展开时内容贴远端，不会先冲过终点再爬回', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: FluxMenuButton<int>(
                position: FluxMenuPosition.under,
                itemBuilder: (_) => [
                  for (var i = 0; i < 8; i++)
                    FluxMenuItem(value: i, child: Text('Item $i')),
                ],
                child: const SizedBox(
                  width: 48,
                  height: 40,
                  child: Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    final first = <double>[], last = <double>[];
    for (var frame = 0; frame < 30; frame++) {
      first.add(tester.getRect(find.text('Item 0')).top);
      last.add(tester.getRect(find.text('Item 7')).bottom);
      await tester.pump(const Duration(microseconds: 11111));
    }
    await tester.pumpAndSettle();
    final firstEnd = tester.getRect(find.text('Item 0')).top;
    for (var i = 1; i < last.length; i++) {
      expect(
        last[i],
        greaterThanOrEqualTo(last[i - 1] - .001),
        reason: '远端第 $i 帧',
      );
    }
    expect(
      first.reduce(math.max) - firstEnd,
      lessThan(12),
      reason: '靠近入口的一侧只允许轻微冲出',
    );
  });

  for (final direction in TextDirection.values) {
    final rtl = direction == TextDirection.rtl;
    testWidgets('菜单贴${rtl ? '左' : '右'}缘时二级标题与图标从入口原位揭开，箭头转向上方', (tester) async {
      await tester.pumpWidget(
        _submenuHost(
          direction: direction,
          alignment: rtl ? Alignment.topLeft : Alignment.topRight,
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final entry = tester.getRect(find.text('Sort'));
      final row = tester.getRect(find.byType(FluxSubmenuEntry<int>));
      final primary = find.byType(SingleChildScrollView).first;
      final primaryRect = tester.getRect(primary);
      final arrow = findAppIcon(
        rtl ? AppIcons.chevronLeft : AppIcons.chevronRight,
      );
      final arrowCenter = tester.getCenter(arrow);
      double turns() => tester
          .widget<RotationTransition>(
            find.ancestor(
              of: arrow.last,
              matching: find.byType(RotationTransition),
            ),
          )
          .turns
          .value;

      await tester.tap(find.text('Sort'));
      await tester.pump();
      final header = find.text('Sort').last;
      final panel = find.byType(SingleChildScrollView).last;
      expect(tester.getRect(header), rectMoreOrLessEquals(entry, epsilon: .5));
      expect(
        (tester.getCenter(arrow.last) - arrowCenter).distance,
        lessThan(.5),
      );
      expect(
        tester.getRect(panel).top,
        closeTo(row.top - FluxMenuStyle.verticalInset, .5),
      );
      await tester.pump(const Duration(milliseconds: 80));
      final inFlight = tester.getRect(header);
      expect(inFlight.left, closeTo(entry.left, .5));
      expect(
        inFlight.top - entry.top,
        inExclusiveRange(0, FluxMenuStyle.verticalInset),
      );
      expect(inFlight.height, closeTo(entry.height, .01), reason: '文字不能跟着轮廓缩放');
      expect(turns().abs(), inExclusiveRange(0, .25));
      await tester.pumpAndSettle();

      final settled = tester.getRect(panel);
      expect(settled.left, closeTo(primaryRect.left, .5));
      expect(settled.width, closeTo(primaryRect.width, .5));
      expect(settled.top, closeTo(row.top, .5), reason: '有足够空间时面板顶边对齐入口行');
      expect(
        tester.getRect(header).top,
        closeTo(entry.top + FluxMenuStyle.verticalInset, .5),
      );
      expect(tester.getCenter(arrow.last).dx, closeTo(arrowCenter.dx, .5));
      expect(turns(), closeTo(rtl ? .25 : -.25, 1e-6));
      expect(
        tester.getRect(primary).width,
        closeTo(primaryRect.width * .95, .5),
      );

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      expect(turns().abs(), inExclusiveRange(0, .25));
      await tester.pumpAndSettle();
      expect(find.text('Child'), findsNothing);
      expect(find.text('Sort'), findsOneWidget);
      expect(
        tester.getRect(primary),
        rectMoreOrLessEquals(primaryRect, epsilon: .5),
      );
    });
  }

  testWidgets('窄屏底部的二级菜单按需上移，左右和底部留出安全边距，长列表可滚动', (tester) async {
    const screen = Size(244, 360);
    await tester.binding.setSurfaceSize(screen);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _submenuHost(
        alignment: Alignment.bottomRight,
        items: [
          for (var i = 0; i < 12; i++)
            FluxSubmenuItem(
              value: i + 2,
              icon: const AppIcon(Symbols.star),
              label: 'Selection $i',
            ),
        ],
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final row = tester.getRect(find.byType(FluxSubmenuEntry<int>));
    await tester.tap(find.text('Sort'));
    await tester.pumpAndSettle();
    final panel = tester.getRect(find.byType(SingleChildScrollView).last);
    expect(panel.top, lessThan(row.top));
    expect(panel.top, greaterThanOrEqualTo(12));
    expect(panel.bottom, closeTo(screen.height - 12, .5));
    expect(panel.left, greaterThanOrEqualTo(12));
    expect(panel.right, lessThanOrEqualTo(screen.width - 12));
    final last = find.text('Selection 11');
    expect(last.hitTestable(), findsNothing);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('二级菜单勾选标记跟随已选行，标题和操作文案对齐', (tester) async {
    final values = <int>[];
    await tester.pumpWidget(
      _submenuHost(
        onSelected: values.add,
        items: const [
          FluxSubmenuItem(
            value: 2,
            icon: AppIcon(Symbols.star),
            label: 'First',
          ),
          FluxSubmenuItem(
            value: 3,
            icon: AppIcon(Symbols.star),
            label: 'Last',
            selected: true,
          ),
        ],
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sort'));
    await tester.pumpAndSettle();
    for (final label in ['Parent', 'Last']) {
      final row = find.text(label);
      final shapes = FluxTheme.of(tester.element(row)).shapes;
      final surfaces = tester.widgetList<FluxSurface>(
        find.ancestor(of: row, matching: find.byType(FluxSurface)),
      );
      expect(
        surfaces
            .map((surface) => surface.shape)
            .whereType<RoundedSuperellipseBorder>()
            .map((shape) => shape.borderRadius),
        containsAll([shapes.borderRadius(24), shapes.borderRadius(15)]),
        reason: '两级菜单面板与行按压底分别使用相同的主题圆角',
      );
    }
    final first = tester.getRect(find.text('First'));
    final last = tester.getRect(find.text('Last'));
    final title = tester.getRect(find.text('Sort').last);
    expect(first.left, closeTo(title.left, .5));
    expect(last.left, closeTo(first.left, .5));
    final check = findAppIcon(AppIcons.check);
    expect(check, findsOneWidget);
    expect(tester.getCenter(check).dy, closeTo(last.center.dy, .5));
    expect(tester.getCenter(check).dx, greaterThan(last.right));
    expect(values, isEmpty);
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    expect(values, [2]);
  });

  for (final mode in ['点选子项', '展开途中点空白', '划选子项']) {
    final partial = mode == '展开途中点空白';
    final drag = mode == '划选子项';
    testWidgets('$mode时两级面板一起向原入口收回，回调至多一次', (tester) async {
      final values = <int>[];
      await tester.pumpWidget(_submenuHost(onSelected: values.add));
      final pivot = tester.getCenter(find.text('Open'));
      TestGesture? gesture;
      if (drag) {
        gesture = await tester.startGesture(pivot);
      } else {
        await tester.tap(find.text('Open'));
      }
      await tester.pumpAndSettle();
      final parent = find.text('Parent');
      final child = find.text('Child');
      if (drag) {
        await gesture!.moveTo(tester.getCenter(find.text('Sort')));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
        await gesture.moveTo(tester.getCenter(child));
      } else {
        await tester.tap(find.text('Sort'));
      }
      if (partial) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
      } else {
        await tester.pumpAndSettle();
      }

      // 以离入口较远的行跟踪一级菜单，避免把二级标题当成原始入口。
      final far = find.descendant(
        of: find.byType(FluxSubmenuEntry<int>),
        matching: find.text('Sort'),
      );
      double distance(Finder target) =>
          (tester.getCenter(target) - pivot).distance;
      final firstDistance = distance(far);
      final secondDistance = distance(child);
      if (drag) {
        await gesture!.up();
      } else if (partial) {
        await tester.tapAt(const Offset(700, 500));
      } else {
        await tester.tap(child);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(child, findsOneWidget, reason: '二级应保留至收淡完成，不能在松手时立即移除');
      expect(distance(child), lessThan(secondDistance), reason: '二级应随一级向入口移动');
      final fades = tester.widgetList<FadeTransition>(
        find.ancestor(of: child, matching: find.byType(FadeTransition)),
      );
      expect(
        fades.map((fade) => fade.opacity.value),
        contains(inExclusiveRange(0, 1)),
        reason: '两层一起收回时，二级面板应处于可见的淡出过程',
      );
      await tester.pump(const Duration(milliseconds: 48));
      expect(distance(far), lessThan(firstDistance), reason: '一级应同步收回');
      await tester.pumpAndSettle();
      expect(child, findsNothing);
      expect(parent, findsNothing);
      expect(values, partial ? isEmpty : equals([2]));
      await gesture?.removePointer();
    });
  }

  for (final dismiss in ['点击一级', '点击二级标题']) {
    testWidgets('$dismiss只关闭二级，一级恢复尺寸后仍能选择', (tester) async {
      final values = <int>[];
      await tester.pumpWidget(_submenuHost(onSelected: values.add));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final parent = find.text('Parent');
      final before = tester.getRect(parent);
      await tester.tap(find.text('Sort'));
      await tester.pumpAndSettle();
      expect(tester.getRect(parent).width, closeTo(before.width * .95, .5));
      if (dismiss == '点击一级') {
        // 此时一级被二级的遮罩保护，手指命中遮罩，不会直接选中下层操作。
        await tester.tapAt(tester.getCenter(parent));
      } else {
        await tester.tap(find.text('Sort').last);
      }
      await tester.pumpAndSettle();
      expect(values, isEmpty);
      expect(find.text('Child'), findsNothing);
      expect(tester.getRect(parent), rectMoreOrLessEquals(before, epsilon: .5));
      await tester.tap(parent);
      await tester.pumpAndSettle();
      expect(values, [1]);
    });
  }

  for (final submenu in [false, true]) {
    testWidgets('菜单${submenu ? '级联' : '直接'}选择时入口持续显示最新状态，收回逐帧不闪回旧截图', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      const buttonKey = ValueKey('live-menu-button');
      var opened = false;
      var selected = false;
      var calls = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: AppWindow(
            home: FluxScaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.only(top: 60),
                  child: StatefulBuilder(
                    builder: (context, update) => FluxMenuButton<int>(
                      position: FluxMenuPosition.under,
                      onOpened: () => update(() => opened = true),
                      onSelected: (_) => update(() {
                        opened = false;
                        selected = true;
                        calls++;
                      }),
                      itemBuilder: (_) => submenu
                          ? const [
                              FluxSubmenuEntry<int>(
                                icon: AppIcon(Symbols.sort),
                                label: 'Sort',
                                children: [
                                  FluxSubmenuItem(
                                    value: 1,
                                    icon: AppIcon(Symbols.check),
                                    label: 'Choose',
                                  ),
                                ],
                              ),
                            ]
                          : const [
                              FluxMenuItem(value: 1, child: Text('Choose')),
                            ],
                      child: SizedBox(
                        key: buttonKey,
                        width: selected ? 180 : 120,
                        height: 40,
                        child: ColoredBox(
                          color: selected
                              ? FluxSwatches.blue
                              : opened
                              ? FluxSwatches.green
                              : FluxSwatches.red,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.byKey(buttonKey);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        (await _pixelAt(
          tester,
          boundaryKey,
          tester.getCenter(button),
        )).toARGB32(),
        FluxSwatches.green.toARGB32(),
        reason: '打开菜单后，真实入口及其 onOpened 状态仍可见',
      );
      if (submenu) {
        await tester.tap(find.text('Sort'));
        await tester.pumpAndSettle();
        expect(
          (await _pixelAt(
            tester,
            boundaryKey,
            tester.getCenter(button),
          )).toARGB32(),
          FluxSwatches.green.toARGB32(),
        );
      }
      await tester.tap(find.text('Choose'));
      await tester.pump();
      expect(calls, 1);
      expect(tester.getSize(button).width, 180);
      for (var elapsed = 0; elapsed <= 272; elapsed += 16) {
        final color = await _pixelAt(
          tester,
          boundaryKey,
          tester.getCenter(button),
        );
        expect(
          color.b,
          greaterThan(color.r),
          reason: '收回第 $elapsed ms 应显示蓝色新状态，不能空白或闪回红色旧状态',
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(
        (await _pixelAt(
          tester,
          boundaryKey,
          tester.getCenter(button),
        )).toARGB32(),
        FluxSwatches.blue.toARGB32(),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text(submenu ? 'Sort' : 'Choose'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
