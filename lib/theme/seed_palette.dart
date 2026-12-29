import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

/// 与外观偏好的持久化名称和顺序保持一致。
enum SeedVariant {
  tonalSpot,
  fidelity,
  monochrome,
  neutral,
  vibrant,
  expressive,
  content,
  rainbow,
  fruitSalad,
}

/// 仅在主题装配时运行色彩算法。拖动取色器等一次性颜色不进入常用色缓存。
FluxPalette buildSeedPalette({
  required Color seedColor,
  Brightness brightness = Brightness.light,
  SeedVariant variant = SeedVariant.tonalSpot,
}) {
  final create = switch (variant) {
    SeedVariant.tonalSpot => SchemeTonalSpot.new,
    SeedVariant.fidelity => SchemeFidelity.new,
    SeedVariant.monochrome => SchemeMonochrome.new,
    SeedVariant.neutral => SchemeNeutral.new,
    SeedVariant.vibrant => SchemeVibrant.new,
    SeedVariant.expressive => SchemeExpressive.new,
    SeedVariant.content => SchemeContent.new,
    SeedVariant.rainbow => SchemeRainbow.new,
    SeedVariant.fruitSalad => SchemeFruitSalad.new,
  };
  final scheme = create(
    sourceColorHct: Hct.fromInt(seedColor.toARGB32()),
    isDark: brightness == Brightness.dark,
    contrastLevel: 0,
  );
  return FluxPalette.generate(
    brightness,
    (role) => Color(switch (role) {
      // 表面叠色与强调色同源，即使强调色因对比度修正也保持一致。
      FluxColorRole.primary || FluxColorRole.surfaceTint => scheme.primary,
      FluxColorRole.onPrimary => scheme.onPrimary,
      FluxColorRole.primaryContainer => scheme.primaryContainer,
      FluxColorRole.onPrimaryContainer => scheme.onPrimaryContainer,
      FluxColorRole.primaryFixed => scheme.primaryFixed,
      FluxColorRole.primaryFixedDim => scheme.primaryFixedDim,
      FluxColorRole.onPrimaryFixed => scheme.onPrimaryFixed,
      FluxColorRole.onPrimaryFixedVariant => scheme.onPrimaryFixedVariant,
      FluxColorRole.secondary => scheme.secondary,
      FluxColorRole.onSecondary => scheme.onSecondary,
      FluxColorRole.secondaryContainer => scheme.secondaryContainer,
      FluxColorRole.onSecondaryContainer => scheme.onSecondaryContainer,
      FluxColorRole.secondaryFixed => scheme.secondaryFixed,
      FluxColorRole.secondaryFixedDim => scheme.secondaryFixedDim,
      FluxColorRole.onSecondaryFixed => scheme.onSecondaryFixed,
      FluxColorRole.onSecondaryFixedVariant => scheme.onSecondaryFixedVariant,
      FluxColorRole.tertiary => scheme.tertiary,
      FluxColorRole.onTertiary => scheme.onTertiary,
      FluxColorRole.tertiaryContainer => scheme.tertiaryContainer,
      FluxColorRole.onTertiaryContainer => scheme.onTertiaryContainer,
      FluxColorRole.tertiaryFixed => scheme.tertiaryFixed,
      FluxColorRole.tertiaryFixedDim => scheme.tertiaryFixedDim,
      FluxColorRole.onTertiaryFixed => scheme.onTertiaryFixed,
      FluxColorRole.onTertiaryFixedVariant => scheme.onTertiaryFixedVariant,
      FluxColorRole.error => scheme.error,
      FluxColorRole.onError => scheme.onError,
      FluxColorRole.errorContainer => scheme.errorContainer,
      FluxColorRole.onErrorContainer => scheme.onErrorContainer,
      FluxColorRole.inversePrimary => scheme.inversePrimary,
      FluxColorRole.surface => scheme.surface,
      FluxColorRole.onSurface => scheme.onSurface,
      FluxColorRole.onSurfaceVariant => scheme.onSurfaceVariant,
      FluxColorRole.surfaceDim => scheme.surfaceDim,
      FluxColorRole.surfaceBright => scheme.surfaceBright,
      FluxColorRole.surfaceContainerLowest => scheme.surfaceContainerLowest,
      FluxColorRole.surfaceContainerLow => scheme.surfaceContainerLow,
      FluxColorRole.surfaceContainer => scheme.surfaceContainer,
      FluxColorRole.surfaceContainerHigh => scheme.surfaceContainerHigh,
      FluxColorRole.surfaceContainerHighest => scheme.surfaceContainerHighest,
      FluxColorRole.outline => scheme.outline,
      FluxColorRole.outlineVariant => scheme.outlineVariant,
      FluxColorRole.inverseSurface => scheme.inverseSurface,
      FluxColorRole.onInverseSurface => scheme.inverseOnSurface,
      FluxColorRole.shadow => scheme.shadow,
      FluxColorRole.scrim => scheme.scrim,
    }),
  );
}
