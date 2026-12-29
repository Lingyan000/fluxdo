import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_sheet_corners.dart';
import 'flux_sheet_surface.dart';
import 'flux_theme.dart';

/// 由输入区和替代键盘的工具面板共同占用底部空间。
/// 工具面板已包含安全区，交回系统键盘时先维持其高度，避免输入连接被重建。
class FluxInputSheet extends StatelessWidget {
  const FluxInputSheet({
    super.key,
    required this.child,
    this.panel,
    this.heldHeight,
    this.onHandoffComplete,
  });

  /// 替代键盘的工具面板，内部处理手势区。为空时输入栏直接贴合键盘或屏幕。
  final Widget? panel;
  final double? heldHeight;
  final VoidCallback? onHandoffComplete;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final panelVisible = panel != null;
    final inset = panelVisible ? 0.0 : MediaQuery.viewInsetsOf(context).bottom;
    final held = heldHeight;
    if (!panelVisible && held != null && inset >= held - 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) onHandoffComplete?.call();
      });
    }
    // 系统键盘占面板外的空间，手势安全区留在面板底色内。
    final bottom = panelVisible ? 0.0 : math.max(held ?? 0.0, inset);
    final safe = panelVisible || held != null
        ? 0.0
        : MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: FluxSheetSurface(
        color: FluxTheme.of(context).colorScheme.surface,
        borderRadius: FluxSheetCorners.of(context).expanded,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.only(
                top: FluxSpacing.small,
                bottom: FluxSpacing.small + safe,
              ),
              child: child,
            ),
            if (panel case final content?) Flexible(child: content),
          ],
        ),
      ),
    );
  }
}
