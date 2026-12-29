import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import '../../theme/theme_style.dart';

/// 设计依据: docs/post-typography.md
abstract final class PostTypography {
  static const horizontalPadding = 16.0;

  static FluxdoTypographySpec specOf(BuildContext context) =>
      FluxdoTypographyScope.maybeOf(context) ??
      FluxdoTypographySpec.forWidth(
        MediaQuery.maybeSizeOf(context)?.width ?? 0,
      );

  static TextStyle resolveBodyStyle(
    BuildContext context, {
    required double contentFontScale,
    double? lineHeightOverride,
    FluxdoTypographySpec? spec,
  }) {
    final effectiveSpec = spec ?? specOf(context);
    return effectiveSpec
        .resolveThemedBodyStyle(FluxTheme.of(context).textTheme.bodyMedium)
        .copyWith(
          fontSize: effectiveSpec.baseFontSize * contentFontScale,
          height:
              lineHeightOverride ??
              context.themeStyle.bodyLineHeight ??
              effectiveSpec.bodyLineHeight,
        );
  }
}

/// 读取正文容器的宽度。宽度上限与内边距只用于计算档位。
class PostTypographyScope extends StatelessWidget {
  const PostTypographyScope({
    super.key,
    this.maxWidth = double.infinity,
    this.horizontalInsets = 0,
    required this.child,
  });

  final double maxWidth;
  final double horizontalInsets;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = math.min(constraints.maxWidth, maxWidth);
        return FluxdoTypographyScope(
          spec: FluxdoTypographySpec.forWidth(
            availableWidth - horizontalInsets,
          ),
          child: child,
        );
      },
    );
  }
}
