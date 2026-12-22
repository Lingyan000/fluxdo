part of 'theme_refresh_painter.dart';

extension _SpringFireworks on _RefreshFrame {
  static const _period = 4.32;
  static const _rise = .43;
  static const _release = .27;
  static final _bursts = [
    _Burst(0, -9, -4, 23, 37),
    _Burst(.51, 16, -9, 16, 25, gold: true),
    _Burst(1.06, 8, -3, 22, 36, gold: true),
    _Burst(1.55, -17, -9, 15, 24),
    _Burst(2.16, -3, -6, 23, 39),
    _Burst(2.75, 18, -5, 14, 23, gold: true),
    _Burst(3.26, -14, -2, 19, 33, gold: true),
    _Burst(3.78, 11, -6, 18, 28),
  ];

  // 焰火用连续时间保留跨周期尾迹，第一束在松手前点燃。
  void fireworks(Size size) {
    final scale = math.min(size.width / (compact ? 60 : 76), size.height / 54);
    final progress = painter.progress;
    final seconds = progress == null
        ? _release + time.inMicroseconds / Duration.microsecondsPerSecond
        : _release - .66 * (1 - _ease((progress - .18) / .82));
    final accent = painter.accent;
    final gold = _mix(scheme.tertiary, scheme.onSurface, dark ? .26 : .12);
    final brightTip = _mix(accent, gold, dark ? .63 : .15);
    _fill.strokeCap = StrokeCap.round;
    canvas.scale(scale);
    // 为重力下坠的尾迹留出空间。
    canvas.translate(0, -4);
    for (final burst in _bursts) {
      final sinceLaunch = seconds - burst.at + _rise;
      if (sinceLaunch < 0) continue;
      final age = sinceLaunch % _period - _rise;
      if (age >= _Spark.maxLife) continue;
      final x = compact ? burst.x * .44 : burst.x;
      final color = burst.gold ? scheme.tertiary : accent;
      final tip = burst.gold ? gold : brightTip;
      if (age < 0) {
        _rocket(x, burst.y, 1 + age / _rise, color, tip);
      } else {
        canvas.save();
        canvas.translate(x, burst.y);
        _bloom(burst, age, color, tip, gold);
        canvas.restore();
      }
    }
  }

  void _rocket(double x, double y, double p, Color color, Color tip) {
    Offset point(double t) =>
        Offset(x * (.62 + .38 * t), y + (24 - y) * math.pow(1 - t, 1.75));
    final head = point(p);
    var previous = head;
    for (var i = 1; i <= 8; i++) {
      final t = math.max(0.0, p - i * .044);
      final next = point(t);
      canvas.drawLine(
        previous,
        next,
        _fill
          ..color = color.withValues(alpha: .9 * _ease(1 - i / 9))
          ..strokeWidth = 1.1,
      );
      if (t == 0) break;
      previous = next;
    }
    canvas.drawCircle(head, 1.45, _fill..color = tip);
  }

  void _bloom(_Burst burst, double time, Color color, Color tip, Color gold) {
    final core = 1 - _ease(time / .64);
    if (core > 0) {
      if (dark) {
        canvas.drawCircle(
          Offset.zero,
          5 * core,
          _fill..color = color.withValues(alpha: .16 * core),
        );
      }
      canvas.drawCircle(Offset.zero, 1.8 * core, _fill..color = tip);
    }
    final trailTime = .25 + .29 * (1 - math.exp(-3 * time));
    for (final spark in burst.sparks) {
      if (time >= spark.life) continue;
      final age = time / spark.life;
      final fade = 1 - _ease((age - .46) / .54);
      final alpha = fade * (.82 + .18 * math.sin(spark.phase + time * 18));
      final trail = spark.golden ? gold : color;
      final head = spark.position(time);
      var previous = head;
      final length = math.min(time, trailTime + .08 * spark.weight);
      // 短线由亮到暗，火星减速下坠时自然弯成尾迹。
      const segments = 5;
      for (var j = 1; j <= segments; j++) {
        final next = spark.position(time - length * j / segments);
        final strength = (segments + 1 - j) / segments;
        canvas.drawLine(
          previous,
          next,
          _fill
            ..strokeWidth = (compact ? .75 : .5) + .65 * strength
            ..color = trail.withValues(
              alpha: alpha * strength * (1 - .31 * age),
            ),
        );
        previous = next;
      }
      final radius = (.68 + .43 * spark.weight) * (1 - .32 * age);
      final light = spark.weight > .65 ? trail : tip;
      if (dark) {
        canvas.drawCircle(
          head,
          radius * 1.9,
          _fill..color = light.withValues(alpha: alpha * .18),
        );
      }
      canvas.drawCircle(
        head,
        radius,
        _fill..color = light.withValues(alpha: alpha),
      );
    }
  }
}

class _Burst {
  _Burst(this.at, this.x, this.y, double radius, int count, {this.gold = false})
    : sparks = List.generate(count, (i) => _Spark(i, count, radius));

  final double at, x, y;
  final bool gold;
  final List<_Spark> sparks;
}

/// 只在首次使用时生成轨迹参数，同一进度反复拖动得到相同画面。
class _Spark {
  _Spark(int index, int count, double radius) {
    double noise(int n) {
      final v = math.sin(102.231 * (index * 83 + n) + 5.712) * 7861.6873;
      return v - v.floor();
    }

    final angle = 2 * math.pi * (index + .82 * noise(1)) / count;
    final reach =
        radius * (index % 3 == 0 ? .40 + .32 * noise(3) : .81 + .23 * noise(3));
    dx = math.sin(angle) * reach * 1.09;
    dy = -math.cos(angle) * reach * .94;
    drag = 2.67 + 1.28 * noise(2);
    fall = 6.8 + 6.6 * noise(4);
    life = maxLife - .44 * noise(5);
    golden = noise(6) > .79;
    phase = 2 * math.pi * noise(7);
    drift = (noise(8) - .5) * 2.7;
    weight = noise(9);
  }

  static const maxLife = 1.35;
  late final double dx, dy, drag, fall, life, phase, drift, weight;
  late final bool golden;

  Offset position(double t) {
    final distance = 1 - math.exp(-drag * t);
    return Offset(dx * distance + drift * t * t, dy * distance + fall * t * t);
  }
}
