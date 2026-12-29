import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 整组淡入淡出时，背景滤镜只能读到透明层内的内容，暂停滤镜即可。
/// 与 FadeTransition 在同一帧恢复不透明，保留按钮和正在进行的手势。
class ImageViewerFadeTransition extends StatelessWidget {
  const ImageViewerFadeTransition({
    super.key,
    required this.opacity,
    required this.child,
  });

  final Animation<double> opacity;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final fading = _ViewerBackdrop(enabled: false, child: child);
    final opaque = _ViewerBackdrop(enabled: true, child: child);
    return FadeTransition(
      opacity: opacity,
      child: AnimatedBuilder(
        animation: opacity,
        builder: (_, _) =>
            Color.getAlphaFromOpacity(opacity.value) == 255 ? opaque : fading,
      ),
    );
  }
}

class _ViewerBackdrop extends InheritedWidget {
  const _ViewerBackdrop({required this.enabled, required super.child});

  final bool enabled;

  @override
  bool updateShouldNotify(_ViewerBackdrop oldWidget) =>
      enabled != oldWidget.enabled;
}

/// 查看器工具栏、缩略图面板和识字操作共用的深色背景。
class ImageViewerPill extends StatelessWidget {
  const ImageViewerPill({
    super.key,
    required this.child,
    this.radius = 24,
    this.opacity = 0.72,
    this.reveal,
  });

  final Widget child;
  final double radius;
  final double opacity;
  final Animation<double>? reveal;

  static final _blur = ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18);
  static const _background = FluxSwatches.mediaOverlay;

  @override
  Widget build(BuildContext context) {
    final settings = BlurSettingsScope.of(context);
    final allowBlur = settings.allowsBlur(
      highContrast: MediaQuery.highContrastOf(context),
    );
    final backdrop = context
        .dependOnInheritedWidgetOfExactType<_ViewerBackdrop>();
    final borderRadius = context.shapes.borderRadius(radius);
    final shadow = ShapeDecoration(
      shape: RoundedSuperellipseBorder(borderRadius: borderRadius),
      shadows: settings.shadows
          ? [
              BoxShadow(
                color: FluxSwatches.black.withValues(alpha: 0.28),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ]
          : null,
    );
    final surface = DecoratedBox(
      decoration: ShapeDecoration(
        color: allowBlur ? _background.withValues(alpha: opacity) : _background,
        shape: RoundedSuperellipseBorder(
          borderRadius: borderRadius,
          side: BorderSide(color: FluxSwatches.white.withValues(alpha: 0.16)),
        ),
      ),
      child: FluxSurface(kind: FluxSurfaceKind.clear, child: child),
    );
    // 缩略图只淡入阴影和前景，滤镜留在透明层外，避免浅色大图在结束帧闪烁。
    final animation = reveal;
    final clipped = ClipRSuperellipse(
      borderRadius: borderRadius,
      child: BackdropFilter(
        enabled: allowBlur && (backdrop?.enabled ?? true),
        filter: _blur,
        child: animation == null
            ? surface
            : FadeTransition(opacity: animation, child: surface),
      ),
    );
    if (animation == null) {
      return DecoratedBox(decoration: shadow, child: clipped);
    }
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: FadeTransition(
            opacity: animation,
            child: DecoratedBox(decoration: shadow),
          ),
        ),
        clipped,
      ],
    );
  }
}
