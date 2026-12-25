import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_switch.dart';
import 'flux_theme.dart';

/// 通用列表行。省略 [onTap] 时只布局，允许尾部放独立操作。
/// [value] 在标题旁显示，空间不足时整块移到下一行。
class FluxListRow extends StatelessWidget {
  const FluxListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.value,
    this.leading,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.focusNode,
    this.autofocus = false,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? value;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final secondary = enabled ? colors.secondary : colors.disabled;
    // 触控单行 56、双行 72。紧凑密度随热区缩减，放大字体时由内容撑高。
    final minHeight = theme.density.minTarget + (subtitle == null ? 8 : 24);
    final heading = DefaultTextStyle(
      style: theme.text.rowTitle.copyWith(
        color: enabled ? colors.foreground : colors.disabled,
      ),
      child: title,
    );
    final layout = IconTheme.merge(
      data: IconThemeData(color: secondary, size: 20),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: FluxSpacing.medium,
          end: FluxSpacing.large,
        ),
        child: Row(
          spacing: FluxSpacing.medium,
          children: [
            ?leading,
            Expanded(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: FluxSpacing.small,
                  ),
                  child: Align(
                    heightFactor: 1,
                    // 双行按 5:7 分配剩余空间，换行时仍保留上下最小间距。
                    alignment: subtitle == null
                        ? Alignment.center
                        : const Alignment(0, -1 / 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (value == null)
                          heading
                        else
                          OverflowBar(
                            alignment: MainAxisAlignment.spaceBetween,
                            spacing: 12,
                            overflowSpacing: 2,
                            children: [
                              heading,
                              DefaultTextStyle(
                                style: theme.text.body.copyWith(
                                  color: secondary,
                                ),
                                child: value!,
                              ),
                            ],
                          ),
                        if (subtitle != null)
                          DefaultTextStyle(
                            style: theme.text.detail.copyWith(color: secondary),
                            child: subtitle!,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
    if (onTap == null) return layout;
    return FluxActionSurface(
      onTap: enabled ? onTap : null,
      focusNode: focusNode,
      autofocus: autofocus,
      child: layout,
    );
  }
}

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
    this.focusNode,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;

  /// 独立的辅助操作，例如帮助。保留自己的焦点和语义。
  final Widget? secondaryAction;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    return FluxActionSurface(
      toggled: value,
      focusNode: focusNode,
      onTap: change == null ? null : () => change(!value),
      child: FluxListRow(
        title: title,
        subtitle: subtitle,
        leading: leading,
        enabled: change != null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?secondaryAction,
            ExcludeFocus(
              child: ExcludeSemantics(
                child: FluxSwitch(value: value, onChanged: change),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
