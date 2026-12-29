import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'motion.dart';
import 'progress_value.dart';

/// 圆形进度环。已知比例时从顶部顺时针绘制，未知时显示旋转的开放弧。
class FluxCircularProgress extends StatefulWidget {
  /// 已知进度为 0 到 1 的比例，未知时传 null。
  final double? value;

  /// 宿主提供的任务名称，与百分比独立。外层已经标明任务时可以省略。
  final String? semanticLabel;

  final double size;
  final double strokeWidth;
  final Color? color;
  final Color? trackColor;

  const FluxCircularProgress({
    super.key,
    this.value,
    this.semanticLabel,
    this.size = 48,
    this.strokeWidth = 4,
    this.color,
    this.trackColor,
  });

  @override
  State<FluxCircularProgress> createState() => _FluxCircularProgressState();
}

/// 以半径 20、振幅 1.6 为基准，缩放时保留波数和振幅比例。
const int _kWaveCount = 8;
const double _kAmplitudeRatio = 1.6 / 20;

/// track gap(dp,弧两端各让开的角度按此弦长换算)。
const double _kTrackGap = 4;

/// 不定态状态机常量(Material 官方 _CircularProgressIndicatorState 同款):
/// 完整周期 = 1333×2222ms,内含 2222 个弧伸缩节拍(SawTooth)与
/// 1333 圈附加旋转,两者互质错峰形成"追逐"观感。
const int _kIndeterminateCycleMs = 1333 * 2222;
const int _kPathCount = _kIndeterminateCycleMs ~/ 1333;
const int _kRotationCount = _kIndeterminateCycleMs ~/ 2222;

class _FluxCircularProgressState extends State<FluxCircularProgress>
    with TickerProviderStateMixin {
  /// 波形滚动:规格 = 1 波长/秒。wavePhase 0→1 即波形平移一个波长。
  late final AnimationController _wave;
  late final AnimationController _amplitude;

  /// 不定态弧伸缩/旋转主控制器(仅 value == null 时运转)。
  late final AnimationController _spin;

  bool get _indeterminate => widget.value == null;
  bool _reducedMotion = false;

  @override
  void initState() {
    super.initState();
    _wave = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    );
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _kIndeterminateCycleMs),
    );
    _amplitude = AnimationController(
      vsync: this,
      duration: ProgressValue.transition,
      value: ProgressValue(widget.value).amplitude,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = isReducedMotionEnabled(context);
    if (_reducedMotion) {
      _wave.stop();
      // 首帧弧长为零。取第一个伸缩周期的中点，显示完整的开放弧。
      _spin.value = .5 / _kPathCount;
      _amplitude.value = ProgressValue(widget.value).amplitude;
    } else {
      _syncTickers();
    }
  }

  void _syncTickers() {
    if (!mounted || _reducedMotion) return;
    final needsWave = _amplitude.value > 0 || _amplitude.isAnimating;
    if (needsWave && !_wave.isAnimating) {
      _wave.repeat();
    } else if (!needsWave && _wave.isAnimating) {
      _wave.stop();
    }
    if (_indeterminate && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!_indeterminate && _spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void didUpdateWidget(FluxCircularProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = ProgressValue(widget.value).amplitude;
    if (_reducedMotion) {
      _amplitude.value = target;
      return;
    }
    if (target != ProgressValue(oldWidget.value).amplitude) {
      _amplitude
          .animateTo(
            target,
            curve: target > _amplitude.value
                ? ProgressValue.expand
                : ProgressValue.collapse,
          )
          .whenComplete(_syncTickers);
    }
    _syncTickers();
  }

  @override
  void dispose() {
    _wave.dispose();
    _amplitude.dispose();
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    final progress = ProgressValue(widget.value);
    return Semantics(
      label: widget.semanticLabel,
      value: progress.semantics,
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _WavyCircularPainter(
              value: progress.fraction,
              spin: _spin,
              wave: _wave,
              amplitude: _amplitude,
              strokeWidth: widget.strokeWidth,
              color: widget.color ?? colors.progress,
              trackColor: widget.trackColor ?? colors.tonal,
            ),
          ),
        ),
      ),
    );
  }
}

/// 旋转和波形共用局部重绘，任务名称和读数由外层负责。
/// 设计依据见 docs/component-guidelines.md §性能预算。
class _WavyCircularPainter extends CustomPainter {
  _WavyCircularPainter({
    required this.value,
    required this.spin,
    required this.wave,
    required this.amplitude,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  }) : super(repaint: Listenable.merge([wave, amplitude, spin]));

  // 弧首尾的伸缩、偏移和整圈旋转使用同一时钟。
  static final Animatable<double> _strokeHeadTween = CurveTween(
    curve: const Interval(0.0, 0.5, curve: Curves.fastOutSlowIn),
  ).chain(CurveTween(curve: const SawTooth(_kPathCount)));
  static final Animatable<double> _strokeTailTween = CurveTween(
    curve: const Interval(0.5, 1.0, curve: Curves.fastOutSlowIn),
  ).chain(CurveTween(curve: const SawTooth(_kPathCount)));
  static final Animatable<double> _offsetTween = CurveTween(
    curve: const SawTooth(_kPathCount),
  );
  static final Animatable<double> _rotationTween = CurveTween(
    curve: const SawTooth(_kRotationCount),
  );

  final double? value;
  final Animation<double> spin;
  final Animation<double> wave;
  final Animation<double> amplitude;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  Paint _stroke(Color strokeColor) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = strokeWidth
    ..strokeCap = StrokeCap.round
    ..color = strokeColor;

  late final _activePaint = _stroke(color);
  late final _trackPaint = _stroke(trackColor);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    // 从外半径扣除半个线宽和最大波高，保证整个波形都在画布内。
    final half = size.shortestSide / 2;
    final radius = (half - strokeWidth / 2) / (1 + _kAmplitudeRatio);
    if (radius <= 0) return;
    final v = value;
    final double arcStart;
    final double arcSweep;
    if (v == null) {
      final head = _strokeHeadTween.evaluate(spin);
      final tail = _strokeTailTween.evaluate(spin);
      final offset = _offsetTween.evaluate(spin);
      final rotation = _rotationTween.evaluate(spin);
      arcStart =
          -math.pi / 2 +
          tail * 3 / 2 * math.pi +
          rotation * math.pi * 2 +
          offset * 0.5 * math.pi;
      arcSweep = math.max(
        head * 3 / 2 * math.pi - tail * 3 / 2 * math.pi,
        0.001,
      );
    } else {
      arcStart = -math.pi / 2;
      arcSweep = 2 * math.pi * v;
      // gap 弦长 → 圆心角;track 平滑圆,不带波浪。
      final gapAngle = (_kTrackGap + strokeWidth) / radius;
      final trackStart = arcStart + arcSweep + gapAngle;
      final trackSweep = 2 * math.pi - arcSweep - 2 * gapAngle;
      if (trackSweep > 0 && v < 1) {
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          trackStart,
          trackSweep,
          false,
          _trackPaint,
        );
      }
    }

    if (arcSweep <= 0.002) return;

    // active 波浪弧:半径按角度叠加正弦扰动逐点采样。
    // 波数固定 8(token 周长/波长 ≈8.4 取整,保证首尾相位连续);
    // wavePhase 0→1 = 波形平移一个波长(1 波长/秒规格)。
    // 波形相位锚定世界坐标(angle 本身),弧移动时波形独立爬行。
    final wavePhase = wave.value;
    final waveHeight = radius * _kAmplitudeRatio * amplitude.value;
    final path = Path();
    // 采样步长 ~1.5dp 对应的角度(深波形需要更细的步长)。
    final step = 1.5 / radius;
    var first = true;
    for (var a = 0.0; a <= arcSweep + step / 2; a += step) {
      final angle = arcStart + math.min(a, arcSweep);
      final r =
          radius +
          (waveHeight <= 0.01
              ? 0
              : waveHeight *
                    math.sin(_kWaveCount * angle - wavePhase * 2 * math.pi));
      final x = center.dx + math.cos(angle) * r;
      final y = center.dy + math.sin(angle) * r;
      if (first) {
        path.moveTo(x, y);
        first = false;
      } else {
        path.lineTo(x, y);
      }
      if (a >= arcSweep) break;
    }
    canvas.drawPath(path, _activePaint);
  }

  @override
  bool shouldRepaint(covariant _WavyCircularPainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.wave != wave ||
        oldDelegate.amplitude != amplitude ||
        oldDelegate.spin != spin ||
        oldDelegate.color != color ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
