import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 余额卡片的恢复操作：保留操作文案，处理中显示进度并禁用点击。
class BalanceCardActionButton extends StatelessWidget {
  const BalanceCardActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.isLoading,
    this.filled = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool isLoading;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final color = filled ? FluxSwatches.white : FluxTheme.of(context).colorScheme.primary;
    final icon = isLoading
        ? FluxSpinner(size: 18, color: color)
        : AppIcon(AppIcons.reload, size: 18);

    if (filled) {
      return FluxElasticPress(
        enabled: !isLoading,
        child: FluxButton(
          onPressed: isLoading ? null : onPressed,
          icon: icon,
          style: FluxButtonStyle.fixed(
            backgroundColor: FluxSwatches.white.withValues(alpha: 0.2),
            foregroundColor: FluxSwatches.white,
            disabledBackgroundColor: FluxSwatches.white.withValues(alpha: 0.15),
            disabledForegroundColor: FluxSwatches.white70,
          ),
          child: Text(label),
        ),
      );
    }

    return FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: isLoading ? null : onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isLoading) ...[icon, const SizedBox(width: 8)],
          Text(label),
        ],
      ),
    );
  }
}
