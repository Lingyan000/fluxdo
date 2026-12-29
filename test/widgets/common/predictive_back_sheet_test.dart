import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:common_ui/common_ui.dart';

/// 底部弹框的 Android 原生 Material 3 预测式返回测试。
///
/// 底部弹框采用 M3 原生预测返回视觉模型：
/// - 预演期以屏幕底边中心为锚点微缩蓄力（`scaleX/scaleY`），保持 `route.animation`
///   为 `1.0`，背景遮罩保持稳定。
/// - `commit` 保持微缩态直接 `navigator.pop()` 走弹框自身原生下滑退场；
/// - `cancel` 立即释放 `userGestureInProgress` 并弹性复原，回弹期间支持再次侧滑重抓。
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> send(String method, [Map<String, Object?>? args]) {
    return binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  Map<String, Object?> gestureArgs(double progress) => {
    'touchOffset': <double>[10, 300],
    'progress': progress,
    'swipeEdge': 0,
  };

  /// 三键返回键:touchOffset 为空 ⇒ isButtonEvent,不该被当成手势认领
  Map<String, Object?> buttonArgs() => {
    'touchOffset': null,
    'progress': 0.0,
    'swipeEdge': 0,
  };

  Widget buildApp(GlobalKey<NavigatorState> navigatorKey) {
    return AppWindow(
      navigatorKey: navigatorKey,
      theme: FluxThemeData.standard(
        extensions: [
          const AppRouteTransitions(
            builders: {
              TargetPlatform.android:
                  PredictiveBackCupertinoPageTransitionsBuilder(),
            },
          ),
        ],
      ),
      home: FluxScaffold(
        body: Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.of(context).push<void>(
              InteractionPageRoute<void>(
                builder: (_) => const FluxScaffold(body: Text('page B')),
              ),
            ),
            child: const Text('page A'),
          ),
        ),
      ),
    );
  }

  /// 使用应用统一入口打开底部弹框。
  Future<void> openSheet(WidgetTester tester, BuildContext context) async {
    showAppBottomSheet<void>(
      context: context,
      builder: (_) => const SizedBox(
        key: ValueKey('sheet-box'),
        width: double.infinity,
        height: 300,
        child: Center(child: Text('sheet 内容')),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// sheet 容积矩形 —— 用于检验底边锚定微缩（top 下沉、width 缩小、bottom 贴底）
  Rect sheetRect(WidgetTester tester) => tester.getRect(
    find.byKey(const ValueKey('sheet-box'), skipOffstage: false),
  );

  double sheetTop(WidgetTester tester) =>
      tester.getTopLeft(find.text('sheet 内容', skipOffstage: false)).dy;

  ModalRoute<dynamic> sheetRoute(WidgetTester tester) =>
      ModalRoute.of(tester.element(find.text('sheet 内容')))!;

  testWidgets('子页短拖归位、长拖切档、快速下甩关闭，保留根页和子页的滚动位置', (tester) async {
    final host = GlobalKey<NavigatorState>();
    final pages = InteractionSheetNavigator();
    await tester.pumpWidget(buildApp(host));
    showAppBottomSheet<void>(
      context: tester.element(find.text('page A')),
      isScrollControlled: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => FluxResizableSheet(
        title: '筛选',
        navigation: pages,
        builder: (_, _) => const SizedBox(height: 1200, child: Text('筛选草稿')),
      ),
    );
    await tester.pumpAndSettle();
    final sheet = find.byType(FluxSheetScaffold);
    final grip = find.byType(FluxSheetGrip);
    final preview = tester.getRect(sheet);
    await tester.tap(grip);
    await tester.pumpAndSettle();
    final full = tester.getRect(sheet);
    final root = Scrollable.of(tester.element(find.text('筛选草稿'))).position;
    root.jumpTo(120);
    await tester.pumpAndSettle();
    void showPage() => pages.push<void>(
      title: '标签',
      builder: (_) => ListView(
        children: const [SizedBox(height: 1200, child: Text('标签列表'))],
      ),
    );
    showPage();
    await tester.pumpAndSettle();
    final child = Scrollable.of(tester.element(find.text('标签列表'))).position;
    child.jumpTo(140);
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(grip));
    await drag.moveBy(const Offset(0, 52));
    await tester.pump();
    final pulled = tester.getTopLeft(sheet).dy;
    expect(pulled, greaterThan(full.top));
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(sheet).dy, inExclusiveRange(full.top, pulled));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), full);
    await tester.drag(grip, Offset(0, (preview.top - full.top) * .7));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), preview);
    expect(child.pixels, 140);
    await tester.tap(grip);
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), full);
    expect(child.pixels, 140);
    pages.back();
    await tester.pumpAndSettle();
    expect(root.pixels, 120);
    expect(tester.getRect(sheet), full);
    showPage();
    await tester.pumpAndSettle();
    for (var step = 0; step < 2; step++) {
      await tester.fling(grip, const Offset(0, 82), 1350);
      await tester.pumpAndSettle();
      if (step == 0) {
        expect(tester.getRect(sheet), preview);
        expect(find.text('标签列表'), findsOneWidget);
      }
    }
    expect(sheet, findsNothing);
    expect(find.text('page A'), findsOneWidget);
    expect(host.currentState!.canPop(), isFalse);
  });

  testWidgets('面板切页时标题分阶段交接，操作归属各自页面，共用拖柄保持原位', (tester) async {
    final host = GlobalKey<NavigatorState>();
    final pages = InteractionSheetNavigator();
    await tester.pumpWidget(buildApp(host));
    showAppBottomSheet<void>(
      context: tester.element(find.text('page A')),
      isScrollControlled: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => FluxResizableSheet(
        title: '筛选',
        actions: const [Text('重置')],
        initiallyExpanded: true,
        navigation: pages,
        builder: (_, _) => const Center(child: Text('筛选草稿')),
      ),
    );
    await tester.pumpAndSettle();
    final grip = find.byType(FluxSheetGrip);
    final origin = tester.getCenter(grip);
    final rootPage = ModalRoute.of(tester.element(find.text('筛选草稿')));
    final outer = ModalRoute.of(tester.element(grip));
    expect(rootPage, isNot(same(outer)));
    pages.push<void>(
      title: '标签',
      actions: const [Text('确定')],
      builder: (_) => const Center(child: Text('标签列表')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    void expectInFlight({bool predictive = false}) {
      expect(grip, findsOneWidget);
      expect(tester.getCenter(grip), origin);
      expect(find.byType(FluxSheetHeader), findsNWidgets(2));
      for (final (title, action, body) in [
        ('筛选', '重置', '筛选草稿'),
        ('标签', '确定', '标签列表'),
      ]) {
        final route = ModalRoute.of(tester.element(find.text(body)));
        expect(ModalRoute.of(tester.element(find.text(title))), same(route));
        expect(ModalRoute.of(tester.element(find.text(action))), same(route));
        expect(
          tester.getCenter(find.text(title)).dx,
          closeTo(tester.getCenter(find.text(body)).dx, .01),
        );
        final foreground = tester.widget<FadeTransition>(
          find.ancestor(
            of: find.text(title),
            matching: find.descendant(
              of: find.byType(FluxSheetHeader),
              matching: find.byType(FadeTransition),
            ),
          ),
        );
        // 主动切页时只让靠近终点的一侧清晰可见。预测卡片自己接管显隐。
        final remaining = tester.getCenter(find.text('标签列表')).dx - origin.dx;
        final closer =
            (title == '标签') ==
            (remaining <
                tester.getSize(find.byType(FluxSheetScaffold)).width / 2);
        expect(
          foreground.opacity.value,
          predictive
              ? equals(1.0)
              : closer
              ? greaterThan(.1)
              : lessThan(.1),
        );
      }
      // 预测返回将底页固定在原位，只有前景页跟手缩放和平移。
      expect(
        tester.getCenter(find.text('筛选')).dx,
        predictive ? closeTo(origin.dx, .01) : lessThan(origin.dx),
      );
      expect(tester.getCenter(find.text('标签')).dx, greaterThan(origin.dx));
    }

    expectInFlight();
    await tester.pumpAndSettle();
    expect(find.text('重置'), findsNothing);
    await send('startBackGesture', gestureArgs(0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(.4));
    await tester.pump();
    expectInFlight(predictive: true);
    await send('cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('确定').hitTestable(), findsOneWidget);
    expect(find.text('重置'), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byType(FluxSheetHeader),
        matching: find.byType(FluxIconButton),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expectInFlight();
    await tester.pumpAndSettle();
    expect(find.text('确定'), findsNothing);
    expect(find.text('重置').hitTestable(), findsOneWidget);
    await tester.tap(find.byType(FluxIconButton));
    await tester.pumpAndSettle();
    expect(find.byType(FluxBottomSheet), findsNothing);
    expect(host.currentState!.canPop(), isFalse);
  });

  testWidgets('面板内连续前进两级，预测返回只移除当前子页，回到根页后才关闭面板', (tester) async {
    final host = GlobalKey<NavigatorState>();
    final pages = InteractionSheetNavigator();
    await tester.pumpWidget(buildApp(host));
    showAppBottomSheet<void>(
      context: tester.element(find.text('page A')),
      isScrollControlled: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => FluxResizableSheet(
        title: '筛选',
        initiallyExpanded: true,
        navigation: pages,
        builder: (_, _) => const Text('筛选草稿'),
      ),
    );
    await tester.pumpAndSettle();
    final sheet = find.byType(FluxSheetScaffold);
    final bounds = tester.getRect(sheet);
    final outer = ModalRoute.of(tester.element(sheet))!;
    pages.push<void>(title: '分类', builder: (_) => const Text('分类列表'));
    await tester.pumpAndSettle();
    final result = pages.push<String>(
      title: '子分类',
      builder: (_) => const Text('子分类列表'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxBottomSheet, skipOffstage: false), findsOneWidget);
    expect(outer.popGestureEnabled, isFalse);
    final child = ModalRoute.of(tester.element(find.text('子分类列表')))!;
    for (final commit in [false, true]) {
      await send('startBackGesture', gestureArgs(0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(.6));
      await tester.pump();
      expect(child.navigator!.userGestureInProgress, isTrue);
      expect(host.currentState!.userGestureInProgress, isFalse);
      expect(tester.getRect(sheet), bounds);
      expect(outer.animation!.value, 1);
      await send(commit ? 'commitBackGesture' : 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text(commit ? '分类列表' : '子分类列表'), findsOneWidget);
      expect(tester.getRect(sheet), bounds);
    }
    expect(await result, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('筛选草稿'), findsOneWidget);
    expect(outer.popGestureEnabled, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text('page A'), findsOneWidget);
  });

  testWidgets('手势进度驱动 sheet 贴底锚定原生微缩，预演期遮罩稳态，commit 后关闭', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();
    await openSheet(tester, navigatorKey.currentContext!);

    final route = sheetRoute(tester);
    // 前提:sheet 不是 PageRoute,但必须满足认领条件
    expect(route, isNot(isA<PageRoute<dynamic>>()));
    expect(route, isA<PopupRoute<dynamic>>());
    expect(
      route.popGestureEnabled,
      isTrue,
      reason: 'popGestureEnabled 为 false ⇒ 探测器不会认领,功能不可能生效',
    );

    final Rect restRect = sheetRect(tester);

    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    expect(
      navigatorKey.currentState!.userGestureInProgress,
      isTrue,
      reason: 'sheet 未认领手势',
    );

    // 逐段喂进度:sheet 顶边单调下沉、宽度单调微缩、底边紧贴原底边、路由动画保持 1.0
    double prevTop = restRect.top;
    double prevWidth = restRect.width;
    for (final p in [0.2, 0.5, 0.8]) {
      await send('updateBackGestureProgress', gestureArgs(p));
      await tester.pump();
      final now = sheetRect(tester);
      expect(
        now.top,
        greaterThan(prevTop),
        reason: '进度 $p 应让 sheet 顶边单调微缩下沉(top $prevTop → ${now.top})',
      );
      expect(
        now.width,
        lessThan(prevWidth),
        reason: '进度 $p 应让 sheet 宽度单调微缩(width $prevWidth → ${now.width})',
      );
      expect(
        now.bottom,
        closeTo(restRect.bottom, 0.5),
        reason: '贴底锚定微缩期间底边应紧贴屏幕底部不脱离',
      );
      expect(
        route.animation!.value,
        1.0,
        reason: '预演期不改 route.animation，保持背景遮罩稳定',
      );
      prevTop = now.top;
      prevWidth = now.width;
    }

    await send('commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet 内容'), findsNothing);
    expect(find.text('page B'), findsOneWidget, reason: '只该关 sheet');
    expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('cancel:sheet 立刻释放手势并弹性复原，且回弹期间支持无缝重抓', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();
    await openSheet(tester, navigatorKey.currentContext!);

    final Rect restRect = sheetRect(tester);

    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.6));
    await tester.pump();
    expect(sheetRect(tester).width, lessThan(restRect.width));

    await send('cancelBackGesture');
    await tester.pump();
    expect(
      navigatorKey.currentState!.userGestureInProgress,
      isFalse,
      reason: 'cancel 后应立刻释放手势计数，允许用户在弹性回弹期直接交互',
    );
    await tester.pumpAndSettle();
    expect(sheetRect(tester).width, closeTo(restRect.width, 0.5));
    expect(sheetRect(tester).top, closeTo(restRect.top, 0.5));
    expect(find.text('sheet 内容'), findsOneWidget);

    // 二次拖拽后 cancel，回弹中途无缝重抓并 commit
    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.6));
    await tester.pump();
    await send('cancelBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.5));
    await tester.pump();
    expect(navigatorKey.currentState!.userGestureInProgress, isTrue);

    await send('commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet 内容'), findsNothing);
    expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('互斥性:sheet 在栈顶时,下层页面不得同时被关闭', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();

    final pageRoute = ModalRoute.of(tester.element(find.text('page B')))!;
    await openSheet(tester, navigatorKey.currentContext!);

    // binding 的 _handleStartBackGesture 会询问**所有** observer 并收集
    // 全部返回 true 的(不是先到先得),互斥全靠各自的 isCurrent 判据。
    expect(
      pageRoute.isCurrent,
      isFalse,
      reason: 'sheet 在栈顶时下层 route 必须 !isCurrent,否则会双认领',
    );

    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.5));
    await tester.pump();
    // 下层页面不该被手势平移(那是 Cupertino 转场的表现)
    expect(
      tester.getTopLeft(find.text('page B', skipOffstage: false)).dx,
      0.0,
      reason: '下层页面被同一手势驱动 = 双认领,一次手势关两层',
    );

    await send('commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet 内容'), findsNothing);
    expect(find.text('page B'), findsOneWidget, reason: '一次手势不能既关 sheet 又关页面');
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('commit 后 sheet 保持微缩顺势单调退场，不回跳', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();
    await openSheet(tester, navigatorKey.currentContext!);

    final route = sheetRoute(tester);
    final restWidth = sheetRect(tester).width;

    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.5));
    await tester.pump();
    final shrunkWidth = sheetRect(tester).width;
    expect(shrunkWidth, lessThan(restWidth));
    expect(route.animation!.value, 1.0);

    await send('commitBackGesture');
    await tester.pump();

    final samples = <double>[route.animation!.value];
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final v = route.animation?.value;
      if (v == null) break;
      samples.add(v);
      if (v == 0.0) break;
    }

    // 退场进度全程单调递减且保持微缩，不反弹回 1.0
    for (var i = 1; i < samples.length; i++) {
      expect(
        samples[i],
        lessThanOrEqualTo(samples[i - 1] + 0.001),
        reason: '第 $i 帧进度回升;序列=$samples',
      );
    }

    await tester.pumpAndSettle();
    expect(find.text('sheet 内容'), findsNothing);
    expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('三键返回键(isButtonEvent)不被当成手势认领', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();
    await openSheet(tester, navigatorKey.currentContext!);

    await send('startBackGesture', buttonArgs());
    await tester.pump();
    expect(
      navigatorKey.currentState!.userGestureInProgress,
      isFalse,
      reason: '按键事件被当成跟手手势 = 会出现无进度的假跟手',
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('PopScope 否决时手势不认领(表情面板开启等场景)', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();

    // 与 reply_sheet.dart 的 PopScope(canPop: !_showEmojiPanel) 同构:
    // 返回应先关内部面板,而不是关整个 sheet ⇒ 手势必须被否决
    showAppBottomSheet<void>(
      context: navigatorKey.currentContext!,
      builder: (_) => const PopScope(
        canPop: false,
        child: SizedBox(height: 300, child: Center(child: Text('sheet 内容'))),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      sheetRoute(tester).popGestureEnabled,
      isFalse,
      reason: 'PopScope(canPop:false) 必须否决跟手手势',
    );

    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    expect(
      navigatorKey.currentState!.userGestureInProgress,
      isFalse,
      reason: '被 PopScope 保护的 sheet 不该被跟手拖动',
    );
    expect(find.text('sheet 内容'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('手势中途出现退出保护时保留内容，恢复原位且只触发一次拦截', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final canPop = ValueNotifier(true);
    addTearDown(canPop.dispose);
    var blocked = 0;
    await tester.pumpWidget(buildApp(nav));
    showAppBottomSheet<void>(
      context: tester.element(find.text('page A')),
      builder: (_) => ValueListenableBuilder(
        valueListenable: canPop,
        builder: (_, allowed, child) => PopScope<void>(
          canPop: allowed,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) blocked++;
          },
          child: child!,
        ),
        child: const SizedBox(height: 300, child: Text('sheet 内容')),
      ),
    );
    await tester.pumpAndSettle();
    final top = sheetTop(tester);
    await send('startBackGesture', gestureArgs(0));
    await send('updateBackGestureProgress', gestureArgs(.7));
    await tester.pump();
    expect(sheetTop(tester), greaterThan(top));
    canPop.value = false;
    await tester.pump();
    await send('commitBackGesture');
    await tester.pumpAndSettle();
    expect(blocked, 1);
    expect(sheetTop(tester), top);
    expect(nav.currentState!.userGestureInProgress, isFalse);
    canPop.value = true;
    await tester.pump();
    await send('startBackGesture', gestureArgs(0));
    await send('commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet 内容'), findsNothing);
    expect(blocked, 1);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('非 Android 平台不挂探测器(零行为变化)', (tester) async {
    expect(
      wrapPredictiveBackForModalRoute(
        route: InteractionModalBottomSheetRoute<void>(
          builder: (_) => const SizedBox.shrink(),
          isScrollControlled: false,
        ),
        child: const SizedBox(key: Key('inner')),
      ),
      isA<SizedBox>(),
      reason: '非 Android 应原样返回 child,不包任何 widget',
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('统一入口接入预测返回，普通浮层不跟手', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();

    await openSheet(tester, navigatorKey.currentContext!);
    expect(sheetRoute(tester), isA<InteractionModalBottomSheetRoute>());
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    // 对照组用不挂预测返回的普通浮层，验证系统事件本身不会移动面板。
    navigatorKey.currentState!.push(
      RawDialogRoute<void>(
        pageBuilder: (_, _, _) => const Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(height: 300, child: Center(child: Text('sheet 内容'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bare = sheetRoute(tester);
    expect(bare, isA<RawDialogRoute<void>>());

    final double atRest = sheetTop(tester);
    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.5));
    await tester.pump();
    expect(sheetTop(tester), atRest, reason: '未安装探测器的对照浮层不应跟手');
    await send('cancelBackGesture');
    await tester.pumpAndSettle();
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('isDismissible=false 的底部弹框不得被预测式返回手势绕过', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(buildApp(navigatorKey));
    await tester.tap(find.text('page A'));
    await tester.pumpAndSettle();

    showAppBottomSheet<void>(
      context: navigatorKey.currentContext!,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => const SizedBox(
        height: 240,
        child: Center(child: Text('locked sheet')),
      ),
    );
    await tester.pumpAndSettle();

    final double atRest = tester
        .getTopLeft(find.text('locked sheet', skipOffstage: false))
        .dy;
    await send('startBackGesture', gestureArgs(0.0));
    await tester.pump();
    await send('updateBackGestureProgress', gestureArgs(0.5));
    await tester.pump();
    expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    expect(
      tester.getTopLeft(find.text('locked sheet', skipOffstage: false)).dy,
      atRest,
    );
    await send('cancelBackGesture');
    await tester.pumpAndSettle();
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}
