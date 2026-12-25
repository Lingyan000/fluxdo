import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:material_ui/material_ui.dart';

/// 仅适配宿主的开关主题和显式触控范围。
class M3eSwitch extends StatelessWidget {
  const M3eSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.focusNode,
    this.semanticLabel,
    this.materialTapTargetSize,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final FocusNode? focusNode;
  final String? semanticLabel;
  final MaterialTapTargetSize? materialTapTargetSize;

  @override
  Widget build(BuildContext context) {
    final theme = SwitchTheme.of(context);
    final target = materialTapTargetSize ?? theme.materialTapTargetSize;
    return FluxThemeBridge.ensure(
      context,
      FluxSwitch(
        value: value,
        onChanged: onChanged,
        focusNode: focusNode,
        semanticLabel: semanticLabel,
        style: FluxSwitchStyle(
          density: target?.fluxDensity,
          padding: theme.padding,
          trackColor: theme.trackColor,
          thumbColor: theme.thumbColor,
        ),
      ),
    );
  }
}

/// 保留 SwitchListTile 的整行点击、单一语义节点和键盘焦点。
class M3eSwitchListTile extends StatelessWidget {
  const M3eSwitchListTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.secondary,
    this.dense,
    this.contentPadding,
    this.controlAffinity,
    this.shape,
    this.visualDensity,
  });
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final Widget? secondary;
  final bool? dense;
  final EdgeInsetsGeometry? contentPadding;
  final ListTileControlAffinity? controlAffinity;
  final ShapeBorder? shape;
  final VisualDensity? visualDensity;

  @override
  Widget build(BuildContext context) {
    final control = ExcludeFocus(
      child: M3eSwitch(
        value: value,
        onChanged: onChanged,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
    final effectiveAffinity =
        controlAffinity ?? ListTileTheme.of(context).controlAffinity;
    final leading = effectiveAffinity == ListTileControlAffinity.leading;
    final icon = secondary == null
        ? null
        : IconTheme.merge(
            data: IconThemeData(fill: value ? 1 : 0),
            child: secondary!,
          );
    return MergeSemantics(
      child: ListTile(
        leading: leading ? control : icon,
        trailing: leading ? icon : control,
        title: title,
        subtitle: subtitle,
        dense: dense,
        contentPadding: contentPadding,
        shape: shape,
        visualDensity: visualDensity,
        enabled: onChanged != null,
        onTap: onChanged == null ? null : () => onChanged!(!value),
      ),
    );
  }
}
