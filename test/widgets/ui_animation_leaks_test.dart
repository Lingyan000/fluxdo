import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_message.dart';
import 'package:fluxdo/models/chat/chat_user.dart';
import 'package:fluxdo/models/read_later_item.dart';
import 'package:fluxdo/pages/chat/channel/chat_message_menu.dart';
import 'package:fluxdo/providers/read_later_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/floating_widget_mixin.dart';
import 'package:fluxdo/widgets/read_later/read_later_overlay.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CountingAnimationController extends AnimationController {
  _CountingAnimationController({required super.vsync, super.duration});

  final List<VoidCallback> _trackedListeners = [];
  final List<AnimationStatusListener> _trackedStatusListeners = [];

  int get listenerCount => _trackedListeners.length;
  int get statusListenerCount => _trackedStatusListeners.length;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _trackedListeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    _trackedListeners.remove(listener);
  }

  @override
  void addStatusListener(AnimationStatusListener listener) {
    super.addStatusListener(listener);
    _trackedStatusListeners.add(listener);
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    super.removeStatusListener(listener);
    _trackedStatusListeners.remove(listener);
  }
}

class _TestFloatingWidget extends StatefulWidget {
  const _TestFloatingWidget({super.key});

  @override
  State<_TestFloatingWidget> createState() => _TestFloatingWidgetState();
}

class _TestFloatingWidgetState extends State<_TestFloatingWidget>
    with TickerProviderStateMixin, FloatingWidgetMixin {
  @override
  void initState() {
    super.initState();
    initFloating();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    updateFloatingDependencies();
  }

  @override
  void dispose() {
    disposeFloating();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pos = floatingPosition();
    return Positioned(
      left: pos.left,
      right: pos.right,
      top: pos.top,
      child: GestureDetector(
        onPanStart: onFloatingPanStart,
        onPanUpdate: onFloatingPanUpdate,
        onPanEnd: onFloatingPanEnd,
        child: const SizedBox(width: 50, height: 50),
      ),
    );
  }
}

class _RecordingNavigatorObserver extends NavigatorObserver {
  TransitionRoute<dynamic>? lastPushedRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route is TransitionRoute<dynamic>) {
      lastPushedRoute = route;
    }
  }
}

void main() {
  group('L-P1-17 UI CurvedAnimation 泄漏回归', () {
    testWidgets('FloatingWidgetMixin 多次拖拽松手不累积 CurvedAnimation 且 dispose 释放干净', (
      tester,
    ) async {
      final createdCurves = <CurvedAnimation>[];
      final disposedCurves = <CurvedAnimation>{};

      void onAllocation(ObjectEvent event) {
        if (event is ObjectCreated && event.object is CurvedAnimation) {
          createdCurves.add(event.object as CurvedAnimation);
        } else if (event is ObjectDisposed && event.object is CurvedAnimation) {
          disposedCurves.add(event.object as CurvedAnimation);
        }
      }

      FlutterMemoryAllocations.instance.addListener(onAllocation);
      addTearDown(() => FlutterMemoryAllocations.instance.removeListener(onAllocation));

      final floatingKey = GlobalKey<_TestFloatingWidgetState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 800,
              child: Stack(
                children: [_TestFloatingWidget(key: floatingKey)],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final state = floatingKey.currentState!;
      final controller = state.floatingAnimController;
      List<CurvedAnimation> curvesForController() => createdCurves
          .where((c) => identical(c.parent, controller))
          .toList();

      expect(curvesForController(), hasLength(1));

      // 连续 10 次完整拖拽并吸附到边缘
      for (var i = 0; i < 10; i++) {
        state.onFloatingPanStart(DragStartDetails(globalPosition: const Offset(200, 300)));
        state.onFloatingPanUpdate(
          DragUpdateDetails(
            globalPosition: Offset(i.isEven ? 80 : 320, 320),
            delta: Offset(i.isEven ? -120 : 120, 20),
          ),
        );
        state.onFloatingPanEnd(DragEndDetails(velocity: Velocity.zero));
        await tester.pumpAndSettle();
        expect(state.floatingIsAdsorbed, isTrue);
      }

      // 穿插 5 次动画中途打断再松手
      for (var i = 0; i < 5; i++) {
        state.onFloatingPanStart(DragStartDetails(globalPosition: const Offset(200, 300)));
        state.onFloatingPanUpdate(
          DragUpdateDetails(
            globalPosition: const Offset(150, 350),
            delta: const Offset(-50, 50),
          ),
        );
        state.onFloatingPanEnd(DragEndDetails(velocity: Velocity.zero));
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pumpAndSettle();

      // 整个生命周期内始终复用单一 CurvedAnimation，不随拖拽次数增长
      final attached = curvesForController();
      expect(attached, hasLength(1));
      expect(disposedCurves.contains(attached.single), isFalse);

      // 卸载后彻底释放
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      expect(disposedCurves.contains(attached.single), isTrue);
      expect(attached.single.isDisposed, isTrue);
    });

    testWidgets('ReadLaterOverlay 多次 rebuild、切换 animation 与 dispose 不累积监听', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(readLaterProvider.notifier);
      for (var i = 1; i <= 4; i++) {
        notifier.add(
          ReadLaterItem(
            topicId: i,
            title: '测试话题 $i',
            scrollToPostNumber: i * 3,
            excerpt: '内容摘录 $i',
            addedAt: DateTime.now(),
          ),
        );
      }

      final controller1 = _CountingAnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 340),
      )..value = 1.0;
      final controller2 = _CountingAnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 340),
      )..value = 1.0;
      addTearDown(controller1.dispose);
      addTearDown(controller2.dispose);

      final rebuildTick = ValueNotifier<int>(0);
      final activeController = ValueNotifier<Animation<double>>(controller1);
      addTearDown(rebuildTick.dispose);
      addTearDown(activeController.dispose);

      final createdCurves = <CurvedAnimation>[];
      final disposedCurves = <CurvedAnimation>{};

      void onAllocation(ObjectEvent event) {
        if (event is ObjectCreated && event.object is CurvedAnimation) {
          createdCurves.add(event.object as CurvedAnimation);
        } else if (event is ObjectDisposed && event.object is CurvedAnimation) {
          disposedCurves.add(event.object as CurvedAnimation);
        }
      }

      FlutterMemoryAllocations.instance.addListener(onAllocation);
      addTearDown(() => FlutterMemoryAllocations.instance.removeListener(onAllocation));

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              home: ValueListenableBuilder<Animation<double>>(
                valueListenable: activeController,
                builder: (context, anim, _) {
                  return ValueListenableBuilder<int>(
                    valueListenable: rebuildTick,
                    builder: (context, _, _) {
                      return ReadLaterOverlay(animation: anim);
                    },
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final baselineStatusListeners = controller1.statusListenerCount;
      final baselineCreated = createdCurves
          .where((c) => identical(c.parent, controller1))
          .length;
      expect(baselineStatusListeners, greaterThan(0));
      expect(baselineCreated, equals(baselineStatusListeners));

      // 连续触发 10 次 rebuild，不应新增任何 CurvedAnimation 或 statusListener
      for (var i = 0; i < 10; i++) {
        rebuildTick.value++;
        await tester.pump();
      }
      expect(controller1.statusListenerCount, equals(baselineStatusListeners));
      expect(
        createdCurves.where((c) => identical(c.parent, controller1)).length,
        equals(baselineCreated),
      );

      // 切换 animation（didUpdateWidget）：旧 controller 的所有 CurvedAnimation 与监听应全部清理
      activeController.value = controller2;
      await tester.pumpAndSettle();

      expect(controller1.statusListenerCount, isZero);
      for (final curve in createdCurves.where((c) => identical(c.parent, controller1))) {
        expect(disposedCurves.contains(curve), isTrue);
        expect(curve.isDisposed, isTrue);
      }
      expect(controller2.statusListenerCount, equals(baselineStatusListeners));

      // 卸载组件（dispose）：新 controller 的所有 CurvedAnimation 与监听应全部清理
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      expect(controller2.statusListenerCount, isZero);
      for (final curve in createdCurves.where((c) => identical(c.parent, controller2))) {
        expect(disposedCurves.contains(curve), isTrue);
        expect(curve.isDisposed, isTrue);
      }
    });

    testWidgets('ChatMessageMenu 长按浮层多次 rebuild 不累积 CurvedAnimation 且关闭后全部释放', (
      tester,
    ) async {
      final topPadding = ValueNotifier<double>(24.0);
      addTearDown(topPadding.dispose);

      final observer = _RecordingNavigatorObserver();
      late BuildContext pageContext;

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            navigatorObservers: [observer],
            builder: (context, child) {
              return ValueListenableBuilder<double>(
                valueListenable: topPadding,
                builder: (context, padTop, _) {
                  final media = MediaQuery.of(context);
                  return MediaQuery(
                    data: media.copyWith(
                      padding: media.padding.copyWith(top: padTop),
                    ),
                    child: child!,
                  );
                },
              );
            },
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  pageContext = context;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final createdCurves = <CurvedAnimation>[];
      final disposedCurves = <CurvedAnimation>{};

      void onAllocation(ObjectEvent event) {
        if (event is ObjectCreated && event.object is CurvedAnimation) {
          createdCurves.add(event.object as CurvedAnimation);
        } else if (event is ObjectDisposed && event.object is CurvedAnimation) {
          disposedCurves.add(event.object as CurvedAnimation);
        }
      }

      FlutterMemoryAllocations.instance.addListener(onAllocation);
      addTearDown(() => FlutterMemoryAllocations.instance.removeListener(onAllocation));

      var bubbleBuildCount = 0;
      final message = ChatMessage(
        id: 100,
        channelId: 1,
        message: 'hello',
        cooked: '<p>hello</p>',
        user: const ChatUser(id: 1, username: 'alice', name: 'Alice'),
      );
      const caps = ChatMessageCaps(
        canReply: true,
        canEdit: true,
        canFlag: false,
        canDelete: true,
        canRestore: false,
      );

      final overlayFuture = showChatMessageActionsOverlay(
        context: pageContext,
        bubbleRect: const Rect.fromLTWH(24, 240, 220, 48),
        bubbleBuilder: (_) {
          bubbleBuildCount++;
          return const SizedBox(width: 220, height: 48, child: Text('hello'));
        },
        message: message,
        caps: caps,
        quickReactions: const [],
      );
      await tester.pumpAndSettle();

      final routeAnimation = observer.lastPushedRoute?.animation;
      expect(routeAnimation, isNotNull);

      List<CurvedAnimation> curvesOnRoute() => createdCurves
          .where((c) => identical(c.parent, routeAnimation))
          .toList();

      final baselineCurveCount = curvesOnRoute().length;
      final baselineBuildCount = bubbleBuildCount;
      expect(baselineCurveCount, greaterThanOrEqualTo(5));

      // 连续修改 MediaQuery 触发 _MessageActionsOverlay 多次 rebuild
      for (var i = 1; i <= 10; i++) {
        topPadding.value = 24.0 + i;
        await tester.pump();
      }

      // 确认浮层确实重建了 10 次，但路由动画上的 CurvedAnimation 零新增
      expect(bubbleBuildCount, equals(baselineBuildCount + 10));
      expect(curvesOnRoute().length, equals(baselineCurveCount));

      // 关闭浮层后所有挂载在路由动画上的 CurvedAnimation 均被释放
      Navigator.of(pageContext, rootNavigator: true).pop();
      await tester.pumpAndSettle();
      await overlayFuture;

      for (final curve in curvesOnRoute()) {
        expect(disposedCurves.contains(curve), isTrue);
        expect(curve.isDisposed, isTrue);
      }
    });
  });
}
