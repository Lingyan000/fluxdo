import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 宿主的圆角预设。无上下文的绘制代码也可使用当前快照。
@immutable
class UiShapes extends FluxShapes implements FluxThemeExtension<UiShapes> {
  const UiShapes({super.scale, super.max});

  @override
  Type get type => UiShapes;

  static const double fullThreshold = FluxShapes.fullThreshold;

  /// 恒等换算（默认圆角）。
  static const UiShapes standard = UiShapes();

  /// 当前生效的形状风格，供无 context 的代码使用；宿主在构建主题时同步。
  static UiShapes current = standard;

  @override
  UiShapes copyWith({double? scale, double? max}) =>
      UiShapes(scale: scale ?? this.scale, max: max ?? this.max);

  @override
  UiShapes lerp(covariant UiShapes? other, double t) {
    if (other == null) return this;
    final a = max;
    final b = other.max;
    return UiShapes(
      scale: scale + (other.scale - scale) * t,
      // 一侧不封顶时整体换档，避免从"无限"插值
      max: a == null || b == null ? (t < 0.5 ? a : b) : a + (b - a) * t,
    );
  }
}

extension UiShapesContext on BuildContext {
  /// 当前主题的形状风格；未注入时为 [UiShapes.standard]。
  UiShapes get shapes =>
      FluxTheme.of(this).extension<UiShapes>() ?? UiShapes.standard;
}
