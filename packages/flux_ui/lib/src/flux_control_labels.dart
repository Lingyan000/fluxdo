import 'package:flutter/widgets.dart';

/// 宿主按当前语言提供操作名称。前进后退等图标动作不把字符串写进图形或业务页。
class FluxControlLabels extends InheritedTheme {
  const FluxControlLabels({
    super.key,
    required this.back,
    required this.close,
    required this.delete,
    required this.dismiss,
    this.menu,
    this.showMenu,
    this.dismissMenu,
    required super.child,
  });

  final String back;
  final String close;
  final String delete;
  final String dismiss;
  final String? menu;
  final String? showMenu;
  final String? dismissMenu;

  static FluxControlLabels? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxControlLabels>();

  @override
  bool updateShouldNotify(FluxControlLabels oldWidget) =>
      back != oldWidget.back ||
      close != oldWidget.close ||
      delete != oldWidget.delete ||
      dismiss != oldWidget.dismiss ||
      menu != oldWidget.menu ||
      showMenu != oldWidget.showMenu ||
      dismissMenu != oldWidget.dismissMenu;

  @override
  Widget wrap(BuildContext context, Widget child) => FluxControlLabels(
    back: back,
    close: close,
    delete: delete,
    dismiss: dismiss,
    menu: menu,
    showMenu: showMenu,
    dismissMenu: dismissMenu,
    child: child,
  );
}
