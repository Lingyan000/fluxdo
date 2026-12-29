import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';

import 'app_state_illustration.dart';

typedef UiEmptyIconBuilder = Widget Function(
  BuildContext context,
  Object icon, {
  required bool detail,
});

/// 下拉和收起时 `pullProgress` 在 0..1 之间，松手进入刷新后为 null。
typedef UiRefreshBuilder = Widget Function(
  BuildContext context,
  double size, {
  required double? pullProgress,
  Color? color,
});

/// 宿主注入的点缀（例如节日期间）：组件库只预留位置，内容由应用决定。
///
/// 构建器需保持同一实例（例如顶层函数），否则每次重建都会通知依赖方。
class UiDecor extends InheritedWidget {
  const UiDecor({
    super.key,
    this.emptyIcon,
    this.refreshIndicator,
    this.rotateRefreshOnOverpull = true,
    this.expandedRefreshIndicator,
    required super.child,
  });

  /// 只有明确表示内容为空或分栏待选的 [AppEmptyIcon] 会使用这个插槽。
  final UiEmptyIconBuilder? emptyIcon;

  /// 需要在下拉、等待和收起时保留同一个图案时提供。
  final UiRefreshBuilder? refreshIndicator;

  /// 有明确上下方向的图案在超过刷新阈值后仍需保持直立。
  final bool rotateRefreshOnOverpull;

  /// 整页下拉时可用额外的横向空间，未提供时保留容器自己的标志。
  final UiRefreshBuilder? expandedRefreshIndicator;

  static UiDecor? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UiDecor>();

  @override
  bool updateShouldNotify(UiDecor oldWidget) =>
      emptyIcon != oldWidget.emptyIcon ||
      refreshIndicator != oldWidget.refreshIndicator ||
      rotateRefreshOnOverpull != oldWidget.rotateRefreshOnOverpull ||
      expandedRefreshIndicator != oldWidget.expandedRefreshIndicator;
}

/// 整页空态使用插画，分栏待选和已指定尺寸或颜色的图标保留调用方样式。
/// 节日主题优先接管图标，避免两套点缀叠加。
/// 局部提示、错误、权限和自定义内容直接用原组件，不经过此插槽。
class AppEmptyIcon extends StatelessWidget {
  const AppEmptyIcon(
    this.icon, {
    super.key,
    this.detail = false,
    this.size,
    this.color,
    this.illustration,
  }) : assert(icon is IconData || icon is AppIconSpec);

  AppEmptyIcon.bookmarks({Key? key})
    : this(
        AppIcons.bookmarks,
        key: key,
        illustration: const AppStateIllustration.bookmarks(),
      );

  final Object icon;
  final bool detail;
  final double? size;
  final Color? color;
  final AppStateIllustration? illustration;

  @override
  Widget build(BuildContext context) {
    final builder = UiDecor.maybeOf(context)?.emptyIcon;
    if (builder != null) return builder(context, icon, detail: detail);
    if (detail || size != null || color != null) {
      return AppIcon(icon, size: size, color: color);
    }
    return illustration ?? AppStateIllustration(icon);
  }
}
