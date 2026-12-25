import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

/// 读取原生 WebView 的可视画面，消费者负责释放图片。
/// Flutter 纹理直接由 TextureCaptureBoundary 取样，避免截图改变网页视口。
abstract final class WebViewSurfaceCapture {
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

  /// 弹窗需要不含前景控件的完整网页，按指定物理宽度读一次。
  static Future<ui.Image?> androidSnapshot(
    WebViewController controller, {
    required int width,
  }) async {
    final pixels = await controller.capturePixels(width: width);
    return pixels == null ? null : _decode(pixels);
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
