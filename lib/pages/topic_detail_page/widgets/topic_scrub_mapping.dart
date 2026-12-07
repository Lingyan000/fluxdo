import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kTouchSlop;

enum TopicScrubScale { whole, nearby, single }

/// 从当前握柄位置按位移选楼。短拖一比一跟手，长扫后半程才补足到端点的行程。
double relativeScrubPosition({
  required double startPosition,
  required double pointerStart,
  required double pointer,
  required double extent,
}) {
  final delta = pointer - pointerStart;
  final room = delta > 0 ? extent - pointerStart : pointerStart;
  final travel = delta > 0 ? extent - startPosition : startPosition;
  // 起手就在端点附近时，轻轻向外拖也应基于当前楼层微调。
  if (room < 2 * kTouchSlop || travel <= room) {
    return (startPosition + delta).clamp(0.0, extent);
  }
  final tail = (2 * delta.abs() / room - 1).clamp(0.0, 1.0);
  final extra = (travel - room) * tail * tail * (3 - 2 * tail);
  return (startPosition + delta + delta.sign * extra).clamp(0.0, extent);
}

typedef _ScrubSample = ({
  Duration time,
  double x,
  double lift,
  double position,
  double thumbX,
  int index,
  int level,
});

/// 底栏的横向位移选楼，上移距离选精度。坐标以可用轨道的左端为原点。
class TopicScrubTracker {
  TopicScrubTracker({
    required int startIndex,
    required int totalCount,
    required double surfaceWidth,
    required double startX,
    Duration? startTime,
  }) : totalCount = math.max(1, totalCount),
       surfaceWidth = math.max(1, surfaceWidth),
       _pointerX = startX {
    _index = startIndex.clamp(1, this.totalCount);
    _position = _index.toDouble();
    final fraction = this.totalCount > 1
        ? (_position - 1) / (this.totalCount - 1)
        : 1.0;
    _thumbX = fraction * this.surfaceWidth;
    _anchor();
    _recordSample(startTime);
  }

  static const double _stepWidth = 14;
  static const double _bandHeight = 38;
  static const double _bandMargin = 5;
  static const Duration _historySpan = Duration(milliseconds: 500);

  /// 单手拇指离屏剥离阶段通常持续 40~90ms，抬手稳态仅回看这一尾段。
  static const Duration _liftOffWindow = Duration(milliseconds: 100);
  static const Duration _shortLiftOffWindow = Duration(milliseconds: 65);
  static const Duration _dwellDuration = Duration(milliseconds: 60);
  static const Duration _reversalApproachWindow = Duration(milliseconds: 180);
  static const double _dwellMaxSpan = 3;
  static const double _maxLiftOffDrift = 16;
  static const double _shortLiftOffDrift = 10;

  static bool canZoom(int totalCount, double width) =>
      (totalCount - 1) * _stepWidth > width;

  final int totalCount;
  final double surfaceWidth;
  double get _wholeRate => (totalCount - 1) / surfaceWidth;
  late final scales = [
    TopicScrubScale.whole,
    if (_wholeRate * _stepWidth > 8) TopicScrubScale.nearby,
    if (canZoom(totalCount, surfaceWidth)) TopicScrubScale.single,
  ];

  final List<_ScrubSample> _samples = [];
  int _level = 0;
  double _pointerX;
  late double _thumbX;
  late double _anchorPointerX;
  double _lift = 0;
  late double _position;
  late int _index;
  late double _anchorX;
  late double _anchorFloor;
  bool _turning = false;

  int get index => _index;
  TopicScrubScale get scale => scales[_level];
  double get thumbX => _thumbX;

  double _rateFor(int level) => switch (scales[level]) {
    TopicScrubScale.whole => _wholeRate,
    TopicScrubScale.nearby => math.sqrt(_wholeRate / _stepWidth),
    TopicScrubScale.single => 1 / _stepWidth,
  };

  double get floorsPerPixel => _rateFor(_level);

  /// 局部刻度在轨道左端对应的楼层，可位于首末楼之外。
  double get rulerOrigin => _position - thumbX * floorsPerPixel;

  void _anchor() {
    _anchorPointerX = _pointerX;
    _anchorX = thumbX;
    _anchorFloor = _position;
  }

  void _updateIndex() {
    if (_position <= 1) {
      _index = 1;
      return;
    }
    if (_position >= totalCount) {
      _index = totalCount;
      return;
    }
    final rate = floorsPerPixel;
    if (rate >= 0.5) {
      _index = _position.round().clamp(1, totalCount);
      return;
    }
    // 单楼跨度大于 2px 时在 .5 边界两侧留出约 2px 回差，减少刚翻楼就微抖回跳。
    final hysteresis = math.min(0.18, 2.0 * rate);
    if ((_position - _index).abs() >= 0.5 + hysteresis) {
      _index = _position.round().clamp(1, totalCount);
    }
  }

  void _recordSample(Duration? timeStamp) {
    if (timeStamp == null) return;
    final sample = (
      time: timeStamp,
      x: _pointerX,
      lift: _lift,
      position: _position,
      thumbX: _thumbX,
      index: _index,
      level: _level,
    );
    if (_samples.isNotEmpty && _samples.last.time == timeStamp) {
      _samples[_samples.length - 1] = sample;
    } else {
      _samples.add(sample);
    }
    final cutoff = timeStamp - _historySpan;
    var drop = 0;
    while (drop + 1 < _samples.length && _samples[drop + 1].time <= cutoff) {
      drop++;
    }
    if (drop > 0) _samples.removeRange(0, drop);
  }

  double _overviewAt(double x) {
    if (x <= 0) return 1;
    if (x >= surfaceWidth) return totalCount.toDouble();
    // 从局部刻度放回底栏时保留当前楼号，两侧行程分别走到首末楼。
    if (x < _anchorX) return 1 + (_anchorFloor - 1) * x / _anchorX;
    if (x > _anchorX) {
      return _anchorFloor +
          (totalCount - _anchorFloor) *
              (x - _anchorX) /
              (surfaceWidth - _anchorX);
    }
    return _anchorFloor;
  }

  void update(double x, double lift, {Duration? timeStamp}) {
    final dx = x - _pointerX;
    final dy = lift - _lift;
    _pointerX = x;
    _lift = lift;
    var next = _level;
    while (next + 1 < scales.length &&
        lift >= (next + 0.5) * _bandHeight + _bandMargin) {
      next++;
    }
    while (next > 0 && lift <= (next - 0.5) * _bandHeight - _bandMargin) {
      next--;
    }
    // 斜着抬高拇指时吸收横向偏移，防止换档途中跳过几十楼。
    if (next != _level || (dy != 0 && dy.abs() >= dx.abs())) {
      if (next != _level) _position = _index.toDouble();
      _level = next;
      _anchor();
      _turning = true;
      _recordSample(timeStamp);
      return;
    }
    final delta = x - _anchorPointerX;
    if (dx == 0 || (_turning && delta.abs() < 2)) {
      _recordSample(timeStamp);
      return;
    }
    _turning = false;
    if (scale == TopicScrubScale.whole) {
      _thumbX = relativeScrubPosition(
        startPosition: _anchorX,
        pointerStart: _anchorPointerX,
        pointer: x,
        extent: surfaceWidth,
      );
      _position = _overviewAt(thumbX);
    } else {
      _position = (_anchorFloor + delta * floorsPerPixel).clamp(
        1.0,
        totalCount.toDouble(),
      );
      _thumbX = (_anchorX + (_position - _anchorFloor) / floorsPerPixel).clamp(
        0.0,
        surfaceWidth,
      );
    }
    _updateIndex();
    if ((_position == 1 && dx < 0) || (_position == totalCount && dx > 0)) {
      _anchor();
    }
    _recordSample(timeStamp);
  }

  /// 触屏抬手时消除指腹离屏最后瞬间的滚动与掉档漂移。
  ///
  /// 返回 true 表示状态已回退到抬手前的稳定落点。
  bool settleRelease(Duration timeStamp) {
    if (_samples.length < 2) return false;
    final last = _samples.last;
    final endTime = timeStamp > last.time ? timeStamp : last.time;
    if (endTime <= _samples.first.time) return false;
    if (endTime - last.time >= _liftOffWindow) return false;

    final windowStart = endTime - _liftOffWindow;
    var beforeIndex = -1;
    for (var i = _samples.length - 1; i >= 0; i--) {
      if (_samples[i].time <= windowStart) {
        beforeIndex = i;
        break;
      }
    }
    final scanStart = beforeIndex >= 0 ? beforeIndex : 0;

    // 1. 抬手窗口内掉档（单手高举进精细档后松手下垂掉回粗档），回到降档前的最高档位。
    var bestLevel = last.level;
    var bestLevelIndex = _samples.length - 1;
    for (var i = _samples.length - 1; i >= scanStart; i--) {
      final sample = _samples[i];
      if (sample.level > bestLevel) {
        bestLevel = sample.level;
        bestLevelIndex = i;
      }
    }
    if (bestLevel > last.level) {
      var targetIndex = bestLevelIndex;
      if (beforeIndex >= 0 &&
          beforeIndex < bestLevelIndex &&
          _samples[beforeIndex].level == bestLevel &&
          _maxHorizontalDrift(beforeIndex, bestLevelIndex) <=
              _liftOffDriftLimit(bestLevel)) {
        targetIndex = beforeIndex;
      }
      return _restoreSample(_samples[targetIndex]);
    }

    // 2. 抬手前已停稳（短暂停顿或微小抖动），随后在抬手窗口内只产生小幅漂移。
    final dwellAnchor = _findDwellAnchor(scanStart, endTime);
    if (dwellAnchor != null) {
      return _restoreSample(dwellAnchor);
    }

    // 3. 连续拖到目标后立即松手，但尾段出现小幅反向回滚（如到首楼后拇指朝掌心回弹）。
    final reversal = _findLiftOffReversal(scanStart, endTime);
    if (reversal != null) {
      return _restoreSample(reversal);
    }

    // 4. 虽未明显停顿，但最后极短离屏尾段仅有小幅位移且未主动推到端点，回退该瞬态。
    final shortStart = endTime - _shortLiftOffWindow;
    var shortBefore = -1;
    for (var i = _samples.length - 1; i >= 0; i--) {
      if (_samples[i].time <= shortStart) {
        shortBefore = i;
        break;
      }
    }
    if (shortBefore >= 0 && shortBefore < _samples.length - 1) {
      final anchor = _samples[shortBefore];
      final pushingEdge =
          (last.index == 1 && anchor.index > 1 && last.x < anchor.x) ||
          (last.index == totalCount &&
              anchor.index < totalCount &&
              last.x > anchor.x);
      final limit = _liftOffDriftLimit(
        anchor.level,
        maxDrift: _shortLiftOffDrift,
      );
      if (!pushingEdge &&
          _maxHorizontalDrift(shortBefore, _samples.length - 1) <= limit) {
        return _restoreSample(anchor);
      }
    }

    return false;
  }

  double _liftOffDriftLimit(int level, {double maxDrift = _maxLiftOffDrift}) {
    final rate = _rateFor(level);
    if (rate <= 0) return maxDrift;
    final floorWidth = 1 / rate;
    // 稀疏档位（如逐楼每楼 14px、短帖）把上限收在单楼行程以内，不吞掉主动微调的一楼。
    return floorWidth >= 10
        ? math.min(maxDrift, floorWidth * 0.85)
        : maxDrift;
  }

  double _maxHorizontalDrift(int fromIndex, int toIndex) {
    final originX = _samples[fromIndex].x;
    var maxDrift = 0.0;
    for (var i = fromIndex + 1; i <= toIndex; i++) {
      final drift = (_samples[i].x - originX).abs();
      if (drift > maxDrift) maxDrift = drift;
    }
    return maxDrift;
  }

  _ScrubSample? _findDwellAnchor(int scanStart, Duration endTime) {
    final lastIndex = _samples.length - 1;
    for (var i = lastIndex - 1; i >= scanStart; i--) {
      final candidate = _samples[i];
      final next = _samples[i + 1];
      final limit = _liftOffDriftLimit(candidate.level);
      if (_maxHorizontalDrift(i, lastIndex) > limit) continue;

      // 静止期间触控芯片可能不发 move 事件，间隔足够长即视为停稳。
      if (next.time - candidate.time >= _dwellDuration &&
          endTime - next.time <= _liftOffWindow) {
        return candidate;
      }

      if (endTime - candidate.time > _liftOffWindow) continue;
      if (candidate.time - _samples.first.time < _dwellDuration) continue;

      final dwellStart = candidate.time - _dwellDuration;
      var minX = candidate.x;
      var maxX = candidate.x;
      for (var j = i - 1; j >= 0; j--) {
        final s = _samples[j];
        if (s.x < minX) minX = s.x;
        if (s.x > maxX) maxX = s.x;
        if (s.time <= dwellStart) break;
      }
      if (maxX - minX <= _dwellMaxSpan) {
        return candidate;
      }
    }
    return null;
  }

  _ScrubSample? _findLiftOffReversal(int scanStart, Duration endTime) {
    final lastIndex = _samples.length - 1;
    final last = _samples[lastIndex];
    var bestIndex = -1;
    var bestReversal = 0.0;
    for (var i = lastIndex - 1; i >= scanStart; i--) {
      final candidate = _samples[i];
      if (endTime - candidate.time > _liftOffWindow) break;
      final limit = _liftOffDriftLimit(candidate.level);
      if (_maxHorizontalDrift(i, lastIndex) > limit) break;
      final rev = (last.x - candidate.x).abs();
      if (rev > bestReversal) {
        bestReversal = rev;
        bestIndex = i;
      }
    }
    if (bestIndex < 0) return null;
    final pivot = _samples[bestIndex];
    final revDx = last.x - pivot.x;
    final approachStart = pivot.time - _reversalApproachWindow;
    var maxOpposite = 0.0;
    for (var j = bestIndex - 1; j >= 0; j--) {
      final prior = _samples[j];
      final approachDx = pivot.x - prior.x;
      if (approachDx * revDx < 0) {
        final dist = approachDx.abs();
        if (dist > maxOpposite) maxOpposite = dist;
      }
      if (prior.time <= approachStart) break;
    }
    if (maxOpposite >= math.max(4.0, revDx.abs())) {
      return pivot;
    }
    return null;
  }

  bool _restoreSample(_ScrubSample sample) {
    final changed =
        sample.index != _index ||
        sample.level != _level ||
        sample.thumbX != _thumbX;
    _pointerX = sample.x;
    _lift = sample.lift;
    _level = sample.level;
    _position = sample.position;
    _thumbX = sample.thumbX;
    _index = sample.index;
    _anchor();
    return changed;
  }
}
