import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'native/fluxdo_core_library.dart';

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

  static ImageRegionRequest? plan(ui.Rect visible, ui.Size source) {
    if (source.isEmpty || visible.isEmpty || !visible.isFinite) return null;
    ui.Rect bounds(double margin) {
      final dx = visible.width * margin;
      final dy = visible.height * margin;
      return ui.Rect.fromLTRB(
        ((visible.left - dx) * source.width).floorToDouble(),
        ((visible.top - dy) * source.height).floorToDouble(),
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

/// 仅读取编码头。动画、矢量图以及旧版原生库均可继续展示原有预览。
Future<ui.Size?> imageRegionSourceSize(Uint8List data) async {
  if (data.length < 8 || data.length > 64 << 20) return null;
  final png = data[0] == 0x89 && data[1] == 0x50;
  final jpeg = data[0] == 0xff && data[1] == 0xd8;
  if (!png && !jpeg) return null;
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

typedef _DecodeNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _DecodeDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

Uint8List? _decode((Uint8List, ImageRegionRequest) input) {
  const symbol = 'fluxdo_image_decode_region';
  final library = FluxdoCoreLibrary.open(requiredSymbol: symbol);
  if (library == null) return null;
  final decode = library.lookupFunction<_DecodeNative, _DecodeDart>(symbol);
  final (data, region) = input;
  final count = region.width * region.height * 4;
  return using((arena) {
    final src = arena<ffi.Uint8>(data.length);
    final dst = arena<ffi.Uint8>(count);
    src.asTypedList(data.length).setAll(0, data);
    final rect = region.pixels;
    final ok = decode(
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
