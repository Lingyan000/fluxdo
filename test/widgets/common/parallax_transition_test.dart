import 'package:common_ui/common_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _screen = Size(390, 844);
const _front = ValueKey('front');
const _back = ValueKey('back');

Future<NavigatorState> _push(
  WidgetTester tester, {
  BorderRadius? displayRadii,
  UiShapes shapes = UiShapes.standard,
  bool split = false,
  bool rtl = false,
}) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final key = GlobalKey<NavigatorState>();
  const seed = Colors.blue;
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: key,
      navigatorObservers: [RouteInteractionObserver()],
      theme: buildAppTheme(
        ColorScheme.fromSeed(seedColor: seed),
        AppColors.material(Brightness.light),
        shapes,
        const ThemeState(mode: ThemeMode.light, seedColor: seed),
        fullscreenSwipeBack: false,
        pageBackground: false,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).applyDisplayCornerRadii(displayRadii),
        child: Directionality(
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          child: split
              ? Row(
                  children: [
                    const Spacer(),
                    Expanded(child: child!),
                  ],
                )
              : child!,
        ),
      ),
      home: const SizedBox.expand(key: _back),
    ),
  );
  await tester.pumpAndSettle();
  final navigator = key.currentState!;
  navigator.push(
    InteractionPageRoute<void>(
      builder: (_) => const SizedBox.expand(key: _front),
    ),
  );
  await tester.pump();
  return navigator;
}

ClipRSuperellipse _clip(WidgetTester tester, Key key) =>
    tester.widget<ClipRSuperellipse>(
      find.ancestor(
        of: find.byKey(key),
        matching: find.byType(ClipRSuperellipse),
      ),
    );

double _left(WidgetTester tester, Key key) =>
    tester.getTopLeft(find.byKey(key)).dx;

void main() {
  testWidgets(
    '整页进出场共用弹簧进度，沿用系统的非对称圆角，静止时关闭裁切',
    (tester) async {
      const radii = BorderRadius.only(
        topLeft: Radius.circular(42),
        topRight: Radius.circular(36),
        bottomLeft: Radius.circular(24),
        bottomRight: Radius.circular(18),
      );
      final navigator = await _push(tester, displayRadii: radii);
      await tester.pump(const Duration(milliseconds: 50));
      final slide = _left(tester, _front);
      expect(slide / _screen.width, inInclusiveRange(0.53, 0.59));
      expect(_left(tester, _back), closeTo((slide - _screen.width) / 3, 0.01));
      for (final key in [_front, _back]) {
        expect(_clip(tester, key).clipBehavior, Clip.antiAlias);
        expect(_clip(tester, key).borderRadius, radii);
      }
      await tester.pump(const Duration(milliseconds: 270));
      expect(_left(tester, _front), 0);
      expect(_clip(tester, _front).clipBehavior, Clip.none);
      // 到达终点后的下一帧才发出 completed，避免把正常返回测成中途反向。
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_left(tester, _front), closeTo(_screen.width - slide, 0.01));
      expect(_left(tester, _back), closeTo(-slide / 3, 0.01));
      await tester.pumpAndSettle();
      expect(_clip(tester, _back).clipBehavior, Clip.none);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('进场未完成就返回，前景页和底页都从当前位置反向移动', (tester) async {
    final navigator = await _push(tester);
    await tester.pump(const Duration(milliseconds: 86));
    final front = _left(tester, _front);
    final back = _left(tester, _back);
    navigator.pop();
    await tester.pump();
    expect(_left(tester, _front), closeTo(front, 0.01));
    expect(_left(tester, _back), closeTo(back, 0.01));
    await tester.pump(const Duration(milliseconds: 16));
    expect(_left(tester, _front), greaterThan(front));
    expect(_left(tester, _back), greaterThan(back));
    await tester.pumpAndSettle();
    expect(_left(tester, _back), 0);
  });

  testWidgets('无设备数据时按主题缩放圆角，贴边前逐渐收平，RTL 镜像位移', (tester) async {
    await _push(tester, shapes: const UiShapes(scale: 0.5), rtl: true);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_left(tester, _front), lessThan(0));
    expect(_left(tester, _back), greaterThan(0));
    expect(_clip(tester, _front).borderRadius, BorderRadius.circular(14));
    await tester.pump(const Duration(milliseconds: 200));
    final radii = _clip(tester, _front).borderRadius as BorderRadius;
    expect(radii.topLeft.x, greaterThan(0));
    expect(radii.topLeft.x, lessThan(14));
    await tester.pumpAndSettle();
    expect(_clip(tester, _front).clipBehavior, Clip.none);
  });

  testWidgets('设备明确报告直角或页面只占一个分栏时不加圆角', (tester) async {
    for (final split in [false, true]) {
      await _push(
        tester,
        displayRadii: split ? BorderRadius.circular(42) : BorderRadius.zero,
        split: split,
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(_clip(tester, _front).clipBehavior, Clip.none);
      expect(_clip(tester, _back).clipBehavior, Clip.none);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('iOS 保留系统边缘返回，手指拖动时上下页线性联动，取消后复原', (tester) async {
    final navigator = await _push(tester);
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(const Offset(2, 400));
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    final start = _left(tester, _front);
    await drag.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(navigator.userGestureInProgress, isTrue);
    expect(_left(tester, _front) - start, closeTo(90, 0.01));
    expect(
      _left(tester, _back),
      closeTo((start + 90 - _screen.width) / 3, 0.01),
    );
    expect(_clip(tester, _front).borderRadius, BorderRadius.circular(28));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(navigator.userGestureInProgress, isFalse);
    expect(_left(tester, _front), 0);
    expect(_clip(tester, _front).clipBehavior, Clip.none);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}
