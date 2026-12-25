import 'package:flutter/widgets.dart';

import 'flux_shapes.dart';

/// 组件只选择语义角色。入口、选中和链接在部分主题下颜色不同。
typedef FluxColors = ({
  Color surface,
  Color panel,
  Color panelHighest,
  Color outline,
  Color shadow,
  Color tonal,
  Color onTonal,
  Color foreground,
  Color secondary,
  Color border,
  Color accent,
  Color onAccent,
  Color selected,
  Color onSelected,
  Color link,
  Color danger,
  Color disabled,
});

/// 控件的禁用态优先于选中态。顶栏的普通操作使用入口色。
extension FluxIconColors on FluxColors {
  Color iconColor(Set<WidgetState> states, {bool prominent = false}) {
    if (states.contains(WidgetState.disabled)) return disabled;
    if (states.contains(WidgetState.selected)) return selected;
    return prominent ? accent : secondary;
  }
}

/// 保留宿主选用的字体、字重与行高。字号缩放交由文字组件处理。
typedef FluxTypography = ({
  TextStyle title,
  TextStyle rowTitle,
  TextStyle body,
  TextStyle label,
  TextStyle detail,
});

/// 触控区域的下限与图标画布分开。文字换行和大字号允许继续撑高。
enum FluxDensity {
  compact(40),
  touch(48);

  const FluxDensity(this.minTarget);
  final double minTarget;
}

abstract final class FluxSpacing {
  static const double small = 8;
  static const double medium = 16;
  static const double large = 24;
}

/// 主题的一个快照。不持有 BuildContext、业务状态或特定组件库的主题对象。
@immutable
final class FluxThemeData {
  const FluxThemeData({
    required this.brightness,
    required this.colors,
    required this.text,
    this.shapes = const FluxShapes(),
    this.density = FluxDensity.touch,
  });

  final Brightness brightness;
  final FluxColors colors;
  final FluxTypography text;
  final FluxShapes shapes;
  final FluxDensity density;

  FluxThemeData copyWith({
    Brightness? brightness,
    FluxColors? colors,
    FluxTypography? text,
    FluxShapes? shapes,
    FluxDensity? density,
  }) => FluxThemeData(
    brightness: brightness ?? this.brightness,
    colors: colors ?? this.colors,
    text: text ?? this.text,
    shapes: shapes ?? this.shapes,
    density: density ?? this.density,
  );

  @override
  bool operator ==(Object other) =>
      other is FluxThemeData &&
      brightness == other.brightness &&
      colors == other.colors &&
      text == other.text &&
      shapes == other.shapes &&
      density == other.density;

  @override
  int get hashCode => Object.hash(brightness, colors, text, shapes, density);
}

/// 独立使用时直接提供 [data]。接入已有主题树时通过 [FluxTheme.resolve]
/// 在消费位置读取当前主题，这样局部配色、字体和主题插值都能生效。
/// 设计依据见 docs/component-guidelines.md §主题与作用域。
class FluxTheme extends InheritedTheme {
  const FluxTheme({
    super.key,
    required FluxThemeData data,
    required super.child,
  }) : _data = data,
       _resolve = null;

  const FluxTheme.resolve({
    super.key,
    required FluxThemeData Function(BuildContext) resolve,
    required super.child,
  }) : _resolve = resolve,
       _data = null;

  final FluxThemeData? _data;
  final FluxThemeData Function(BuildContext)? _resolve;

  static FluxThemeData? maybeOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<FluxTheme>();
    return scope?._data ?? scope?._resolve?.call(context);
  }

  static FluxThemeData of(BuildContext context) =>
      maybeOf(context) ?? (throw FlutterError('请在自研组件上方提供 FluxTheme。'));

  @override
  Widget wrap(BuildContext context, Widget child) {
    final data = _data;
    return data != null
        ? FluxTheme(data: data, child: child)
        : FluxTheme.resolve(resolve: _resolve!, child: child);
  }

  @override
  bool updateShouldNotify(FluxTheme oldWidget) =>
      _data != oldWidget._data || _resolve != oldWidget._resolve;
}
