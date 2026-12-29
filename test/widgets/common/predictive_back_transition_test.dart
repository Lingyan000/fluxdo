import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:common_ui/common_ui.dart';
import 'package:fluxdo/widgets/common/fullscreen_swipe_back.dart';

/// 方案 A 的核心保证:**同一页面在任何返回路径下动画一致**。
///
/// 官方实现按「系统这次有没有发 startBackGesture」在 shared-element
/// 预览与 FadeForwards 之间二选一,导致同一页面时而缩放退出、时而滑动
/// 退出(三键返回键、被判成点击的快扫、注册态不对时系统只发 popRoute)。
/// 本文件断言:预测返回手势 / 程序化 pop 两条路径落到同一套 Cupertino
/// 转场,且手势进度确实驱动路由动画。
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> send(String method, [Map<String, Object?>? args]) {
    return binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  Map<String, Object?> gestureArgs(
    double progress, {
    int swipeEdge = 0,
    double touchX = 10,
    double touchY = 300,
  }) => {
    'touchOffset': <double>[touchX, touchY],
    'progress': progress,
    'swipeEdge': swipeEdge,
  };

  Widget buildApp(GlobalKey<NavigatorState> navigatorKey) {
    return AppWindow(
      navigatorKey: navigatorKey,
      theme: FluxThemeData.standard(
        extensions: [const AppRouteTransitions(
          builders: {
            TargetPlatform.android:
                PredictiveBackCupertinoPageTransitionsBuilder(),
          },
        )],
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

  /// 退场中途 page B 的横向位移(Cupertino 平移的观测量)
  double bOffsetX(WidgetTester tester) =>
      tester.getTopLeft(find.text('page B', skipOffstage: false)).dx;

  testWidgets(
    '预测返回手势与程序化 pop 走同一套 Cupertino 转场(单分支一致)',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();

      // —— 路径 1:系统预测返回手势 ——
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      // 手势进度必须驱动路由动画 → 页面已右移(Cupertino 跟手)
      expect(bOffsetX(tester), greaterThan(0.0),
          reason: '手势期应由 Cupertino 平移跟手,而非缩放预览');
      // 且不存在 shared-element 预览(方案 A 已整段删除)
      expect(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString().contains('SharedElement'),
        ),
        findsNothing,
      );
      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('page A'), findsOneWidget);

      // —— 路径 2:程序化 pop(等价于按钮/三键返回) ——
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(bOffsetX(tester), greaterThan(0.0), reason: '程序化 pop 同为平移');

      await tester.pumpAndSettle();
      expect(find.text('page A'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'cancel 后页面回到原位,手势态归零',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.4));
      await tester.pump();
      expect(bOffsetX(tester), greaterThan(0.0));
      expect(
        find.byKey(const ValueKey('predictive-back-page-scrim')),
        findsOneWidget,
        reason: '拖动预演期应展示页面级原生暗幕遮罩',
      );

      await send('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(bOffsetX(tester), 0.0, reason: 'cancel 应回弹到原位');
      expect(
        find.byKey(const ValueKey('predictive-back-page-scrim')),
        findsNothing,
        reason: 'cancel 结束后暗幕应归零移除',
      );
      expect(find.text('page B'), findsOneWidget);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '手势中途锁屏:代打 cancel 归零手势态,回前台后仍可认领(差异点 4)',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.4));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);

      // 系统不为被打断的手势补发 commit/cancel
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(navigatorKey.currentState!.userGestureInProgress, isFalse,
          reason: '代打 cancel 应把计数归零,否则预测返回永久失效');
      expect(find.text('page B'), findsOneWidget);

      // 回前台后的新手势必须仍能认领
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('page A'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '陈旧 cancel(原生 onStop 无条件广播)不得毒化手势计数(差异点 5)',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      // 一轮以 cancel 收尾:认领者与 route 都还活着
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.3));
      await tester.pump();
      await send('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);

      // 锁屏:原生 onStop 无条件再广播一次 cancel,打到陈旧认领者
      await send('cancelBackGesture');
      await tester.pump();

      // 计数不得下溢:新手势仍能认领并 commit
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue,
          reason: '陈旧 cancel 若打成负计数,此处将无人认领');
      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('page A'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'commit 后退场进度单调递减,不回跳到 1.0(差异点 7:无重播)',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      final route =
          ModalRoute.of(tester.element(find.text('page B')))!
              as PageRoute<dynamic>;

      // 拖到 0.4:退场进度 = 1 - 0.4 = 0.6
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.4));
      await tester.pump();
      final double atRelease = route.animation!.value;
      expect(atRelease, closeTo(0.6, 0.01), reason: '手势进度应驱动路由动画');

      // commit:框架实现会在此把进度硬拽回 1.0 再重走(重播)
      await send('commitBackGesture');
      await tester.pump();

      // 逐帧采样整段退场
      final samples = <double>[route.animation!.value];
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final v = route.animation?.value;
        if (v == null) break;
        samples.add(v);
        if (v == 0.0) break;
      }

      // 关键断言 1:没有任何一帧高于松手进度(重播必产生 ~1.0 的帧)
      final double peak = samples.reduce((a, b) => a > b ? a : b);
      expect(
        peak,
        lessThanOrEqualTo(atRelease + 0.01),
        reason: '出现高于松手进度的帧 = 被拽回 1.0 重播;序列=$samples',
      );

      // 关键断言 2:全程单调不增
      for (var i = 1; i < samples.length; i++) {
        expect(
          samples[i],
          lessThanOrEqualTo(samples[i - 1] + 0.001),
          reason: '第 $i 帧进度回升 = 重播;序列=$samples',
        );
      }

      await tester.pumpAndSettle();
      expect(find.text('page A'), findsOneWidget);
      expect(find.text('page B'), findsNothing);
      // 手势计数必须归零(自管 didStopUserGesture 的正确性)
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '左右缘微缩圆角卡片方向顺手、支持上下跟手、下层静态铺满无黑边',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android:
                    PredictiveBackCupertinoPageTransitionsBuilder(),
              },
            )],
          ),
          home: FluxScaffold(
            body: Builder(
              builder: (context) => Container(
                key: const ValueKey('page-a-root'),
                color: FluxSwatches.green,
                alignment: Alignment.center,
                child: FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => Navigator.of(context).push<void>(
                    InteractionPageRoute<void>(
                      builder: (_) => const FluxScaffold(
                        body: SizedBox.expand(
                          key: ValueKey('page-b-root'),
                          child: Center(child: Text('page B')),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('page A'),
                ),
              ),
            ),
          ),
        ),
      );

      // —— 右缘左滑：微缩、中心左移、上下跟手、松手向左滑出 ——
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();
      final restRect = tester.getRect(find.byKey(const ValueKey('page-b-root')));

      await send('startBackGesture', gestureArgs(0.0, swipeEdge: 1, touchX: 790, touchY: 300));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.6, swipeEdge: 1, touchX: 600, touchY: 420));
      await tester.pump();

      final draggedRect = tester.getRect(find.byKey(const ValueKey('page-b-root')));
      expect(draggedRect.width, lessThan(restRect.width), reason: '拖动期应有微缩');
      expect(draggedRect.center.dx, lessThan(restRect.center.dx), reason: '右缘左滑应向左偏移');
      expect(draggedRect.center.dy, greaterThan(restRect.center.dy), reason: '手指向下移动卡片应向下跟随');

      // 下层页应静态居中铺满（未按 Cupertino 向左偏 -1/3）
      final underRect = tester.getRect(find.byKey(const ValueKey('page-a-root')));
      expect(underRect.left, closeTo(0.0, 0.5), reason: '下层页不能左偏导致右缘露黑边');

      // 卡片背后应铺全屏原生暗幕遮罩，且透明度显著可见
      final scrimFinder = find.byKey(const ValueKey('predictive-back-page-scrim'));
      expect(scrimFinder, findsOneWidget);
      final previewScrimAlpha =
          tester.widget<ColoredBox>(scrimFinder).color.a;
      expect(previewScrimAlpha, greaterThan(0.15), reason: '预演期原生暗幕应清晰压暗下层');

      // 手指向上移动，卡片随之上移
      await send('updateBackGestureProgress', gestureArgs(0.6, swipeEdge: 1, touchX: 600, touchY: 160));
      await tester.pump();
      final upRect = tester.getRect(find.byKey(const ValueKey('page-b-root')));
      expect(upRect.center.dy, lessThan(restRect.center.dy), reason: '手指向上移动卡片应向上跟随');

      // commit 后无论左缘还是右缘起手，均统一向逻辑右侧滑出（从左向右掀开下层），暗幕同步淡出
      await send('commitBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final exitingRect = tester.getRect(find.byKey(const ValueKey('page-b-root')));
      expect(exitingRect.center.dx, greaterThan(upRect.center.dx), reason: '右缘 commit 应统一向逻辑右侧滑出消失');
      if (scrimFinder.evaluate().isNotEmpty) {
        expect(
          tester.widget<ColoredBox>(scrimFinder).color.a,
          lessThan(previewScrimAlpha),
          reason: 'commit 退场期暗幕应随卡片滑出淡出点亮下层',
        );
      }

      await tester.pumpAndSettle();
      expect(scrimFinder, findsNothing);
      expect(find.text('page A'), findsOneWidget);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);

      // —— 左缘右滑：微缩、中心右移、松手向右滑出 ——
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();
      await send('startBackGesture', gestureArgs(0.0, swipeEdge: 0, touchX: 10, touchY: 300));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.5, swipeEdge: 0, touchX: 180, touchY: 300));
      await tester.pump();
      final leftDragRect = tester.getRect(find.byKey(const ValueKey('page-b-root')));
      expect(leftDragRect.center.dx, greaterThan(restRect.center.dx), reason: '左缘右滑应向右偏移');

      await send('commitBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final leftExitRect = tester.getRect(find.byKey(const ValueKey('page-b-root')));
      expect(leftExitRect.center.dx, greaterThan(leftDragRect.center.dx), reason: '左缘 commit 应继续向右滑出');
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'cancel 回弹动画期间再次边缘侧滑可无缝重抓，手势计数不泄漏',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      await send('cancelBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));

      // 回弹中途立即重抓
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.4));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);

      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('page A'), findsOneWidget);
      expect(find.text('page B'), findsNothing);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '嵌套 Navigator 预测返回仅 pop 内层子页；内层 PopScope 拦截时外层不得越级抢占',
    (tester) async {
      final rootNav = GlobalKey<NavigatorState>();
      final innerNav = GlobalKey<NavigatorState>();
      final innerCanPop = ValueNotifier<bool>(true);
      addTearDown(innerCanPop.dispose);

      await tester.pumpWidget(
        AppWindow(
          navigatorKey: rootNav,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android:
                    PredictiveBackCupertinoPageTransitionsBuilder(),
              },
            )],
          ),
          home: FluxScaffold(
            body: Builder(
              builder: (context) => FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(context).push<void>(
                  InteractionPageRoute<void>(
                    builder: (_) => FluxScaffold(
                      body: Navigator(
                        key: innerNav,
                        onGenerateRoute: (_) => InteractionPageRoute<void>(
                          builder: (_) => const Text('inner root'),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('open host'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open host'));
      await tester.pumpAndSettle();
      innerNav.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => ValueListenableBuilder<bool>(
            valueListenable: innerCanPop,
            builder: (_, allowed, _) => PopScope(
              canPop: allowed,
              child: const FluxScaffold(body: Text('inner detail')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 场景 1：内层 PopScope 拦截时，外层宿主路由不得抢占手势
      innerCanPop.value = false;
      await tester.pump();
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      expect(rootNav.currentState!.userGestureInProgress, isFalse);
      expect(innerNav.currentState!.userGestureInProgress, isFalse);
      await send('cancelBackGesture');
      await tester.pumpAndSettle();

      // 场景 2：内层允许返回时，仅内层认领并 pop，外层宿主保留
      innerCanPop.value = true;
      await tester.pump();
      await send('startBackGesture', gestureArgs(0.0));
      await send('updateBackGestureProgress', gestureArgs(0.4));
      await tester.pump();
      expect(innerNav.currentState!.userGestureInProgress, isTrue);
      expect(rootNav.currentState!.userGestureInProgress, isFalse);

      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('inner detail'), findsNothing);
      expect(find.text('inner root'), findsOneWidget);
      expect(innerNav.currentState!.userGestureInProgress, isFalse);
      expect(rootNav.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '系统预测返回与全屏侧滑返回严格互斥',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android: FullscreenSwipeBackTransitionsBuilder(
                  PredictiveBackCupertinoPageTransitionsBuilder(),
                ),
              },
            )],
          ),
          home: FluxScaffold(
            body: Builder(
              builder: (context) => FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(context).push<void>(
                  InteractionPageRoute<void>(
                    builder: (_) => const FluxScaffold(
                      body: SizedBox.expand(child: Text('page B')),
                    ),
                  ),
                ),
                child: const Text('page A'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      // 本地全屏侧滑进行中，系统预测返回不得抢占
      final drag = await tester.startGesture(const Offset(200, 300));
      await drag.moveBy(const Offset(60, 0));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);

      await send('startBackGesture', gestureArgs(0.0));
      await send('updateBackGestureProgress', gestureArgs(0.6));
      await tester.pump();
      await send('cancelBackGesture');
      await tester.pump();

      await drag.up();
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'InteractionPageRouteBuilder 与 showInteractionDialog 自动支持预测返回且尊重 barrierDismissible',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          home: const FluxScaffold(body: Text('home')),
        ),
      );

      // InteractionPageRouteBuilder 默认自动挂接探测器
      navigatorKey.currentState!.push(
        InteractionPageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const FluxScaffold(body: Text('custom page')),
          transitionsBuilder: (_, animation, _, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
      await tester.pumpAndSettle();

      await send('startBackGesture', gestureArgs(0.0));
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('custom page'), findsNothing);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);

      // barrierDismissible=false 的弹窗不得被预测返回拖走
      showInteractionDialog<void>(
        context: navigatorKey.currentContext!,
        barrierDismissible: false,
        builder: (_) => const FluxAlertDialog(content: Text('locked dialog')),
      );
      await tester.pumpAndSettle();
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      // barrierDismissible=true 的弹窗采用 M3 原生居中微缩 + 顺指轻位移，且预演期遮罩稳态
      showInteractionDialog<void>(
        context: navigatorKey.currentContext!,
        barrierDismissible: true,
        builder: (_) => const FluxAlertDialog(
          key: ValueKey('normal-dialog'),
          content: Text('normal dialog'),
        ),
      );
      await tester.pumpAndSettle();
      final dialogRoute =
          ModalRoute.of(tester.element(find.text('normal dialog')))!;
      final dialogRestRect =
          tester.getRect(find.byKey(const ValueKey('normal-dialog')));

      await send('startBackGesture', gestureArgs(0.0, swipeEdge: 0, touchX: 10, touchY: 300));
      await send('updateBackGestureProgress', gestureArgs(0.5, swipeEdge: 0, touchX: 120, touchY: 360));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
      expect(
        dialogRoute.animation!.value,
        1.0,
        reason: '弹窗预演期不改 route.animation，保持背景遮罩稳定',
      );
      final dialogDragRect =
          tester.getRect(find.byKey(const ValueKey('normal-dialog')));
      expect(dialogDragRect.width, lessThan(dialogRestRect.width), reason: '弹窗预演期应微缩');
      expect(
        dialogDragRect.center.dx,
        greaterThan(dialogRestRect.center.dx),
        reason: '左缘右滑弹窗应顺指向右轻位移',
      );

      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('normal dialog'), findsNothing);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '下层为 InteractionPageRouteBuilder（如搜索页）时预测返回不被 delegatedTransition 左推露黑边',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android:
                    PredictiveBackCupertinoPageTransitionsBuilder(),
              },
            )],
          ),
          home: const FluxScaffold(body: Text('home')),
        ),
      );

      // 模拟搜索页：InteractionPageRouteBuilder(fade)，delegatedTransition 为 null
      navigatorKey.currentState!.push(
        InteractionPageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('search-page-root'),
              child: Text('search page'),
            ),
          ),
          transitionsBuilder: (_, animation, _, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
      await tester.pumpAndSettle();
      final fullWidth =
          tester.getRect(find.byKey(const ValueKey('search-page-root'))).width;

      // 从搜索页打开帖子详情页：InteractionPageRoute（会向搜索页委派 delegatedTransition）
      navigatorKey.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('detail-page-root'),
              child: Text('detail page'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 触发右缘左滑预测返回：下层搜索页必须保持全屏静止（left == 0, right == fullWidth）
      await send('startBackGesture', gestureArgs(0.0, swipeEdge: 1, touchX: 790, touchY: 300));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.35, swipeEdge: 1, touchX: 600, touchY: 300));
      await tester.pump();

      final underDragRect =
          tester.getRect(find.byKey(const ValueKey('search-page-root')));
      expect(underDragRect.left, closeTo(0.0, 0.5), reason: '预测返回拖动期搜索页不得左移');
      expect(
        underDragRect.right,
        closeTo(fullWidth, 0.5),
        reason: '预测返回拖动期搜索页右缘不得露黑边',
      );

      // commit 滑出中途同样不得左移露黑边
      await send('commitBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final underCommitRect =
          tester.getRect(find.byKey(const ValueKey('search-page-root')));
      expect(underCommitRect.left, closeTo(0.0, 0.5), reason: 'commit 滑出期搜索页不得左移');
      expect(underCommitRect.right, closeTo(fullWidth, 0.5));

      await tester.pumpAndSettle();
      expect(find.text('search page'), findsOneWidget);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);

      // 对照验证：常规按钮 pop 仍走 Cupertino 委派联动左移退让
      navigatorKey.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(body: Text('detail page 2')),
        ),
      );
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final underNormalPopRect =
          tester.getRect(find.byKey(const ValueKey('search-page-root')));
      expect(
        underNormalPopRect.left,
        lessThan(-5.0),
        reason: '常规非预测返回 pop 应保留 Cupertino 委派联动位移',
      );
      await tester.pumpAndSettle();
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '下层为 InteractionPageRouteBuilder 时全屏右滑返回走线性联动，松手 pop 无跳变',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android: FullscreenSwipeBackTransitionsBuilder(
                  PredictiveBackCupertinoPageTransitionsBuilder(),
                ),
              },
            )],
          ),
          home: const FluxScaffold(body: Text('home')),
        ),
      );

      navigatorKey.currentState!.push(
        InteractionPageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('search-page-root'),
              child: Text('search page'),
            ),
          ),
          transitionsBuilder: (_, animation, _, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
      await tester.pumpAndSettle();
      final fullWidth =
          tester.getRect(find.byKey(const ValueKey('search-page-root'))).width;

      navigatorKey.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('detail-page-root'),
              child: Text('detail page'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final detailRoute =
          ModalRoute.of(tester.element(find.text('detail page')))!;

      // 全屏右滑拖到接近 50% 屏宽（模拟截图 16476.jpg 场景）
      final drag = await tester.startGesture(const Offset(100, 300));
      await drag.moveBy(const Offset(30, 0));
      await tester.pump();
      await drag.moveBy(Offset(fullWidth * 0.45, 0));
      await tester.pump();

      final animAtDrag = detailRoute.animation!.value;
      final expectedLeft = -fullWidth / 3.0 * animAtDrag;
      final actualDragLeft =
          tester.getRect(find.byKey(const ValueKey('search-page-root'))).left;
      expect(
        actualDragLeft,
        closeTo(expectedLeft, 4.0),
        reason: '全屏右滑拖动期底层搜索页应走线性 -1/3*t（而非非线性死卡在 -30%）',
      );

      // 稍微再多拖过半屏后松手触发 pop：首帧不得因曲线切换向反方向巨幅瞬移
      await drag.moveBy(Offset(fullWidth * 0.12, 0));
      await tester.pump();
      final beforeReleaseLeft =
          tester.getRect(find.byKey(const ValueKey('search-page-root'))).left;
      await drag.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final afterReleaseLeft =
          tester.getRect(find.byKey(const ValueKey('search-page-root'))).left;
      expect(
        (afterReleaseLeft - beforeReleaseLeft).abs(),
        lessThan(fullWidth * 0.08),
        reason: '松手 pop 首帧底层搜索页应平滑衔接，不得出现曲线突变跳帧',
      );

      await tester.pumpAndSettle();
      expect(find.text('search page'), findsOneWidget);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'PredictiveBackMode.off 关闭应用内预测式返回预演，松手后直接常规返回',
    (tester) async {
      addTearDown(() => PredictiveBackCoordinator.instance.enabled = true);
      PredictiveBackCoordinator.instance.enabled = false;

      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android:
                    PredictiveBackCupertinoPageTransitionsBuilder(
                      predictiveBackMode: PredictiveBackMode.off,
                    ),
              },
            )],
          ),
          home: const FluxScaffold(body: Text('home')),
        ),
      );
      navigatorKey.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('detail-off'),
              child: Text('detail'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final restRect = tester.getRect(find.byKey(const ValueKey('detail-off')));

      await send('startBackGesture', gestureArgs(0.0));
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
      expect(
        find.byKey(const ValueKey('predictive-back-page-scrim')),
        findsNothing,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('detail-off'))),
        restRect,
        reason: '关闭预测返回后拖动期页面不得微缩或位移',
      );

      // 松手 commit 后由框架兜底常规 pop 返回上一页
      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(find.text('detail'), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'PredictiveBackMode.followTransition 直接 1:1 线性跟手驱动当前所选转场风格',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android:
                    PredictiveBackCupertinoPageTransitionsBuilder(
                      style: PageTransitionStyle.coverSlide,
                      predictiveBackMode: PredictiveBackMode.followTransition,
                    ),
              },
            )],
          ),
          home: const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('cover-home'),
              child: Text('home'),
            ),
          ),
        ),
      );
      navigatorKey.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('cover-detail'),
              child: Text('detail'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final fullWidth =
          tester.getRect(find.byKey(const ValueKey('cover-detail'))).width;

      await send('startBackGesture', gestureArgs(0.0));
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
      expect(
        find.byKey(const ValueKey('predictive-back-page-scrim')),
        findsNothing,
        reason: '跟随转场模式不走原生圆角卡片壳',
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('cover-detail'))).left,
        closeTo(fullWidth * 0.5, 4.0),
        reason: 'progress=0.5 应严格 1:1 线性右移半屏',
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('cover-home'))).left,
        closeTo(0.0, 0.5),
        reason: 'coverSlide 模式下层页面保持完全静止',
      );

      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('detail'), findsNothing);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '5 档 PageTransitionStyle（含景深/静止覆盖/缩放淡入/无动画）均在全屏侧滑时 1:1 跟手',
    (tester) async {
      for (final style in [
        PageTransitionStyle.depthCard,
        PageTransitionStyle.coverSlide,
        PageTransitionStyle.zoomFade,
        PageTransitionStyle.none,
      ]) {
        final navigatorKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          AppWindow(
            key: ValueKey(style),
            navigatorKey: navigatorKey,
            theme: FluxThemeData.standard(
              extensions: [AppRouteTransitions(
                builders: {
                  TargetPlatform.android: FullscreenSwipeBackTransitionsBuilder(
                    PredictiveBackCupertinoPageTransitionsBuilder(style: style),
                  ),
                },
              )],
            ),
            home: const FluxScaffold(
              body: SizedBox.expand(
                key: ValueKey('style-home'),
                child: Text('home'),
              ),
            ),
          ),
        );

        navigatorKey.currentState!.push(
          InteractionPageRoute<void>(
            builder: (_) => const FluxScaffold(
              body: SizedBox.expand(
                key: ValueKey('style-detail'),
                child: Text('detail'),
              ),
            ),
          ),
        );
        if (style == PageTransitionStyle.none) {
          // 无动画模式点击后首帧即完成就位
          await tester.pump();
          await tester.pump();
        } else {
          await tester.pumpAndSettle();
        }

        final restRect =
            tester.getRect(find.byKey(const ValueKey('style-detail')));
        final drag = await tester.startGesture(const Offset(100, 300));
        await drag.moveBy(const Offset(30, 0));
        await tester.pump();
        await drag.moveBy(Offset(restRect.width * 0.4, 0));
        await tester.pump();

        final draggedRect =
            tester.getRect(find.byKey(const ValueKey('style-detail')));
        if (style == PageTransitionStyle.zoomFade) {
          expect(
            draggedRect.width,
            lessThan(restRect.width),
            reason: 'zoomFade 全屏右滑拖动期应线性微缩跟手',
          );
        } else {
          expect(
            draggedRect.left,
            greaterThan(restRect.width * 0.3),
            reason: '$style 全屏右滑拖动期应 1:1 线性跟手平移',
          );
        }

        await drag.moveBy(Offset(restRect.width * 0.25, 0));
        await drag.up();
        await tester.pumpAndSettle();
        expect(find.text('detail'), findsNothing, reason: '$style 松手后应完成返回');
        expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
      }
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'ModalComposerPageRoute 原地轻缩放浮现、下层静止零横推且支持预测返回跟手微缩',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            extensions: [const AppRouteTransitions(
              builders: {
                TargetPlatform.android:
                    PredictiveBackCupertinoPageTransitionsBuilder(),
              },
            )],
          ),
          home: const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('composer-home'),
              child: Text('home'),
            ),
          ),
        ),
      );

      navigatorKey.currentState!.push(
        ModalComposerPageRoute<void>(
          builder: (_) => const FluxScaffold(
            body: SizedBox.expand(
              key: ValueKey('composer-page'),
              child: Text('composer'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      // 入场中途：下层首页保持静止不横推，编辑页居中轻缩放展开
      expect(
        tester.getRect(find.byKey(const ValueKey('composer-home'))).left,
        closeTo(0.0, 0.5),
      );
      await tester.pumpAndSettle();
      final restRect =
          tester.getRect(find.byKey(const ValueKey('composer-page')));

      // 预测返回手势期间 1:1 线性跟手微缩，下层静止
      await send('startBackGesture', gestureArgs(0.0));
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      final shrunkRect =
          tester.getRect(find.byKey(const ValueKey('composer-page')));
      expect(shrunkRect.width, lessThan(restRect.width));
      expect(
        tester.getRect(find.byKey(const ValueKey('composer-home'))).left,
        closeTo(0.0, 0.5),
      );

      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('composer'), findsNothing);
      expect(find.text('home'), findsOneWidget);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
