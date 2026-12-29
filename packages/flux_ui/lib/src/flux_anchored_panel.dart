import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_control_labels.dart';
import 'flux_menu.dart';
import 'flux_surface.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'route_interaction.dart';

/// 在 [context] 所在控件下方打开说明或少量选项，空间不足时翻到上方。
/// 默认对齐控件末端，标题旁的入口可用 [alignToStart] 对齐起始边。
///
/// 内容按自然高度排版，自行给出内边距。外壳负责限高和滚动，关闭时用
/// [builder] 收到的上下文返回选中值。透明遮罩拦下外部点击，避免误触下层。
Future<T?> showFluxAnchoredPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double width = 320,
  double maxHeight = 480,
  String? semanticLabel,
  bool alignToStart = false,
  bool useRootNavigator = true,
}) {
  assert(width > 0 && maxHeight > 0);
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final overlay = navigator.overlay?.context.findRenderObject();
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize || overlay is! RenderBox) {
    return Future<T?>.value();
  }
  // 缩放窗口时按浮层坐标重新定位。入口因分栏变化被卸载时保留最后的位置。
  Rect readAnchor() => Rect.fromPoints(
    box.localToGlobal(Offset.zero, ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );
  var anchor = readAnchor();
  final localizations = FluxControlLabels.maybeOf(context);
  return navigator.push<T>(
    _AnchoredPanelRoute<T>(
      anchor: () {
        if (box.attached && box.hasSize) anchor = readAnchor();
        return anchor;
      },
      width: width,
      maxHeight: maxHeight,
      semanticLabel: semanticLabel ?? localizations?.menu,
      barrierLabel: localizations?.dismissMenu ?? localizations?.dismiss,
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      direction: Directionality.of(context),
      alignToStart: alignToStart,
      reduced: isReducedMotionEnabled(context),
    ),
  );
}

class _AnchoredPanelRoute<T> extends PopupRoute<T> with InterruptibleRoute<T> {
  _AnchoredPanelRoute({
    required this.anchor,
    required this.width,
    required this.maxHeight,
    required this.semanticLabel,
    required this.barrierLabel,
    required this.builder,
    required this.themes,
    required this.direction,
    required this.alignToStart,
    required this.reduced,
  }) : super(
         requestFocus: true,
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
       );

  final Rect Function() anchor;
  final double width;
  final double maxHeight;
  final String? semanticLabel;
  final WidgetBuilder builder;
  final CapturedThemes themes;
  final TextDirection direction;
  final bool alignToStart;
  final bool reduced;

  @override
  final String? barrierLabel;
  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration =>
      reduced ? Duration.zero : const Duration(milliseconds: 150);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final insets =
        MediaQuery.paddingOf(context) +
        MediaQuery.viewInsetsOf(context) +
        const EdgeInsets.all(8);
    return Padding(
      padding: insets,
      child: LayoutBuilder(
        builder: (_, constraints) {
          final source = anchor();
          return CustomSingleChildLayout(
            delegate: _PanelLayout(
              source.shift(-insets.topLeft),
              width,
              maxHeight,
              alignLeft: direction == TextDirection.ltr
                  ? alignToStart
                  : !alignToStart,
            ),
            child: themes.wrap(
              Directionality(
                textDirection: direction,
                child: Semantics(
                  container: true,
                  scopesRoute: true,
                  namesRoute: true,
                  label: semanticLabel,
                  explicitChildNodes: true,
                  child: FadeTransition(
                    opacity: animation,
                    child: Builder(builder: _buildSurface),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSurface(BuildContext context) {
    final menu = FluxMenuStyle.of(context);
    final theme = FluxTheme.of(context);
    final scheme = FluxTheme.of(context).colorScheme;
    // 默认菜单与设置行共用底色。浮层跨越多行时用更亮的表面区分边界，
    // 主题已经单独指定菜单色时沿用该颜色。
    final surface = menu.color == null || menu.color == theme.colors.panel
        ? theme.brightness == Brightness.dark
              ? scheme.surfaceContainerHigh
              : scheme.surfaceContainerLowest
        : menu.color;
    return FluxSurface(
      kind: FluxSurfaceKind.panel,
      color: surface,
      shape:
          menu.shape ??
          RoundedSuperellipseBorder(
            borderRadius: theme.shapes.borderRadius(16),
          ),
      elevation: menu.panelElevation,
      shadowColor: menu.shadowColor,
      surfaceTintColor: menu.surfaceTintColor ?? FluxSwatches.transparent,
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(child: Builder(builder: builder)),
    );
  }
}

class _PanelLayout extends SingleChildLayoutDelegate {
  const _PanelLayout(
    this.anchor,
    this.width,
    this.maxHeight, {
    required this.alignLeft,
  });

  final Rect anchor;
  final bool alignLeft;
  final double width;
  final double maxHeight;
  static const _gap = 6.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final above = anchor.top - _gap;
    final below = constraints.maxHeight - anchor.bottom - _gap;
    final available = math.max(above, below);
    // 极矮窗口允许覆盖入口，确保至少能看到一行可操作内容。
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      maxHeight: math.min(
        maxHeight,
        available < 48 ? constraints.maxHeight : available,
      ),
    ).enforce(constraints.loosen());
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = alignLeft ? anchor.left : anchor.right - childSize.width;
    final below = anchor.bottom + _gap;
    final y = below + childSize.height <= size.height
        ? below
        : anchor.top - _gap - childSize.height;
    return Offset(
      x.clamp(0.0, size.width - childSize.width),
      y.clamp(0.0, size.height - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_PanelLayout oldDelegate) =>
      anchor != oldDelegate.anchor ||
      alignLeft != oldDelegate.alignLeft ||
      width != oldDelegate.width ||
      maxHeight != oldDelegate.maxHeight;
}
