import 'package:flutter/foundation.dart';

/// 由宿主或组件声明的样式数据。主题动画只对同类的两端插值。
@immutable
abstract class FluxThemeExtension<T extends Object> {
  const FluxThemeExtension();

  Object get type => T;
  T copyWith();
  T lerp(covariant T? other, double t);
}
