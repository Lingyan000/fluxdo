import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'discourse_cache_manager.dart';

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
  )?
  debugOnComputeTargetSize;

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
    imageProvider
        .obtainKey(configuration)
        .then(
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
