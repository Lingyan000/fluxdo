import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';
import 'flux_emphasis.dart';
import 'flux_palette.dart';
import 'flux_theme_extension.dart';
import 'flux_type_scale.dart';

import 'flux_shapes.dart';

/// 组件只选择语义角色。入口、选中和链接在部分主题下颜色不同。
typedef FluxColors = ({
  Color surface,
  Color page,
  Color blurTint,
  Color inverseSurface,
  Color onInverseSurface,
  Color panel,
  Color panelHigh,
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
  Color accentForeground,
  Color selected,
  Color onSelected,
  Color selectedForeground,
  Color inactiveTrack,
  Color progress,
  Color link,
  Color danger,
  Color disabled,
});

/// 控件的禁用态优先于选中态。只有需要强调的入口使用强调色。
extension FluxIconColors on FluxColors {
  Color iconColor(Set<WidgetState> states, {bool prominent = false}) {
    if (states.contains(WidgetState.disabled)) return disabled;
    if (states.contains(WidgetState.selected)) return selectedForeground;
    return prominent ? accentForeground : secondary;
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

enum FluxThemeMode { system, light, dark }

/// 触控区域的下限与图标画布分开。文字换行和大字号允许继续撑高。
enum FluxDensity {
  compact(40),
  touch(FluxSpacing.touchTarget);

  const FluxDensity(this.minTarget);
  final double minTarget;
}

abstract final class FluxSpacing {
  static const double touchTarget = 48;
  static const double small = 8;
  static const double medium = 16;
  static const double large = 24;
}

/// 组件与宿主共用一份不可变快照。独立控件可以只提供语义色与文字角色。
@immutable
final class FluxThemeData {
  const FluxThemeData({
    required this.brightness,
    required this.colors,
    required this.text,
    this.shapes = const FluxShapes(),
    this.density = FluxDensity.touch,
    this.extensions = const {},
    this.iconTheme = const IconThemeData(),
    FluxPalette? colorScheme,
    FluxTypeScale? textTheme,
    FluxTypeScale? primaryTextTheme,
    TargetPlatform? platform,
  }) : _scheme = colorScheme,
       _scale = textTheme,
       _primaryScale = primaryTextTheme,
       _platform = platform;

  /// 从完整色板产生语义角色。系统配色、主题文件和品牌字库由宿主解析。
  factory FluxThemeData.standard({
    Brightness? brightness,
    FluxPalette? colorScheme,
    FluxTypeScale? textTheme,
    FluxTypeScale? primaryTextTheme,
    String? fontFamily,
    List<String>? fontFamilyFallback,
    TargetPlatform? platform,
    FluxDensity? density,
    Color? page,
    Color? inactiveTrack,
    FluxShapes? shapes,
    IconThemeData? iconTheme,
    Iterable<Object> extensions = const [],
  }) {
    final palette =
        colorScheme ??
        (brightness == Brightness.dark ? FluxPalette.dark : FluxPalette.light);
    final target = platform ?? defaultTargetPlatform;
    final family = fontFamily ?? FluxTypeScale.systemFamily(target);
    final scale = FluxTypeScale.standard(
      color: palette.onSurface,
      fontFamily: family,
      fontFamilyFallback: fontFamilyFallback,
    ).merge(textTheme);
    final values = _byType(extensions);
    final emphasis =
        values[FluxEmphasis] as FluxEmphasis? ?? FluxEmphasis.fallback(palette);
    return FluxThemeData(
      brightness: palette.brightness,
      colorScheme: palette,
      colors: emphasis.colorsFor(
        palette,
        page: page,
        inactiveTrack: inactiveTrack,
      ),
      text: _text(scale),
      textTheme: scale,
      primaryTextTheme:
          primaryTextTheme ?? scale.apply(color: palette.onPrimary),
      shapes:
          shapes ??
          values.values.whereType<FluxShapes>().firstOrNull ??
          const FluxShapes(),
      density: density ?? FluxInput.forPlatform(target).defaultDensity,
      platform: target,
      extensions: values,
      iconTheme: iconTheme ?? IconThemeData(color: palette.onSurface),
    );
  }

  final Brightness brightness;
  final FluxColors colors;
  final FluxTypography text;
  final FluxShapes shapes;
  final FluxDensity density;
  final IconThemeData iconTheme;
  final FluxPalette? _scheme;
  final FluxTypeScale? _scale;
  final FluxTypeScale? _primaryScale;
  final TargetPlatform? _platform;
  final Map<Object, Object> extensions;

  TargetPlatform get platform => _platform ?? defaultTargetPlatform;
  FluxPalette get colorScheme =>
      _scheme ??
      (brightness == Brightness.dark ? FluxPalette.dark : FluxPalette.light);
  FluxTypeScale get textTheme =>
      _scale ??
      FluxTypeScale(
        titleMedium: text.title,
        bodyLarge: text.rowTitle,
        bodyMedium: text.body,
        labelLarge: text.label,
        bodySmall: text.detail,
      );
  FluxTypeScale get primaryTextTheme => _primaryScale ?? textTheme;
  T? extension<T extends Object>() => extensions[T] as T?;

  static Map<Object, Object> _byType(Iterable<Object> values) => values.isEmpty
      ? const {}
      : Map.unmodifiable({
          for (final value in values)
            (value is FluxThemeExtension ? value.type : value.runtimeType):
                value,
        });

  static FluxTypography _text(FluxTypeScale scale) => (
    title: scale.titleMedium ?? const TextStyle(),
    rowTitle: scale.bodyLarge ?? const TextStyle(),
    body: scale.bodyMedium ?? const TextStyle(),
    label: scale.labelLarge ?? const TextStyle(),
    detail: scale.bodySmall ?? const TextStyle(),
  );

  FluxThemeData copyWith({
    Brightness? brightness,
    FluxColors? colors,
    FluxTypography? text,
    FluxShapes? shapes,
    FluxDensity? density,
    FluxPalette? colorScheme,
    FluxTypeScale? textTheme,
    FluxTypeScale? primaryTextTheme,
    TargetPlatform? platform,
    Color? page,
    Color? inactiveTrack,
    IconThemeData? iconTheme,
    Iterable<Object>? extensions,
  }) {
    final values = extensions == null ? this.extensions : _byType(extensions);
    final palette = colorScheme ?? this.colorScheme;
    final emphasis = values[FluxEmphasis] as FluxEmphasis?;
    final updateColors =
        colorScheme != null ||
        page != null ||
        inactiveTrack != null ||
        this.extensions[FluxEmphasis] != emphasis;
    final newPage =
        page ??
        (this.colors.page == this.colorScheme.surface
            ? palette.surface
            : this.colors.page);
    final track =
        inactiveTrack ??
        (this.colors.inactiveTrack == this.colorScheme.secondaryContainer
            ? palette.secondaryContainer
            : this.colors.inactiveTrack);
    return FluxThemeData(
      brightness: brightness ?? colorScheme?.brightness ?? this.brightness,
      colors:
          colors ??
          (updateColors
              ? (emphasis ?? FluxEmphasis.fallback(palette)).colorsFor(
                  palette,
                  page: newPage,
                  inactiveTrack: track,
                )
              : this.colors),
      text: text ?? (textTheme == null ? this.text : _text(textTheme)),
      shapes:
          shapes ??
          extensions?.whereType<FluxShapes>().firstOrNull ??
          this.shapes,
      density: density ?? this.density,
      colorScheme: colorScheme ?? _scheme,
      textTheme: textTheme ?? (text == null ? _scale : null),
      primaryTextTheme: primaryTextTheme ?? _primaryScale,
      platform: platform ?? _platform,
      iconTheme: iconTheme ?? this.iconTheme,
      extensions: values,
    );
  }

  /// 主题动画在作用域内只计算一次，控件直接消费当帧快照。
  static FluxThemeData lerp(FluxThemeData a, FluxThemeData b, double t) {
    if (identical(a, b) || t <= 0) return a;
    if (t >= 1) return b;
    final base = t < .5 ? a : b;
    final values = <Object, Object>{};
    for (final key in {...a.extensions.keys, ...b.extensions.keys}) {
      final left = a.extensions[key];
      final right = b.extensions[key];
      if (left is FluxThemeExtension &&
          right != null &&
          left.runtimeType == right.runtimeType) {
        values[key] = identical(left, right) ? left : left.lerp(right, t);
      } else if (base.extensions[key] case final value?) {
        values[key] = value;
      }
    }
    final scale = FluxTypeScale.lerp(a.textTheme, b.textTheme, t);
    return FluxThemeData(
      brightness: base.brightness,
      colors: _mixed(a.colors, b.colors, t),
      text: _text(scale),
      colorScheme: FluxPalette.lerp(a.colorScheme, b.colorScheme, t),
      textTheme: scale,
      primaryTextTheme: FluxTypeScale.lerp(
        a.primaryTextTheme,
        b.primaryTextTheme,
        t,
      ),
      platform: base.platform,
      density: base.density,
      shapes:
          values.values.whereType<FluxShapes>().firstOrNull ??
          FluxShapes.interpolate(a.shapes, b.shapes, t),
      iconTheme: IconThemeData.lerp(a.iconTheme, b.iconTheme, t),
      extensions: Map.unmodifiable(values),
    );
  }

  static FluxColors _mixed(FluxColors a, FluxColors b, double t) => (
    surface: Color.lerp(a.surface, b.surface, t)!,
    page: Color.lerp(a.page, b.page, t)!,
    blurTint: Color.lerp(a.blurTint, b.blurTint, t)!,
    inverseSurface: Color.lerp(a.inverseSurface, b.inverseSurface, t)!,
    onInverseSurface: Color.lerp(a.onInverseSurface, b.onInverseSurface, t)!,
    panel: Color.lerp(a.panel, b.panel, t)!,
    panelHigh: Color.lerp(a.panelHigh, b.panelHigh, t)!,
    panelHighest: Color.lerp(a.panelHighest, b.panelHighest, t)!,
    outline: Color.lerp(a.outline, b.outline, t)!,
    shadow: Color.lerp(a.shadow, b.shadow, t)!,
    tonal: Color.lerp(a.tonal, b.tonal, t)!,
    onTonal: Color.lerp(a.onTonal, b.onTonal, t)!,
    foreground: Color.lerp(a.foreground, b.foreground, t)!,
    secondary: Color.lerp(a.secondary, b.secondary, t)!,
    border: Color.lerp(a.border, b.border, t)!,
    accent: Color.lerp(a.accent, b.accent, t)!,
    onAccent: Color.lerp(a.onAccent, b.onAccent, t)!,
    accentForeground: Color.lerp(a.accentForeground, b.accentForeground, t)!,
    selected: Color.lerp(a.selected, b.selected, t)!,
    onSelected: Color.lerp(a.onSelected, b.onSelected, t)!,
    selectedForeground: Color.lerp(
      a.selectedForeground,
      b.selectedForeground,
      t,
    )!,
    inactiveTrack: Color.lerp(a.inactiveTrack, b.inactiveTrack, t)!,
    progress: Color.lerp(a.progress, b.progress, t)!,
    link: Color.lerp(a.link, b.link, t)!,
    danger: Color.lerp(a.danger, b.danger, t)!,
    disabled: Color.lerp(a.disabled, b.disabled, t)!,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxThemeData &&
          brightness == other.brightness &&
          density == other.density &&
          shapes == other.shapes &&
          colors == other.colors &&
          text == other.text &&
          _platform == other._platform &&
          iconTheme == other.iconTheme &&
          _scheme == other._scheme &&
          _scale == other._scale &&
          _primaryScale == other._primaryScale &&
          mapEquals(extensions, other.extensions);

  @override
  int get hashCode => Object.hash(
    brightness,
    colors,
    text,
    shapes,
    density,
    _platform,
    iconTheme,
    _scheme,
    _scale,
    _primaryScale,
    Object.hashAllUnordered(extensions.values),
  );
}

/// 组件、路由与浮层在当前作用域读取同一份主题。局部主题可随浮层捕获。
class FluxTheme extends InheritedTheme {
  const FluxTheme({super.key, required this.data, required super.child});

  final FluxThemeData data;

  static FluxThemeData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxTheme>()?.data;

  // 纯 WidgetsApp 下也可使用单个控件，按明暗和平台复用不可变默认数据。
  static final _defaults = <(Brightness, TargetPlatform), FluxThemeData>{};

  static FluxThemeData of(BuildContext context) {
    final data = maybeOf(context);
    if (data != null) return data;
    final mode =
        MediaQuery.maybePlatformBrightnessOf(context) ?? Brightness.light;
    final platform = defaultTargetPlatform;
    return _defaults[(mode, platform)] ??= FluxThemeData.standard(
      brightness: mode,
      platform: platform,
    );
  }

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxTheme(data: data, child: child);

  @override
  bool updateShouldNotify(FluxTheme oldWidget) => data != oldWidget.data;
}
