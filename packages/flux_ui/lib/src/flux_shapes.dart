import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart';

/// 普通圆角按比例缩放。胶囊只受上限约束，方正风格下也能收成圆角方。
@immutable
class FluxShapes {
  const FluxShapes({this.scale = 1, this.max});

  /// 视为胶囊 / 圆形的设计值下限。
  static const double fullThreshold = 100;

  /// 普通圆角的缩放系数。
  final double scale;

  /// 圆角上限（含胶囊），null 表示不封顶。
  final double? max;

  static FluxShapes interpolate(FluxShapes a, FluxShapes b, double t) {
    if (a == b) return a;
    final left = a.max;
    final right = b.max;
    return FluxShapes(
      scale: a.scale + (b.scale - a.scale) * t,
      max: left == null || right == null
          ? (t < .5 ? left : right)
          : left + (right - left) * t,
    );
  }

  bool get isStandard => scale == 1.0 && max == null;

  /// 设计值 [design] 换算后的圆角半径。
  double resolve(double design) {
    if (design >= fullThreshold) return max ?? design;
    final scaled = design * scale;
    final limit = max;
    return limit == null ? scaled : math.min(scaled, limit);
  }

  Radius radius(double design) => Radius.circular(resolve(design));

  BorderRadius borderRadius(double design) =>
      BorderRadius.circular(resolve(design));

  /// 圆形按钮 / 图标底座的形状：不封顶的风格是正圆，设有 [max] 的风格
  /// 收成圆角方（与胶囊同一规则）。头像、状态圆点等不走这里，始终是圆。
  ShapeBorder circle({BorderSide side = BorderSide.none}) {
    final limit = max;
    return limit == null
        ? CircleBorder(side: side)
        : RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(limit),
            side: side,
          );
  }

  @override
  bool operator ==(Object other) =>
      other is FluxShapes && other.scale == scale && other.max == max;

  @override
  int get hashCode => Object.hash(scale, max);
}
