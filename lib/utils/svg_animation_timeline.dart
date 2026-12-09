// ignore_for_file: implementation_imports

import 'dart:math' as math;

import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_timeline.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';

/// 空间/几何运动属性：连续变化时人眼对低帧率极敏感，需要更高刷新率才顺滑。
const Set<String> _kSpatialMotionAttributes = <String>{
  'transform',
  'x',
  'y',
  'cx',
  'cy',
  'r',
  'rx',
  'ry',
  'width',
  'height',
  'x1',
  'y1',
  'x2',
  'y2',
  'd',
  'points',
  'stroke-dashoffset',
  'offset-distance',
  'offset-rotate',
  'viewbox',
};

/// 根据 SVG 动画内容数据自动推导出的视觉运动需求档位（无硬编码白名单）。
///
/// 全部档位均采用 60Hz 屏幕刷新率的整数分频（60 / 30 / 20 / 15 FPS），
/// 配合 `Ticker` 严格贴 vsync 推进，消除非整除帧率与 Timer 错相导致的抖动。
enum SvgMotionDemand {
  /// 慢速非空间变化（> 4s 呼吸/渐变）或纯离散跳变：内联/大图 20 FPS、帧环 15 FPS。
  low(inlineFps: 20, viewerFps: 20, ringFps: 15),

  /// 舒缓空间运动（变化段 > 6s）或较快非空间变化（≤ 4s 闪烁/变色）：内联/大图 30 FPS、帧环 20 FPS。
  medium(inlineFps: 30, viewerFps: 30, ringFps: 20),

  /// 连续中快速空间/几何运动（变化段 ≤ 6s）：内联/大图 60 FPS、帧环 30 FPS。
  high(inlineFps: 60, viewerFps: 60, ringFps: 30);

  const SvgMotionDemand({
    required this.inlineFps,
    required this.viewerFps,
    required this.ringFps,
  });

  final int inlineFps;
  final int viewerFps;
  final int ringFps;

  static SvgMotionDemand max(SvgMotionDemand a, SvgMotionDemand b) =>
      a.index >= b.index ? a : b;
}

/// 修正同一属性的延迟动画清除前一段动画结果的问题，并提供：
/// 1. 恒定关键帧平台段 `O(1)` 跳过（对大型多场景轮播 SVG 避免每帧空转数千条静止动画）；
/// 2. 按动画内容与当前活跃变化槽位自动推导视觉运动帧率需求（支持同图分阶段瞬时压帧）；
/// 3. 静止帧变化检测与有限动画终态自动 settle（纯本仓实现，不修改上游 `smil_timeline.dart`）。
class SvgAnimationTimeline extends SvgTimeline {
  SvgAnimationTimeline({required super.animations, required super.rootNode}) {
    final groups = <(SvgNode, String), List<SmilAnimation>>{};
    final slotIndexByKey = <(SvgNode, String), int>{};
    final trackedSlots = <(SvgNode, String)>[];
    final slotDemands = <SvgMotionDemand>[];
    var overallDemand = SvgMotionDemand.low;
    var allFinite = animations.isNotEmpty;
    var maxEnd = Duration.zero;
    var hasConditions = false;

    for (final animation in animations) {
      if (animation.beginConditions.isNotEmpty ||
          animation.endConditions.isNotEmpty) {
        hasConditions = true;
      }
      final key = (animation.targetNode, animation.attributeName);
      groups.putIfAbsent(key, () => []).add(animation);
      final demand = classifyAnimation(animation);
      overallDemand = SvgMotionDemand.max(overallDemand, demand);

      final existingIdx = slotIndexByKey[key];
      if (existingIdx == null) {
        slotIndexByKey[key] = trackedSlots.length;
        trackedSlots.add(key);
        slotDemands.add(demand);
      } else {
        slotDemands[existingIdx] = SvgMotionDemand.max(
          slotDemands[existingIdx],
          demand,
        );
      }

      if (!animation.isPaused && animation.dur > Duration.zero) {
        if (!animation.repeatCount.isFinite ||
            animation.beginConditions.isNotEmpty ||
            animation.endConditions.isNotEmpty) {
          allFinite = false;
        } else if (allFinite) {
          final end = animation.getEffectiveEndTime();
          if (end > maxEnd) maxEnd = end;
        }
      }
    }

    _replacementGroups = groups.values
        .where(
          (group) =>
              group.length > 1 &&
              group.every(
                (animation) =>
                    animation.additive == SmilAdditiveMode.replace &&
                    !animation.isPaused,
              ),
        )
        .toList(growable: false);

    _trackedSlots = trackedSlots.toList(growable: false);
    _slotDemands = slotDemands.toList(growable: false);
    _overallMotionDemand = overallDemand;
    _currentMotionDemand = overallDemand;
    _lastSlotValues = List<Object?>.filled(_trackedSlots.length, _kUnset);
    _isAllFinite = allFinite;
    _finiteEndTime = maxEnd;

    // 存在 syncbase / DOM event 触发链时保守回退父类全量时间轴，确保事件语义完全不变。
    if (hasConditions) {
      _useFastDispatch = false;
      _fastTracks = const <_FastSegmentTrack>[];
      _slowTracks = const <_SlowTrack>[];
      _multiSlotGroups = const <List<SmilAnimation>>[];
    } else {
      final fast = <_FastSegmentTrack>[];
      final slow = <_SlowTrack>[];
      final multiGroups = <List<SmilAnimation>>[];

      for (final entry in groups.entries) {
        final key = entry.key;
        final slotIdx = slotIndexByKey[key]!;
        final group = entry.value;
        if (group.length == 1) {
          final anim = group.first;
          final fastTrack = _FastSegmentTrack.tryCreate(anim, slotIdx);
          if (fastTrack != null) {
            fast.add(fastTrack);
          } else {
            slow.add(_SlowTrack(anim, slotIdx));
          }
        } else {
          for (final anim in group) {
            slow.add(_SlowTrack(anim, slotIdx));
          }
          multiGroups.add(group);
        }
      }

      _useFastDispatch = fast.isNotEmpty;
      _fastTracks = fast.toList(growable: false);
      _slowTracks = slow.toList(growable: false);
      _multiSlotGroups = multiGroups.toList(growable: false);
    }
  }

  static const Object _kUnset = Object();

  /// 从高运动档向低运动档回落时的保持窗口（防抖，避免切页瞬间反复抖动）。
  static const Duration _kDemandDecayHold = Duration(milliseconds: 350);

  late final List<List<SmilAnimation>> _replacementGroups;
  late final List<(SvgNode, String)> _trackedSlots;
  late final List<SvgMotionDemand> _slotDemands;
  late final SvgMotionDemand _overallMotionDemand;
  late final List<Object?> _lastSlotValues;
  late final bool _isAllFinite;
  late final Duration _finiteEndTime;

  late final bool _useFastDispatch;
  late final List<_FastSegmentTrack> _fastTracks;
  late final List<_SlowTrack> _slowTracks;
  late final List<List<SmilAnimation>> _multiSlotGroups;

  Duration _fastCurrentTime = Duration.zero;
  bool _hasSeekedOnce = false;
  bool _isSettled = false;
  late SvgMotionDemand _currentMotionDemand;
  Duration? _demandDecayStart;
  SvgMotionDemand? _pendingLowerDemand;

  /// 是否全部有效动画均为有限时长（无无限循环与事件触发条件）。
  bool get isAllFinite => _isAllFinite;

  /// 当全部动画为有限时长且时间轴已越过最晚结束时间并完成终态落地时返回 `true`。
  bool get isSettled => _isSettled;

  /// 整份 SVG 文档全部有效动画的最高视觉运动需求档位。
  SvgMotionDemand get overallMotionDemand => _overallMotionDemand;

  /// 当前播放时刻的瞬时视觉运动需求档位（动时即时抬升，静稳期经短暂保持后回落）。
  SvgMotionDemand get currentMotionDemand => _currentMotionDemand;

  /// 从单条动画的属性类型与最短非恒定过渡段时长自动推导视觉运动需求档位。
  static SvgMotionDemand classifyAnimation(SmilAnimation anim) {
    if (anim.isPaused || anim.dur <= Duration.zero) {
      return SvgMotionDemand.low;
    }
    if (anim.type == SmilAnimationType.set ||
        anim.calcMode == SmilCalcMode.discrete) {
      return SvgMotionDemand.low;
    }

    final attrLower = anim.attributeName.trim().toLowerCase();
    final isSpatial =
        anim.type == SmilAnimationType.animateTransform ||
        anim.type == SmilAnimationType.animateMotion ||
        _kSpatialMotionAttributes.contains(attrLower);

    final durMs = anim.dur.inMicroseconds / 1000.0;
    double minTransitionMs = durMs;

    final values = anim.values;
    if (values != null && values.length >= 2) {
      final n = values.length;
      final keyTimes = (anim.keyTimes != null && anim.keyTimes!.length == n)
          ? anim.keyTimes!
          : List<double>.generate(n, (i) => i / (n - 1), growable: false);
      final keySteps = anim.keySteps;

      var foundContinuous = false;
      var shortest = double.infinity;
      for (var i = 0; i < n - 1; i++) {
        // 带 CSS steps() 的段属于离散跳变，不计入连续运动需求。
        if (keySteps != null && i < keySteps.length) {
          continue;
        }
        if (_valuesEqual(values[i], values[i + 1])) {
          continue;
        }
        final dt = (keyTimes[i + 1] - keyTimes[i]) * durMs;
        if (dt > 0) {
          foundContinuous = true;
          if (dt < shortest) shortest = dt;
        }
      }
      if (!foundContinuous) {
        return SvgMotionDemand.low;
      }
      minTransitionMs = math.max(1.0, shortest);
    }

    if (isSpatial) {
      return minTransitionMs <= 6000.0
          ? SvgMotionDemand.high
          : SvgMotionDemand.medium;
    }
    return minTransitionMs <= 4000.0
        ? SvgMotionDemand.medium
        : SvgMotionDemand.low;
  }

  /// 从一组动画推导整体的最高视觉运动需求档位。
  static SvgMotionDemand classifyAnimations(List<SmilAnimation> animations) {
    var demand = SvgMotionDemand.low;
    for (final anim in animations) {
      demand = SvgMotionDemand.max(demand, classifyAnimation(anim));
      if (demand == SvgMotionDemand.high) break;
    }
    return demand;
  }

  @override
  Duration get currentTime =>
      _useFastDispatch ? _fastCurrentTime : super.currentTime;

  @override
  void tick(Duration delta) {
    if (!_useFastDispatch) {
      super.tick(delta);
      return;
    }
    seek(_fastCurrentTime + delta * playbackRate);
  }

  Duration _clampTime(Duration time) {
    if (time < Duration.zero) return Duration.zero;
    if (time > totalDuration) return totalDuration;
    return time;
  }

  @override
  void seek(Duration time) {
    if (!_useFastDispatch) {
      _seekLegacy(time);
      return;
    }
    _seekFast(time, dirtySlots: null);
  }

  void _seekLegacy(Duration time) {
    super.seek(time);
    for (final group in _replacementGroups) {
      for (final animation in group.reversed) {
        if (_contributes(animation, super.currentTime)) {
          animation.updateForTime(super.currentTime);
          break;
        }
      }
    }
    _isSettled = _isAllFinite && super.currentTime >= _finiteEndTime;
  }

  void _seekFast(Duration time, {List<int>? dirtySlots}) {
    final clamped = _clampTime(time);
    _fastCurrentTime = clamped;

    // 1. 快路径：处于恒定平台段或已落地的静默窗口直接 O(1) 跳过，不触发求值与 DOM 写入。
    final clampedMicros = clamped.inMicroseconds;
    for (var i = 0; i < _fastTracks.length; i++) {
      final track = _fastTracks[i];
      if (track.updateIfNeeded(clamped, clampedMicros)) {
        dirtySlots?.add(track.slotIndex);
      }
    }

    // 2. 慢路径：复杂动画（from/to、additive=sum、共享槽位多动画等）完整执行。
    if (_slowTracks.isNotEmpty) {
      for (var i = 0; i < _slowTracks.length; i++) {
        final slow = _slowTracks[i];
        slow.animation.updateForTime(clamped);
        dirtySlots?.add(slow.slotIndex);
      }

      // 保持与上游一致的 sandwich model 合成逻辑（仅针对共享同一槽位的多条动画）。
      for (final group in _multiSlotGroups) {
        _applyMultiSlotSandwich(group);
      }

      // 补齐替换型延迟动画的最后一个有效贡献者。
      for (final group in _replacementGroups) {
        for (final animation in group.reversed) {
          if (_contributes(animation, clamped)) {
            animation.updateForTime(clamped);
            break;
          }
        }
      }
    }

    _isSettled = _isAllFinite && clamped >= _finiteEndTime;
  }

  /// 推进时间轴到 [time] 并检测任一动画目标属性槽位是否发生实质变化。
  ///
  /// 静止平台期或有限动画到达终态后返回 `false`，供播放器直接跳过重绘；
  /// 同时基于本帧实际变化槽位更新 [currentMotionDemand]。
  bool seekAndDetectChange(Duration time) {
    if (_isSettled && time >= _finiteEndTime) {
      _updateInstantDemand(time, SvgMotionDemand.low);
      return false;
    }

    if (!_hasSeekedOnce) {
      if (_useFastDispatch) {
        _seekFast(time, dirtySlots: null);
      } else {
        _seekLegacy(time);
      }
      _hasSeekedOnce = true;
      for (var i = 0; i < _trackedSlots.length; i++) {
        final (node, attr) = _trackedSlots[i];
        _lastSlotValues[i] = node.getAttributeValue(attr);
      }
      _currentMotionDemand = _overallMotionDemand;
      _demandDecayStart = null;
      _pendingLowerDemand = null;
      return true;
    }

    if (_useFastDispatch) {
      final dirtySlots = <int>[];
      _seekFast(time, dirtySlots: dirtySlots);
      if (dirtySlots.isEmpty) {
        _updateInstantDemand(time, SvgMotionDemand.low);
        return false;
      }
      var changed = false;
      var observedDemand = SvgMotionDemand.low;
      for (var i = 0; i < dirtySlots.length; i++) {
        final slotIdx = dirtySlots[i];
        final (node, attr) = _trackedSlots[slotIdx];
        final next = node.getAttributeValue(attr);
        if (!_valuesEqual(_lastSlotValues[slotIdx], next)) {
          _lastSlotValues[slotIdx] = next;
          changed = true;
          observedDemand = SvgMotionDemand.max(
            observedDemand,
            _slotDemands[slotIdx],
          );
        }
      }
      _updateInstantDemand(time, observedDemand);
      return changed;
    }

    _seekLegacy(time);
    var changed = false;
    var observedDemand = SvgMotionDemand.low;
    for (var i = 0; i < _trackedSlots.length; i++) {
      final (node, attr) = _trackedSlots[i];
      final next = node.getAttributeValue(attr);
      if (!_valuesEqual(_lastSlotValues[i], next)) {
        _lastSlotValues[i] = next;
        changed = true;
        observedDemand = SvgMotionDemand.max(observedDemand, _slotDemands[i]);
      }
    }
    _updateInstantDemand(time, observedDemand);
    return changed;
  }

  void _updateInstantDemand(Duration time, SvgMotionDemand observed) {
    if (observed.index >= _currentMotionDemand.index) {
      _currentMotionDemand = observed;
      _demandDecayStart = null;
      _pendingLowerDemand = null;
      return;
    }
    // 降档采用短暂保持窗口，防止过渡段临界帧短暂无变化导致抖动。
    if (_demandDecayStart == null || time < _demandDecayStart!) {
      _demandDecayStart = time;
      _pendingLowerDemand = observed;
      return;
    }
    _pendingLowerDemand = SvgMotionDemand.max(
      _pendingLowerDemand ?? observed,
      observed,
    );
    if (time - _demandDecayStart! >= _kDemandDecayHold) {
      _currentMotionDemand = _pendingLowerDemand!;
      _demandDecayStart = null;
      _pendingLowerDemand = null;
    }
  }

  @override
  void reset() {
    super.reset();
    _fastCurrentTime = Duration.zero;
    _hasSeekedOnce = false;
    _isSettled = false;
    _currentMotionDemand = _overallMotionDemand;
    _demandDecayStart = null;
    _pendingLowerDemand = null;
    for (var i = 0; i < _fastTracks.length; i++) {
      _fastTracks[i].reset();
    }
    for (var i = 0; i < _lastSlotValues.length; i++) {
      _lastSlotValues[i] = _kUnset;
    }
  }

  static void _applyMultiSlotSandwich(List<SmilAnimation> group) {
    final active = <SmilAnimation>[];
    for (final anim in group) {
      if (anim.isActive) active.add(anim);
    }
    if (active.length <= 1) return;

    active.sort((a, b) => a.documentOrder.compareTo(b.documentOrder));
    final first = active.first;
    final targetNode = first.targetNode;
    final attrName = first.attributeName;
    final attr = targetNode.getAttribute(attrName);
    if (attr == null) return;

    Object? combinedValue;
    var hasAdditive = false;
    for (final anim in active) {
      final t = anim.dur.inMicroseconds > 0
          ? (anim.localTime.inMicroseconds / anim.dur.inMicroseconds).clamp(
              0.0,
              1.0,
            )
          : 1.0;
      if (anim.additive == SmilAdditiveMode.sum) {
        hasAdditive = true;
        final rawValue = anim.computeRawValue(
          t,
          completedRepeats: anim.currentIteration,
        );
        if (rawValue == null) continue;
        if (combinedValue == null) {
          combinedValue = _combineAdditive(
            attr.baseValue,
            rawValue,
            anim.attributeType,
          );
        } else {
          combinedValue = _combineAdditive(
            combinedValue,
            rawValue,
            anim.attributeType,
          );
        }
      } else {
        combinedValue = anim.computeValue(
          t,
          completedRepeats: anim.currentIteration,
        );
        hasAdditive = false;
      }
    }

    if (combinedValue != null) {
      final resolved = hasAdditive
          ? active.last.resolveFinalAnimatedValue(combinedValue)
          : combinedValue;
      if (resolved != null) {
        attr.setAnimatedValue(resolved);
      }
    }
  }

  static Object _combineAdditive(
    Object base,
    Object added,
    SvgAttributeType type,
  ) {
    if (type == SvgAttributeType.transform) {
      final baseStr = base.toString().trim();
      final addStr = added.toString().trim();
      if (baseStr.isEmpty) return addStr;
      if (addStr.isEmpty) return baseStr;
      return '$baseStr $addStr';
    }
    if (base is num && added is num) {
      return base.toDouble() + added.toDouble();
    }
    return added;
  }

  static bool _valuesEqual(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a is num && b is num) {
      return (a.toDouble() - b.toDouble()).abs() < 1e-5;
    }
    return a == b;
  }

  static bool _contributes(SmilAnimation animation, Duration time) {
    if (time < animation.getEffectiveBeginTime()) {
      return animation.fillMode == SmilFillMode.backwards ||
          animation.fillMode == SmilFillMode.both;
    }
    if (time >= animation.getEffectiveEndTime()) {
      return animation.fillMode == SmilFillMode.freeze ||
          animation.fillMode == SmilFillMode.both;
    }
    return true;
  }
}

class _SlowTrack {
  const _SlowTrack(this.animation, this.slotIndex);

  final SmilAnimation animation;
  final int slotIndex;
}

/// 针对独立槽位 `values` 动画（含全部 CSS `@keyframes` 动画）的恒定平台段快路径跟踪器。
///
/// 保持单调段游标 `lastSeg` 与上次已落地的恒定状态码；当时间仍落在同一恒定段或同一
/// `beforeBegin` / `afterEnd` 静默区间时，直接跳过求值与 DOM 写入。
class _FastSegmentTrack {
  _FastSegmentTrack({
    required this.animation,
    required this.slotIndex,
    required this.effectiveBeginMicros,
    required this.effectiveEndMicros,
    required this.durMicros,
    required this.keyTimes,
    required this.constSegments,
    required this.isDiscrete,
  });

  static const int _stateUnset = -100;
  static const int _stateDynamic = -1;
  static const int _stateBeforeBegin = -2;
  static const int _stateAfterEnd = -3;

  final SmilAnimation animation;
  final int slotIndex;
  final int effectiveBeginMicros;
  final int effectiveEndMicros;
  final int durMicros;
  final List<double> keyTimes;
  final List<bool> constSegments;
  final bool isDiscrete;

  int _lastSeg = 0;
  int _lastAppliedState = _stateUnset;
  int _cachedConstStartMicros = 0;
  int _cachedConstEndMicros = -1;

  static _FastSegmentTrack? tryCreate(SmilAnimation anim, int slotIndex) {
    if (anim.isPaused) return null;
    final durMicros = anim.dur.inMicroseconds;
    if (durMicros <= 0) return null;
    if (anim.min != null) return null;
    if (anim.additive != SmilAdditiveMode.replace || anim.accumulate) {
      return null;
    }
    if (anim.needsRenderingRefresh) return null;
    if (anim.type == SmilAnimationType.animateMotion) return null;
    if (anim.calcMode == SmilCalcMode.paced) return null;

    final values = anim.values;
    if (values == null || values.length < 2) return null;

    final n = values.length;
    final isDiscrete = anim.calcMode == SmilCalcMode.discrete;
    final List<double> keyTimes;
    if (anim.keyTimes != null) {
      if (anim.keyTimes!.length != n) return null;
      keyTimes = anim.keyTimes!;
    } else if (isDiscrete) {
      // 无 keyTimes 的 discrete 按 values.length 等分。
      keyTimes = List<double>.generate(n, (i) => i / n, growable: false);
    } else {
      keyTimes = List<double>.generate(
        n,
        (i) => i / (n - 1),
        growable: false,
      );
    }

    // 校验非递减，避免异常 keyTimes 破坏二分查找。
    for (var i = 1; i < keyTimes.length; i++) {
      if (keyTimes[i] < keyTimes[i - 1]) return null;
    }

    final segCount = isDiscrete ? n : (n - 1);
    final constSegments = List<bool>.filled(segCount, false);
    if (isDiscrete) {
      for (var i = 0; i < n; i++) {
        constSegments[i] = true;
      }
    } else {
      for (var i = 0; i < n - 1; i++) {
        constSegments[i] = SvgAnimationTimeline._valuesEqual(
          values[i],
          values[i + 1],
        );
      }
    }

    return _FastSegmentTrack(
      animation: anim,
      slotIndex: slotIndex,
      effectiveBeginMicros: anim.getEffectiveBeginTime().inMicroseconds,
      effectiveEndMicros: anim.getEffectiveEndTime().inMicroseconds,
      durMicros: durMicros,
      keyTimes: keyTimes,
      constSegments: constSegments,
      isDiscrete: isDiscrete,
    );
  }

  void reset() {
    _lastSeg = 0;
    _lastAppliedState = _stateUnset;
    _cachedConstStartMicros = 0;
    _cachedConstEndMicros = -1;
  }

  /// 返回 `true` 表示本次实际调用了 `animation.updateForTime`，槽位值可能已变化。
  bool updateIfNeeded(Duration globalTime, int globalMicros) {
    // 0. 绝对微秒恒定窗口极速命中：仅需 2 次整数比较（无除法/取模/浮点运算）。
    if (globalMicros >= _cachedConstStartMicros &&
        globalMicros < _cachedConstEndMicros) {
      return false;
    }

    // 1. begin 之前的静默期：首次落地后锁死到 effectiveBegin。
    if (globalMicros < effectiveBeginMicros) {
      if (_lastAppliedState == _stateBeforeBegin) {
        return false;
      }
      animation.updateForTime(globalTime);
      _lastAppliedState = _stateBeforeBegin;
      _cachedConstStartMicros = 0;
      _cachedConstEndMicros = effectiveBeginMicros;
      return true;
    }

    // 2. end 之后的静默/终态期：首次落地后锁死到无限大。
    if (globalMicros >= effectiveEndMicros) {
      if (_lastAppliedState == _stateAfterEnd) {
        return false;
      }
      animation.updateForTime(globalTime);
      _lastAppliedState = _stateAfterEnd;
      _cachedConstStartMicros = effectiveEndMicros;
      _cachedConstEndMicros = 0x7fffffffffffffff;
      return true;
    }

    // 3. 活跃期：计算归一化进度 u ∈ [0, 1]（与上游 SmilAnimation.updateForTime 一致）。
    final elapsedMicros = globalMicros - effectiveBeginMicros;
    final iteration = elapsedMicros ~/ durMicros;
    final iterationMicros = elapsedMicros % durMicros;
    var baseT = iterationMicros / durMicros;
    const epsilon = 1e-10;
    if (baseT > 1.0 - epsilon) {
      baseT = 1.0;
    } else if (baseT < epsilon) {
      baseT = 0.0;
    }

    final shouldReverse = switch (animation.playbackDirection) {
      SmilPlaybackDirection.normal => false,
      SmilPlaybackDirection.reverse => true,
      SmilPlaybackDirection.alternate => iteration.isOdd,
      SmilPlaybackDirection.alternateReverse => iteration.isEven,
    };
    final u = shouldReverse ? 1.0 - baseT : baseT;

    final seg = _locateSegment(u);
    if (constSegments[seg]) {
      // 计算当前迭代下该恒定段对应的保守绝对微秒闭开窗口，供后续帧 O(1) 整数比较跳过。
      final iterBaseMicros = effectiveBeginMicros + iteration * durMicros;
      final segT0 = keyTimes[seg];
      final segT1 = seg + 1 < keyTimes.length ? keyTimes[seg + 1] : 1.0;
      final baseStart = shouldReverse ? (1.0 - segT1) : segT0;
      final baseEnd = shouldReverse ? (1.0 - segT0) : segT1;
      // 略微向内收紧 2us 避免浮点边界抖动，保守确保端点处重新求值。
      final winStart = iterBaseMicros + (baseStart * durMicros).ceil() + 2;
      var winEnd = iterBaseMicros + (baseEnd * durMicros).floor() - 2;
      if (winEnd > effectiveEndMicros) winEnd = effectiveEndMicros;
      if (globalMicros >= winStart && globalMicros < winEnd) {
        _cachedConstStartMicros = winStart;
        _cachedConstEndMicros = winEnd;
      } else {
        _cachedConstStartMicros = 0;
        _cachedConstEndMicros = -1;
      }

      if (_lastAppliedState == seg) {
        return false;
      }
      animation.updateForTime(globalTime);
      _lastAppliedState = seg;
      return true;
    }

    _cachedConstStartMicros = 0;
    _cachedConstEndMicros = -1;
    animation.updateForTime(globalTime);
    _lastAppliedState = _stateDynamic;
    return true;
  }

  int _locateSegment(double u) {
    final kt = keyTimes;
    final lastIdx = kt.length - 1;

    if (isDiscrete) {
      // 上游 discrete 语义：t ∈ [kt[i], kt[i+1]) -> i；否则 lastIdx。
      if (u >= kt[lastIdx]) {
        _lastSeg = lastIdx;
        return lastIdx;
      }
      var s = _lastSeg;
      if (s < lastIdx && u >= kt[s] && u < kt[s + 1]) {
        return s;
      }
      if (s + 1 < lastIdx && u >= kt[s + 1] && u < kt[s + 2]) {
        _lastSeg = s + 1;
        return s + 1;
      }
      var lo = 0;
      var hi = lastIdx - 1;
      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        if (u < kt[mid]) {
          hi = mid - 1;
        } else if (u >= kt[mid + 1]) {
          lo = mid + 1;
        } else {
          _lastSeg = mid;
          return mid;
        }
      }
      _lastSeg = lastIdx;
      return lastIdx;
    }

    // 连续插值语义：首个满足 u >= kt[i] && u <= kt[i+1] 的区间 [0, lastIdx - 1]。
    final maxSeg = lastIdx - 1;
    if (u <= kt[0]) {
      _lastSeg = 0;
      return 0;
    }
    if (u >= kt[lastIdx]) {
      _lastSeg = maxSeg;
      return maxSeg;
    }

    final s = _lastSeg <= maxSeg ? _lastSeg : maxSeg;
    if (u >= kt[s] && u <= kt[s + 1]) {
      // 若恰落在区间左端点且前一段也是同端点退化区间，向左对齐与上游线性扫描一致。
      if (u > kt[s] || s == 0 || kt[s - 1] < u) {
        return s;
      }
    }
    if (s < maxSeg && u >= kt[s + 1] && u <= kt[s + 2]) {
      if (u > kt[s + 1] || kt[s] < u) {
        _lastSeg = s + 1;
        return s + 1;
      }
    }

    var lo = 0;
    var hi = maxSeg;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (u < kt[mid]) {
        hi = mid - 1;
      } else if (u > kt[mid + 1]) {
        lo = mid + 1;
      } else {
        // 对齐上游首次匹配语义。
        var first = mid;
        while (first > 0 && u <= kt[first]) {
          first--;
        }
        _lastSeg = first;
        return first;
      }
    }
    _lastSeg = maxSeg;
    return maxSeg;
  }
}
