import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'app_selection_guide.dart';
import 'app_state_illustration.dart';

typedef UiEmptyIconBuilder =
    Widget Function(BuildContext context, Object icon, {required bool detail});

/// 下拉和收起时 `pullProgress` 在 0..1 之间，松手进入刷新后为 null。
typedef UiRefreshBuilder =
    Widget Function(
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

/// 搜索面板给结果文字留出空间，分栏待选提示操作位置，
/// 登录和权限说明使用小图标与文字并排呈现。
class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.animate = true,
  }) : layout = FluxEmptyStateLayout.standard,
       detail = false;

  const AppEmptyState.compact({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.animate = false,
  }) : layout = FluxEmptyStateLayout.compact,
       detail = false;

  const AppEmptyState.guide({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.animate = false,
    this.detail = false,
  }) : layout = detail
           ? FluxEmptyStateLayout.guide
           : FluxEmptyStateLayout.notice;

  final Object icon;
  final String title;
  final String? message;
  final Widget? action;
  final bool animate;
  final bool detail;
  final FluxEmptyStateLayout layout;

  @override
  Widget build(BuildContext context) => FluxEmptyState(
    layout: layout,
    icon: switch (layout) {
      FluxEmptyStateLayout.notice => AppIcon(icon),
      FluxEmptyStateLayout.compact when _isSearch(icon) => null,
      _ => AppEmptyIcon(icon, detail: detail),
    },
    title: title,
    message: message,
    action: action,
    animate: animate,
  );
}

// 由语义图标区分等待输入和没有匹配项，二者均保留搜索控件的线框风格。
bool _isSearch(Object icon) =>
    icon == AppIcons.magnifier || icon == AppIcons.searchEmpty;

/// 内容插画和分栏引导可由场景主题替换，搜索反馈不添加主题装饰。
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
    if (size != null || color != null) {
      return AppIcon(icon, size: size, color: color);
    }
    if (!detail && _isSearch(icon)) return AppStateIllustration.search(icon);
    final builder = UiDecor.maybeOf(context)?.emptyIcon;
    if (builder != null) return builder(context, icon, detail: detail);
    if (detail) return const AppSelectionGuide();
    return illustration ?? AppStateIllustration.content(icon);
  }
}
