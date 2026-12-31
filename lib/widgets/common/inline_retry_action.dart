import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';

/// 输入联想失败时原位重试，点击时保留输入框的焦点和选区。
class InlineRetryAction extends StatelessWidget {
  const InlineRetryAction({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return TextFieldTapRegion(
      child: Semantics(
        liveRegion: true,
        child: FluxButton(
          variant: FluxButtonVariant.plain,
          style: FluxButtonStyle.fixed(
            alignment: AlignmentDirectional.centerStart,
          ),
          icon: AppIcon(AppIcons.reload, size: 16),
          onPressed: onRetry,
          child: Text(context.l10n.common_loadFailedTapRetry),
        ),
      ),
    );
  }
}
