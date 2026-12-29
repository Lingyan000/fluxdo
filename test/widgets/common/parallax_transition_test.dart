import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/seed_palette.dart';

const _screen = Size(390, 844);
const _canvas = ValueKey('canvas');
const _front = ValueKey('front');
const _back = ValueKey('back');

Future<NavigatorState> _push(
  WidgetTester tester, {
  BorderRadius? displayRadii,
  UiShapes shapes = UiShapes.standard,
  bool split = false,
  bool rtl = false,
  bool reduced = false,
  bool fullscreenSwipeBack = false,
  PreferredSizeWidget? frontBar,
  PreferredSizeWidget? backBar,
  Widget? home,
}) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final key = GlobalKey<NavigatorState>();
  const seed = FluxSwatches.blue;
  Widget page(Key key, PreferredSizeWidget? bar) {
    final body = SizedBox.expand(key: key);
    return bar == null ? body : FluxScaffold(appBar: bar, body: body);
  }

  await tester.pumpWidget(
    AppWindow(
      navigatorKey: key,
      navigatorObservers: [RouteInteractionObserver()],
      theme: buildAppTheme(
        buildSeedPalette(seedColor: seed),
        AppColors.material(Brightness.light),
        shapes,
        const ThemeState(mode: FluxThemeMode.light, seedColor: seed),
        fullscreenSwipeBack: fullscreenSwipeBack,
        pageBackground: false,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(reduceMotion: reduced)
            .applyDisplayCornerRadii(displayRadii),
        child: Directionality(
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          child: RepaintBoundary(
            key: _canvas,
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
      ),
      home: home ?? page(_back, backBar),
    ),
  );
  await tester.pumpAndSettle();
  final navigator = key.currentState!;
  navigator.push(
    InteractionPageRoute<void>(builder: (_) => page(_front, frontBar)),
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

double _titleOpacity(WidgetTester tester, Finder control) => tester
    .widget<FadeTransition>(
      find.ancestor(of: control, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

// 顶栏在切页时借给外层绘制，布局坐标仍属于本页。直接从画面中取样。
Future<List<int>> _barPixels(
  WidgetTester tester,
  bool Function(int rgba) matches, {
  int y = 28,
}) async {
  final layer = tester.renderObject<RenderRepaintBoundary>(find.byKey(_canvas));
  final markers = await tester.runAsync(() async {
    final image = await layer.toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final positions = <int>[];
      for (int x = 0; x < image.width; x++) {
        final rgba = bytes.getUint32((y * image.width + x) * 4);
        if (matches(rgba)) {
          positions.add(x);
        }
      }
      return positions;
    } finally {
      image.dispose();
    }
  });
  return markers!;
}

Future<void> _checkButtons(WidgetTester tester) async {
  final red = (FluxSwatches.red.toARGB32() << 8 | 255).toUnsigned(32);
  final markers = await _barPixels(tester, (rgba) => rgba == red);
  expect(markers, hasLength(24));
  expect(markers.first, closeTo(30, 1));
  expect(markers.last, closeTo(359, 1));
}

void main() {
  testWidgets(
    '弹框子页进出时随面板裁切上下角，静止时只留外壳圆角',
    (tester) async {
      await _push(tester, displayRadii: BorderRadius.zero);
      await tester.pumpAndSettle();
      final pages = InteractionSheetNavigator();
      showAppBottomSheet<void>(
        context: tester.element(find.byKey(_front)),
        isScrollControlled: true,
        enableDrag: false,
        backgroundColor: FluxSwatches.transparent,
        builder: (_) => FluxResizableSheet.scrollable(
          navigation: pages,
          initiallyExpanded: true,
          title: const Text('筛选'),
          builder: (_, scroll) => ListView(controller: scroll),
        ),
      );
      await tester.pumpAndSettle();
      final panel = tester
          .widget<FluxSheetScaffold>(find.byType(FluxSheetScaffold))
          .borderRadius!
          .resolve(TextDirection.ltr);
      const date = ValueKey('date');
      ClipRSuperellipse clip() => tester.widget<ClipRSuperellipse>(
        find
            .ancestor(
              of: find.byKey(date),
              matching: find.byType(ClipRSuperellipse),
            )
            .first,
      );
      Future<void> checkFrame() async {
        final left = _left(tester, date);
        expect(left, greaterThan(0));
        final radius = clip().borderRadius.resolve(TextDirection.ltr);
        expect(radius.topLeft, panel.topLeft);
        expect(radius.bottomLeft, panel.topLeft);
        expect(clip().clipBehavior, Clip.antiAlias);
        // 底部操作区的前景色需要在角内才出现，不能越过移动的裁切边缘。
        final red = (FluxSwatches.red.toARGB32() << 8 | 255).toUnsigned(32);
        final bottom = tester.getBottomLeft(find.byKey(date)).dy.floor();
        final row = await _barPixels(
          tester,
          (rgba) => rgba == red,
          y: bottom - 2,
        );
        expect(row.first, greaterThan(left + 4));
        expect(row.first, lessThan(left + radius.bottomLeft.x * 2));
      }

      pages.push<void>(
        title: '日期',
        builder: (_) => const SizedBox.expand(
          key: date,
          child: ColoredBox(color: FluxSwatches.red),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 26));
      await checkFrame();
      await tester.pumpAndSettle();
      expect(clip().clipBehavior, Clip.none);
      await pages.navigator!.maybePop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await checkFrame();
      await tester.pumpAndSettle();
      expect(find.byKey(date), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('常驻栏目只交接前后两栏，继续打开详情不误取后台按钮', (tester) async {
    final index = ValueNotifier(0);
    addTearDown(index.dispose);
    const marker = SizedBox.square(
      dimension: 12,
      child: ColoredBox(color: FluxSwatches.red),
    );
    const hidden = SizedBox.square(dimension: 12);
    const detail = FluxPageBar(
      title: Text('详情'),
      leading: marker,
      actions: [marker],
    );
    final stack = ValueListenableBuilder<int>(
      valueListenable: index,
      builder: (context, selected, _) => FluxBarTabTransition(
        selection: selected,
        child: IndexedStack(
          index: selected,
          children: [
            for (var i = 0; i < 3; i++)
              FluxScaffold(
                appBar: FluxPageBar(
                  centerTitle: false,
                  title: Text('栏目$i'),
                  leading: i == 0 ? hidden : marker,
                  actions: [i == 0 ? hidden : marker],
                ),
                body: const SizedBox.expand(),
              ),
          ],
        ),
      ),
    );
    final nav = await _push(tester, home: stack, frontBar: detail);
    await tester.pumpAndSettle();
    nav.pop();
    await tester.pumpAndSettle();
    index.value = 1;
    await tester.pumpAndSettle();
    await _checkButtons(tester);
    index.value = 2;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    await _checkButtons(tester);
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    nav.push(
      InteractionPageRoute<void>(
        builder: (_) =>
            const FluxScaffold(appBar: detail, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await _checkButtons(tester);
    await tester.pumpAndSettle();
    nav.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await _checkButtons(tester);
    await tester.pumpAndSettle();
    expect(find.text('栏目2'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  const notification = SizedBox.square(
    dimension: 48,
    child: Center(
      child: SizedBox.square(
        dimension: 12,
        child: ColoredBox(color: FluxSwatches.blue),
      ),
    ),
  );
  const profileBar = FluxPageBar(
    centerTitle: false,
    automaticallyImplyLeading: false,
    actions: [SizedBox.square(dimension: 48), notification],
    title: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 28,
          child: ColoredBox(color: FluxSwatches.red),
        ),
        SizedBox(width: 8),
        Text('pyteng'),
      ],
    ),
  );

  // 用通道差辨认淡入、淡出中的头像和末端通知按钮。
  Future<List<int>> avatar(WidgetTester tester) =>
      _barPixels(tester, (rgba) => (rgba >> 24) - ((rgba >> 16) & 255) > 80);
  Future<List<int>> bell(WidgetTester tester) =>
      _barPixels(tester, (rgba) => ((rgba >> 8) & 255) - (rgba >> 24) > 70);

  testWidgets('栏目双向切换时头像不被旧菜单裁掉，末端通知按钮保持原位', (tester) async {
    for (final rtl in [false, true]) {
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      final stack = ValueListenableBuilder<int>(
        valueListenable: index,
        builder: (context, selected, _) => FluxBarTabTransition(
          selection: selected,
          child: IndexedStack(
            index: selected,
            children: const [
              FluxScaffold(
                appBar: FluxPageBar(
                  centerTitle: false,
                  leading: SizedBox.square(dimension: 24),
                  title: Text('最新'),
                  actions: [notification],
                ),
                body: SizedBox.expand(),
              ),
              FluxScaffold(appBar: profileBar, body: SizedBox.expand()),
            ],
          ),
        ),
      );
      final nav = await _push(tester, home: stack, rtl: rtl);
      await tester.pumpAndSettle();
      nav.pop();
      await tester.pumpAndSettle();

      final original = await bell(tester);
      expect(original, hasLength(12));
      index.value = 1;
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        expect(await bell(tester), original);
      }
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.hasRunningAnimations, isTrue);
      final entering = await avatar(tester);
      await tester.pumpAndSettle();
      final resting = await avatar(tester);
      expect(resting, hasLength(28));
      index.value = 0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.hasRunningAnimations, isTrue);
      final exiting = await avatar(tester);
      for (final frame in [entering, exiting]) {
        expect(frame.length, closeTo(resting.length, 1));
        expect(frame.first, closeTo(resting.first, 2));
      }
      await tester.pumpAndSettle();
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets(
    '我的进入设置再侧滑返回，头像和返回键分时交接，取消后不残留旧操作',
    (tester) async {
      for (final rtl in [false, true]) {
        final navigator = await _push(
          tester,
          rtl: rtl,
          fullscreenSwipeBack: true,
          backBar: profileBar,
          frontBar: const FluxPageBar(title: Text('应用设置')),
        );
        await tester.pump(const Duration(milliseconds: 12));
        expect(tester.hasRunningAnimations, isTrue);
        expect((await avatar(tester)).length, closeTo(28, 1));
        await tester.pumpAndSettle();

        final start = Offset(rtl ? _screen.width - 32 : 32, 400);
        Offset move(double dx) => Offset(rtl ? -dx : dx, 0);
        // 返回箭头也采用蓝色，只在末端操作区检查通知按钮。
        Future<Iterable<int>> trailingBell() async => (await bell(tester))
            .where((x) => rtl ? x < _screen.width / 2 : x > _screen.width / 2);

        final drag = await tester.startGesture(start);
        await drag.moveBy(move(30));
        await tester.pump();
        await drag.moveBy(move(170));
        await tester.pump();
        expect(navigator.userGestureInProgress, isTrue);
        // 新页标题仍可见时，上一页右侧操作不应浮在其上。
        expect(_titleOpacity(tester, find.text('应用设置')), greaterThan(0));
        expect(await trailingBell(), isEmpty);
        await drag.moveBy(move(140));
        await tester.pump();
        expect(navigator.userGestureInProgress, isTrue);
        expect((await avatar(tester)).length, closeTo(28, 1));
        await drag.moveBy(move(-240));
        await tester.pump();
        await drag.cancel();
        await tester.pumpAndSettle();
        expect(find.text('应用设置').hitTestable(), findsOneWidget);
        expect(await avatar(tester), isEmpty);
        expect(await trailingBell(), isEmpty);

        final retry = await tester.startGesture(start);
        await retry.moveBy(move(30));
        await tester.pump();
        await retry.moveBy(move(310));
        await tester.pump();
        expect((await avatar(tester)).length, closeTo(28, 1));
        await retry.up();
        await tester.pumpAndSettle();
        expect(navigator.canPop(), isFalse);
        expect(await avatar(tester), hasLength(28));
        expect(await bell(tester), hasLength(12));
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('页面和工具栏共享原位胶囊，手势反向、取消、再次返回均无闪烁或重影', (tester) async {
    const marker = SizedBox.square(
      dimension: 12,
      child: ColoredBox(color: FluxSwatches.red),
    );
    for (final rtl in [false, true]) {
      final nav = await _push(
        tester,
        rtl: rtl,
        backBar: const FluxPageBar(
          title: Text('一级'),
          leading: marker,
          actions: [marker],
        ),
        frontBar: const FluxAppBar(
          title: Text('二级'),
          leading: marker,
          actions: [marker],
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await _checkButtons(tester);
      await tester.pumpAndSettle();
      final sign = rtl ? -1.0 : 1.0;
      final drag = await tester.startGesture(Offset(rtl ? 388 : 2, 400));
      for (final dx in [30, 135, -70]) {
        await drag.moveBy(Offset(sign * dx, 0));
        await tester.pump();
        await _checkButtons(tester);
      }
      expect(nav.userGestureInProgress, isTrue);
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(find.text('二级'), findsOneWidget);
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await _checkButtons(tester);
      await tester.pumpAndSettle();
      expect(find.text('一级'), findsOneWidget);
      await _checkButtons(tester);
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  testWidgets('前一页还在进入时继续压栈，两次返回后按钮仍在原位且只响应一次', (tester) async {
    const marker = SizedBox.square(
      dimension: 12,
      child: ColoredBox(color: FluxSwatches.red),
    );
    var tapped = 0;
    final button = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => tapped++,
      child: marker,
    );
    FluxPageBar bar(String title) =>
        FluxPageBar(title: Text(title), leading: marker, actions: [button]);
    final nav = await _push(tester, backBar: bar('根页'), frontBar: bar('中间页'));
    await tester.pump(const Duration(milliseconds: 46));
    nav.push(
      InteractionPageRoute<void>(
        builder: (context) =>
            FluxScaffold(appBar: bar('末页'), body: const SizedBox.expand()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 59));
    await _checkButtons(tester);
    await tester.pumpAndSettle();
    for (final title in ['中间页', '根页']) {
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await _checkButtons(tester);
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.byWidget(button));
      await tester.pump();
    }
    expect(tapped, 2);
  });

  testWidgets(
    '普通页两侧操作与页面同步交接，标题稍后进入，标签栏和内容不重排',
    (tester) async {
      int builds = 0;
      final navigator = await _push(
        tester,
        backBar: const FluxPageBar(
          title: Text('列表'),
          leading: SizedBox.square(dimension: 24),
          centerTitle: true,
          actions: [Text('筛选')],
        ),
        frontBar: FluxPageBar(
          centerTitle: true,
          title: Builder(
            builder: (_) {
              builds++;
              return const Text('详情');
            },
          ),
          actions: [
            Builder(
              builder: (_) {
                builds++;
                return const Text('操作');
              },
            ),
          ],
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(24),
            child: Center(child: Text('标签')),
          ),
        ),
      );

      void checkProgress() {
        final front = _left(tester, _front);
        final progress = 1 - front / _screen.width;
        final entering = _titleOpacity(tester, find.text('详情'));
        final exiting = _titleOpacity(tester, find.text('列表'));
        expect(entering, inExclusiveRange(0, progress));
        expect(exiting, inExclusiveRange(0, 1 - progress));
        final mid = _screen.width / 2;
        expect(tester.getCenter(find.text('详情')).dx - front, closeTo(mid, .01));
        expect(
          tester.getCenter(find.text('列表')).dx - _left(tester, _back),
          closeTo(mid, .01),
        );
        expect(tester.getCenter(find.text('标签')).dx - front, closeTo(mid, .01));
      }

      await tester.pump(const Duration(milliseconds: 50));
      checkProgress();
      final initialBuilds = builds;
      await tester.pump(const Duration(milliseconds: 16));
      expect(builds, initialBuilds);
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('详情')).dx, _screen.width / 2);
      expect(_titleOpacity(tester, find.text('详情')), 1);
      expect(find.text('操作').hitTestable(), findsOneWidget);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      checkProgress();
      await tester.pumpAndSettle();
      expect(_titleOpacity(tester, find.text('列表')), 1);
      expect(find.text('筛选').hitTestable(), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('分栏和减弱动态不追加标题位移和操作淡入', (tester) async {
    for (final split in [false, true]) {
      Animation<double>? foreground;
      await _push(
        tester,
        split: split,
        reduced: !split,
        frontBar: FluxPageBar(
          title: Builder(
            builder: (context) {
              foreground = FluxPageBarTransition.of(context)?.primary;
              return const Text('页');
            },
          ),
          centerTitle: true,
          actions: const [Text('选')],
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(_titleOpacity(tester, find.text('页')), 1);
      // 非全宽路由仍可为独立导航提供进度，减弱动态则统一保持可见。
      if (split) {
        expect(foreground!.value, inExclusiveRange(0, 1));
      } else {
        expect(foreground!.value, 1);
      }
      expect(
        tester.getCenter(find.text('页')).dx,
        closeTo(tester.getCenter(find.byKey(_front)).dx, .01),
      );
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    '桌面顶栏沿用页面本身的过渡',
    (tester) async {
      await _push(
        tester,
        frontBar: const FluxPageBar(
          title: Text('详情'),
          centerTitle: true,
          actions: [Text('操作')],
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(FluxPageBarTransition), findsNothing);
      expect(
        tester.getCenter(find.text('详情')).dx,
        closeTo(tester.getCenter(find.byKey(_front)).dx, .01),
      );
      await tester.pumpAndSettle();
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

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
    final navigator = await _push(
      tester,
      frontBar: const FluxPageBar(title: Text('详情')),
    );
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(const Offset(2, 400));
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    final start = _left(tester, _front);
    await drag.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(navigator.userGestureInProgress, isTrue);
    expect(_left(tester, _front) - start, closeTo(90, 0.01));
    expect(_titleOpacity(tester, find.text('详情')), inExclusiveRange(0, 1));
    expect(
      _left(tester, _back),
      closeTo((start + 90 - _screen.width) / 3, 0.01),
    );
    expect(_clip(tester, _front).borderRadius, BorderRadius.circular(28));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(navigator.userGestureInProgress, isFalse);
    expect(_titleOpacity(tester, find.text('详情')), 1);
    expect(_left(tester, _front), 0);
    expect(_clip(tester, _front).clipBehavior, Clip.none);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}
