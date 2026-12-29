import 'package:flutter/animation.dart';

/// 进度条和进度环按同一比例绘制、读屏和切换波形。未知进度与零进度分开。
final class ProgressValue {
  ProgressValue(double? value) : fraction = value?.clamp(0.0, 1.0);

  final double? fraction;

  String? get semantics =>
      fraction == null ? null : '${(fraction! * 100).round()}%';

  // 起点和终点附近收平波形，避免遮住实际进度。
  double get amplitude => switch (fraction) {
    null || > 0.1 && < 0.95 => 1,
    _ => 0,
  };

  static const transition = Duration(milliseconds: 500);
  static const expand = Cubic(0.2, 0, 0, 1);
  static const collapse = Cubic(0.3, 0, 0.8, 0.15);
}
