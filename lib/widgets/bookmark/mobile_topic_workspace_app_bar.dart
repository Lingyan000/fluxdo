import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

class MobileTopicWorkspaceAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const MobileTopicWorkspaceAppBar({
    super.key,
    required this.title,
    required this.onBack,
    required this.onClose,
    this.actions = const <Widget>[],
    this.backButtonKey,
    this.closeButtonKey,
    this.toolbarBuilder,
    this.backgroundColor,
    this.elevation,
    this.scrolledUnderElevation,
    this.shadowColor,
    this.surfaceTintColor,
  });

  final Widget title;
  final VoidCallback onBack;
  final VoidCallback onClose;
  final List<Widget> actions;
  final Key? backButtonKey;
  final Key? closeButtonKey;
  final Widget Function(BuildContext context, Widget toolbar)? toolbarBuilder;
  final Color? backgroundColor;
  final double? elevation;
  final double? scrolledUnderElevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;

  @override
  Size get preferredSize => const Size.fromHeight(FluxPageBar.standardHeight);

  @override
  Widget build(BuildContext context) {
    return FluxPageBar(
      automaticallyImplyLeading: false,
      toolbarBuilder: toolbarBuilder,
      centerTitle: false,
      leadingWidth: 2 * FluxTheme.of(context).density.minTarget,
      backgroundColor: backgroundColor,
      elevation: elevation,
      scrolledUnderElevation: scrolledUnderElevation,
      shadowColor: shadowColor,
      surfaceTintColor: surfaceTintColor,
      title: title,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FluxIconButton(
            key: backButtonKey,
            label: ControlLocalizations.of(context).backButtonTooltip,
            onPressed: onBack,
            icon: AppIcon(AppIcons.back),
          ),
          FluxIconButton(
            key: closeButtonKey,
            label: ControlLocalizations.of(context).closeButtonTooltip,
            onPressed: onClose,
            icon: AppIcon(AppIcons.close),
          ),
        ],
      ),
      actions: actions,
    );
  }
}

/// 手机端工作区"已打开 N 个"数字方框按钮。
///
/// 视觉：26×26 圆角 8 方框，弱化 outlineVariant border 配 surfaceContainerHigh
/// 背景；数字变化时通过 [BlurReplaceSwitcher] 做柔焦缩放过渡。
class MobileWorkspaceCountButton extends StatelessWidget {
  const MobileWorkspaceCountButton({
    super.key,
    required this.count,
    required this.tooltip,
    required this.onPressed,
    this.badgeKey,
  });

  final int count;
  final String tooltip;
  final VoidCallback? onPressed;
  final Key? badgeKey;

  @override
  Widget build(BuildContext context) {
    final colorScheme = FluxTheme.of(context).colorScheme;
    final disabled = count == 0;
    final textTheme = FluxTheme.of(context).textTheme;
    return FluxIconButton(
      label: tooltip,
      onPressed: disabled ? null : onPressed,
      icon: DecoratedBox(
        key: badgeKey,
        decoration: ShapeDecoration(
          color: colorScheme.surfaceContainerHigh.withValues(alpha: 0.9),
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
            side: BorderSide(
              color: colorScheme.outlineVariant.withValues(alpha: 0.6),
              width: 1,
            ),
          ),
        ),
        child: SizedBox(
          width: 26,
          height: 26,
          child: Center(
            child: BlurReplaceSwitcher(
              preset: BlurTransitionPreset.micro,
              duration: const Duration(milliseconds: 180),
              child: Text(
                count.toString(),
                key: ValueKey<int>(count),
                maxLines: 1,
                style: textTheme.labelMedium?.copyWith(
                  color: disabled
                      ? colorScheme.onSurfaceVariant.withValues(alpha: 0.5)
                      : colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0,
                  height: 1.0,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
