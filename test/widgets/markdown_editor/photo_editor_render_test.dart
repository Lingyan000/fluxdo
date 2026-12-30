import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:image/image.dart' as img;
import 'package:fluxdo/services/ocr/image_mask_renderer.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/correction.dart';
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

  test('自由变换用四角定义取样范围，边中点同步移动且不会折叠', () {
    const unit = PhotoQuad();
    final quad = unit
        .move(0, const Offset(.2, .15))
        .move(3, const Offset(-.12, 0));
    expect(quad.b, const Offset(.88, 0));
    expect(quad.c, const Offset(.88, 1));
    final map = quad.projection();
    for (final (i, p) in unit.corners.indexed) {
      expect((map(p.dx, p.dy) - quad.corners[i]).distance, lessThan(.00001));
    }
    expect(quad.move(0, const Offset(1, 1)), quad);
    final correction = PhotoCorrection(
      quad: quad,
      horizontal: -.5,
      vertical: .33,
      distortion: -.65,
    );
    final sample = correction.sampler();
    final mirrored = correction.flip().sampler();
    final turned = correction.rotateLeft().sampler();
    for (var x = 0; x <= 10; x++) {
      for (var y = 0; y <= 10; y++) {
        final u = x / 10, v = y / 10;
        final p = sample(u, v);
        expect(p.dx, inInclusiveRange(0, 1));
        expect(p.dy, inInclusiveRange(0, 1));
        expect(
          (mirrored(1 - u, v) - Offset(1 - p.dx, p.dy)).distance,
          lessThan(.0001),
        );
        expect(
          (turned(v, 1 - u) - Offset(p.dy, 1 - p.dx)).distance,
          lessThan(.0001),
        );
      }
    }
  });

  test('导出使用相同的透视、扭曲和自由变换取样，边角保持填满', () async {
    final pixels = img.Image(width: 200, height: 160);
    for (final p in pixels) {
      p
        ..r = p.x
        ..g = p.y
        ..b = 120;
    }
    final photo = await source(pixels);
    final correction = PhotoCorrection(
      horizontal: -.55,
      vertical: .48,
      distortion: -.7,
      quad: const PhotoQuad().move(0, const Offset(.16, .08)),
    );
    final frame = PhotoFrame(photo.size).correct(correction);
    final result = img.decodePng(
      await photo.export(PhotoDocument(frame), PhotoOutput.png),
    )!;
    final sample = correction.sampler();
    for (final (x, y) in [(0, 0), (84, 110), (199, 159), (199, 0), (0, 159)]) {
      final expected = sample((x + .5) / 200, (y + .5) / 160);
      final pixel = result.getPixel(x, y);
      expect(pixel.a, 255);
      expect(pixel.r, closeTo(200 * expected.dx, 2));
      expect(pixel.g, closeTo(160 * expected.dy, 2));
    }
  });

  test('水平翻转同步映射裁框与标注，重复翻转恢复原位置', () {
    var frame = PhotoFrame(const Size(400, 300))
        .withCrop(const Rect.fromLTWH(20, 40, 110, 180))
        .straighten(.15);
    for (var i = 0; i < 4; i++) {
      for (final f in [frame, frame.flip()]) {
        final reflected = f.flip();
        expect(reflected.flip(), f);
        expect(reflected.crop.top, f.crop.top);
        expect(reflected.crop.left, f.size.width - f.crop.right);
        const point = Offset(100, 60);
        final original = f.toFrame(point);
        final mirrored = reflected.toFrame(point);
        expect(mirrored.dx, closeTo(f.size.width - original.dx, 1e-7));
        expect(mirrored.dy, closeTo(original.dy, 1e-7));
      }
      frame = frame.rotateLeft();
    }
  });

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

  test('三种打码只替换选区，切换样式或撤销时不复用旧底图', () async {
    final input = img.Image(width: 100, height: 100);
    for (final p in input) {
      final v = (p.x + p.y).isEven ? 0 : 255;
      p
        ..r = v
        ..g = v
        ..b = v;
    }
    final photo = await source(input);
    final frame = PhotoFrame(photo.size);
    const box = Rect.fromLTWH(20, 20, 60, 60);
    final samples = <String>{};
    for (final style in PrivacyMaskStyle.values) {
      final masks = PhotoMasks(style: style, manual: const [box]);
      final doc = PhotoDocument(frame, masks: masks);
      final png = img.decodePng(await photo.export(doc, PhotoOutput.png))!;
      expect(png.getPixel(0, 0).r, 0);
      expect(png.getPixel(0, 1).r, 255);
      expect(
        (png.getPixel(49, 50).r - png.getPixel(50, 50).r).abs(),
        lessThan(255),
      );
      samples.add(
        [for (var i = 20; i < 80; i++) png.getPixel(i, 41).r].join(','),
      );
    }
    expect(samples, hasLength(3));
    final clear = img.decodePng(
      await photo.export(PhotoDocument(frame), PhotoOutput.png),
    )!;
    expect(clear.getPixel(49, 50).r, 255);
    const moved = PhotoMasks(manual: [Rect.fromLTWH(2, 4, 12, 12)]);
    final next = img.decodePng(
      await photo.export(PhotoDocument(frame, masks: moved), PhotoOutput.png),
    )!;
    expect(next.getPixel(49, 50).r, 255);
  });

  test('遮挡先于取样：不同隐私内容在滤镜、翻转、裁剪、透视和扭曲后导出一致', () async {
    const box = Rect.fromLTRB(60.4, 42.9, 119.2, 79.6);
    Future<PhotoSource> input(int red) {
      final pixels = img.Image(width: 180, height: 120, numChannels: 4);
      for (final p in pixels) {
        final inside = Rect.fromLTRB(
          60,
          42,
          120,
          80,
        ).contains(Offset(p.x.toDouble(), p.y.toDouble()));
        p
          ..r = inside ? red : 200
          ..g = inside ? 0 : 155
          ..b = inside ? 255 - red : 70
          ..a = inside ? red : 255;
      }
      return source(pixels);
    }

    final a = await input(0), b = await input(255);
    final frame = PhotoFrame(a.size)
        .rotateLeft()
        .flip()
        .straighten(.16)
        .correct(
          PhotoCorrection(
            horizontal: .3,
            vertical: -.1,
            distortion: .25,
            quad: const PhotoQuad().move(0, const Offset(.08, .03)),
          ),
        )
        .fitRatio(.8);
    final original = PhotoDocument(frame, look: const PhotoLook(blur: .3));
    expect(
      await a.export(original, PhotoOutput.png),
      isNot(equals(await b.export(original, PhotoOutput.png))),
    );
    for (final style in PrivacyMaskStyle.values) {
      final masked = original.copyWith(
        masks: PhotoMasks(
          style: style,
          detected: {box},
          manual: const [Rect.fromLTRB(104, 56, 135, 91)],
        ),
      );
      expect(
        await a.export(masked, PhotoOutput.png),
        equals(await b.export(masked, PhotoOutput.png)),
        reason: style.name,
      );
    }
  });

  test('框选与变形底图使用相同的三角形取样，裁切后选区仍覆盖内部像素', () {
    final frame = PhotoFrame(const Size(900, 600))
        .rotateLeft()
        .straighten(-.05)
        .flip()
        .correct(
          PhotoCorrection(
            horizontal: -.6,
            vertical: .18,
            distortion: -.9,
            quad: const PhotoQuad().move(4, const Offset(-.21, -.07)),
          ),
        );
    const box = Rect.fromLTRB(42, 60, 457, 365);
    final sourceRect = frame.pixelBounds(box).inflate(.0001);
    for (var i = 0; i <= 40; i++) {
      for (var j = 0; j <= 40; j++) {
        final p = box.topLeft + Offset(i * box.width / 40, j * box.height / 40);
        expect(sourceRect.contains(frame.pixelAt(p)), isTrue);
      }
    }
  });
}
