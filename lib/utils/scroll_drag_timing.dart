import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 一次纵向拖动的绘制时钟，供位移分配和松手交接共用。
///
/// 只观察当前位置真正发生的移动。共享拖动的内外列表沿用各自的
/// 物理模拟和 Ticker，只有本次松手的第一步可以提前。
class ScrollDragTiming {
  ScrollDragTiming(
    this.position, {
    required double refreshRate,
    required this.handoffSpeed,
  }) : periodUs = refreshRate.isFinite && refreshRate > 0
           ? Duration.microsecondsPerSecond ~/ refreshRate
           : 0,
       _movePixels = position.pixels {
    position.addListener(_onMove);
  }

  final ScrollPosition position;
  final int periodUs;
  final double handoffSpeed;
  final _scheduler = SchedulerBinding.instance;
  final _idle = GestureBinding.instance.samplingClock.stopwatch();
  late final FrameCallback _afterFrame = _recordDraw;
  Duration? _beforeMove;
  Duration? _drawnAt;
  Duration? _period;
  double _movePixels;
  double _lastDelta = 0;

  /// 合并的输入在帧开始才写入位置，计算间隔时要回到收到输入的上一帧。
  Duration? inputFrame;

  /// 页面没有其他动画时，帧时间戳会停在最后一次移动。用单调时钟测量停手。
  bool paused({int toleranceUs = 0}) =>
      periodUs > 0 &&
      _idle.isRunning &&
      _idle.elapsedMicroseconds + toleranceUs >= periodUs;

  // 拖动中切换滚动物理时，框架会把原来的拖动代理移交给新位置。
  bool get attached {
    final context = position.context;
    return context is! ScrollableState ||
        (context.mounted && identical(context.position, position));
  }

  void _onMove() {
    final pixels = position.pixels;
    if (pixels == _movePixels) return;
    _lastDelta = pixels - _movePixels;
    _movePixels = pixels;
    // 绘制前后的输入可能共享时间戳，由帧后回调判断最后一次移动是否已画出。
    if (_beforeMove != null) return;
    final frame = inputFrame ?? _scheduler.currentSystemFrameTimeStamp;
    if (_drawnAt != frame) _period = null;
    _beforeMove = frame;
    _drawnAt = null;
    _scheduler.addPostFrameCallback(_afterFrame);
  }

  void _recordDraw(Duration _) {
    final before = _beforeMove;
    if (before == null) return;
    _beforeMove = null;
    final frame = _scheduler.currentSystemFrameTimeStamp;
    _drawnAt = frame;
    _idle
      ..reset()
      ..start();
    // 连续拖动取最短的实际周期，避免将积压的多帧作为惯性首步。
    final interval = frame - before;
    if (interval > Duration.zero &&
        interval <= const Duration(milliseconds: 20) &&
        (_period == null || interval < _period!)) {
      _period = interval;
    }
  }

  /// 由原控制器在速度修正后调用一次。返回空值时保留框架时序。
  ScrollBallisticVsync? prepareHandoff(double velocity) {
    final step = _period;
    final lastFrame = _scheduler.currentSystemFrameTimeStamp;
    if (step == null ||
        _drawnAt != lastFrame ||
        !attached ||
        _scheduler.schedulerPhase != SchedulerPhase.idle ||
        _lastDelta * velocity <= 0 ||
        position.pixels != _movePixels ||
        position.outOfRange ||
        velocity.abs() < position.viewportDimension * handoffSpeed ||
        paused() ||
        timeDilation != 1) {
      return null;
    }

    final remaining = velocity > 0
        ? position.extentAfter
        : position.extentBefore;
    final travel =
        velocity.abs() * step.inMicroseconds / Duration.microsecondsPerSecond;
    if (remaining <= travel) return null;
    return (vsync) => _FlingVsync(vsync, lastFrame, step);
  }

  void dispose() {
    _beforeMove = null;
    position.removeListener(_onMove);
  }
}

/// 帧间启动的 Ticker 首次回调的 elapsed 为零。如果最后一次拖动已经画过，
/// 从那帧起算惯性，最多补一个实测周期。保留原 Ticker 的暂停、取消和销毁。
class _FlingVsync implements TickerProvider {
  const _FlingVsync(this.delegate, this.lastFrame, this.step);
  final TickerProvider delegate;
  final Duration lastFrame;
  final Duration step;

  @override
  Ticker createTicker(TickerCallback onTick) {
    Duration? advance;
    return delegate.createTicker((elapsed) {
      if (advance == null) {
        final gap =
            SchedulerBinding.instance.currentSystemFrameTimeStamp - lastFrame;
        advance = elapsed == Duration.zero && gap > Duration.zero
            ? (gap < step ? gap : step)
            : Duration.zero;
      }
      onTick(elapsed + advance!);
    });
  }
}
