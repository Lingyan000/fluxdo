import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'control_localizations.dart';
import 'predictive_back_cupertino_transitions.dart';

Future<T?> showInteractionBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = true,
  Color? backgroundColor,
  bool? showDragHandle,
  bool respectPopScopeOnDrag = false,
}) {
  final navigator = Navigator.of(context);
  return navigator.push(
    InteractionModalBottomSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: ControlLocalizations.of(context).modalBarrierDismissLabel,
      modalBarrierColor: FluxTheme.of(context).sheetBarrierColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      backgroundColor: backgroundColor,
      showDragHandle: showDragHandle,
      respectPopScopeOnDrag: respectPopScopeOnDrag,
    ),
  );
}

double _sheetVisibility(Animation<double> animation, AnimationStyle? style) {
  final curve = animation.status == AnimationStatus.reverse
      ? style?.reverseCurve ?? Curves.easeInCubic
      : style?.curve ?? Curves.easeOutCubic;
  return curve.transform(animation.value);
}

/// 页面键盘退场时，新的面板从最终可用区域入场。焦点交给面板里的
/// 输入框之后，继续逐帧采用系统报告的键盘高度，不再叠一层动画。
class _SheetKeyboard extends StatefulWidget {
  const _SheetKeyboard({required this.child});

  final Widget child;

  @override
  State<_SheetKeyboard> createState() => _SheetKeyboardState();
}

class _SheetKeyboardState extends State<_SheetKeyboard> {
  bool? _inheritedKeyboard;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    _inheritedKeyboard ??= media.viewInsets.bottom > 0;
    if (media.viewInsets.bottom == 0) _inheritedKeyboard = false;
    final ignore = _inheritedKeyboard!;
    return Focus(
      canRequestFocus: false,
      includeSemantics: false,
      onFocusChange: (focused) {
        if (focused && _inheritedKeyboard!) {
          setState(() => _inheritedKeyboard = false);
        }
      },
      child: MediaQuery(
        data: ignore
            ? media.copyWith(
                viewInsets: media.viewInsets.copyWith(bottom: 0),
                padding: media.padding.copyWith(
                  bottom: media.viewPadding.bottom,
                ),
              )
            : media,
        child: widget.child,
      ),
    );
  }
}

/// 只在约束或内容改变时布局。跟手和退场的每一帧只移动绘制位置。
class _SheetPlacement extends StatelessWidget {
  const _SheetPlacement({
    required this.animation,
    required this.slideOffset,
    required this.bounds,
    required this.fullHeight,
    required this.child,
  });
  final Animation<double> animation;
  final ValueGetter<double> slideOffset;
  final BoxConstraints bounds;
  final bool fullHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animated = AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) => FractionalTranslation(
        translation: Offset(0, slideOffset()),
        child: child,
      ),
    );
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: ControlLocalizations.of(context).bottomSheetLabel,
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, screen) {
            final max = fullHeight
                ? screen.maxHeight
                : screen.maxHeight * 9 / 16;
            final limits = bounds.enforce(
              BoxConstraints(maxWidth: screen.maxWidth, maxHeight: max),
            );
            return Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: limits.tighten(width: limits.maxWidth),
                child: animated,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 统一的底部弹层路由。外部传入的进度控制器仍由调用者持有。
class InteractionModalBottomSheetRoute<T> extends PopupRoute<T>
    with InterruptibleRoute<T> {
  InteractionModalBottomSheetRoute({
    required this.builder,
    this.capturedThemes,
    this.barrierLabel,
    this.backgroundColor,
    this.elevation,
    this.shape,
    this.clipBehavior,
    this.constraints,
    this.modalBarrierColor,
    this.isDismissible = true,
    this.enableDrag = true,
    this.showDragHandle,
    this.respectPopScopeOnDrag = false,
    required this.isScrollControlled,
    super.settings,
    this.transitionAnimationController,
    this.anchorPoint,
    this.useSafeArea = true,
    this.sheetAnimationStyle,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final WidgetBuilder builder;
  final CapturedThemes? capturedThemes;
  @override
  final String? barrierLabel;
  final Color? backgroundColor;
  final double? elevation;
  final ShapeBorder? shape;
  final Clip? clipBehavior;
  final BoxConstraints? constraints;
  final Color? modalBarrierColor;
  final bool isDismissible;
  final bool enableDrag;
  final bool? showDragHandle;
  final bool respectPopScopeOnDrag;
  final bool isScrollControlled;
  final AnimationController? transitionAnimationController;
  final Offset? anchorPoint;

  /// 默认由路由避开状态栏和侧边遮挡。只有自行管理安全区的全屏宿主才关闭。
  final bool useSafeArea;
  final AnimationStyle? sheetAnimationStyle;

  // 拖动和松手后的弹簧都直接表示可见比例，回到原位后恢复路由曲线。
  bool _linear = false;
  double? _dismissVelocity;

  bool get _useDragSpring =>
      transitionAnimationController == null &&
      sheetAnimationStyle == null &&
      controller!.duration != Duration.zero;

  void _startDrag(DragStartDetails details) {
    if (!_linear && _useDragSpring) {
      // 入场途中接管时把曲线进度换成实际高度，避免第一帧跳回。
      final visible = 1 - sheetSlideOffset;
      _linear = true;
      controller!.value = visible.clamp(.001, 1.0);
    } else {
      _linear = true;
    }
  }

  void _endDrag(double velocity, {required bool dismiss}) {
    final control = controller!;
    final close = dismiss && isCurrent;
    if (close && !_blocksDragDismiss && !willHandlePopInternally) {
      // 让路由启动唯一一次退场，避免先 reverse 再 pop 覆盖松手速度。
      _dismissVelocity = velocity;
      navigator!.pop<T>();
      return;
    }
    final settle = _useDragSpring && !control.isCompleted
        ? control.animateWith(
            SpringSimulation(
              SpringDescription.withDurationAndBounce(
                duration: const Duration(milliseconds: 350),
                bounce: .15,
              ),
              control.value,
              1,
              close ? 0 : velocity,
              snapToEnd: true,
            ),
          )
        : control.forward();
    settle.then((_) => _linear = false);
    if (close) navigator!.maybePop();
  }

  @override
  Simulation? createSimulation({required bool forward}) {
    final velocity = _dismissVelocity;
    _dismissVelocity = null;
    if (forward || velocity == null || !_useDragSpring) {
      return super.createSimulation(forward: forward);
    }
    return SpringSimulation(
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 380),
        bounce: .1,
      ),
      controller!.value,
      0,
      velocity,
      snapToEnd: true,
    );
  }

  /// 自定义入场可以在交接前暂停路由位移。
  @protected
  double get sheetSlideOffset =>
      1 -
      (_linear
          ? animation!.value
          : _sheetVisibility(animation!, sheetAnimationStyle));

  @override
  bool get barrierDismissible => isDismissible;

  @override
  Color get barrierColor => modalBarrierColor ?? FluxSwatches.black54;

  @override
  Duration get transitionDuration =>
      transitionAnimationController?.duration ??
      sheetAnimationStyle?.duration ??
      const Duration(milliseconds: 250);

  @override
  Duration get reverseTransitionDuration =>
      transitionAnimationController?.reverseDuration ??
      sheetAnimationStyle?.reverseDuration ??
      const Duration(milliseconds: 200);

  @override
  AnimationController createAnimationController() {
    final external = transitionAnimationController;
    if (external == null) return super.createAnimationController();
    willDisposeAnimationController = false;
    return external;
  }

  // 路由在首次构建前就开始入场。减弱动态时在本帧绘制后完成已有过渡，
  // 不打断手指直接控制的进度，也不改写调用方提供的控制器。
  void _syncMotion(bool reduced) {
    if (transitionAnimationController != null) return;
    final control = controller!;
    control.duration = reduced ? Duration.zero : transitionDuration;
    control.reverseDuration = reduced
        ? Duration.zero
        : reverseTransitionDuration;
    if (!reduced || !control.isAnimating) return;
    Future.microtask(() {
      if (navigator == null ||
          !control.isAnimating ||
          control.duration != Duration.zero) {
        return;
      }
      _linear = false;
      control.value = control.status == AnimationStatus.reverse ? 0 : 1;
    });
  }

  bool get _blocksDragDismiss =>
      respectPopScopeOnDrag && popDisposition == RoutePopDisposition.doNotPop;

  void _close() {
    if (!isCurrent) return;
    if (_blocksDragDismiss) {
      // 普通面板此时已开始退场，先复位再触发页面的未保存确认。
      controller?.forward();
      navigator?.maybePop();
      return;
    }
    navigator?.pop<T>();
  }

  bool _onSheetDismiss(FluxSheetDismissNotification notification) {
    if (!isCurrent || !_blocksDragDismiss) return false;
    // 可伸缩面板在自己的滚动控制器中收起，路由动画尚未开始。
    Future.microtask(() {
      if (!isCurrent) return;
      notification.restore?.call();
      navigator?.maybePop();
    });
    return true;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    Widget content = Builder(
      builder: (context) {
        final theme = FluxTheme.of(context);
        final reduced = isReducedMotionEnabled(context);
        _syncMotion(reduced);
        final bounds =
            constraints ??
            theme.bottomSheetTheme.constraints ??
            const BoxConstraints(maxWidth: 640);
        return _SheetPlacement(
          animation: animation,
          slideOffset: () =>
              reduced && controller!.isAnimating ? 0 : sheetSlideOffset,
          bounds: bounds,
          fullHeight: isScrollControlled,
          child: FluxBottomSheet(
            animationController: controller,
            enableDrag: enableDrag,
            showDragHandle: showDragHandle ?? false,
            backgroundColor: backgroundColor,
            elevation: elevation,
            clipBehavior: clipBehavior ?? Clip.none,
            shape: shape,
            constraints: bounds,
            onDragStart: _startDrag,
            onDragEnd: _endDrag,
            onClosing: _close,
            builder: respectPopScopeOnDrag
                ? (context) =>
                      NotificationListener<FluxSheetDismissNotification>(
                        onNotification: _onSheetDismiss,
                        child: builder(context),
                      )
                : builder,
          ),
        );
      },
    );
    content = _SheetKeyboard(child: content);
    content = useSafeArea
        ? SafeArea(bottom: false, child: content)
        : MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: content,
          );
    content = DisplayFeatureSubScreen(anchorPoint: anchorPoint, child: content);
    return capturedThemes?.wrap(content) ?? content;
  }

  @override
  bool get popGestureEnabled => isDismissible && super.popGestureEnabled;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => wrapPredictiveBackForModalRoute(
    route: this,
    style: PredictiveBackModalStyle.bottomSheet,
    child: super.buildTransitions(
      context,
      animation,
      secondaryAnimation,
      child,
    ),
  );
}
