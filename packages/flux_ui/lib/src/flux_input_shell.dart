import 'package:flutter/widgets.dart';

import 'flux_input_border.dart';
import 'flux_input_decoration.dart';
import 'flux_theme.dart';

/// 自带底色与圆角的输入框外壳（搜索胶囊、面板里的搜索栏等）。
///
/// 描边沿外壳轮廓绘制，下划线只在外壳底部绘制；颜色和粗细跟随输入框主题。
/// 里面的输入框不再绘制边框，主题未配置边框时外壳也不画线。
class FluxInputShell extends StatefulWidget {
  const FluxInputShell({
    super.key,
    required this.child,
    this.color,
    this.radius = 12,
    this.padding = EdgeInsets.zero,
    this.height,
    this.hasError = false,
    this.surfaceBuilder,
  });

  /// 包含输入框的内容
  final Widget child;

  /// 底色，缺省为 surfaceContainerHighest 的半透明
  final Color? color;

  /// 圆角设计值，按主题形状换算
  final double radius;

  final EdgeInsetsGeometry padding;
  final double? height;

  /// 是否显示出错状态的边框
  final bool hasError;

  final Widget Function(FluxInputBorder? border, Widget child)? surfaceBuilder;

  static ShapeBorder borderShape(
    RoundedSuperellipseBorder outline,
    FluxInputBorder? border,
  ) {
    if (border is FluxUnderlineBorder) {
      return _UnderlineShellBorder(outline, border);
    }
    return outline.copyWith(side: border?.borderSide ?? BorderSide.none);
  }

  @override
  State<FluxInputShell> createState() => _FluxInputShellState();
}

class _FluxInputShellState extends State<FluxInputShell> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final inputTheme = FluxInputTheme.of(context);
    final states = <WidgetState>{
      if (_focused) WidgetState.focused,
      if (_hovered) WidgetState.hovered,
      if (widget.hasError) WidgetState.error,
    };
    final border = _resolveBorder(inputTheme, states);
    // 边框由外壳绘制，里面的输入框不再套主题边框
    final child = FluxInputTheme(
      data: inputTheme.copyWith(
        border: FluxInputBorder.none,
        enabledBorder: FluxInputBorder.none,
        focusedBorder: FluxInputBorder.none,
        errorBorder: FluxInputBorder.none,
        focusedErrorBorder: FluxInputBorder.none,
        disabledBorder: FluxInputBorder.none,
        filled: false,
      ),
      child: widget.child,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: _buildSurface(context, border, child),
      ),
    );
  }

  Widget _buildSurface(
    BuildContext context,
    FluxInputBorder? border,
    Widget child,
  ) {
    final surfaceBuilder = widget.surfaceBuilder;
    if (surfaceBuilder != null) {
      return SizedBox(
        height: widget.height,
        child: surfaceBuilder(
          border,
          Padding(padding: widget.padding, child: child),
        ),
      );
    }
    final colors = FluxTheme.of(context).colorScheme;
    final shape = RoundedSuperellipseBorder(
      borderRadius: FluxTheme.of(context).shapes.borderRadius(widget.radius),
    );
    return Container(
      height: widget.height,
      padding: widget.padding,
      decoration: ShapeDecoration(
        color:
            widget.color ??
            colors.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: shape,
      ),
      foregroundDecoration: ShapeDecoration(
        shape: FluxInputShell.borderShape(shape, border),
      ),
      child: child,
    );
  }

  /// 按输入框主题的规则取当前状态的边框
  static FluxInputBorder? _resolveBorder(
    FluxInputStyle theme,
    Set<WidgetState> states,
  ) {
    final focused = states.contains(WidgetState.focused);
    final error = states.contains(WidgetState.error);
    final FluxInputBorder? border = switch ((error, focused)) {
      (true, true) => theme.focusedErrorBorder ?? theme.errorBorder,
      (true, false) => theme.errorBorder,
      (false, true) => theme.focusedBorder,
      (false, false) => theme.enabledBorder,
    };
    return border ??
        WidgetStateProperty.resolveAs<FluxInputBorder?>(theme.border, states);
  }
}

class _UnderlineShellBorder extends ShapeBorder {
  const _UnderlineShellBorder(this.outline, this.underline);

  final RoundedSuperellipseBorder outline;
  final FluxUnderlineBorder underline;

  @override
  EdgeInsetsGeometry get dimensions => underline.dimensions;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      outline.getOuterPath(rect, textDirection: textDirection);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => Path.combine(
    PathOperation.intersect,
    getOuterPath(rect, textDirection: textDirection),
    underline.getInnerPath(rect, textDirection: textDirection),
  );

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (underline.borderSide.style == BorderStyle.none) return;
    canvas.save();
    canvas.clipPath(getOuterPath(rect, textDirection: textDirection));
    underline.paint(canvas, rect, textDirection: textDirection);
    canvas.restore();
  }

  @override
  _UnderlineShellBorder scale(double factor) => _UnderlineShellBorder(
    outline.copyWith(borderRadius: outline.borderRadius * factor),
    underline.copyWith(
      borderSide: underline.borderSide.scale(factor),
      borderRadius: underline.borderRadius * factor,
    ),
  );

  @override
  bool operator ==(Object other) =>
      other is _UnderlineShellBorder &&
      other.outline == outline &&
      other.underline == underline;

  @override
  int get hashCode => Object.hash(outline, underline);
}
