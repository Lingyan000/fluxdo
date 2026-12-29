import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'flux_motion.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'progress_value.dart';

part 'flux_spinner_geometry.g.dart';

typedef FluxSpinnerBuilder =
    Widget Function(BuildContext context, double size, {Color? color});

/// 只覆盖等待时的图案。已知进度时始终按真实数值绘制。
class FluxSpinnerTheme extends InheritedTheme {
  const FluxSpinnerTheme({super.key, this.builder, required super.child});

  final FluxSpinnerBuilder? builder;

  static FluxSpinnerBuilder? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxSpinnerTheme>()?.builder;

  @override
  bool updateShouldNotify(FluxSpinnerTheme oldWidget) =>
      builder != oldWidget.builder;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxSpinnerTheme(builder: builder, child: child);
}

/// 在七种轮廓间连续变化的加载图案。行内使用 [size] 作为可见尺寸上限。
/// 确定态由 [progress] 驱动，不定态跟随系统的减少动态效果设置。
class FluxSpinner extends StatefulWidget {
  const FluxSpinner({
    super.key,
    this.color,
    this.size = 48,
    this.progress,
    this.semanticLabel,
  }) : assert(size >= 0),
       _standard = false;

  /// 独立分页等待区域保留 48 的容器与 38 的图案基准。
  const FluxSpinner.standard({super.key, this.color, this.semanticLabel})
    : size = 48,
      progress = null,
      _standard = true;

  final Color? color;
  final double size;
  final double? progress;
  final String? semanticLabel;
  final bool _standard;

  @override
  State<FluxSpinner> createState() => _FluxSpinnerState();
}

class _FluxSpinnerState extends State<FluxSpinner>
    with SingleTickerProviderStateMixin {
  // 确定态、系统静帧和宿主自绘都不需要创建计时器。
  Ticker? _ticker;
  final _time = ValueNotifier(Duration.zero);
  Duration _start = Duration.zero;
  final _outline = _Outline();
  FluxSpinnerBuilder? _builder;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = isReducedMotionEnabled(context);
    _builder = FluxSpinnerTheme.maybeOf(context);
    _syncTicker();
  }

  @override
  void didUpdateWidget(FluxSpinner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.progress == null) != (widget.progress == null)) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    if (_reduceMotion || widget.progress != null || _builder != null) {
      _ticker?.stop();
      return;
    }
    final ticker = _ticker ??= createTicker((elapsed) {
      _time.value = _start + elapsed;
    });
    if (!ticker.isActive) {
      _start = _time.value;
      ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = ProgressValue(widget.progress);
    final builder = _builder;
    final Widget indicator;
    if (value.fraction == null && builder != null) {
      indicator = builder(context, widget.size, color: widget.color);
    } else {
      final waiting = value.fraction == null;
      final graphic = CustomPaint(
        painter: _SpinnerPainter(
          outline: _outline,
          time: waiting ? _time : null,
          progress: value.fraction,
          scale: waiting
              ? (widget._standard ? _standardScale : _tightScale)
              : _progressScale,
          color: widget.color ?? FluxTheme.of(context).colorScheme.primary,
        ),
      );
      indicator = waiting ? RepaintBoundary(child: graphic) : graphic;
    }
    return Semantics(
      label: widget.semanticLabel,
      value: value.semantics,
      child: SizedBox.square(dimension: widget.size, child: indicator),
    );
  }
}

/// 每段的起止轮廓均由一个起点和若干组三次贝塞尔控制点组成。
class _Step {
  const _Step(this.from, this.to);
  final List<double> from;
  final List<double> to;

  double at(int i, double t) => from[i] * (1 - t) + to[i] * t;
}

/// 使用同一条路径。弹簧回稳到下个步长前，持续旋转时无需重新插值。
class _Outline {
  final path = Path();
  final paint = Paint();
  _Step? _last;
  double? _progress;
  Offset center = Offset.zero;

  void update(_Step step, double t) {
    if (identical(_last, step) && t == _progress) return;
    _last = step;
    _progress = t;
    path
      ..reset()
      ..moveTo(step.at(0, t), step.at(1, t));
    for (var i = 2; i < step.from.length; i += 6) {
      path.cubicTo(
        step.at(i, t),
        step.at(i + 1, t),
        step.at(i + 2, t),
        step.at(i + 3, t),
        step.at(i + 4, t),
        step.at(i + 5, t),
      );
    }
    path.close();
    center = path.getBounds().center;
  }
}

class _SpinnerPainter extends CustomPainter {
  _SpinnerPainter({
    required this.outline,
    required this.time,
    required this.progress,
    required this.scale,
    required this.color,
  }) : super(repaint: time);

  final _Outline outline;
  final ValueNotifier<Duration>? time;
  final double? progress;
  final double scale;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double degrees;
    final value = progress;
    if (value != null) {
      outline.update(_progress, value);
      degrees = -180 * value;
    } else {
      // 两种周期使用同一个时间源。即使某一帧跨过多个轮廓，也能直接追到当前相位。
      final elapsed = time!.value.inMicroseconds;
      const step = FluxMotion.spinnerStep;
      const rotation = FluxMotion.spinnerRotation;
      final index = elapsed ~/ step.inMicroseconds;
      final t = FluxMotion.spinnerCurve.transform(
        (elapsed % step.inMicroseconds) / step.inMicroseconds,
      );
      final turn =
          (elapsed % rotation.inMicroseconds) / rotation.inMicroseconds;
      outline.update(_steps[index % _steps.length], t);
      degrees = t * 90 + ((index + 1) % 4) * 90 + turn * 360;
    }

    final factor = scale * size.shortestSide;
    canvas
      ..save()
      ..translate(size.width * .5, size.height * .5)
      ..rotate(degrees * math.pi / 180)
      ..translate(-outline.center.dx * factor, -outline.center.dy * factor)
      ..scale(factor)
      ..drawPath(outline.path, outline.paint..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_SpinnerPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.scale != scale ||
      oldDelegate.time != time ||
      oldDelegate.progress != progress;
}
