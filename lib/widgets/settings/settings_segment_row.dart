import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 同一组的分段控件向行尾对齐，标题过长时允许整块移到下一行。
class SettingsSegmentRow extends StatelessWidget {
  const SettingsSegmentRow({
    super.key,
    required this.label,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
  });

  final String label;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: FluxRowContent(
        title: Text(label, style: FluxTheme.of(context).textTheme.bodyLarge),
        overflowSpacing: FluxSpacing.small,
        value: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: FractionallySizedBox(widthFactor: .6, child: child),
        ),
      ),
    );
  }
}
