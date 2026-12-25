import 'package:flux_ui/flux_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_emphasis.dart';
import 'ui_shapes.dart';

extension FluxTargetDensity on MaterialTapTargetSize {
  FluxDensity get fluxDensity => switch (this) {
    MaterialTapTargetSize.padded => FluxDensity.touch,
    MaterialTapTargetSize.shrinkWrap => FluxDensity.compact,
  };
}

/// 从消费位置的主题读取最终值。局部主题和动画中的每一帧均使用同一映射。
/// 设计依据见 docs/component-guidelines.md §主题与作用域。
class FluxThemeBridge extends StatelessWidget {
  const FluxThemeBridge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      FluxTheme.resolve(resolve: _resolve, child: child);

  /// 兼容只装配了旧主题的宿主。独立组件直接使用 FluxTheme.of。
  static FluxThemeData of(BuildContext context) =>
      FluxTheme.maybeOf(context) ?? _resolve(context);

  /// 设置项也能独立挂到仅有宿主主题的页面与弹层。已有局部覆盖时原样保留。
  static Widget ensure(BuildContext context, Widget child) =>
      context.dependOnInheritedWidgetOfExactType<FluxTheme>() == null
      ? FluxThemeBridge(child: child)
      : child;

  // ThemeData 不可变。按实例复用映射，不保留旧主题或 BuildContext。
  static final _cache = Expando<FluxThemeData>();

  static FluxThemeData _resolve(BuildContext context) {
    final theme = Theme.of(context);
    return _cache[theme] ??= _fromTheme(theme);
  }

  static FluxThemeData _fromTheme(ThemeData theme) {
    final text = theme.textTheme;
    return FluxThemeData(
      brightness: theme.brightness,
      colors: UiEmphasis.of(theme).colorsFor(theme.colorScheme),
      text: (
        title: text.titleMedium ?? const TextStyle(),
        rowTitle: text.bodyLarge ?? const TextStyle(),
        body: text.bodyMedium ?? const TextStyle(),
        label: text.labelLarge ?? const TextStyle(),
        detail: text.bodySmall ?? const TextStyle(),
      ),
      shapes: theme.extension<UiShapes>() ?? UiShapes.standard,
      density: theme.materialTapTargetSize.fluxDensity,
    );
  }
}
