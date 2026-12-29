import 'dart:math' as math;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import 'control_localizations.dart';
import 'ui_decor.dart';

/// 刷新阶段的统一图案，供普通圆片和自定义下拉容器共同使用。
///
/// 下拉进度由手势驱动，超过阈值的部分转换为整体旋转。
/// 宿主图案直接从手势切换为循环，默认 [FluxSpinner] 在两种形状间渐变。
class AppRefreshProgress extends StatelessWidget {
  const AppRefreshProgress({
    super.key,
    required this.progress,
    required this.refreshing,
    this.size = 26,
    this.color,
  });

  /// 窗口统一安装刷新造型，页面内仍可按局部装饰覆盖。
  static Widget buildIndicator(
    BuildContext context, {
    required double progress,
    required bool refreshing,
    required double size,
    required Color color,
  }) => AppRefreshProgress(
    progress: progress,
    refreshing: refreshing,
    size: size,
    color: color,
  );

  final double progress;
  final bool refreshing;
  final double size;

  /// 形状颜色,默认 primary。
  final Color? color;

  /// 确定态与不定态之间的渐变,对照 Compose Crossfade 的
  /// MotionSchemeKeyTokens.DefaultEffects(阈值 0.01,约 166ms 收敛)。
  static const _crossfadeDuration = Duration(milliseconds: 170);
  static final Curve _crossfadeCurve = FluxMotion.defaultEffects.curveFor(
    _crossfadeDuration,
    visibilityThreshold: 0.01,
  );

  @override
  Widget build(BuildContext context) {
    final decor = UiDecor.maybeOf(context);
    final indicator = decor?.refreshIndicator;
    final Widget child;
    if (refreshing && indicator == null) {
      child = FluxSpinner(size: size, color: color);
    } else {
      // 拉过阈值后默认逆时针旋转，带方向的图案在吸附期间也保持直立。
      final overPull = decor?.rotateRefreshOnOverpull == false
          ? 0.0
          : math.max(0.0, progress - 1);
      final value = progress.clamp(0.0, 1.0);
      child = Transform.rotate(
        angle: -overPull * math.pi,
        child: Semantics(
          label: ControlLocalizations.of(context).refreshIndicatorSemanticLabel,
          child: indicator != null
              ? indicator(
                  context,
                  size,
                  color: color,
                  pullProgress: refreshing ? null : value,
                )
              : FluxSpinner(
                  key: const ValueKey('refresh-pull-progress'),
                  progress: value,
                  size: size,
                  color: color,
                ),
        ),
      );
    }
    // 宿主图案跨阶段保留 State，避免淡入淡出时出现两根重叠的弧线。
    if (indicator != null || isReducedMotionEnabled(context)) {
      return SizedBox.square(dimension: size, child: child);
    }
    return SizedBox.square(
      dimension: size,
      child: AnimatedSwitcher(
        duration: _crossfadeDuration,
        switchInCurve: _crossfadeCurve,
        switchOutCurve: _crossfadeCurve.flipped,
        child: KeyedSubtree(key: ValueKey(refreshing), child: child),
      ),
    );
  }
}
