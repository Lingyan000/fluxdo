import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_motion.dart';
import 'flux_theme.dart';

/// 悬浮导航和上下文操作共用图文尺寸及胶囊反馈。指示器可以越过分格，命中区域始终独立。
abstract final class FloatingBarMetrics {
  static const minHeight = 54.0;
  static const itemWidth = 82.0;
  static const maxWidth = 344.0;
  static const inset = 8.0;
  static const indicatorInset = 3.0;
  static const overhang = inset - indicatorInset;
  static const iconSize = 25.0;
  static const verticalPadding = 6.0;
  static const pressedOpacity = .6;
  static const contentDuration = Duration(milliseconds: 150);
  static const contentCurve = Cubic(.33, 0, .67, 1);
  static const pressEnter = FluxSpring(dampingRatio: 1, stiffness: 986.96);
  static const pressExit = FluxSpring(dampingRatio: .95, stiffness: 322.27);

  // 只收紧背景胶囊，文字、图标和整格热区保持原位。
  static const pressedScale = .9;
  static const scaleCurve = Curves.easeOutCubic;
  static Duration scaleDuration(bool pressed) => pressed
      ? const Duration(milliseconds: 90)
      : const Duration(milliseconds: 160);

  static double width(int count) =>
      math.min(maxWidth, 2 * inset + count * itemWidth);

  // 图文栏按系统字号分档，排版时不再叠加第二次缩放。
  static double _labelSize(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(11) >= 11 * 1.6 ? 16 : 11;

  static const _lineHeight = 1.4;

  static double height(BuildContext context, {int lines = 1}) => math.max(
    minHeight,
    iconSize +
        2 * verticalPadding +
        (_labelSize(context) * _lineHeight * lines).ceil(),
  );

  static TextStyle labelStyle(BuildContext context) {
    final theme = FluxTheme.of(context);
    return (theme.textTheme.labelMedium ?? theme.text.detail).copyWith(
      fontSize: _labelSize(context),
      height: _lineHeight,
      fontWeight: FontWeight.w400,
    );
  }

  static Color pressedColor(FluxThemeData theme) => theme.colors.selected
      .withValues(alpha: theme.brightness == Brightness.dark ? .26 : .16);
}
