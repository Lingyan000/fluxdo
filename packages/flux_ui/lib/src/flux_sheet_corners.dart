import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';
import 'flux_shapes.dart';
import 'flux_theme.dart';

/// 底部面板的轮廓。屏幕四角采用物理方位，不随文字方向交换。
@immutable
final class FluxSheetCorners {
  const FluxSheetCorners._(this._shapes, this.isPhone, this._display);

  final FluxShapes _shapes;
  final bool isPhone;
  final BorderRadius? _display;

  /// 按内容定高的面板使用悬浮轮廓。
  double get gap => isPhone ? FluxSpacing.small : 0;
  BorderRadius get surface => panel(gap: gap, fillsBottom: gap == 0);

  /// 大档始终贴合两侧和底边，入场结束时与正文共用轮廓。
  BorderRadius get expanded => panel(gap: 0, fillsBottom: true);

  /// 普通面板和两档面板共用顶部边界。路由已避让时，剩余安全区为零。
  static double topInsetOf(BuildContext context) =>
      MediaQuery.paddingOf(context).top + 12;

  static const double _minimum = 32;
  // 上角靠近标题和拖柄，限制圆弧侵入两侧操作区。下角仍贴合屏幕。
  static const double _topLimit = 36;
  static const double _bottomFallback = 48;

  /// 仅竖屏手机的全宽面板贴合屏幕。分栏和窄窗口不能套用整块屏幕的圆角。
  static FluxSheetCorners of(BuildContext context, {double? width}) {
    final phone = FluxAdaptive.isPortraitPhone(context, width: width);
    return FluxSheetCorners._(
      FluxTheme.of(context).shapes,
      phone,
      phone ? MediaQuery.displayCornerRadiiOf(context) : null,
    );
  }

  /// 边距与半径相加保持不变，让悬浮面板和屏幕下角同心。贴底后由屏幕裁切。
  BorderRadius panel({required double gap, required bool fillsBottom}) {
    final display = _display;
    if (display == null) {
      // 系统未提供半径与明确报告直角是两种情况。
      return BorderRadius.vertical(
        top: _shapes.radius(_topLimit),
        bottom: fillsBottom
            ? Radius.zero
            : _shapes.radius(isPhone ? _bottomFallback : _topLimit),
      );
    }
    double inset(Radius corner) => math.max(_minimum, corner.x) - gap;
    Radius top(Radius corner) =>
        _shapes.radius(math.min(_topLimit, inset(corner)));
    Radius bottom(Radius corner) =>
        fillsBottom ? Radius.zero : _shapes.radius(inset(corner));
    return BorderRadius.only(
      topLeft: top(display.topLeft),
      topRight: top(display.topRight),
      bottomLeft: bottom(display.bottomLeft),
      bottomRight: bottom(display.bottomRight),
    );
  }
}
