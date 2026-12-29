import 'package:flutter/widgets.dart';

import 'flux_palette.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';

/// 入口与选中可分别配色。普通链接保留主题主色。
@immutable
class FluxEmphasis extends FluxThemeExtension<FluxEmphasis> {
  const FluxEmphasis({required this.accent, required this.selected});

  /// 装饰性强调：入口按钮（☰、添加）、区块 / 分组图标、空态大图标，
  /// 以及与之配套的入口文字。
  final Color accent;

  /// 状态强调：已选中的勾、已置顶、已开启、当前排序方向。
  final Color selected;

  factory FluxEmphasis.fallback(FluxPalette scheme) =>
      FluxEmphasis(accent: scheme.primary, selected: scheme.primary);

  /// 从 [theme] 取 token（只有 FluxThemeData、没有 context 的地方用）。
  static FluxEmphasis of(FluxThemeData theme) =>
      theme.extension<FluxEmphasis>() ??
      FluxEmphasis.fallback(theme.colorScheme);

  /// 配色只在宿主转换一次。墨色控件与文字链接保留各自的颜色。
  FluxColors colorsFor(
    FluxPalette scheme, {
    Color? inactiveTrack,
    Color? page,
  }) => (
    surface: scheme.surface,
    page: page ?? scheme.surface,
    blurTint: scheme.brightness == Brightness.dark
        ? scheme.surfaceContainer
        : scheme.surfaceContainerLowest,
    inverseSurface: scheme.inverseSurface,
    onInverseSurface: scheme.onInverseSurface,
    panel: scheme.surfaceContainerLow,
    panelHigh: scheme.surfaceContainerHigh,
    panelHighest: scheme.surfaceContainerHighest,
    outline: scheme.outline,
    shadow: scheme.shadow,
    tonal: scheme.secondaryContainer,
    onTonal: scheme.onSecondaryContainer,
    foreground: scheme.onSurface,
    secondary: scheme.onSurfaceVariant,
    border: scheme.outlineVariant,
    accent: accent,
    onAccent: _onControl(accent, scheme),
    selected: selected,
    onSelected: _onControl(selected, scheme),
    inactiveTrack: inactiveTrack ?? scheme.secondaryContainer,
    progress: scheme.primary,
    link: scheme.primary,
    danger: scheme.error,
    disabled: scheme.onSurface.withValues(alpha: 0.38),
  );

  // 优先沿用宿主已校准的色对。局部指定独立强调色时取对比度更高的一端。
  static Color _onControl(Color color, FluxPalette scheme) {
    if (color == scheme.primary) return scheme.onPrimary;
    if (color == scheme.onSurface) return scheme.surface;
    return color.computeLuminance() > 0.179
        ? FluxSwatches.black
        : FluxSwatches.white;
  }

  @override
  FluxEmphasis copyWith({Color? accent, Color? selected}) => FluxEmphasis(
    accent: accent ?? this.accent,
    selected: selected ?? this.selected,
  );

  @override
  FluxEmphasis lerp(covariant FluxEmphasis? other, double t) {
    if (other == null) return this;
    return FluxEmphasis(
      accent: Color.lerp(accent, other.accent, t)!,
      selected: Color.lerp(selected, other.selected, t)!,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FluxEmphasis &&
      other.accent == accent &&
      other.selected == selected;

  @override
  int get hashCode => Object.hash(accent, selected);
}

extension FluxEmphasisContext on BuildContext {
  FluxEmphasis get emphasis => FluxEmphasis.of(FluxTheme.of(this));
}
