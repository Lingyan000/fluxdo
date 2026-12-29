import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import 'flux_scrollbar.dart';
import 'route_interaction.dart';

/// 与 [DesktopScrollInteractionBehavior] 配合，让鼠标能在停止滚动的同一次按下操作控件。
///
/// 正式命中前只停止指针位置的滚动。等到 Listener 收到事件时，内部 IgnorePointer 已经
/// 将控件排除在命中路径外。触摸轻点只停止滚动，拖动仍可进入嵌套滚动区。
/// 启用触摸重采样时分发可能推迟，保留框架默认触摸行为。
mixin DesktopScrollInteractionBinding on GestureBinding {
  late final _stopScrollTap = _StopScrollTapRecognizer();

  @override
  void hitTestInView(HitTestResult result, Offset position, int viewId) {
    RouteInteractionObserver.hitTestAfterPop(
      () => super.hitTestInView(result, position, viewId),
    );
  }

  @override
  void handlePointerEvent(PointerEvent event) {
    if (!resamplingEnabled &&
        event is PointerDownEvent &&
        event.kind == PointerDeviceKind.touch &&
        event.buttons == kPrimaryMouseButton) {
      final exposed = <_RenderScrollInteractionBoundary>{};
      try {
        while (true) {
          final probe = HitTestResult();
          hitTestInView(probe, event.position, event.viewId);
          var changed = false;
          for (final boundary
              in probe.path
                  .map((entry) => entry.target)
                  .whereType<_RenderScrollInteractionBoundary>()) {
            if (!exposed.contains(boundary) && boundary.exposeTouchDrag()) {
              exposed.add(boundary);
              changed = true;
            }
          }
          if (!changed) break;
        }
        if (exposed.isNotEmpty) _stopScrollTap.addPointer(event);
        // 由 Scrollable 正常处理按下，保留惯性，照常竞争新手势的方向。
        super.handlePointerEvent(event);
      } finally {
        for (final boundary in exposed) {
          boundary.restoreIgnorePointer();
        }
      }
      return;
    }
    if (event is PointerDownEvent &&
        event.kind == PointerDeviceKind.mouse &&
        (event.buttons == kPrimaryMouseButton ||
            event.buttons == kSecondaryMouseButton)) {
      final visited = <_RenderScrollInteractionBoundary>{};
      while (true) {
        final probe = HitTestResult();
        hitTestInView(probe, event.position, event.viewId);
        final boundaries = probe.path
            .map((entry) => entry.target)
            .whereType<_RenderScrollInteractionBoundary>()
            .where((boundary) => visited.add(boundary))
            .toList();
        var stopped = false;
        for (final boundary in boundaries) {
          stopped = boundary.stopScrolling() || stopped;
        }
        // 外层停止后可能露出轮播等嵌套滚动区域，在真实按下前重新探测。
        if (!stopped) break;
      }
    }
    super.handlePointerEvent(event);
  }
}

/// 在宿主滚动策略之上增加滚动中断，保留局部物理、拖动设备和滚动条设置。
class DesktopScrollInteractionBehavior extends ScrollBehavior
    implements ScrollViewDragBehavior {
  const DesktopScrollInteractionBehavior({
    this.delegate = const FluxScrollBehavior(),
    this.scrollViewDragFactory,
  });

  final ScrollBehavior delegate;

  /// 由宿主提供，列表局部调整滚动条或物理时保留同一拖动策略。
  @override
  final ScrollViewDragFactory? scrollViewDragFactory;

  @override
  ScrollBehavior copyWith({
    bool? scrollbars,
    bool? overscroll,
    Set<PointerDeviceKind>? dragDevices,
    MultitouchDragStrategy? multitouchDragStrategy,
    Set<LogicalKeyboardKey>? pointerAxisModifiers,
    ScrollPhysics? physics,
    TargetPlatform? platform,
    ScrollViewKeyboardDismissBehavior? keyboardDismissBehavior,
  }) => DesktopScrollInteractionBehavior(
    scrollViewDragFactory: scrollViewDragFactory,
    delegate: delegate.copyWith(
      scrollbars: scrollbars,
      overscroll: overscroll,
      dragDevices: dragDevices,
      multitouchDragStrategy: multitouchDragStrategy,
      pointerAxisModifiers: pointerAxisModifiers,
      physics: physics,
      platform: platform,
      keyboardDismissBehavior: keyboardDismissBehavior,
    ),
  );

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final decorated = delegate.buildScrollbar(context, child, details);
    // 多个标签页可能共享控制器，只处理当前命中的 ScrollableState。
    final state = context is StatefulElement ? context.state : null;
    if (state is! ScrollableState) return decorated;
    return _ScrollInteractionBoundary(scrollable: state, child: decorated);
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => delegate.buildOverscrollIndicator(context, child, details);
  @override
  TargetPlatform getPlatform(BuildContext context) =>
      delegate.getPlatform(context);
  @override
  Set<PointerDeviceKind> get dragDevices => delegate.dragDevices;
  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      delegate.pointerAxisModifiers;
  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      delegate.getMultitouchDragStrategy(context);
  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) {
    final builder = delegate.velocityTrackerBuilder(context);
    return (event) {
      final tracker = builder(event);
      return tracker is IOSScrollViewFlingVelocityTracker
          ? _OrderedScrollVelocityTracker(tracker)
          : tracker;
    };
  }

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      delegate.getScrollPhysics(context);
  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => delegate.getKeyboardDismissBehavior(context);
  @override
  bool shouldNotify(covariant DesktopScrollInteractionBehavior oldDelegate) =>
      scrollViewDragFactory != oldDelegate.scrollViewDragFactory ||
      delegate.runtimeType != oldDelegate.delegate.runtimeType ||
      delegate.shouldNotify(oldDelegate.delegate);
}

/// 晚到的采样仍交给拖动处理，只从速度估计中排除，底层沿用平台速度模型。
class _OrderedScrollVelocityTracker extends VelocityTracker {
  _OrderedScrollVelocityTracker(this._delegate)
    : super.withKind(_delegate.kind);

  final VelocityTracker _delegate;
  Duration? _lastTime;

  @override
  void addPosition(Duration time, Offset position) {
    if (_lastTime != null && time < _lastTime!) return;
    _lastTime = time;
    _delegate.addPosition(time, position);
  }

  @override
  VelocityEstimate? getVelocityEstimate() => _delegate.getVelocityEstimate();

  @override
  Velocity getVelocity() => _delegate.getVelocity();
}

class _ScrollInteractionBoundary extends SingleChildRenderObjectWidget {
  const _ScrollInteractionBoundary({
    required this.scrollable,
    required super.child,
  });
  final ScrollableState scrollable;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderScrollInteractionBoundary(scrollable);
  @override
  void updateRenderObject(
    BuildContext context,
    _RenderScrollInteractionBoundary renderObject,
  ) {
    renderObject.scrollable = scrollable;
  }
}

class _RenderScrollInteractionBoundary extends RenderProxyBox {
  _RenderScrollInteractionBoundary(this.scrollable);
  ScrollableState scrollable;

  bool exposeTouchDrag() {
    if (!attached || !scrollable.mounted) return false;
    final position = scrollable.position;
    // 只临时解除滚动区域自己的屏蔽，保留其他手指的拖动和路由屏障。
    // 框架未公开活动类型查询，集中在边界内判断，避免中断多指拖动。
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    final activity = position.activity;
    if (!position.shouldIgnorePointer ||
        (activity is! BallisticScrollActivity &&
            activity is! DrivenScrollActivity)) {
      return false;
    }
    final behavior =
        scrollable.widget.scrollBehavior ??
        ScrollConfiguration.of(scrollable.context);
    if (!behavior.dragDevices.contains(PointerDeviceKind.touch)) return false;
    // 用原有接口同步内部标记和 RenderIgnorePointer。
    // ignore: invalid_use_of_protected_member
    scrollable.setIgnorePointer(false);
    return true;
  }

  void restoreIgnorePointer() {
    if (attached && scrollable.mounted) {
      // ignore: invalid_use_of_protected_member
      scrollable.setIgnorePointer(scrollable.position.shouldIgnorePointer);
    }
  }

  bool stopScrolling() {
    if (!attached || !scrollable.mounted) return false;
    final position = scrollable.position;
    if (!position.hasPixels || !position.isScrollingNotifier.value) {
      return false;
    }
    // 使用滚轮惯性取消事件的处理路径，保留越界回弹，避免产生额外的位置变化。
    position.pointerScroll(0);
    return true;
  }
}

/// 只有触摸露出活动的滚动区域时才提前加入。静止抬手停止惯性，移动时让出拖动和缩放。
class _StopScrollTapRecognizer extends OneSequenceGestureRecognizer {
  final _origins = <int, Offset>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _origins[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    final origin = _origins[event.pointer];
    if (origin == null) return;
    if (event is PointerUpEvent) {
      resolvePointer(event.pointer, GestureDisposition.accepted);
      _stop(event.pointer);
    } else if (event is PointerCancelEvent ||
        (event is PointerMoveEvent &&
            (event.position - origin).distance >
                computeHitSlop(event.kind, gestureSettings))) {
      resolvePointer(event.pointer, GestureDisposition.rejected);
      _stop(event.pointer);
    }
  }

  void _stop(int pointer) {
    _origins.remove(pointer);
    stopTrackingPointer(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    resolvePointer(pointer, GestureDisposition.rejected);
    _stop(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'stop scroll tap';
}
