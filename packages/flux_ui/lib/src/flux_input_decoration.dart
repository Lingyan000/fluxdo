import 'package:flutter/widgets.dart';

import 'flux_input_border.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';

enum FluxLabelBehavior {
  auto,
  always,
  never,

  /// 单行表单的标签始终留在框内。有值时缩至上方，有示例时聚焦即让位。
  inside,
}

/// 各状态边框随主题成组变化。输入框、下拉框和搜索容器共用。
@immutable
class FluxInputStyle extends FluxThemeExtension<FluxInputStyle> {
  const FluxInputStyle({
    this.filled,
    this.fillColor,
    this.contentPadding,
    this.border,
    this.enabledBorder,
    this.disabledBorder,
    this.focusedBorder,
    this.errorBorder,
    this.focusedErrorBorder,
    this.floatingLabelStyle,
    this.hintStyle,
  });
  final bool? filled;
  final Color? fillColor;
  final EdgeInsetsGeometry? contentPadding;
  final FluxInputBorder? border;
  final FluxInputBorder? enabledBorder;
  final FluxInputBorder? disabledBorder;
  final FluxInputBorder? focusedBorder;
  final FluxInputBorder? errorBorder;
  final FluxInputBorder? focusedErrorBorder;
  final TextStyle? floatingLabelStyle;
  final TextStyle? hintStyle;

  @override
  FluxInputStyle copyWith({
    bool? filled,
    Color? fillColor,
    EdgeInsetsGeometry? contentPadding,
    FluxInputBorder? border,
    FluxInputBorder? enabledBorder,
    FluxInputBorder? disabledBorder,
    FluxInputBorder? focusedBorder,
    FluxInputBorder? errorBorder,
    FluxInputBorder? focusedErrorBorder,
    TextStyle? floatingLabelStyle,
    TextStyle? hintStyle,
  }) => FluxInputStyle(
    filled: filled ?? this.filled,
    fillColor: fillColor ?? this.fillColor,
    contentPadding: contentPadding ?? this.contentPadding,
    border: border ?? this.border,
    enabledBorder: enabledBorder ?? this.enabledBorder,
    disabledBorder: disabledBorder ?? this.disabledBorder,
    focusedBorder: focusedBorder ?? this.focusedBorder,
    errorBorder: errorBorder ?? this.errorBorder,
    focusedErrorBorder: focusedErrorBorder ?? this.focusedErrorBorder,
    floatingLabelStyle: floatingLabelStyle ?? this.floatingLabelStyle,
    hintStyle: hintStyle ?? this.hintStyle,
  );

  @override
  FluxInputStyle lerp(covariant FluxInputStyle? other, double t) {
    if (other == null) return this;
    FluxInputBorder? edge(FluxInputBorder? a, FluxInputBorder? b) {
      if (a == null || b == null || a.runtimeType != b.runtimeType) {
        return t < .5 ? a : b;
      }
      return ShapeBorder.lerp(a, b, t) as FluxInputBorder?;
    }

    return FluxInputStyle(
      filled: t < .5 ? filled : other.filled,
      fillColor:
          fillColor is WidgetStateProperty ||
              other.fillColor is WidgetStateProperty
          ? (t < .5 ? fillColor : other.fillColor)
          : Color.lerp(fillColor, other.fillColor, t),
      contentPadding: EdgeInsetsGeometry.lerp(
        contentPadding,
        other.contentPadding,
        t,
      ),
      border: edge(border, other.border),
      enabledBorder: edge(enabledBorder, other.enabledBorder),
      disabledBorder: edge(disabledBorder, other.disabledBorder),
      focusedBorder: edge(focusedBorder, other.focusedBorder),
      errorBorder: edge(errorBorder, other.errorBorder),
      focusedErrorBorder: edge(focusedErrorBorder, other.focusedErrorBorder),
      floatingLabelStyle: t < .5
          ? floatingLabelStyle
          : other.floatingLabelStyle,
      hintStyle: TextStyle.lerp(hintStyle, other.hintStyle, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxInputStyle &&
          filled == other.filled &&
          fillColor == other.fillColor &&
          contentPadding == other.contentPadding &&
          border == other.border &&
          enabledBorder == other.enabledBorder &&
          disabledBorder == other.disabledBorder &&
          focusedBorder == other.focusedBorder &&
          errorBorder == other.errorBorder &&
          focusedErrorBorder == other.focusedErrorBorder &&
          floatingLabelStyle == other.floatingLabelStyle &&
          hintStyle == other.hintStyle;

  @override
  int get hashCode => Object.hash(
    filled,
    fillColor,
    contentPadding,
    border,
    enabledBorder,
    disabledBorder,
    focusedBorder,
    errorBorder,
    focusedErrorBorder,
    floatingLabelStyle,
    hintStyle,
  );
}

extension FluxInputDefaults on FluxThemeData {
  FluxInputStyle get inputDecorationTheme =>
      extension<FluxInputStyle>() ?? const FluxInputStyle();
}

class FluxInputTheme extends InheritedTheme {
  const FluxInputTheme({super.key, required this.data, required super.child});
  final FluxInputStyle data;
  static FluxInputStyle of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxInputTheme>()?.data ??
      FluxTheme.of(context).inputDecorationTheme;

  @override
  bool updateShouldNotify(FluxInputTheme oldWidget) => data != oldWidget.data;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxInputTheme(data: data, child: child);
}

@immutable
class FluxInputDecoration {
  const FluxInputDecoration({
    this.filled,
    this.fillColor,
    this.contentPadding,
    this.border,
    this.enabledBorder,
    this.disabledBorder,
    this.focusedBorder,
    this.errorBorder,
    this.focusedErrorBorder,
    this.floatingLabelStyle,
    this.hintStyle,
    this.enabled = true,
    this.isDense,
    this.hintText,
    this.labelText,
    this.helperText,
    this.errorText,
    this.counterText,
    this.suffixText,
    this.prefixIcon,
    this.suffixIcon,
    this.hoverColor,
    this.hintMaxLines,
    this.helperMaxLines,
    this.errorMaxLines,
    this.alignLabelWithHint = false,
    this.floatingLabelBehavior = FluxLabelBehavior.auto,
    this.prefixIconConstraints,
    this.suffixIconConstraints,
    this.suffixStyle,
  });
  final bool? filled;
  final Color? fillColor;
  final EdgeInsetsGeometry? contentPadding;
  final FluxInputBorder? border;
  final FluxInputBorder? enabledBorder;
  final FluxInputBorder? disabledBorder;
  final FluxInputBorder? focusedBorder;
  final FluxInputBorder? errorBorder;
  final FluxInputBorder? focusedErrorBorder;
  final TextStyle? floatingLabelStyle;
  final TextStyle? hintStyle;
  final bool enabled;
  final bool? isDense;
  final String? hintText;
  final String? labelText;
  final String? helperText;
  final String? errorText;
  final String? counterText;
  final String? suffixText;
  final Widget? prefixIcon;
  final Widget? suffixIcon;
  final Color? hoverColor;
  final int? hintMaxLines;
  final int? helperMaxLines;
  final int? errorMaxLines;
  final bool alignLabelWithHint;
  final FluxLabelBehavior floatingLabelBehavior;
  final BoxConstraints? prefixIconConstraints;
  final BoxConstraints? suffixIconConstraints;
  final TextStyle? suffixStyle;

  FluxInputDecoration copyWith({
    bool? filled,
    Color? fillColor,
    EdgeInsetsGeometry? contentPadding,
    FluxInputBorder? border,
    FluxInputBorder? enabledBorder,
    FluxInputBorder? disabledBorder,
    FluxInputBorder? focusedBorder,
    FluxInputBorder? errorBorder,
    FluxInputBorder? focusedErrorBorder,
    TextStyle? floatingLabelStyle,
    TextStyle? hintStyle,
    bool? enabled,
    bool? isDense,
    String? hintText,
    String? labelText,
    String? helperText,
    String? errorText,
    String? counterText,
    String? suffixText,
    Widget? prefixIcon,
    Widget? suffixIcon,
    Color? hoverColor,
    int? hintMaxLines,
    int? helperMaxLines,
    int? errorMaxLines,
    bool? alignLabelWithHint,
    FluxLabelBehavior? floatingLabelBehavior,
    BoxConstraints? prefixIconConstraints,
    BoxConstraints? suffixIconConstraints,
    TextStyle? suffixStyle,
  }) => FluxInputDecoration(
    filled: filled ?? this.filled,
    fillColor: fillColor ?? this.fillColor,
    contentPadding: contentPadding ?? this.contentPadding,
    border: border ?? this.border,
    enabledBorder: enabledBorder ?? this.enabledBorder,
    disabledBorder: disabledBorder ?? this.disabledBorder,
    focusedBorder: focusedBorder ?? this.focusedBorder,
    errorBorder: errorBorder ?? this.errorBorder,
    focusedErrorBorder: focusedErrorBorder ?? this.focusedErrorBorder,
    floatingLabelStyle: floatingLabelStyle ?? this.floatingLabelStyle,
    hintStyle: hintStyle ?? this.hintStyle,
    enabled: enabled ?? this.enabled,
    isDense: isDense ?? this.isDense,
    hintText: hintText ?? this.hintText,
    labelText: labelText ?? this.labelText,
    helperText: helperText ?? this.helperText,
    errorText: errorText ?? this.errorText,
    counterText: counterText ?? this.counterText,
    suffixText: suffixText ?? this.suffixText,
    prefixIcon: prefixIcon ?? this.prefixIcon,
    suffixIcon: suffixIcon ?? this.suffixIcon,
    hoverColor: hoverColor ?? this.hoverColor,
    hintMaxLines: hintMaxLines ?? this.hintMaxLines,
    helperMaxLines: helperMaxLines ?? this.helperMaxLines,
    errorMaxLines: errorMaxLines ?? this.errorMaxLines,
    alignLabelWithHint: alignLabelWithHint ?? this.alignLabelWithHint,
    floatingLabelBehavior: floatingLabelBehavior ?? this.floatingLabelBehavior,
    prefixIconConstraints: prefixIconConstraints ?? this.prefixIconConstraints,
    suffixIconConstraints: suffixIconConstraints ?? this.suffixIconConstraints,
    suffixStyle: suffixStyle ?? this.suffixStyle,
  );

  FluxInputDecoration applyDefaults(FluxInputStyle style) => copyWith(
    filled: filled ?? style.filled,
    fillColor: fillColor ?? style.fillColor,
    contentPadding: contentPadding ?? style.contentPadding,
    border: border ?? style.border,
    enabledBorder: enabledBorder ?? style.enabledBorder,
    disabledBorder: disabledBorder ?? style.disabledBorder,
    focusedBorder: focusedBorder ?? style.focusedBorder,
    errorBorder: errorBorder ?? style.errorBorder,
    focusedErrorBorder: focusedErrorBorder ?? style.focusedErrorBorder,
    floatingLabelStyle: floatingLabelStyle ?? style.floatingLabelStyle,
    hintStyle: hintStyle ?? style.hintStyle,
  );

  FluxInputBorder resolveBorder(Set<WidgetState> states, FluxColors colors) {
    final focused = states.contains(WidgetState.focused);
    final invalid = states.contains(WidgetState.error);
    final current = switch ((invalid, focused)) {
      (true, true) => focusedErrorBorder ?? errorBorder,
      (true, false) => errorBorder,
      (false, true) => focusedBorder,
      (false, false) => enabled ? enabledBorder : disabledBorder,
    };
    return current ??
        border ??
        FluxUnderlineBorder(
          borderSide: BorderSide(
            color: !enabled
                ? colors.disabled
                : invalid
                ? colors.danger
                : focused
                ? colors.selected
                : colors.outline,
            width: focused ? 2 : 1,
          ),
        );
  }
}

/// 无边框输入框（标题、正文、自带容器的搜索栏等）。
///
/// 只写 `border: FluxInputBorder.none` 挡不住主题：主题配置的
/// enabledBorder / focusedBorder 优先于输入框自己的 border，描边、下划线
/// 风格的主题下仍会画出框；填充主题下也会带出默认底色。这里把各状态边框
/// 与默认填充一并清掉（显式传入 `filled: true` 时保留调用方选择）。
extension FluxInputWithoutBorder on FluxInputDecoration {
  FluxInputDecoration withoutBorder() => copyWith(
    border: FluxInputBorder.none,
    enabledBorder: FluxInputBorder.none,
    focusedBorder: FluxInputBorder.none,
    errorBorder: FluxInputBorder.none,
    focusedErrorBorder: FluxInputBorder.none,
    disabledBorder: FluxInputBorder.none,
    filled: filled ?? false,
  );
}
