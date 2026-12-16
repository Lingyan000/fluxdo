import 'dart:async';
import 'dart:isolate';

import 'package:mermaid_core/mermaid_core.dart' as core;
import 'package:mermaid_flutter/mermaid_flutter.dart';

typedef _Label = (String, core.SceneTextStyle, double?);

/// 解析与图布局留在可终止的 isolate。Flutter 的 TextPainter 只能在主 isolate
/// 使用，先在后台收集去重后的测量请求，再用绘制时的真实字体尺寸完成布局。
Future<RenderScene> layoutMermaid(
  String source,
  bool dark,
  Future<void> cancelled,
) async {
  final port = ReceivePort();
  Isolate? worker;
  Timer? timeout;
  var stopped = false;
  void stop() {
    if (stopped) return;
    stopped = true;
    timeout?.cancel();
    worker?.kill(priority: Isolate.immediate);
    port.close();
  }

  cancelled.then((_) => stop());
  timeout = Timer(const Duration(seconds: 12), stop);
  try {
    // 直接等消息，取消和超时也能在 isolate 启动期间关闭端口、让出排版队列。
    unawaited(
      Isolate.spawn(
        _layout,
        (port.sendPort, source, dark),
        debugName: 'Mermaid',
        onError: port.sendPort,
        onExit: port.sendPort,
      ).then<void>((isolate) {
        if (stopped) {
          isolate.kill(priority: Isolate.immediate);
        } else {
          worker = isolate;
        }
      }, onError: (Object _) => stop()),
    );
    await for (final message in port) {
      switch (message) {
        case RenderScene scene:
          return scene;
        case FormatException error:
          throw error;
        case (SendPort reply, List<_Label> requests):
          final sizes = <core.Size>[];
          final slice = Stopwatch()..start();
          for (final (text, style, width) in requests) {
            sizes.add(
              const FlutterTextMeasurer().measure(text, style, maxWidth: width),
            );
            if (slice.elapsedMicroseconds >= 3000) {
              await Future<void>.delayed(Duration.zero);
              if (stopped) throw const FormatException();
              slice.reset();
            }
          }
          reply.send(sizes);
        default:
          throw StateError('Mermaid 排版线程退出');
      }
    }
    throw const FormatException();
  } finally {
    stop();
  }
}

class _Measurements implements core.TextMeasurer {
  final sizes = <_Label, core.Size>{};
  final missing = <_Label>{};
  int _characters = 0;

  @override
  core.Size measure(
    String text,
    core.SceneTextStyle style, {
    double? maxWidth,
  }) {
    final key = (text, style, maxWidth);
    final measured = sizes[key];
    if (measured != null) return measured;
    if (missing.add(key)) {
      _characters += text.length;
      if (missing.length + sizes.length > 4096 ||
          _characters > 200000 ||
          !style.fontSize.isFinite ||
          style.fontSize > 1024 ||
          style.fontSize < 0 ||
          (maxWidth != null && !(maxWidth >= 0))) {
        throw const FormatException();
      }
    }
    return const core.ApproximateTextMeasurer().measure(
      text,
      style,
      maxWidth: maxWidth,
    );
  }
}

Future<void> _layout((SendPort, String, bool) input) async {
  final (port, source, dark) = input;
  final metrics = _Measurements();
  final compiler = core.Mermaid(
    measurer: metrics,
    theme: dark ? MermaidTheme.darkTheme : MermaidTheme.defaultTheme,
    appearance: MermaidAppearance.classic,
    layout: MermaidLayout.dagre,
  );
  try {
    // 自动换行可能产生新测量项，限制往返次数，最后一轮剩余项使用库内估算。
    for (var pass = 0; ; pass++) {
      final scene = compiler.render(source);
      if (metrics.missing.isEmpty || pass == 2) {
        final size = scene.size;
        if (!size.width.isFinite ||
            !size.height.isFinite ||
            size.width <= 0 ||
            size.height <= 0 ||
            scene.nodes.isEmpty) {
          throw const FormatException();
        }
        Isolate.exit(port, scene);
      }
      final labels = metrics.missing.toList(growable: false);
      metrics.missing.clear();
      final reply = ReceivePort();
      port.send((reply.sendPort, labels));
      final values = await reply.first as List<core.Size>;
      metrics.sizes.addAll(Map.fromIterables(labels, values));
    }
  } on MermaidParseException catch (error) {
    final message = error.toString();
    Isolate.exit(
      port,
      FormatException(
        message.length > 320 ? message.substring(0, 320) : message,
      ),
    );
  } catch (_) {
    Isolate.exit(port, const FormatException());
  }
}
