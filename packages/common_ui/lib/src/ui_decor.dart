import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';

typedef UiEmptyIconBuilder = Widget Function(
  BuildContext context,
  Object icon, {
  required bool detail,
});

typedef UiLoadingBuilder = Widget Function(
  BuildContext context,
  double size, {
  Color? color,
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
    this.loadingIndicator,
    this.refreshIndicator,
    this.rotateRefreshOnOverpull = true,
    this.expandedRefreshIndicator,
    required super.child,
  });

  /// 只有明确表示内容为空或分栏待选的 [AppEmptyIcon] 会使用这个插槽。
  final UiEmptyIconBuilder? emptyIcon;

  /// 不定进度的加载图案。保留业务指定的尺寸和前景色。
  final UiLoadingBuilder? loadingIndicator;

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
      loadingIndicator != oldWidget.loadingIndicator ||
      refreshIndicator != oldWidget.refreshIndicator ||
      rotateRefreshOnOverpull != oldWidget.rotateRefreshOnOverpull ||
      expandedRefreshIndicator != oldWidget.expandedRefreshIndicator;
}

/// 列表为空或详情待选时保留原有功能图标，允许宿主为它加上主题纹理。
/// 局部提示、错误、权限和自定义内容直接用原组件，不经过此插槽。
class AppEmptyIcon extends StatelessWidget {
  const AppEmptyIcon(
    this.icon, {
    super.key,
    this.detail = false,
    this.size,
    this.color,
  }) : assert(icon is IconData || icon is AppIconSpec);

  final Object icon;
  final bool detail;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final builder = UiDecor.maybeOf(context)?.emptyIcon;
    return builder?.call(context, icon, detail: detail) ??
        AppIcon(icon, size: size, color: color);
  }
}
