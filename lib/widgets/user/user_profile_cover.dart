import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/discourse_cache_manager.dart';
import '../../services/image_decode_spec_memo.dart';
import '../common/hero_image.dart';

/// 面向 `BoxFit.cover` 的两维安全下采样图片 Provider。
///
/// 相比单边 `ResizeImage(width: ...)`，本类按
/// `scale = max(minWidth / intrinsicWidth, minHeight / intrinsicHeight)` 推算解码尺寸：
/// - 仅当 `0 < scale < 1.0`（源图宽高均严格大于目标物理区域）时按同比例下采样；
/// - 若任一边已小于等于目标区域（如超宽全景封面或高卡片背景），则保留原图解码尺寸，
///   避免窄边被强行压缩后再由 `BoxFit.cover` 拉伸变糊。
@immutable
class CoverResizeImage extends ImageProvider<CoverResizeImageKey> {
  const CoverResizeImage(
    this.imageProvider, {
    required this.minWidth,
    required this.minHeight,
  }) : assert(minWidth > 0 && minHeight > 0);

  final ImageProvider imageProvider;
  final int minWidth;
  final int minHeight;

  /// 测试钩子：观测每次解码推算出的 `(intrinsicWidth, intrinsicHeight, targetWidth, targetHeight)`。
  @visibleForTesting
  static void Function(
    int intrinsicWidth,
    int intrinsicHeight,
    int? targetWidth,
    int? targetHeight,
  )? debugOnComputeTargetSize;

  /// 测试钩子：替换指定 URL 的原始背景图 Provider，便于在测试中用内存位图验证完整封面与用户卡渲染。
  @visibleForTesting
  static ImageProvider? Function(String url)? debugProviderResolver;

  /// 为封面/用户卡背景解析支持 `BoxFit.cover` 两维安全下采样的 [ImageProvider]。
  ///
  /// 静态位图经 [CoverResizeImage] 包装；动图（AVIF / GIF / APNG / WebP）原样透传。
  static ImageProvider resolveForUrl(
    String url, {
    required int minWidth,
    required int minHeight,
  }) {
    final debugOverride = debugProviderResolver?.call(url);
    final raw = debugOverride ?? discourseImageProvider(url);
    final shouldWrap =
        minWidth > 0 &&
        minHeight > 0 &&
        (debugOverride != null || raw is BlobImageProvider);
    if (!shouldWrap) return raw;
    return CoverResizeImage(raw, minWidth: minWidth, minHeight: minHeight);
  }

  /// 根据源图固有像素尺寸与目标最小覆盖物理尺寸计算解码目标尺寸。
  @visibleForTesting
  ui.TargetImageSize computeTargetSize(
    int intrinsicWidth,
    int intrinsicHeight,
  ) {
    if (intrinsicWidth <= 0 || intrinsicHeight <= 0) {
      assert(() {
        debugOnComputeTargetSize?.call(
          intrinsicWidth,
          intrinsicHeight,
          null,
          null,
        );
        return true;
      }());
      return const ui.TargetImageSize();
    }
    final scale = math.max(
      minWidth / intrinsicWidth,
      minHeight / intrinsicHeight,
    );
    if (scale >= 1.0) {
      assert(() {
        debugOnComputeTargetSize?.call(
          intrinsicWidth,
          intrinsicHeight,
          null,
          null,
        );
        return true;
      }());
      return const ui.TargetImageSize();
    }
    final targetWidth = (intrinsicWidth * scale).ceil().clamp(
      1,
      intrinsicWidth,
    );
    final targetHeight = (intrinsicHeight * scale).ceil().clamp(
      1,
      intrinsicHeight,
    );
    assert(() {
      debugOnComputeTargetSize?.call(
        intrinsicWidth,
        intrinsicHeight,
        targetWidth,
        targetHeight,
      );
      return true;
    }());
    return ui.TargetImageSize(width: targetWidth, height: targetHeight);
  }

  @override
  ImageStreamCompleter loadImage(
    CoverResizeImageKey key,
    ImageDecoderCallback decode,
  ) {
    Future<ui.Codec> decodeCover(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      var targetSizeInvoked = false;
      try {
        return await decode(
          buffer,
          getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
            targetSizeInvoked = true;
            return computeTargetSize(intrinsicWidth, intrinsicHeight);
          },
        );
      } on Object {
        // ui.instantiateImageCodecWithSize 中 ImageDescriptor.encoded(buffer)
        // 位于 try/finally 之外，损坏字节在进入 getTargetSize 前抛错不会释放 buffer；
        // 仅在尚未进入 getTargetSize 且 buffer 尚未释放时补调 dispose，避免双释放。
        var alreadyDisposed = false;
        assert(() {
          alreadyDisposed = buffer.debugDisposed;
          return true;
        }());
        if (!targetSizeInvoked && !alreadyDisposed) {
          buffer.dispose();
        }
        rethrow;
      }
    }

    // ignore: invalid_use_of_protected_member
    return imageProvider.loadImage(key._providerCacheKey, decodeCover);
  }

  @override
  Future<CoverResizeImageKey> obtainKey(ImageConfiguration configuration) {
    Completer<CoverResizeImageKey>? completer;
    SynchronousFuture<CoverResizeImageKey>? result;
    imageProvider.obtainKey(configuration).then(
      (Object key) {
        final wrapped = CoverResizeImageKey._(key, minWidth, minHeight);
        final current = completer;
        if (current == null) {
          result = SynchronousFuture<CoverResizeImageKey>(wrapped);
        } else {
          current.complete(wrapped);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        final current = completer;
        if (current != null) {
          current.completeError(error, stackTrace);
        } else {
          completer = Completer<CoverResizeImageKey>()
            ..completeError(error, stackTrace);
        }
      },
    );
    final syncResult = result;
    if (syncResult != null) {
      return syncResult;
    }
    final pending = completer ??= Completer<CoverResizeImageKey>();
    return pending.future;
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is CoverResizeImage &&
        other.imageProvider == imageProvider &&
        other.minWidth == minWidth &&
        other.minHeight == minHeight;
  }

  @override
  int get hashCode => Object.hash(imageProvider, minWidth, minHeight);
}

/// [CoverResizeImage] 的缓存键（包含内层图片键与两维最小覆盖物理尺寸）。
@immutable
class CoverResizeImageKey {
  const CoverResizeImageKey._(
    this._providerCacheKey,
    this._minWidth,
    this._minHeight,
  );

  final Object _providerCacheKey;
  final int _minWidth;
  final int _minHeight;

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is CoverResizeImageKey &&
        other._providerCacheKey == _providerCacheKey &&
        other._minWidth == _minWidth &&
        other._minHeight == _minHeight;
  }

  @override
  int get hashCode => Object.hash(_providerCacheKey, _minWidth, _minHeight);
}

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
    final scheme = Theme.of(context).colorScheme;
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
          topInset + kToolbarHeight + 32.0,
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
