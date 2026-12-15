import 'dart:async';

import 'package:flutter/widgets.dart';

/// 截图只等待自己子树里实际在显示的占位，不发第二次请求，也不等全局图片缓存。
class ImageCaptureScope extends InheritedWidget {
  const ImageCaptureScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final ImageCaptureController controller;

  static bool active(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ImageCaptureScope>() != null;

  static Widget placeholder(
    BuildContext context,
    Widget child, {
    bool failed = false,
  }) {
    if (!active(context)) return child;
    return _Placeholder(key: ValueKey(failed), failed: failed, child: child);
  }

  @override
  bool updateShouldNotify(ImageCaptureScope oldWidget) =>
      controller != oldWidget.controller;
}

class ImageCaptureController {
  final _pending = <Object>{};
  final _failed = <Object>{};
  Completer<void>? _idle;

  void _add(Object token, bool failed) {
    if (failed) {
      _failed.add(token);
    } else {
      _pending.add(token);
      _idle ??= Completer<void>();
    }
  }

  void _remove(Object token) {
    _failed.remove(token);
    if (_pending.remove(token) && _pending.isEmpty) {
      _idle?.complete();
      _idle = null;
    }
  }

  /// 解析上传短链、下载和首绘排队可能连续替换占位，帧末再确认一次。
  Future<bool> waitForPaint({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final elapsed = Stopwatch()..start();
    while (true) {
      await WidgetsBinding.instance.endOfFrame;
      final idle = _idle;
      if (idle == null) return _failed.isEmpty;
      final left = timeout - elapsed.elapsed;
      if (left <= Duration.zero) return false;
      try {
        await idle.future.timeout(left);
      } on TimeoutException {
        return false;
      }
    }
  }
}

class _Placeholder extends StatefulWidget {
  const _Placeholder({super.key, required this.failed, required this.child});

  final bool failed;
  final Widget child;

  @override
  State<_Placeholder> createState() => _PlaceholderState();
}

class _PlaceholderState extends State<_Placeholder> {
  ImageCaptureController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context
        .dependOnInheritedWidgetOfExactType<ImageCaptureScope>()
        ?.controller;
    if (_controller == next) return;
    _controller?._remove(this);
    _controller = next?.._add(this, widget.failed);
  }

  @override
  void dispose() {
    _controller?._remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
