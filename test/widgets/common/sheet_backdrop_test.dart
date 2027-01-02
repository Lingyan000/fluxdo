import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/app_bottom_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _phone = Size(390, 844);
const _tablet = Size(820, 1180);
const _pageKey = ValueKey('page');
final _page = find.byKey(_pageKey);
final _header = find.text('筛选话题');

Future<void> _host(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.iOS,
  Size size = _phone,
  Size? display,
  BorderRadius? displayCorners,
  bool reduced = false,
  bool disableAnimations = false,
  bool customRoute = false,
  VoidCallback? onBuild,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.display.devicePixelRatio = 1;
  tester.view.display.size = display ?? size;
  tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
  tester.view.padding = tester.view.viewPadding;
  addTearDown(tester.view.reset);
  addTearDown(tester.view.display.reset);
  final page = Builder(
    builder: (_) {
      onBuild?.call();
      return const SizedBox.expand(key: _pageKey);
    },
  );
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    AppWindow(
      navigatorKey: nav,
      theme: FluxThemeData.standard(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(
              reduceMotion: reduced,
              disableAnimations: disableAnimations,
            )
            .applyDisplayCornerRadii(displayCorners),
        child: child!,
      ),
      home: customRoute ? const SizedBox.expand() : page,
    ),
  );
  if (customRoute) {
    nav.currentState!.push(
      InteractionPageRouteBuilder<int>(pageBuilder: (_, _, _) => page),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, {bool expanded = false}) async {
  showAppBottomSheet<String>(
    context: tester.element(_page),
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    backgroundColor: FluxSwatches.transparent,
    suspendDynamicContent: false,
    builder: (_) => FluxResizableSheet(
      title: '筛选话题',
      initiallyExpanded: expanded,
      builder: (_, _) => const SizedBox(
        width: double.infinity,
        height: 1800,
        child: ColoredBox(color: FluxSwatches.transparent),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('预测返回只微缩面板，取消和提交都保持底页原位', (tester) async {
    var builds = 0;
    await _host(
      tester,
      platform: TargetPlatform.android,
      onBuild: () => builds++,
    );
    final original = tester.getRect(_page);
    await _open(tester, expanded: true);
    final shell = find.byType(FluxSheetScaffold);
    final rest = tester.getRect(shell);
    final route = ModalRoute.of(tester.element(shell))!;
    final before = builds;
    expect(tester.getRect(_page), original);

    Future<void> send(String name, [double? progress]) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(
            name,
            progress == null
                ? null
                : {
                    'touchOffset': <double>[10, 320],
                    'progress': progress,
                    'swipeEdge': 0,
                  },
          ),
        ),
        (_) {},
      );
      await tester.pump();
    }

    await send('startBackGesture', 0);
    await send('updateBackGestureProgress', .2);
    expect(tester.getRect(_page), original);
    final early = tester.getRect(shell);
    expect(early.width, lessThan(rest.width));
    expect(early.top, greaterThan(rest.top));
    expect(early.bottom, closeTo(rest.bottom, .01));
    await send('updateBackGestureProgress', .8);
    expect(tester.getRect(_page), original);
    expect(tester.getRect(shell).width, lessThan(early.width));
    expect(route.animation!.value, 1);
    expect(builds, before);
    await send('cancelBackGesture');
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), original);
    expect(tester.getRect(shell), rest);

    await send('startBackGesture', 0);
    await send('updateBackGestureProgress', .75);
    await send('commitBackGesture');
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getRect(_page), original);
    await tester.pumpAndSettle();
    expect(shell, findsNothing);
    expect(tester.getRect(_page), original);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('面板四角按屏幕方位独立计算，只有到达大档才补底', (tester) async {
    const display = BorderRadius.only(
      topLeft: Radius.circular(58),
      topRight: Radius.circular(40),
      bottomLeft: Radius.circular(58),
      bottomRight: Radius.circular(42),
    );
    await _host(
      tester,
      platform: TargetPlatform.android,
      displayCorners: display,
    );
    await _open(tester);
    final shell = find.byType(FluxSheetScaffold);
    BorderRadius corners() => tester
        .widget<FluxSheetScaffold>(shell)
        .borderRadius!
        .resolve(TextDirection.ltr);
    final first = tester.getRect(shell);
    expect(corners().topLeft.x, 36);
    expect(corners().topRight.x, 32);
    expect(corners().bottomLeft.x, 50);
    expect(corners().bottomRight.x, 34);
    final drag = await tester.startGesture(tester.getCenter(_header));
    await drag.moveBy(const Offset(0, -140));
    await tester.pump();
    final gap = tester.getRect(shell).left;
    expect(gap, inExclusiveRange(0, first.left));
    expect(corners().topLeft.x, 36);
    expect(corners().topRight.x + gap, closeTo(40, .001));
    expect(corners().bottomLeft.x + gap, closeTo(58, .001));
    expect(corners().bottomRight.x + gap, closeTo(42, .001));
    expect(tester.getRect(_page), Offset.zero & _phone);
    await drag.moveBy(const Offset(0, -380));
    await tester.pump();
    expect(corners().bottomLeft, Radius.zero);
    expect(corners().bottomRight, Radius.zero);
    expect(tester.getRect(_page), Offset.zero & _phone);
    await drag.moveBy(const Offset(0, 3));
    await tester.pump();
    expect(corners().bottomLeft.x, greaterThan(57));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(shell), first);
    expect(corners().bottomLeft.x, 50);
  });

  testWidgets('系统缺失圆角信息与明确上报直角采用不同的主题基准', (tester) async {
    for (final display in [null, BorderRadius.zero]) {
      await _host(
        tester,
        platform: TargetPlatform.android,
        displayCorners: display,
      );
      await _open(tester);
      BorderRadius corners() => tester
          .widget<FluxSheetScaffold>(find.byType(FluxSheetScaffold))
          .borderRadius!
          .resolve(TextDirection.ltr);
      expect(corners().topLeft.x, display == null ? 36 : 24);
      expect(corners().bottomLeft.x, display == null ? 48 : 24);
      await tester.tap(_header);
      await tester.pumpAndSettle();
      expect(corners().topLeft.x, display == null ? 36 : 32);
      expect(corners().bottomLeft, Radius.zero);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  for (final custom in [false, true]) {
    testWidgets('两档面板拖动、反向、取消和退出时底页保持静止且不重建 custom=$custom', (tester) async {
      var builds = 0;
      await _host(
        tester,
        platform: custom ? TargetPlatform.android : TargetPlatform.iOS,
        customRoute: custom,
        onBuild: () => builds++,
      );
      final original = tester.getRect(_page);
      Brightness? statusIcons() => tester.binding.renderViews.single.debugLayer!
          .find<SystemUiOverlayStyle>(const Offset(195, 23))
          ?.statusBarIconBrightness;
      final before = statusIcons();
      await _open(tester);
      expect(tester.getRect(_page), original);
      final rest = tester.getTopLeft(find.byType(FluxSheetScaffold)).dy;
      final count = builds;
      final drag = await tester.startGesture(tester.getCenter(_header));
      await drag.moveBy(const Offset(0, -150));
      await tester.pump();
      expect(tester.getRect(_page), original);
      final middle = tester.getTopLeft(find.byType(FluxSheetScaffold)).dy;
      await drag.moveBy(const Offset(0, -300));
      await tester.pump();
      final end = tester.getTopLeft(find.byType(FluxSheetScaffold)).dy;
      expect(middle, inExclusiveRange(end, rest));
      expect(tester.getRect(_page), original);
      expect(statusIcons(), before);
      await drag.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(
        tester.getTopLeft(find.byType(FluxSheetScaffold)).dy,
        greaterThan(end),
      );
      expect(tester.getRect(_page), original);
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(statusIcons(), before);
      expect(tester.getRect(_page), original);
      expect(builds, count);
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.tap(_header);
      await tester.pumpAndSettle();
      expect(tester.getRect(_page), original);
      final scroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(FluxResizableSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(0, -180),
      );
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      expect(tester.getRect(_page), original);
      Navigator.of(tester.element(_header)).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      expect(tester.getRect(_page), original);
      await tester.pumpAndSettle();
      expect(tester.getRect(_page), original);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('公共列表入口使用两档面板，正文滚动不影响底页，拖动取消恢复原档', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    var builds = 0;
    await _host(tester, onBuild: () => builds++);
    final original = tester.getRect(_page);
    AppBottomSheet.showDraggable<void>(
      context: tester.element(_page),
      title: '选择分类',
      initialSize: .6,
      bodyBuilder: (_, scroll) => ListView(
        controller: scroll,
        children: const [SizedBox(height: 1800)],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxResizableSheet), findsOneWidget);
    final panel = find.byType(FluxSheetScaffold);
    final list = find.byType(ListView);
    final rest = tester.getRect(panel);
    final count = builds;
    expect(tester.getRect(_page), original);
    final drag = await tester.startGesture(tester.getCenter(list));
    await drag.moveBy(const Offset(0, -24));
    await drag.moveBy(const Offset(0, -135));
    await tester.pump();
    final middle = tester.getRect(panel);
    expect(tester.getRect(_page), original);
    await drag.moveBy(const Offset(0, -210));
    await tester.pump();
    final expanded = tester.getRect(panel);
    expect(middle.top, inExclusiveRange(expanded.top, rest.top));
    expect(expanded.top, 59);
    expect(tester.getRect(_page), original);
    await drag.moveBy(const Offset(0, -80));
    await tester.pump();
    final scroll = tester.widget<ListView>(list).controller!;
    expect(scroll.offset, greaterThan(0));
    expect(tester.getRect(_page), original);
    await drag.up();
    await tester.pumpAndSettle();
    expect(builds, count);
    final down = await tester.startGesture(tester.getCenter(find.text('选择分类')));
    await down.moveBy(const Offset(0, 24));
    await down.moveBy(const Offset(0, 90));
    await tester.pump();
    final dy = tester.getRect(panel).top - expanded.top;
    expect(dy, greaterThan(0));
    expect(tester.getRect(_page), original);
    await down.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), original);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), original);
    expect(tester.takeException(), isNull);
  });

  for (final expanded in [true, false]) {
    testWidgets('键盘挤到只剩一个高度时底页保持原位 expanded=$expanded', (tester) async {
      await _host(tester, platform: TargetPlatform.android);
      final original = tester.getRect(_page);
      await _open(tester, expanded: expanded);
      expect(tester.getRect(_page), original);

      tester.view.padding = const FakeViewPadding(top: 47);
      tester.view.viewInsets = const FakeViewPadding(bottom: 610);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byType(FluxSheetScaffold)).dy, 59);
      expect(tester.getRect(_page), original);

      tester.view.viewInsets = const FakeViewPadding();
      tester.view.padding = tester.view.viewPadding;
      await tester.pumpAndSettle();
      expect(tester.getRect(_page), original);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.getRect(_page), original);
    });
  }

  for (final reduceMotion in [true, false]) {
    testWidgets('${reduceMotion ? '减弱动态' : '禁用动画'}时普通底部弹层即时进出，保留跟手和取消', (
      tester,
    ) async {
      await _host(
        tester,
        reduced: reduceMotion,
        disableAnimations: !reduceMotion,
      );
      showAppBottomSheet<void>(
        context: tester.element(_page),
        suspendDynamicContent: false,
        builder: (_) => const SizedBox(height: 300),
      );
      await tester.pump();
      final sheet = find.byType(FluxBottomSheet);
      final original = tester.getRect(sheet);
      expect(original.bottom, _phone.height);
      await tester.pump();
      expect(ModalRoute.of(tester.element(sheet))!.animation!.value, 1);

      final drag = await tester.startGesture(
        original.topCenter + const Offset(0, 20),
      );
      await drag.moveBy(const Offset(0, 32));
      await drag.moveBy(const Offset(0, 48));
      await tester.pump();
      expect(tester.getRect(sheet).top, greaterThan(original.top));
      await drag.cancel();
      await tester.pump();
      expect(tester.getRect(sheet), original);
      await tester.drag(sheet, const Offset(0, 220));
      await tester.pump();
      expect(sheet, findsNothing);
      expect(_page, findsOneWidget);
    });
  }

  testWidgets('拖动取消按实际高度平滑回位，随后正常关闭恢复路由曲线', (tester) async {
    await _host(tester);
    showAppBottomSheet<void>(
      context: tester.element(_page),
      suspendDynamicContent: false,
      builder: (_) => const SizedBox(height: 300),
    );
    await tester.pumpAndSettle();
    final sheet = find.byType(FluxBottomSheet);
    final original = tester.getRect(sheet);
    final drag = await tester.startGesture(original.center);
    await drag.moveBy(const Offset(0, 30));
    await drag.moveBy(const Offset(0, 60));
    await tester.pump();
    final pulled = tester.getTopLeft(sheet).dy;
    await drag.cancel();
    await tester.pump();
    expect(tester.getTopLeft(sheet).dy, closeTo(pulled, 1));
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      tester.getTopLeft(sheet).dy,
      inExclusiveRange(original.top + 5, pulled),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), original);

    Navigator.of(tester.element(sheet)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(sheet).dy, greaterThan(original.center.dy));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('同位置向下松手，速度更高的面板离场更快', (tester) async {
    await _host(tester);
    Future<double> displacement(double speed) async {
      showAppBottomSheet<void>(
        context: tester.element(_page),
        suspendDynamicContent: false,
        builder: (_) => const SizedBox(height: 300),
      );
      await tester.pumpAndSettle();
      final sheet = find.byType(FluxBottomSheet);
      await tester.fling(sheet, const Offset(0, 100), speed);
      await tester.pump();
      final start = tester.getTopLeft(sheet).dy;
      await tester.pump(const Duration(milliseconds: 40));
      final distance = tester.getTopLeft(sheet).dy - start;
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      return distance;
    }

    final slow = await displacement(900);
    final fast = await displacement(2100);
    expect(fast, greaterThan(slow + 10));
  });

  testWidgets('入场中启用减弱动态后停止位移，下拉关闭被拒绝时恢复高度', (tester) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      AppWindow(home: const SizedBox.expand(key: _pageKey)),
    );
    await tester.pumpAndSettle();
    var blocked = 0;
    showAppBottomSheet<void>(
      context: tester.element(_page),
      respectPopScopeOnDrag: true,
      suspendDynamicContent: false,
      builder: (_) => PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) blocked++;
        },
        child: const SizedBox(height: 300),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final sheet = find.byType(FluxBottomSheet);
    final route = ModalRoute.of(tester.element(sheet))!;
    expect(route.animation!.value, inExclusiveRange(0, 1));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    await tester.pump();
    await tester.pump();
    expect(route.animation!.value, 1);
    final original = tester.getRect(sheet);
    await tester.drag(sheet, const Offset(0, 220));
    await tester.pump();
    expect(blocked, 1);
    expect(tester.getRect(sheet), original);
    expect(route.isCurrent, isTrue);
    Navigator.of(tester.element(sheet)).pop();
    await tester.pump();
    expect(sheet, findsNothing);
  });

  testWidgets('普通弹层的内层视口不接管底页，拉到底仍可关闭', (tester) async {
    await _host(tester, platform: TargetPlatform.android);
    final original = tester.getRect(_page);
    final controller = DraggableScrollableController();
    addTearDown(controller.dispose);
    showAppBottomSheet<void>(
      context: tester.element(_page),
      isScrollControlled: true,
      suspendDynamicContent: false,
      builder: (_) => DraggableScrollableSheet(
        controller: controller,
        initialChildSize: .55,
        maxChildSize: .9,
        expand: false,
        builder: (_, scroll) => ListView(
          controller: scroll,
          children: const [SizedBox(key: ValueKey('inner'), height: 1200)],
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(.8);
    await tester.pump();
    final high = tester.getRect(_page);
    expect(high, original);
    final inner = tester.element(find.byKey(const ValueKey('inner')));
    DraggableScrollableNotification(
      context: inner,
      initialExtent: .45,
      extent: .45,
      minExtent: .3,
      maxExtent: .8,
    ).dispatch(inner);
    await tester.pump();
    expect(tester.getRect(_page), high);
    for (final height in [.55, .4]) {
      controller.jumpTo(height);
      await tester.pump();
      expect(tester.getRect(_page), original);
    }
    controller.jumpTo(.25);
    await tester.pumpAndSettle();
    expect(find.byType(FluxBottomSheet), findsNothing);
    expect(tester.getRect(_page), original);
  });

  testWidgets('直接打开大档，子弹窗和旋转不遗留变换', (tester) async {
    await _host(tester);
    final original = tester.getRect(_page);
    await _open(tester, expanded: true);
    expect(tester.getRect(_page), original);
    showAppDialog<void>(
      context: tester.element(_header),
      suspendDynamicContent: false,
      builder: (_) => const FluxAlertDialog(content: Text('子弹窗')),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), original);
    Navigator.of(tester.element(find.text('子弹窗'))).pop();
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), original);
    tester.view.physicalSize = _phone.flipped;
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), Offset.zero & _phone.flipped);
    tester.view.physicalSize = _phone;
    await tester.pumpAndSettle();
    expect(tester.getRect(_page), original);
    await tester.tapAt(const Offset(180, 15));
    await tester.pumpAndSettle();
    expect(_header, findsNothing);
    expect(tester.getRect(_page), original);
  });

  for (final scenario in ['窄桌面', '平板', '平板分窗', '横屏', '减弱动态', '禁用动画']) {
    testWidgets('$scenario 保持页面平面布局', (tester) async {
      await _host(
        tester,
        platform: scenario == '窄桌面'
            ? TargetPlatform.windows
            : TargetPlatform.iOS,
        size: switch (scenario) {
          '平板' => _tablet,
          '横屏' => _phone.flipped,
          _ => _phone,
        },
        display: scenario == '平板分窗' ? _tablet : null,
        displayCorners: BorderRadius.circular(58),
        reduced: scenario == '减弱动态',
        disableAnimations: scenario == '禁用动画',
      );
      final original = tester.getRect(_page);
      await _open(tester, expanded: true);
      expect(tester.getRect(_page), original);
      expect(_header, findsOneWidget);
      final shell = tester.widget<FluxSheetScaffold>(
        find.byType(FluxSheetScaffold),
      );
      expect(shell.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 36);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }
}
