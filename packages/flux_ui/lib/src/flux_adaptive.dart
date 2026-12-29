import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'flux_presentation.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 平台惯例只提供宿主默认值，窗口尺寸另由布局约束决定。
extension FluxPlatformDefaults on TargetPlatform {
  bool get isDesktopPlatform => switch (this) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => true,
    _ => false,
  };
}

/// 同一窗口可以同时具备几种输入能力。指针表示鼠标或触控板。
@immutable
final class FluxInput {
  const FluxInput({
    this.touch = false,
    this.pointer = false,
    this.keyboard = false,
    this.stylus = false,
  });

  static const touchOnly = FluxInput(touch: true);
  static const desktop = FluxInput(pointer: true, keyboard: true);
  static const mixed = FluxInput(touch: true, pointer: true, keyboard: true);

  final bool touch;
  final bool pointer;
  final bool keyboard;
  final bool stylus;

  FluxDensity get defaultDensity =>
      pointer && !touch && !stylus ? FluxDensity.compact : FluxDensity.touch;

  static FluxInput forPlatform(TargetPlatform platform) =>
      platform.isDesktopPlatform ? desktop : touchOnly;

  @override
  bool operator ==(Object other) =>
      other is FluxInput &&
      touch == other.touch &&
      pointer == other.pointer &&
      keyboard == other.keyboard &&
      stylus == other.stylus;

  @override
  int get hashCode => Object.hash(touch, pointer, keyboard, stylus);
}

enum FluxNavigation { bottom, rail, menu }

enum FluxMotionPreference { standard, reduced }

/// 当前区域的布局与交互决策。分栏时传入扣除导航和相邻栏后的约束。
/// 设计依据见 docs/component-guidelines.md §桌面布局与输入。
@immutable
final class FluxAdaptive {
  const FluxAdaptive({
    required this.viewport,
    required this.platform,
    required this.input,
    FluxDensity? density,
    this.motion = FluxMotionPreference.standard,
  }) : _density = density;

  final Size viewport;
  final TargetPlatform platform;
  final FluxInput input;
  final FluxDensity? _density;
  final FluxMotionPreference motion;

  FluxDensity get density => _density ?? input.defaultDensity;

  bool get usesMetaKey =>
      platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;

  FluxNavigation get navigation {
    // 高度不够放下常驻入口时让正文优先，收起导航。
    if (viewport.height < 320) return FluxNavigation.menu;
    if (viewport.width >= FluxPresentation.wideWidth) {
      return FluxNavigation.rail;
    }
    return FluxNavigation.bottom;
  }

  bool canSplit({
    required double masterWidth,
    required double minDetailWidth,
  }) => viewport.width >= masterWidth + minDetailWidth;

  FluxPresentation get presentation =>
      FluxPresentation(available: viewport, preciseInput: input.pointer);

  /// 竖屏手机的整宽交互。窄桌面、平板分窗和独立分栏继续按自身空间布局。
  static bool isPortraitPhone(BuildContext context, {double? width}) {
    final env = of(context);
    final size = env.viewport;
    final display = View.of(context).display;
    return !env.platform.isDesktopPlatform &&
        env.input.touch &&
        size.width < size.height &&
        size.width < FluxPresentation.wideWidth &&
        display.size.shortestSide / display.devicePixelRatio <
            FluxPresentation.wideWidth &&
        (width == null || width == size.width);
  }

  /// 菜单只依赖尺寸和输入，避免订阅主题和动效的变化。
  static FluxPresentation presentationOf(
    BuildContext context, {
    Size? viewport,
    FluxInput? fallbackInput,
  }) {
    final input =
        FluxAdaptiveScope.maybeOf(context)?.input ??
        fallbackInput ??
        FluxInput.forPlatform(defaultTargetPlatform);
    return FluxPresentation(
      available: viewport ?? MediaQuery.sizeOf(context),
      preciseInput: input.pointer,
    );
  }

  static FluxAdaptive of(BuildContext context, {Size? viewport}) {
    final scope = FluxAdaptiveScope.maybeOf(context);
    final platform = scope?.platform ?? defaultTargetPlatform;
    return FluxAdaptive(
      viewport: viewport ?? MediaQuery.sizeOf(context),
      platform: platform,
      input: scope?.input ?? FluxInput.forPlatform(platform),
      density: FluxTheme.maybeOf(context)?.density,
      motion: isReducedMotionEnabled(context)
          ? FluxMotionPreference.reduced
          : FluxMotionPreference.standard,
    );
  }
}

/// 只注入平台和输入。空间、密度和减弱动态分别继承就近的媒体信息和主题。
class FluxAdaptiveScope extends InheritedTheme {
  const FluxAdaptiveScope({
    super.key,
    required this.platform,
    required this.input,
    required super.child,
  });

  final TargetPlatform platform;
  final FluxInput input;

  static FluxAdaptiveScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxAdaptiveScope>();

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxAdaptiveScope(platform: platform, input: input, child: child);

  @override
  bool updateShouldNotify(FluxAdaptiveScope oldWidget) =>
      platform != oldWidget.platform || input != oldWidget.input;
}
