import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'flux_theme_extension.dart';

/// 分段卡片组的呈现模式。
enum FluxListMode {
  /// 每个条目独立成块，块间留细缝
  segmented,

  /// 整组一个细线框，组内细线分隔
  outlined,

  /// 不画容器，条目之间细线分隔
  flat,
}

/// 分段卡片组的主题扩展；未注入时为 [FluxListMode.segmented]。
@immutable
class FluxListGroupStyle extends FluxThemeExtension<FluxListGroupStyle> {
  const FluxListGroupStyle({
    this.mode = FluxListMode.segmented,
    this.dividerColor,
    this.borderColor,
    this.background,
  });

  final FluxListMode mode;

  /// 组内分隔线颜色，缺省为 outlineVariant
  final Color? dividerColor;

  /// 描边模式的外框颜色，缺省为 outlineVariant
  final Color? borderColor;

  /// 描边模式的底色，缺省为 surface；平铺模式恒为透明
  final Color? background;

  static FluxListGroupStyle of(BuildContext context) =>
      FluxListGroupStyleScope.maybeOf(context) ??
      FluxTheme.of(context).extension<FluxListGroupStyle>() ??
      const FluxListGroupStyle();

  @override
  FluxListGroupStyle copyWith({
    FluxListMode? mode,
    Color? dividerColor,
    Color? borderColor,
    Color? background,
  }) => FluxListGroupStyle(
    mode: mode ?? this.mode,
    dividerColor: dividerColor ?? this.dividerColor,
    borderColor: borderColor ?? this.borderColor,
    background: background ?? this.background,
  );

  @override
  FluxListGroupStyle lerp(covariant FluxListGroupStyle? other, double t) {
    if (other == null) return this;
    return FluxListGroupStyle(
      mode: t < 0.5 ? mode : other.mode,
      dividerColor: Color.lerp(dividerColor, other.dividerColor, t),
      borderColor: Color.lerp(borderColor, other.borderColor, t),
      background: Color.lerp(background, other.background, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FluxListGroupStyle &&
      other.mode == mode &&
      other.dividerColor == dividerColor &&
      other.borderColor == borderColor &&
      other.background == background;

  @override
  int get hashCode => Object.hash(mode, dividerColor, borderColor, background);
}

/// 局部列表外观随弹层捕获，无需复制整份主题。
class FluxListGroupStyleScope extends InheritedTheme {
  const FluxListGroupStyleScope({
    super.key,
    required this.style,
    required super.child,
  });

  final FluxListGroupStyle style;

  static FluxListGroupStyle? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<FluxListGroupStyleScope>()
      ?.style;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxListGroupStyleScope(style: style, child: child);

  @override
  bool updateShouldNotify(FluxListGroupStyleScope oldWidget) =>
      style != oldWidget.style;
}
