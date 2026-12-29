import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../services/cover_resize_image.dart';
import '../../services/image_decode_spec_memo.dart';
import '../common/hero_image.dart';

export '../../services/cover_resize_image.dart';

/// 自定义封面优先，默认景深随主题的表面色与强调色实时绘制。
class UserProfileCover extends StatelessWidget {
  const UserProfileCover({
    super.key,
    this.imageUrl,
    this.heroTag,
    required this.onTap,
  });

  final String? imageUrl;
  final String? heroTag;
  final VoidCallback onTap;

  /// 下拉拉伸预留的稳定高度裕量（逻辑像素），避免下拉期间每帧改写解码 key
  /// 触发反复重解码，同时覆盖展开态与拉伸态两维 `BoxFit.cover` 清晰度。
  static const double _pullHeightHeadroom = 240.0;

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    final backdrop = RepaintBoundary(
      child: CustomPaint(
        painter: _ProfileCoverPainter(
          surface: scheme.surface,
          accent: context.emphasis.accent,
          secondary: scheme.secondary,
        ),
        child: const SizedBox.expand(),
      ),
    );
    final url = imageUrl;
    if (url == null || url.isEmpty) return ExcludeSemantics(child: backdrop);

    return LayoutBuilder(
      builder: (context, constraints) {
        final mediaSize = MediaQuery.sizeOf(context);
        final topInset = MediaQuery.paddingOf(context).top;
        final logicalWidth =
            constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : mediaSize.width;
        final baseCoverHeight = math.max(
          topInset + FluxPageBar.standardHeight + 32.0,
          (logicalWidth / 3.0).clamp(112.0, 224.0),
        );
        final constraintHeight =
            constraints.maxHeight.isFinite && constraints.maxHeight > 0
            ? constraints.maxHeight
            : baseCoverHeight;
        final defaultTargetHeight = baseCoverHeight + _pullHeightHeadroom;
        final desiredHeight = math.max(defaultTargetHeight, constraintHeight);
        // 超出默认下拉裕量时按 64dp 分桶取整，既保证覆盖高度又避免逐像素抖动 key。
        final stableHeight = desiredHeight > defaultTargetHeight
            ? (desiredHeight / 64.0).ceil() * 64.0
            : desiredHeight;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final minWidth = logicalWidth > 0 ? (logicalWidth * dpr).ceil() : 0;
        final minHeight = stableHeight > 0 ? (stableHeight * dpr).ceil() : 0;

        // 封面本体、Hero 飞行图与查看器备忘共享同一 CoverResizeImage provider，
        // 既避免超宽图按单边下采样变糊，也避免 Hero 飞行时二次解码。
        final provider = ImageDecodeSpecMemo.remember(
          url,
          CoverResizeImage.resolveForUrl(
            url,
            minWidth: minWidth,
            minHeight: minHeight,
          ),
        );

        return Semantics(
          button: true,
          label: context.l10n.userProfile_viewBackground,
          child: HeroImage(
            heroTag: heroTag ?? 'profile_cover_$url',
            style: const ViewerSourceStyle.cover(radius: 0),
            flightImage: provider,
            onTap: onTap,
            child: Image(
              image: provider,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if (wasSynchronouslyLoaded || frame != null) return child;
                return backdrop;
              },
              errorBuilder: (context, error, stackTrace) {
                scheduleMicrotask(() => provider.evict());
                return backdrop;
              },
            ),
          ),
        );
      },
    );
  }
}

class _ProfileCoverPainter extends CustomPainter {
  const _ProfileCoverPainter({
    required this.surface,
    required this.accent,
    required this.secondary,
  });

  final Color surface;
  final Color accent;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final wash = Color.alphaBlend(accent.withValues(alpha: 0.16), surface);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            wash,
            Color.alphaBlend(secondary.withValues(alpha: 0.06), surface),
            surface,
          ],
        ).createShader(bounds),
    );

    final width = size.width;
    final height = size.height;
    final distant = Path()
      ..moveTo(0, height * 0.62)
      ..cubicTo(
        width * 0.18,
        height * 0.46,
        width * 0.28,
        height * 0.77,
        width * 0.48,
        height * 0.59,
      )
      ..cubicTo(
        width * 0.69,
        height * 0.38,
        width * 0.8,
        height * 0.61,
        width,
        height * 0.47,
      )
      ..lineTo(width, height)
      ..lineTo(0, height)
      ..close();
    canvas.drawPath(
      distant,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [accent.withValues(alpha: 0.10), accent.withValues(alpha: 0)],
        ).createShader(bounds),
    );

    final near = Path()
      ..moveTo(0, height * 0.84)
      ..cubicTo(
        width * 0.24,
        height * 0.66,
        width * 0.35,
        height * 0.91,
        width * 0.61,
        height * 0.73,
      )
      ..quadraticBezierTo(width * 0.83, height * 0.56, width, height * 0.69)
      ..lineTo(width, height)
      ..lineTo(0, height)
      ..close();
    canvas.drawPath(
      near,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [secondary.withValues(alpha: 0.12), surface],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(_ProfileCoverPainter oldDelegate) =>
      surface != oldDelegate.surface ||
      accent != oldDelegate.accent ||
      secondary != oldDelegate.secondary;
}
