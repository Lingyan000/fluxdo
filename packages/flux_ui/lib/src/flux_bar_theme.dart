import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';
import 'flux_bar_surface.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';

typedef FluxLeadingBuilder = Widget Function(BuildContext context, bool close);

@immutable
class FluxBarStyle extends FluxThemeExtension<FluxBarStyle> {
  const FluxBarStyle({
    this.backgroundMode,
    this.backgroundColor,
    this.foregroundColor,
    this.surfaceTintColor,
    this.scrolledUnderElevation,
    this.iconTheme,
    this.actionsIconTheme,
    this.titleTextStyle,
    this.actionsPadding,
    this.systemOverlayStyle,
    this.centerTitle,
    this.toolbarHeight,
    this.leadingBuilder,
  });
  final FluxBarBackground? backgroundMode;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final Color? surfaceTintColor;
  final double? scrolledUnderElevation;
  final IconThemeData? iconTheme;
  final IconThemeData? actionsIconTheme;
  final TextStyle? titleTextStyle;
  final EdgeInsetsGeometry? actionsPadding;
  final SystemUiOverlayStyle? systemOverlayStyle;
  final bool? centerTitle;
  final double? toolbarHeight;
  final FluxLeadingBuilder? leadingBuilder;

  @override
  FluxBarStyle copyWith({
    FluxBarBackground? backgroundMode,
    Color? backgroundColor,
    Color? foregroundColor,
    Color? surfaceTintColor,
    double? scrolledUnderElevation,
    IconThemeData? iconTheme,
    IconThemeData? actionsIconTheme,
    TextStyle? titleTextStyle,
    EdgeInsetsGeometry? actionsPadding,
    SystemUiOverlayStyle? systemOverlayStyle,
    bool? centerTitle,
    double? toolbarHeight,
    FluxLeadingBuilder? leadingBuilder,
  }) => FluxBarStyle(
    backgroundMode: backgroundMode ?? this.backgroundMode,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    foregroundColor: foregroundColor ?? this.foregroundColor,
    surfaceTintColor: surfaceTintColor ?? this.surfaceTintColor,
    scrolledUnderElevation:
        scrolledUnderElevation ?? this.scrolledUnderElevation,
    iconTheme: iconTheme ?? this.iconTheme,
    actionsIconTheme: actionsIconTheme ?? this.actionsIconTheme,
    titleTextStyle: titleTextStyle ?? this.titleTextStyle,
    actionsPadding: actionsPadding ?? this.actionsPadding,
    systemOverlayStyle: systemOverlayStyle ?? this.systemOverlayStyle,
    centerTitle: centerTitle ?? this.centerTitle,
    toolbarHeight: toolbarHeight ?? this.toolbarHeight,
    leadingBuilder: leadingBuilder ?? this.leadingBuilder,
  );

  @override
  FluxBarStyle lerp(covariant FluxBarStyle? other, double t) => other == null
      ? this
      : FluxBarStyle(
          backgroundMode: t < .5 ? backgroundMode : other.backgroundMode,
          backgroundColor: Color.lerp(
            backgroundColor,
            other.backgroundColor,
            t,
          ),
          foregroundColor: Color.lerp(
            foregroundColor,
            other.foregroundColor,
            t,
          ),
          surfaceTintColor: Color.lerp(
            surfaceTintColor,
            other.surfaceTintColor,
            t,
          ),
          scrolledUnderElevation: lerpDouble(
            scrolledUnderElevation,
            other.scrolledUnderElevation,
            t,
          ),
          iconTheme: IconThemeData.lerp(iconTheme, other.iconTheme, t),
          actionsIconTheme: IconThemeData.lerp(
            actionsIconTheme,
            other.actionsIconTheme,
            t,
          ),
          titleTextStyle: TextStyle.lerp(
            titleTextStyle,
            other.titleTextStyle,
            t,
          ),
          actionsPadding: EdgeInsetsGeometry.lerp(
            actionsPadding,
            other.actionsPadding,
            t,
          ),
          systemOverlayStyle: t < .5
              ? systemOverlayStyle
              : other.systemOverlayStyle,
          centerTitle: t < .5 ? centerTitle : other.centerTitle,
          toolbarHeight: lerpDouble(toolbarHeight, other.toolbarHeight, t),
          leadingBuilder: t < .5 ? leadingBuilder : other.leadingBuilder,
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxBarStyle &&
          backgroundMode == other.backgroundMode &&
          backgroundColor == other.backgroundColor &&
          foregroundColor == other.foregroundColor &&
          surfaceTintColor == other.surfaceTintColor &&
          scrolledUnderElevation == other.scrolledUnderElevation &&
          iconTheme == other.iconTheme &&
          actionsIconTheme == other.actionsIconTheme &&
          titleTextStyle == other.titleTextStyle &&
          actionsPadding == other.actionsPadding &&
          systemOverlayStyle == other.systemOverlayStyle &&
          centerTitle == other.centerTitle &&
          toolbarHeight == other.toolbarHeight &&
          leadingBuilder == other.leadingBuilder;

  @override
  int get hashCode => Object.hash(
    backgroundMode,
    backgroundColor,
    foregroundColor,
    surfaceTintColor,
    scrolledUnderElevation,
    iconTheme,
    actionsIconTheme,
    titleTextStyle,
    actionsPadding,
    systemOverlayStyle,
    centerTitle,
    toolbarHeight,
    leadingBuilder,
  );
}

extension FluxBarStyleDefaults on FluxThemeData {
  FluxBarStyle get appBarTheme =>
      extension<FluxBarStyle>() ?? const FluxBarStyle();
}

class FluxBarTheme extends InheritedTheme {
  const FluxBarTheme({super.key, required this.data, required super.child});
  final FluxBarStyle data;

  /// 单行导航标题的默认字阶。大标题、搜索输入和面包屑可另行排版。
  static const double titleSize = 17;

  static TextStyle titleOf(BuildContext context, {Color? foreground}) {
    final theme = FluxTheme.of(context);
    final bar = of(context);
    return theme.text.title
        .copyWith(
          fontSize: titleSize,
          fontWeight: FontWeight.w600,
          color: foreground ?? bar.foregroundColor ?? theme.colors.foreground,
        )
        .merge(bar.titleTextStyle);
  }

  /// 工具栏遵循宿主平台，独立于窗口宽度和当前输入方式。
  static bool isDesktop(BuildContext context) =>
      (FluxAdaptiveScope.maybeOf(context)?.platform ?? defaultTargetPlatform)
          .isDesktopPlatform;

  static FluxBarStyle of(BuildContext context) {
    final style =
        context.dependOnInheritedWidgetOfExactType<FluxBarTheme>()?.data ??
        FluxTheme.of(context).appBarTheme;
    if (!isDesktop(context) ||
        (style.backgroundMode != null && style.centerTitle != null)) {
      return style;
    }
    return style.copyWith(
      backgroundMode: style.backgroundMode ?? FluxBarBackground.solid,
      centerTitle: style.centerTitle ?? false,
    );
  }

  @override
  bool updateShouldNotify(FluxBarTheme oldWidget) => oldWidget.data != data;
  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxBarTheme(data: data, child: child);
}
