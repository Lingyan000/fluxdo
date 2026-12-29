import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart' show ScenePainter;

import '../../pages/image_viewer_page.dart';
import '../../services/diagram_renderer.dart';
import '../../theme/app_colors.dart';
import '../common/image_capture_scope.dart';

/// 编辑器预览、正文图表和大图共用同一套排版、取消和帧生命周期。
class DiagramView extends StatefulWidget {
  const DiagramView({
    super.key,
    required this.source,
    this.engine,
    this.delay = Duration.zero,
    this.keepFrameWhileEditing = false,
    required this.loading,
    required this.errorBuilder,
    required this.builder,
  });

  final String source;
  final String? engine;
  final Duration delay;

  /// 仅连续编辑同一份草稿时使用。正文切换到另一篇帖子时不能展示旧图。
  final bool keepFrameWhileEditing;
  final Widget loading;
  final Widget Function(String error, VoidCallback retry) errorBuilder;
  final Widget Function(Widget canvas, VoidCallback openViewer) builder;

  @override
  DiagramViewState createState() => DiagramViewState();
}

class DiagramViewState extends State<DiagramView> {
  Timer? _timer;
  Completer<void>? _cancel;
  DiagramFrame? _frame;
  String? _error;
  bool _pending = false;
  bool _openWhenReady = false;
  bool? _dark;

  /// 图表和工具栏都打开当前帧。读取此刻的帧，避免引用已经被替换的像素句柄。
  void openViewer() {
    if (!mounted) return;
    // 工具栏比图表先出现。加载中连续点放大也只打开一次，不另起排版任务。
    if (_pending) {
      _openWhenReady = true;
      return;
    }
    switch (_frame) {
      case GraphvizFrame(:final image):
        ImageViewerPage.openDecoded(context, image);
      case final MermaidFrame frame:
        final background = context.appColors.codeBackground;
        final scene = frame.withBackground(background);
        ImageViewerPage.openCanvas(
          context,
          size: Size(scene.size.width, scene.size.height),
          paint: ScenePainter(scene).paint,
          exportPng: () => frame.toPng(background),
        );
      case null:
        return;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dark = FluxTheme.of(context).brightness == Brightness.dark;
    if (dark != _dark) {
      _dark = dark;
      _schedule();
    }
  }

  @override
  void didUpdateWidget(DiagramView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.engine != widget.engine) {
      _schedule(
        keepFrame:
            widget.keepFrameWhileEditing &&
            (oldWidget.engine == null) == (widget.engine == null),
      );
    }
  }

  void _cancelRender() {
    _timer?.cancel();
    _cancel?.complete();
  }

  void _schedule({bool keepFrame = false}) {
    _cancelRender();
    _openWhenReady = false;
    if (!keepFrame) {
      _frame?.dispose();
      _frame = null;
    }
    _pending = true;
    _error = null;
    final cancel = _cancel = Completer<void>();
    _timer = Timer(widget.delay, () async {
      try {
        final frame = await DiagramRenderer.render(
          source: widget.source,
          engine: widget.engine,
          dark: _dark!,
          cancelled: cancel.future,
        );
        if (!mounted || cancel.isCompleted) {
          frame.dispose();
          return;
        }
        setState(() {
          _pending = false;
          _frame?.dispose();
          _frame = frame;
        });
      } catch (e) {
        if (!cancel.isCompleted) {
          setState(() {
            _pending = false;
            _frame?.dispose();
            _frame = null;
            _error = e is FormatException ? e.message : '';
          });
        }
        return;
      }
      if (_openWhenReady && ModalRoute.isCurrentOf(context) != false) {
        _openWhenReady = false;
        openViewer();
      }
    });
  }

  @override
  void dispose() {
    _cancelRender();
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = _frame;
    if (frame != null) {
      final child = widget.builder(DiagramCanvas(frame), openViewer);
      return widget.keepFrameWhileEditing
          ? IgnorePointer(ignoring: _pending, child: child)
          : child;
    }
    final error = _error;
    if (error != null) {
      return ImageCaptureScope.placeholder(
        context,
        widget.errorBuilder(error, () => setState(_schedule)),
        failed: true,
      );
    }
    return ImageCaptureScope.placeholder(context, widget.loading);
  }
}

/// 仅绘制静态场景，不执行源码中的点击回调或导航。
class DiagramCanvas extends StatelessWidget {
  const DiagramCanvas(this.frame, {super.key});
  final DiagramFrame frame;

  @override
  Widget build(BuildContext context) => switch (frame) {
    MermaidFrame(:final scene) => FittedBox(
      fit: BoxFit.contain,
      child: CustomPaint(
        size: Size(scene.size.width, scene.size.height),
        painter: ScenePainter(scene),
      ),
    ),
    GraphvizFrame(:final image) => RawImage(
      image: image,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    ),
  };
}
