import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 源色角色。角色名也用于主题文件，明暗缺省值保留应用的原始色阶。
enum FluxColorRole {
  primary(0xff6750a4, 0xffd0bcff),
  onPrimary(0xffffffff, 0xff381e72),
  primaryContainer(0xffeaddff, 0xff4f378b),
  onPrimaryContainer(0xff4f378b, 0xffeaddff),
  primaryFixed(0xffeaddff, 0xffeaddff),
  primaryFixedDim(0xffd0bcff, 0xffd0bcff),
  onPrimaryFixed(0xff21005d, 0xff21005d),
  onPrimaryFixedVariant(0xff4f378b, 0xff4f378b),
  secondary(0xff625b71, 0xffccc2dc),
  onSecondary(0xffffffff, 0xff332d41),
  secondaryContainer(0xffe8def8, 0xff4a4458),
  onSecondaryContainer(0xff4a4458, 0xffe8def8),
  secondaryFixed(0xffe8def8, 0xffe8def8),
  secondaryFixedDim(0xffccc2dc, 0xffccc2dc),
  onSecondaryFixed(0xff1d192b, 0xff1d192b),
  onSecondaryFixedVariant(0xff4a4458, 0xff4a4458),
  tertiary(0xff7d5260, 0xffefb8c8),
  onTertiary(0xffffffff, 0xff492532),
  tertiaryContainer(0xffffd8e4, 0xff633b48),
  onTertiaryContainer(0xff633b48, 0xffffd8e4),
  tertiaryFixed(0xffffd8e4, 0xffffd8e4),
  tertiaryFixedDim(0xffefb8c8, 0xffefb8c8),
  onTertiaryFixed(0xff31111d, 0xff31111d),
  onTertiaryFixedVariant(0xff633b48, 0xff633b48),
  error(0xffb3261e, 0xfff2b8b5),
  onError(0xffffffff, 0xff601410),
  errorContainer(0xfff9dedc, 0xff8c1d18),
  onErrorContainer(0xff8c1d18, 0xfff9dedc),
  inversePrimary(0xffd0bcff, 0xff6750a4),
  surfaceTint(0xff6750a4, 0xffd0bcff),
  surface(0xfffef7ff, 0xff141218),
  onSurface(0xff1d1b20, 0xffe6e0e9),
  onSurfaceVariant(0xff49454f, 0xffcac4d0),
  surfaceDim(0xffded8e1, 0xff141218),
  surfaceBright(0xfffef7ff, 0xff3b383e),
  surfaceContainerLowest(0xffffffff, 0xff0f0d13),
  surfaceContainerLow(0xfff7f2fa, 0xff1d1b20),
  surfaceContainer(0xfff3edf7, 0xff211f26),
  surfaceContainerHigh(0xffece6f0, 0xff2b2930),
  surfaceContainerHighest(0xffe6e0e9, 0xff36343b),
  outline(0xff79747e, 0xff938f99),
  outlineVariant(0xffcac4d0, 0xff49454f),
  inverseSurface(0xff322f35, 0xffe6e0e9),
  onInverseSurface(0xfff5eff7, 0xff322f35),
  shadow(0xff000000, 0xff000000),
  scrim(0xff000000, 0xff000000);

  const FluxColorRole(this._light, this._dark);
  final int _light;
  final int _dark;

  Color fallback(Brightness brightness) =>
      Color(brightness == Brightness.dark ? _dark : _light);
}

/// 配色在创建主题时一次性求值。控件直接按索引读取，局部覆盖与插值不修改源色板。
@immutable
final class FluxPalette {
  const FluxPalette._(this.brightness, this._values);

  factory FluxPalette.generate(
    Brightness brightness,
    Color Function(FluxColorRole role) value,
  ) => FluxPalette._(
    brightness,
    FluxColorRole.values.map(value).toList(growable: false),
  );

  static final light = FluxPalette.generate(
    Brightness.light,
    (role) => role.fallback(Brightness.light),
  );
  static final dark = FluxPalette.generate(
    Brightness.dark,
    (role) => role.fallback(Brightness.dark),
  );

  final Brightness brightness;
  final List<Color> _values;

  Color operator [](FluxColorRole role) => _values[role.index];

  Color get primary => this[FluxColorRole.primary];
  Color get onPrimary => this[FluxColorRole.onPrimary];
  Color get primaryContainer => this[FluxColorRole.primaryContainer];
  Color get onPrimaryContainer => this[FluxColorRole.onPrimaryContainer];
  Color get primaryFixed => this[FluxColorRole.primaryFixed];
  Color get primaryFixedDim => this[FluxColorRole.primaryFixedDim];
  Color get onPrimaryFixed => this[FluxColorRole.onPrimaryFixed];
  Color get onPrimaryFixedVariant => this[FluxColorRole.onPrimaryFixedVariant];
  Color get secondary => this[FluxColorRole.secondary];
  Color get onSecondary => this[FluxColorRole.onSecondary];
  Color get secondaryContainer => this[FluxColorRole.secondaryContainer];
  Color get onSecondaryContainer => this[FluxColorRole.onSecondaryContainer];
  Color get secondaryFixed => this[FluxColorRole.secondaryFixed];
  Color get secondaryFixedDim => this[FluxColorRole.secondaryFixedDim];
  Color get onSecondaryFixed => this[FluxColorRole.onSecondaryFixed];
  Color get onSecondaryFixedVariant =>
      this[FluxColorRole.onSecondaryFixedVariant];
  Color get tertiary => this[FluxColorRole.tertiary];
  Color get onTertiary => this[FluxColorRole.onTertiary];
  Color get tertiaryContainer => this[FluxColorRole.tertiaryContainer];
  Color get onTertiaryContainer => this[FluxColorRole.onTertiaryContainer];
  Color get tertiaryFixed => this[FluxColorRole.tertiaryFixed];
  Color get tertiaryFixedDim => this[FluxColorRole.tertiaryFixedDim];
  Color get onTertiaryFixed => this[FluxColorRole.onTertiaryFixed];
  Color get onTertiaryFixedVariant =>
      this[FluxColorRole.onTertiaryFixedVariant];
  Color get error => this[FluxColorRole.error];
  Color get onError => this[FluxColorRole.onError];
  Color get errorContainer => this[FluxColorRole.errorContainer];
  Color get onErrorContainer => this[FluxColorRole.onErrorContainer];
  Color get inversePrimary => this[FluxColorRole.inversePrimary];
  Color get surfaceTint => this[FluxColorRole.surfaceTint];
  Color get surface => this[FluxColorRole.surface];
  Color get onSurface => this[FluxColorRole.onSurface];
  Color get onSurfaceVariant => this[FluxColorRole.onSurfaceVariant];
  Color get surfaceDim => this[FluxColorRole.surfaceDim];
  Color get surfaceBright => this[FluxColorRole.surfaceBright];
  Color get surfaceContainerLowest =>
      this[FluxColorRole.surfaceContainerLowest];
  Color get surfaceContainerLow => this[FluxColorRole.surfaceContainerLow];
  Color get surfaceContainer => this[FluxColorRole.surfaceContainer];
  Color get surfaceContainerHigh => this[FluxColorRole.surfaceContainerHigh];
  Color get surfaceContainerHighest =>
      this[FluxColorRole.surfaceContainerHighest];
  Color get outline => this[FluxColorRole.outline];
  Color get outlineVariant => this[FluxColorRole.outlineVariant];
  Color get inverseSurface => this[FluxColorRole.inverseSurface];
  Color get onInverseSurface => this[FluxColorRole.onInverseSurface];
  Color get shadow => this[FluxColorRole.shadow];
  Color get scrim => this[FluxColorRole.scrim];

  FluxPalette withRoles(Map<FluxColorRole, Color> overrides) =>
      overrides.isEmpty
      ? this
      : FluxPalette.generate(
          brightness,
          (role) => overrides[role] ?? this[role],
        );

  static FluxPalette lerp(FluxPalette a, FluxPalette b, double t) {
    if (t == 0 || identical(a, b)) return a;
    if (t == 1) return b;
    return FluxPalette.generate(
      t < .5 ? a.brightness : b.brightness,
      (role) => Color.lerp(a[role], b[role], t)!,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxPalette &&
          other.brightness == brightness &&
          listEquals(_values, other._values);

  @override
  int get hashCode => Object.hash(brightness, Object.hashAll(_values));
}
