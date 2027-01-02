import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../providers/shortcut_provider.dart';
import '../../utils/dialog_utils.dart';

/// 底部弹框统一入口。由 [showAppBottomSheet] 管理遮罩和快捷键，
/// [FluxSheetScaffold] 负责面板的布局、底色和裁切。
abstract final class AppBottomSheet {
  /// 弹出统一外壳的底部弹框。固定内容使用 [builder]，滚动列表使用 [scrollBuilder]。
  ///
  /// 高度随内容自适应,超过 [maxHeightFactor] 占屏比后由内容自身滚动。
  static Future<T?> show<T>({
    required BuildContext context,
    FluxSheetVariant style = FluxSheetVariant.edge,
    BoxConstraints? mobileConstraints,
    String? title,
    Widget? titleWidget,
    List<Widget> actions = const [],
    bool showCloseButton = true,
    bool? showDragHandle,
    FluxBarBackground headerBackground = FluxBarBackground.blur,
    bool showTitleDivider = false,
    EdgeInsetsGeometry contentPadding = const EdgeInsets.fromLTRB(
      16,
      0,
      16,
      16,
    ),
    double maxHeightFactor = 0.9,
    bool isDismissible = true,
    bool enableDrag = true,
    ShortcutSurfaceConfig? shortcutSurface,
    Widget? footer,
    WidgetBuilder? builder,
    Widget Function(BuildContext context, double topInset)? scrollBuilder,
  }) {
    assert((builder == null) != (scrollBuilder == null));
    // 固定表单禁止下滑关闭，拖柄和手势共用同一判断。
    final draggable = enableDrag && style == FluxSheetVariant.edge;
    return showAppBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      constraints: mobileConstraints,
      backgroundColor: FluxSwatches.transparent,
      isDismissible: isDismissible,
      enableDrag: draggable,
      shortcutSurface: shortcutSurface,
      builder: (ctx) => FluxSheetScaffold(
        style: style,
        title: title,
        titleWidget: titleWidget,
        actions: actions,
        showCloseButton: showCloseButton,
        showDragHandle: draggable ? showDragHandle : false,
        headerBackground: headerBackground,
        showTitleDivider: showTitleDivider,
        scrollBuilder: scrollBuilder,
        contentPadding: contentPadding,
        maxHeightFactor: maxHeightFactor,
        footer: footer,
        child: builder == null ? null : Builder(builder: builder),
      ),
    );
  }

  /// 普通列表用 [scrollBody] 把标题留白放在视口内。固定工具、分隔线或
  /// 自行管理遮挡的内容用 [bodyBuilder]，从标题下方开始布局。
  static Future<T?> showDraggable<T>({
    required BuildContext context,
    String? title,
    Widget? titleWidget,
    List<Widget> actions = const [],
    FluxBarBackground headerBackground = FluxBarBackground.blur,
    bool showTitleDivider = false,
    EdgeInsetsGeometry contentPadding = EdgeInsets.zero,
    double initialSize = .7,
    ShortcutSurfaceConfig? shortcutSurface,
    Widget? footer,
    ScrollableWidgetBuilder? bodyBuilder,
    FluxSheetScrollBodyBuilder? scrollBody,
  }) {
    assert((bodyBuilder == null) != (scrollBody == null));
    return showAppBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      enableDrag: false,
      useSafeArea: true,
      backgroundColor: FluxSwatches.transparent,
      shortcutSurface: shortcutSurface,
      builder: (_) => FluxResizableSheet.scrollable(
        title: titleWidget ?? (title == null ? null : Text(title)),
        actions: actions,
        headerBackground: headerBackground,
        showTitleDivider: showTitleDivider,
        contentPadding: contentPadding,
        initialSize: initialSize,
        footer: footer,
        builder: bodyBuilder,
        scrollBody: scrollBody,
      ),
    );
  }
}
