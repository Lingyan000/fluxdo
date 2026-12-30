import 'dart:math' as math;
import 'dart:ui' show lerpDouble, SemanticsRole;

import 'package:flutter/widgets.dart';

import 'choice_drag.dart';
import 'flux_bar_surface.dart';
import 'flux_edge_border.dart';
import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_pressable.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';
import 'flux_tooltip.dart';
import 'blur_settings.dart';
import 'motion.dart';

@immutable
class FluxNavigationStyle extends FluxThemeExtension<FluxNavigationStyle> {
  const FluxNavigationStyle({
    this.backgroundColor,
    this.surfaceTintColor,
    this.elevation,
    this.indicatorColor,
    this.indicatorShape,
    this.iconTheme,
    this.labelTextStyle,
  });
  final Color? backgroundColor;
  final Color? surfaceTintColor;
  final double? elevation;
  final Color? indicatorColor;
  final ShapeBorder? indicatorShape;
  final WidgetStateProperty<IconThemeData?>? iconTheme;
  final WidgetStateProperty<TextStyle?>? labelTextStyle;

  @override
  FluxNavigationStyle copyWith({
    Color? backgroundColor,
    Color? surfaceTintColor,
    double? elevation,
    Color? indicatorColor,
    ShapeBorder? indicatorShape,
    WidgetStateProperty<IconThemeData?>? iconTheme,
    WidgetStateProperty<TextStyle?>? labelTextStyle,
  }) => FluxNavigationStyle(
    backgroundColor: backgroundColor ?? this.backgroundColor,
    surfaceTintColor: surfaceTintColor ?? this.surfaceTintColor,
    elevation: elevation ?? this.elevation,
    indicatorColor: indicatorColor ?? this.indicatorColor,
    indicatorShape: indicatorShape ?? this.indicatorShape,
    iconTheme: iconTheme ?? this.iconTheme,
    labelTextStyle: labelTextStyle ?? this.labelTextStyle,
  );

  @override
  FluxNavigationStyle lerp(covariant FluxNavigationStyle? other, double t) =>
      other == null
      ? this
      : FluxNavigationStyle(
          backgroundColor: Color.lerp(
            backgroundColor,
            other.backgroundColor,
            t,
          ),
          surfaceTintColor: Color.lerp(
            surfaceTintColor,
            other.surfaceTintColor,
            t,
          ),
          elevation: lerpDouble(elevation, other.elevation, t),
          indicatorColor: Color.lerp(indicatorColor, other.indicatorColor, t),
          indicatorShape: ShapeBorder.lerp(
            indicatorShape,
            other.indicatorShape,
            t,
          ),
          iconTheme: t < .5 ? iconTheme : other.iconTheme,
          labelTextStyle: t < .5 ? labelTextStyle : other.labelTextStyle,
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxNavigationStyle &&
          backgroundColor == other.backgroundColor &&
          surfaceTintColor == other.surfaceTintColor &&
          elevation == other.elevation &&
          indicatorColor == other.indicatorColor &&
          indicatorShape == other.indicatorShape &&
          iconTheme == other.iconTheme &&
          labelTextStyle == other.labelTextStyle;

  @override
  int get hashCode => Object.hash(
    backgroundColor,
    surfaceTintColor,
    elevation,
    indicatorColor,
    indicatorShape,
    iconTheme,
    labelTextStyle,
  );
}

extension FluxNavigationStyleDefaults on FluxThemeData {
  FluxNavigationStyle get navigationBarTheme =>
      extension<FluxNavigationStyle>() ?? const FluxNavigationStyle();
}

@immutable
class FluxDestination {
  const FluxDestination({
    required this.icon,
    required this.label,
    this.selectedIcon,
    this.id,
  });
  final Object? id;
  final Widget icon;
  final Widget? selectedIcon;
  final String label;
}

/// 让选中图标以当前填充进度继续过渡，快速切换时无需从头播放。
class FluxNavigationIcon extends StatelessWidget {
  const FluxNavigationIcon({
    super.key,
    required this.selected,
    required this.child,
  });

  final bool selected;
  final Widget child;
  static const _duration = Duration(milliseconds: 220);
  static final _curve = FluxMotion.defaultEffects.curveFor(_duration);

  @override
  Widget build(BuildContext context) {
    final fill = selected ? 1.0 : 0.0;
    if (isReducedMotionEnabled(context)) {
      return IconTheme.merge(
        data: IconThemeData(fill: fill),
        child: child,
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: fill),
      duration: _duration,
      curve: _curve,
      builder: (_, value, child) => IconTheme.merge(
        data: IconThemeData(fill: value),
        child: child!,
      ),
      child: child,
    );
  }
}

/// 文字显隐独立于底栏的位置。隐藏文字时仍为所有入口保留朗读名称。
enum FluxNavigationLabelMode { always, selected, never }

/// 两种底栏共用选项、横拖与语义。悬浮时仅胶囊采样背景，贴底时覆盖安全区。
class FluxNavigationBar extends StatelessWidget {
  const FluxNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
    this.labelMode = FluxNavigationLabelMode.always,
    this.floating = false,
    this.destinationLayoutBuilder,
    this.showIndicator = true,
    this.height,
  }) : _minItemWidth = null;

  /// 嵌入工具区，背景和安全区交给外层。空间不足时横滑浏览，点击才选中。
  const FluxNavigationBar.strip({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
    required double minItemWidth,
    this.labelMode = FluxNavigationLabelMode.always,
    this.showIndicator = true,
    this.height,
  }) : assert(minItemWidth > 0),
       _minItemWidth = minItemWidth,
       floating = false,
       destinationLayoutBuilder = null;

  static const compactHeight = 52.0;
  static const floatingMargin = EdgeInsets.fromLTRB(12, 0, 12, 8);
  static const _floatingInset = 6.0;

  /// 与上方的操作按钮共享尺寸，随文字缩放。
  static double extentOf(
    BuildContext context, {
    required bool floating,
    required FluxNavigationLabelMode labelMode,
    double? height,
  }) {
    if (labelMode == FluxNavigationLabelMode.never) {
      return height ?? (floating ? compactHeight : 56);
    }
    return math.max(
      height ?? 56,
      40 + MediaQuery.textScalerOf(context).scale(12) * 1.33,
    );
  }

  static double floatingWidth(int count, FluxNavigationLabelMode labelMode) =>
      (labelMode == FluxNavigationLabelMode.never ? 60.0 : 76.0) * count +
      2 * _floatingInset;

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<FluxDestination> destinations;
  final FluxNavigationLabelMode labelMode;
  final bool floating;
  final double? height;
  final double? _minItemWidth;

  /// 编辑时选中项被提到上层，避免原位留下另一枚选中标记。
  final bool showIndicator;

  /// 编辑模式可以接管等宽入口的排列与拖动，保留原有图文、选中标记和外框。
  final Widget Function(BuildContext context, List<Widget> items)?
  destinationLayoutBuilder;

  @override
  Widget build(BuildContext context) {
    if (destinations.isEmpty) return const SizedBox.shrink();
    final theme = FluxTheme.of(context);
    final style = theme.navigationBarTheme;
    final minItemWidth = _minItemWidth;
    // 只显示选中项时也预留完整行高，切换入口不会改变页面的安全区。
    final showLabels = labelMode != FluxNavigationLabelMode.never;
    final bare = floating && !showLabels;
    final iconSize = bare ? 28.0 : 26.0;
    final extent = extentOf(
      context,
      floating: floating,
      labelMode: labelMode,
      height: height,
    );
    final items = [
      for (final (i, d) in destinations.indexed)
        _Destination(
          index: i,
          item: d,
          selected: i == selectedIndex,
          labelMode: labelMode,
          iconSize: iconSize,
          onTap: () => onDestinationSelected(i),
        ),
    ];
    final editing = destinationLayoutBuilder != null;
    final row = SizedBox(
      height: extent,
      child: ChoiceDrag(
        values: [for (final d in destinations) d.id ?? d.label],
        selectedIndex: selectedIndex,
        onSelected: editing || minItemWidth != null
            ? null
            : onDestinationSelected,
        previewOnDown: true,
        builder: (context, position, child) {
          // 贴底栏直接用图文明暗响应手指，只有显式设置的主题标记参与绘制。
          if (!floating &&
              minItemWidth == null &&
              style.indicatorColor == null) {
            return _PressedDestination(index: position?.round(), child: child);
          }
          final reduced = isReducedMotionEnabled(context);
          final indicator = showIndicator
              ? IgnorePointer(
                  child: _NavigationIndicator(
                    count: destinations.length,
                    index: selectedIndex,
                    preview: position,
                    floating: floating,
                    reduced: reduced,
                  ),
                )
              : null;
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              // 编辑时选中底色和提起的入口共用一条曲线，落位前不叠两层实色。
              if (editing && !reduced)
                AnimatedSwitcher(
                  duration: FluxMotion.controlDuration,
                  switchInCurve: FluxMotion.controlCurve,
                  switchOutCurve: FluxMotion.controlCurve.flipped,
                  child: indicator == null
                      ? null
                      : SizedBox.expand(child: indicator),
                )
              else
                ?indicator,
              child,
            ],
          );
        },
        child:
            destinationLayoutBuilder?.call(context, items) ??
            Semantics(
              role: SemanticsRole.tabBar,
              container: true,
              explicitChildNodes: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final item in items) Expanded(child: item)],
              ),
            ),
      ),
    );

    if (minItemWidth != null) {
      return _NavigationStrip(
        index: selectedIndex,
        count: destinations.length,
        minItemWidth: minItemWidth,
        child: row,
      );
    }
    final blur = FluxBarBackground.blur.usesBlur(context);
    if (!floating) {
      final content = SafeArea(top: false, child: row);
      if (blur) {
        return FluxBarSurface(mode: FluxBarBackground.blur, child: content);
      }
      return FluxSurface(
        color: style.backgroundColor ?? theme.colorScheme.surfaceContainer,
        surfaceTintColor: style.surfaceTintColor,
        elevation: style.elevation ?? 0,
        child: content,
      );
    }

    // 纯图标每项 48 加 12 间隔，旁边的空隙也平分给触控热区。
    // 有标签时略放宽，极窄屏幕优先保留入口，再压缩装饰留白。
    final width = floatingWidth(destinations.length, labelMode);
    final radius = theme.shapes.borderRadius(FluxShapes.fullThreshold);
    final shape = RoundedSuperellipseBorder(borderRadius: radius);
    final surface = theme.colorScheme.surfaceContainerHigh;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: _floatingInset),
      child: row,
    );
    final shell = ClipRSuperellipse(
      borderRadius: radius,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: FluxEdgeBorder.resolve(
            context,
            borderRadius: radius,
            surface: surface,
            intensity: blur ? 1 : 0,
          ),
        ),
        child: FluxBarSurface(
          mode: FluxBarBackground.blur,
          color: surface,
          backdropRadius: radius,
          child: editing ? const SizedBox.expand() : content,
        ),
      ),
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: floatingMargin,
        child: Align(
          alignment: Alignment.bottomCenter,
          heightFactor: 1,
          child: SizedBox(
            width: width,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: shape,
                shadows: BlurSettingsScope.of(context).shadows
                    ? [FluxShadow.floating.decoration(theme.colors.shadow)]
                    : null,
              ),
              // 编辑时只有底色和高光需要裁切，提起的入口可以越过顶边。
              child: editing
                  ? Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(child: shell),
                        content,
                      ],
                    )
                  : shell,
            ),
          ),
        ),
      ),
    );
  }
}

class _NavigationStrip extends StatefulWidget {
  const _NavigationStrip({
    required this.index,
    required this.count,
    required this.minItemWidth,
    required this.child,
  });

  final int index;
  final int count;
  final double minItemWidth;
  final Widget child;

  @override
  State<_NavigationStrip> createState() => _NavigationStripState();
}

class _NavigationStripState extends State<_NavigationStrip> {
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_NavigationStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reveal(animate: true);
      });
    }
  }

  // 仅在选项或视口变化时补齐被裁切的格子，不打断用户横滑浏览。
  void _reveal({bool animate = false}) {
    if (!_scroll.hasClients || widget.index < 0) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) return;
    final start = widget.index * widget.minItemWidth;
    final end = start + widget.minItemWidth;
    final width = position.viewportDimension;
    if (start >= position.pixels && end <= position.pixels + width) return;
    final offset = ((start + end - width) / 2).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (!animate || isReducedMotionEnabled(context)) {
      _scroll.jumpTo(offset);
    } else {
      _scroll.animateTo(
        offset,
        duration: FluxMotion.controlDuration,
        curve: FluxMotion.controlCurve,
      );
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _reveal();
        return false;
      },
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(box.maxWidth, widget.count * widget.minItemWidth),
          child: widget.child,
        ),
      ),
    ),
  );
}

/// 位置用逻辑格表示，底栏给操作按钮让位、改变宽度时仍对齐原来的入口。
/// 两端分别追踪目标格，先到的一端受外边界约束，另一端继续归位。
class _NavigationIndicator extends StatefulWidget {
  const _NavigationIndicator({
    required this.count,
    required this.index,
    required this.preview,
    required this.floating,
    required this.reduced,
  });

  final int count;
  final int index;
  final double? preview;
  final bool floating;
  final bool reduced;

  @override
  State<_NavigationIndicator> createState() => _NavigationIndicatorState();
}

class _NavigationIndicatorState extends State<_NavigationIndicator>
    with TickerProviderStateMixin {
  static const _lead = FluxSpring(dampingRatio: .7, stiffness: 246.74);
  static const _trail = FluxSpring(dampingRatio: .75, stiffness: 157.91);
  static const _follow = FluxSpring(dampingRatio: 1, stiffness: 1754.6);

  double get _target => widget.preview ?? widget.index.toDouble();
  late final _start = AnimationController.unbounded(
    vsync: this,
    value: _target,
  );
  late final _end = AnimationController.unbounded(vsync: this, value: _target);
  late final _press = AnimationController(vsync: this);
  late final _motion = Listenable.merge([_start, _end, _press]);

  @override
  void didUpdateWidget(_NavigationIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = _target;
    final pressed = widget.preview != null;
    if (widget.reduced || widget.count != oldWidget.count) {
      _start.value = _end.value = target;
      _press.value = pressed ? 1 : 0;
      return;
    }
    if (pressed != (oldWidget.preview != null)) {
      _press.animateTo(
        pressed ? 1 : 0,
        duration: Duration(milliseconds: pressed ? 90 : 160),
        curve: Curves.easeOutCubic,
      );
    }
    if (target == (oldWidget.preview ?? oldWidget.index.toDouble())) return;
    if (pressed && oldWidget.preview != null) {
      _follow.animateTo(_start, target);
      _follow.animateTo(_end, target);
    } else {
      final forward = target > (_start.value + _end.value) / 2;
      (forward ? _trail : _lead).animateTo(_start, target);
      (forward ? _lead : _trail).animateTo(_end, target);
    }
  }

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.navigationBarTheme;
    final custom = style.indicatorColor;
    final dark = theme.brightness == Brightness.dark;
    final tint = theme.colors.selected;
    return CustomPaint(
      painter: _NavigationIndicatorPainter(
        motion: _motion,
        start: _start,
        end: _end,
        press: _press,
        count: widget.count,
        floating: widget.floating,
        direction: Directionality.of(context),
        color: custom ?? tint.withValues(alpha: dark ? .12 : .06),
        pressedColor: custom ?? tint.withValues(alpha: dark ? .26 : .16),
        shape:
            style.indicatorShape ??
            RoundedSuperellipseBorder(
              borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
            ),
      ),
    );
  }
}

class _NavigationIndicatorPainter extends CustomPainter {
  _NavigationIndicatorPainter({
    required Listenable motion,
    required this.start,
    required this.end,
    required this.press,
    required this.count,
    required this.floating,
    required this.direction,
    required this.color,
    required this.pressedColor,
    required this.shape,
  }) : super(repaint: motion);

  final Animation<double> start, end, press;
  final int count;
  final bool floating;
  final TextDirection direction;
  final Color color, pressedColor;
  final ShapeBorder shape;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 6) return;
    final slot = size.width / count;
    final first = start.value.clamp(0.0, count - 1.0);
    final last = end.value.clamp(0.0, count - 1.0);
    final center = (first + last + 1) * slot / 2;
    // 悬浮栏的两侧内缩与上下保持一致。宽屏贴底时限制单项宽度。
    final resting = floating
        ? slot + 2 * (FluxNavigationBar._floatingInset - 3)
        : math.min(82.0, slot - 6);
    final width = resting + (last - first) * slot;
    if (width <= 0) return;
    final scale = 1 - .1 * press.value;
    final rect = Rect.fromCenter(
      center: Offset(
        direction == TextDirection.ltr ? center : size.width - center,
        size.height / 2,
      ),
      width: width * scale,
      height: (size.height - 6) * scale,
    );
    final paint = Paint()
      ..color = Color.lerp(color, pressedColor, press.value)!;
    if (shape.preferPaintInterior) {
      shape.paintInterior(canvas, rect, paint, textDirection: direction);
    } else {
      canvas.drawPath(
        shape.getOuterPath(rect, textDirection: direction),
        paint,
      );
    }
    shape.paint(canvas, rect, textDirection: direction);
  }

  @override
  bool shouldRepaint(_NavigationIndicatorPainter old) =>
      start != old.start ||
      end != old.end ||
      press != old.press ||
      count != old.count ||
      floating != old.floating ||
      direction != old.direction ||
      color != old.color ||
      pressedColor != old.pressedColor ||
      shape != old.shape;
}

/// 只在手指跨过入口时更新贴底栏的按压反馈。提交前不切换图标、标签和读屏状态。
class _PressedDestination extends InheritedWidget {
  const _PressedDestination({required this.index, required super.child});

  final int? index;

  @override
  bool updateShouldNotify(_PressedDestination oldWidget) =>
      index != oldWidget.index;
}

class _Destination extends StatelessWidget {
  const _Destination({
    required this.index,
    required this.item,
    required this.selected,
    required this.labelMode,
    required this.iconSize,
    required this.onTap,
  });
  final int index;
  final FluxDestination item;
  final bool selected;
  final FluxNavigationLabelMode labelMode;
  final double iconSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.navigationBarTheme;
    IconThemeData iconFor(bool active) => IconThemeData(
      size: iconSize,
      color: active ? theme.colors.selected : theme.colors.secondary,
    ).merge(style.iconTheme?.resolve({if (active) WidgetState.selected}));
    TextStyle labelFor(bool active) =>
        (theme.textTheme.labelMedium ?? theme.text.detail)
            .copyWith(
              fontSize: 12,
              height: 1.33,
              color: active ? theme.colors.selected : theme.colors.secondary,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            )
            .merge(
              style.labelTextStyle?.resolve({if (active) WidgetState.selected}),
            );

    final idle = iconFor(false);
    final active = iconFor(true);
    final showLabel = labelMode != FluxNavigationLabelMode.never;
    final selectedOnly = labelMode == FluxNavigationLabelMode.selected;
    final activeLabel = showLabel ? labelFor(true) : null;
    final idleLabel = showLabel && !selectedOnly
        ? labelFor(false)
        : activeLabel;
    final icon = selected ? item.selectedIcon ?? item.icon : item.icon;
    final target = selected ? 1.0 : 0.0;
    Widget content(BuildContext context, double progress, Widget? child) =>
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              height: iconSize,
              width: 56,
              child: Center(
                child: IconTheme.merge(
                  data: IconThemeData.lerp(idle, active, progress),
                  child: child!,
                ),
              ),
            ),
            if (showLabel && (!selectedOnly || progress > 0))
              _label(
                TextStyle.lerp(idleLabel, activeLabel, progress)!,
                selectedOnly ? progress : 1,
              ),
          ],
        );
    final radius = theme.shapes.borderRadius(FluxShapes.fullThreshold);
    final reduced = isReducedMotionEnabled(context);
    final pressed = context
        .dependOnInheritedWidgetOfExactType<_PressedDestination>();
    final face = reduced
        ? content(context, target, icon)
        : TweenAnimationBuilder<double>(
            tween: Tween(end: target),
            duration: const Duration(milliseconds: 150),
            curve: const Cubic(.33, 0, .67, 1),
            builder: content,
            child: icon,
          );
    return Semantics(
      role: SemanticsRole.tab,
      container: true,
      label: item.label,
      selected: selected,
      onTap: onTap,
      child: FluxTooltip(
        message: item.label,
        excludeFromSemantics: true,
        child: FluxPressable(
          onTap: onTap,
          excludeFromSemantics: true,
          quiet: true,
          borderRadius: radius,
          child: pressed == null
              ? face
              : AnimatedOpacity(
                  opacity: pressed.index == index ? (selected ? .5 : .6) : 1,
                  duration: reduced
                      ? Duration.zero
                      : const Duration(milliseconds: 100),
                  child: face,
                ),
        ),
      ),
    );
  }

  Widget _label(TextStyle style, double progress) {
    final text = ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: 1),
        child: Text(
          item.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );
    if (progress == 1) return text;
    // 图标和文字始终在原格内，收放标签时不裁切字形。
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: progress,
      child: Transform.scale(
        alignment: Alignment.topCenter,
        scale: .75 + .25 * progress,
        child: Opacity(opacity: progress, child: text),
      ),
    );
  }
}
