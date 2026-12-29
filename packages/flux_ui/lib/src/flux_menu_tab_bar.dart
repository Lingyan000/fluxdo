import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'bar_menu_anchor.dart';
import 'flux_dropdown.dart';
import 'flux_emphasis.dart';
import 'flux_glyph.dart';
import 'flux_menu.dart';
import 'flux_popup_menu.dart';
import 'flux_shapes.dart';
import 'flux_tab_bar.dart';
import 'flux_tab_controller.dart';
import 'flux_theme.dart';
import 'flux_tooltip.dart';
import 'segment_track.dart';

/// 首次点击切换栏目，再次点击打开筛选。长按可直接打开筛选并滑选。
class FluxMenuTabItem<T> {
  const FluxMenuTabItem({
    required this.label,
    this.menuBuilder,
    this.options,
    this.onSelected,
    this.selectedValue,
    this.badgeCount,
  }) : assert(menuBuilder == null || options == null),
       assert(menuBuilder == null && options == null || onSelected != null);

  final String label;
  final FluxMenuBuilder<T>? menuBuilder;

  /// 互斥筛选以当前值为锚点。包含多级操作的菜单继续使用 [menuBuilder]。
  final List<FluxDropdownItem<T>>? options;
  final ValueChanged<T>? onSelected;
  final T? selectedValue;

  bool get _hasMenu => menuBuilder != null || options?.isNotEmpty == true;

  /// 未读数跟在文字后面，空值和非正数不占位。
  final int? badgeCount;

  String? get _count {
    final count = badgeCount ?? 0;
    if (count <= 0) return null;
    return count > 99 ? '99+' : '$count';
  }
}

/// 带筛选和计数的分段分页。标签常显，空间不足时横滚整组。
class FluxMenuTabBar<T> extends StatelessWidget implements PreferredSizeWidget {
  const FluxMenuTabBar({
    super.key,
    required this.controller,
    required this.items,
  });

  final FluxTabController controller;
  final List<FluxMenuTabItem<T>> items;

  @override
  Size get preferredSize => const Size.fromHeight(48);

  @override
  Widget build(BuildContext context) {
    assert(items.length == controller.length);
    if (items.isEmpty) return SizedBox(height: preferredSize.height);
    final theme = FluxTheme.of(context);
    final selected = context.emphasis.selected;
    final title = theme.text.label.merge(theme.textTheme.titleSmall);
    final active = title.copyWith(fontWeight: FontWeight.w600);
    final idle = title.copyWith(fontWeight: FontWeight.w500);
    final countStyle = (theme.textTheme.labelSmall ?? theme.text.detail)
        .copyWith(color: selected, fontWeight: FontWeight.w600);
    const gap = 4.0;
    const chevron = 14.0;

    final bold = MediaQuery.boldTextOf(context);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    double measure(String text, TextStyle style) {
      painter.text = TextSpan(
        text: text,
        style: bold ? style.copyWith(fontWeight: FontWeight.bold) : style,
      );
      painter.layout();
      return painter.width.ceilToDouble();
    }

    // 两种字重、未读数和箭头一次量完。翻页时各段的边界不随选中状态移动。
    final widths = <double>[];
    try {
      for (final item in items) {
        var width = math.max(
          measure(item.label, active),
          measure(item.label, idle),
        );
        if (item._count case final count?) {
          width += gap + measure(count, countStyle);
        }
        if (item._hasMenu) width += gap + chevron;
        widths.add(math.max(theme.density.minTarget, width + 22));
      }
    } finally {
      painter.dispose();
    }

    return FluxTabBar.segmented(
      controller: controller,
      minimumSegmentWidths: widths,
      labelColor: selected,
      unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
      labelStyle: active,
      unselectedLabelStyle: idle,
      tabActionBuilder: (index, selected, activate, child) {
        final item = items[index];
        if (!item._hasMenu) return null;
        final radius = theme.shapes.borderRadius(FluxShapes.fullThreshold);
        if (item.options case final options?) {
          return FluxDropdown<T>(
            items: options,
            value: item.selectedValue,
            // 分段筛选使用可用高度，避免短标签因多出一行就变成满宽滚动菜单。
            menuMaxHeight: double.infinity,
            onChanged: (value) {
              if (value != null) item.onSelected!(value);
            },
            triggerBuilder: (context, open, focusNode) => FluxActionSurface(
              focusNode: focusNode,
              onTap: selected ? open : activate,
              feedbackBuilder: (states, child) => Padding(
                padding: SegmentTrack.inset,
                child: FluxStateLayer(
                  shape: RoundedSuperellipseBorder(borderRadius: radius),
                  states: states,
                  child: child,
                ),
              ),
              child: child,
            ),
          );
        }
        // 只交接当前一格，长按成立前仍允许横拖分段和滚动标签。
        return BarMenuAnchor.button(
          child: FluxMenuButton<T>(
            tooltip: '',
            pressDelay: kLongPressTimeout,
            onTap: selected ? null : activate,
            borderRadius: radius,
            padding: EdgeInsets.zero,
            position: FluxMenuPosition.under,
            initialValue: item.selectedValue,
            itemBuilder: item.menuBuilder!,
            onSelected: item.onSelected,
            child: child,
          ),
        );
      },
      tabs: [
        for (final item in items)
          FluxTab(
            child: FluxTooltip(
              message: item.label,
              triggerMode: item._hasMenu
                  ? TooltipTriggerMode.manual
                  : TooltipTriggerMode.longPress,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: gap,
                children: [
                  Text(item.label),
                  if (item._count case final count?)
                    Text(count, style: countStyle),
                  if (item._hasMenu)
                    const ExcludeSemantics(
                      child: FluxGlyph(FluxGlyphKind.unfold, size: chevron),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
