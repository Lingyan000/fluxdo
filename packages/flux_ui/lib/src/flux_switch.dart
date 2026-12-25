import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 宿主适配已有开关时使用。普通调用方直接沿用 [FluxTheme]。
@immutable
final class FluxSwitchStyle {
  const FluxSwitchStyle({
    this.trackColor,
    this.thumbColor,
    this.density,
    this.padding,
  });

  final WidgetStateProperty<Color?>? trackColor;
  final WidgetStateProperty<Color?>? thumbColor;
  final FluxDensity? density;
  final EdgeInsetsGeometry? padding;
}

/// 受控开关。拖动中只预览位置，松手提交一次；取消或宿主拒绝时回到 [value]。
class FluxSwitch extends StatefulWidget {
  const FluxSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.focusNode,
    this.semanticLabel,
    this.style,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final FocusNode? focusNode;
  final String? semanticLabel;
  final FluxSwitchStyle? style;

  @override
  State<FluxSwitch> createState() => _FluxSwitchState();
}

class _FluxSwitchState extends State<FluxSwitch> with TickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 320);
  static final _spring = FluxMotion.fastSpatial.curveFor(_duration);
  static const _trackSize = Size(52, 32);
  static const _thumbSize = 24.0;
  static final _travel = _trackSize.width - _trackSize.height;

  late final _position = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  );
  late final _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
  );
  late final _motion = Listenable.merge([_position, _press]);
  bool _dragging = false;
  bool _focused = false;
  bool _reduced = false;
  bool get _enabled => widget.onChanged != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = isReducedMotionEnabled(context);
    if (_reduced) {
      if (!_dragging) _position.value = widget.value ? 1 : 0;
      _press.value = 0;
    }
  }

  @override
  void didUpdateWidget(FluxSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled) {
      _dragging = false;
      _press.value = 0;
    }
    if (!_dragging && (oldWidget.value != widget.value || !_enabled)) _settle();
  }

  void _settle() {
    final target = widget.value ? 1.0 : 0.0;
    if (_reduced) {
      _position.value = target;
    } else {
      _position.animateTo(target, duration: _duration, curve: _spring);
    }
  }

  void _pressTo(double target) {
    if (_reduced) return;
    _press.animateTo(target, curve: Curves.easeOutCubic);
  }

  void _commit(bool value) {
    if (_enabled && value != widget.value) widget.onChanged!(value);
    // 拖动后宿主可能拒绝新值。减弱动态时没有按压动画替我们请求下一帧。
    if (_position.value == (widget.value ? 1 : 0)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_dragging) _settle();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _tap() {
    if (!_enabled || _dragging) return;
    _pressTo(0);
    _commit(!widget.value);
  }

  void _cancel() {
    _dragging = false;
    _pressTo(0);
    _settle();
  }

  @override
  void dispose() {
    _position.dispose();
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = widget.style;
    final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    final height = (style?.density ?? theme.density).minTarget;
    final padding = style?.padding ?? const EdgeInsets.symmetric(horizontal: 4);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Semantics(
      label: widget.semanticLabel,
      toggled: widget.value,
      enabled: _enabled,
      onTap: _enabled ? _tap : null,
      child: FocusableActionDetector(
        enabled: _enabled,
        focusNode: widget.focusNode,
        mouseCursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
              ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
              ActivateIntent(),
          SingleActivator(
            LogicalKeyboardKey.numpadEnter,
            includeRepeats: false,
          ): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _tap();
              return null;
            },
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) {
              _tap();
              return null;
            },
          ),
        },
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          gestures: _enabled
              ? {
                  TapGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        TapGestureRecognizer
                      >(
                        () => TapGestureRecognizer(),
                        (recognizer) => recognizer
                          ..gestureSettings = gestureSettings
                          ..onTapDown = (_) {
                            _pressTo(1);
                          }
                          ..onTap = _tap
                          ..onTapCancel = () {
                            if (!_dragging) _pressTo(0);
                          },
                      ),
                  _SwitchDragRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        _SwitchDragRecognizer
                      >(
                        () => _SwitchDragRecognizer(),
                        (recognizer) => recognizer
                          ..gestureSettings = gestureSettings
                          ..dragStartBehavior = DragStartBehavior.down
                          ..onStart = (_) {
                            _dragging = true;
                            _position.stop();
                            _pressTo(1);
                          }
                          ..onUpdate = (details) {
                            if (!_dragging || !_enabled) return;
                            _position.value +=
                                (rtl ? -1 : 1) * details.delta.dx / _travel;
                          }
                          ..onEnd = (_) {
                            if (!_dragging) return;
                            _dragging = false;
                            _pressTo(0);
                            _commit(_position.value >= .5);
                          }
                          ..onCancel = _cancel,
                      ),
                }
              : const {},
          child: Padding(
            padding: padding,
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: SizedBox(
                width: _trackSize.width,
                height: height,
                child: AnimatedBuilder(
                  animation: _motion,
                  builder: (context, _) => _parts(theme, rtl, height),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _parts(FluxThemeData theme, bool rtl, double height) {
    final t = _position.value;
    final lift = _press.value;
    final colors = theme.colors;
    final style = widget.style;
    Color? resolve(WidgetStateProperty<Color?>? property, bool selected) =>
        property?.resolve({
          if (!_enabled) WidgetState.disabled,
          if (selected) WidgetState.selected,
        });
    final track = Color.lerp(
      resolve(style?.trackColor, false) ?? colors.panelHighest,
      resolve(style?.trackColor, true) ?? colors.selected,
      t,
    )!;
    final thumb = Color.lerp(
      resolve(style?.thumbColor, false) ?? colors.outline,
      resolve(style?.thumbColor, true) ?? colors.onSelected,
      t,
    )!;
    final stretch = math.sin(math.pi * t);
    final thumbWidth = _thumbSize + stretch * 6 + lift * 8;
    final thumbHeight = _thumbSize - stretch * 2 + lift * 6;
    final centerX = _trackSize.height / 2 + _travel * (rtl ? 1 - t : t);
    final radius = theme.shapes.borderRadius(FluxShapes.fullThreshold);
    return Opacity(
      opacity: _enabled ? 1 : .38,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Container(
            width: _trackSize.width,
            height: _trackSize.height,
            decoration: BoxDecoration(color: track, borderRadius: radius),
          ),
          Positioned(
            left: centerX - thumbWidth / 2,
            top: (height - thumbHeight) / 2,
            child: Container(
              width: thumbWidth,
              height: thumbHeight,
              decoration: BoxDecoration(
                color: thumb,
                borderRadius: radius,
                boxShadow: [
                  if (lift > 0)
                    BoxShadow(
                      color: colors.shadow.withValues(alpha: .15 * lift),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                ],
              ),
            ),
          ),
          if (_focused && _enabled)
            Container(
              width: _trackSize.width,
              height: _trackSize.height + 4,
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: colors.selected, width: 2),
              ),
            ),
        ],
      ),
    );
  }
}

/// 第二根手指不能接管正在进行的拖动。
class _SwitchDragRecognizer extends HorizontalDragGestureRecognizer {
  int? _pointer;
  @override
  bool isPointerAllowed(PointerEvent event) =>
      _pointer == null && super.isPointerAllowed(event);
  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pointer = event.pointer;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerCancelEvent && event.pointer == _pointer) {
      // Flutter 的已获胜 drag 会把 PointerCancel 也交给 onEnd。
      // 先撤销展示和提交状态，避免系统取消被误当作用户松手。
      onCancel?.call();
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    _pointer = null;
  }
}
