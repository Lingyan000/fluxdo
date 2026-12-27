part of '../fluxdo_webview.dart';

/// 桌面只显示引擎输出的纹理。输入使用逻辑坐标，由原生层按当前缩放换算。
class _DesktopView extends StatefulWidget {
  const _DesktopView({required this.controller, required this.texture});
  final WebViewController controller;
  final int texture;
  @override
  State<_DesktopView> createState() => _DesktopViewState();
}

class _DesktopViewState extends State<_DesktopView> {
  final _focus = FocusNode();
  final _buttons = <int, int>{};
  Duration? _lastDown;
  Offset _lastPoint = Offset.zero;
  int _count = 0;
  (Size, Offset, double)? _lastBounds;
  bool _queued = false;

  void _send(String method, Object data) {
    if (widget.controller._closed) return;
    unawaited(
      widget.controller._channel.invokeMethod<void>(method, data).catchError((
        Object error,
        StackTrace stack,
      ) {
        if (mounted && !widget.controller._closed) _report(error, stack);
      }),
    );
  }

  void _bounds() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize || box.size.isEmpty) {
      return;
    }
    final size = box.size;
    final origin = box.localToGlobal(Offset.zero);
    final scale = View.of(context).devicePixelRatio;
    if (!origin.isFinite || _lastBounds == (size, origin, scale)) return;
    _lastBounds = (size, origin, scale);
    _send('bounds', {
      'width': size.width,
      'height': size.height,
      'x': origin.dx,
      'y': origin.dy,
      'scale': scale,
    });
  }

  void _pointer(PointerEvent e, String type) {
    final pos = e.localPosition;
    final touch = e.kind == PointerDeviceKind.touch;
    var button = e.buttons;
    if (type == 'down') {
      _buttons[e.pointer] = button;
    } else if (type == 'up' || type == 'cancel') {
      button = _buttons.remove(e.pointer) ?? button;
    }
    // Windows 的前进、后退键由外层处理，不能先抢走输入框的焦点。
    if (!touch &&
        defaultTargetPlatform == TargetPlatform.windows &&
        button & (kBackMouseButton | kForwardMouseButton) != 0) {
      return;
    }
    if (type == 'down') {
      _bounds();
      if (!_focus.hasFocus) {
        _send('focus', true);
        _focus.requestFocus();
      }
      _count =
          _lastDown != null &&
              e.timeStamp - _lastDown! < kDoubleTapTimeout &&
              (pos - _lastPoint).distance < 5
          ? _count % 3 + 1
          : 1;
      _lastDown = e.timeStamp;
      _lastPoint = pos;
    }
    _send('pointer', {
      'type': type,
      'x': pos.dx,
      'y': pos.dy,
      'button': button,
      'count': _count,
      'modifiers': _modifiers,
      if (touch) ...{'id': e.pointer, 'size': e.size, 'pressure': e.pressure},
    });
  }

  void _wheel(Offset delta, Offset position) {
    _send('wheel', {
      'dx': delta.dx,
      'dy': delta.dy,
      'x': position.dx,
      'y': position.dy,
      'modifiers': _modifiers,
    });
  }

  int get _modifiers {
    final keyboard = HardwareKeyboard.instance;
    return (keyboard.isControlPressed ? 1 : 0) |
        (keyboard.isShiftPressed ? 2 : 0) |
        (keyboard.isAltPressed ? 4 : 0) |
        (keyboard.isMetaPressed ? 8 : 0);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final modifiers = _modifiers;
    _send('key', {
      'type': event is KeyUpEvent
          ? 1
          : event is KeyRepeatEvent
          ? 2
          : 0,
      'code': getX11Keysym(event.logicalKey, event.character),
      'scan': usbHidToX11Keycode(event.physicalKey.usbHidUsage & 0xffff),
      'modifiers': modifiers,
      'text': modifiers & 9 == 0 ? event.character : null,
    });
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!_queued) {
          _queued = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _queued = false;
            if (mounted) _bounds();
          });
        }
        return Focus(
          focusNode: _focus,
          onFocusChange: (v) => _send('focus', v),
          onKeyEvent: defaultTargetPlatform == TargetPlatform.linux
              ? _key
              : null,
          child: ValueListenableBuilder<String>(
            valueListenable: widget.controller._cursor,
            builder: (_, cursor, child) => MouseRegion(
              cursor: _cursors[cursor] ?? SystemMouseCursors.basic,
              onEnter: (e) => _pointer(e, 'enter'),
              onExit: (e) => _pointer(e, 'leave'),
              child: child,
            ),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerHover: (e) => _pointer(e, 'move'),
              onPointerMove: (e) => _pointer(e, 'move'),
              onPointerUp: (e) => _pointer(e, 'up'),
              onPointerDown: (e) => _pointer(e, 'down'),
              onPointerCancel: (e) => _pointer(e, 'cancel'),
              onPointerSignal: (e) {
                if (e is PointerScrollEvent) {
                  _wheel(-e.scrollDelta, e.localPosition);
                }
              },
              onPointerPanZoomUpdate: (e) =>
                  _wheel(e.panDelta, e.localPosition),
              child: Texture(textureId: widget.texture),
            ),
          ),
        );
      },
    );
  }
}

const _cursors = <String, MouseCursor>{
  'pointer': SystemMouseCursors.click,
  'text': SystemMouseCursors.text,
  'move': SystemMouseCursors.move,
  'crosshair': SystemMouseCursors.precise,
  'wait': SystemMouseCursors.wait,
  'help': SystemMouseCursors.help,
  'not-allowed': SystemMouseCursors.forbidden,
  'progress': SystemMouseCursors.progress,
  'grab': SystemMouseCursors.grab,
  'grabbing': SystemMouseCursors.grabbing,
  'ns-resize': SystemMouseCursors.resizeUpDown,
  'ew-resize': SystemMouseCursors.resizeLeftRight,
  'nwse-resize': SystemMouseCursors.resizeUpLeftDownRight,
  'nesw-resize': SystemMouseCursors.resizeUpRightDownLeft,
  'none': SystemMouseCursors.none,
  'zoom-in': SystemMouseCursors.zoomIn,
  'zoom-out': SystemMouseCursors.zoomOut,
};
