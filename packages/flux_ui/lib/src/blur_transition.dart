import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'blur_settings.dart';
import 'motion.dart';

/// 模糊半径低于该阈值时关闭 [ImageFiltered]，避免静止态或尾帧常驻离屏缓冲。
const double kBlurTransitionDisableThreshold = 0.25;

/// 当前上下文是否允许启用内容级光学模糊过渡。
///
/// 减弱动态效果、高对比度或用户关闭应用模糊策略时自动降级为无模糊过渡。
bool isBlurTransitionEnabled(
  BuildContext context, {
  bool locallyEnabled = true,
}) =>
    !isReducedMotionEnabled(context) &&
    BlurSettingsScope.of(context).allowsBlur(
      highContrast: MediaQuery.highContrastOf(context),
      locallyEnabled: locallyEnabled,
    );

/// 内容级光学模糊过渡（失焦 ↔ 对焦）的场景配方。
///
/// 按切换区域的视觉面积分级，控制模糊峰值与边缘采样策略，防止高 sigma 导致
/// 发脏或离屏开销过大：
/// - [micro]：小图标、计数徽章、紧凑状态控件切换；
/// - [content]：局部卡片、AI 摘要/翻译区、空态或表单状态原位替换；
/// - [overlay]：低频大块同位视图覆盖切换（如编辑与预览切换）。
enum BlurTransitionPreset {
  micro(
    duration: Duration(milliseconds: 220),
    maxSigma: 3.5,
    initialScale: 0.86,
    tileMode: ui.TileMode.decal,
  ),
  content(
    duration: Duration(milliseconds: 260),
    maxSigma: 3.0,
    initialScale: 0.985,
    tileMode: ui.TileMode.clamp,
  ),
  overlay(
    duration: Duration(milliseconds: 320),
    maxSigma: 6.0,
    initialScale: 0.985,
    tileMode: ui.TileMode.clamp,
  );

  const BlurTransitionPreset({
    required this.duration,
    required this.maxSigma,
    required this.initialScale,
    required this.tileMode,
  });

  final Duration duration;
  final double maxSigma;
  final double initialScale;
  final ui.TileMode tileMode;
}

/// 由外部 [animation] 驱动的光学失焦 → 对焦过渡原语。
///
/// - 动画进行中按 `maxSigma * (1 - t)` 柔焦并叠加微缩放/位移与透明度；
/// - 静止态（`sigma <= 0.25`）保持子树拓扑不变且关闭 [ImageFiltered]（零离屏开销、
///   零 reparent）；
/// - 减弱动态效果时退化为纯 [FadeTransition]；关闭模糊或高对比度时退化为无模糊淡入缩放。
class BlurFadeTransition extends StatelessWidget {
  const BlurFadeTransition({
    super.key,
    required this.animation,
    required this.child,
    this.preset = BlurTransitionPreset.content,
    this.maxSigma,
    this.initialScale,
    this.slideOffset = Offset.zero,
    this.alignment = Alignment.center,
    this.tileMode,
    this.blurEnabled = true,
  });

  final Animation<double> animation;
  final Widget child;
  final BlurTransitionPreset preset;
  final double? maxSigma;
  final double? initialScale;
  final Offset slideOffset;
  final AlignmentGeometry alignment;
  final ui.TileMode? tileMode;
  final bool blurEnabled;

  static final _inactiveFilter = ui.ImageFilter.blur(sigmaX: 0, sigmaY: 0);

  /// 已有独立透明度、缩放与清晰度曲线的过渡可直接构造一帧。
  /// 调用方按 [isBlurTransitionEnabled] 决定是否传入非零半径。
  /// 同一次过渡中，未使用的效果始终传空，使用的效果在静止时传单位值，
  /// 防止切换图层结构重置编辑器焦点和选区。
  static Widget frame({
    required double sigma,
    required Widget child,
    double? opacity,
    double? scale,
    AlignmentGeometry alignment = Alignment.center,
    ui.TileMode tileMode = ui.TileMode.clamp,
  }) {
    final active = sigma > kBlurTransitionDisableThreshold;
    Widget result = ImageFiltered(
      enabled: active,
      imageFilter: active
          ? ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: tileMode,
            )
          : _inactiveFilter,
      child: child,
    );
    // 坐标缩放无需再次栅格化。透明度用于整块结果，避免在卷积输入里合成。
    if (scale != null) {
      result = Transform.scale(
        scale: scale,
        alignment: alignment,
        child: result,
      );
    }
    return opacity == null ? result : Opacity(opacity: opacity, child: result);
  }

  @override
  Widget build(BuildContext context) {
    if (isReducedMotionEnabled(context)) {
      return FadeTransition(opacity: animation, child: child);
    }

    final allowBlur = isBlurTransitionEnabled(
      context,
      locallyEnabled: blurEnabled,
    );
    final effectiveMaxSigma = maxSigma ?? preset.maxSigma;
    final effectiveInitialScale = initialScale ?? preset.initialScale;
    final effectiveTileMode = tileMode ?? preset.tileMode;

    // 在滤镜外淡入淡出，缩放直接变换坐标，避免为缩放再生成一张中间纹理。
    return FadeTransition(
      opacity: animation,
      child: AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (context, child) {
          final t = animation.value.clamp(0.0, 1.0);
          final settling = t > 0.001 && t < 0.999;
          final sigma = allowBlur && settling
              ? effectiveMaxSigma * (1.0 - t)
              : 0.0;
          final scale = settling
              ? effectiveInitialScale + (1.0 - effectiveInitialScale) * t
              : 1.0;

          Widget result = frame(
            sigma: sigma,
            scale: effectiveInitialScale == 1.0 ? null : scale,
            alignment: alignment,
            tileMode: effectiveTileMode,
            child: child!,
          );

          if (slideOffset != Offset.zero) {
            result = Transform.translate(
              offset: slideOffset * (1.0 - t),
              child: result,
            );
          }

          return result;
        },
      ),
    );
  }
}

/// 原位内容/图标的光学模糊替换切换器。
///
/// 封装 [AnimatedSwitcher] 与 [BlurFadeTransition]，适用于外框锚点稳固不变、
/// 仅局部内容或微控件在同位切换状态的场景（如模式图标、播放按钮、AI 摘要/翻译状态、
/// 局部预览卡片）。
///
/// 不适用于常规全屏路由 Push/Pop、手势跟手分页或长列表滚动项进场。
class BlurReplaceSwitcher extends StatelessWidget {
  const BlurReplaceSwitcher({
    super.key,
    required this.child,
    this.preset = BlurTransitionPreset.content,
    this.duration,
    this.reverseDuration,
    this.switchInCurve = Curves.easeOutCubic,
    this.switchOutCurve = Curves.easeInCubic,
    this.maxSigma,
    this.initialScale,
    this.slideOffset = Offset.zero,
    this.alignment = Alignment.center,
    this.tileMode,
    this.layoutBuilder = AnimatedSwitcher.defaultLayoutBuilder,
    this.blurEnabled = true,
  });

  /// 顶对齐叠放布局：适合高度会变化、外层配 [AnimatedSize] 的局部内容卡片。
  static Widget topLayoutBuilder(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) => Stack(
    alignment: Alignment.topCenter,
    children: <Widget>[...previousChildren, ?currentChild],
  );

  final Widget child;
  final BlurTransitionPreset preset;
  final Duration? duration;
  final Duration? reverseDuration;
  final Curve switchInCurve;
  final Curve switchOutCurve;
  final double? maxSigma;
  final double? initialScale;
  final Offset slideOffset;
  final AlignmentGeometry alignment;
  final ui.TileMode? tileMode;
  final AnimatedSwitcherLayoutBuilder layoutBuilder;
  final bool blurEnabled;

  @override
  Widget build(BuildContext context) {
    final effectiveDuration = duration ?? preset.duration;
    return AnimatedSwitcher(
      duration: effectiveDuration,
      reverseDuration: reverseDuration,
      switchInCurve: switchInCurve,
      switchOutCurve: switchOutCurve,
      layoutBuilder: layoutBuilder,
      transitionBuilder: (child, animation) => BlurFadeTransition(
        animation: animation,
        preset: preset,
        maxSigma: maxSigma,
        initialScale: initialScale,
        slideOffset: slideOffset,
        alignment: alignment,
        tileMode: tileMode,
        blurEnabled: blurEnabled,
        child: child,
      ),
      child: child,
    );
  }
}
