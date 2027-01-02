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

  /// 移动端操作面板按业务枚举分组，同组操作不要求在桌面菜单中相邻。
  final Enum? mobileGroup;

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
    this.mobileGroup,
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

/// 按权限或页面状态过滤操作后，只在相邻的非空组之间保留一条线。
Iterable<AdaptiveMenuItem<T?>> _groupedItems<T>(
  List<AdaptiveMenuItem<T?>> items,
) sync* {
  var hasItem = false;
  AdaptiveMenuItem<T?>? pending;
  for (final item in items) {
    if (item is AdaptiveMenuDivider) {
      if (hasItem) pending = item;
      continue;
    }
    if (pending != null) yield pending;
    pending = null;
    yield item;
    hasItem = true;
  }
}

/// 声明式按钮和按坐标打开的菜单共用同一套菜单行。
List<FluxMenuEntry<T>> adaptivePopupMenuEntries<T>(
  BuildContext context,
  List<AdaptiveMenuItem<T?>> items,
) {
  final theme = FluxTheme.of(context);
  final colors = theme.colorScheme;
  Widget row(AdaptiveMenuItem<T?> item) {
    final subtitle = item.subtitle;
    final label = Text(
      item.label,
      style: item.enabled
          ? TextStyle(color: item.labelInk(colors.error))
          : null,
    );
    if (subtitle == null && item.checked != null) return label;
    return Row(
      children: [
        item.buildIcon(
          size: 20,
          color: item.checked == true
              ? theme.colors.selected
              : item.labelInk(colors.error) ?? colors.onSurfaceVariant,
        ),
        const SizedBox(width: 12),
        Flexible(
          child: subtitle == null
              ? label
              : Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label,
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: item.enabled
                              ? colors.onSurfaceVariant
                              : theme.colors.disabled,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  return [
    for (final item in _groupedItems<T>(items))
      if (item is AdaptiveMenuDivider)
        const FluxMenuDivider() as FluxMenuEntry<T>
      else if (item.checked case final checked?)
        FluxCheckedMenuItem<T>(
          value: item.value as T,
          enabled: item.enabled,
          checked: checked,
          height: 42,
          child: row(item),
        )
      else
        FluxMenuItem<T>(
          value: item.value as T,
          enabled: item.enabled,
          height: 42,
          child: row(item),
        ),
  ];
}

Widget _mobileRow<T>(
  BuildContext context,
  AdaptiveMenuItem<T> item, {
  bool grouped = false,
}) {
  void select() => Navigator.pop(context, item.value);
  final subtitle = item.subtitle == null ? null : Text(item.subtitle!);
  if (item.checked case final checked?) {
    return FluxChoiceRow(
      selected: checked,
      enabled: item.enabled,
      title: Text(item.label),
      subtitle: subtitle,
      onTap: select,
    );
  }
  final theme = FluxTheme.of(context);
  final colors = theme.colorScheme;
  final ink = item.labelInk(colors.error);
  return FluxListRow(
    enabled: item.enabled,
    dense: grouped ? true : null,
    gap: grouped ? 14 : FluxSpacing.medium,
    leading: item.buildIcon(
      color: ink ?? (grouped ? colors.onSurfaceVariant : null),
    ),
    title: Text(
      item.label,
      style: grouped
          ? FluxMenuStyle.label(
              theme,
              item.enabled ? ink ?? colors.onSurface : theme.colors.disabled,
            )
          : item.enabled
          ? TextStyle(color: ink)
          : null,
    ),
    subtitle: subtitle,
    onTap: select,
  );
}

/// 只处理有权限显示的操作。单个快捷操作回到普通行，避免单独占据整排。
class _ActionPanel<T> extends StatelessWidget {
  const _ActionPanel({required this.items, required this.quickGroup});

  final List<AdaptiveMenuItem<T?>> items;
  final Enum quickGroup;

  @override
  Widget build(BuildContext context) {
    final groups = <Enum?, List<AdaptiveMenuItem<T?>>>{};
    for (final item in items) {
      if (item is AdaptiveMenuDivider) continue;
      (groups[item.mobileGroup] ??= []).add(item);
    }
    final quick = groups[quickGroup];
    // 只有短操作能用图文按钮，带说明或选中状态的条目仍需完整行语义。
    final useShortcuts =
        quick != null &&
        quick.length > 1 &&
        quick.every(
          (item) =>
              item.subtitle == null &&
              item.checked == null &&
              !item.destructive,
        );
    if (useShortcuts) groups.remove(quickGroup);
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        if (useShortcuts)
          Padding(
            padding: const EdgeInsets.only(top: FluxMenuStyle.verticalInset),
            child: FluxQuickActionGroup(
              actions: [
                for (final item in quick)
                  FluxQuickAction(
                    icon: item.buildIcon(),
                    label: item.label,
                    foregroundColor: item.foregroundColor,
                    onPressed: item.enabled
                        ? () => Navigator.pop(context, item.value)
                        : null,
                  ),
              ],
            ),
          ),
        for (final group in groups.values)
          FluxListGroup(
            children: [
              for (final item in group)
                _mobileRow(context, item, grouped: true),
            ],
          ),
      ],
    );
  }
}

/// 双模式菜单:桌面 = 锚点弹出菜单(showFluxMenu,项目标准
/// 右键/按钮菜单外壳);移动 = AppBottomSheet 底部弹层。
///
/// 目的:消灭散落各处的 `isDesktop ? 锚点 : 弹层` 手写分叉——菜单内容
/// 只声明一次,新增动作两端同时生效。
///
/// [anchorContext] 桌面锚点:优先用触发按钮的 context(菜单挂其下缘);
/// [globalPosition] 次优(右键场景传鼠标位置);都缺省时退化为移动弹层。
/// [mobileQuickGroup] 指定移动端首排快捷操作，其余组按首次出现的顺序排列。
/// 未指定时保留普通菜单行，桌面端始终沿用原始顺序和分隔线。
/// [mobileFooter] 随操作列表滚动，适用于操作之后的独立设置行。
Future<T?> showAdaptiveMenu<T>({
  required BuildContext context,
  required List<AdaptiveMenuItem<T?>> items,
  BuildContext? anchorContext,
  Offset? globalPosition,
  String? title,
  Widget? mobileTitleWidget,
  WidgetBuilder? mobileContentBuilder,
  Enum? mobileQuickGroup,
  Widget? mobileFooter,
  bool mobileShowCloseButton = false,
  String? mobileCancelLabel,
  EdgeInsetsGeometry? mobileContentPadding,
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

  // 移动端保留底部弹层。
  final hasActions = items.any((item) => item is! AdaptiveMenuDivider);
  if (!hasActions &&
      mobileContentBuilder == null &&
      mobileFooter == null &&
      mobileCancelLabel == null) {
    return Future<T?>.value();
  }
  return AppBottomSheet.show<T>(
    context: context,
    title: title,
    titleWidget: mobileTitleWidget,
    showCloseButton: mobileShowCloseButton,
    // 宽屏收紧整个面板，常见大屏手机仍能贴满左右边缘。
    mobileConstraints: mobileQuickGroup == null
        ? null
        : const BoxConstraints(maxWidth: 448),
    contentPadding:
        mobileContentPadding ??
        (mobileQuickGroup == null
            ? const EdgeInsets.fromLTRB(8, 0, 8, 8)
            : const EdgeInsets.fromLTRB(12, 0, 12, 14)),
    maxHeightFactor: mobileMaxHeightFactor,
    builder:
        mobileContentBuilder ??
        (sheetContext) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (mobileQuickGroup != null)
                _ActionPanel<T>(items: items, quickGroup: mobileQuickGroup)
              else
                for (final item in _groupedItems<T>(items))
                  if (item is AdaptiveMenuDivider)
                    const FluxDivider.group()
                  else
                    _mobileRow(sheetContext, item),
              if (mobileFooter != null) ...[
                if (hasActions) const SizedBox(height: 10),
                FluxListGroup(children: [mobileFooter]),
              ],
              if (mobileCancelLabel != null) ...[
                if (hasActions || mobileFooter != null)
                  const FluxDivider.group(),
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
