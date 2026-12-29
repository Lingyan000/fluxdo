import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';

import '../utils/seed_color_scheme.dart';
import 'accent_colors.dart';
import 'app_colors.dart';
import 'color_scheme_roles.dart';
import 'neutral_ramps.dart';
import 'theme_spec.dart';

/// 一次主题解析生成明暗两套 FluxPalette、语义色和 AppWindow 的 themeMode。
class ResolvedTheme {
  const ResolvedTheme({
    required this.light,
    required this.dark,
    required this.lightColors,
    required this.darkColors,
    required this.mode,
  });

  final FluxPalette light;
  final FluxPalette dark;
  final AppColors lightColors;
  final AppColors darkColors;
  final FluxThemeMode mode;
}

/// 主题合成器：把 [ThemeSpec] 与用户选择（强调色、纯黑）解析成
/// 明暗两套 ColorScheme。
///
/// - Material 主题（未开纯黑）走 [SeedColorScheme.from] 的完整
///   fromSeed 方案：中性表面带种子色相，这是一直以来的默认外观；
/// - 简约主题、纯黑修饰走合成路径：彩色 role 来自 [AccentColors]，
///   中性 role 来自 [NeutralRamp]（无色相中性灰，不被种子色染色）；
/// - 固定配色主题：两类 role 都由主题关键色推导，最后应用主题的逐 role
///   覆盖。
///
/// 合成路径的所有 role 显式给出，不依赖 ColorScheme 的缺省回退。
class ThemeResolver {
  ThemeResolver._();

  /// 合成单个 ColorScheme：彩色 role 来自 [accent]，中性 role 来自 [neutral]。
  static FluxPalette resolveColorScheme({
    required AccentColors accent,
    required NeutralRamp neutral,
    required Brightness brightness,
  }) {
    return FluxPalette.generate(
      brightness,
      (role) => switch (role) {
        // ── 彩色 role：来自强调色组 ──
        FluxColorRole.primary => accent.primary,
        FluxColorRole.onPrimary => accent.onPrimary,
        FluxColorRole.primaryContainer => accent.primaryContainer,
        FluxColorRole.onPrimaryContainer => accent.onPrimaryContainer,
        FluxColorRole.primaryFixed => accent.primaryFixed,
        FluxColorRole.primaryFixedDim => accent.primaryFixedDim,
        FluxColorRole.onPrimaryFixed => accent.onPrimaryFixed,
        FluxColorRole.onPrimaryFixedVariant => accent.onPrimaryFixedVariant,
        FluxColorRole.secondary => accent.secondary,
        FluxColorRole.onSecondary => accent.onSecondary,
        FluxColorRole.secondaryContainer => accent.secondaryContainer,
        FluxColorRole.onSecondaryContainer => accent.onSecondaryContainer,
        FluxColorRole.secondaryFixed => accent.secondaryFixed,
        FluxColorRole.secondaryFixedDim => accent.secondaryFixedDim,
        FluxColorRole.onSecondaryFixed => accent.onSecondaryFixed,
        FluxColorRole.onSecondaryFixedVariant => accent.onSecondaryFixedVariant,
        FluxColorRole.tertiary => accent.tertiary,
        FluxColorRole.onTertiary => accent.onTertiary,
        FluxColorRole.tertiaryContainer => accent.tertiaryContainer,
        FluxColorRole.onTertiaryContainer => accent.onTertiaryContainer,
        FluxColorRole.tertiaryFixed => accent.tertiaryFixed,
        FluxColorRole.tertiaryFixedDim => accent.tertiaryFixedDim,
        FluxColorRole.onTertiaryFixed => accent.onTertiaryFixed,
        FluxColorRole.onTertiaryFixedVariant => accent.onTertiaryFixedVariant,
        FluxColorRole.error => accent.error,
        FluxColorRole.onError => accent.onError,
        FluxColorRole.errorContainer => accent.errorContainer,
        FluxColorRole.onErrorContainer => accent.onErrorContainer,
        FluxColorRole.inversePrimary => accent.inversePrimary,
        FluxColorRole.surfaceTint => accent.primary,
        // ── 中性 role：来自中性层 ──
        FluxColorRole.surface => neutral.surface,
        FluxColorRole.onSurface => neutral.onSurface,
        FluxColorRole.onSurfaceVariant => neutral.onSurfaceVariant,
        FluxColorRole.surfaceDim => neutral.surfaceDim,
        FluxColorRole.surfaceBright => neutral.surfaceBright,
        FluxColorRole.surfaceContainerLowest => neutral.surfaceContainerLowest,
        FluxColorRole.surfaceContainerLow => neutral.surfaceContainerLow,
        FluxColorRole.surfaceContainer => neutral.surfaceContainer,
        FluxColorRole.surfaceContainerHigh => neutral.surfaceContainerHigh,
        FluxColorRole.surfaceContainerHighest =>
          neutral.surfaceContainerHighest,
        FluxColorRole.outline => neutral.outline,
        FluxColorRole.outlineVariant => neutral.outlineVariant,
        FluxColorRole.inverseSurface => neutral.inverseSurface,
        FluxColorRole.onInverseSurface => neutral.onInverseSurface,
        FluxColorRole.shadow => neutral.shadow,
        FluxColorRole.scrim => neutral.scrim,
      },
    );
  }

  /// 解析整套主题。
  ///
  /// - [seed] 是生成式主题的种子色；固定配色主题用 [accentId] 选中的
  ///   自带强调色（找不到时取第一个），主题允许自定义时 `#RRGGBB` 形式
  ///   的 [accentId] 直接作为强调色；
  /// - [black] 只作用于深色一侧，且只对声明了
  ///   [ThemeSpec.supportsPureBlack] 的主题生效，主题模式选择不变。
  ///
  /// 表面类 role 提供不透明基色，阅读内容通过 `PageBackgroundScope`
  /// 选择透明填充，让页面底层的自定义背景透出。
  static ResolvedTheme resolve({
    required ThemeSpec spec,
    required FluxThemeMode mode,
    required bool black,
    required Color seed,
    required SeedVariant variant,
    String? accentId,
  }) {
    (FluxPalette, AppColors) schemeFor(Brightness brightness) {
      final useBlack =
          black && spec.supportsPureBlack && brightness == Brightness.dark;
      if (!spec.isGenerated) {
        return _fixedScheme(
          spec: spec,
          brightness: brightness,
          accentId: accentId,
          pureBlack: useBlack,
        );
      }
      final neutral = spec.surface == GeneratedSurface.neutral;
      if (neutral || useBlack) {
        // 合成路径：彩色 role 来自种子，中性 role 来自中性层
        final light = brightness == Brightness.light;
        final base = useBlack
            ? NeutralRamp.black
            : neutral
            ? (light ? NeutralRamp.zincLight : NeutralRamp.zincDark)
            : light
            ? NeutralRamp.light
            : NeutralRamp.dark;
        final scheme = resolveColorScheme(
          accent: AccentColors.fromSeed(
            seedColor: seed,
            brightness: brightness,
            variant: variant,
          ),
          neutral: base,
          brightness: brightness,
        );
        return (scheme, AppColors.material(brightness));
      }
      // 原始路径：完整 fromSeed，表面带种子色相
      final scheme = SeedColorScheme.from(
        seedColor: seed,
        brightness: brightness,
        variant: variant,
      );
      return (scheme, AppColors.material(brightness));
    }

    final (light, lightColors) = schemeFor(Brightness.light);
    final (dark, darkColors) = schemeFor(Brightness.dark);
    return ResolvedTheme(
      light: light,
      dark: dark,
      lightColors: lightColors,
      darkColors: darkColors,
      mode: mode,
    );
  }

  static (FluxPalette, AppColors) _fixedScheme({
    required ThemeSpec spec,
    required Brightness brightness,
    required String? accentId,
    required bool pureBlack,
  }) {
    final palette = spec.paletteOf(brightness);
    final ramp = NeutralRamp.derive(
      brightness: brightness,
      surface: palette.bg,
      onSurface: palette.fg,
      onSurfaceVariant: palette.fgMuted,
      outlineVariant: palette.border,
      outline: palette.outline,
      pureBlack: pureBlack,
    );
    // tertiary 取强调色列表里的下一个，让三色都来自主题自己的色板
    final accents = spec.accents;
    final custom =
        spec.allowCustomAccent && (accentId?.startsWith('#') ?? false)
        ? ThemeSpecColor.tryParse(accentId)
        : null;
    final accent = spec.accentOf(accentId);
    final next = custom != null
        ? accents.first
        : accents.length > 1
        ? accents[(accents.indexOf(accent) + 1) % accents.length]
        : null;
    final scheme = resolveColorScheme(
      accent: AccentColors.fromFixed(
        accent: custom ?? accent.of(brightness),
        brightness: brightness,
        bg: ramp.surface,
        fg: ramp.onSurface,
        fgMuted: ramp.onSurfaceVariant,
        tertiary: next?.of(brightness),
        error: palette.error,
      ),
      neutral: ramp,
      brightness: brightness,
    );
    // 表面类覆盖是按主题原底色调的：纯黑已经替换了表面，再应用
    // 会把修饰冲掉，此时只保留强调色类覆盖
    final overrides = pureBlack
        ? {
            for (final e in palette.roles.entries)
              if (!NeutralRamp.roleNames.contains(e.key)) e.key: e.value,
          }
        : palette.roles;
    final resolved = ColorSchemeRoles.apply(scheme, overrides);
    final isLight = brightness == Brightness.light;
    final colors = AppColors.fromHues(
      base: palette.hues,
      brightness: brightness,
      surface: ramp.surface,
      onSurface: resolved.onSurface,
      onSurfaceVariant: resolved.onSurfaceVariant,
      codeBackground: isLight
          ? ramp.surfaceContainerHigh
          : ramp.surfaceContainerLowest,
    );
    return (resolved, colors);
  }
}
