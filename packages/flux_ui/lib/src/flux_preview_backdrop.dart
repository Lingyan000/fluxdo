import 'dart:math' as math;
import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/widgets.dart';

import 'blur_settings.dart';
import 'flux_theme.dart';

/// 长按预览共用的全屏背景。交互和语义由上层菜单或路由遮罩负责。
class FluxPreviewBackdrop extends StatelessWidget {
  const FluxPreviewBackdrop({super.key, required this.progress});

  /// 直接跟随浮层进度，支持拖动收回、中途反向和取消。
  final double progress;

  @override
  Widget build(BuildContext context) {
    final t = progress.clamp(0.0, 1.0);
    if (t == 0) return const SizedBox.expand();
    final theme = FluxTheme.of(context);
    final blur = BlurSettingsScope.of(
      context,
    ).allowsBlur(highContrast: MediaQuery.highContrastOf(context));
    // 先柔化字形，再逐渐压暗背景，保留明暗主题的底色。
    final amount = Curves.easeOutSine.transform(t);
    final shade = theme.brightness == Brightness.dark ? .16 : .18;
    final tint = ColoredBox(
      color: theme.colorScheme.scrim.withValues(
        alpha: (blur ? shade : .36) * t,
      ),
    );
    if (!blur) return tint;
    // 整窗只采样一次，限制高密度屏的物理模糊半径。
    final sigma =
        math.min(10.0, 36 / MediaQuery.devicePixelRatioOf(context)) * amount;
    if (sigma <= .25) return tint;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.clamp,
        ),
        child: tint,
      ),
    );
  }
}
