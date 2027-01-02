import 'package:flutter/widgets.dart';

import 'flux_theme.dart';

/// 顶栏的普通文字和图标共用前景色。只随操作子树传递，弹出的菜单使用自身配色。
class FluxBarActions extends InheritedWidget {
  const FluxBarActions({super.key, this.foregroundColor, required super.child});

  final Color? foregroundColor;

  static Color? maybeForegroundOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<FluxBarActions>();
    if (scope == null) return null;
    return scope.foregroundColor ?? FluxTheme.of(context).colors.foreground;
  }

  @override
  bool updateShouldNotify(FluxBarActions oldWidget) =>
      foregroundColor != oldWidget.foregroundColor;
}
