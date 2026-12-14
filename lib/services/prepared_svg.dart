import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:full_svg_flutter/full_svg_flutter.dart' show AnimationDetector;
import 'package:jovial_svg/jovial_svg.dart';

import '../utils/svg_static_frame.dart';
import '../utils/svg_utils.dart';
import 'svg_image_cache.dart';
import 'svg_resvg_service.dart';

/// 头像、图标与导出只要静态图。正文保留原始源码供主题切换，内联按求值后的样式判断动画。
enum SvgUsage { staticImage, content, inline }

/// SVG 预处理结果。不持有网络身份、播放器或需要释放的纹理，可供独立视图复用。
class PreparedSvg {
  const PreparedSvg._(this.raw, this.source, this.animated, this.useResvg);

  final String raw;
  final String source;
  final bool animated;
  final bool useResvg;

  static Future<PreparedSvg> fromBytes(
    Uint8List bytes, {
    SvgUsage usage = SvgUsage.staticImage,
    bool? dark,
  }) => _prepare(bytes, bytes.length, usage, dark);

  static Future<PreparedSvg> fromSource(
    String source, {
    required SvgUsage usage,
    required bool dark,
  }) => _prepare(source, source.length, usage, dark);

  static Future<PreparedSvg> _prepare(
    Object data,
    int length,
    SvgUsage usage,
    bool? dark,
  ) {
    final input = (data, usage, dark, SvgResvgService.available);
    return length >= SvgResvgService.complexSourceThreshold
        ? compute(_parse, input, debugLabel: 'svg.prepare')
        : SynchronousFuture(_parse(input));
  }

  static PreparedSvg _parse((Object, SvgUsage, bool?, bool) input) {
    final (data, usage, dark, native) = input;
    final raw = data is String
        ? data
        : SvgUtils.decodeSvgBytes(data as Uint8List);
    var source = dark == null
        ? raw
        : SvgUtils.resolveColorSchemeMedia(raw, dark: dark);
    final animated =
        usage != SvgUsage.staticImage &&
        AnimationDetector.hasAnimations(
          usage == SvgUsage.content ? raw : source,
        );
    var compacted = false;
    if (usage == SvgUsage.staticImage) {
      if (native && source.length >= SvgResvgService.complexSourceThreshold) {
        final frame = SvgStaticFrame.compact(source);
        compacted = !identical(frame, source);
        source = frame;
      }
      source = SvgUtils.stripActiveContent(source);
    }
    final raster =
        !animated &&
        native &&
        (compacted || SvgResvgService.shouldUseResvg(source));
    if (!animated && !raster && usage != SvgUsage.inline) {
      source = SvgUtils.sanitize(source);
    }
    // 首次求值后 VM 会在不可变字符串上缓存哈希，避免 UI 首次查表时扫描整幅图。
    source.hashCode;
    return PreparedSvg._(
      usage == SvgUsage.content ? raw : source,
      source,
      animated,
      raster,
    );
  }

  static Future<ScalableImage> fallbackVector(String source) async {
    final clean = source.length >= SvgResvgService.complexSourceThreshold
        ? await compute(_sanitize, source, debugLabel: 'svg.sanitize')
        : _sanitize(source);
    return SvgImageCache.load(clean);
  }

  static String _sanitize(String source) {
    final clean = SvgUtils.sanitize(source);
    clean.hashCode;
    return clean;
  }

  /// 先由根标签估算分辨率，避免给小图标分配整张 4K 纹理。实际尺寸以原生解析为准。
  Future<ResvgRenderResult?> _renderForSize(
    Size Function(Size) outputSize,
    BoxFit fit,
  ) async {
    final geo = SvgUtils.rootGeometryOf(source, useViewBoxSize: true);
    final width = geo.naturalW ?? (geo.naturalH ?? 256) * geo.aspect;
    final hint = Size(width, geo.naturalH ?? width / geo.aspect);
    int pixels(Size size) {
      if (!size.isFinite || size.isEmpty) return 0;
      final target = outputSize(size);
      if (!target.isFinite ||
          target.isEmpty ||
          target.longestSide > SvgResvgService.maxDimension) {
        // 超出原生上限的导出仍按所需分辨率绘制矢量，避免把 4K 纹理强行放大。
        return 0;
      }
      final fitted = applyBoxFit(fit, size, target);
      final bounds = Size(
        size.width * fitted.destination.width / fitted.source.width,
        size.height * fitted.destination.height / fitted.source.height,
      );
      return bounds.longestSide.clamp(1, SvgResvgService.maxDimension).ceil();
    }

    Future<ResvgRenderResult?> render(int side) => SvgResvgService.render(
      source,
      maxWidth: side,
      maxHeight: side,
      highResolution: true,
    );
    final requested = pixels(hint);
    if (requested == 0) return null;
    final result = await render(requested);
    if (result == null) return null;
    final actual = pixels(Size(result.intrinsicWidth, result.intrinsicHeight));
    if (actual > 0 &&
        actual <=
            SvgResvgService.bucketDimension(requested, highResolution: true)) {
      return result;
    }
    result.image.dispose();
    return actual == 0 ? null : render(actual);
  }

  /// 离屏输出仍由调用方决定最终尺寸和裁切。返回的图像由调用方释放。
  Future<ui.Image> rasterize({
    required Size Function(Size intrinsic) outputSize,
    BoxFit fit = BoxFit.fill,
  }) async {
    assert(!animated);
    if (useResvg) {
      final result = await _renderForSize(outputSize, fit);
      if (result != null) {
        final image = result.image;
        try {
          final intrinsic = Size(result.intrinsicWidth, result.intrinsicHeight);
          final target = outputSize(intrinsic);
          if (target.width == image.width && target.height == image.height) {
            return image.clone();
          }
          return await _paint(target, (canvas, rect) {
            paintImage(
              canvas: canvas,
              rect: rect,
              image: image,
              fit: fit,
              filterQuality: FilterQuality.medium,
            );
          });
        } finally {
          image.dispose();
        }
      }
    }

    final si = await (useResvg
        ? fallbackVector(source)
        : SvgImageCache.load(source));
    final size = si.viewport.size;
    if (size.isEmpty || !size.isFinite) throw const FormatException('图片尺寸不可用');
    final target = outputSize(size);
    await si.prepareImages();
    try {
      return await _paint(target, (canvas, rect) {
        final fitted = applyBoxFit(fit, size, rect.size);
        final src = Alignment.center.inscribe(
          fitted.source,
          Offset.zero & size,
        );
        final dst = Alignment.center.inscribe(fitted.destination, rect);
        canvas
          ..clipRect(rect)
          ..translate(dst.left, dst.top)
          ..scale(dst.width / src.width, dst.height / src.height)
          ..translate(-src.left, -src.top);
        // ScalableImage.paint 自身处理 viewport 的非零原点。
        si.paint(canvas);
      });
    } finally {
      si.unprepareImages();
    }
  }

  static Future<ui.Image> _paint(
    Size target,
    void Function(Canvas, Rect) draw,
  ) async {
    final recorder = ui.PictureRecorder();
    try {
      draw(Canvas(recorder), Offset.zero & target);
    } catch (_) {
      recorder.endRecording().dispose();
      rethrow;
    }
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(
        target.width.round().clamp(1, 16384),
        target.height.round().clamp(1, 16384),
      );
    } finally {
      picture.dispose();
    }
  }
}
