import 'dart:async';
import 'dart:math' as math;

import 'package:common_ui/common_ui.dart' show isReducedMotionEnabled;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// 自绘音频进度条：背景轨 / 缓冲段 / 已播段三层 + 拖动把手。
///
/// 与视频进度条保持一致，已播段在播放中呈流动波浪，暂停或拖动时抚平。
/// 竖条把手两侧轨道留出缺口，末端显示停止点。
///
/// 交互细节：
/// - 拖动期间仅通过 [onPreviewPositionChanged] 预览位置，松手再触发 [onSeek]，
///   避免每帧 seek 造成音频卡顿；
/// - 提交 seek 后短时间保持目标位（等播放器回报新位置或 2s 兜底），避免跳回原位。
class AudioProgressBar extends StatefulWidget {
  const AudioProgressBar({
    super.key,
    required this.position,
    required this.duration,
    required this.isPlaying,
    required this.activeColor,
    required this.trackColor,
    required this.bufferColor,
    this.bufferedPosition = Duration.zero,
    this.enabled = true,
    this.onSeek,
    this.onPreviewPositionChanged,
  });

  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final bool isPlaying;
  final bool enabled;
  final Color activeColor;
  final Color trackColor;
  final Color bufferColor;
  final ValueChanged<Duration>? onSeek;
  final ValueChanged<Duration?>? onPreviewPositionChanged;

  @override
  State<AudioProgressBar> createState() => _AudioProgressBarState();
}

class _AudioProgressBarState extends State<AudioProgressBar>
    with TickerProviderStateMixin {
  /// 拖动中的预览比例（0~1），null 表示未在拖动。
  double? _dragFraction;

  /// 已提交 seek、等待播放器回报新位置期间的展示保持比例（0~1）。
  double? _pendingFraction;
  Timer? _pendingTimeout;

  /// 桌面端悬停状态，用于平滑微放大轨道与把手。
  bool _hovering = false;

  /// 0 -> 1：静息 -> 悬停/拖动强调态。
  late final AnimationController _emphasis = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
  );

  /// 波浪相位（0 -> 1 循环），仅在播放中且未拖动时运行。
  late final AnimationController _wavePhase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  /// 波浪振幅（0 = 直线，1 = 满幅），启停平滑过渡。
  late final AnimationController _waveAmp = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );

  int get _totalMs => widget.duration?.inMilliseconds ?? 0;

  bool get _canSeek =>
      widget.enabled && _totalMs > 0 && widget.onSeek != null;

  double get _playedFraction {
    if (_totalMs <= 0) return 0;
    return (widget.position.inMilliseconds / _totalMs).clamp(0.0, 1.0);
  }

  double get _bufferedFraction {
    if (_totalMs <= 0) return 0;
    return (widget.bufferedPosition.inMilliseconds / _totalMs).clamp(0.0, 1.0);
  }

  Duration _fractionToPosition(double fraction) =>
      Duration(milliseconds: (_totalMs * fraction).round());

  static const double _edgeInset = 2.5;

  double _localDxToFraction(double dx, double width) {
    final usable = width - _edgeInset * 2;
    if (usable <= 0) return 0;
    return ((dx - _edgeInset) / usable).clamp(0.0, 1.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWave();
  }

  @override
  void didUpdateWidget(covariant AudioProgressBar old) {
    super.didUpdateWidget(old);
    if (!widget.enabled && _dragFraction != null) {
      _dragFraction = null;
      _hovering = false;
      _syncEmphasis();
    }
    _syncWave();

    final pending = _pendingFraction;
    if (pending != null && _totalMs > 0) {
      final target = _fractionToPosition(pending);
      if ((widget.position - target).inMilliseconds.abs() < 800) {
        _pendingTimeout?.cancel();
        _pendingTimeout = null;
        _pendingFraction = null;
      }
    }
  }

  @override
  void dispose() {
    _pendingTimeout?.cancel();
    _emphasis.dispose();
    _wavePhase.dispose();
    _waveAmp.dispose();
    super.dispose();
  }

  void _syncWave() {
    if (isReducedMotionEnabled(context)) {
      _wavePhase.stop();
      _waveAmp.value = 0;
      return;
    }
    final animate = widget.enabled && widget.isPlaying && _dragFraction == null;
    if (animate) {
      if (!_wavePhase.isAnimating) _wavePhase.repeat();
      _waveAmp.forward();
    } else {
      _wavePhase.stop();
      _waveAmp.reverse();
    }
  }

  void _syncEmphasis() {
    final active = _canSeek && (_dragFraction != null || _hovering);
    if (active) {
      _emphasis.forward();
    } else {
      _emphasis.reverse();
    }
  }

  void _updateDrag(Offset localPosition, double width) {
    final next = _localDxToFraction(localPosition.dx, width);
    setState(() => _dragFraction = next);
    _syncWave();
    widget.onPreviewPositionChanged?.call(_fractionToPosition(next));
  }

  void _commitSeek(double fraction) {
    final target = _fractionToPosition(fraction);
    _pendingTimeout?.cancel();
    setState(() {
      _dragFraction = null;
      _pendingFraction = fraction;
    });
    _pendingTimeout = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _pendingFraction = null);
    });
    _syncWave();
    _syncEmphasis();
    widget.onPreviewPositionChanged?.call(null);
    widget.onSeek?.call(target);
  }

  @override
  Widget build(BuildContext context) {
    final fraction = _dragFraction ?? _pendingFraction ?? _playedFraction;
    final buffered = _bufferedFraction;
    final effectiveActive = widget.enabled
        ? widget.activeColor
        : widget.activeColor.withValues(alpha: 0.35);

    return Semantics(
      slider: true,
      enabled: _canSeek,
      value: '${(fraction * 100).round()}%',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return MouseRegion(
            cursor: _canSeek
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: (_) {
              if (!_canSeek) return;
              _hovering = true;
              _syncEmphasis();
            },
            onExit: (_) {
              if (!_hovering) return;
              _hovering = false;
              _syncEmphasis();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onHorizontalDragStart: !_canSeek
                  ? null
                  : (details) {
                      _updateDrag(details.localPosition, width);
                      _syncEmphasis();
                    },
              onHorizontalDragUpdate: !_canSeek
                  ? null
                  : (details) => _updateDrag(details.localPosition, width),
              onHorizontalDragEnd: !_canSeek
                  ? null
                  : (_) {
                      final f = _dragFraction;
                      if (f != null) _commitSeek(f);
                    },
              onHorizontalDragCancel: !_canSeek
                  ? null
                  : () {
                      setState(() => _dragFraction = null);
                      _syncWave();
                      _syncEmphasis();
                      widget.onPreviewPositionChanged?.call(null);
                    },
              onTapUp: !_canSeek
                  ? null
                  : (details) =>
                        _commitSeek(_localDxToFraction(details.localPosition.dx, width)),
              child: SizedBox(
                height: 24,
                width: width,
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    _emphasis,
                    _wavePhase,
                    _waveAmp,
                  ]),
                  builder: (context, _) => CustomPaint(
                    size: Size(width, 24),
                    painter: _AudioProgressPainter(
                      played: fraction,
                      buffered: buffered,
                      emphasis: Curves.easeOut.transform(_emphasis.value),
                      wavePhase: _wavePhase.value,
                      waveAmp: Curves.easeOut.transform(_waveAmp.value),
                      activeColor: effectiveActive,
                      trackColor: widget.trackColor,
                      bufferColor: widget.bufferColor,
                      edgeInset: _edgeInset,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _AudioProgressPainter extends CustomPainter {
  const _AudioProgressPainter({
    required this.played,
    required this.buffered,
    required this.emphasis,
    required this.wavePhase,
    required this.waveAmp,
    required this.activeColor,
    required this.trackColor,
    required this.bufferColor,
    required this.edgeInset,
  });

  final double played;
  final double buffered;
  final double emphasis;
  final double wavePhase;
  final double waveAmp;
  final Color activeColor;
  final Color trackColor;
  final Color bufferColor;
  final double edgeInset;

  static const double _wavelength = 20;
  static const double _maxAmplitude = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= edgeInset * 2) return;
    final centerY = size.height / 2;
    final startX = edgeInset;
    final endX = size.width - edgeInset;
    final usableW = endX - startX;
    final playedX = startX + usableW * played;
    final bufferedX = startX + usableW * buffered;
    final strokeWidth = 3.5 + 0.8 * emphasis;
    final gap = 5.5 + 1.5 * emphasis;

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    // 余轨（把手右缺口 -> 末端）
    final remStart = math.min(playedX + gap, endX);
    final remEnd = endX - 1.5;
    if (remStart < remEnd - 1) {
      stroke.color = trackColor;
      canvas.drawLine(
        Offset(remStart, centerY),
        Offset(remEnd, centerY),
        stroke,
      );
    }

    // 缓冲段（叠在余轨上）
    final bufEnd = math.min(bufferedX, remEnd);
    if (bufEnd > remStart + 1) {
      stroke.color = bufferColor;
      canvas.drawLine(
        Offset(remStart, centerY),
        Offset(bufEnd, centerY),
        stroke,
      );
    }

    // 末端停止点（把手接近末尾时自然让位，避免重叠）
    if (playedX < endX - gap - 2) {
      final dot = Paint()..color = activeColor.withValues(alpha: 0.72);
      canvas.drawCircle(Offset(endX, centerY), 2.0, dot);
    }

    // 已播段：播放中波浪流动，暂停/拖动时抚平为直线
    final playedEnd = math.max(playedX - gap, startX);
    if (playedEnd > startX + 1) {
      stroke.color = activeColor;
      final amp = _maxAmplitude * waveAmp;
      if (amp < 0.15) {
        canvas.drawLine(
          Offset(startX, centerY),
          Offset(playedEnd, centerY),
          stroke,
        );
      } else {
        final path = Path();
        double yAt(double x) =>
            centerY +
            amp *
                math.sin(
                  ((x - playedX) / _wavelength + wavePhase) * 2 * math.pi,
                );
        path.moveTo(startX, yAt(startX));
        for (double x = startX + 2; x < playedEnd; x += 2) {
          path.lineTo(x, yAt(x));
        }
        path.lineTo(playedEnd, yAt(playedEnd));
        canvas.drawPath(path, stroke);
      }
    }

    // 竖条把手
    final thumbW = 3.5 + 0.8 * emphasis;
    final thumbH = 14.0 + 4.0 * emphasis;
    final fill = Paint()..color = activeColor;
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(playedX, centerY),
          width: thumbW,
          height: thumbH,
        ),
        Radius.circular(thumbW / 2),
      ),
      fill,
    );
  }

  @override
  bool shouldRepaint(_AudioProgressPainter old) =>
      old.played != played ||
      old.buffered != buffered ||
      old.emphasis != emphasis ||
      old.wavePhase != wavePhase ||
      old.waveAmp != waveAmp ||
      old.activeColor != activeColor ||
      old.trackColor != trackColor ||
      old.bufferColor != bufferColor ||
      old.edgeInset != edgeInset;
}
