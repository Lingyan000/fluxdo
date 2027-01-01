import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../utils/image_format.dart';
import 'avif_fast_bridge.dart';
import 'native/fluxdo_core_library.dart';

/// 只在放大期间持有。支持局部解码的格式保留压缩数据，AVIF 复用一帧 CPU 像素。
final class ImageRegionSource {
  ImageRegionSource._(this.size, this._encoded, this._rgba);

  final ui.Size size;
  final Uint8List? _encoded;
  final Uint8List? _rgba;

  // AVIF 的整帧像素只留在当前放大的页面，单帧最多 80 MiB。
  static const _maxFrameBytes = 80 << 20;
  static int _nextDecoder = 0;

  static Future<ImageRegionSource?> open(
    Uint8List data, {
    required ui.Size preview,
    required bool Function() isCurrent,
  }) async {
    if (data.length > 64 << 20) return null;
    if (!bytesLookLikeAvif(data)) {
      final size = await imageRegionSourceSize(data);
      return size == null ? null : ImageRegionSource._(size, data, null);
    }
    if (avifLooksAnimated(data) || !AvifFastBridge.available) return null;

    // 有些版本初始化时只返回帧数，先用 ispe 估算内存，取帧后再核对实际尺寸。
    final key = 'region${_nextDecoder++}';
    try {
      final info = await AvifFastBridge.initDecoder(key, data);
      if (!isCurrent() || info.imageCount != 1) return null;
      final dimensions = info.width > 0 && info.height > 0
          ? (info.width, info.height)
          : avifIntrinsicSize(data);
      if (dimensions == null) return null;
      final (w, h) = dimensions;
      if (w > _maxFrameBytes ~/ 4 ~/ h ||
          math.max(w, h) <= preview.longestSide ||
          // 平台应用了旋转或裁剪时，不能把原始帧贴到不同宽高比的预览上。
          (w * preview.height - h * preview.width).abs() > math.max(w, h)) {
        return null;
      }
      final frame = await AvifFastBridge.getNextFramePixels(key);
      if (!isCurrent() || frame.width != w || frame.height != h) return null;
      return ImageRegionSource._(
        ui.Size(w.toDouble(), h.toDouble()),
        null,
        frame.rgba,
      );
    } finally {
      await AvifFastBridge.disposeDecoder(key);
    }
  }

  ImageRegionRequest? plan(ui.Rect visible) =>
      ImageRegionRequest.plan(visible, size, encoded: _encoded);

  Future<ui.Image?> decode(ImageRegionRequest request) {
    final pixels = _rgba;
    if (pixels == null) return decodeImageRegion(_encoded!, request);
    return _cropPixels(pixels, request);
  }

  Future<ui.Image> _cropPixels(Uint8List rgba, ImageRegionRequest request) {
    final rect = request.pixels;
    final width = rect.width.toInt();
    final height = rect.height.toInt();
    final stride = size.width.toInt() * 4;
    final row = width * 4;
    final start = rect.top.toInt() * stride + rect.left.toInt() * 4;
    final Uint8List crop;
    if (row == stride) {
      // 长图按屏宽阅读时整行连续，无需再复制一份原始像素。
      crop = Uint8List.sublistView(rgba, start, start + height * row);
    } else {
      crop = Uint8List(row * height);
      for (var y = 0; y < height; y++) {
        crop.setRange(y * row, (y + 1) * row, rgba, start + y * stride);
      }
    }
    final result = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      crop,
      width,
      height,
      ui.PixelFormat.rgba8888,
      result.complete,
      targetWidth: request.width,
      targetHeight: request.height,
    );
    return result.future;
  }
}

/// 原图 0..1 坐标，和缩放倍率、设备像素比无关。
class ImageRegionRequest {
  const ImageRegionRequest._(this.pixels, this.fraction, this.step);

  final ui.Rect pixels;
  final ui.Rect fraction;
  final int step;

  int get width => pixels.width.toInt() ~/ step;
  int get height => pixels.height.toInt() ~/ step;

  static ui.Rect? visible(ui.Rect image, ui.Rect viewport) {
    final intersection = image.intersect(viewport);
    if (intersection.isEmpty || !image.isFinite || image.isEmpty) return null;
    return ui.Rect.fromLTRB(
      (intersection.left - image.left) / image.width,
      (intersection.top - image.top) / image.height,
      (intersection.right - image.left) / image.width,
      (intersection.bottom - image.top) / image.height,
    );
  }

  static ImageRegionRequest? plan(
    ui.Rect visible,
    ui.Size source, {
    Uint8List? encoded,
  }) {
    if (source.isEmpty || visible.isEmpty || !visible.isFinite) return null;
    // WebP 的色度采样要求裁切起点为偶数。先向外对齐再计算纹理预算和绘制比例。
    final alignment = encoded != null && _isStaticWebP(encoded) ? 2 : 1;
    double origin(double value) =>
        (value / alignment).floorToDouble() * alignment;

    ui.Rect bounds(double margin) {
      final dx = visible.width * margin;
      final dy = visible.height * margin;
      return ui.Rect.fromLTRB(
        origin((visible.left - dx) * source.width),
        origin((visible.top - dy) * source.height),
        ((visible.right + dx) * source.width).ceilToDouble(),
        ((visible.bottom + dy) * source.height).ceilToDouble(),
      ).intersect(ui.Offset.zero & source);
    }

    // 单块纹理不超过 16 MiB 和 4096 像素。先保障可见部分的分辨率，
    // 预算有余时在两侧各预留最多四分之一屏，避免为屏幕外的像素降低清晰度。
    int sample(ui.Rect rect) => math.max(
      (rect.longestSide / 4096).ceil(),
      math.sqrt(rect.width * rect.height / (4 * 1024 * 1024)).ceil(),
    );
    final required = bounds(0);
    if (required.isEmpty) return null;
    final step = sample(required);
    if (step > 32) return null;
    // 超长图整屏原像素可能已接近上限。逐级缩小缓冲，避免稍微拖动就重解整块。
    var area = required;
    for (var margin = 0.25; margin >= 0.0625; margin /= 2) {
      final padded = bounds(margin);
      if (sample(padded) == step) {
        area = padded;
        break;
      }
    }
    final w = (area.width ~/ step) * step;
    final h = (area.height ~/ step) * step;
    if (w == 0 || h == 0) return null;
    final pixels = ui.Rect.fromLTWH(
      area.left,
      area.top,
      w.toDouble(),
      h.toDouble(),
    );
    return ImageRegionRequest._(
      pixels,
      ui.Rect.fromLTRB(
        pixels.left / source.width,
        pixels.top / source.height,
        pixels.right / source.width,
        pixels.bottom / source.height,
      ),
      step,
    );
  }
}

bool _isStaticWebP(Uint8List data) {
  if (data.length < 21) return false;
  final header = ByteData.sublistView(data);
  // RIFF 长度字段之后是 WEBP 容器标识，再按首个数据块判断是否为静图。
  if (header.getUint32(0) != 0x52494646 || header.getUint32(8) != 0x57454250) {
    return false;
  }
  return switch (header.getUint32(12)) {
    0x56503820 || 0x5650384c => true, // VP8 或 VP8L
    0x56503858 => data[20] & 0x02 == 0, // VP8X 未设置动画位
    _ => false,
  };
}

/// 仅读取编码头。动画、矢量图以及旧版原生库均可继续展示原有预览。
Future<ui.Size?> imageRegionSourceSize(Uint8List data) async {
  if (data.length < 8 || data.length > 64 << 20) return null;
  final png = data[0] == 0x89 && data[1] == 0x50;
  final jpeg = data[0] == 0xff && data[1] == 0xd8;
  if (!png && !jpeg && !_isStaticWebP(data)) return null;
  final buffer = await ui.ImmutableBuffer.fromUint8List(data);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      return ui.Size(descriptor.width.toDouble(), descriptor.height.toDouble());
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Uint8List? _decode((Uint8List, ImageRegionRequest) input) {
  final bindings = FluxdoCoreLibrary.open(FluxdoModule.image);
  if (bindings == null) return null;
  final (data, region) = input;
  final count = region.width * region.height * 4;
  return using((arena) {
    final src = arena<ffi.Uint8>(data.length);
    final dst = arena<ffi.Uint8>(count);
    src.asTypedList(data.length).setAll(0, data);
    final rect = region.pixels;
    final ok = bindings.fluxdo_image_decode_region(
      src,
      data.length,
      rect.left.toInt(),
      rect.top.toInt(),
      rect.width.toInt(),
      rect.height.toInt(),
      region.step,
      dst,
      count,
    );
    return ok == 1 ? Uint8List.fromList(dst.asTypedList(count)) : null;
  });
}

Future<ui.Image?> decodeImageRegion(
  Uint8List data,
  ImageRegionRequest region,
) async {
  final pixels = await compute(_decode, (
    data,
    region,
  ), debugLabel: 'image-region');
  if (pixels == null) return null;
  final result = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    region.width,
    region.height,
    ui.PixelFormat.rgba8888,
    result.complete,
  );
  return result.future;
}
