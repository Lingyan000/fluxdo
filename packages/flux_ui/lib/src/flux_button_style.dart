import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'flux_theme_extension.dart';

/// 操作控件共用样式。颜色和形状按状态解析，视觉密度与可点击范围独立。
@immutable
class FluxButtonStyle {
  const FluxButtonStyle({
    this.foregroundColor,
    this.backgroundColor,
    this.overlayColor,
    this.side,
    this.shape,
    this.textStyle,
    this.minimumSize,
    this.maximumSize,
    this.fixedSize,
    this.padding,
    this.iconSize,
    this.elevation,
    this.shadowColor,
    this.alignment,
    this.density,
    this.target,
    this.animationDuration,
    this.pressedOpacity,
  });

  final WidgetStateProperty<Color?>? foregroundColor;
  final WidgetStateProperty<Color?>? backgroundColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final WidgetStateProperty<BorderSide?>? side;
  final WidgetStateProperty<OutlinedBorder?>? shape;
  final WidgetStateProperty<TextStyle?>? textStyle;
  final WidgetStateProperty<Size?>? minimumSize;
  final WidgetStateProperty<Size?>? maximumSize;
  final WidgetStateProperty<Size?>? fixedSize;
  final WidgetStateProperty<EdgeInsetsGeometry?>? padding;
  final WidgetStateProperty<double?>? iconSize;
  final WidgetStateProperty<double?>? elevation;
  final WidgetStateProperty<Color?>? shadowColor;
  final AlignmentGeometry? alignment;
  final FluxDensity? density;
  final FluxDensity? target;
  final Duration? animationDuration;

  /// 轻量操作仅淡化内容，背景和命中区域不参与透明度动画。
  final double? pressedOpacity;

  /// 固定覆盖只描述与局部主题不同的部分，禁用配色仍由主题兜底。
  factory FluxButtonStyle.fixed({
    Color? foregroundColor,
    Color? backgroundColor,
    Color? overlayColor,
    BorderSide? side,
    OutlinedBorder? shape,
    TextStyle? textStyle,
    Size? minimumSize,
    Size? maximumSize,
    Size? fixedSize,
    EdgeInsetsGeometry? padding,
    double? iconSize,
    double? elevation,
    Color? shadowColor,
    AlignmentGeometry? alignment,
    FluxDensity? density,
    FluxDensity? target,
    Duration? animationDuration,
    double? pressedOpacity,
    Color? disabledForegroundColor,
    Color? disabledBackgroundColor,
    Color? hoverColor,
  }) {
    WidgetStateProperty<T?>? all<T>(T? value) =>
        value == null ? null : WidgetStatePropertyAll<T>(value);
    WidgetStateProperty<Color?>? paint(Color? normal, Color? disabled) =>
        normal == null && disabled == null
        ? null
        : WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? disabled : normal,
          );
    return FluxButtonStyle(
      foregroundColor: paint(foregroundColor, disabledForegroundColor),
      backgroundColor: paint(backgroundColor, disabledBackgroundColor),
      overlayColor: hoverColor == null
          ? all(overlayColor)
          : WidgetStateProperty.resolveWith(
              (states) =>
                  states.contains(WidgetState.hovered) &&
                      !states.contains(WidgetState.pressed)
                  ? hoverColor
                  : overlayColor,
            ),
      side: all(side),
      shape: all(shape),
      textStyle: all(textStyle),
      minimumSize: all(minimumSize),
      maximumSize: all(maximumSize),
      fixedSize: all(fixedSize),
      padding: all(padding),
      iconSize: all(iconSize),
      elevation: all(elevation),
      shadowColor: all(shadowColor),
      alignment: alignment,
      density: density,
      target: target,
      animationDuration: animationDuration,
      pressedOpacity: pressedOpacity,
    );
  }

  FluxButtonStyle copyWith({
    WidgetStateProperty<Color?>? foregroundColor,
    WidgetStateProperty<Color?>? backgroundColor,
    WidgetStateProperty<Color?>? overlayColor,
    WidgetStateProperty<BorderSide?>? side,
    WidgetStateProperty<OutlinedBorder?>? shape,
    WidgetStateProperty<TextStyle?>? textStyle,
    WidgetStateProperty<Size?>? minimumSize,
    WidgetStateProperty<Size?>? maximumSize,
    WidgetStateProperty<Size?>? fixedSize,
    WidgetStateProperty<EdgeInsetsGeometry?>? padding,
    WidgetStateProperty<double?>? iconSize,
    WidgetStateProperty<double?>? elevation,
    WidgetStateProperty<Color?>? shadowColor,
    AlignmentGeometry? alignment,
    FluxDensity? density,
    FluxDensity? target,
    Duration? animationDuration,
    double? pressedOpacity,
  }) => FluxButtonStyle(
    foregroundColor: foregroundColor ?? this.foregroundColor,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    overlayColor: overlayColor ?? this.overlayColor,
    side: side ?? this.side,
    shape: shape ?? this.shape,
    textStyle: textStyle ?? this.textStyle,
    minimumSize: minimumSize ?? this.minimumSize,
    maximumSize: maximumSize ?? this.maximumSize,
    fixedSize: fixedSize ?? this.fixedSize,
    padding: padding ?? this.padding,
    iconSize: iconSize ?? this.iconSize,
    elevation: elevation ?? this.elevation,
    shadowColor: shadowColor ?? this.shadowColor,
    alignment: alignment ?? this.alignment,
    density: density ?? this.density,
    target: target ?? this.target,
    animationDuration: animationDuration ?? this.animationDuration,
    pressedOpacity: pressedOpacity ?? this.pressedOpacity,
  );

  FluxButtonStyle merge(FluxButtonStyle? other) => other == null
      ? this
      : copyWith(
          foregroundColor: other.foregroundColor,
          backgroundColor: other.backgroundColor,
          overlayColor: other.overlayColor,
          side: other.side,
          shape: other.shape,
          textStyle: other.textStyle,
          minimumSize: other.minimumSize,
          maximumSize: other.maximumSize,
          fixedSize: other.fixedSize,
          padding: other.padding,
          iconSize: other.iconSize,
          elevation: other.elevation,
          shadowColor: other.shadowColor,
          alignment: other.alignment,
          density: other.density,
          target: other.target,
          animationDuration: other.animationDuration,
          pressedOpacity: other.pressedOpacity,
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxButtonStyle &&
          foregroundColor == other.foregroundColor &&
          backgroundColor == other.backgroundColor &&
          overlayColor == other.overlayColor &&
          side == other.side &&
          shape == other.shape &&
          textStyle == other.textStyle &&
          minimumSize == other.minimumSize &&
          maximumSize == other.maximumSize &&
          fixedSize == other.fixedSize &&
          padding == other.padding &&
          iconSize == other.iconSize &&
          elevation == other.elevation &&
          shadowColor == other.shadowColor &&
          alignment == other.alignment &&
          density == other.density &&
          target == other.target &&
          animationDuration == other.animationDuration &&
          pressedOpacity == other.pressedOpacity;

  @override
  int get hashCode => Object.hash(
    foregroundColor,
    backgroundColor,
    overlayColor,
    side,
    shape,
    textStyle,
    minimumSize,
    maximumSize,
    fixedSize,
    padding,
    iconSize,
    elevation,
    shadowColor,
    alignment,
    density,
    target,
    animationDuration,
    pressedOpacity,
  );
}

/// 风格层仅提供需要覆写的部分，其余形状和颜色由控件按状态取值。
@immutable
class FluxButtonStyles extends FluxThemeExtension<FluxButtonStyles> {
  const FluxButtonStyles({
    this.filled,
    this.outlined,
    this.plain,
    this.tonal,
    this.icon,
  });
  final FluxButtonStyle? filled;
  final FluxButtonStyle? outlined;
  final FluxButtonStyle? plain;
  final FluxButtonStyle? tonal;
  final FluxButtonStyle? icon;

  @override
  FluxButtonStyles copyWith({
    FluxButtonStyle? filled,
    FluxButtonStyle? outlined,
    FluxButtonStyle? plain,
    FluxButtonStyle? tonal,
    FluxButtonStyle? icon,
  }) => FluxButtonStyles(
    filled: filled ?? this.filled,
    outlined: outlined ?? this.outlined,
    plain: plain ?? this.plain,
    tonal: tonal ?? this.tonal,
    icon: icon ?? this.icon,
  );

  @override
  FluxButtonStyles lerp(covariant FluxButtonStyles? other, double t) =>
      other == null
      ? this
      : FluxButtonStyles(
          filled: t < .5 ? filled : other.filled,
          outlined: t < .5 ? outlined : other.outlined,
          plain: t < .5 ? plain : other.plain,
          tonal: t < .5 ? tonal : other.tonal,
          icon: t < .5 ? icon : other.icon,
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxButtonStyles &&
          filled == other.filled &&
          outlined == other.outlined &&
          plain == other.plain &&
          tonal == other.tonal &&
          icon == other.icon;

  @override
  int get hashCode => Object.hash(filled, outlined, plain, tonal, icon);
}

extension FluxButtonStylesDefaults on FluxThemeData {
  FluxButtonStyles get buttons =>
      extension<FluxButtonStyles>() ?? const FluxButtonStyles();
}

/// 仅改变子树内的对应操作，普通图形继续使用 IconTheme。
class FluxButtonTheme extends InheritedTheme {
  const FluxButtonTheme({
    super.key,
    this.icon,
    this.filled,
    this.tonal,
    this.plain,
    this.outlined,
    required super.child,
  });

  final FluxButtonStyle? icon;
  final FluxButtonStyle? filled;
  final FluxButtonStyle? tonal;
  final FluxButtonStyle? plain;
  final FluxButtonStyle? outlined;

  static FluxButtonTheme? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxButtonTheme>();

  @override
  Widget wrap(BuildContext context, Widget child) => FluxButtonTheme(
    icon: icon,
    filled: filled,
    tonal: tonal,
    plain: plain,
    outlined: outlined,
    child: child,
  );

  @override
  bool updateShouldNotify(FluxButtonTheme oldWidget) =>
      icon != oldWidget.icon ||
      filled != oldWidget.filled ||
      tonal != oldWidget.tonal ||
      plain != oldWidget.plain ||
      outlined != oldWidget.outlined;
}
