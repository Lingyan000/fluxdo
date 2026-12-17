import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:image/image.dart' as img;

/// 隐私打码渲染样式。
enum PrivacyMaskStyle { mosaic, blur, solid }

/// 纹理只依赖选区几何和选区外的底色。预览与导出共享相同的生成参数。
typedef PrivacyMaskPattern = ({
  Rect bounds,
  PrivacyMaskStyle style,
  (int, int, int) background,
});

typedef PrivacyMaskTexture = ({Uint8List rgba, int width, int height});

/// 预览只保留稀疏的原图采样点。不能做均值缩图，否则框内的像素会混入外侧底色。
final class PrivacyMaskSampler {
  PrivacyMaskSampler._(img.Image source, {bool preview = false})
    : _width = source.width,
      _height = source.height,
      _step = math.sqrt(source.width * source.height / 1000000).ceil() {
    // 导出时直接取原图同一格点，不再制作副本。
    _stride = preview ? _step : 1;
    if (_stride == 1) {
      _samples = source;
      return;
    }
    _samples = img.Image(
      width: (_width + _step - 1) ~/ _step,
      height: (_height + _step - 1) ~/ _step,
      numChannels: 4,
    );
    for (final p in _samples) {
      p.set(source.getPixel(p.x * _step, p.y * _step));
    }
  }

  final int _width;
  final int _height;
  final int _step;
  late final int _stride;
  late final img.Image _samples;

  static Future<PrivacyMaskSampler> prepare(Uint8List bytes) => Isolate.run(
    () => PrivacyMaskSampler._(
      ImageMaskRenderer._decodeUint8(bytes),
      preview: true,
    ),
  );

  List<PrivacyMaskPattern> patterns(List<Rect> rects, PrivacyMaskStyle style) {
    if (style == PrivacyMaskStyle.solid) return const [];
    final boxes = ImageMaskRenderer._clipRects(rects, _width, _height);
    return [
      for (final box in boxes)
        (bounds: box, style: style, background: _background(box, boxes)),
    ];
  }

  (int, int, int) _background(Rect box, List<Rect> boxes) {
    final surroundings = box.inflate((_step + 2).toDouble());
    final nearby = boxes.where(surroundings.overlaps).toList();
    final colors = <(int, int, int)>[];
    void sample(int x, int y) {
      if (x < 0 || x >= _width || y < 0 || y >= _height) return;
      x -= x % _step;
      y -= y % _step;
      // 相邻、嵌套、重叠的其他选区也不能参与取色。
      for (final other in nearby) {
        if (x >= other.left &&
            x < other.right &&
            y >= other.top &&
            y < other.bottom) {
          return;
        }
      }
      final p = _samples.getPixel(x ~/ _stride, y ~/ _stride);
      if (p.a == 255) colors.add((p.r.toInt(), p.g.toInt(), p.b.toInt()));
    }

    final x = box.left.toInt(), y = box.top.toInt();
    final right = box.right.toInt(), bottom = box.bottom.toInt();
    for (var i = 0; i < 8; i++) {
      final px = x + (right - x) * (2 * i + 1) ~/ 16;
      final py = y + (bottom - y) * (2 * i + 1) ~/ 16;
      sample(px, y - 2);
      sample(px, bottom + _step);
      sample(x - 2, py);
      sample(right + _step, py);
    }
    if (colors.isEmpty) return (255, 255, 255);
    // 取亮度居中的实际颜色，降低邻近文字、表格线对底色的干扰。
    int luma((int, int, int) c) => c.$1 + 2 * c.$2 + c.$3;
    colors.sort((a, b) => luma(a).compareTo(luma(b)));
    return colors[colors.length ~/ 2];
  }
}

/// 在后台 isolate 合成不透明的仿真马赛克、仿真模糊或纯色遮挡。
abstract final class ImageMaskRenderer {
  static Rect pixelBounds(Rect rect) => Rect.fromLTRB(
    rect.left.floorToDouble(),
    rect.top.floorToDouble(),
    rect.right.ceilToDouble(),
    rect.bottom.ceilToDouble(),
  );

  static List<Rect> _clipRects(List<Rect> rects, int width, int height) {
    final frame = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    return [
      for (final rect in rects)
        if (!rect.isEmpty && rect.overlaps(frame))
          pixelBounds(rect.intersect(frame)),
    ];
  }

  static Future<List<PrivacyMaskTexture>> buildTextures(
    List<PrivacyMaskPattern> patterns,
  ) => Isolate.run(
    () => [for (final pattern in patterns) _textureBytes(_texture(pattern))],
  );

  static PrivacyMaskTexture _textureBytes(img.Image texture) => (
    rgba: texture.toUint8List(),
    width: texture.width,
    height: texture.height,
  );

  static Future<Uint8List> render({
    required Uint8List imageBytes,
    required List<Rect> rects,
    required PrivacyMaskStyle style,
    bool encodePng = true,
    int jpegQuality = 92,
  }) async {
    if (rects.isEmpty) return imageBytes;
    return Isolate.run(() {
      final image = _decodeUint8(imageBytes);
      if (style == PrivacyMaskStyle.solid) {
        for (final box in _clipRects(rects, image.width, image.height)) {
          _applySolid(
            image,
            box.left.toInt(),
            box.top.toInt(),
            box.width.toInt(),
            box.height.toInt(),
          );
        }
      } else {
        final patterns = PrivacyMaskSampler._(image).patterns(rects, style);
        for (final pattern in patterns) {
          _paintTexture(image, pattern);
        }
      }
      return encodePng
          ? img.encodePng(image)
          : img.encodeJpg(image, quality: jpegQuality);
    });
  }

  static img.Image _decodeUint8(Uint8List bytes) {
    final image = img.decodeImage(bytes);
    if (image == null) throw const FormatException('无法解码打码图片');
    if (image.format != img.Format.uint8 ||
        image.hasPalette ||
        image.numChannels < 3) {
      return image.convert(
        format: img.Format.uint8,
        numChannels: image.hasAlpha || image.hasPalette ? 4 : 3,
      );
    }
    return image;
  }

  static void _paintTexture(img.Image image, PrivacyMaskPattern pattern) {
    final box = pattern.bounds;
    final x = box.left.toInt(), y = box.top.toInt();
    final w = box.width.toInt(), h = box.height.toInt();
    final texture = _texture(pattern);
    if (pattern.style == PrivacyMaskStyle.mosaic) {
      for (final tile in texture) {
        final x1 = (tile.x * w / texture.width).round();
        final y1 = (tile.y * h / texture.height).round();
        final x2 = ((tile.x + 1) * w / texture.width).round();
        final y2 = ((tile.y + 1) * h / texture.height).round();
        img.fillRect(
          image,
          x1: x + x1,
          y1: y + y1,
          x2: x + x2 - 1,
          y2: y + y2 - 1,
          color: tile,
          alphaBlend: false,
        );
      }
      return;
    }
    final scaled = texture.width == w && texture.height == h
        ? texture
        : img.copyResize(
            texture,
            width: w,
            height: h,
            interpolation: img.Interpolation.linear,
          );
    for (final p in scaled) {
      image.setPixelRgba(x + p.x, y + p.y, p.r, p.g, p.b, 255);
    }
  }

  static img.Image _texture(PrivacyMaskPattern pattern) {
    final box = pattern.bounds;
    final x = box.left.toInt(), y = box.top.toInt();
    final w = box.width.toInt(), h = box.height.toInt();
    final (r, g, b) = pattern.background;
    final dark = r + 2 * g + b < 510;
    final mosaic = pattern.style == PrivacyMaskStyle.mosaic;
    // 图片内容独立于应用主题。浅底叠深色，深底叠浅色，青绿色底保留同色调。
    final teal = g - r > 6 && b >= r && g >= b;
    final (fr, fg, fb) = switch ((mosaic, teal)) {
      (true, true) => dark ? (182, 239, 228) : (17, 67, 69),
      (true, false) => dark ? (223, 230, 240) : (30, 37, 45),
      (false, true) => dark ? (179, 241, 228) : (13, 71, 72),
      (false, false) => dark ? (222, 230, 244) : (29, 39, 52),
    };

    void shade(img.Pixel p, double k) {
      p.setRgba(
        (r * (1 - k) + fr * k).round(),
        (g * (1 - k) + fg * k).round(),
        (b * (1 - k) + fb * k).round(),
        255,
      );
    }

    // 种子只跟随原图上的选区，切换样式、撤销和缩放都不会改变纹理。
    if (mosaic) {
      final random = math.Random(377 + 31 * x + 19 * y + w * 7 + h * 11);
      final rows = math.min(h, h > 175 ? 13 : (h > 85 ? 5 : 4));
      final cols = math.min(w, (w * rows / h).round().clamp(1, 100));
      final grid = img.Image(width: cols, height: rows, numChannels: 4);
      const shades = [.04, .09, .145, .20, .265, .335, .42, .51];
      for (final tile in grid) {
        final edge = rows < 10 && (tile.y == 0 || tile.y == rows - 1);
        shade(
          tile,
          shades[random.nextInt(shades.length)] *
              (edge ? .57 : 1.0) *
              (dark ? .94 : 1.0),
        );
      }
      return grid;
    }

    // 大框只模糊有限分辨率的独立纹理，避免对整张原图做卷积。
    final random = math.Random(821 + x * 151 + y * 53 + w * 47 + h * 997);
    final square = w / h < 1.6;
    final height = math.min(h, 64);
    final width = (w * height / h).round().clamp(1, 384);
    final layer = _blurLayer(random, width, height, square);
    double ease(double v) {
      final t = v.clamp(0.0, 1.0);
      return t * t * (3 - 2 * t);
    }

    final strength =
        (square ? .92 : (h > 85 ? 1.02 : .78)) * (dark ? .93 : 1.0);
    final texture = img.Image(width: width, height: height, numChannels: 4);
    for (final p in texture) {
      final dx = math.min(p.x, width - 1 - p.x);
      final dy = math.min(p.y, height - 1 - p.y);
      // 柔化边缘也只过渡到不透明的底色，不能混入原图。
      final edge =
          ease(dx / (height * (square ? .125 : .27))) *
          ease(dy / (height * (square ? .125 : .25)));
      shade(p, layer.getPixel(p.x, p.y).r / 255 * edge * strength);
    }
    return texture;
  }

  static img.Image _blurLayer(math.Random random, int w, int h, bool square) {
    final layer = img.Image(width: w, height: h);
    void mark(double x, double y, double width, double height, double weight) {
      final level = (weight * 255).round();
      img.fillRect(
        layer,
        x1: x.round(),
        y1: y.round(),
        x2: (x + width).round(),
        y2: (y + height).round(),
        color: img.ColorRgb8(level, level, level),
      );
    }

    if (square) {
      // 近方形选区生成随机斑块。
      mark(0, 0, w.toDouble(), h.toDouble(), .26);
      for (int i = 0; i < 88; i++) {
        mark(
          (random.nextDouble() - .08) * w,
          (random.nextDouble() - .08) * h,
          w * (.08 + .24 * random.nextDouble()),
          h * (.07 + .23 * random.nextDouble()),
          .08 + .7 * random.nextDouble(),
        );
      }
    } else {
      // 文字行用不等宽的短条形成明暗起伏。
      final inset = h * .06;
      mark(inset, h * .29, w - 2 * inset, h * .42, .105);
      double x = inset;
      while (x < w - inset) {
        final dx = h * (.09 + .23 * random.nextDouble());
        final dy = h * (.38 + .30 * random.nextDouble());
        final cy = h * (.425 + .15 * random.nextDouble());
        mark(x, cy - dy / 2, dx, dy, .21 + random.nextDouble() * .56);
        if (random.nextBool()) {
          mark(
            x + dx * .18,
            cy - h * .29,
            dx * .48,
            .58 * h,
            .34 + .49 * random.nextDouble(),
          );
        }
        x += dx + h * (.02 + .145 * random.nextDouble());
      }
    }
    return img.gaussianBlur(layer, radius: (h * (square ? .17 : .255)).round());
  }

  static void _applySolid(img.Image image, int x1, int y1, int w, int h) {
    // 采样紧邻外框周围像素的平均亮度，浅底用深墨灰、深底用柔和浅灰，保证清晰美观。
    final luma = _sampleBorderLuminance(image, x1, y1, w, h);
    final color = luma > 110
        ? img.ColorRgb8(30, 32, 38)
        : img.ColorRgb8(216, 220, 228);
    // 直角整块写入，四角也必须完全替换原图的颜色和透明度。
    img.fillRect(
      image,
      x1: x1,
      y1: y1,
      x2: x1 + w - 1,
      y2: y1 + h - 1,
      color: color,
      alphaBlend: false,
    );
  }

  static double _sampleBorderLuminance(
    img.Image image,
    int x1,
    int y1,
    int w,
    int h,
  ) {
    var sum = 0.0;
    var count = 0;
    void sample(int x, int y) {
      if (x < 0 || y < 0 || x >= image.width || y >= image.height) return;
      final p = image.getPixel(x, y);
      sum += 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
      count++;
    }

    final stepX = math.max(1, w ~/ 16);
    for (var x = x1; x < x1 + w; x += stepX) {
      sample(x, y1 - 2);
      sample(x, y1 + h + 1);
    }
    final stepY = math.max(1, h ~/ 8);
    for (var y = y1; y < y1 + h; y += stepY) {
      sample(x1 - 2, y);
      sample(x1 + w + 1, y);
    }
    return count > 0 ? sum / count : 200;
  }
}
