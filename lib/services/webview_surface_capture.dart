import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

/// 每个嵌入页只保留一张小图的原始像素。原生视图移动也可能触发重绘，
/// 先比较两个窗口读数在网页上的同一片区域，避免拿半张静态封面换掉整张。
class WebViewBackdropSampler {
  WebViewPixels? _last;
  ui.Rect? _region;

  Future<ui.Image?> capture(
    WebViewController controller,
    ui.Rect visible,
    double devicePixelRatio, {
    required ui.Rect? retained,
  }) async {
    if (!visible.isFinite || visible.isEmpty) return null;
    final pixels = await controller.captureBackground(
      width: math.min(96, visible.width.ceil()),
      region: visible,
    );
    if (pixels == null) return null;
    final last = _last;
    // 仅比较裁切层确实采用的那次取样。异步返回时滚动可能已使图片
    // 作废，即使再次停到同一位置，也不能把丢弃的帧当作当前底图。
    if (last != null &&
        retained != null &&
        identical(retained, _region) &&
        _matches(last, retained, pixels, visible)) {
      return null;
    }
    final image = await WebViewSurfaceCapture._blur(
      pixels,
      visible,
      devicePixelRatio,
    );
    _last = pixels;
    _region = visible;
    return image;
  }

  static bool _matches(
    WebViewPixels a,
    ui.Rect first,
    WebViewPixels b,
    ui.Rect second,
  ) {
    if (a.width != b.width || first.width != second.width) return false;
    final common = first.intersect(second);
    if (common.isEmpty) return false;
    // 按网页坐标对齐行中心，容忍窗口缩放的亚像素误差。水平间隔取样，
    // 在解码和模糊之前排除滚动、轻微压缩变化及小范围的播放进度变化。
    var difference = 0;
    var count = 0;
    for (var y = 0; y < b.height; y++) {
      final local = second.top + (y + .5) * second.height / b.height;
      if (local >= common.bottom) break;
      if (local < common.top) continue;
      final ay = ((local - first.top) * a.height / first.height).floor();
      for (var x = 0; x < b.width; x += 3) {
        final oldIndex = 4 * (ay * a.width + x);
        final newIndex = 4 * (y * b.width + x);
        for (var c = 0; c < 3; c++) {
          difference += (a.rgba[oldIndex + c] - b.rgba[newIndex + c]).abs();
        }
        count += 3;
      }
    }
    return count > 0 && difference < count * 16;
  }
}

/// 读取原生 WebView 的可视画面，消费者负责释放图片。
/// Flutter 纹理直接由 TextureCaptureBoundary 取样，避免截图改变网页视口。
abstract final class WebViewSurfaceCapture {
  static Future<ui.Image> _blur(
    WebViewPixels pixels,
    ui.Rect visible,
    double devicePixelRatio,
  ) async {
    // 原生视图可能把栏和底图拆到两个合成面，栏的滤镜无法覆盖底图。
    // 按实际缩放比在小图上处理一次，避免将清晰网页内容投到标题下面。
    final frame = await _decode(pixels);
    try {
      final sigma =
          (FluxBlurRecipe.toolbar.blurSigmaPx / devicePixelRatio).clamp(
            0.0,
            14.0,
          ) *
          frame.width /
          visible.width;
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawImage(
        frame,
        ui.Offset.zero,
        ui.Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: ui.TileMode.clamp,
          ),
      );
      final picture = recorder.endRecording();
      try {
        return await picture.toImage(frame.width, frame.height);
      } finally {
        picture.dispose();
      }
    } finally {
      frame.dispose();
    }
  }

  static Future<ui.Image> _decode(WebViewPixels pixels) {
    final image = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels.rgba,
      pixels.width,
      pixels.height,
      ui.PixelFormat.rgba8888,
      image.complete,
    );
    return image.future;
  }

  static Future<SurfaceFrame?> capture({
    required WebViewController controller,
    required TargetPlatform platform,
    required ui.Rect viewport,
    required ui.Rect region,
    required double devicePixelRatio,
    required int maxWidth,
    bool unobscured = false,
  }) async {
    if (maxWidth < 1 || !devicePixelRatio.isFinite || devicePixelRatio <= 0) {
      throw ArgumentError('取样宽度和像素比例必须大于 0');
    }
    if (!viewport.isFinite || !region.isFinite || viewport.isEmpty) return null;
    final bounds = viewport.intersect(region);
    if (bounds.isEmpty) return null;
    final local = bounds.shift(-viewport.topLeft);
    final android = platform == TargetPlatform.android;
    final scale = math.min(devicePixelRatio, maxWidth / local.width);
    final width = math.max(
      1,
      (local.width * (android ? math.min(scale, 512 / local.height) : scale))
          .round(),
    );
    if (android) {
      final pixels = await controller.capturePixels(
        width: width,
        region: local,
        unobscured: unobscured,
      );
      // 窗口暂不可读时跳过本轮，避免在滚动或切换页面时触发同步截图。
      if (pixels == null) return null;
      return SurfaceFrame(
        await _decode(pixels),
        bounds,
        colorSample: AdaptiveSurfaceColors.fromRgba(
          pixels.rgba,
          pixels.width,
          pixels.height,
        ),
      );
    }
    final bytes = await controller.takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        rect: local,
        snapshotWidth: width / devicePixelRatio,
        compressFormat: CompressFormat.png,
      ),
    );
    if (bytes == null) return null;
    return SurfaceFrame.decode(bytes, bounds, maxWidth: width);
  }
}
