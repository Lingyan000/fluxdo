import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../app_colors.dart';
import '../theme_scene.dart';

part 'daily.dart';
part 'festival_food.dart';
part 'festival_sky.dart';
part 'spring_fireworks.dart';

/// 同一场景在首页使用横幅，在普通刷新圆片里收拢构图。
/// 只有等待刷新时由时钟驱动重绘，拖动和收起不额外启动动画。
class ThemeRefreshPainter extends CustomPainter {
  ThemeRefreshPainter({
    required this.scene,
    required this.clock,
    required this.progress,
    required this.elapsed,
    required this.scheme,
    required this.colors,
    required this.accent,
  }) : super(repaint: clock);

  final ThemeScene scene;
  final AnimationController clock;

  /// 松手等待和停留在最后一帧时为 null，其他时候跟随手势。
  final double? progress;

  /// 暂停前已播放的时间。
  final Duration elapsed;
  final FluxPalette scheme;
  final AppColors colors;
  final Color accent;

  final _fill = Paint();
  final _pen = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || progress == 0) return;
    // 拉满与循环首帧共用进度。使用累计时间，避免被行内加载环的周期截断。
    final time = progress == null
        ? elapsed + (clock.lastElapsedDuration ?? Duration.zero)
        : Duration.zero;
    final frame = _RefreshFrame(canvas, this, size.width <= size.height, time);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(size.width / 2, size.height / 2);
    frame.draw(size);
    canvas.restore();
  }

  @override
  bool shouldRepaint(ThemeRefreshPainter old) =>
      scene != old.scene ||
      progress != old.progress ||
      elapsed != old.elapsed ||
      clock != old.clock ||
      scheme != old.scheme ||
      colors != old.colors ||
      accent != old.accent;
}

const _tau = 2 * math.pi;
double _clamp(double x) => x.clamp(0.0, 1.0);
double _ease(double x) {
  final t = _clamp(x);
  return t * t * (3 - 2 * t);
}

Color _mix(Color a, Color b, double t) => Color.lerp(a, b, _clamp(t))!;
Color _alpha(Color color, double opacity) =>
    color.withValues(alpha: _clamp(opacity));

/// 以图案中心为原点。画笔归 painter 持有，当前帧只借用画布。
class _RefreshFrame {
  _RefreshFrame(this.canvas, this.painter, this.compact, this.time);

  final Canvas canvas;
  final ThemeRefreshPainter painter;
  final bool compact;
  final Duration time;
  FluxPalette get scheme => painter.scheme;
  bool get dark => scheme.brightness == Brightness.dark;
  Color get ink => compact ? scheme.onPrimaryContainer : scheme.primary;
  Color get paper =>
      compact ? scheme.primaryContainer : scheme.surfaceContainerLow;
  Paint get _fill => painter._fill;
  Paint get _pen => painter._pen;
  late final double pull = _ease(painter.progress ?? 1);
  late final double phase;

  void draw(Size size) {
    void animate(int millis, void Function() paint) {
      final period = millis * Duration.microsecondsPerMillisecond;
      phase = time.inMicroseconds % period / period;
      // 横幅按 80×52 构图，圆片中的图案占 38×38，缩小时保持留白。
      final scale = compact
          ? size.shortestSide / 38
          : math.min(size.width / 80, size.height / 52);
      canvas.scale(scale);
      if (painter.scene == ThemeScene.galaxy) {
        if (compact) canvas.scale(.731);
        canvas.translate(0, 5 * (1 - pull));
        canvas.scale(.74 + .26 * pull);
      } else {
        canvas.scale((compact ? .73 : 1.0) * (.67 + .33 * pull));
        canvas.translate(0, 7 * (1 - pull));
      }
      paint();
    }

    switch (painter.scene) {
      case ThemeScene.spring:
        fireworks(size);
      case ThemeScene.galaxy:
        animate(2540, meteor);
      case ThemeScene.cumulus:
        animate(3200, cumulus);
      case ThemeScene.winter:
        animate(2410, winter);
      case ThemeScene.lantern:
        animate(2680, lantern);
      case ThemeScene.dragonboat:
        animate(2450, dragonBoat);
      case ThemeScene.qixi:
        animate(2910, qixi);
      case ThemeScene.midautumn:
        animate(3230, midAutumn);
      case ThemeScene.chongyang:
        animate(2900, chongyang);
      case ThemeScene.laba:
        animate(2610, laba);
    }
  }

  // 插画物件的明暗配色与场景绑定，背景、线条和强调色跟随应用主题。
  Color tone(int light, int night) => Color(dark ? night : light);

  double wave([double offset = 0, double n = 1]) =>
      math.sin(_tau * (n * phase + offset));
  double beat([double offset = 0, double n = 1]) => .5 + .5 * wave(offset, n);

  double noise(int i) {
    final r = math.sin(13.782 * (i + 25)) * 78831.791;
    return r - r.floor();
  }

  Paint brush(Color color, [double a = 1]) => _fill
    ..shader = null
    ..color = _alpha(color, a);

  Paint nib(Color color, double w, double a) => _pen
    ..shader = null
    ..color = _alpha(color, a)
    ..strokeWidth = w;

  void at(
    double x,
    double y,
    void Function() paint, {
    double angle = 0,
    double scale = 1,
    double sy = 1,
  }) {
    canvas.save();
    canvas.translate(x, y);
    if (angle != 0) canvas.rotate(angle);
    if (scale != 1 || sy != 1) canvas.scale(scale, scale * sy);
    paint();
    canvas.restore();
  }

  void dot(double x, double y, double r, Color color, [double a = 1]) =>
      canvas.drawCircle(Offset(x, y), r, brush(color, a));

  void oval(
    double x,
    double y,
    double w,
    double h,
    Color col, [
    double a = 1,
  ]) => canvas.drawOval(
    Rect.fromCenter(center: Offset(x, y), width: 2 * w, height: 2 * h),
    brush(col, a),
  );

  void line(
    double x,
    double y,
    double x1,
    double y1,
    Color col,
    double w, [
    double a = 1,
  ]) => canvas.drawLine(Offset(x, y), Offset(x1, y1), nib(col, w, a));

  void stroke(Path d, Color color, double w, [double a = 1]) =>
      canvas.drawPath(d, nib(color, w, a));
  void fill(Path d, Color color, [double a = 1]) =>
      canvas.drawPath(d, brush(color, a));

  void gradient(
    Path d,
    Offset a,
    Offset b,
    List<Color> colors, [
    List<double>? stops,
  ]) => canvas.drawPath(
    d,
    _fill
      ..color = FluxSwatches.white
      ..shader = ui.Gradient.linear(
        a,
        b,
        colors,
        stops ??
            [for (var i = 0; i < colors.length; i++) i / (colors.length - 1)],
      ),
  );

  void wash(Path d, double top, double bottom, List<Color> colors) =>
      gradient(d, Offset(0, top), Offset(0, bottom), colors);

  void halo(double x, double y, double rx, double ry, Color col, double alpha) {
    at(x, y, () {
      canvas.drawCircle(
        Offset.zero,
        rx,
        _fill
          ..color = FluxSwatches.white
          ..shader = ui.Gradient.radial(
            Offset.zero,
            rx,
            [_alpha(col, alpha), _alpha(col, alpha * .52), _alpha(col, 0)],
            const [0, .44, 1],
          ),
      );
    }, sy: ry / rx);
  }

  void section(
    ui.PathMetric metric,
    double start,
    double end,
    Color col,
    double w,
    double opacity,
  ) {
    if (end <= start || end <= 0 || start >= 1) return;
    stroke(
      metric.extractPath(
        _clamp(start) * metric.length,
        _clamp(end) * metric.length,
      ),
      col,
      w,
      opacity,
    );
  }

  static final _star = Path()
    ..moveTo(0, -1)
    ..cubicTo(.14, -.2, .18, -.15, .84, 0)
    ..cubicTo(.18, .13, .14, .2, 0, 1)
    ..cubicTo(-.14, .2, -.18, .13, -.84, 0)
    ..cubicTo(-.18, -.15, -.14, -.2, 0, -1);

  void star(double x, double y, double r, Color color, [double a = 1]) {
    at(x, y, () => fill(_star, color, a), scale: r);
  }
}
