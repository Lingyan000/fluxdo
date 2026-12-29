import 'package:flutter/widgets.dart';

import 'flux_button.dart';
import 'flux_button_style.dart';
import 'flux_theme.dart';

/// 无文字的单个动作。读屏名称和悬停提示共用 [label]。
/// 图形自带语义时可省略标签。选择状态始终由外部提供。
class FluxIconButton extends StatelessWidget {
  const FluxIconButton({
    super.key,
    this.label,
    this.tooltipTriggerMode = TooltipTriggerMode.longPress,
    required this.icon,
    required this.onPressed,
    this.variant = FluxButtonVariant.plain,
    this.selected,
    this.selectedIcon,
    this.focusNode,
    this.autofocus = false,
    this.enableFeedback = true,
    this.style,
    this.iconSize,
    this.density,
    this.color,
    this.constraints,
    this.padding,
  });

  final String? label;

  /// 长按已用于其他操作时，可设为手动触发，保留悬停提示和读屏名称。
  final TooltipTriggerMode tooltipTriggerMode;
  final Widget icon;
  final VoidCallback? onPressed;
  final FluxButtonVariant variant;
  final bool? selected;
  final Widget? selectedIcon;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enableFeedback;
  final FluxButtonStyle? style;
  final double? iconSize;
  final FluxDensity? density;
  final Color? color;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final name = label?.isNotEmpty == true ? label : null;
    return ButtonFrame(
      variant: variant,
      iconOnly: true,
      focusNode: focusNode,
      autofocus: autofocus,
      style: style,
      onPressed: enableFeedback
          ? Feedback.wrapForTap(onPressed, context)
          : onPressed,
      semanticLabel: name,
      tooltipTriggerMode: tooltipTriggerMode,
      selected: selected,
      iconSize: iconSize,
      density: density,
      color: color,
      constraints: constraints,
      padding: padding,
      child: selected == true ? selectedIcon ?? icon : icon,
    );
  }
}
