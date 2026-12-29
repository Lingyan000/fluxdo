import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  testWidgets('固定宽度下勾与文字整体居中，文字向阅读方向的末端平滑移位', (tester) async {
    for (final direction in TextDirection.values) {
      final sign = direction == TextDirection.ltr ? 1 : -1;
      for (final width in [112.0, 180.0]) {
        Widget choices(bool selected) => progressHost(
          Directionality(
            textDirection: direction,
            child: SizedBox(
              width: width,
              child: FluxChoiceChip(
                label: const Text('Open'),
                selected: selected,
                onSelected: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpWidget(choices(false));
        await tester.pumpAndSettle();
        final chip = find.byType(FluxChoiceChip);
        final bounds = tester.getRect(chip);
        final label = find.text('Open');
        double shift() =>
            (tester.getCenter(label).dx - bounds.center.dx) * sign;
        expect(bounds.width, width);
        expect(shift(), closeTo(0, .01));
        await tester.pumpWidget(choices(true));
        await tester.pump(const Duration(milliseconds: 48));
        expect(shift(), inExclusiveRange(0, 10));
        expect(tester.getRect(chip), bounds);
        await tester.pumpAndSettle();
        // 16dp 的勾加 4dp 间距，文字相对整组中心偏移半个勾选槽。
        expect(shift(), closeTo(10, .01));
        expect(tester.getRect(chip), bounds);
      }
    }
  });

  testWidgets('滚动列表中的短按在抬手前就变圆，松开后恢复，滚动不提交', (tester) async {
    var taps = 0;
    Widget host({bool reduced = false}) => progressHost(
      MediaQuery(
        data: MediaQueryData(reduceMotion: reduced),
        child: SizedBox(
          height: 220,
          width: 260,
          child: ListView(
            children: [
              const SizedBox(height: 80),
              FluxChoiceChip(
                selected: true,
                label: const Text('已关闭'),
                onSelected: (_) => taps++,
              ),
              const SizedBox(height: 400),
            ],
          ),
        ),
      ),
    );
    final chip = find.byType(FluxChoiceChip);
    double radius() {
      final background = find.descendant(
        of: chip,
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.position == DecorationPosition.background &&
              w.decoration is ShapeDecoration,
        ),
      );
      final decoration =
          tester.widget<DecoratedBox>(background).decoration as ShapeDecoration;
      final shape = decoration.shape as RoundedSuperellipseBorder;
      return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
    }

    await tester.pumpWidget(host());
    final rest = radius();
    final hit = tester.getRect(chip);
    final label = tester.getRect(find.text('已关闭'));
    final tap = await tester.startGesture(hit.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(radius(), greaterThan(rest));
    expect(taps, 0);
    expect(tester.getRect(chip), hit);
    expect(tester.getRect(find.text('已关闭')), label);
    await tap.up();
    expect(taps, 1);
    await tester.pump(const Duration(milliseconds: 32));
    expect(radius(), greaterThan(rest));
    await tester.pumpAndSettle();
    expect(radius(), rest);

    // 一帧内按下又抬起也能看到一次轮廓反馈。
    await tester.tap(chip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(radius(), greaterThan(rest));
    await tester.pumpAndSettle();
    expect(taps, 2);

    await tester.pumpWidget(host(reduced: true));
    await tester.tap(chip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(radius(), rest);
    expect(taps, 3);

    await tester.pumpWidget(host());
    await tester.drag(chip, const Offset(0, -64));
    await tester.pumpAndSettle();
    expect(taps, 3);
    expect(tester.getTopLeft(chip).dy, lessThan(hit.top));
    expect(radius(), rest);
  });

  Widget choices(
    bool selected, {
    TextDirection direction = TextDirection.ltr,
    bool showMark = true,
    bool reduced = false,
  }) => progressHost(
    MediaQuery(
      data: MediaQueryData(reduceMotion: reduced),
      child: Directionality(
        textDirection: direction,
        child: Row(
          spacing: 8,
          children: [
            FluxChoiceChip(
              label: const Text('进行中'),
              selected: selected,
              showCheckmark: showMark,
              onSelected: (_) {},
            ),
            FluxFilterChip(
              avatar: const SizedBox.square(dimension: 14),
              label: const Text('我的收藏'),
              selected: selected,
              showCheckmark: showMark,
              onSelected: (_) {},
            ),
          ],
        ),
      ),
    ),
  );

  testWidgets('自然宽度的勾渐进展开，文字和相邻项同步移动，头像沿用原槽', (tester) async {
    for (final direction in TextDirection.values) {
      final sign = direction == TextDirection.ltr ? 1 : -1;
      final first = find.byType(FluxChoiceChip);
      final moving = [
        find.text('进行中'),
        find.byType(FluxFilterChip),
        find.text('我的收藏'),
      ];
      await tester.pumpWidget(choices(false, direction: direction));
      await tester.pumpAndSettle();
      final initial = tester.getRect(first);
      final before = moving.map(tester.getRect).toList();

      double checkLayout() {
        final current = tester.getRect(first);
        final growth = current.width - initial.width;
        expect(current.height, initial.height);
        expect(
          current.center.dx,
          closeTo(initial.center.dx + sign * growth / 2, .01),
        );
        for (final (index, finder) in moving.indexed) {
          final rect = tester.getRect(finder);
          expect(rect.width, closeTo(before[index].width, .01));
          expect(rect.height, before[index].height);
          expect(rect.top, before[index].top);
          expect(rect.left, closeTo(before[index].left + sign * growth, .01));
        }
        return growth;
      }

      await tester.pumpWidget(choices(true, direction: direction));
      await tester.pump(const Duration(milliseconds: 48));
      final partial = checkLayout();
      expect(partial, inExclusiveRange(0, 20));
      // 中途反向从当前宽度收回，不能跳到完整选中态再开始。
      await tester.pumpWidget(choices(false, direction: direction));
      expect(checkLayout(), closeTo(partial, .01));
      await tester.pump(const Duration(milliseconds: 32));
      expect(checkLayout(), inExclusiveRange(0, partial));
      await tester.pumpAndSettle();
      expect(checkLayout(), closeTo(0, .01));
      await tester.pumpWidget(choices(true, direction: direction));
      await tester.pumpAndSettle();
      expect(checkLayout(), closeTo(20, .01));
    }
  });

  testWidgets('隐藏勾和未选都不留勾选空位，减少动态时在切换帧完成布局', (tester) async {
    final items = [
      find.byType(FluxChoiceChip),
      find.text('进行中'),
      find.byType(FluxFilterChip),
      find.text('我的收藏'),
    ];
    List<Rect> bounds() => items.map(tester.getRect).toList();
    await tester.pumpWidget(choices(false, showMark: false));
    final initial = bounds();
    await tester.pumpWidget(choices(true, showMark: false));
    await tester.pump(const Duration(milliseconds: 48));
    expect(bounds(), initial);
    await tester.pumpAndSettle();
    expect(bounds(), initial);

    await tester.pumpWidget(choices(false, reduced: true));
    expect(bounds(), initial);
    await tester.pumpWidget(choices(true, reduced: true));
    final selected = bounds();
    expect(selected.first.width, closeTo(initial.first.width + 20, .01));
    expect(selected.last.left, closeTo(initial.last.left + 20, .01));
    await tester.pumpAndSettle();
    expect(bounds(), selected);
    await tester.pumpWidget(choices(false, reduced: true));
    expect(bounds(), initial);
  });

  testWidgets('轻点立即回传，仅父级确认本次选择时触发一次触觉反馈', (tester) async {
    final feedback = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          feedback.add(call.arguments);
        }
        return null;
      },
    );
    final requests = <bool>[];
    var accept = false;
    final status = ValueNotifier(false);
    addTearDown(status.dispose);
    await tester.pumpWidget(
      progressHost(
        ValueListenableBuilder<bool>(
          valueListenable: status,
          builder: (_, closed, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FluxChoiceChip(
                label: const Text('全部'),
                selected: !closed,
                onSelected: (_) => status.value = false,
              ),
              FluxChoiceChip(
                label: const Text('已关闭'),
                selected: closed,
                onSelected: (value) {
                  requests.add(value);
                  if (accept) status.value = true;
                },
              ),
            ],
          ),
        ),
      ),
    );

    final target = find.text('已关闭');
    final gesture = await tester.startGesture(tester.getCenter(target));
    await tester.pump(const Duration(milliseconds: 120));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(feedback, isEmpty);

    await tester.tap(target);
    expect(requests, [true]);
    await tester.pumpAndSettle();
    expect(feedback, isEmpty);

    // 拒绝后由外部恢复同一个状态，不能算作确认上次点击。
    status.value = true;
    await tester.pumpAndSettle();
    status.value = false;
    await tester.pumpAndSettle();
    expect(feedback, isEmpty);

    accept = true;
    await tester.tap(target);
    expect(requests, [true, true]);
    expect(feedback, isEmpty);
    await tester.pumpAndSettle();
    expect(feedback, ['HapticFeedbackType.selectionClick']);

    // 已选项再次点击时，父级保持单选值。
    await tester.tap(target);
    expect(requests.last, isFalse);
    await tester.pumpAndSettle();
    expect(feedback, hasLength(1));
  });
}
