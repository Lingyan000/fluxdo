import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/painting.dart';
import 'package:image/image.dart' as img;

import '../../../utils/image_tool_bytes.dart';
import 'document.dart';
import 'layers.dart';
import 'look.dart';

enum PhotoOutput { png, jpg }

/// 预览和导出共享图片、滤镜与图层绘制逻辑。输出不包含控制点、背景和缩放平移。
class PhotoSource {
  PhotoSource(this.image);
  final ui.Image image;
  ui.Image? _mosaic;
  PhotoLook? _lastLook;
  Paint? _lastPaint;
  late final Size size = Size(image.width.toDouble(), image.height.toDouble());
  static const outputLimit = 1920;

  static Future<PhotoSource> decode(Uint8List data) async =>
      PhotoSource(await ImageToolBytes.decodeFrame(data));

  void dispose() {
    image.dispose();
    _mosaic?.dispose();
  }

  void drawPhoto(Canvas canvas, PhotoLook look) {
    if (look != _lastLook) {
      _lastLook = look;
      _lastPaint = Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = look.buildFilter()
        ..imageFilter = look.blur <= 0 ? null : _blur(look.blur);
    }
    canvas.drawImage(image, Offset.zero, _lastPaint!);
  }

  ui.ImageFilter _blur(double fraction) {
    final radius = (size.shortestSide * fraction * .024).clamp(.5, 48.0);
    return ui.ImageFilter.blur(
      sigmaX: radius,
      sigmaY: radius,
      tileMode: TileMode.clamp,
    );
  }

  void drawLayers(Canvas canvas, PhotoDocument document) {
    for (final layer in document.layers) {
      canvas.save();
      layer.apply(canvas);
      final graphic = layer.graphic;
      if (graphic is InkGraphic && graphic.tool.masks) {
        canvas.clipPath(graphic.path);
        layer.unapply(canvas);
        drawMask(canvas, graphic, document.look);
      } else {
        graphic.paint(canvas);
      }
      canvas.restore();
    }
  }

  void drawMask(Canvas canvas, InkGraphic mark, PhotoLook look) {
    final paint = Paint()
      ..color = FluxSwatches.white.withValues(alpha: mark.color.a)
      ..colorFilter = look.buildFilter();
    if (mark.tool == MarkTool.pixelate) {
      final mosaic = _mosaic ??= _makeMosaic();
      canvas.drawImageRect(
        mosaic,
        Rect.fromLTWH(0, 0, mosaic.width.toDouble(), mosaic.height.toDouble()),
        Offset.zero & size,
        paint..filterQuality = FilterQuality.none,
      );
    } else {
      canvas.drawImage(image, Offset.zero, paint..imageFilter = _blur(.75));
    }
  }

  // 整张图只生成一张小纹理，拖动和撤销期间共用。此装饰效果不用于隐私打码。
  ui.Image _makeMosaic() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final block = math.max(3.0, size.shortestSide / 54);
    final w = math.max(1, (size.width / block).round());
    final h = math.max(1, (size.height / block).round());
    canvas.drawImageRect(
      image,
      Offset.zero & size,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(w, h);
    } finally {
      picture.dispose();
    }
  }

  Future<Uint8List> export(PhotoDocument document, PhotoOutput format) async {
    final crop = document.frame.crop;
    final ratio = math.min(1.0, outputLimit / crop.longestSide);
    final w = math.max(1, (crop.width * ratio).round());
    final h = math.max(1, (crop.height * ratio).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (format == PhotoOutput.jpg) {
      canvas.drawColor(FluxSwatches.white, BlendMode.src);
    }
    canvas.scale(w / crop.width, h / crop.height);
    canvas.translate(-crop.left, -crop.top);
    canvas.clipRect(crop);
    document.frame.apply(canvas);
    drawPhoto(canvas, document.look);
    drawLayers(canvas, document);
    final picture = recorder.endRecording();
    final ui.Image result;
    try {
      result = await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
    final ByteData? bytes;
    try {
      bytes = await result.toByteData(
        format: format == PhotoOutput.png
            ? ui.ImageByteFormat.png
            : ui.ImageByteFormat.rawRgba,
      );
    } finally {
      result.dispose();
    }
    if (bytes == null) throw const FormatException('无法编码编辑后的图片');
    final data = bytes.buffer.asUint8List(
      bytes.offsetInBytes,
      bytes.lengthInBytes,
    );
    return format == PhotoOutput.png ? data : _jpeg(data, w, h);
  }
}

// 只把字节传给工作 isolate，不捕获图像句柄和编辑历史。
Future<Uint8List> _jpeg(Uint8List bytes, int width, int height) {
  final transfer = TransferableTypedData.fromList([bytes]);
  return Isolate.run(
    () => img.encodeJpg(
      img.Image.fromBytes(
        width: width,
        height: height,
        bytes: transfer.materialize(),
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      ),
      quality: 92,
    ),
  );
}
