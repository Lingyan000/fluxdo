import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/image_region_decoder.dart';
import 'package:fluxdo/services/native/fluxdo_core_library.dart';
import 'package:image/image.dart' as img;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('长截图只取可见区域和相邻缓冲，按图像实际位置计算', () {
    final visible = ImageRegionRequest.visible(
      const ui.Rect.fromLTWH(60, -3600, 400, 8000),
      const ui.Rect.fromLTWH(60, 0, 400, 800),
    )!;
    expect(visible, const ui.Rect.fromLTRB(0, 0.45, 1, 0.55));
    final request = ImageRegionRequest.plan(
      visible,
      const ui.Size(1000, 20000),
    )!;
    expect(request.height, inInclusiveRange(3000, 3002));
    expect(request.width, 1000);
    expect(request.step, 1);
    expect(request.fraction.center.dy, closeTo(0.5, 0.0001));
    expect(ImageRegionRequest.visible(ui.Rect.zero, visible), isNull);
  });

  test('整块缓冲会导致降采样时，保留原始清晰度并缩小缓冲', () {
    final request = ImageRegionRequest.plan(
      const ui.Rect.fromLTRB(0, 0.375, 1, 0.625),
      const ui.Size(1080, 12000),
    )!;
    expect(request.step, 1);
    expect(request.width, 1080);
    expect(request.height, 3750);
    expect(request.fraction.center.dy, closeTo(0.5, 0.0001));
    expect(request.width * request.height * 4, lessThanOrEqualTo(16 << 20));
  });

  test('长图放大至屏宽后，小幅拖动仍在同一块高清图内', () {
    const visible = ui.Rect.fromLTWH(0, 0.41, 1, 0.0997);
    final request = ImageRegionRequest.plan(
      visible,
      const ui.Size(1228, 27369),
    )!;
    expect(request.step, 1);
    expect(request.width, 1228);
    expect(request.height, lessThanOrEqualTo(4096));
    expect(request.width * request.height * 4, lessThanOrEqualTo(16 << 20));
    expect(request.fraction.top, lessThan(visible.top - visible.height / 10));
    expect(
      request.fraction.bottom,
      greaterThan(visible.bottom + visible.height / 10),
    );
  });

  test('高像素区域限制纹理大小并保留图像边界', () {
    final request = ImageRegionRequest.plan(
      const ui.Rect.fromLTRB(0, 0, 0.8, 0.7),
      const ui.Size(9000, 12000),
    )!;
    expect(request.width * request.height * 4, lessThanOrEqualTo(16 << 20));
    expect(request.width, lessThanOrEqualTo(4096));
    expect(request.height, lessThanOrEqualTo(4096));
    expect(request.fraction.topLeft, ui.Offset.zero);
    expect(request.fraction.right, lessThanOrEqualTo(1));
    expect(request.fraction.bottom, lessThanOrEqualTo(1));
  });

  test('静态 WebP 先对齐裁切起点，按实际像素定位高清纹理', () async {
    final image = img.Image(width: 121, height: 401);
    for (final lossless in [false, true]) {
      final data = img.encodeWebP(image, lossless: lossless);
      final size = await imageRegionSourceSize(data);
      expect(size, const ui.Size(121, 401));
      const visible = ui.Rect.fromLTRB(0.25, 0.283, 0.53, 0.443);
      final request = ImageRegionRequest.plan(visible, size!, encoded: data)!;
      expect(request.pixels.left, 20);
      expect(request.pixels.top, 96);
      expect(request.fraction.left, 20 / 121);
      expect(request.fraction.top, 96 / 401);
      expect(request.fraction.intersect(visible), visible);
    }
  });

  final native = FluxdoCoreLibrary.open(FluxdoModule.image);
  for (final format in ['png', 'jpeg', 'webp']) {
    test('原生 $format 局部解码按像素裁切，非整块边界不会错位', () async {
      final image = img.Image(width: 120, height: 400);
      for (final px in image) {
        final value = (px.x + px.y) % 200;
        px.setRgb(value, value, value);
      }
      final bytes = switch (format) {
        'png' => img.encodePng(image),
        'webp' => img.encodeWebP(image),
        _ => img.encodeJpg(image, quality: 100),
      };
      final size = await imageRegionSourceSize(bytes);
      expect(size, const ui.Size(120, 400));
      final request = ImageRegionRequest.plan(
        const ui.Rect.fromLTRB(0.23, 0.42, 0.65, 0.52),
        size!,
        encoded: bytes,
      )!;
      final detail = (await decodeImageRegion(bytes, request))!;
      addTearDown(detail.dispose);
      expect(detail.width, request.width);
      expect(detail.height, request.height);
      final pixels = (await detail.toByteData())!;
      for (final i in [
        0,
        1,
        request.width,
        request.width * request.height - 1,
      ]) {
        final x = request.pixels.left + i % request.width;
        final y = request.pixels.top + i ~/ request.width;
        expect(
          pixels.getUint8(i * 4),
          closeTo((x + y) % 200, format == 'jpeg' ? 2 : 0),
        );
        expect(pixels.getUint8(i * 4 + 3), 255);
      }
    }, skip: native == null ? '本地未构建包含局部解码的原生核心' : false);
  }
}
