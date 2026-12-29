import 'control_localizations.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 页面返回与全屏关闭复用应用图标，内嵌页面可接管返回动作。
class AppBackButton extends StatelessWidget {
  const AppBackButton({super.key, this.onPressed, this.style});

  final VoidCallback? onPressed;
  final FluxButtonStyle? style;

  @override
  Widget build(BuildContext context) => FluxIconButton(
    label: ControlLocalizations.of(context).backButtonTooltip,
    icon: AppIcon(AppIcons.back),
    style: style,
    onPressed: onPressed ?? () => Navigator.maybePop(context),
  );
}

class AppCloseButton extends StatelessWidget {
  const AppCloseButton({super.key, this.onPressed, this.style});

  final VoidCallback? onPressed;
  final FluxButtonStyle? style;

  @override
  Widget build(BuildContext context) => FluxIconButton(
    label: ControlLocalizations.of(context).closeButtonTooltip,
    icon: AppIcon(AppIcons.close),
    style: style,
    onPressed: onPressed ?? () => Navigator.maybePop(context),
  );
}
