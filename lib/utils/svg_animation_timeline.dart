// ignore_for_file: implementation_imports

import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_timeline.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';

/// 修正同一属性的延迟动画清除前一段动画结果的问题。
///
/// 上游逐条更新时，尚未开始或已结束的 remove 动画会清空共享属性，
/// 随后的合成又只处理同时 active 的动画，遗漏 forwards 保留的结果。
/// 这里只补替换型动画的最后一个有效贡献者；叠加型仍由原时间轴处理。
class SvgAnimationTimeline extends SvgTimeline {
  SvgAnimationTimeline({required super.animations, required super.rootNode}) {
    final groups = <(SvgNode, String), List<SmilAnimation>>{};
    for (final animation in animations) {
      groups
          .putIfAbsent((
            animation.targetNode,
            animation.attributeName,
          ), () => [])
          .add(animation);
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
        .toList();
  }

  late final List<List<SmilAnimation>> _replacementGroups;

  @override
  void seek(Duration time) {
    super.seek(time);
    for (final group in _replacementGroups) {
      for (final animation in group.reversed) {
        if (_contributes(animation, currentTime)) {
          animation.updateForTime(currentTime);
          break;
        }
      }
    }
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
