import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/dialog_utils.dart';

void main() {
  testWidgets('对话框淡入时尺寸固定，底部面板从下向上单调入场', (tester) async {
    await tester.pumpWidget(
      const AppWindow(home: FluxScaffold(body: SizedBox())),
    );
    final context = tester.element(find.byType(FluxScaffold));
    const key = ValueKey('入场内容');
    final content = find.byKey(key);
    showAppDialog<void>(
      context: context,
      suspendDynamicContent: false,
      builder: (_) =>
          const Center(child: SizedBox(key: key, width: 240, height: 180)),
    );
    await tester.pump();
    final original = tester.getRect(content);
    expect(original.size, const Size(240, 180));
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      expect(tester.getRect(content), original);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    showAppBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      suspendDynamicContent: false,
      builder: (_) => FluxResizableSheet(
        title: '目录',
        builder: (_, _) => const SizedBox(height: 1200),
      ),
    );
    await tester.pump();
    final panel = find.byType(FluxSheetScaffold);
    final start = tester.getRect(panel);
    var top = start.top;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      final rect = tester.getRect(panel);
      expect(rect.top, lessThanOrEqualTo(top + .001));
      expect(rect.width, closeTo(start.width, .001));
      expect(rect.height, closeTo(start.height, .001));
      top = rect.top;
    }
    expect(top, lessThan(start.top));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('上一页的键盘退场不把面板顶过终点，新键盘只避让一次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 869);
    tester.view.viewPadding = const FakeViewPadding(top: 46, bottom: 24);
    tester.view.padding = const FakeViewPadding(top: 46);
    tester.view.viewInsets = const FakeViewPadding(bottom: 326);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const AppWindow(home: FluxScaffold(body: SizedBox())),
    );
    final context = tester.element(find.byType(FluxScaffold));
    showAppBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      suspendDynamicContent: false,
      builder: (_) => FluxResizableSheet(
        title: '筛选话题',
        minInitialHeight: 437,
        footer: const SizedBox(height: 56),
        builder: (_, _) => const FluxTextField(),
      ),
    );
    await tester.pump();
    final panel = find.byType(FluxSheetScaffold);
    final start = tester.getRect(panel);
    var top = start.top;
    for (var i = 0; i < 25; i++) {
      final inset = 326 * (1 - ((i - 4) / 15).clamp(0.0, 1.0));
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      tester.view.padding = FakeViewPadding(
        top: 46,
        bottom: (24 - inset).clamp(0.0, 24.0),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final rect = tester.getRect(panel);
      expect(rect.top, lessThanOrEqualTo(top + .001));
      expect(rect.height, closeTo(start.height, .001));
      top = rect.top;
    }
    final rest = tester.getRect(panel);
    expect(rest.bottom, 869 - FluxSpacing.small);
    await tester.tap(find.byType(FluxTextField));
    await tester.pump();
    tester.view.padding = const FakeViewPadding(top: 46);
    for (final height in [40.0, 120.0, 260.0, 120.0, 40.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(panel).bottom, closeTo(rest.bottom - height, .001));
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('输入框直接接管已显示的键盘，不等待键盘收起', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const AppWindow(home: FluxScaffold(body: SizedBox())),
    );
    showAppBottomSheet<void>(
      context: tester.element(find.byType(FluxScaffold)),
      isScrollControlled: true,
      suspendDynamicContent: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => const FluxSheetScaffold(
        title: '编辑',
        child: FluxTextField(autofocus: true),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(FluxTextField);
    expect(MediaQuery.viewInsetsOf(tester.element(field)).bottom, 300);
    expect(tester.getBottomLeft(field).dy, lessThan(544));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  for (final sheet in [true, false]) {
    testWidgets('遮罩跟随进出场，内容在退场结束后释放一次，底部面板=$sheet', (tester) async {
      final nav = GlobalKey<NavigatorState>();
      var disposed = 0;
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: nav,
          home: const FluxScaffold(body: SizedBox()),
        ),
      );
      final context = tester.element(find.byType(FluxScaffold));
      final closed = sheet
          ? showAppBottomSheet<int>(
              context: context,
              suspendDynamicContent: false,
              onDisposed: () => disposed++,
              builder: (_) => const SizedBox(height: 140),
            )
          : showAppDialog<int>(
              context: context,
              suspendDynamicContent: false,
              onDisposed: () => disposed++,
              builder: (_) => const FluxAlertDialog(content: Text('对话框')),
            );
      double alpha() {
        expect(find.byType(BackdropFilter), findsNothing);
        return tester
            .widget<AnimatedModalBarrier>(find.byType(AnimatedModalBarrier))
            .color
            .value!
            .a;
      }

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final entering = alpha();
      await tester.pumpAndSettle();
      final shown = alpha();
      expect(entering, inExclusiveRange(0, shown));
      nav.currentState!.pop(42);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(alpha(), inExclusiveRange(0, shown));
      expect(disposed, 0);
      await tester.pumpAndSettle();
      expect(await closed, 42);
      expect(disposed, 1);
      expect(find.byType(AnimatedModalBarrier), findsNothing);
    });
  }
}
