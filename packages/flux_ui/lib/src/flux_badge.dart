import 'package:flutter/widgets.dart';

import 'flux_shapes.dart';
import 'flux_theme.dart';

/// 未读数可以独立排版，也可以附着于图标末端。计数溢出仍完整朗读。
class FluxBadge extends StatelessWidget {
  const FluxBadge({
    super.key,
    this.label,
    this.child,
    this.isLabelVisible = true,
    this.backgroundColor,
    this.textColor,
    this.largeSize = 16,
  }) : assert(child != null || label != null);

  factory FluxBadge.count({
    Key? key,
    required int count,
    int maxCount = 999,
    bool isLabelVisible = true,
    Color? backgroundColor,
    Color? textColor,
    Widget? child,
  }) => FluxBadge(
    key: key,
    label: Text(
      count > maxCount ? '$maxCount+' : '$count',
      semanticsLabel: '$count',
    ),
    isLabelVisible: isLabelVisible,
    backgroundColor: backgroundColor,
    textColor: textColor,
    child: child,
  );

  final Widget? label;
  final Widget? child;
  final bool isLabelVisible;
  final Color? backgroundColor;
  final Color? textColor;
  final double largeSize;

  @override
  Widget build(BuildContext context) {
    if (!isLabelVisible) return child ?? const SizedBox.shrink();
    final theme = FluxTheme.of(context);
    final dot = label == null;
    final size = dot ? 6.0 : largeSize;
    final badge = Container(
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      decoration: ShapeDecoration(
        color: backgroundColor ?? theme.colors.danger,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
        ),
      ),
      padding: dot ? null : const EdgeInsets.symmetric(horizontal: 4),
      child: dot
          ? const SizedBox.shrink()
          : Center(
              heightFactor: 1,
              widthFactor: 1,
              child: DefaultTextStyle(
                style: (theme.textTheme.labelSmall ?? theme.text.detail)
                    .copyWith(color: textColor ?? theme.colorScheme.onError),
                maxLines: 1,
                child: label!,
              ),
            ),
    );
    if (child == null) return badge;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child!,
        PositionedDirectional(
          top: -4,
          end: -4,
          child: IgnorePointer(child: badge),
        ),
      ],
    );
  }
}

/// 以中性背景承托首字或图标的圆形标识。
class FluxAvatar extends StatelessWidget {
  const FluxAvatar({
    super.key,
    this.radius = 20,
    this.backgroundColor,
    required this.child,
  });

  final double radius;
  final Color? backgroundColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return SizedBox.square(
      dimension: radius * 2,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: backgroundColor ?? theme.colors.tonal,
        ),
        child: Center(
          child: IconTheme.merge(
            data: IconThemeData(color: theme.colors.onTonal),
            child: DefaultTextStyle(
              style: theme.text.title.copyWith(color: theme.colors.onTonal),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
