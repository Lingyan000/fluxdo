import 'package:flutter/gestures.dart' show computeHitSlop, kPrimaryButton;
import 'package:flutter/widgets.dart';

import 'flux_motion.dart';

/// 快点时先走完可辨认的行程再回弹。业务回调与手势取消都不等待动画。
class ControlPress {
  ControlPress(
    TickerProvider vsync, {
    this.spring = FluxMotion.fastSpatial,
    this.releaseSpring,
    this.onStart,
    this.instant = false,
    this.feedbackWhenReduced = false,
  }) : motion = AnimationController.unbounded(vsync: vsync) {
    motion.addListener(_checkRelease);
  }

  final FluxSpring spring;
  final FluxSpring? releaseSpring;
  bool get pressed => _pressed || _pending;
  final VoidCallback? onStart;
  // 色层落指即亮，只在抬起时淡出。减弱动态时仍保留静态按压反馈。
  final bool instant;

  /// 只驱动颜色的控件可以在减少动态时切换静态按下态。
  final bool feedbackWhenReduced;
  final AnimationController motion;
  PointerDownEvent? _down;

  Widget listen(
    BuildContext context, {
    required bool enabled,
    required Widget child,
    bool Function()? acceptDown,
  }) {
    final active = enabled && (instant || !_reduced || feedbackWhenReduced);
    if (!active) reset();
    return Listener(
      onPointerDown: !active
          ? null
          : acceptDown == null
          ? _start
          : (event) {
              if (acceptDown()) _start(event);
            },
      onPointerMove: active ? (event) => _move(context, event) : null,
      onPointerUp: active ? _end : null,
      onPointerCancel: active ? _end : null,
      child: child,
    );
  }

  // 滚动视口内轻点可能在松手时才赢得手势。提前响应按压，选择仍由点击仲裁。
  void _start(PointerDownEvent event) {
    if (_down != null || event.buttons != kPrimaryButton) return;
    _down = event;
    onStart?.call();
    setPressed(true);
  }

  void _move(BuildContext context, PointerMoveEvent event) {
    final down = _down;
    if (down == null || event.pointer != down.pointer) return;
    final slop = computeHitSlop(
      event.kind,
      MediaQuery.maybeGestureSettingsOf(context),
    );
    if ((event.position - down.position).distanceSquared > slop * slop) {
      _end(event);
    }
  }

  void _end(PointerEvent event) {
    if (event.pointer != _down?.pointer) return;
    _down = null;
    setPressed(false, canceled: event is! PointerUpEvent);
  }

  bool _pressed = false;
  bool _pending = false;
  bool _reduced = false;

  set reduced(bool value) {
    if (_reduced == value) return;
    _reduced = value;
    if (value) reset();
  }

  void reset() {
    _down = null;
    _pending = false;
    _pressed = false;
    if (motion.isAnimating || motion.value != 0) motion.value = 0;
  }

  void setPressed(bool down, {bool canceled = false}) {
    if (down == _pressed || (_reduced && !instant && !feedbackWhenReduced)) {
      return;
    }
    _pressed = down;
    if (instant || _reduced) {
      if (down || canceled || _reduced) {
        motion.value = down ? 1 : 0;
      } else {
        (releaseSpring ?? spring).animateTo(motion, 0);
      }
      return;
    }
    _pending = !down && !canceled && motion.isAnimating && motion.value < .75;
    if (!_pending) {
      (down ? spring : releaseSpring ?? spring).animateTo(motion, down ? 1 : 0);
    }
  }

  void _checkRelease() {
    if (_pending && motion.value >= .75) {
      _pending = false;
      (releaseSpring ?? spring).animateTo(motion, 0);
    }
  }

  void dispose() {
    // 按住时控件可能被移除，旧命中路径仍会收到本次指针的抬起或取消。
    _down = null;
    motion.dispose();
  }
}
