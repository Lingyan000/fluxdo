import 'dart:io';
import 'dart:ui' as ui;

import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'image_save_utils.dart';
import 'long_screenshot_png.dart';
import 'share_utils.dart';

/// Widget 截图工具类
class ScreenshotUtils {
  ScreenshotUtils._();

  /// GPU 最大纹理尺寸安全上限（保守值，兼容低端设备）
  static const int _maxTextureSize = 4096;

  /// 截取 Widget 为图片字节
  /// [key] - Widget 的 GlobalKey（需要包裹在 RepaintBoundary 中）
  /// [pixelRatio] - 像素比率，默认 2.0
  ///
  /// 内部自动判断：纹理尺寸未超限时直接截图，超限时分块截图拼接，
  /// 始终保持原始 pixelRatio，不降低画质。
  static Future<Uint8List?> captureWidget(
    GlobalKey key, {
    double pixelRatio = 2.0,
  }) async {
    try {
      final boundary =
          key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        debugPrint('[ScreenshotUtils] RenderRepaintBoundary not found');
        return null;
      }

      final widgetWidth = boundary.size.width;
      final widgetHeight = boundary.size.height;
      final textureWidth = widgetWidth * pixelRatio;
      final textureHeight = widgetHeight * pixelRatio;

      // 纹理尺寸未超限，直接截图
      if (textureWidth <= _maxTextureSize && textureHeight <= _maxTextureSize) {
        debugPrint(
          '[ScreenshotUtils] 直接截图 (${widgetWidth}x$widgetHeight @ $pixelRatio)',
        );
        return await _captureDirectly(boundary, pixelRatio);
      }

      // 纹理超限，分块截图拼接，保持原始 pixelRatio
      debugPrint(
        '[ScreenshotUtils] 分块截图 (${widgetWidth}x$widgetHeight @ $pixelRatio)',
      );
      return await _captureInChunks(boundary, pixelRatio);
    } catch (e) {
      debugPrint('[ScreenshotUtils] captureWidget error: $e');
      return null;
    }
  }

  /// 直接截图（用于纹理尺寸不超限的情况）
  static Future<Uint8List?> _captureDirectly(
    RenderRepaintBoundary boundary,
    double pixelRatio,
  ) async {
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        debugPrint('[ScreenshotUtils] Failed to get byte data');
        return null;
      }
      return byteData.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  /// 按物理像素分块，避免非整数倍率下接缝重叠或少一行。
  static Future<Uint8List> _captureInChunks(
    RenderRepaintBoundary boundary,
    double pixelRatio,
  ) async {
    // ignore: invalid_use_of_protected_member
    final layer = boundary.layer;
    if (layer is! OffsetLayer) throw StateError('截图图层不可用');
    final size = boundary.size;
    final width = (size.width * pixelRatio).ceil();
    final height = (size.height * pixelRatio).ceil();

    Stream<Uint8List> pixels() async* {
      for (int top = 0; top < height; top += _maxTextureSize) {
        if (!boundary.attached || boundary.size != size) {
          throw StateError('截图期间卡片已关闭或尺寸发生变化');
        }
        final rows = (height - top).clamp(1, _maxTextureSize);
        final image = await layer.toImage(
          Rect.fromLTWH(0, top / pixelRatio, size.width, rows / pixelRatio),
          pixelRatio: pixelRatio,
        );
        final ByteData? bytes;
        try {
          bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          );
        } finally {
          image.dispose();
        }
        // 不能跳过失败的分块，否则分享出去的长图会缺一整段内容。
        if (bytes == null || bytes.lengthInBytes < width * rows * 4) {
          throw StateError('截图分块读取失败');
        }
        yield Uint8List.sublistView(bytes, 0, width * rows * 4);
      }
    }

    return encodeLongScreenshot(width: width, height: height, pixels: pixels());
  }

  /// 保存图片（移动端进相册、桌面端另存为文件），提示由 [ImageSaveUtils] 统一给出
  static Future<bool> saveToGallery(Uint8List bytes, {String? filename}) {
    final name =
        filename ?? 'fluxdo_share_${DateTime.now().millisecondsSinceEpoch}';
    return ImageSaveUtils.saveBytes(bytes, fileName: '$name.png');
  }

  /// 分享图片
  static Future<void> shareImage(Uint8List bytes, {String? filename}) async {
    try {
      // 创建临时文件
      final tempDir = await getTemporaryDirectory();
      final name =
          filename ?? 'fluxdo_share_${DateTime.now().millisecondsSinceEpoch}';
      final file = File('${tempDir.path}/$name.png');
      await file.writeAsBytes(bytes);

      // 分享
      final xFile = XFile(file.path, mimeType: 'image/png');
      await ShareUtils.shareFile(xFile);
    } catch (e) {
      debugPrint('[ScreenshotUtils] shareImage error: $e');
      rethrow;
    }
  }
}
