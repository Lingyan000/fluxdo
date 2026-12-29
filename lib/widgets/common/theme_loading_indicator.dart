part of 'theme_decor.dart';

/// 页面、刷新和行内加载共用动画开关。场景插画只用于下拉刷新。
class ThemeLoadingIndicator extends StatefulWidget {
  const ThemeLoadingIndicator({
    super.key,
    required this.scene,
    required this.size,
    this.color,
    this.pullProgress,
  }) : _illustrated = false;

  const ThemeLoadingIndicator._refresh({
    required ThemeScene this.scene,
    required this.size,
    required this.color,
    required this.pullProgress,
  }) : _illustrated = true;

  final bool _illustrated;

  /// 无插画场景时由刻度风格接管。
  final ThemeScene? scene;
  final double size;
  final Color? color;

  /// 有值时跟随手势或收起位移，等待时为 null。
  final double? pullProgress;

  @override
  State<ThemeLoadingIndicator> createState() => _ThemeLoadingIndicatorState();
}

class _ThemeLoadingIndicatorState extends State<ThemeLoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1360),
  );
  bool _motionEnabled = false;
  bool _settling = false;
  Duration _elapsed = Duration.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionEnabled =
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.reduceMotionOf(context) &&
        TickerMode.valuesOf(context).enabled;
    _syncMotion();
  }

  @override
  void didUpdateWidget(ThemeLoadingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final progress = widget.pullProgress;
    final previous = oldWidget.pullProgress;
    final changed =
        widget._illustrated != oldWidget._illustrated ||
        (widget._illustrated && widget.scene != oldWidget.scene);
    if (changed) {
      _settling = false;
      _elapsed = Duration.zero;
      _turn.reset();
    } else if (widget._illustrated) {
      // 收起时保留最后一帧，避免倒放。再次下拉才交还给手势。
      if (previous == null && progress != null) {
        _settling = true;
      } else if (previous != null &&
          (progress == null || progress > previous)) {
        _settling = false;
        _elapsed = Duration.zero;
      }
    }
    if (changed || (progress == null) != (previous == null)) {
      _syncMotion();
    }
  }

  void _syncMotion() {
    if (!_motionEnabled || widget.pullProgress != null) {
      // stop 会清空 lastElapsedDuration。隐藏或切换减弱动态时保留播放位置。
      if (widget._illustrated && _turn.isAnimating) {
        _elapsed += _turn.lastElapsedDuration ?? Duration.zero;
      }
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    final painter = widget._illustrated
        ? ThemeRefreshPainter(
            scene: widget.scene!,
            clock: _turn,
            progress: _settling && widget.pullProgress != 0
                ? null
                : widget.pullProgress,
            elapsed: _elapsed,
            scheme: scheme,
            colors: context.appColors,
            accent: widget.color ?? context.emphasis.accent,
          )
        : _LoadingArc(
            _turn,
            widget.scene,
            widget.color ??
                Color.lerp(context.emphasis.accent, scheme.onSurface, .2)!,
            widget.pullProgress ?? 1,
          );
    return RepaintBoundary(
      child: CustomPaint(size: Size.square(widget.size), painter: painter),
    );
  }
}

class _LoadingArc extends CustomPainter {
  _LoadingArc(this.turn, this.scene, this.color, this.progress)
    : super(repaint: turn);

  final Animation<double> turn;
  final ThemeScene? scene;
  final Color color;
  final double progress;

  static const _curve = Cubic(.34, .25, .66, .75);
  // 让两个圆形端帽都远离渐变在零度处的接缝。
  static const _start = math.pi * .3;
  static const _sweep = math.pi * 1.4;
  static const _end = _start + _sweep;
  static const _ring = Rect.fromLTRB(-11, -11, 11, 11);

  // 绘制时只旋转画布，渐变、轨道和端点的画笔跨帧复用。
  late final _track = Paint()
    ..style = PaintingStyle.stroke
    ..color = color.withValues(alpha: color.a * .17)
    ..strokeWidth = 2.25;
  late final _arc = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..shader = SweepGradient(
      startAngle: _start,
      endAngle: _end,
      colors: [
        for (final opacity in [.04, .15, .36, .64, 1])
          color.withValues(alpha: color.a * opacity),
      ],
    ).createShader(_ring);
  late final _tip = Paint()..color = color;
  late final _spark = Paint()..color = color.withValues(alpha: color.a * .52);

  // 刻度位置固定，亮点连续扫过。缩小时减少刻度，避免糊成一整块。
  void _paintDial(Canvas canvas, bool small) {
    final count = small ? 8 : 16;
    final phase = (turn.value + progress) % 1;
    final tick = _track
      ..strokeCap = StrokeCap.round
      ..strokeWidth = small ? 2.8 : 1.9;
    canvas.rotate(-math.pi / 2);
    for (var i = 0; i < count; i++) {
      final position = i / count;
      final tail = (phase - position) % 1;
      final weight = (1 - 3 * tail).clamp(0.0, 1.0);
      tick.color = color.withValues(
        alpha: color.a * (.28 + .72 * weight * progress),
      );
      canvas.drawLine(
        Offset(i % 4 == 0 ? 8 : 10, 0),
        const Offset(13, 0),
        tick,
      );
      canvas.rotate(2 * math.pi / count);
    }
    canvas.rotate(2 * math.pi * phase);
    canvas.drawCircle(const Offset(5, 0), small ? 2.8 : 2.4, _tip);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    if (side <= 0 || progress <= 0) return;
    final small = side <= 20;
    final scene = this.scene;
    // 刻度之间有留白，适当增大外径，保留调用方的占位。
    final scale = scene == null ? .78 : 2 / 3;
    final diameter = side <= 24 ? side : math.max(24.0, side * scale);
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(diameter / 32);
    if (scene == null) {
      _paintDial(canvas, small);
      canvas.restore();
      return;
    }
    canvas.drawCircle(Offset.zero, 11, _track);
    // 固定弧尾，从渐变的亮端向后截取对应长度，拉满时与旋转首帧一致。
    // 收起时保留停止前的角度，避免亮点跳回起点。
    final trim = _sweep * (1 - progress);
    canvas.rotate(_curve.transform(turn.value) * 2 * math.pi - _end - trim);
    canvas.drawArc(
      _ring,
      _start + trim,
      _sweep - trim,
      false,
      _arc..strokeWidth = small ? 3.25 : 2.25,
    );
    if (!small) {
      canvas.rotate(_end);
      switch (scene) {
        case ThemeScene.galaxy:
        case ThemeScene.qixi:
          _drawStar(canvas, 11, 0, 4.4, _tip);
        case ThemeScene.spring:
        case ThemeScene.lantern:
          canvas.drawCircle(const Offset(11, 0), 2.35, _tip);
          canvas.drawCircle(const Offset(9.9, 5), 1.17, _spark);
        case ThemeScene.cumulus:
        case ThemeScene.midautumn:
        case ThemeScene.dragonboat:
        case ThemeScene.chongyang:
        case ThemeScene.laba:
        case ThemeScene.winter:
          canvas.drawCircle(const Offset(11, 0), 2.25, _tip);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LoadingArc oldDelegate) =>
      oldDelegate.turn != turn ||
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.scene != scene;
}
