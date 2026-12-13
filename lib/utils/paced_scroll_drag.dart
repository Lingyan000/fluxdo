import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'scroll_drag_timing.dart';

/// 只装饰已经胜出的列表拖动。位置、速度估算和惯性模拟始终归原控制器所有。
Drag startVerticalListDrag(
  ScrollPosition position,
  DragStartDetails details,
  VoidCallback onCanceled, {
  required bool pace,
  required double refreshRate,
}) {
  ScrollDragTiming? timing;
  _PacedScrollDrag? paced;
  final drag = position.drag(details, () {
    timing?.dispose();
    paced?.dispose();
    onCanceled();
  });
  if (drag is! ScrollDragController) return drag;

  timing = ScrollDragTiming(
    position,
    refreshRate: refreshRate,
    handoffSpeed: pace
        ? _PacedScrollDrag.handoffSpeed
        : _PacedScrollDrag.directSpeed,
  );
  drag.onBallisticStart = timing.prepareHandoff;
  if (!pace) return drag;
  return paced = _PacedScrollDrag(drag, details, timing);
}

/// 在手势已经胜出后，只对纵向触摸慢拖按帧分配位移。
///
/// 输入与屏幕刷新不同步时，某帧可能多收到一次移动，下一帧又少一次。
/// 最多将已收到的 1 个逻辑像素留到下一帧，绝不预测手指的下一位置。
/// 手势识别器仍从原始事件估算松手速度。
class _PacedScrollDrag implements Drag {
  _PacedScrollDrag(this._drag, DragStartDetails start, this._timing)
    : _lastMove = start.sourceTimeStamp,
      _waitingForMotion = _drag.motionStartDistanceThreshold != null;

  // 以每秒滚过的视口数计。中速开始允许松手衔接，同时逐步缩小预留位移。
  static const handoffSpeed = 2.0;
  static const directSpeed = 3.0;
  static const _roundingUs = Duration.microsecondsPerMillisecond;

  final ScrollDragController _drag;
  final ScrollDragTiming _timing;
  final _scheduler = SchedulerBinding.instance;
  late final FrameCallback _drawFrame = _draw;
  bool _resumed = false;
  Duration? _lastMove;
  bool _waitingForMotion;
  bool _disposed = false;
  int? _callback;
  DragUpdateDetails? _pending;
  DragUpdateDetails? _last;
  double _incoming = 0;
  double _previousStep = 0;
  double _remainder = 0;
  double _reserveLimit = 1;
  int? _frameUs;
  int _previousIntervalUs = 0;
  int _leadUs = 0;

  @override
  void update(DragUpdateDetails details) {
    if (_disposed) return;
    final delta = details.primaryDelta;
    final now = details.sourceTimeStamp;
    final before = _lastMove;
    final elapsed = before == null || now == null ? null : now - before;
    // 高频触摸可能连续报告同一纵坐标。短暂的重复采样不应打断节奏。
    if (delta == 0 &&
        elapsed != null &&
        elapsed > Duration.zero &&
        elapsed <=
            ScrollDragController.momentumRetainStationaryDurationThreshold) {
      if (_pending == null && _remainder == 0) _drag.update(details);
      return;
    }
    if (delta != 0) _lastMove = now;

    // 滚动位置可能在拖动中被替换，始终使用原控制器当前的代理。
    final delegate = _drag.delegate;
    final current = delegate is ScrollPositionWithSingleContext
        ? delegate
        : _timing.position;
    final position = current.hasPixels ? current : null;
    if (_waitingForMotion ||
        position == null ||
        delta == null ||
        delta == 0 ||
        elapsed == null ||
        elapsed <= Duration.zero ||
        elapsed.inMicroseconds > _maxIntervalUs ||
        _scheduler.schedulerPhase != SchedulerPhase.idle ||
        !_timing.attached ||
        !_canPace(position, delta, elapsed)) {
      _flush();
      if (_disposed) return;
      // 回弹物理在起拖和停手后可能要求重新超过距离门槛。
      final old = position?.pixels;
      _drag.update(details);
      if (delta == 0 &&
          elapsed != null &&
          elapsed > ScrollDragController.motionStoppedDurationThreshold) {
        _waitingForMotion = _drag.motionStartDistanceThreshold != null;
      } else if (!_disposed && position != null && position.pixels != old) {
        _waitingForMotion = false;
      }
      return;
    }
    if (_pending == null) {
      _timing.inputFrame = _scheduler.currentSystemFrameTimeStamp;
      _resumed =
          !_scheduler.hasScheduledFrame &&
          _timing.paused(toleranceUs: _roundingUs);
    }
    _pending = details;
    _incoming += delta;
    _callback ??= _scheduler.scheduleFrameCallback(_drawFrame);
  }

  bool _canPace(ScrollPosition position, double delta, Duration elapsed) {
    if (!position.hasContentDimensions ||
        !position.hasViewportDimension ||
        position.outOfRange) {
      return false;
    }
    // 反向、快甩立即交还原控制器，避免在原有位移之外叠加惯性。
    final previous = (_pending ?? _last)?.primaryDelta ?? 0;
    final speed =
        delta.abs() *
        Duration.microsecondsPerSecond /
        (position.viewportDimension * elapsed.inMicroseconds);
    if (delta * previous < 0 || speed >= directSpeed) return false;
    _reserveLimit = speed <= handoffSpeed
        ? 1
        : (directSpeed - speed) / (directSpeed - handoffSpeed);
    // 边缘阻尼与每一步位移有关。即将触边时提前清空，逐事件处理。
    final distance = (_incoming + _remainder + delta).abs();
    return math.min(position.extentBefore, position.extentAfter) > distance + 2;
  }

  // 间隔已经超过正常慢拖的一帧时，直接跟上手指，不再延后。
  static const _maxIntervalUs = 22000;

  double _defer(int frameUs, DragUpdateDetails latest) {
    // 用收到输入时刚画完的帧作基准，中间可能有其他动画单独绘制。
    final inputFrameUs = _timing.inputFrame!.inMicroseconds;
    final interval = frameUs - inputFrameUs;
    // 无余量时不申请空帧。仅在输入前已空闲一拍、且帧时钟也跨过一拍时，
    // 扣除空闲间隔。输入到达后才发生的绘制积压仍按真实长帧计算。
    final skipped =
        _resumed &&
        _frameUs == inputFrameUs &&
        interval * 2 >= _timing.periodUs * 3;
    final elapsed = skipped ? _timing.periodUs : interval;
    final previousInterval = _previousIntervalUs;
    _previousIntervalUs = elapsed;
    final before = _last?.sourceTimeStamp;
    if (before == null) return 0;
    final span = (latest.sourceTimeStamp! - before).inMicroseconds;
    // 长帧后恢复正常刷新时，即使位移相同，也可能在更短时间内多收了一次输入。
    final consecutive = !skipped && _frameUs == inputFrameUs;
    if (!consecutive) _leadUs = 0;
    final steady =
        consecutive &&
        previousInterval <= elapsed + _roundingUs &&
        (_incoming - _previousStep).abs() < .001;
    if (elapsed <= 0 ||
        elapsed > _maxIntervalUs ||
        span <= 0 ||
        span > 3 * elapsed ||
        (steady && _remainder == 0)) {
      _leadUs = 0;
      return 0;
    }
    // 两个时钟只比较相邻差值。容忍 Android 毫秒时间戳的取整误差。
    final limit = math.min(6000, elapsed * 3 ~/ 4);
    _leadUs = (_leadUs + span - elapsed).clamp(0, limit + _roundingUs);
    if (steady && (span - elapsed).abs() <= _roundingUs) {
      // 步幅和采样间隔都已稳定。每帧多走不超过当前步幅的 1/32，
      // 逐步追上手指，避免一次合帧让整段匀速拖动都保持位置差。
      final left = _remainder.abs() - _incoming.abs() / 32;
      _leadUs = left <= 0 ? 0 : math.max(0, _leadUs - elapsed ~/ 32);
      return left <= 0 ? 0 : left * _incoming.sign;
    }
    if (_leadUs <= _roundingUs) return 0;
    final fraction = math.min(.75, (_leadUs - _roundingUs) / span);
    return _incoming * fraction;
  }

  void _draw(Duration _) {
    _callback = null;
    if (_disposed) return;
    final frame = _scheduler.currentSystemFrameTimeStamp.inMicroseconds;
    final next = _pending;
    final total = _incoming + _remainder;
    _remainder = next == null
        ? 0
        : _defer(frame, next).clamp(-_reserveLimit, _reserveLimit);
    _previousStep = _incoming;
    _incoming = 0;
    _pending = null;
    _frameUs = frame;
    if (next == null) {
      // 只等一帧。没有新输入时交付余量，然后停止请求帧。
      _leadUs = 0;
      _emit(total);
      return;
    }
    _last = next;
    _emit(total - _remainder);
    _timing.inputFrame = null;
    // 没有余量时等下一次输入自己请求帧。
    if (!_disposed && _remainder != 0) {
      _callback ??= _scheduler.scheduleFrameCallback(_drawFrame);
    }
  }

  void _emit(double distance) {
    if (distance == 0 || _disposed) return;
    final details = _last!;
    _drag.update(
      distance == details.primaryDelta
          ? details
          : DragUpdateDetails(
              sourceTimeStamp: details.sourceTimeStamp,
              primaryDelta: distance,
              delta: Offset(0, distance),
              globalPosition: details.globalPosition,
              localPosition: details.localPosition,
              kind: details.kind,
            ),
    );
  }

  void _flush() {
    final id = _callback;
    if (id != null) _scheduler.cancelFrameCallbackWithId(id);
    _callback = null;
    final distance = _incoming + _remainder;
    _last = _pending ?? _last;
    _pending = null;
    _incoming = _remainder = _previousStep = 0;
    _frameUs = null;
    _leadUs = 0;
    _emit(distance);
    _timing.inputFrame = null;
    _last = null;
  }

  @override
  void end(DragEndDetails details) {
    _flush();
    if (!_disposed) _drag.end(details);
  }

  @override
  void cancel() {
    _flush();
    if (!_disposed) _drag.cancel();
  }

  // 跳转、销毁或其他滚动接管时，未画出的位移不能再写回去。
  void dispose() {
    _disposed = true;
    _flush();
  }
}
