part of 'appearance_defs.dart';

/// 状态层覆盖在预览上方。独立卡片随手指下压，色点保留自己的选中反馈。
class _AppearancePressSurface extends StatelessWidget {
  const _AppearancePressSurface({
    required this.shape,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.onSecondaryTap,
    this.cardPress = false,
  });

  final ShapeBorder shape;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final Widget child;
  final bool cardPress;

  @override
  Widget build(BuildContext context) {
    final color = FluxTheme.of(context).colorScheme.primary;
    return FluxPressable(
      cardPress: cardPress,
      shape: shape,
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onSecondaryTap,
      overlayColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.pressed) ||
            states.contains(WidgetState.focused)) {
          return color.withValues(alpha: 0.10);
        }
        if (states.contains(WidgetState.hovered)) {
          return color.withValues(alpha: 0.06);
        }
        return FluxSwatches.transparent;
      }),
      child: IgnorePointer(child: child),
    );
  }
}
