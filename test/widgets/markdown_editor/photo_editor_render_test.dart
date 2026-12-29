import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:image/image.dart' as img;
import 'package:fluxdo/widgets/markdown_editor/image_editor/document.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/geometry.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/layers.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/look.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/renderer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<PhotoSource> source(img.Image image) async {
    final result = await PhotoSource.decode(img.encodePng(image));
    addTearDown(result.dispose);
    return result;
  }

  test('四种方向及镜像、校正组合下坐标可逆，缩放中心保持稳定', () {
    final original = PhotoFrame(const Size(400, 300))
        .withCrop(const Rect.fromLTWH(20, 40, 110, 180));
    var frame = original;
    for (var n = 0; n < 4; n++) {
      for (var f in [
        frame,
        frame.flip(),
        frame.straighten(.14),
        frame.flip().straighten(-.33),
      ]) {
        for (final p in [
          Offset.zero,
          const Offset(100, 80),
          const Offset(400, 300),
        ]) {
          expect((f.toSource(f.toFrame(p)) - p).distance, lessThan(.00001));
        }
        final layer = PhotoLayer.place(
          f,
          PhotoLabel(
            text: '标注',
            color: FluxSwatches.white,
            fontSize: 24,
            maxWidth: 90,
          ),
          f.crop.center,
        );
        const delta = Offset(9, 4);
        expect(
          (f.toFrame(layer.source(delta)) - f.crop.center - delta).distance,
          lessThan(.00001),
        );
        expect(
          (layer.local(layer.source(delta)) - delta).distance,
          lessThan(.00001),
        );
        expect(f.flip().flip(), f);
      }
      frame = frame.rotateLeft();
    }
    expect(frame, original);
    final v = PhotoViewport(bounds: original.bounds, box: const Size(800, 600));
    const point = Offset(300, 130);
    expect(v.zoomAt(point, 2).frame(point), v.frame(point));
    expect(v.zoomAt(point, 20).zoom, 12);
    expect(v.zoomAt(point, .4).pan, Offset.zero);
  });

  test('裁剪的四条边和四个角不越界，固定比例在横竖屏均成立', () {
    for (final size in [
      const Size(480, 300),
      const Size(80, 300),
      const Size(1, 2),
    ]) {
      final original = PhotoFrame(size);
      for (final ratio in [1.0, 4 / 3, 9 / 16]) {
        final frame = original.fitRatio(ratio);
        for (final x in [-1.0, 0.0, 1.0]) {
          for (final y in [-1.0, 0.0, 1.0]) {
            for (final d in [
              const Offset(13, -67),
              const Offset(-1000, 1000),
              Offset.zero,
            ]) {
              final next = frame.resize(
                Alignment(x, y),
                d,
                minExtent: math.min(frame.crop.shortestSide, 24),
                ratio: ratio,
              );
              expect(next.crop.left, greaterThanOrEqualTo(0));
              expect(next.crop.top, greaterThanOrEqualTo(0));
              expect(next.crop.right, lessThanOrEqualTo(size.width + 1e-6));
              expect(next.crop.bottom, lessThanOrEqualTo(size.height + 1e-6));
              expect(next.crop.width / next.crop.height, closeTo(ratio, 1e-6));
            }
          }
        }
      }
    }
  });

  test('连续调节合为一次撤销，取消预览不破坏重做分支', () {
    final h = PhotoHistory(const Size(100, 90));
    addTearDown(h.dispose);
    h.begin();
    for (int i = 0; i < 80; i++) {
      h.preview(h.current.copyWith(look: PhotoLook(blur: i / 80)));
    }
    h.finish();
    expect(h.modified, isTrue);
    h.undo();
    expect(h.current, h.initial);
    expect(h.canUndo, isFalse);
    h.begin();
    h.preview(h.current.copyWith(frame: h.current.frame.flip()));
    h.finish(cancel: true);
    expect(h.modified, isFalse);
    h.redo();
    expect(h.current.look.blur, 79 / 80);
    h.undo();
    h.commit(h.current.copyWith(frame: h.initial.frame.rotateLeft()));
    expect(h.canRedo, isFalse);
  });

  test('旋转裁框时图片和独立笔迹同步，PNG 保留透明通道', () async {
    final input = img.Image(width: 80, height: 64, numChannels: 4);
    for (var x = 10; x < 30; x++) {
      for (var y = 8; y < 24; y++) {
        input.setPixelRgba(x, y, 20, 45, 217, 255);
      }
    }
    final photo = await source(input);
    final frame = PhotoFrame(photo.size)
        .withCrop(const Rect.fromLTWH(4, 4, 60, 40));
    final ink = StrokeDraft(
      tool: MarkTool.rectangle,
      start: const Offset(40, 10),
      width: 2,
      color: FluxSwatches.red,
      fill: true,
    )..extend(const Offset(56, 24));
    final layer = ink.finish(frame)!;
    final document = PhotoDocument(frame).add(layer);
    for (final next in [
      frame,
      frame.flip(),
      frame.rotateLeft(),
      frame.rotateLeft().flip(),
    ]) {
      final doc = document.copyWith(frame: next);
      final png = img.decodePng(await photo.export(doc, PhotoOutput.png))!;
      expect(png.width, next.crop.width);
      expect(png.height, next.crop.height);
      img.Pixel at(Offset p) {
        final local = next.toFrame(p) - next.crop.topLeft;
        return png.getPixel(local.dx.floor(), local.dy.floor());
      }

      expect(at(const Offset(15, 14)).b, 217);
      expect(
        at(const Offset(46, 14)).r,
        FluxSwatches.red.toARGB32() >> 16 & 255,
      );
      expect(at(const Offset(35, 34)).a, 0);
      expect(doc.hit(next.toFrame(const Offset(46, 14)), 0), 0);
    }
  });

  test('JPEG 以白底合成，长边不超过 1920，短边不被拉伸', () async {
    final photo = await source(
      img.Image(width: 2560, height: 128, numChannels: 4),
    );
    final jpg = img.decodeJpg(
      await photo.export(
        PhotoDocument(PhotoFrame(photo.size)),
        PhotoOutput.jpg,
      ),
    )!;
    expect((jpg.width, jpg.height), (1920, 96));
    expect(jpg.getPixel(100, 50).r, greaterThan(250));
  });

  test('滤镜和调色叠加只影响照片，标记仍保留指定颜色', () async {
    final input = img.Image(width: 50, height: 50);
    img.fill(input, color: img.ColorRgb8(200, 50, 0));
    final photo = await source(input);
    final frame = PhotoFrame(photo.size);
    final dot = StrokeDraft(
      tool: MarkTool.free,
      start: const Offset(25, 25),
      width: 10,
      color: FluxSwatches.red,
      fill: false,
    );
    final doc = PhotoDocument(
      frame,
      look: const PhotoLook(filter: PhotoFilter.mono)
          .adjust(PhotoTune.contrast, .4),
    ).add(dot.finish(frame)!);
    final image = img.decodePng(await photo.export(doc, PhotoOutput.png))!;
    final corner = image.getPixel(2, 2);
    expect(corner.r, corner.b);
    final center = image.getPixel(25, 25);
    expect(center.r, greaterThan(center.g));
  });

  test('马赛克和模糊只作用于选定区域，输出不包含选框和控制点', () async {
    final input = img.Image(width: 100, height: 100);
    for (var y = 0; y < 100; y++) {
      for (var x = 0; x < 100; x++) {
        final v = (x + y).isEven ? 0 : 255;
        input.setPixelRgb(x, y, v, v, v);
      }
    }
    final photo = await source(input);
    final frame = PhotoFrame(photo.size);
    for (final tool in [MarkTool.pixelate, MarkTool.blur]) {
      final mark = StrokeDraft(
        tool: tool,
        start: const Offset(20, 20),
        width: 5,
        color: FluxSwatches.red,
        fill: false,
      )..extend(const Offset(80, 80));
      final doc = PhotoDocument(frame).add(mark.finish(frame)!);
      final png = img.decodePng(await photo.export(doc, PhotoOutput.png))!;
      expect(png.getPixel(0, 0).r, 0);
      expect(png.getPixel(0, 1).r, 255);
      expect(
        (png.getPixel(49, 50).r - png.getPixel(50, 50).r).abs(),
        lessThan(255),
      );
    }
  });
}
