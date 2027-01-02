import 'dart:ui' show SemanticsRole;

import 'package:flutter/widgets.dart';

import 'flux_divider.dart';
import 'flux_edge_border.dart';
import 'flux_pressable.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';
import 'menu_selection.dart';

enum FluxMenuPosition { over, under, above }

typedef FluxMenuBuilder<T> =
    List<FluxMenuEntry<T>> Function(BuildContext context);

/// 菜单由锚点或宿主路由定位。条目的高度供定位首帧使用，排版后以实际尺寸为准。
abstract class FluxMenuEntry<T> extends StatefulWidget {
  const FluxMenuEntry({super.key});

  double? get height => null;
  double heightFor(FluxDensity density) => height ?? density.minTarget;
  bool represents(T? value);
}

class FluxMenuItem<T> extends FluxMenuEntry<T> {
  const FluxMenuItem({
    super.key,
    this.value,
    this.onTap,
    this.replacesAnchor = false,
    this.enabled = true,
    this.height,
    this.padding,
    required this.child,
  });

  final T? value;
  final VoidCallback? onTap;

  /// 选中结果会替换当前入口时，等菜单归还操作组的绘制权再返回结果。
  final bool replacesAnchor;
  final bool enabled;
  @override
  final double? height;
  final EdgeInsetsGeometry? padding;
  final Widget child;

  @override
  bool represents(T? value) => value == this.value;

  /// 点按、滑动释放、键盘激活统一先收起本级，再交由业务回调处理。
  void activate(BuildContext context) {
    if (!enabled) return;
    Navigator.of(context).pop<T>(value);
    onTap?.call();
  }

  @override
  State<FluxMenuItem<T>> createState() => _FluxMenuItemState<T>();
}

class FluxCheckedMenuItem<T> extends FluxMenuItem<T> {
  const FluxCheckedMenuItem({
    super.key,
    super.value,
    super.enabled,
    super.onTap,
    super.replacesAnchor,
    super.height,
    super.padding,
    required this.checked,
    required super.child,
  });

  final bool checked;
}

class _FluxMenuItemState<T> extends State<FluxMenuItem<T>> {
  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final checked = switch (widget) {
      FluxCheckedMenuItem<T>(:final checked) => checked,
      _ => null,
    };
    final enabled = widget.enabled;
    final ink = !enabled
        ? theme.colors.disabled
        : checked == true
        ? theme.colors.selectedForeground
        : theme.colors.foreground;
    final content = checked == null
        ? widget.child
        : MenuSelectionLabel(
            checked: checked,
            enabled: enabled,
            child: widget.child,
          );
    return Semantics(
      role: SemanticsRole.menuItem,
      checked: checked,
      enabled: enabled,
      child: FluxPressable(
        onTap: enabled ? () => widget.activate(context) : null,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.shapes.borderRadius(FluxMenuStyle.rowRadius),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: widget.heightFor(theme.density),
          ),
          child: Padding(
            padding: widget.padding ?? FluxMenuStyle.rowPadding,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              heightFactor: 1,
              child: IconTheme.merge(
                data: IconThemeData(
                  color: theme.colors.secondary,
                  size: 20,
                  opacity: enabled ? 1 : .38,
                ),
                child: DefaultTextStyle(
                  style: FluxMenuStyle.label(theme, ink),
                  child: content,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FluxMenuDivider extends FluxMenuEntry<Never> {
  const FluxMenuDivider({super.key, this.height = FluxDivider.groupHeight});

  @override
  final double height;
  @override
  bool represents(Object? value) => false;

  @override
  State<FluxMenuDivider> createState() => _DividerState();
}

class _DividerState extends State<FluxMenuDivider> {
  @override
  Widget build(BuildContext context) => FluxDivider.group(
    height: widget.height,
    indent: FluxMenuStyle.contentInset,
    endIndent: FluxMenuStyle.contentInset,
  );
}

@immutable
class FluxMenuStyle extends FluxThemeExtension<FluxMenuStyle> {
  /// 两级菜单共用轮廓和行起点。按压底的外留白计入内容边距。
  static const panelRadius = 24.0;
  static const rowRadius = 15.0;
  static const rowInset = 7.0;
  static const contentInset = 16.0;
  static const verticalInset = 6.0;

  /// 表单候选列表限制首屏高度。操作菜单由所在窗口的安全区约束。
  static const dropdownMaxHeight = 416.0;
  static const safeMargin = 12.0;
  static const minWidth = 200.0;
  static const maxWidth = 288.0;
  static const rowPadding = EdgeInsets.symmetric(
    horizontal: contentInset - rowInset,
    vertical: 6,
  );

  static TextStyle label(
    FluxThemeData theme,
    Color color, {
    bool selected = false,
  }) => theme.text.rowTitle.copyWith(
    color: color,
    fontSize: 15,
    height: 1.4,
    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
  );

  static TextStyle subtitle(FluxThemeData theme, Color color) =>
      theme.text.body.copyWith(color: color, fontSize: 13, height: 1.4);

  const FluxMenuStyle({
    this.shape,
    this.color,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.menuPadding,
    this.position,
    this.enableFeedback,
    this.iconSize,
    this.iconColor,
  });

  final ShapeBorder? shape;
  final Color? color;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final EdgeInsetsGeometry? menuPadding;
  final FluxMenuPosition? position;
  final bool? enableFeedback;
  final double? iconSize;
  final Color? iconColor;

  double get panelElevation => elevation ?? FluxShadow.panelElevation;

  /// 菜单覆盖列表时提升默认底色的层级，保留主题指定的浮层色。
  Color panelColor(FluxThemeData theme, {required bool overList}) {
    final scheme = theme.colorScheme;
    final background = color ?? scheme.surfaceContainerLow;
    if (!overList || background != scheme.surfaceContainerLow) {
      return background;
    }
    return theme.brightness == Brightness.dark
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerLowest;
  }

  /// 菜单展开后保留比入口更弱的边缘光。主题指定的实线或特殊轮廓优先。
  ShapeBorder panelShape(BuildContext context, Color surface) {
    final BorderRadiusGeometry radius;
    switch (shape) {
      case null:
        radius = FluxTheme.of(context).shapes.borderRadius(panelRadius);
      case RoundedSuperellipseBorder(
        :final borderRadius,
        side: BorderSide.none,
      ):
        radius = borderRadius;
      case final custom:
        return custom;
    }
    return FluxEdgeBorder.resolve(
      context,
      borderRadius: radius,
      surface: surface,
      intensity: .5,
    );
  }

  static FluxMenuStyle of(BuildContext context) =>
      FluxTheme.of(context).popupMenuTheme;

  @override
  FluxMenuStyle copyWith({
    ShapeBorder? shape,
    Color? color,
    double? elevation,
    Color? shadowColor,
    Color? surfaceTintColor,
    EdgeInsetsGeometry? menuPadding,
    FluxMenuPosition? position,
    bool? enableFeedback,
    double? iconSize,
    Color? iconColor,
  }) => FluxMenuStyle(
    shape: shape ?? this.shape,
    color: color ?? this.color,
    elevation: elevation ?? this.elevation,
    shadowColor: shadowColor ?? this.shadowColor,
    surfaceTintColor: surfaceTintColor ?? this.surfaceTintColor,
    menuPadding: menuPadding ?? this.menuPadding,
    position: position ?? this.position,
    enableFeedback: enableFeedback ?? this.enableFeedback,
    iconSize: iconSize ?? this.iconSize,
    iconColor: iconColor ?? this.iconColor,
  );

  @override
  FluxMenuStyle lerp(covariant FluxMenuStyle? other, double t) {
    if (other == null) return this;
    return (t < .5 ? this : other).copyWith(
      shape: ShapeBorder.lerp(shape, other.shape, t),
      color: Color.lerp(color, other.color, t),
      elevation: Tween<double>(
        begin: panelElevation,
        end: other.panelElevation,
      ).transform(t),
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t),
      surfaceTintColor: Color.lerp(surfaceTintColor, other.surfaceTintColor, t),
      menuPadding: EdgeInsetsGeometry.lerp(menuPadding, other.menuPadding, t),
      iconColor: Color.lerp(iconColor, other.iconColor, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxMenuStyle &&
          shape == other.shape &&
          color == other.color &&
          elevation == other.elevation &&
          shadowColor == other.shadowColor &&
          surfaceTintColor == other.surfaceTintColor &&
          menuPadding == other.menuPadding &&
          position == other.position &&
          enableFeedback == other.enableFeedback &&
          iconSize == other.iconSize &&
          iconColor == other.iconColor;

  @override
  int get hashCode => Object.hash(
    shape,
    color,
    elevation,
    shadowColor,
    surfaceTintColor,
    menuPadding,
    position,
    enableFeedback,
    iconSize,
    iconColor,
  );
}

extension FluxMenuDefaults on FluxThemeData {
  FluxMenuStyle get popupMenuTheme =>
      extension<FluxMenuStyle>() ?? const FluxMenuStyle();
}
