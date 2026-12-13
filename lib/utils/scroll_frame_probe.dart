import 'dart:math' show max;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/widgets.dart';

/// 一帧只保留同一次拖动的净位移。异步回传的帧样本不持有滚动容器或页面。
typedef ScrollMotion = ({
  int gesture,
  Axis axis,
  bool dragging,
  double delta,
  int? firstInputUs,
  int? inputUs,
});

/// 观察连续滚动帧的间隔。只使用已经发生的滚动和引擎帧，不额外请求帧。
class ScrollFrameProbe {
  ScrollFrameProbe({this.onSummary});

  /// 优先定位连续位移中最长间隔，其次是交接或拖动中的静止帧、构建最慢帧。
  final void Function(String message, int focusFrame)? onSummary;
  _ScrollWindow? _window;
  int _lastSubmitted = -1;
  int _lastTimed = -1;
  WeakReference<BuildContext>? _source;
  int _gesture = 0;
  ScrollMotion? _pending;
  ScrollMotion? _previous;
  FrameTiming? _lastFrame;
  int? _reportedUs;
  int _displayPeriod = 0;
  int _shortPeriod = 0;
  int _shortSamples = 0;

  void observe(ScrollNotification event) {
    final source = event.context;
    if (source == null) return;
    // 监控可能在拖动中途开启，或者滚动活动切换时没有新的 start 通知。
    final start = event is ScrollStartNotification && event.dragDetails != null;
    if (start ||
        (event is ScrollUpdateNotification &&
            event.dragDetails != null &&
            !identical(source, _source?.target))) {
      _source = WeakReference(source);
      _gesture++;
      _pending = null;
      if (start) return;
    }
    if (!identical(source, _source?.target)) return;
    if (event is ScrollEndNotification) {
      _source = null;
      _flushIfComplete();
      return;
    }
    if (event is OverscrollNotification || event.metrics.outOfRange) {
      // 边缘拉伸和回弹不与内容区的位移比较。
      _pending = null;
      _gesture++;
      return;
    }
    if (event is! ScrollUpdateNotification) return;
    final drag = event.dragDetails;
    final inputUs = drag?.sourceTimeStamp?.inMicroseconds;
    _pending = (
      gesture: _gesture,
      axis: event.metrics.axis,
      dragging: drag != null,
      delta: (_pending?.delta ?? 0) + (event.scrollDelta ?? 0),
      firstInputUs: _pending?.firstInputUs ?? inputUs,
      inputUs: inputUs,
    );
  }

  /// 在 drawFrame 取样，此时引擎已经更新帧号，帧间多次输入合并到本帧。
  ScrollMotion? takeMotion(int frameNumber) {
    final motion = _pending;
    _pending = null;
    // 回弹模型计算 x(0) 时先加后减，浮点尾差也可能触发滚动通知。
    if (motion == null || motion.delta.abs() < precisionErrorTolerance) {
      return null;
    }
    _lastSubmitted = frameNumber;
    return motion;
  }

  // release 下多次手势的帧可能整批返回。结束通知和最后一帧的时序
  // 不固定，两端都到齐再结算，不用定时器或额外请求一帧。
  void _flushIfComplete() {
    if (_source?.target == null &&
        _pending == null &&
        _lastTimed >= _lastSubmitted) {
      _flush();
    }
  }

  void _flush() {
    final window = _window;
    _window = null;
    if (window != null) {
      onSummary?.call(window.describe(), window.focusFrame);
    }
  }

  /// 光栅完成时刻并非屏幕呈现时刻，间隔异常只进入诊断时间轴。
  String? check(
    FrameTiming frame,
    ScrollMotion? motion,
    int periodUs, {
    String? chunkType,
    int? semanticsUs,
  }) {
    if (onSummary != null) {
      _lastTimed = frame.frameNumber;
      if (motion != null) {
        final window = _window;
        if (window != null &&
            (window.gesture != motion.gesture || window.count >= 120)) {
          _flush();
        }
        (_window ??= _ScrollWindow(
          motion.gesture,
          motion.axis,
          periodUs,
        )).add(frame, motion, chunkType);
      }
      if (semanticsUs != null) {
        _window?.recordSample(frame.frameNumber, motion, semanticsUs);
      }
    }
    // release 下最后一个间隔可能在滚动结束后才回传，归入当前窗口再结算。
    final detail = _checkInterval(frame, motion, periodUs);
    if (onSummary != null) _flushIfComplete();
    return detail;
  }

  String? _checkInterval(
    FrameTiming frame,
    ScrollMotion? motion,
    int displayPeriodUs,
  ) {
    final last = _previous;
    final before = _lastFrame;
    _previous = motion;
    _lastFrame = motion == null ? null : frame;
    if (motion == null ||
        before == null ||
        last == null ||
        motion.gesture != last.gesture ||
        motion.dragging != last.dragging ||
        motion.delta * last.delta <= 0) {
      _shortSamples = 0;
      return null;
    }

    final now = frame.timestampInMicroseconds(FramePhase.vsyncStart);
    final gap = now - before.timestampInMicroseconds(FramePhase.vsyncStart);
    final periodUs = _intervalPeriod(gap, displayPeriodUs);
    final rasterGap =
        frame.timestampInMicroseconds(FramePhase.rasterFinish) -
        before.timestampInMicroseconds(FramePhase.rasterFinish);
    // 用 1.5 个刷新周期筛选候选间隔，避免实际 16.62ms 略低于两个
    // 标称周期而被漏掉。只做滚动诊断，不把它计为屏幕掉帧。
    if (gap <= 0 || gap > 250000 || max(gap, rasterGap) * 2 < periodUs * 3) {
      return null;
    }
    final input = motion.inputUs;
    final previousInput = last.inputUs;
    final inputGap = input == null || previousInput == null
        ? null
        : input - previousInput;
    // 主线程忙时同一帧会积攒多次移动。用首个输入判断是否停手，
    // 用最后一个输入计算两帧各自消费到的采样时刻之差。
    final first = motion.firstInputUs;
    if (motion.dragging &&
        (previousInput == null ||
            first == null ||
            first - previousInput > periodUs * 3)) {
      return null;
    }
    // 摘要统计所有候选，明细仍沿用原来的噪声门槛和半秒节流。
    _window?.recordGap(frame.frameNumber, motion.dragging, gap, rasterGap);
    if (gap < periodUs * 1.75 && rasterGap < periodUs * 2) return null;
    if (_reportedUs != null && now - _reportedUs! < 500000) return null;
    _reportedUs = now;
    String ms(int us) => (us / 1000).toStringAsFixed(1);
    return '#${frame.frameNumber} ${motion.axis == Axis.vertical ? "纵向" : "横向"}'
        '${motion.dragging ? "拖动" : "惯性"} ${motion.delta.toStringAsFixed(1)}dp '
        '周期 ${ms(periodUs)}ms，帧间隔 ${ms(gap)}ms，光栅完成间隔 ${ms(rasterGap)}ms'
        '${inputGap == null ? "" : "，输入间隔 ${ms(inputGap)}ms"}'
        ' (等待 ${ms(frame.vsyncOverhead.inMicroseconds)} / '
        'build ${ms(frame.buildDuration.inMicroseconds)} / '
        'raster ${ms(frame.rasterDuration.inMicroseconds)}ms)';
  }

  // FrameTiming 异步回传时，显示信息可能仍为 60Hz，而连续 VSync 已是
  // 120Hz。只用前面三个相近的短间隔修正滚动诊断，不改变掉帧计数预算。
  int _intervalPeriod(int gap, int displayPeriodUs) {
    if (_displayPeriod != displayPeriodUs) {
      _displayPeriod = displayPeriodUs;
      _shortSamples = 0;
    }
    final period = _shortSamples >= 3 ? _shortPeriod : displayPeriodUs;
    if (gap <= 0 || gap * 10 >= displayPeriodUs * 9) {
      _shortSamples = 0;
    } else if (_shortSamples == 0 || (gap - _shortPeriod).abs() * 10 > gap) {
      _shortPeriod = gap;
      _shortSamples = 1;
    } else {
      _shortPeriod = (_shortPeriod * 2 + gap) ~/ 3;
      _shortSamples++;
    }
    if (period != displayPeriodUs) _window?.observedPeriodUs = period;
    return period;
  }
}

/// 只记录有位移的帧。相邻位移之间可能有引擎帧或手指停顿，
/// 间隔作为原始观测保留，不直接计入掉帧。按窗口限制样本量。
class _ScrollWindow {
  _ScrollWindow(this.gesture, this.axis, this.periodUs);

  final int gesture;
  final Axis axis;
  final int periodUs;
  int? observedPeriodUs;
  final _build = <int>[];
  final _raster = <int>[];
  final _byChunk = <String?, ({int frames, int totalUs})>{};
  int get count => _build.length;
  int _drag = 0;
  int _maxBuild = -1;
  int worstBuildFrame = -1;
  int _maxQueue = 0;
  int _lastVsync = 0;
  int _maxInterval = 0;
  int _maxRasterInterval = 0;
  int _lastRaster = 0;
  double _distance = 0;
  int _gapCount = 0;
  ({int frame, bool dragging, int vsync, int raster})? _peak;
  ({int frame, int us})? _semanticsPeak;
  ({int frame, double delta, int? inputUs})? _lastDrag;
  int? _stationaryFrame;
  int? _handoffFrame;
  int? _batchedFrame;
  int _batchedCount = 0;

  int get focusFrame =>
      _peak?.frame ?? _handoffFrame ?? _batchedFrame ?? worstBuildFrame;

  // 只有取到了 UI 侧样本，才知道该帧确实没有滚动更新。引擎回传的帧号
  // 也必须连续，避免把缺失样本、停手或其它手势误当作交接停顿。
  void recordSample(int frame, ScrollMotion? motion, int semanticsUs) {
    if (semanticsUs > (_semanticsPeak?.us ?? 0)) {
      _semanticsPeak = (frame: frame, us: semanticsUs);
    }
    if (motion == null) {
      _stationaryFrame = frame;
    }
  }

  void recordGap(int frame, bool dragging, int vsync, int raster) {
    _gapCount++;
    final peak = _peak;
    if (peak == null || max(vsync, raster) > max(peak.vsync, peak.raster)) {
      _peak = (frame: frame, dragging: dragging, vsync: vsync, raster: raster);
    }
  }

  void add(FrameTiming frame, ScrollMotion motion, String? chunkType) {
    final vsync = frame.timestampInMicroseconds(FramePhase.vsyncStart);
    final finish = frame.timestampInMicroseconds(FramePhase.rasterFinish);
    final queue =
        frame.timestampInMicroseconds(FramePhase.rasterStart) -
        frame.timestampInMicroseconds(FramePhase.buildFinish);
    if (count != 0) {
      final interval = vsync - _lastVsync;
      final drag = _lastDrag;
      if (drag != null &&
          drag.delta * motion.delta > 0 &&
          _stationaryFrame == drag.frame + 1 &&
          frame.frameNumber == drag.frame + 2 &&
          interval > 0 &&
          interval <= periodUs * 3) {
        if (!motion.dragging) {
          _handoffFrame = _stationaryFrame;
        } else {
          // 连续两个帧间隔内，首个输入距上次不超过约一个半周期，
          // 且下一帧确有不同时间的多次移动。单次输入或停手不归因。
          final previous = drag.inputUs;
          final first = motion.firstInputUs;
          final last = motion.inputUs;
          if (previous != null &&
              first != null &&
              last != null &&
              previous < first &&
              first < last &&
              (first - previous) * 4 <= interval * 3 &&
              (last - previous) * 2 <= interval * 3) {
            _batchedFrame ??= _stationaryFrame;
            _batchedCount++;
          }
        }
      }
      final rasterInterval = finish - _lastRaster;
      if (interval > _maxInterval) _maxInterval = interval;
      if (rasterInterval > _maxRasterInterval) {
        _maxRasterInterval = rasterInterval;
      }
    }
    _lastDrag = motion.dragging
        ? (
            frame: frame.frameNumber,
            delta: motion.delta,
            inputUs: motion.inputUs,
          )
        : null;
    _stationaryFrame = null;
    _lastVsync = vsync;
    _lastRaster = finish;
    if (queue > _maxQueue) _maxQueue = queue;
    if (motion.dragging) _drag++;
    _distance += motion.delta.abs();
    final build = frame.buildDuration.inMicroseconds;
    if (build > _maxBuild) {
      _maxBuild = build;
      worstBuildFrame = frame.frameNumber;
    }
    _build.add(build);
    _raster.add(frame.rasterDuration.inMicroseconds);
    final previous = _byChunk[chunkType];
    _byChunk[chunkType] = (
      frames: (previous?.frames ?? 0) + 1,
      totalUs: (previous?.totalUs ?? 0) + build,
    );
  }

  String describe() {
    _build.sort();
    _raster.sort();
    final p95 = (count * 0.95).ceil() - 1;
    String ms(int us) => (us / 1000).toStringAsFixed(1);
    final groups = <String>[];
    if (_byChunk.keys.any((key) => key != null)) {
      _byChunk.forEach((type, stats) {
        groups.add(
          '${type ?? "无分段构建"} ${stats.frames}帧 '
          '${ms(stats.totalUs ~/ stats.frames)}ms',
        );
      });
    }
    final peak = _peak;
    final semantics = _semanticsPeak;
    final handoff = _handoffFrame;
    final batched = _batchedFrame;
    final observed = observedPeriodUs;
    final gapSummary = peak == null
        ? ''
        : '\n连续位移长间隔 $_gapCount 次，峰值 #${peak.frame} '
              '${peak.dragging ? "拖动" : "惯性"}，帧间隔 ${ms(peak.vsync)}ms，'
              '光栅完成间隔 ${ms(peak.raster)}ms';
    return '${axis == Axis.vertical ? "纵向" : "横向"} ${_distance.round()}dp '
        '拖动 $_drag 帧，惯性 ${count - _drag} 帧，周期 ${ms(periodUs)}ms '
        '${observed == null ? "" : "连续回调周期 ${ms(observed)}ms "}'
        '位移最大间隔 ${ms(_maxInterval)}ms，光栅完成最大间隔 ${ms(_maxRasterInterval)}ms '
        '排队峰值 ${ms(_maxQueue)}ms，P95/峰值 '
        'UI ${ms(_build[p95])}/${ms(_maxBuild)}ms (#$worstBuildFrame) '
        'raster ${ms(_raster[p95])}/${ms(_raster.last)}ms'
        '${semantics == null ? "" : "，语义峰值 ${ms(semantics.us)}ms (#${semantics.frame})"}'
        '${handoff == null ? "" : "\n拖动转惯性 #$handoff 无位移"}'
        '${batched == null ? "" : "\n拖动中 #$batched 无位移，下一帧合并多次输入，共 $_batchedCount 次"}$gapSummary'
        '${groups.isEmpty ? "" : "\n按构建分段统计整帧 UI 均值 ${groups.join(' | ')}"}';
  }
}
