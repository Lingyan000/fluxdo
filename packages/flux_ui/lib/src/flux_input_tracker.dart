import 'dart:ui' show KeyEventDeviceType;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';

/// 每个窗口安装一次。桌面预置键鼠，移动端预置触摸。
/// 触摸、笔和硬键盘没有可靠的拔出信号，窗口内保留已经使用过的能力。
class FluxInputTracker extends StatefulWidget {
  const FluxInputTracker({super.key, this.platform, required this.child});

  // 键鼠可同时连接。焦点轮廓只跟随当前操作，输入能力仍由自适应作用域提供。
  static bool showFocusOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_FocusVisibility>()
          ?.notifier
          ?.value ??
      true;

  /// 需要同步外部状态控制器的控件仅在持有焦点期间直接监听。
  static ValueListenable<bool>? focusVisibilityOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_FocusVisibility>()?.notifier;

  final TargetPlatform? platform;
  final Widget child;

  @override
  State<FluxInputTracker> createState() => _FluxInputTrackerState();
}

class _FocusVisibility extends InheritedNotifier<ValueNotifier<bool>> {
  const _FocusVisibility({required super.notifier, required super.child});
}

class _FluxInputTrackerState extends State<FluxInputTracker> {
  final _showFocus = ValueNotifier(false);
  final _pointers = <int>{};
  bool _touch = false;
  bool _stylus = false;
  bool _keyboard = false;
  int? _viewId;

  TargetPlatform get _platform => widget.platform ?? defaultTargetPlatform;
  FluxInput get _defaults => FluxInput.forPlatform(_platform);

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewId = View.maybeOf(context)?.viewId;
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _showFocus.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (!event.synthesized &&
        (event is KeyDownEvent || event is KeyRepeatEvent)) {
      if (!_keyboard &&
          !_defaults.keyboard &&
          event.deviceType == KeyEventDeviceType.keyboard) {
        setState(() => _keyboard = true);
      }
      // 单独按修饰键（例如按住 Ctrl 再点击）不进入键盘导航。
      if (event.logicalKey.synonyms.isEmpty) _showFocus.value = true;
    }
    return false;
  }

  void _onPointer(PointerEvent event) {
    if (_viewId != null && event.viewId != _viewId) return;
    // 键盘展开的浮层可能恰好落在静止光标下，只有实际使用指针才切回。
    if (_showFocus.value &&
        !event.synthesized &&
        (event is PointerDownEvent ||
            event is PointerScrollEvent ||
            event is PointerPanZoomStartEvent ||
            event is PointerHoverEvent && event.delta != Offset.zero)) {
      _showFocus.value = false;
    }
    // 已连接的鼠标可能早于窗口挂载。首次悬停补录，后续移动不触发布局。
    if (event is! PointerAddedEvent &&
        event is! PointerRemovedEvent &&
        event is! PointerDownEvent &&
        event is! PointerUpEvent &&
        event is! PointerPanZoomStartEvent &&
        !(event is PointerHoverEvent &&
            _pointers.isEmpty &&
            !_defaults.pointer)) {
      return;
    }
    switch (event.kind) {
      case PointerDeviceKind.mouse:
      case PointerDeviceKind.trackpad:
        if (_defaults.pointer) return;
        final connected = _pointers.isNotEmpty;
        if (event is PointerRemovedEvent) {
          _pointers.remove(event.device);
        } else {
          _pointers.add(event.device);
        }
        if (connected != _pointers.isNotEmpty) setState(() {});
      case PointerDeviceKind.touch:
        // 触控操作完成后再调整热区，避免在按下和抬起之间移动控件。
        if (event is PointerUpEvent && !_touch && !_defaults.touch) {
          setState(() => _touch = true);
        }
      case PointerDeviceKind.stylus:
      case PointerDeviceKind.invertedStylus:
        if (event is PointerUpEvent && !_stylus) setState(() => _stylus = true);
      case PointerDeviceKind.unknown:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final defaults = _defaults;
    return FluxAdaptiveScope(
      platform: _platform,
      input: FluxInput(
        touch: defaults.touch || _touch,
        pointer: defaults.pointer || _pointers.isNotEmpty,
        keyboard: defaults.keyboard || _keyboard,
        stylus: _stylus,
      ),
      child: _FocusVisibility(notifier: _showFocus, child: widget.child),
    );
  }
}
