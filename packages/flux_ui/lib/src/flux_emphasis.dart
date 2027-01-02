import 'package:flutter/widgets.dart';

import 'flux_palette.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';

/// 入口与选中可分别配色。实心底色默认跟随各自的前景色。
@immutable
class FluxEmphasis extends FluxThemeExtension<FluxEmphasis> {
  const FluxEmphasis({
    required this.accent,
    required this.selected,
    Color? accentFill,
    Color? selectedFill,
    this.link,
  }) : accentFill = accentFill ?? accent,
       selectedFill = selectedFill ?? selected;

  /// 装饰性强调：入口按钮（☰、添加）、区块 / 分组图标、空态大图标，
  /// 以及与之配套的入口文字。
  final Color accent;

  /// 状态强调：已选中的勾、已置顶、已开启、当前排序方向。
  final Color selected;

  /// 实心按钮、开关和徽章要与各自的反色文字成对使用。
  final Color accentFill;
  final Color selectedFill;

  /// 正文链接独立于控件风格，未指定时使用主色。
  final Color? link;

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
    accent: accentFill,
    onAccent: _onControl(accentFill, scheme),
    accentForeground: accent,
    selected: selectedFill,
    onSelected: _onControl(selectedFill, scheme),
    selectedForeground: selected,
    inactiveTrack: inactiveTrack ?? scheme.secondaryContainer,
    progress: scheme.primary,
    link: link ?? scheme.primary,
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
  FluxEmphasis copyWith({
    Color? accent,
    Color? selected,
    Color? accentFill,
    Color? selectedFill,
    Color? link,
  }) => FluxEmphasis(
    accent: accent ?? this.accent,
    selected: selected ?? this.selected,
    accentFill:
        accentFill ?? (this.accentFill == this.accent ? null : this.accentFill),
    selectedFill:
        selectedFill ??
        (this.selectedFill == this.selected ? null : this.selectedFill),
    link: link ?? this.link,
  );

  @override
  FluxEmphasis lerp(covariant FluxEmphasis? other, double t) {
    if (other == null) return this;
    return FluxEmphasis(
      accent: Color.lerp(accent, other.accent, t)!,
      selected: Color.lerp(selected, other.selected, t)!,
      accentFill: Color.lerp(accentFill, other.accentFill, t)!,
      selectedFill: Color.lerp(selectedFill, other.selectedFill, t)!,
      link: link == null || other.link == null
          ? (t < .5 ? link : other.link)
          : Color.lerp(link, other.link, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FluxEmphasis &&
      other.accent == accent &&
      other.selected == selected &&
      other.accentFill == accentFill &&
      other.selectedFill == selectedFill &&
      other.link == link;

  @override
  int get hashCode =>
      Object.hash(accent, selected, accentFill, selectedFill, link);
}

extension FluxEmphasisContext on BuildContext {
  FluxEmphasis get emphasis => FluxEmphasis.of(FluxTheme.of(this));
}
