import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'action_group_outline.dart';
import 'control_press.dart';
import 'floating_bar_metrics.dart';
import 'flux_blur_surface.dart';
import 'flux_button_style.dart';
import 'flux_glyph.dart';
import 'flux_icon_button.dart';
import 'flux_menu.dart';
import 'flux_motion.dart';
import 'flux_popup_menu.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 操作按调用方的优先级排列。菜单和工具栏始终读取同一项的状态和回调。
@immutable
class FluxToolbarAction {
  const FluxToolbarAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.selected,
    this.key,
  });
  final String label;
  final Widget icon;
  final VoidCallback? onPressed;
  final bool? selected;
  final Key? key;
}

double _main(Size size, Axis axis) =>
    axis == Axis.horizontal ? size.width : size.height;

// 按实际字体和系统字号计算最小热区，余量在排版时分给左右留白。
Size _actionSize(
  BuildContext context,
  String label,
  bool showLabels, {
  bool floating = false,
}) {
  final theme = FluxTheme.of(context);
  final target = theme.density.minTarget;
  if (!showLabels) return Size.square(target);
  final style = DefaultTextStyle.of(context).style.merge(
    floating ? FloatingBarMetrics.labelStyle(context) : theme.text.detail,
  );
  final painter = TextPainter(
    text: TextSpan(
      text: label,
      style: MediaQuery.boldTextOf(context)
          ? style.copyWith(fontWeight: FontWeight.bold)
          : style,
    ),
    textDirection: Directionality.of(context),
    textScaler: floating
        ? TextScaler.noScaling
        : MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width.ceilToDouble();
  final height = painter.height.ceilToDouble();
  painter.dispose();
  if (floating) {
    final requiredWidth = width + 2 * FloatingBarMetrics.overhang;
    return Size(
      requiredWidth.clamp(target, FloatingBarMetrics.itemWidth),
      FloatingBarMetrics.height(
        context,
        lines: requiredWidth > FloatingBarMetrics.itemWidth ? 2 : 1,
      ),
    );
  }
  return Size(math.max(target, width + 16), math.max(target, height + 28));
}

/// 复用单图标按钮的焦点、提示、选中与禁用颜色，外层只朗读一次操作名。
class _LabeledIcon extends StatelessWidget {
  const _LabeledIcon(this.icon, this.label, {required this.floating});
  final Widget icon;
  final String label;
  final bool floating;

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        SizedBox.square(
          dimension: floating ? FloatingBarMetrics.iconSize : 24,
          child: icon,
        ),
        if (!floating) const SizedBox(height: 2),
        Flexible(
          child: Padding(
            padding: floating
                ? const EdgeInsets.symmetric(
                    horizontal: FloatingBarMetrics.overhang,
                  )
                : EdgeInsets.zero,
            child: Text(
              label,
              maxLines: floating ? 2 : 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              textScaler: floating ? TextScaler.noScaling : null,
              style:
                  (floating
                          ? FloatingBarMetrics.labelStyle(context)
                          : FluxTheme.of(context).text.detail)
                      .copyWith(color: IconTheme.of(context).color),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 背景越过分格的部分仅用于绘制，手势、焦点、菜单锚点仍然属于原按钮。
class _ActionFeedback extends StatefulWidget {
  const _ActionFeedback({
    required this.enabled,
    required this.insets,
    required this.child,
  });

  final bool enabled;
  final EdgeInsets insets;
  final Widget child;

  @override
  State<_ActionFeedback> createState() => _ActionFeedbackState();
}

class _ActionFeedbackState extends State<_ActionFeedback>
    with SingleTickerProviderStateMixin {
  late final _press = ControlPress(
    this,
    spring: FloatingBarMetrics.pressEnter,
    releaseSpring: FloatingBarMetrics.pressExit,
    feedbackWhenReduced: true,
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final shape = RoundedSuperellipseBorder(
      borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
    );
    final reduced = isReducedMotionEnabled(context);
    _press.reduced = reduced;
    return _press.listen(
      context,
      enabled: widget.enabled,
      child: AnimatedBuilder(
        animation: _press.motion,
        builder: (_, child) {
          final progress = _press.motion.value.clamp(0.0, 1.0);
          final pressed = _press.pressed;
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              // 底色透明时也保留缩放起点，首次按下才能从完整轮廓收紧。
              Positioned(
                left: widget.insets.left,
                right: widget.insets.right,
                top: widget.insets.top,
                bottom: widget.insets.bottom,
                child: IgnorePointer(
                  child: AnimatedScale(
                    scale: pressed ? FloatingBarMetrics.pressedScale : 1,
                    duration: reduced
                        ? Duration.zero
                        : FloatingBarMetrics.scaleDuration(pressed),
                    curve: FloatingBarMetrics.scaleCurve,
                    child: progress == 0
                        ? null
                        : DecoratedBox(
                            decoration: ShapeDecoration(
                              shape: shape,
                              color: Color.lerp(
                                null,
                                FloatingBarMetrics.pressedColor(theme),
                                progress,
                              ),
                            ),
                          ),
                  ),
                ),
              ),
              AnimatedOpacity(
                opacity: pressed ? FloatingBarMetrics.pressedOpacity : 1,
                duration: reduced
                    ? Duration.zero
                    : FloatingBarMetrics.contentDuration,
                curve: FloatingBarMetrics.contentCurve,
                child: child,
              ),
            ],
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// 先保留省略按钮的热区，其余操作完整显示或移入菜单。
/// 所有项都能放下时，最后一格仍然显示实际操作。
class FluxOverflowActions extends StatelessWidget {
  const FluxOverflowActions({
    super.key,
    required this.actions,
    required this.moreLabel,
    this.moreIcon = const FluxGlyph(FluxGlyphKind.more),
    this.axis = Axis.horizontal,
    this.showLabels = false,
  }) : _barInset = null;

  const FluxOverflowActions._inBar({
    required this.actions,
    required this.moreLabel,
    required this.moreIcon,
    required this.axis,
    required this.showLabels,
    required double? inset,
  }) : _barInset = inset;

  final double? _barInset;
  final List<FluxToolbarAction> actions;
  final String moreLabel;
  final Widget moreIcon;
  final Axis axis;
  final bool showLabels;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final available = bounds.loosen();
        final floating = _barInset != null;
        final menuSize = _actionSize(
          context,
          moreLabel,
          showLabels,
          floating: floating,
        );
        final labels = showLabels && menuSize.height <= bounds.maxHeight;
        final menuLabel = labels && menuSize.width <= bounds.maxWidth;
        final more = menuLabel
            ? menuSize
            : available.constrain(_actionSize(context, moreLabel, false));
        final sizes = <Size>[];
        var remaining = _main(bounds.biggest, axis);
        for (final action in actions) {
          final size = _actionSize(
            context,
            action.label,
            labels,
            floating: floating,
          );
          if (_main(size, axis) > remaining ||
              (labels && !available.isSatisfiedBy(size))) {
            break;
          }
          remaining -= _main(size, axis);
          sizes.add(size);
        }
        // 只有确实发生溢出才为「更多」腾位置，菜单本身也可能有较长的译名。
        while (sizes.isNotEmpty &&
            sizes.length < actions.length &&
            remaining < _main(more, axis)) {
          remaining += _main(sizes.removeLast(), axis);
        }
        final hidden = actions.skip(sizes.length);
        // 窄屏先压缩留白，再收纳操作。长标签只影响本项，不挤宽其余短操作。
        if (hidden.isNotEmpty) remaining -= _main(more, axis);
        final count = sizes.length + (hidden.isNotEmpty ? 1 : 0);
        final theme = FluxTheme.of(context);
        final preferred = floating
            ? FloatingBarMetrics.itemWidth
            : theme.density == FluxDensity.touch
            ? 68.0
            : 64.0;
        // 常规图文入口等分栏宽。译名过长时才让出其他入口的留白。
        final equalWidth = math.min(
          preferred,
          bounds.maxWidth / math.max(1, count),
        );
        final uniform =
            floating &&
            labels &&
            sizes.every((size) => size.width <= equalWidth) &&
            (hidden.isEmpty || more.width <= equalWidth);
        // 两行文字撑高整条工具栏，其他操作仍然占满各自的点击区域。
        final height = sizes.fold<double>(
          hidden.isEmpty ? 0 : more.height,
          (value, size) => math.max(value, size.height),
        );
        Size expand(Size size) {
          if (!labels) return size;
          if (uniform) return Size(equalWidth, height);
          final limit = axis == Axis.horizontal
              ? size.width + remaining / count
              : bounds.maxWidth;
          return Size(
            math.max(size.width, math.min(preferred, limit)),
            floating ? height : size.height,
          );
        }

        // 鼠标悬停、键盘焦点和选中底色沿用按压前的胶囊边界。
        // 横向留白被窄窗口压缩时，反馈也随之内收，按钮热区仍然整格命中。
        final insets = floating && labels
            ? EdgeInsets.symmetric(
                horizontal: FloatingBarMetrics.indicatorInset - _barInset,
                vertical: FloatingBarMetrics.indicatorInset,
              )
            : null;
        final style = insets != null
            ? FluxButtonStyle(
                // 轮廓跟随窗口尺寸同步布局，按压动画由外层独立驱动。
                animationDuration: Duration.zero,
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) =>
                      states.contains(WidgetState.disabled) ||
                          states.contains(WidgetState.selected)
                      ? null
                      : theme.colors.foreground,
                ),
                shape: WidgetStatePropertyAll(
                  ActionGroupOutline(
                    RoundedSuperellipseBorder(
                      borderRadius: theme.shapes.borderRadius(
                        FluxShapes.fullThreshold,
                      ),
                    ),
                    insets.deflateRect,
                  ),
                ),
                overlayColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.pressed)
                      ? FluxSwatches.transparent
                      : null,
                ),
              )
            : null;
        Widget button(Size size, bool enabled, Widget child, {Key? key}) =>
            SizedBox.fromSize(
              key: key,
              size: expand(size),
              child: insets != null
                  ? _ActionFeedback(
                      enabled: enabled,
                      insets: insets,
                      child: child,
                    )
                  : child,
            );
        final labelIconSize = floating ? FloatingBarMetrics.iconSize : 24.0;
        final menuEnabled = hidden.any((action) => action.onPressed != null);
        return Flex(
          direction: axis,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (index, action) in actions.take(sizes.length).indexed)
              button(
                sizes[index],
                action.onPressed != null,
                FluxIconButton(
                  label: action.label,
                  style: style,
                  selected: action.selected,
                  onPressed: action.onPressed,
                  icon: labels
                      ? _LabeledIcon(
                          action.icon,
                          action.label,
                          floating: floating,
                        )
                      : action.icon,
                  iconSize: labels ? labelIconSize : 21,
                  padding: labels ? EdgeInsets.zero : null,
                ),
                key: action.key,
              ),
            if (hidden.isNotEmpty)
              button(
                more,
                menuEnabled,
                FluxMenuButton<FluxToolbarAction>(
                  tooltip: moreLabel,
                  style: style,
                  requestFocus: true,
                  position: FluxMenuPosition.above,
                  offset: const Offset(0, -14),
                  icon: menuLabel
                      ? _LabeledIcon(moreIcon, moreLabel, floating: floating)
                      : moreIcon,
                  iconSize: menuLabel ? labelIconSize : 22,
                  padding: menuLabel
                      ? EdgeInsets.zero
                      : const EdgeInsets.all(8),
                  enabled: menuEnabled,
                  itemBuilder: (_) {
                    final hasChecks = hidden.any((a) => a.selected != null);
                    return [
                      for (final action in hidden) _entry(action, hasChecks),
                    ];
                  },
                  onSelected: (action) => action.onPressed?.call(),
                ),
              ),
          ],
        );
      },
    );
  }

  FluxMenuEntry<FluxToolbarAction> _entry(
    FluxToolbarAction action,
    bool hasChecks,
  ) {
    final content = Row(
      children: [
        if (hasChecks && action.selected == null) const SizedBox(width: 36),
        SizedBox.square(dimension: 20, child: action.icon),
        const SizedBox(width: 12),
        Flexible(child: Text(action.label)),
      ],
    );
    if (action.selected case final checked?) {
      return FluxCheckedMenuItem<FluxToolbarAction>(
        value: action,
        checked: checked,
        enabled: action.onPressed != null,
        child: content,
      );
    }
    return FluxMenuItem<FluxToolbarAction>(
      value: action,
      enabled: action.onPressed != null,
      child: content,
    );
  }
}

/// 上下文工具栏。固定工具优先，剩余空间由 [FluxOverflowActions] 分配。
/// 宿主负责定位和避开键盘、安全区。切换 [visible] 可保留退场过渡。
class FluxFloatingToolbar extends StatelessWidget {
  const FluxFloatingToolbar({
    super.key,
    this.leading,
    required this.actions,
    required this.moreLabel,
    this.moreIcon = const FluxGlyph(FluxGlyphKind.more),
    this.axis = Axis.horizontal,
    this.showLabels = false,
    this.blurred = false,
    this.visible = true,
  }) : child = null;

  /// 只使用工具栏外壳。宿主可放入自定义按钮组、选择器或输入控件。
  const FluxFloatingToolbar.custom({
    super.key,
    required Widget this.child,
    this.blurred = false,
    this.visible = true,
    this.axis = Axis.horizontal,
  }) : leading = null,
       actions = const [],
       moreLabel = '',
       moreIcon = const FluxGlyph(FluxGlyphKind.more),
       showLabels = false;

  final Widget? leading;
  final List<FluxToolbarAction> actions;
  final String moreLabel;
  final Widget moreIcon;
  final Widget? child;

  /// 操作排列方向。自定义内容自行排版，此参数只决定内边距方向。
  final Axis axis;

  /// 在图标下显示操作名称，空间不足的操作收入菜单。
  final bool showLabels;

  /// 只对整条工具栏采样一次背景，高对比度或关闭模糊时使用实色。
  final bool blurred;

  /// 收起时立即交出焦点和命中区域，过渡结束后不再占位。
  final bool visible;

  @override
  Widget build(BuildContext context) {
    if (child == null && actions.isEmpty && leading == null) {
      return const SizedBox.shrink();
    }
    final reduced = isReducedMotionEnabled(context);
    final target = visible ? 1.0 : 0.0;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: target),
      duration: reduced ? Duration.zero : FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
      builder: (_, value, content) {
        final scale = reduced ? target : value;
        if (scale == 0) return const SizedBox.shrink();
        // 直接变换轮廓，避免中间透明层隔断背景采样。
        return Transform.scale(
          scale: scale,
          child: ExcludeFocus(
            excluding: !visible,
            child: ExcludeSemantics(
              excluding: !visible,
              child: IgnorePointer(ignoring: !visible, child: content),
            ),
          ),
        );
      },
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            // 材质与内容平级，切换模糊偏好时不重新挂载工具和焦点。
            Positioned.fill(child: _surface(context)),
            if (showLabels && axis == Axis.horizontal)
              LayoutBuilder(builder: _buildLabeledBar)
            else
              _buildContent(context),
          ],
        ),
      ),
    );
  }

  Widget _buildLabeledBar(BuildContext context, BoxConstraints bounds) {
    final width = math.min(bounds.maxWidth, FloatingBarMetrics.maxWidth);
    // 先压缩两头的装饰留白，再把放不下的操作收入菜单。
    final target = FluxTheme.of(context).density.minTarget;
    final slots = math.min(
      actions.length,
      math.max(1, (width / target).floor()),
    );
    final inset = ((width - slots * target) / 2).clamp(
      0.0,
      FloatingBarMetrics.inset,
    );
    final padding = EdgeInsets.symmetric(horizontal: inset);
    final limit = BoxConstraints(maxWidth: width, maxHeight: bounds.maxHeight);
    return ConstrainedBox(
      constraints: limit,
      child: Padding(
        padding: padding,
        child: _buildActions(context, limit.deflate(padding), inset: inset),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    // 纯图标、竖排与自定义工具使用各自原有的热区与边距。
    final touchLabels =
        showLabels && FluxTheme.of(context).density == FluxDensity.touch;
    final along = touchLabels ? 6.0 : 10.0;
    final across = touchLabels ? 4.0 : 6.0;
    return Padding(
      padding: axis == Axis.horizontal
          ? EdgeInsets.symmetric(horizontal: along, vertical: across)
          : EdgeInsets.symmetric(horizontal: across, vertical: along),
      child: child ?? LayoutBuilder(builder: _buildActions),
    );
  }

  Widget _surface(BuildContext context) {
    if (blurred) {
      return const FluxBlurSurface(
        radius: FluxShapes.fullThreshold,
        recipe: FluxBlurRecipe.toolbar,
        child: SizedBox.expand(),
      );
    }
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
        border: Border.all(color: colors.border.withValues(alpha: .65)),
        boxShadow: theme.popupMenuTheme.panelElevation <= 0
            ? null
            : [
                FluxShadow.regular.decoration(
                  theme.popupMenuTheme.shadowColor ?? colors.shadow,
                ),
              ],
      ),
    );
  }

  Widget _buildActions(
    BuildContext context,
    BoxConstraints bounds, {
    double? inset,
  }) {
    final overflow = FluxOverflowActions._inBar(
      inset: inset,
      actions: actions,
      moreLabel: moreLabel,
      moreIcon: moreIcon,
      axis: axis,
      showLabels: showLabels,
    );
    if (leading == null) return overflow;
    final theme = FluxTheme.of(context);
    final horizontal = axis == Axis.horizontal;
    final available = _main(bounds.biggest, axis);
    final menuExtent = _main(
      _actionSize(context, moreLabel, showLabels, floating: inset != null),
      axis,
    );
    final reserved = actions.isEmpty ? 0.0 : menuExtent + 17;
    // 两个热区也放不下时，整条滚动，保留常驻工具与菜单入口。
    final scrollAll =
        actions.isNotEmpty && available < reserved + theme.density.minTarget;
    final limit = math.max(0.0, available - reserved);
    final tools = Flex(
      direction: axis,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (scrollAll)
          leading!
        else
          ConstrainedBox(
            constraints: horizontal
                ? BoxConstraints(maxWidth: limit)
                : BoxConstraints(maxHeight: limit),
            child: SingleChildScrollView(
              primary: false,
              scrollDirection: axis,
              child: leading,
            ),
          ),
        if (actions.isNotEmpty) ...[
          Padding(
            padding: horizontal
                ? const EdgeInsets.symmetric(horizontal: 8)
                : const EdgeInsets.symmetric(vertical: 8),
            child: ColoredBox(
              color: theme.colors.border,
              child: SizedBox(
                width: horizontal ? 1 : 24,
                height: horizontal ? 24 : 1,
              ),
            ),
          ),
          if (scrollAll)
            SizedBox(
              width: horizontal ? menuExtent : null,
              height: horizontal ? null : menuExtent,
              child: overflow,
            )
          else
            Flexible(child: overflow),
        ],
      ],
    );
    return scrollAll
        ? SingleChildScrollView(
            primary: false,
            scrollDirection: axis,
            child: tools,
          )
        : tools;
  }
}
