import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show IconButton;

/// 根据图标含义定位，避免依赖内部画布和绘制类。
Finder findAppIcon(AppIconSpec icon) => find.byWidgetPredicate(
  (widget) => widget is AppIcon && widget.icon == icon,
  description: 'AppIcon($icon)',
);

/// 定位承载图标的按钮，保留触区和禁用态断言。
Finder findAppIconButton(AppIconSpec icon) =>
    find.ancestor(of: findAppIcon(icon), matching: find.byType(IconButton));
