import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../widgets/common/app_bottom_sheet.dart';
import 'platform_utils.dart';

/// 双模式菜单项:动作用数据描述一次,展示层按端自动分流
class AdaptiveMenuItem<T> {
  final T value;
  final Object icon;
  final double? iconFill;
  final String label;
  final String? subtitle;
  final bool destructive;
  final bool enabled;
  final Color? foregroundColor;
  final Color? iconColor;

  /// 非空时按互斥选项呈现，普通动作保留各自的图标。
  final bool? checked;

  const AdaptiveMenuItem({
    required this.value,
    required this.icon,
    this.iconFill,
    required this.label,
    this.subtitle,
    this.destructive = false,
    this.enabled = true,
    this.foregroundColor,
    this.iconColor,
    this.checked,
  });

  Color? labelInk(Color error) => destructive ? error : foregroundColor;

  AppIcon buildIcon({double? size, Color? color}) => AppIcon(
    icon,
    size: size,
    color: enabled ? iconColor ?? color : null,
    fill: iconFill,
  );
}

/// 分隔线占位(两个平台各自渲染合适的分隔形态)
class AdaptiveMenuDivider<T> extends AdaptiveMenuItem<T?> {
  AdaptiveMenuDivider() : super(value: null, icon: AppIcons.remove, label: '');
}

/// 声明式按钮和按坐标打开的菜单共用同一套菜单行。
List<FluxMenuEntry<T>> adaptivePopupMenuEntries<T>(
  BuildContext context,
  List<AdaptiveMenuItem<T?>> items,
) {
  final colors = FluxTheme.of(context).colorScheme;
  return [
    for (final item in items)
      if (item is AdaptiveMenuDivider)
        const FluxMenuDivider(height: 8) as FluxMenuEntry<T>
      else if (item.checked case final checked?)
        FluxCheckedMenuItem<T>(
          value: item.value as T,
          enabled: item.enabled,
          checked: checked,
          height: 42,
          child: Text(item.label),
        )
      else
        FluxMenuItem<T>(
          value: item.value as T,
          enabled: item.enabled,
          height: 42,
          child: Row(
            children: [
              item.buildIcon(
                size: 20,
                color: item.labelInk(colors.error) ?? colors.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  item.label,
                  style: item.enabled
                      ? TextStyle(color: item.labelInk(colors.error))
                      : null,
                ),
              ),
            ],
          ),
        ),
  ];
}

/// 双模式菜单:桌面 = 锚点弹出菜单(showFluxMenu,项目标准
/// 右键/按钮菜单外壳);移动 = AppBottomSheet 底部弹层。
///
/// 目的:消灭散落各处的 `isDesktop ? 锚点 : 弹层` 手写分叉——菜单内容
/// 只声明一次,新增动作两端同时生效。
///
/// [anchorContext] 桌面锚点:优先用触发按钮的 context(菜单挂其下缘);
/// [globalPosition] 次优(右键场景传鼠标位置);都缺省时退化为移动弹层。
Future<T?> showAdaptiveMenu<T>({
  required BuildContext context,
  required List<AdaptiveMenuItem<T?>> items,
  BuildContext? anchorContext,
  Offset? globalPosition,
  String? title,
  Widget? mobileTitleWidget,
  WidgetBuilder? mobileContentBuilder,
  String? mobileCancelLabel,
  EdgeInsetsGeometry mobileContentPadding = const EdgeInsets.fromLTRB(
    8,
    0,
    8,
    8,
  ),
  double mobileMaxHeightFactor = .9,
}) {
  if (PlatformUtils.isDesktop) {
    final navigator = Navigator.of(context);
    final overlay = navigator.overlay?.context.findRenderObject();
    final button = anchorContext?.findRenderObject();
    if (overlay is RenderBox && overlay.hasSize) {
      // 分栏与弹层有自己的 Navigator，定位和动画都使用菜单所在的坐标系。
      final Rect? anchor;
      if (globalPosition != null) {
        anchor = overlay.globalToLocal(globalPosition) & Size.zero;
      } else if (button is RenderBox && button.attached && button.hasSize) {
        anchor = Rect.fromPoints(
          overlay.globalToLocal(button.localToGlobal(Offset.zero)),
          overlay.globalToLocal(
            button.localToGlobal(button.size.bottomRight(Offset.zero)),
          ),
        );
      } else {
        anchor = null;
      }
      if (anchor != null) {
        return showFluxMenu<T>(
          context: context,
          navigator: navigator,
          position: RelativeRect.fromRect(anchor, Offset.zero & overlay.size),
          placement: globalPosition == null
              ? FluxMenuPosition.under
              : FluxMenuPosition.over,
          animationAnchorRect: globalPosition == null ? anchor : null,
          requestFocus: true,
          items: adaptivePopupMenuEntries<T>(context, items),
        );
      }
    }
  }

  // 移动端(或桌面无锚点兜底):底部弹层
  return AppBottomSheet.show<T>(
    context: context,
    title: title,
    titleWidget: mobileTitleWidget,
    showCloseButton: false,
    contentPadding: mobileContentPadding,
    maxHeightFactor: mobileMaxHeightFactor,
    builder:
        mobileContentBuilder ??
        (sheetContext) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final item in items)
                if (item is AdaptiveMenuDivider)
                  FluxDivider(
                    height: 8,
                    indent: 16,
                    endIndent: 16,
                    color: FluxTheme.of(sheetContext).colorScheme.outlineVariant
                        .withValues(alpha: 0.4),
                  )
                else if (item.checked case final checked?)
                  FluxChoiceRow(
                    selected: checked,
                    enabled: item.enabled,
                    title: Text(item.label),
                    subtitle: item.subtitle == null
                        ? null
                        : Text(item.subtitle!),
                    onTap: () => Navigator.pop(sheetContext, item.value),
                  )
                else
                  FluxListRow(
                    enabled: item.enabled,
                    leading: item.buildIcon(
                      color: item.labelInk(
                        FluxTheme.of(sheetContext).colorScheme.error,
                      ),
                    ),
                    title: Text(
                      item.label,
                      style: item.enabled
                          ? TextStyle(
                              color: item.labelInk(
                                FluxTheme.of(sheetContext).colorScheme.error,
                              ),
                            )
                          : null,
                    ),
                    subtitle: item.subtitle == null
                        ? null
                        : Text(item.subtitle!),
                    onTap: () => Navigator.pop(sheetContext, item.value),
                  ),
              if (mobileCancelLabel != null) ...[
                const FluxDivider(height: 1, indent: 16, endIndent: 16),
                FluxListRow(
                  title: Text(
                    mobileCancelLabel,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: FluxTheme.of(sheetContext)
                          .colorScheme
                          .onSurfaceVariant,
                    ),
                  ),
                  onTap: () => Navigator.pop(sheetContext),
                ),
              ],
            ],
          ),
        ),
  );
}
