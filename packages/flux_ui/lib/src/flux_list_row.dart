import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_glyph.dart';
import 'flux_list_item.dart';
import 'flux_pressable.dart';
import 'flux_switch.dart';
import 'flux_theme.dart';

/// 列表和复合表单共用的内容区。值放不下时整块换行，说明和控件各占一行。
/// 这里只安排布局，点击、焦点和语义由所在行或独立控件处理。
class FluxRowContent extends StatelessWidget {
  const FluxRowContent({
    super.key,
    required this.title,
    this.value,
    this.subtitle,
    this.control,
    this.spacing = 12,
    this.overflowSpacing = 2,
  });

  final Widget title;
  final Widget? value;
  final Widget? subtitle;
  final Widget? control;
  final double spacing;
  final double overflowSpacing;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (value == null)
        title
      else
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          spacing: spacing,
          overflowSpacing: overflowSpacing,
          children: [title, value!],
        ),
      ?subtitle,
      ?control,
    ],
  );
}

enum FluxRowAlignment { center, top }

enum FluxControlPosition { leading, trailing }

/// 同一区域的行密度和控件位置，显式行参数优先。
class FluxListStyle extends InheritedTheme {
  const FluxListStyle({
    super.key,
    this.dense,
    this.controlPosition,
    required super.child,
  });

  final bool? dense;
  final FluxControlPosition? controlPosition;

  static FluxListStyle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxListStyle>();

  @override
  Widget wrap(BuildContext context, Widget child) => FluxListStyle(
    dense: dense,
    controlPosition: controlPosition,
    child: child,
  );

  @override
  bool updateShouldNotify(FluxListStyle oldWidget) =>
      oldWidget.dense != dense || oldWidget.controlPosition != controlPosition;
}

/// 列表末尾的导航提示。使用轮廓色，避免继承前导操作图标的强调色。
class FluxListChevron extends StatelessWidget {
  const FluxListChevron({super.key, this.enabled = true});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    return FluxGlyph(
      FluxGlyphKind.chevronRight,
      size: 19,
      color: enabled ? colors.outline : colors.disabled,
    );
  }
}

/// 通用列表行。省略主操作时只布局，允许尾部按钮保留独立焦点与反馈。
/// [value] 在标题旁显示，空间不足时整块移到下一行。
class FluxListRow extends StatelessWidget {
  const FluxListRow({
    super.key,
    this.title = const SizedBox.shrink(),
    this.subtitle,
    this.value,
    this.leading,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.excludeStateSemantics = false,
    this.focusNode,
    this.autofocus = false,
    this.dense,
    this.density,
    this.contentPadding,
    this.titleAlignment,
    this.selected = false,
    this.selectedColor,
    this.selectedFill,
    this.shape,
    this.minHeight,
    this.minLeadingWidth = 0,
    this.gap = FluxSpacing.medium,
    this.isThreeLine = false,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? value;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;

  /// 由开关、复选框等外层控件朗读状态时，保留行内标题和辅助操作的语义。
  final bool excludeStateSemantics;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? dense;
  final FluxDensity? density;
  final EdgeInsetsGeometry? contentPadding;
  final FluxRowAlignment? titleAlignment;
  final bool selected;
  final Color? selectedColor;
  final Color? selectedFill;
  final ShapeBorder? shape;
  final double? minHeight;
  final double minLeadingWidth;
  final double gap;
  final bool isThreeLine;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final active = selectedColor ?? colors.selected;
    final secondary = !enabled
        ? colors.disabled
        : selected
        ? active
        : colors.secondary;
    final tight = dense ?? FluxListStyle.maybeOf(context)?.dense ?? false;
    final target = (density ?? theme.density).minTarget;
    final height =
        minHeight ??
        target +
            (isThreeLine
                ? 40
                : subtitle == null
                ? 8
                : 24) -
            (tight ? 8 : 0);
    final top = titleAlignment == FluxRowAlignment.top;
    final heading = DefaultTextStyle(
      style: (tight ? theme.text.body : theme.text.rowTitle).copyWith(
        color: !enabled
            ? colors.disabled
            : selected
            ? active
            : colors.foreground,
      ),
      child: title,
    );
    Widget accessory(Widget widget, {bool first = false}) {
      if (first && minLeadingWidth > 0) {
        widget = ConstrainedBox(
          constraints: BoxConstraints(minWidth: minLeadingWidth),
          child: widget,
        );
      }
      if (top) {
        return Padding(padding: const EdgeInsets.only(top: 8), child: widget);
      }
      return widget;
    }

    Widget layout = IconTheme.merge(
      data: IconThemeData(
        color: enabled && !selected ? colors.accent : secondary,
        size: 20,
      ),
      child: Padding(
        padding:
            contentPadding ??
            const EdgeInsetsDirectional.only(
              start: FluxSpacing.medium,
              end: FluxSpacing.large,
            ),
        child: Row(
          spacing: gap,
          crossAxisAlignment: top
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            if (leading != null) accessory(leading!, first: true),
            Expanded(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: tight ? 4 : FluxSpacing.small,
                  ),
                  child: Align(
                    heightFactor: 1,
                    alignment: top
                        ? Alignment.topCenter
                        : subtitle == null
                        ? Alignment.center
                        : const Alignment(0, -1 / 6),
                    child: FluxRowContent(
                      title: heading,
                      value: value == null
                          ? null
                          : DefaultTextStyle(
                              style: theme.text.body.copyWith(color: secondary),
                              child: value!,
                            ),
                      subtitle: subtitle == null
                          ? null
                          : DefaultTextStyle(
                              style: theme.text.detail.copyWith(
                                color: secondary,
                              ),
                              child: subtitle!,
                            ),
                    ),
                  ),
                ),
              ),
            ),
            if (trailing != null) accessory(trailing!),
          ],
        ),
      ),
    );
    if (shape != null || (selected && selectedFill != null)) {
      layout = DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape ?? const RoundedRectangleBorder(),
          color: selected ? selectedFill : null,
        ),
        child: layout,
      );
    }
    if (onTap == null && onLongPress == null) {
      if (!excludeStateSemantics && (selected || !enabled)) {
        return Semantics(
          selected: selected ? true : null,
          enabled: enabled,
          child: layout,
        );
      }
      return layout;
    }
    return FluxListAction(
      selected: selected,
      onTap: enabled ? onTap : null,
      onLongPress: enabled ? onLongPress : null,
      focusNode: focusNode,
      autofocus: autofocus,
      child: layout,
    );
  }
}

Widget _listFeedback(Set<WidgetState> states, Widget child) =>
    FluxListFeedback(states: states, child: child);

/// 文案和开关共用一次提交、一个焦点和一个读屏操作，滑动仍由开关处理。
class FluxSwitchRow extends StatelessWidget {
  const FluxSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.secondaryAction,
    this.switchStyle,
    this.focusNode,
    this.controlPosition,
    this.contentPadding,
    this.dense,
    this.density,
    this.shape,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;

  /// 独立的辅助操作，例如帮助。保留自己的焦点和语义。
  final Widget? secondaryAction;
  final FluxSwitchStyle? switchStyle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final FluxControlPosition? controlPosition;
  final EdgeInsetsGeometry? contentPadding;
  final bool? dense;
  final FluxDensity? density;
  final ShapeBorder? shape;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    final first =
        (controlPosition ?? FluxListStyle.maybeOf(context)?.controlPosition) ==
        FluxControlPosition.leading;
    final control = ExcludeFocus(
      child: ExcludeSemantics(
        child: FluxSwitch(value: value, onChanged: change, style: switchStyle),
      ),
    );
    final accessory = leading == null
        ? null
        : IconTheme.merge(
            data: IconThemeData(fill: value ? 1 : 0),
            child: leading!,
          );
    return FluxActionSurface(
      toggled: value,
      focusNode: focusNode,
      onTap: change == null ? null : () => change(!value),
      feedbackBuilder: _listFeedback,
      child: FluxListRow(
        excludeStateSemantics: true,
        title: title,
        subtitle: subtitle,
        dense: dense,
        density: density,
        contentPadding: contentPadding,
        shape: shape,
        leading: first ? control : accessory,
        enabled: change != null,
        trailing: first && secondaryAction == null
            ? accessory
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?secondaryAction,
                  if (first) ?accessory else control,
                ],
              ),
      ),
    );
  }
}
