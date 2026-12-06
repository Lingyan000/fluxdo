import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:common_ui/common_ui.dart';

/// 底部弹框的 Android 原生 Material 3 预测式返回测试。
///
/// 底部弹框采用 M3 原生预测返回视觉模型：
/// - 预演期以屏幕底边中心为锚点微缩蓄力（`scaleX/scaleY`），保持 `route.animation`
///   为 `1.0`，背景暗幕与高斯模糊稳态不闪烁、不每帧重算；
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
    return MaterialApp(
      navigatorKey: navigatorKey,
      theme: ThemeData(
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android:
                PredictiveBackCupertinoPageTransitionsBuilder(),
          },
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('page B')),
              ),
            ),
            child: const Text('page A'),
          ),
        ),
      ),
    );
  }

  /// 打开一个走统一入口的底部弹框(即全 app 共用的
  /// `_BlurModalBottomSheetRoute`)。blur 关掉以免引入 BackdropFilter。
  Future<void> openSheet(WidgetTester tester, BuildContext context) async {
    showAppBottomSheet<void>(
      context: context,
      blur: false,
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
  Rect sheetRect(WidgetTester tester) =>
      tester.getRect(find.byKey(const ValueKey('sheet-box'), skipOffstage: false));

  double sheetTop(WidgetTester tester) =>
      tester.getTopLeft(find.text('sheet 内容', skipOffstage: false)).dy;

  ModalRoute<dynamic> sheetRoute(WidgetTester tester) =>
      ModalRoute.of(tester.element(find.text('sheet 内容')))!;

  testWidgets(
    '手势进度驱动 sheet 贴底锚定原生微缩，预演期遮罩稳态，commit 后关闭',
    (tester) async {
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
          reason: '预演期不改 route.animation，保持背景遮罩与高斯模糊稳态不闪烁',
        );
        prevTop = now.top;
        prevWidth = now.width;
      }

      await send('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('sheet 内容'), findsNothing);
      expect(find.text('page B'), findsOneWidget, reason: '只该关 sheet');
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'cancel:sheet 立刻释放手势并弹性复原，且回弹期间支持无缝重抓',
    (tester) async {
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
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '互斥性:sheet 在栈顶时,下层页面不得同时被关闭',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      final pageRoute =
          ModalRoute.of(tester.element(find.text('page B')))!;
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
      expect(
        find.text('page B'),
        findsOneWidget,
        reason: '一次手势不能既关 sheet 又关页面',
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'commit 后 sheet 保持微缩顺势单调退场，不回跳',
    (tester) async {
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
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '三键返回键(isButtonEvent)不被当成手势认领',
    (tester) async {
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
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'PopScope 否决时手势不认领(表情面板开启等场景)',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      // 与 reply_sheet.dart 的 PopScope(canPop: !_showEmojiPanel) 同构:
      // 返回应先关内部面板,而不是关整个 sheet ⇒ 手势必须被否决
      showAppBottomSheet<void>(
        context: navigatorKey.currentContext!,
        blur: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: SizedBox(
            height: 300,
            child: Center(child: Text('sheet 内容')),
          ),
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
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('非 Android 平台不挂探测器(零行为变化)', (tester) async {
    expect(
      wrapPredictiveBackForModalRoute(
        route: ModalBottomSheetRoute<void>(
          builder: (_) => const SizedBox.shrink(),
          isScrollControlled: false,
        ),
        child: const SizedBox(key: Key('inner')),
      ),
      isA<SizedBox>(),
      reason: '非 Android 应原样返回 child,不包任何 widget',
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets(
    '统一入口产出的 route 才带探测器(裸用官方 API 不带)',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      // 统一入口:_BlurModalBottomSheetRoute(私有类,按名字断言)
      await openSheet(tester, navigatorKey.currentContext!);
      expect(
        sheetRoute(tester).runtimeType.toString(),
        contains('BlurModalBottomSheetRoute'),
        reason:
            '统一入口应产出带探测器的 route。若这里变成 ModalBottomSheetRoute,'
            '说明调用点被改回裸用 showModalBottomSheet,预测返回会静默失效',
      );
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      // 裸用官方:没有探测器 —— 作为对照,证明上面那条断言有鉴别力
      showModalBottomSheet<void>(
        context: navigatorKey.currentContext!,
        builder: (_) => const SizedBox(
          height: 300,
          child: Center(child: Text('sheet 内容')),
        ),
      );
      await tester.pumpAndSettle();
      final bare = sheetRoute(tester);
      expect(bare.runtimeType.toString(), 'ModalBottomSheetRoute<void>');

      final double atRest = sheetTop(tester);
      await send('startBackGesture', gestureArgs(0.0));
      await tester.pump();
      await send('updateBackGestureProgress', gestureArgs(0.5));
      await tester.pump();
      expect(
        sheetTop(tester),
        atRest,
        reason: '裸用官方 API 的 sheet 无探测器,不该跟手 —— 对照组',
      );
      await send('cancelBackGesture');
      await tester.pumpAndSettle();
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'isDismissible=false 的底部弹框不得被预测式返回手势绕过',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(buildApp(navigatorKey));
      await tester.tap(find.text('page A'));
      await tester.pumpAndSettle();

      showAppBottomSheet<void>(
        context: navigatorKey.currentContext!,
        blur: false,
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
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
