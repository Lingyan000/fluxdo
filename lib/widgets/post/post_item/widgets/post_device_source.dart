import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../../l10n/s.dart';
import '../../../../utils/dialog_utils.dart';

/// 帖子来源独立占行，避免与用户名、头衔和操作按钮争用宽度。
class PostDeviceSource extends StatelessWidget {
  const PostDeviceSource({super.key, required this.deviceName});

  final String? deviceName;

  @override
  Widget build(BuildContext context) {
    final device = deviceName?.trim();
    if (device == null || device.isEmpty) return const SizedBox.shrink();

    final theme = FluxTheme.of(context);
    final label = context.l10n.post_deviceSource(device);

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: FluxTooltip(
        message: label,
        child: FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => showAppDialog<void>(
            context: context,
            builder: (context) => FluxAlertDialog(
              title: Text(context.l10n.post_deviceSourceTitle),
              content: SingleChildScrollView(child: FluxSelectableText(label)),
              actions: [
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.l10n.common_close),
                ),
              ],
            ),
          ),
          style: FluxButtonStyle.fixed(
            backgroundColor: FluxSwatches.transparent,
            overlayColor: FluxSwatches.transparent,
            foregroundColor: theme.colorScheme.onSurfaceVariant,
            textStyle: theme.textTheme.bodySmall?.copyWith(
              fontSize: 11,
              height: 1.4,
            ),
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsets.symmetric(vertical: 4),
            minimumSize: const Size(44, 32),
            density: FluxDensity.touch,
            target: FluxDensity.compact,
            pressedOpacity: .55,
            animationDuration: const Duration(milliseconds: 100),
          ),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }
}
