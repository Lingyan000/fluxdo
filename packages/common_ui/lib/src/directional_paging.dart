import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'directional_horizontal_drag.dart';

/// 使用方向判定的横向分页，分页布局、吸附与语义仍由 [PageView] 处理。
class DirectionalPageView extends StatelessWidget {
  const DirectionalPageView({
    super.key,
    this.controller,
    this.physics,
    this.onPageChanged,
    this.reverse = false,
    required this.children,
  });

  final PageController? controller;
  final ScrollPhysics? physics;
  final ValueChanged<int>? onPageChanged;
  final bool reverse;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PageView(
    controller: controller,
    physics: physics,
    onPageChanged: onPageChanged,
    reverse: reverse,
    scrollBehavior: DirectionalPageScrollBehavior(
      delegate: ScrollConfiguration.of(context).copyWith(scrollbars: false),
    ),
    children: children,
  );
}

/// 保留 [TabBarView] 与 TabController 的双向同步，只替换分页手势。
class DirectionalTabBarView extends StatelessWidget {
  const DirectionalTabBarView({
    super.key,
    this.controller,
    this.physics,
    required this.children,
  });

  final TabController? controller;
  final ScrollPhysics? physics;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return ScrollConfiguration(
      behavior: DirectionalPageScrollBehavior(delegate: behavior),
      child: TabBarView(
        controller: controller,
        physics: physics,
        children: [
          for (final child in children)
            ScrollConfiguration(
              key: child.key,
              // 分页之外的列表、图片和代码块沿用原有滚动策略。
              behavior: behavior,
              child: child,
            ),
        ],
      ),
    );
  }
}

/// 通过公开 ScrollBehavior 入口替换横向分页的指针拖拽。
///
/// 内建识别器不接收指针，自定义识别器直接调用原 ScrollPosition 的
/// hold/drag，保留物理链、通知、RTL、速度估计和无障碍滚动。
/// 只用于分页自身；子内容应恢复 [delegate]。
class DirectionalPageScrollBehavior extends ScrollBehavior {
  const DirectionalPageScrollBehavior({required this.delegate});

  final ScrollBehavior delegate;

  /// 供自定义识别器与滚动打断逻辑查询实际支持的输入设备。
  Set<PointerDeviceKind> get directionalDragDevices => delegate.dragDevices;

  @override
  Set<PointerDeviceKind> get dragDevices => const {};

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
  }) => DirectionalPageScrollBehavior(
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
    final scrollable = (context as StatefulElement).state as ScrollableState;
    assert(scrollable.widget.axis == Axis.horizontal);
    return delegate.buildScrollbar(
      context,
      _DirectionalPageDrag(
        scrollable: scrollable,
        behavior: delegate,
        child: child,
      ),
      details,
    );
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
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      delegate.pointerAxisModifiers;

  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      delegate.getMultitouchDragStrategy(context);

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      delegate.velocityTrackerBuilder(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      delegate.getScrollPhysics(context);

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => delegate.getKeyboardDismissBehavior(context);

  @override
  bool shouldNotify(covariant DirectionalPageScrollBehavior oldDelegate) =>
      delegate.runtimeType != oldDelegate.delegate.runtimeType ||
      delegate.shouldNotify(oldDelegate.delegate);
}

class _DirectionalPageDrag extends StatefulWidget {
  const _DirectionalPageDrag({
    required this.scrollable,
    required this.behavior,
    required this.child,
  });

  final ScrollableState scrollable;
  final ScrollBehavior behavior;
  final Widget child;

  @override
  State<_DirectionalPageDrag> createState() => _DirectionalPageDragState();
}

class _DirectionalPageDragState extends State<_DirectionalPageDrag> {
  ScrollHoldController? _hold;
  Drag? _drag;

  ScrollPosition get _position => widget.scrollable.position;

  bool _canDrag() =>
      _position.hasContentDimensions &&
      _position.physics.shouldAcceptUserOffset(_position);

  @override
  void didUpdateWidget(_DirectionalPageDrag oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 搜索模式等切换会替换 physics，已开始的拖动也必须同步结束。
    if (!_canDrag()) _handleCancel();
  }

  void _handleDown(DragDownDetails details) {
    _hold = _position.hold(() => _hold = null);
  }

  void _handleStart(DragStartDetails details) {
    _drag = _position.drag(details, () => _drag = null);
    _hold = null;
  }

  void _handleUpdate(DragUpdateDetails details) {
    if (!_canDrag()) {
      _handleCancel();
      return;
    }
    _drag?.update(details);
  }

  void _handleEnd(DragEndDetails details) => _drag?.end(details);

  void _handleCancel() {
    _hold?.cancel();
    _drag?.cancel();
  }

  @override
  void dispose() {
    _handleCancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final physics = _position.physics;
    return RawGestureDetector(
      behavior: widget.scrollable.widget.hitTestBehavior,
      // Scrollable 自带的语义识别器仍负责无障碍滚动，避免重复语义。
      excludeFromSemantics: true,
      gestures: {
        _PageHorizontalDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_PageHorizontalDragRecognizer>(
              () => _PageHorizontalDragRecognizer(canDrag: _canDrag),
              (instance) {
                instance
                  ..onDown = _handleDown
                  ..onStart = _handleStart
                  ..onUpdate = _handleUpdate
                  ..onEnd = _handleEnd
                  ..onCancel = _handleCancel
                  ..minFlingDistance = physics.minFlingDistance
                  ..minFlingVelocity = physics.minFlingVelocity
                  ..maxFlingVelocity = physics.maxFlingVelocity
                  ..velocityTrackerBuilder = widget.behavior
                      .velocityTrackerBuilder(context)
                  ..dragStartBehavior =
                      widget.scrollable.widget.dragStartBehavior
                  ..multitouchDragStrategy = widget.behavior
                      .getMultitouchDragStrategy(context)
                  ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                  ..supportedDevices = widget.behavior.dragDevices;
              },
            ),
      },
      child: widget.child,
    );
  }
}

class _PageHorizontalDragRecognizer
    extends DirectionalHorizontalDragGestureRecognizer {
  _PageHorizontalDragRecognizer({required this.canDrag});

  final bool Function() canDrag;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      canDrag() && super.isPointerAllowed(event);

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) =>
      canDrag() && super.isPointerPanZoomAllowed(event);
}
