import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'bar_action_dock.dart';
import 'bar_blur_host.dart';
import 'bar_menu_anchor.dart';
import 'bar_region.dart';
import 'bar_toolbar.dart';
import 'bar_variable_blur.dart' show BarTint;
import 'flux_bar_actions.dart';
import 'flux_bar_theme.dart';
import 'flux_bar_transition.dart';
import 'flux_button.dart';
import 'flux_button_style.dart';
import 'flux_edge_border.dart';
import 'flux_icon_button.dart';
import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'blur_settings.dart';
import 'flux_blur_surface.dart';
import 'motion.dart';
import 'page_background.dart';

export 'bar_action_dock.dart' show FluxBarActionDock, FluxBarDockFrame;

/// 组合顶栏将自身的背景模式提供给页面布局，避免包装后丢失正文遮挡规则。
abstract interface class FluxBarWithBackground implements PreferredSizeWidget {
  FluxBarBackground? get backgroundMode;
}

/// 工具栏对背后内容的处理，与按钮分组、标题和导航行为无关。
enum FluxBarBackground {
  solid,
  blur,
  translucent,

  /// 只让底色在栏下缘逐渐透明，保留背景细节，不取样正文。
  gradient;

  /// 这两种背景由整条栏统一衔接正文，不能在末端再叠加分隔线。
  bool get hasFadingEdge => this == blur || this == gradient;

  bool usesFadingEdge(BuildContext context) =>
      hasFadingEdge && showsContentBehind(context);

  /// 有效模糊自行衔接正文。关闭模糊或高对比度下仍允许实色栏显示分隔线。
  bool usesBlur(BuildContext context) =>
      this == blur && showsContentBehind(context);

  /// 绘制范围与实际使用的材质一致，实色回退时无需额外绘制栏下的列表。
  bool showsContentBehind(BuildContext context) {
    if (this == solid || MediaQuery.highContrastOf(context)) return false;
    return this != blur ||
        BlurSettingsScope.of(context).allowsBlur(highContrast: false);
  }
}

/// 页面顶栏、面板标题和悬浮工具行共用的背景。由宿主决定哪些内容可滚到栏后。
class FluxBarSurface extends StatelessWidget {
  const FluxBarSurface({
    super.key,
    required FluxBarBackground? mode,
    this.scrolledUnder = true,
    this.backdropRadius,
    this.fadeBottom = false,
    this.illustrated = false,
    this.highlightActions = false,
    this.color,
    this.elevation = 0,
    this.shadowColor,
    this.surfaceTintColor,
    required this.child,
  }) : assert(!illustrated || mode == FluxBarBackground.solid),
       _mode = mode;

  /// 回顶时渐隐区随背景淡出，前景与命中范围始终保留。
  final bool scrolledUnder;
  final FluxBarBackground? _mode;

  /// 由宿主统一绘制底色（如折叠大标题）时传空值，只保留前景。
  FluxBarBackground? get mode => switch (_mode) {
    null || FluxBarBackground.gradient => _mode,
    _ => scrolledUnder ? _mode : FluxBarBackground.solid,
  };

  /// 磨砂采样的局部轮廓，随宿主边缘变化。前景和操作热区不参与裁切。
  final BorderRadiusGeometry? backdropRadius;

  /// 栏下允许绘制渐隐区。没有可变半径采样时，按本地坐标淡出同样的范围。
  final bool fadeBottom;

  /// 实色栏用对齐页面的插画遮住正文，只有操作组在插画上增加轻高光。
  final bool illustrated;

  /// 固定工具栏可单独开启前景高光，无需采样背后内容。
  final bool highlightActions;
  final Color? color;
  final double elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;

  final Widget child;

  /// 栏内的标签行把下边界交给外层栏面，避免滚动时叠线或盖住渐变。
  static bool containsBar(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_BarMaterial>() != null;

  /// 子控件跟随外层的实际材质，避免重新判断滚动位置或叠加模糊。
  static bool blurActiveOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BarMaterial>()?.blur ?? false;

  /// 仅操作组在插画上补半强度高光，搜索框和分段轨道沿用原有进度。
  static double edgeProgressOf(BuildContext context, {bool action = false}) {
    final host = context.dependOnInheritedWidgetOfExactType<_BarMaterial>();
    final progress = host?.edgeProgress ?? 0.0;
    if (action && host?.illustrated == true && progress < .5) return .5;
    return progress;
  }

  Widget _foreground(BuildContext context) {
    final blur = mode?.usesBlur(context) ?? false;
    // 折叠栏的透明内层直接沿用外层进度，避免对同一次吸顶做两次缓动。
    // 外壳保持稳定，首页切换透明与模糊时不重建操作区。
    return TweenAnimationBuilder<double>(
      tween: Tween(end: blur || highlightActions ? 1.0 : 0.0),
      curve: FluxMotion.controlCurve,
      duration: isReducedMotionEnabled(context)
          ? Duration.zero
          : FluxMotion.controlDuration,
      builder: (context, progress, content) {
        final host = mode == null
            ? context.dependOnInheritedWidgetOfExactType<_BarMaterial>()
            : null;
        return _BarMaterial(
          blur: host?.blur ?? blur,
          illustrated: host?.illustrated ?? illustrated,
          edgeProgress: host?.edgeProgress ?? progress.clamp(0.0, 1.0),
          child: content!,
        );
      },
      child: child,
    );
  }

  Widget _background(BuildContext context) {
    final theme = FluxTheme.of(context);
    if (illustrated) {
      return PageBackdrop(
        child: ColoredBox(
          color: theme.colorScheme.surface.withValues(alpha: .22),
        ),
      );
    }
    final fill = Color.alphaBlend(
      color ?? theme.colors.surface,
      theme.colors.surface,
    );
    final fadeBlur = fadeBottom && (_mode?.usesBlur(context) ?? false);
    if (fadeBlur || mode!.showsContentBehind(context)) {
      if (mode == FluxBarBackground.gradient) {
        return TweenAnimationBuilder<double>(
          tween: Tween(end: scrolledUnder ? 1.0 : 0.0),
          duration: isReducedMotionEnabled(context)
              ? Duration.zero
              : FluxMotion.controlDuration,
          curve: FluxMotion.controlCurve,
          builder: (context, opacity, _) {
            if (opacity == 0) return const AbsorbPointer();
            return BarGradientBackdrop.mask(
              tint: fill.withValues(alpha: opacity),
              radius: backdropRadius,
            );
          },
        );
      }
      if (mode == FluxBarBackground.translucent) {
        // 单层遮色保留底图的细节，正文滚到标题下方时也有足够对比度。
        return ColoredBox(
          color: fill.withValues(
            alpha: theme.brightness == Brightness.dark ? .66 : .72,
          ),
        );
      }
      // 截取一次整个栏。前景在滤镜外，不对文字和每个按钮分别采样。
      const recipe = FluxBlurRecipe.toolbar;
      final sigma =
          (recipe.blurSigmaPx / MediaQuery.devicePixelRatioOf(context)).clamp(
            0.0,
            14.0,
          );
      final radius = backdropRadius;
      final host = BarBlurScope.maybeOf(context);
      final filter = ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: host == null && !fadeBottom
            ? ui.TileMode.clamp
            : ui.TileMode.mirror,
      );
      final tint = BarTint.colorFor(theme);
      if (fadeBlur) {
        // 直接调节背景的覆盖度。外包 Opacity 会隔离其背后的列表，
        // 在部分渲染后端读到透明底，回顶时出现一帧空白。
        return TweenAnimationBuilder<double>(
          tween: Tween(end: scrolledUnder ? 1.0 : 0.0),
          duration: isReducedMotionEnabled(context)
              ? Duration.zero
              : const Duration(milliseconds: 100),
          builder: (context, progress, _) {
            if (!scrolledUnder && progress == 0) return ColoredBox(color: fill);
            // 倒序列表首屏就可能铺满栏后。实色在滤镜上方渐隐，
            // 避免从零强度的模糊直接透出清晰正文，回顶反向交接。
            return Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                BarBackdrop(
                  program: host?.program,
                  filter: filter,
                  tint: tint,
                  radius: radius,
                  opacity: progress,
                ),
                if (progress < 1)
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: fill.withValues(alpha: 1 - progress),
                      shape: radius == null
                          ? const RoundedRectangleBorder()
                          : RoundedSuperellipseBorder(borderRadius: radius),
                    ),
                  ),
              ],
            );
          },
        );
      }
      final backdrop = BackdropFilter(
        filter: filter,
        child: ColoredBox(color: tint),
      );
      // 背景滤镜会切换绘制目标。把轮廓直接交给滤镜前的最后一次裁切，
      // 避免依赖滚动内容绘制前的祖先裁切在切换后完整恢复。
      if (radius != null) {
        return ClipRSuperellipse(borderRadius: radius, child: backdrop);
      }
      return host == null
          ? ClipRect(child: backdrop)
          : BarBackdrop(program: host.program, filter: filter, tint: tint);
    }
    return elevation == 0
        ? ColoredBox(color: fill)
        : FluxSurface(
            color: fill,
            elevation: elevation,
            shadowColor: shadowColor,
            surfaceTintColor: surfaceTintColor,
            child: null,
          );
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    clipBehavior: Clip.none,
    children: [
      // 固定前景在树中的位置，切换材质不打断输入、长按与焦点。
      Positioned.fill(
        child: mode == null ? const SizedBox.shrink() : _background(context),
      ),
      _foreground(context),
    ],
  );
}

class _BarMaterial extends InheritedWidget {
  const _BarMaterial({
    required this.blur,
    required this.illustrated,
    required this.edgeProgress,
    required super.child,
  });
  final bool blur;
  final bool illustrated;
  final double edgeProgress;

  @override
  bool updateShouldNotify(_BarMaterial oldWidget) =>
      blur != oldWidget.blur ||
      illustrated != oldWidget.illustrated ||
      edgeProgress != oldWidget.edgeProgress;
}

/// 顶栏和面板共用的操作区。单个图标与多个操作使用相同高度，
/// 搜索、吸顶和切换背景材质都不会改变它的尺寸。
class FluxBarActionGroup extends StatelessWidget {
  const FluxBarActionGroup({
    super.key,
    this.extent,
    this.color,
    this.side,
    this.dock,
    this.sheet = false,
    required this.child,
  });

  factory FluxBarActionGroup.actions(
    List<Widget> actions, {
    Color? color,
    BarSide? side,
    bool sheet = false,
  }) {
    assert(actions.isNotEmpty);
    return FluxBarActionGroup(
      color: color,
      side: side,
      dock: actions.length > 1 && actions.first is FluxBarActionDock
          ? (actions.first as FluxBarActionDock).frame
          : null,
      sheet: sheet,
      child: actions.length == 1
          ? actions.single
          : Row(mainAxisSize: MainAxisSize.min, children: actions),
    );
  }

  static const double inset = 12;
  static Color backgroundOf(BuildContext context) => FluxTheme.of(context)
      .colorScheme
      .surfaceContainerHigh
      .withValues(alpha: MediaQuery.highContrastOf(context) ? 1 : .8);
  static double iconSizeFor(double target) =>
      target >= FluxSpacing.touchTarget ? 22 : 20;

  /// 带进度等自定义内容的文字操作也沿用顶栏的字号和留白。
  static FluxButtonStyle textButtonStyleOf(
    BuildContext context, {
    double? extent,
  }) {
    final theme = FluxTheme.of(context);
    final size = extent ?? theme.density.minTarget;
    return FluxButtonStyle.fixed(
      minimumSize: Size(size * 1.5, size),
      padding: EdgeInsets.symmetric(horizontal: size / 3),
      textStyle: theme.text.rowTitle.copyWith(fontWeight: FontWeight.normal),
    );
  }

  /// 与邻近的固定高度控件对齐时使用，例如首页可折叠的搜索入口。
  final double? extent;
  final Animation<FluxBarDockFrame>? dock;
  final BarSide? side;
  final bool sheet;
  final Color? color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final size = extent ?? theme.density.minTarget;
    final shape = RoundedSuperellipseBorder(
      borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
    );
    final local = FluxButtonTheme.maybeOf(context);
    final icon = (local?.icon ?? const FluxButtonStyle()).copyWith(
      iconSize:
          local?.icon?.iconSize ?? WidgetStatePropertyAll(iconSizeFor(size)),
      shape: WidgetStatePropertyAll(theme.shapes.circle() as OutlinedBorder),
    );
    // 单独的文字操作为短标签留出两侧空间，长标签按内容自然加宽。
    final plain = switch (child) {
      FluxButton(variant: FluxButtonVariant.plain, icon: null, child: Text()) =>
        textButtonStyleOf(context, extent: size)
            .copyWith(shape: WidgetStatePropertyAll(shape))
            .merge(theme.buttons.plain)
            .merge(local?.plain),
      _ => (local?.plain ?? const FluxButtonStyle()).copyWith(
        minimumSize: WidgetStatePropertyAll(Size.square(size)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 12),
        ),
        shape: WidgetStatePropertyAll(shape),
      ),
    };
    // 带自身底色的主操作独占这一格，不在外面再铺一层底。
    final variant = switch (child) {
      FluxButton(:final variant) || FluxIconButton(:final variant) => variant,
      _ => FluxButtonVariant.plain,
    };
    final faceHeight = size.clamp(0.0, BarMenuAnchor.maxVisualExtent);
    final standalone = variant != FluxButtonVariant.plain;
    FluxButtonStyle? actionStyle(
      FluxButtonVariant type,
      FluxButtonStyle? style,
    ) => variant != type
        ? style
        : (style ?? const FluxButtonStyle()).copyWith(
            minimumSize: WidgetStatePropertyAll(Size(64, faceHeight)),
            shape: WidgetStatePropertyAll(shape),
          );
    final content = FluxButtonTheme(
      icon: standalone
          ? icon.copyWith(
              fixedSize: WidgetStatePropertyAll(Size.square(faceHeight)),
            )
          : icon,
      plain: plain,
      filled: actionStyle(FluxButtonVariant.filled, local?.filled),
      tonal: actionStyle(FluxButtonVariant.tonal, local?.tonal),
      outlined: actionStyle(FluxButtonVariant.outlined, local?.outlined),
      child: BarButtonScope(child: Center(widthFactor: 1, child: child)),
    );
    final bar = FluxBarTheme.of(context);
    final fill = color ?? backgroundOf(context);
    final mode = BarModeMotion.of(context);
    final foreground =
        bar.titleTextStyle?.color ??
        bar.foregroundColor ??
        theme.colors.foreground;
    final actions = FluxBarActions.maybeForegroundOf(context) != null
        ? content
        : FluxBarActions(
            foregroundColor: foreground,
            child: IconTheme.merge(
              data: IconThemeData(color: foreground),
              child: content,
            ),
          );
    final icons = standalone ? actions : mode?.icons(actions) ?? actions;
    final face = standalone
        ? icons
        : Builder(
            builder: (context) => BarMenuAnchor(
              color: fill,
              dock: dock,
              shape: FluxEdgeBorder.resolve(
                context,
                borderRadius: shape.borderRadius,
                surface: color,
                intensity: FluxBarSurface.edgeProgressOf(context, action: true),
              ),
              child: icons,
            ),
          );
    final motion = side == null ? null : FluxPageBarTransition.of(context);
    final group =
        motion?.action(face, side!, sheet: sheet, identity: child) ?? face;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: size,
        minHeight: size,
        maxHeight: size,
      ),
      child:
          mode?.group(
            group,
            standalone: standalone,
            anchor: side == BarSide.trailing
                ? AlignmentDirectional.centerEnd.resolve(
                    Directionality.of(context),
                  )
                : Alignment.center,
          ) ??
          group,
    );
  }
}
