import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 纸张与胶片纹理共用平铺和缓存。胶片只含中性颗粒，不带纸张的纤维和斑驳。
///
/// 每种亮度只生成一次并缓存，之后以平铺着色器绘制，不做任何动画；
/// 纹理本身已烘焙了很低的透明度，直接叠在纸色上即可。
class PaperTexture {
  PaperTexture._();

  static const int tileSize = 256;

  static final Map<(Brightness, bool), ui.Image> _images = {};
  static final Map<(Brightness, bool), Future<ui.Image>> _pending = {};

  /// 已生成的纹理（未生成时为 null，调用 [obtain] 触发生成）。
  static ui.Image? cached(Brightness brightness, {bool grain = false}) =>
      _images[(brightness, grain)];

  static Future<ui.Image> obtain(Brightness brightness, {bool grain = false}) {
    final key = (brightness, grain);
    final hit = _images[key];
    if (hit != null) return Future.value(hit);
    final existing = _pending[key];
    if (existing != null) return existing;
    final future = _generate(brightness, grain)
        .then((image) {
          _images[key] = image;
          return image;
        })
        .whenComplete(() {
          _pending.remove(key);
        });
    _pending[key] = future;
    return future;
  }

  static Future<ui.Image> _generate(Brightness brightness, bool grain) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final dark = brightness == Brightness.dark;
    if (grain) {
      _drawGrain(canvas, dark);
    } else {
      _drawPaper(canvas, dark);
    }
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(tileSize, tileSize);
    } finally {
      picture.dispose();
    }
  }

  static void _drawGrain(Canvas canvas, bool dark) {
    // 固定采样点，滚动和切换明暗时颗粒不闪烁。仅在背景层叠加明暗。
    final random = math.Random(1871);
    for (final shade in [
      FluxSwatches.black.withValues(alpha: dark ? .13 : .044),
      FluxSwatches.white.withValues(alpha: dark ? .038 : .13),
    ]) {
      canvas.drawPoints(
        ui.PointMode.points,
        List.generate(
          5400,
          (_) => Offset(
            random.nextDouble() * tileSize,
            random.nextDouble() * tileSize,
          ),
        ),
        Paint()
          ..color = shade
          ..strokeWidth = 1,
      );
    }
  }

  static void _drawPaper(Canvas canvas, bool dark) {
    const size = tileSize;
    final rng = math.Random(20261111);

    // 平铺无缝：跨边的元素在相邻 8 个位置各画一次
    void wrapped(void Function(Offset shift) draw) {
      for (final dx in const [-1, 0, 1]) {
        for (final dy in const [-1, 0, 1]) {
          draw(Offset(dx * size.toDouble(), dy * size.toDouble()));
        }
      }
    }

    // 1. 斑驳：几团很淡的大块明暗，让纸面不是死平
    for (var i = 0; i < 6; i++) {
      final center = Offset(rng.nextDouble() * size, rng.nextDouble() * size);
      final radius = 40 + rng.nextDouble() * 70;
      final light = rng.nextBool();
      final color = (dark ? light : !light)
          ? const Color(0xFFFFFFFF)
          : const Color(0xFF5A4630);
      final paint = Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          radius,
          [color.withValues(alpha: dark ? 0.018 : 0.03), color.withValues(alpha: 0)],
        );
      wrapped((shift) {
        canvas
          ..save()
          ..translate(center.dx + shift.dx, center.dy + shift.dy)
          ..drawCircle(Offset.zero, radius, paint)
          ..restore();
      });
    }

    // 2. 颗粒：细密的深浅点
    final darkSpecks = <Offset>[];
    final lightSpecks = <Offset>[];
    for (var i = 0; i < 2600; i++) {
      final p = Offset(rng.nextDouble() * size, rng.nextDouble() * size);
      (rng.nextDouble() < 0.6 ? darkSpecks : lightSpecks).add(p);
    }
    canvas.drawPoints(
      ui.PointMode.points,
      darkSpecks,
      Paint()
        ..color = dark
            ? const Color(0xFF000000).withValues(alpha: 0.16)
            : const Color(0xFF6B5638).withValues(alpha: 0.10)
        ..strokeWidth = 1,
    );
    canvas.drawPoints(
      ui.PointMode.points,
      lightSpecks,
      Paint()
        ..color = const Color(0xFFFFFFFF).withValues(alpha: dark ? 0.035 : 0.25)
        ..strokeWidth = 1,
    );

    // 3. 纤维：少量随机弯曲的细短线
    final fiber = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 46; i++) {
      final start = Offset(rng.nextDouble() * size, rng.nextDouble() * size);
      final angle = rng.nextDouble() * math.pi * 2;
      final length = 10 + rng.nextDouble() * 26;
      final bend = (rng.nextDouble() - 0.5) * 10;
      final end = start + Offset(math.cos(angle), math.sin(angle)) * length;
      final mid = Offset.lerp(start, end, 0.5)! +
          Offset(-math.sin(angle), math.cos(angle)) * bend;
      fiber
        ..strokeWidth = 0.4 + rng.nextDouble() * 0.6
        ..color = dark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.025 + rng.nextDouble() * 0.025)
            : const Color(0xFF7A6040).withValues(alpha: 0.05 + rng.nextDouble() * 0.05);
      wrapped((shift) {
        final path = Path()
          ..moveTo(start.dx + shift.dx, start.dy + shift.dy)
          ..quadraticBezierTo(
            mid.dx + shift.dx,
            mid.dy + shift.dy,
            end.dx + shift.dx,
            end.dy + shift.dy,
          );
        canvas.drawPath(path, fiber);
      });
    }
  }
}

/// 纸张或胶片的平铺纹理，纹理生成前只显示主题底色。
class PaperBackground extends StatefulWidget {
  const PaperBackground({super.key, required this.color, this.grain = false});

  /// 页面底色（不透明）。
  final Color color;
  final bool grain;

  @override
  State<PaperBackground> createState() => _PaperBackgroundState();
}

class _PaperBackgroundState extends State<PaperBackground> {
  ui.Image? _image;
  Brightness? _brightness;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final brightness = FluxTheme.of(context).brightness;
    if (brightness == _brightness) return;
    _brightness = brightness;
    _load(brightness);
  }

  @override
  void didUpdateWidget(PaperBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.grain != oldWidget.grain) _load(_brightness!);
  }

  void _load(Brightness brightness) {
    final grain = widget.grain;
    _image = PaperTexture.cached(brightness, grain: grain);
    if (_image == null) {
      unawaited(
        PaperTexture.obtain(brightness, grain: grain).then((image) {
          if (mounted && _brightness == brightness && widget.grain == grain) {
            setState(() => _image = image);
          }
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _PaperPainter(widget.color, _image),
      child: const SizedBox.expand(),
    );
  }
}

class _PaperPainter extends CustomPainter {
  _PaperPainter(this.color, this.image);

  final Color color;
  final ui.Image? image;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = color);
    final image = this.image;
    if (image == null) return;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ImageShader(
          image,
          TileMode.repeated,
          TileMode.repeated,
          Matrix4.identity().storage,
        ),
    );
  }

  @override
  bool shouldRepaint(_PaperPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.image != image;
}
