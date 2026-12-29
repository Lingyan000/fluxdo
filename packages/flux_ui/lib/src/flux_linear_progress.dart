import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'motion.dart';
import 'progress_value.dart';

/// 线性进度条。已知比例时显示进度和底轨，未知时两段波形交替前进。
class FluxLinearProgress extends StatefulWidget {
  /// 已知进度为 0 到 1 的比例，未知时传 null。
  final double? value;

  /// 宿主提供的任务名称，与百分比独立。外层已经标明任务时可以省略。
  final String? semanticLabel;
  final Color? color;
  final Color? trackColor;
  final double minHeight;
  final BorderRadius? borderRadius;

  bool get _slim => minHeight < _kContainerHeight || borderRadius != null;

  const FluxLinearProgress({
    super.key,
    this.value,
    this.semanticLabel,
    this.color,
    this.trackColor,
    this.minHeight = _kContainerHeight,
    this.borderRadius,
  });

  @override
  State<FluxLinearProgress> createState() => _FluxLinearProgressState();
}

// 轨道与波形的几何尺寸，单位为逻辑像素。
const double _kStrokeWidth = 4;
const double _kAmplitude = 3;
const double _kContainerHeight = 10; // 3×2 + 4
const double _kTrackGap = 4;
const double _kStopSize = 4;
const double _kWavelengthDeterminate = 40;
const double _kWavelengthIndeterminate = 20;

/// 波速 = 1 波长/秒(两态同规则)。
const double _kWaveSpeedDeterminate = _kWavelengthDeterminate;
const double _kWaveSpeedIndeterminate = _kWavelengthIndeterminate;

/// 不定态双线周期与 keyframes(EmphasizedAccelerate)。
const int _kIndeterminateDurationMs = 1750;

/// 在时钟回绕时累加相位，让波形跨周期连续，不依赖实际绘制次数。
class _WaveCycle extends AnimationController {
  _WaveCycle({required super.vsync})
    : super(duration: const Duration(milliseconds: _kIndeterminateDurationMs)) {
    addListener(_trackCycle);
  }

  double _phaseBase = 0;
  bool _secondHalf = false;
  double get phase => _phaseBase + value;

  void _trackCycle() {
    if (value < .5 && _secondHalf) _phaseBase++;
    _secondHalf = value >= .5;
  }
}

class _FluxLinearProgressState extends State<FluxLinearProgress>
    with TickerProviderStateMixin {
  late final _WaveCycle _controller;
  late final AnimationController _amplitudeController;
  bool _reducedMotion = false;

  @override
  void initState() {
    super.initState();
    _controller = _WaveCycle(vsync: this);
    _amplitudeController = AnimationController(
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
      // 首帧的两段波形长度均为零，停在周期中段以保留可见的加载提示。
      _controller.value = .5;
      _amplitudeController.value = ProgressValue(widget.value).amplitude;
    } else {
      _syncTickers();
    }
  }

  void _syncTickers() {
    if (!mounted || _reducedMotion) return;
    final needsWave = widget._slim
        ? widget.value == null
        : _amplitudeController.value > 0 || _amplitudeController.isAnimating;
    if (needsWave && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!needsWave && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didUpdateWidget(FluxLinearProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = ProgressValue(widget.value).amplitude;
    if (widget._slim || oldWidget._slim) {
      _amplitudeController.value = target;
      _syncTickers();
      return;
    }
    if (target == ProgressValue(oldWidget.value).amplitude) return;
    if (_reducedMotion) {
      _amplitudeController.value = target;
      return;
    }
    // 振幅归零时父组件不一定重建，过渡结束后主动停掉滚动。
    _amplitudeController
        .animateTo(
          target,
          curve: target > _amplitudeController.value
              ? ProgressValue.expand
              : ProgressValue.collapse,
        )
        .whenComplete(_syncTickers);
    _syncTickers();
  }

  @override
  void dispose() {
    _controller.dispose();
    _amplitudeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    final color = widget.color ?? colors.progress;
    final trackColor = widget.trackColor ?? colors.tonal;
    final progress = ProgressValue(widget.value);

    return Semantics(
      label: widget.semanticLabel,
      value: progress.semantics,
      child: SizedBox(
        height: widget.minHeight,
        width: double.infinity,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: widget._slim
                ? _SlimProgressPainter(
                    value: progress.fraction,
                    cycle: _controller,
                    color: color,
                    track: trackColor,
                    radius:
                        widget.borderRadius ??
                        FluxTheme.of(
                          context,
                        ).shapes.borderRadius(widget.minHeight / 2),
                    rtl: Directionality.of(context) == TextDirection.rtl,
                  )
                : _WavyProgressPainter(
                    value: progress.fraction,
                    cycle: _controller,
                    amplitude: _amplitudeController,
                    color: color,
                    trackColor: trackColor,
                    textDirection: Directionality.of(context),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 工具栏和条目内的细轨不适合波形。已知进度时不订阅时钟。
class _SlimProgressPainter extends CustomPainter {
  _SlimProgressPainter({
    required this.value,
    required this.cycle,
    required this.color,
    required this.track,
    required this.radius,
    required this.rtl,
  }) : super(repaint: value == null ? cycle : null);

  final double? value;
  final Animation<double> cycle;
  final Color color;
  final Color track;
  final BorderRadius radius;
  final bool rtl;

  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()..color = track;
    canvas.drawRRect(radius.toRRect(Offset.zero & size), brush);
    brush.color = color;
    void segment(double start, double end) {
      if (start >= end) return;
      final rect = Rect.fromLTRB(
        size.width * (rtl ? 1 - end : start),
        0,
        size.width * (rtl ? 1 - start : end),
        size.height,
      );
      canvas.drawRRect(radius.toRRect(rect), brush);
    }

    if (value != null) {
      segment(0, value!);
    } else {
      final t = cycle.value;
      segment(_kLine1Tail.transform(t), _kLine1Head.transform(t));
      segment(_kLine2Tail.transform(t), _kLine2Head.transform(t));
    }
  }

  @override
  bool shouldRepaint(_SlimProgressPainter oldDelegate) =>
      value != oldDelegate.value ||
      cycle != oldDelegate.cycle ||
      color != oldDelegate.color ||
      track != oldDelegate.track ||
      radius != oldDelegate.radius ||
      rtl != oldDelegate.rtl;
}

/// 不定态双线的四个 keyframe 曲线(区间归一化到 0..1 周期)。
class _Keyframe {
  final double begin;
  final double end;
  const _Keyframe(this.begin, this.end);

  double transform(double t) {
    if (t <= begin) return 0;
    if (t >= end) return 1;
    return ProgressValue.collapse.transform((t - begin) / (end - begin));
  }
}

const _kLine1Head = _Keyframe(0 / 1750, 1000 / 1750);
const _kLine1Tail = _Keyframe(250 / 1750, 1250 / 1750);
const _kLine2Head = _Keyframe(650 / 1750, 1500 / 1750);
const _kLine2Tail = _Keyframe(900 / 1750, 1750 / 1750);

/// 波形变化只重绘，不重新构建或布局。见 docs/component-guidelines.md §性能预算。
class _WavyProgressPainter extends CustomPainter {
  _WavyProgressPainter({
    required this.value,
    required this.cycle,
    required this.amplitude,
    required this.color,
    required this.trackColor,
    required this.textDirection,
  }) : super(repaint: Listenable.merge([cycle, amplitude]));

  final double? value;
  final _WaveCycle cycle;
  final Animation<double> amplitude;

  final Color color;
  final Color trackColor;
  final TextDirection textDirection;

  static final Paint _activePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = _kStrokeWidth
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  static final Paint _trackPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = _kStrokeWidth
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  static final Paint _stopPaint = Paint()..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    if (textDirection == TextDirection.rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    // round cap 会在线段两端各外扩半个线宽,预留避免裁切。
    final inset = _kStrokeWidth / 2;
    final width = size.width - inset * 2;
    if (width <= 0) return;
    final centerY = size.height / 2;
    canvas.translate(inset, 0);

    _activePaint.color = color;
    _trackPaint.color = trackColor;
    _stopPaint.color = color;

    if (value != null) {
      _paintDeterminate(canvas, width, centerY);
    } else {
      _paintIndeterminate(canvas, width, centerY);
    }
  }

  void _paintDeterminate(Canvas canvas, double width, double centerY) {
    final v = value!;
    final activeEnd = width * v;

    // active 波形段:x ∈ [0, activeEnd]。
    if (activeEnd > 0) {
      _drawWavySegment(
        canvas,
        start: 0,
        end: activeEnd,
        centerY: centerY,
        wavelength: _kWavelengthDeterminate,
        speed: _kWaveSpeedDeterminate,
        amplitude: _kAmplitude * amplitude.value,
      );
    }

    // track 段:active 尾 + gap 起画;gap 在极小进度时线性压缩
    // (对照 SDK _kTrackGapRampDownThreshold 的防空洞处理)。
    final gap = activeEnd <= 0
        ? 0.0
        : _kTrackGap * math.min(1.0, v / 0.01).clamp(0.0, 1.0);
    final trackStart = math.min(activeEnd + gap, width);
    if (trackStart < width) {
      canvas.drawLine(
        Offset(trackStart, centerY),
        Offset(width, centerY),
        _trackPaint,
      );
    }

    // stop indicator:track 尾端 4dp 圆点(进度未满时)。
    if (v < 1) {
      canvas.drawCircle(Offset(width, centerY), _kStopSize / 2, _stopPaint);
    }
  }

  void _paintIndeterminate(Canvas canvas, double width, double centerY) {
    final t = cycle.value;
    // 双线各自 [tail, head] 区间画 active 波形,其余画 track。
    final segments = <(double, double)>[
      (_kLine1Tail.transform(t) * width, _kLine1Head.transform(t) * width),
      (_kLine2Tail.transform(t) * width, _kLine2Head.transform(t) * width),
    ]..removeWhere((s) => s.$2 - s.$1 < 0.01);
    segments.sort((a, b) => a.$1.compareTo(b.$1));

    // track:相邻 active 段之间(含首尾)的空隙,两侧各让 4dp gap。
    var cursor = 0.0;
    for (final (segStart, segEnd) in segments) {
      final gapEnd = segStart - _kTrackGap;
      if (gapEnd > cursor) {
        canvas.drawLine(
          Offset(cursor, centerY),
          Offset(gapEnd, centerY),
          _trackPaint,
        );
      }
      cursor = segEnd + _kTrackGap;
    }
    if (cursor < width) {
      canvas.drawLine(
        Offset(cursor, centerY),
        Offset(width, centerY),
        _trackPaint,
      );
    }

    for (final (segStart, segEnd) in segments) {
      _drawWavySegment(
        canvas,
        start: segStart,
        end: segEnd,
        centerY: centerY,
        wavelength: _kWavelengthIndeterminate,
        speed: _kWaveSpeedIndeterminate,
        amplitude: _kAmplitude * amplitude.value,
      );
    }
  }

  /// 画一段正弦波:相位 = 累计时间×速度/波长×2π,沿 -x 方向滚动。
  void _drawWavySegment(
    Canvas canvas, {
    required double start,
    required double end,
    required double centerY,
    required double wavelength,
    required double speed,
    required double amplitude,
  }) {
    if (amplitude <= 0.01) {
      canvas.drawLine(
        Offset(start, centerY),
        Offset(end, centerY),
        _activePaint,
      );
      return;
    }
    // 时间相位:phase 单位是"周期数",一个周期 1.75s。
    final timePhase =
        cycle.phase * (_kIndeterminateDurationMs / 1000) * speed / wavelength;
    final path = Path();
    // 采样步长 2dp,正弦足够平滑且成本可控。
    const step = 2.0;
    var x = start;
    var first = true;
    while (true) {
      final clampedX = math.min(x, end);
      final y =
          centerY +
          amplitude *
              math.sin(2 * math.pi * (clampedX / wavelength - timePhase));
      if (first) {
        path.moveTo(clampedX, y);
        first = false;
      } else {
        path.lineTo(clampedX, y);
      }
      if (clampedX >= end) break;
      x += step;
    }
    canvas.drawPath(path, _activePaint);
  }

  @override
  bool shouldRepaint(covariant _WavyProgressPainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.cycle != cycle ||
        oldDelegate.amplitude != amplitude ||
        oldDelegate.color != color ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.textDirection != textDirection;
  }
}
