import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

void main() {
  final taps = <int>[];
  setUp(taps.clear);

  Widget host(
    List<String> labels, {
    double width = 376,
    double scale = 1,
    int? disabled,
    bool reduced = false,
    TextDirection direction = TextDirection.ltr,
  }) => progressHost(
    Directionality(
      textDirection: direction,
      child: MediaQuery(
        data: MediaQueryData(
          textScaler: TextScaler.linear(scale),
          reduceMotion: reduced,
        ),
        child: SizedBox(
          width: width,
          child: FluxQuickActionGroup(
            actions: [
              for (final (index, label) in labels.indexed)
                FluxQuickAction(
                  icon: SizedBox.square(key: ValueKey(index), dimension: 20),
                  label: label,
                  onPressed: index == disabled ? null : () => taps.add(index),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  final buttons = find.byType(FluxPressable);
  Path face(WidgetTester tester, int i, {bool foreground = false}) {
    final box = find.descendant(
      of: buttons.at(i),
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is ShapeDecoration &&
            (w.position == DecorationPosition.foreground) == foreground,
      ),
    );
    final decoration =
        tester.widget<DecoratedBox>(box).decoration as ShapeDecoration;
    return decoration.shape.getOuterPath(
      tester.getRect(box),
      textDirection: Directionality.of(tester.element(box)),
    );
  }

  Rect bounds(WidgetTester tester, int i) => face(tester, i).getBounds();

  testWidgets('分段底色跟随列表，图标与文字分层并保留指定色和禁用色', (tester) async {
    final colors = testTheme.colors;
    final theme = testTheme.copyWith(
      extensions: [FluxCardStyle(color: colors.panelHigh)],
    );
    await tester.pumpWidget(
      progressHost(
        FluxTheme(
          data: theme,
          child: FluxQuickActionGroup(
            actions: [
              for (var i = 0; i < 3; i++)
                FluxQuickAction(
                  icon: SizedBox.square(key: ValueKey(i), dimension: 20),
                  label: '操作$i',
                  foregroundColor: i == 0 ? null : colors.accent,
                  onPressed: i == 2 ? null : () {},
                ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(FluxDivider), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).color == colors.panelHigh,
      ),
      findsNWidgets(3),
    );
    Color? icon(int i) =>
        IconTheme.of(tester.element(find.byKey(ValueKey(i)))).color;
    Color? label(int i) => tester.widget<Text>(find.text('操作$i')).style?.color;
    expect(icon(0), theme.colorScheme.onSurfaceVariant);
    expect(label(0), theme.colorScheme.onSurface);
    expect(icon(1), colors.accent);
    expect(label(1), colors.accent);
    expect(icon(2), colors.disabled);
    expect(label(2), colors.disabled);
  });

  testWidgets('描边和浮起沿用主题组底与外框，平铺只保留短分隔线', (tester) async {
    final colors = testTheme.colors;
    for (final mode in [FluxListMode.outlined, FluxListMode.flat]) {
      await tester.pumpWidget(
        FluxListGroupStyleScope(
          style: FluxListGroupStyle(
            mode: mode,
            background: colors.panelHighest,
            borderColor: colors.outline,
            dividerColor: colors.border,
          ),
          child: host(['回复', '提问', '翻译', '书签']),
        ),
      );
      final surfaces = tester
          .widgetList<FluxSurface>(find.byType(FluxSurface))
          .where((s) => s.kind != FluxSurfaceKind.clear);
      if (mode == FluxListMode.flat) {
        expect(surfaces, isEmpty);
      } else {
        expect(surfaces.single.color, colors.panelHighest);
        expect(
          (surfaces.single.shape as OutlinedBorder).side.color,
          colors.outline,
        );
      }
      expect(find.byType(FluxDivider), findsNWidgets(3));
      for (final line in tester.widgetList<FluxDivider>(
        find.byType(FluxDivider),
      )) {
        expect(line.axis, Axis.vertical);
        expect(line.color, colors.border);
        expect(line.indent, FluxSpacing.medium);
        expect(line.endIndent, FluxSpacing.medium);
      }
      expect(
        find.descendant(
          of: buttons,
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.position == DecorationPosition.background,
          ),
        ),
        findsNothing,
      );
    }
  });

  for (final direction in TextDirection.values) {
    testWidgets('窄屏换行后短竖线随共用边让位，命中区域和下一行不动 $direction', (tester) async {
      await tester.pumpWidget(
        FluxListGroupStyleScope(
          style: const FluxListGroupStyle(mode: FluxListMode.outlined),
          child: host(
            ['回复', '提问', '翻译', '添加书签'],
            width: 288,
            scale: 1.8,
            direction: direction,
          ),
        ),
      );
      final lines = find.byType(FluxDivider);
      expect(lines, findsNWidgets(2));
      final first = tester.getRect(buttons.first);
      expect(tester.getRect(buttons.at(2)).top, first.bottom);
      final top = tester.getCenter(lines.first);
      final bottom = tester.getCenter(lines.last);
      final g = await tester.startGesture(first.center);
      await tester.pumpAndSettle();
      final dx = direction == TextDirection.rtl ? -6.0 : 6.0;
      expect(tester.getCenter(lines.first).dx, closeTo(top.dx + dx, .01));
      expect(tester.getCenter(lines.last), bottom);
      expect(tester.getRect(buttons.first), first);
      expect(
        face(tester, 0, foreground: true).getBounds().width,
        closeTo(first.width + 6, .01),
      );
      await g.up();
      await tester.pumpAndSettle();
      expect(taps, [0]);
      expect(tester.getCenter(lines.first), top);
      expect(tester.hasRunningAnimations, isFalse);
    });
  }

  testWidgets('按中间项时两侧同步让位，内角变圆，图文和命中矩形不动', (tester) async {
    const labels = ['回复', '提问', '翻译', '书签'];
    await tester.pumpWidget(host(labels));
    final hits = List.generate(4, (i) => tester.getRect(buttons.at(i)));
    final icons = List.generate(
      4,
      (i) => tester.getRect(find.byKey(ValueKey(i))),
    );
    final texts = labels
        .map((label) => tester.getRect(find.text(label)))
        .toList();
    final before = face(tester, 1);
    final g = await tester.startGesture(hits[1].center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(
      bounds(tester, 1).width,
      inExclusiveRange(hits[1].width, hits[1].width + 8),
    );
    await tester.pumpAndSettle();
    final active = face(tester, 1);
    final area = active.getBounds();
    expect(area.left, closeTo(hits[1].left - 4, .01));
    expect(area.right, closeTo(hits[1].right + 4, .01));
    expect(before.contains(hits[1].topLeft + const Offset(2, 2)), isTrue);
    expect(active.contains(area.topLeft + const Offset(2, 2)), isFalse);
    expect(bounds(tester, 0).left, closeTo(hits[0].left, .01));
    expect(bounds(tester, 2).right, closeTo(hits[2].right, .01));
    expect(bounds(tester, 3), hits[3]);
    for (var i = 0; i < 4; i++) {
      expect(tester.getRect(buttons.at(i)), hits[i]);
      expect(tester.getRect(find.byKey(ValueKey(i))), icons[i]);
      expect(tester.getRect(find.text(labels[i])), texts[i]);
      expect(face(tester, i, foreground: true).getBounds(), bounds(tester, i));
      if (i > 0) {
        expect(
          bounds(tester, i).left - bounds(tester, i - 1).right,
          closeTo(FluxListGroup.defaultGap, .01),
        );
      }
    }
    await g.cancel();
    await tester.pumpAndSettle();
    expect(bounds(tester, 1), before.getBounds());
    expect(taps, isEmpty);
    expect(tester.hasRunningAnimations, isFalse);
  });

  for (final direction in TextDirection.values) {
    testWidgets('首项只向组内伸展，分行后不带动下一行 $direction', (tester) async {
      await tester.pumpWidget(
        host(
          ['回复', '提问', '翻译', '书签'],
          width: 288,
          scale: 1.8,
          direction: direction,
        ),
      );
      final before = List.generate(4, (i) => bounds(tester, i));
      final g = await tester.startGesture(before.first.center);
      await tester.pumpAndSettle();
      final first = bounds(tester, 0);
      expect(first.width, closeTo(before.first.width + 6, .01));
      expect(bounds(tester, 1).width, closeTo(before[1].width - 6, .01));
      expect(
        direction == TextDirection.rtl ? first.right : first.left,
        direction == TextDirection.rtl ? before.first.right : before.first.left,
      );
      expect(bounds(tester, 2), before[2]);
      expect(bounds(tester, 3), before[3]);
      await g.up();
      expect(taps, [0]);
      await tester.pumpAndSettle();
      expect(bounds(tester, 0), before.first);
    });
  }

  testWidgets('快点立即执行，换按相邻项不断缝，滑走取消后停帧', (tester) async {
    await tester.pumpWidget(host(['回复', '提问', '翻译']));
    final first = bounds(tester, 0);
    await tester.tap(buttons.first);
    expect(taps, [0]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(bounds(tester, 0).width, greaterThan(first.width));
    final g = await tester.startGesture(tester.getCenter(buttons.at(1)));
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        bounds(tester, 1).left - bounds(tester, 0).right,
        closeTo(FluxListGroup.defaultGap, .01),
      );
    }
    await g.moveBy(const Offset(0, 50));
    await tester.pumpAndSettle();
    expect(bounds(tester, 0), first);
    await g.up();
    expect(taps, [0]);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('禁用与减少动态都不让位，正常按钮仍能触发', (tester) async {
    await tester.pumpWidget(host(['回复', '提问'], disabled: 0));
    final first = bounds(tester, 0);
    final disabled = await tester.startGesture(first.center);
    await tester.pumpAndSettle();
    expect(bounds(tester, 0), first);
    await disabled.up();
    expect(taps, isEmpty);
    await tester.pumpWidget(host(['回复', '提问'], reduced: true));
    final g = await tester.startGesture(first.center);
    await tester.pumpAndSettle();
    expect(bounds(tester, 0), first);
    await g.up();
    expect(taps, [0]);
  });

  testWidgets('按住时操作被禁用、移除或窗口换行，不留下动画也不误触新位置', (tester) async {
    const labels = ['回复', '提问', '翻译', '书签'];
    for (final changed in [
      host(labels, disabled: 1),
      host(['回复', '翻译', '书签']),
      host(labels, width: 288, scale: 1.8),
    ]) {
      await tester.pumpWidget(host(labels));
      final g = await tester.startGesture(tester.getCenter(buttons.at(1)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpWidget(changed);
      await g.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(taps, isEmpty);
      expect(tester.hasRunningAnimations, isFalse);
      expect(bounds(tester, 0), tester.getRect(buttons.first));
    }
  });

  for (final count in [2, 3, 4]) {
    testWidgets('$count 项铺满一行，整格可点且间距跟随列表', (tester) async {
      final labels = ['回复', '收藏', '翻译', '提问'].take(count).toList();
      await tester.pumpWidget(host(labels));
      final frame = tester.getRect(find.byType(FluxQuickActionGroup));
      expect(buttons, findsNWidgets(count));
      final cells = List.generate(count, (i) => tester.getRect(buttons.at(i)));
      expect(cells.first.left, frame.left);
      expect(cells.last.right, closeTo(frame.right, 0.01));
      for (final (i, cell) in cells.indexed) {
        expect(cell.height, count == 2 ? 54 : 74);
        if (i > 0) {
          expect(
            cell.left - cells[i - 1].right,
            closeTo(FluxListGroup.defaultGap, .01),
          );
        }
        final icon = tester.getCenter(find.byKey(ValueKey(i)));
        final text = tester.getCenter(find.text(labels[i]));
        if (count == 2) {
          expect(icon.dy, text.dy);
          expect(icon.dx, lessThan(text.dx));
        } else {
          expect(icon.dx, text.dx);
          expect(icon.dy, lessThan(text.dy));
        }
        await tester.tapAt(cell.bottomRight - const Offset(9, 10));
        await tester.pumpAndSettle();
        expect(taps.last, i);
      }
      expect(taps, hasLength(count));
    });
  }

  testWidgets('窄屏大字按两列换行，长译文增高整行，禁用项不执行', (tester) async {
    await tester.pumpWidget(
      host(['回复', '提问', '翻译', '添加到我的书签'], width: 288, scale: 1.8, disabled: 2),
    );
    final rects = List.generate(4, (i) => tester.getRect(buttons.at(i)));
    expect(rects[0].top, rects[1].top);
    expect(rects[2].top - rects[0].bottom, FluxListGroup.defaultGap);
    expect(rects[2].height, rects[3].height);
    expect(rects[3].height, greaterThan(rects[1].height));
    await tester.tapAt(rects[2].center);
    await tester.tapAt(rects[3].center);
    await tester.pumpAndSettle();
    expect(taps, [3]);
  });

  testWidgets('从右向左时只在首尾外侧保留组圆角', (tester) async {
    await tester.pumpWidget(host(['回复', '收藏'], direction: TextDirection.rtl));
    final first = tester.widget<FluxPressable>(buttons.first);
    final shape = first.shape! as RoundedSuperellipseBorder;
    final radius = shape.borderRadius.resolve(TextDirection.rtl);
    expect(
      tester.getCenter(buttons.first).dx,
      greaterThan(tester.getCenter(buttons.last).dx),
    );
    expect(radius.topRight.x, FluxListItemShapes.defaultOuterRadius);
    expect(radius.topLeft.x, FluxListItemShapes.defaultInnerRadius);
  });
}
