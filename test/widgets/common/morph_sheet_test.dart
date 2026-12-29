import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/dialog_utils.dart';

const _source = Rect.fromLTWH(20, 220, 360, 160);
const _sheet = ValueKey('editor');

Future<NavigatorState> _open(
  WidgetTester tester, {
  VoidCallback? onHandoff,
  Widget? child,
}) async {
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    AppWindow(navigatorKey: navigator, home: const FluxScaffold()),
  );
  showAppMorphSheet<void>(
    context: tester.element(find.byType(FluxScaffold)),
    fromRect: _source,
    onHandoffComplete: onHandoff,
    suspendDynamicContent: false,
    builder: (_) => FluxExpandedSheet(
      builder: (_, _) => ColoredBox(
        key: _sheet,
        color: FluxSwatches.white,
        child: child ?? const SizedBox.expand(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return navigator.currentState!;
}

Rect _bounds(WidgetTester tester) => tester.getRect(find.byKey(_sheet));

void main() {
  testWidgets('从快捷回复展开一次，关闭时保持宽度和正文不透明，整块向下滑出', (tester) async {
    var handoffs = 0;
    final nav = await _open(tester, onHandoff: () => handoffs++);
    final editor = tester.element(find.byKey(_sheet));
    final clip = find
        .ancestor(
          of: find.byType(FluxBottomSheet),
          matching: find.byType(ClipPath),
        )
        .first;
    expect(
      tester
          .widget<ClipPath>(clip)
          .clipper!
          .getClip(tester.getSize(clip))
          .getBounds(),
      _source,
    );
    await tester.pumpAndSettle();
    expect(handoffs, 1);
    expect(tester.element(find.byKey(_sheet)), same(editor));
    final full = _bounds(tester);
    nav.pop();
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      final before = _bounds(tester);
      await tester.pump(const Duration(milliseconds: 60));
      final current = _bounds(tester);
      expect(current.top, greaterThan(before.top));
      expect(current.left, full.left);
      expect(current.size, full.size);
      expect(tester.widget<ClipPath>(clip).clipBehavior, Clip.none);
      final opacity = find
          .ancestor(
            of: find.byType(FluxBottomSheet),
            matching: find.byType(Opacity),
          )
          .first;
      expect(tester.widget<Opacity>(opacity).opacity, 1);
    }
    await tester.pumpAndSettle();
    expect(find.byKey(_sheet), findsNothing);
    expect(handoffs, 1);
  });

  testWidgets('下拉跟手，短拖回弹，关闭手势尊重 PopScope', (tester) async {
    final allowPop = ValueNotifier(false);
    addTearDown(allowPop.dispose);
    var blocked = 0;
    await _open(
      tester,
      child: ValueListenableBuilder(
        valueListenable: allowPop,
        builder: (_, allow, _) => PopScope<void>(
          canPop: allow,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) blocked++;
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final full = _bounds(tester);
    final start = Offset(full.center.dx, full.top + 16);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(0, 22));
    await drag.moveBy(const Offset(0, 66));
    await tester.pump();
    expect(_bounds(tester).top, greaterThan(full.top + 40));
    expect(_bounds(tester).size, full.size);
    expect(_bounds(tester).left, full.left);
    await drag.up();
    await tester.pumpAndSettle();
    expect(_bounds(tester), full);
    expect(blocked, 0);
    await tester.flingFrom(start, const Offset(0, 220), 1800);
    await tester.pumpAndSettle();
    expect(blocked, 1);
    expect(_bounds(tester), full);
    allowPop.value = true;
    await tester.pump();
    await tester.flingFrom(start, const Offset(0, 220), 1800);
    await tester.pumpAndSettle();
    expect(find.byKey(_sheet), findsNothing);
  });

  testWidgets('展开途中返回，保留快捷回复直到退场结束', (tester) async {
    var handoffs = 0;
    final nav = await _open(tester, onHandoff: () => handoffs++);
    await tester.pump(const Duration(milliseconds: 150));
    final before = _bounds(tester);
    nav.pop();
    await tester.pump();
    expect(handoffs, 0);
    await tester.pump(const Duration(milliseconds: 32));
    expect(_bounds(tester).top, greaterThan(before.top));
    expect(_bounds(tester).width, before.width);
    await tester.pumpAndSettle();
    expect(handoffs, 1);
  });

  testWidgets('展开中途接手下拉保持当前轮廓，取消后继续展开', (tester) async {
    var handoffs = 0;
    await _open(tester, onHandoff: () => handoffs++);
    await tester.pump(const Duration(milliseconds: 280));
    final start = _bounds(tester);
    final clip = find
        .ancestor(
          of: find.byType(FluxBottomSheet),
          matching: find.byType(ClipPath),
        )
        .first;
    Rect shape() => tester
        .widget<ClipPath>(clip)
        .clipper!
        .getClip(tester.getSize(clip))
        .getBounds();
    final initialShape = shape();
    final drag = await tester.startGesture(initialShape.center);
    await drag.moveBy(const Offset(0, 22));
    await drag.moveBy(const Offset(0, 55));
    await tester.pump();
    expect(_bounds(tester).top, greaterThan(start.top));
    expect(shape(), initialShape);
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(handoffs, 1);
    expect(_bounds(tester), start);
    expect(tester.widget<ClipPath>(clip).clipBehavior, Clip.none);
  });

  testWidgets('起点元素在弹层真正画出之后才隐藏，没有空白帧', (tester) async {
    await tester.pumpWidget(const AppWindow(home: FluxScaffold()));
    var shownAt = -1;
    var frame = 0;
    showAppMorphSheet<void>(
      context: tester.element(find.byType(FluxScaffold)),
      fromRect: _source,
      suspendDynamicContent: false,
      onHandoffStart: () => shownAt = frame,
      builder: (_) => const SizedBox.expand(),
    );
    expect(shownAt, -1);
    frame = 1;
    await tester.pump();
    expect(shownAt, 1);
    frame = 2;
    await tester.pump(const Duration(milliseconds: 16));
    expect(shownAt, 1);
    expect(find.byType(FluxBottomSheet), findsOneWidget);
    await tester.pumpAndSettle();
  });
}
