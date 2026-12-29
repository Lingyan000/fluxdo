import 'package:flutter/widgets.dart';

/// 独立于宿主的文字等级。同一角色用于测量和显示，字号缩放交由 MediaQuery。
@immutable
final class FluxTypeScale {
  const FluxTypeScale({
    this.displayLarge,
    this.displayMedium,
    this.displaySmall,
    this.headlineLarge,
    this.headlineMedium,
    this.headlineSmall,
    this.titleLarge,
    this.titleMedium,
    this.titleSmall,
    this.bodyLarge,
    this.bodyMedium,
    this.bodySmall,
    this.labelLarge,
    this.labelMedium,
    this.labelSmall,
  });

  final TextStyle? displayLarge;
  final TextStyle? displayMedium;
  final TextStyle? displaySmall;
  final TextStyle? headlineLarge;
  final TextStyle? headlineMedium;
  final TextStyle? headlineSmall;
  final TextStyle? titleLarge;
  final TextStyle? titleMedium;
  final TextStyle? titleSmall;
  final TextStyle? bodyLarge;
  final TextStyle? bodyMedium;
  final TextStyle? bodySmall;
  final TextStyle? labelLarge;
  final TextStyle? labelMedium;
  final TextStyle? labelSmall;

  /// 跟随系统时使用平台字体名称。Linux 留空，由系统字体配置选择。
  static String? systemFamily(TargetPlatform platform) => switch (platform) {
    TargetPlatform.iOS => 'CupertinoSystemText',
    TargetPlatform.macOS => '.AppleSystemUIFont',
    TargetPlatform.windows => 'Segoe UI',
    TargetPlatform.android || TargetPlatform.fuchsia => 'Roboto',
    TargetPlatform.linux => null,
  };

  factory FluxTypeScale.standard({
    required Color color,
    String? fontFamily,
    List<String>? fontFamilyFallback,
  }) {
    TextStyle role(
      double size,
      double height,
      double spacing,
      FontWeight weight,
    ) => TextStyle(
      inherit: false,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      color: color,
      fontSize: size,
      height: height,
      leadingDistribution: TextLeadingDistribution.even,
      letterSpacing: spacing,
      fontWeight: weight,
      textBaseline: TextBaseline.alphabetic,
      decoration: TextDecoration.none,
    );
    return FluxTypeScale(
      displayLarge: role(57, 1.12, -0.25, FontWeight.w400),
      displayMedium: role(45, 1.16, 0, FontWeight.w400),
      displaySmall: role(36, 1.22, 0, FontWeight.w400),
      headlineLarge: role(32, 1.25, 0, FontWeight.w400),
      headlineMedium: role(28, 1.29, 0, FontWeight.w400),
      headlineSmall: role(24, 1.33, 0, FontWeight.w400),
      titleLarge: role(22, 1.27, 0, FontWeight.w400),
      titleMedium: role(16, 1.5, 0.15, FontWeight.w500),
      titleSmall: role(14, 1.43, 0.1, FontWeight.w500),
      bodyLarge: role(16, 1.5, 0.5, FontWeight.w400),
      bodyMedium: role(14, 1.43, 0.25, FontWeight.w400),
      bodySmall: role(12, 1.33, 0.4, FontWeight.w400),
      labelLarge: role(14, 1.43, 0.1, FontWeight.w500),
      labelMedium: role(12, 1.33, 0.5, FontWeight.w500),
      labelSmall: role(11, 1.45, 0.5, FontWeight.w500),
    );
  }

  FluxTypeScale copyWith({
    TextStyle? displayLarge,
    TextStyle? displayMedium,
    TextStyle? displaySmall,
    TextStyle? headlineLarge,
    TextStyle? headlineMedium,
    TextStyle? headlineSmall,
    TextStyle? titleLarge,
    TextStyle? titleMedium,
    TextStyle? titleSmall,
    TextStyle? bodyLarge,
    TextStyle? bodyMedium,
    TextStyle? bodySmall,
    TextStyle? labelLarge,
    TextStyle? labelMedium,
    TextStyle? labelSmall,
  }) => FluxTypeScale(
    displayLarge: displayLarge ?? this.displayLarge,
    displayMedium: displayMedium ?? this.displayMedium,
    displaySmall: displaySmall ?? this.displaySmall,
    headlineLarge: headlineLarge ?? this.headlineLarge,
    headlineMedium: headlineMedium ?? this.headlineMedium,
    headlineSmall: headlineSmall ?? this.headlineSmall,
    titleLarge: titleLarge ?? this.titleLarge,
    titleMedium: titleMedium ?? this.titleMedium,
    titleSmall: titleSmall ?? this.titleSmall,
    bodyLarge: bodyLarge ?? this.bodyLarge,
    bodyMedium: bodyMedium ?? this.bodyMedium,
    bodySmall: bodySmall ?? this.bodySmall,
    labelLarge: labelLarge ?? this.labelLarge,
    labelMedium: labelMedium ?? this.labelMedium,
    labelSmall: labelSmall ?? this.labelSmall,
  );

  FluxTypeScale merge(FluxTypeScale? other) => other == null
      ? this
      : FluxTypeScale(
          displayLarge:
              displayLarge?.merge(other.displayLarge) ?? other.displayLarge,
          displayMedium:
              displayMedium?.merge(other.displayMedium) ?? other.displayMedium,
          displaySmall:
              displaySmall?.merge(other.displaySmall) ?? other.displaySmall,
          headlineLarge:
              headlineLarge?.merge(other.headlineLarge) ?? other.headlineLarge,
          headlineMedium:
              headlineMedium?.merge(other.headlineMedium) ??
              other.headlineMedium,
          headlineSmall:
              headlineSmall?.merge(other.headlineSmall) ?? other.headlineSmall,
          titleLarge: titleLarge?.merge(other.titleLarge) ?? other.titleLarge,
          titleMedium:
              titleMedium?.merge(other.titleMedium) ?? other.titleMedium,
          titleSmall: titleSmall?.merge(other.titleSmall) ?? other.titleSmall,
          bodyLarge: bodyLarge?.merge(other.bodyLarge) ?? other.bodyLarge,
          bodyMedium: bodyMedium?.merge(other.bodyMedium) ?? other.bodyMedium,
          bodySmall: bodySmall?.merge(other.bodySmall) ?? other.bodySmall,
          labelLarge: labelLarge?.merge(other.labelLarge) ?? other.labelLarge,
          labelMedium:
              labelMedium?.merge(other.labelMedium) ?? other.labelMedium,
          labelSmall: labelSmall?.merge(other.labelSmall) ?? other.labelSmall,
        );

  FluxTypeScale apply({
    String? fontFamily,
    List<String>? fontFamilyFallback,
    Color? color,
  }) {
    TextStyle? adjust(TextStyle? style) => style?.copyWith(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      color: color,
    );
    return FluxTypeScale(
      displayLarge: adjust(displayLarge),
      displayMedium: adjust(displayMedium),
      displaySmall: adjust(displaySmall),
      headlineLarge: adjust(headlineLarge),
      headlineMedium: adjust(headlineMedium),
      headlineSmall: adjust(headlineSmall),
      titleLarge: adjust(titleLarge),
      titleMedium: adjust(titleMedium),
      titleSmall: adjust(titleSmall),
      bodyLarge: adjust(bodyLarge),
      bodyMedium: adjust(bodyMedium),
      bodySmall: adjust(bodySmall),
      labelLarge: adjust(labelLarge),
      labelMedium: adjust(labelMedium),
      labelSmall: adjust(labelSmall),
    );
  }

  static FluxTypeScale lerp(FluxTypeScale a, FluxTypeScale b, double t) {
    if (t == 0 || identical(a, b)) return a;
    if (t == 1) return b;
    return FluxTypeScale(
      displayLarge: TextStyle.lerp(a.displayLarge, b.displayLarge, t),
      displayMedium: TextStyle.lerp(a.displayMedium, b.displayMedium, t),
      displaySmall: TextStyle.lerp(a.displaySmall, b.displaySmall, t),
      headlineLarge: TextStyle.lerp(a.headlineLarge, b.headlineLarge, t),
      headlineMedium: TextStyle.lerp(a.headlineMedium, b.headlineMedium, t),
      headlineSmall: TextStyle.lerp(a.headlineSmall, b.headlineSmall, t),
      titleLarge: TextStyle.lerp(a.titleLarge, b.titleLarge, t),
      titleMedium: TextStyle.lerp(a.titleMedium, b.titleMedium, t),
      titleSmall: TextStyle.lerp(a.titleSmall, b.titleSmall, t),
      bodyLarge: TextStyle.lerp(a.bodyLarge, b.bodyLarge, t),
      bodyMedium: TextStyle.lerp(a.bodyMedium, b.bodyMedium, t),
      bodySmall: TextStyle.lerp(a.bodySmall, b.bodySmall, t),
      labelLarge: TextStyle.lerp(a.labelLarge, b.labelLarge, t),
      labelMedium: TextStyle.lerp(a.labelMedium, b.labelMedium, t),
      labelSmall: TextStyle.lerp(a.labelSmall, b.labelSmall, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxTypeScale &&
          other.displayLarge == displayLarge &&
          other.displayMedium == displayMedium &&
          other.displaySmall == displaySmall &&
          other.headlineLarge == headlineLarge &&
          other.headlineMedium == headlineMedium &&
          other.headlineSmall == headlineSmall &&
          other.titleLarge == titleLarge &&
          other.titleMedium == titleMedium &&
          other.titleSmall == titleSmall &&
          other.bodyLarge == bodyLarge &&
          other.bodyMedium == bodyMedium &&
          other.bodySmall == bodySmall &&
          other.labelLarge == labelLarge &&
          other.labelMedium == labelMedium &&
          other.labelSmall == labelSmall;

  @override
  int get hashCode => Object.hash(
    displayLarge,
    displayMedium,
    displaySmall,
    headlineLarge,
    headlineMedium,
    headlineSmall,
    titleLarge,
    titleMedium,
    titleSmall,
    bodyLarge,
    bodyMedium,
    bodySmall,
    labelLarge,
    labelMedium,
    labelSmall,
  );
}
