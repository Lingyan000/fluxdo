import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../providers/shortcut_provider.dart';
import '../services/dynamic_content_suspension_service.dart';

import 'package:common_ui/common_ui.dart';

Future<DateTime?> showAppDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  bool allowInput = true,
}) => showAppDialog<DateTime>(
  context: context,
  builder: (context) => FluxDatePicker(
    labels: ControlLocalizations.datePicker(context),
    initialDate: initialDate,
    firstDate: firstDate,
    lastDate: lastDate,
    allowInput: allowInput,
  ),
);

Future<FluxTime?> showAppTimePicker({
  required BuildContext context,
  required FluxTime initialTime,
}) => showAppDialog<FluxTime>(
  context: context,
  builder: (context) => FluxTimePicker(
    labels: ControlLocalizations.timePicker(context),
    initialTime: initialTime,
  ),
);

Future<T?> _pushShortcutManagedRoute<T>({
  required BuildContext context,
  required NavigatorState navigator,
  required Route<T> route,
  ShortcutSurfaceConfig? shortcutSurface,
}) {
  if (shortcutSurface == null) {
    return navigator.push(route);
  }

  final container = ProviderScope.containerOf(context, listen: false);
  final registry = container.read(shortcutSurfaceRegistryProvider.notifier);
  final owner = Object();

  registry.register(
    owner: owner,
    id: shortcutSurface.id,
    triggerAction: shortcutSurface.triggerAction,
    repeatActions: shortcutSurface.repeatActions,
    kind: shortcutSurface.kind,
    repeatBehavior: shortcutSurface.repeatBehavior,
    blocksShortcuts: shortcutSurface.blocksShortcuts,
    passthroughActions: shortcutSurface.passthroughActions,
    route: route,
    onClose: () {
      final routeNavigator = route.navigator;
      if (routeNavigator != null && (route.isCurrent || route.isActive)) {
        routeNavigator.pop();
      }
    },
    onFocus: () {
      final routeNavigator = route.navigator;
      if (routeNavigator == null || route.isCurrent) return;
      routeNavigator.popUntil((candidate) => identical(candidate, route));
    },
  );

  return navigator.push(route).whenComplete(() {
    registry.unregister(owner: owner);
  });
}

Future<T?> _pushOverlayRoute<T>({
  required BuildContext context,
  required NavigatorState navigator,
  required Route<T> route,
  required bool suspendDynamicContent,
  ShortcutSurfaceConfig? shortcutSurface,
}) {
  final lease = suspendDynamicContent
      ? DynamicContentSuspensionService.instance.acquire(
          reason: 'modal-overlay',
        )
      : null;
  return _pushShortcutManagedRoute(
    context: context,
    navigator: navigator,
    route: route,
    shortcutSurface: shortcutSurface,
  ).whenComplete(() => lease?.release());
}

Future<T?> pushAppRoute<T>({
  required BuildContext context,
  required Route<T> route,
  bool useRootNavigator = true,
  ShortcutSurfaceConfig? shortcutSurface,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  return _pushShortcutManagedRoute(
    context: context,
    navigator: navigator,
    route: route,
    shortcutSurface: shortcutSurface,
  );
}

/// 显示对话框，调用方指定的遮罩色优先于主题。
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Duration transitionDuration = const Duration(milliseconds: 150),
  ShortcutSurfaceConfig? shortcutSurface,
  bool suspendDynamicContent = true,
  VoidCallback? onDisposed,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);

  final themes = InheritedTheme.capture(from: context, to: navigator.context);

  final route = _AppRawDialogRoute<T>(
    pageBuilder: (buildContext, animation, secondaryAnimation) {
      final Widget pageChild = Builder(builder: builder);
      return themes.wrap(SafeArea(child: pageChild));
    },
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor ?? FluxTheme.of(context).dialogBarrierColor,
    barrierLabel:
        barrierLabel ??
        ControlLocalizations.of(context).modalBarrierDismissLabel,
    transitionDuration: transitionDuration,
    // 对话框只做淡入淡出。预测返回的缩放仍由路由外层处理。
    transitionBuilder: (_, animation, _, child) => FadeTransition(
      opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
      child: child,
    ),
    settings: routeSettings,
    onDisposed: onDisposed,
  );

  return _pushOverlayRoute(
    context: context,
    navigator: navigator,
    route: route,
    suspendDynamicContent: suspendDynamicContent,
    shortcutSurface: shortcutSurface,
  );
}

/// 只有明确确认才返回 true，取消、返回和点击遮罩都保留原状态。
/// 仅可恢复的低风险操作可从紧凑按钮传入 [lowRiskAnchor]。
/// 通栏按钮、危险操作和失效入口都使用居中确认。
Future<bool> showAppConfirmation({
  required BuildContext context,
  BuildContext? lowRiskAnchor,
  Widget? confirmIcon,
  required String title,
  String? message,
  String? cancelText,
  String? confirmText,
  bool destructive = false,
}) async {
  if (!destructive &&
      lowRiskAnchor != null &&
      lowRiskAnchor.mounted &&
      lowRiskAnchor.widget is FluxConfirmationAnchor) {
    final box = lowRiskAnchor.findRenderObject();
    // 原地展开应从小按钮向外扩展，宽按钮收窄成菜单会打断视觉连续性。
    if (box is RenderBox &&
        box.attached &&
        box.hasSize &&
        !box.size.isEmpty &&
        box.size.width < FluxMenuStyle.minWidth) {
      return showFluxConfirmationMenu(
        context: lowRiskAnchor,
        title: title,
        message: message,
        icon: confirmIcon,
        confirmText:
            confirmText ?? ControlLocalizations.of(lowRiskAnchor).okButtonLabel,
      );
    }
  }
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final labels = ControlLocalizations.of(dialogContext);
      return FluxAlertDialog(
        title: Text(title),
        content: message == null ? null : Text(message),
        actions: [
          FluxDialogAction.cancel(
            child: FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(cancelText ?? labels.cancelButtonLabel),
            ),
          ),
          FluxButton(
            variant: destructive
                ? FluxButtonVariant.plain
                : FluxButtonVariant.filled,
            style: destructive
                ? FluxButtonStyle.fixed(
                    foregroundColor: FluxTheme.of(dialogContext).colors.danger,
                  )
                : null,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmText ?? labels.okButtonLabel),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}

/// 显示使用自定义布局和转场的对话框。
Future<T?> showAppGeneralDialog<T extends Object?>({
  required BuildContext context,
  required RoutePageBuilder pageBuilder,
  PredictiveBackModalStyle predictiveBackStyle =
      PredictiveBackModalStyle.dialog,
  RouteBarrierBuilder? barrierBuilder,
  bool barrierDismissible = false,
  String? barrierLabel,
  Color? barrierColor,
  Duration transitionDuration = const Duration(milliseconds: 200),
  Duration? reverseTransitionDuration,
  RouteTransitionsBuilder? transitionBuilder,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  ShortcutSurfaceConfig? shortcutSurface,
  bool suspendDynamicContent = true,
  VoidCallback? onDisposed,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final route = _AppRawDialogRoute<T>(
    pageBuilder: (_, animation, secondaryAnimation) => themes.wrap(
      Builder(
        builder: (context) =>
            pageBuilder(context, animation, secondaryAnimation),
      ),
    ),
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierLabel,
    barrierBuilder: barrierBuilder,
    predictiveBackStyle: predictiveBackStyle,
    barrierColor: barrierColor ?? FluxTheme.of(context).dialogBarrierColor,
    transitionDuration: transitionDuration,
    reverseTransitionDuration: reverseTransitionDuration,
    transitionBuilder: transitionBuilder,
    settings: routeSettings,
    onDisposed: onDisposed,
  );

  return _pushOverlayRoute(
    context: context,
    navigator: navigator,
    route: route,
    suspendDynamicContent: suspendDynamicContent,
    shortcutSurface: shortcutSurface,
  );
}

typedef MorphSheetAnchor = ({Rect rect, double radius, Color color});

/// 仅在打开时从 [fromRect] 展开。快捷输入与完整编辑器交接后，
/// 下拉、返回和主动关闭都沿用通用面板的纵向位移。
Future<T?> showAppMorphSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required Rect fromRect,
  double fromRadius = 0,
  Color? fromColor,
  VoidCallback? onHandoffComplete,
  ui.Image? fromSnapshot,
  VoidCallback? onHandoffStart,
  ShortcutSurfaceConfig? shortcutSurface,
  bool suspendDynamicContent = true,
}) {
  final navigator = Navigator.of(context);
  final theme = FluxTheme.of(context);
  final box = navigator.context.findRenderObject()! as RenderBox;
  final route = _MorphSheetRoute<T>(
    builder: builder,
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
    modalBarrierColor: theme.sheetBarrierColor,
    barrierLabel: ControlLocalizations.of(context).modalBarrierDismissLabel,
    constraints:
        theme.bottomSheetTheme.constraints ??
        const BoxConstraints(maxWidth: 640),
    source: (
      rect: Rect.fromPoints(
        box.globalToLocal(fromRect.topLeft),
        box.globalToLocal(fromRect.bottomRight),
      ),
      radius: fromRadius,
      color: fromColor ?? theme.colorScheme.surfaceContainerHighest,
    ),
    toColor: theme.colorScheme.surface,
    onHandoffComplete: onHandoffComplete,
    onHandoffStart: onHandoffStart,
    snapshot: fromSnapshot,
  );
  return _pushOverlayRoute(
    context: context,
    navigator: navigator,
    route: route,
    suspendDynamicContent: suspendDynamicContent,
    shortcutSurface: shortcutSurface,
  );
}

class _MorphSheetRoute<T> extends _AppModalBottomSheetRoute<T> {
  _MorphSheetRoute({
    required super.builder,
    required super.capturedThemes,
    required super.modalBarrierColor,
    required super.barrierLabel,
    required super.constraints,
    required this.source,
    required this.toColor,
    required this.onHandoffComplete,
    required this.onHandoffStart,
    required this.snapshot,
  }) : super(
         isScrollControlled: true,
         respectPopScopeOnDrag: true,
         backgroundColor: FluxSwatches.transparent,
         sheetAnimationStyle: const AnimationStyle(
           duration: Duration(milliseconds: 380),
         ),
       );

  final MorphSheetAnchor source;
  final Color toColor;
  final VoidCallback? onHandoffComplete;
  final VoidCallback? onHandoffStart;
  ui.Image? snapshot;

  // 入场轮廓只向前展开。打开途中下拉或返回时，保留当前轮廓并整块下移。
  final _entrance = ProxyAnimation();
  double _revealed = 0;
  bool get _expanded => _revealed == 1;

  @override
  void install() {
    super.install();
    _entrance.parent = animation;
    _entrance.addListener(_advance);
    completed.then((_) {
      if (!_expanded) onHandoffComplete?.call();
    });
  }

  void _advance() {
    if (_entrance.value <= _revealed) return;
    _revealed = _entrance.value;
    if (!_expanded) return;
    // 交接后不再重建入场效果，拖动和关闭只移动通用面板。
    _entrance.removeListener(_advance);
    _entrance.parent = kAlwaysCompleteAnimation;
    _releaseSnapshot();
    onHandoffComplete?.call();
  }

  @override
  double get sheetSlideOffset => _expanded ? super.sheetSlideOffset : 0;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => _FirstPaintNotifier(
    onFirstPaint: () => onHandoffStart?.call(),
    child: _MorphSheetTransition(
      animation: _entrance,
      source: source,
      progress: () => _revealed,
      snapshot: () => snapshot,
      toColor: toColor,
      maxWidth: constraints!.maxWidth,
      child: super.buildPage(context, animation, secondaryAnimation),
    ),
  );

  void _releaseSnapshot() {
    snapshot?.dispose();
    snapshot = null;
  }

  @override
  void dispose() {
    if (!_expanded) _entrance.removeListener(_advance);
    _entrance.parent = null;
    _releaseSnapshot();
    super.dispose();
  }
}

class _MorphSheetTransition extends StatelessWidget {
  const _MorphSheetTransition({
    required this.animation,
    required this.source,
    required this.progress,
    required this.snapshot,
    required this.toColor,
    required this.maxWidth,
    required this.child,
  });

  final Animation<double> animation;
  final MorphSheetAnchor source;
  final ValueGetter<double> progress;
  final ui.Image? Function() snapshot;
  final Color toColor;
  final double maxWidth;
  final Widget child;

  static const Curve _geometry = Curves.easeInOutCubicEmphasized;
  static const Curve _content = Interval(0.35, 1, curve: Curves.easeOut);
  static const Curve _fill = Interval(0.5, 1, curve: Curves.easeIn);
  static const Curve _snapshotFade = Interval(0, 0.35, curve: Curves.easeOut);

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final top = FluxSheetCorners.topInsetOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final available = size.width - padding.horizontal;
        final width = available < maxWidth ? available : maxWidth;
        final left = padding.left + (available - width) / 2;
        final corners = FluxSheetCorners.of(context, width: width);
        final target = Rect.fromLTRB(left, top, left + width, size.height);
        return AnimatedBuilder(
          animation: animation,
          child: child,
          builder: (context, child) {
            final value = progress();
            final entering = value < 1;
            final t = _geometry.transform(value);
            final rect = Rect.lerp(source.rect, target, t)!;
            final image = snapshot();
            final opacity = 1 - _snapshotFade.transform(value);
            final shift = entering && value > 0
                ? (size.height - rect.top) * (1 - animation.value / value)
                : 0.0;
            return Transform.translate(
              offset: Offset(0, shift),
              child: ClipPath(
                clipBehavior: entering ? Clip.antiAlias : Clip.none,
                clipper: entering
                    ? _SheetShapeClipper(
                        BorderRadius.lerp(
                          BorderRadius.circular(source.radius),
                          corners.expanded,
                          t,
                        )!.toRSuperellipse(rect),
                      )
                    : null,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (entering)
                      Positioned.fromRect(
                        rect: rect,
                        child: ColoredBox(
                          color: Color.lerp(
                            source.color,
                            toColor,
                            t,
                          )!.withValues(alpha: 1 - _fill.transform(value)),
                        ),
                      ),
                    if (image != null && opacity > 0)
                      Positioned.fromRect(
                        rect: source.rect,
                        child: Opacity(
                          opacity: opacity,
                          child: RawImage(image: image, fit: BoxFit.fill),
                        ),
                      ),
                    // 与临时背景和截图的 Positioned 区分，交接时保留编辑器状态。
                    Opacity(opacity: _content.transform(value), child: child),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 子树第一次真正绘制（不在 offstage 里）后，在该帧结束时回调一次。
/// 回调晚于绘制一帧落地：起点元素与接替画面在同一帧里叠放过渡，
/// 不会出现两者都不在屏上的空白帧
class _FirstPaintNotifier extends SingleChildRenderObjectWidget {
  const _FirstPaintNotifier({required this.onFirstPaint, super.child});

  final VoidCallback onFirstPaint;

  @override
  _RenderFirstPaintNotifier createRenderObject(BuildContext context) =>
      _RenderFirstPaintNotifier(onFirstPaint);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFirstPaintNotifier renderObject,
  ) {
    renderObject.onFirstPaint = onFirstPaint;
  }
}

class _RenderFirstPaintNotifier extends RenderProxyBox {
  _RenderFirstPaintNotifier(this.onFirstPaint);

  VoidCallback onFirstPaint;
  bool _fired = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_fired) return;
    _fired = true;
    final callback = onFirstPaint;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }
}

class _SheetShapeClipper extends CustomClipper<Path> {
  const _SheetShapeClipper(this.shape);

  final ui.RSuperellipse shape;

  @override
  Path getClip(Size size) => Path()..addRSuperellipse(shape);

  @override
  bool shouldReclip(_SheetShapeClipper oldClipper) => oldClipper.shape != shape;
}

/// 显示底部弹窗，支持快捷键与拖动关闭拦截。
Future<T?> showAppBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  Color? barrierColor,
  bool isScrollControlled = false,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,

  /// 下拉关闭也遵守内容中的 PopScope。
  bool respectPopScopeOnDrag = false,
  bool? showDragHandle,
  bool useSafeArea = true,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,

  /// 在路由卸载时同步释放调用方持有的转场资源，包括导航器被整体销毁。
  VoidCallback? onDisposed,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
  ShortcutSurfaceConfig? shortcutSurface,
  bool suspendDynamicContent = true,
}) {
  final NavigatorState navigator = Navigator.of(
    context,
    rootNavigator: useRootNavigator,
  );

  final route = _AppModalBottomSheetRoute<T>(
    builder: builder,
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
    isScrollControlled: isScrollControlled,
    barrierLabel:
        barrierLabel ??
        ControlLocalizations.of(context).modalBarrierDismissLabel,
    modalBarrierColor: barrierColor ?? FluxTheme.of(context).sheetBarrierColor,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    respectPopScopeOnDrag: respectPopScopeOnDrag,
    showDragHandle: showDragHandle,
    backgroundColor: backgroundColor,
    elevation: elevation,
    shape: shape,
    clipBehavior: clipBehavior,
    constraints: constraints,
    settings: routeSettings,
    transitionAnimationController: transitionAnimationController,
    onDisposed: onDisposed,
    anchorPoint: anchorPoint,
    useSafeArea: useSafeArea,
    sheetAnimationStyle: sheetAnimationStyle,
  );

  return _pushOverlayRoute(
    context: context,
    navigator: navigator,
    route: route,
    suspendDynamicContent: suspendDynamicContent,
    shortcutSurface: shortcutSurface,
  );
}

class _AppModalBottomSheetRoute<T> extends InteractionModalBottomSheetRoute<T> {
  final VoidCallback? onDisposed;
  final bool respectPopScopeOnDrag;

  _AppModalBottomSheetRoute({
    required super.builder,
    super.capturedThemes,
    super.barrierLabel,
    super.backgroundColor,
    super.elevation,
    super.shape,
    super.clipBehavior,
    super.constraints,
    super.modalBarrierColor,
    super.isDismissible,
    super.enableDrag,
    super.showDragHandle,
    required super.isScrollControlled,
    super.settings,
    super.transitionAnimationController,
    super.anchorPoint,
    super.useSafeArea,
    super.sheetAnimationStyle,
    this.onDisposed,
    this.respectPopScopeOnDrag = false,
  });

  @override
  bool didPop(T? result) {
    if (respectPopScopeOnDrag &&
        controller?.status == AnimationStatus.reverse &&
        popDisposition == RoutePopDisposition.doNotPop) {
      // 下拉关闭已经启动退场，恢复高度并在导航锁释放后通知内容确认。
      controller?.forward();
      Future.microtask(() {
        if (isCurrent) onPopInvokedWithResult(false, result);
      });
      return false;
    }
    return super.didPop(result);
  }

  @override
  void dispose() {
    onDisposed?.call();
    super.dispose();
  }
}

class _AppRawDialogRoute<T> extends PopupRoute<T> with InterruptibleRoute<T> {
  final RoutePageBuilder pageBuilder;
  final RouteBarrierBuilder? barrierBuilder;
  final PredictiveBackModalStyle predictiveBackStyle;
  @override
  final bool barrierDismissible;
  @override
  final String? barrierLabel;
  @override
  final Color barrierColor;
  @override
  final Duration transitionDuration;
  @override
  final Duration reverseTransitionDuration;
  final RouteTransitionsBuilder? _transitionBuilder;
  final VoidCallback? onDisposed;

  _AppRawDialogRoute({
    required this.pageBuilder,
    this.barrierBuilder,
    this.predictiveBackStyle = PredictiveBackModalStyle.dialog,
    required this.barrierDismissible,
    this.barrierLabel,
    required this.barrierColor,
    required this.transitionDuration,
    Duration? reverseTransitionDuration,
    this._transitionBuilder,
    super.settings,
    this.onDisposed,
  }) : reverseTransitionDuration =
           reverseTransitionDuration ?? transitionDuration;

  /// 遮罩单独合成，预测返回时只缩放预览，点击和语义仍交给系统遮罩。
  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    final builder = barrierBuilder;
    if (builder == null) return barrier;
    return Builder(
      builder: (context) => builder(
        context,
        RouteBarrierDetails(
          animation: animation!,
          barrierColor: barrierColor,
          barrierLabel: barrierLabel,
          barrierDismissible: barrierDismissible,
        ),
        barrier,
      ),
    );
  }

  @override
  bool get popGestureEnabled => barrierDismissible && super.popGestureEnabled;

  @override
  void dispose() {
    onDisposed?.call();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return pageBuilder(context, animation, secondaryAnimation);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final content = RouteContentInteraction(route: this, child: child);
    return wrapPredictiveBackForModalRoute(
      route: this,
      style: predictiveBackStyle,
      child: RouteInputGate(
        route: this,
        child: _transitionBuilder != null
            ? _transitionBuilder(
                context,
                animation,
                secondaryAnimation,
                content,
              )
            : FadeTransition(
                opacity: CurvedAnimation(
                  parent: animation,
                  curve: Curves.linear,
                ),
                child: content,
              ),
      ),
    );
  }
}
