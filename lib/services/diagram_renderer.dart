import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:mermaid_core/mermaid_core.dart' as core;
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:synchronized/synchronized.dart';

import 'graphviz_renderer.dart';
import 'mermaid_renderer.dart';
import 'svg_resvg_service.dart';

/// 预览和位图导出共享上限，避免超长图被放大到不可控的纹理大小。
double _pixelScale(double width, double height) => math.min(
  3.0,
  math.min(
    SvgResvgService.maxDimension / math.max(width, height),
    math.sqrt(6000000 / (width * height)),
  ),
);

sealed class DiagramFrame {
  const DiagramFrame();
  void dispose() {}
}

final class MermaidFrame extends DiagramFrame {
  const MermaidFrame(this.scene);
  final RenderScene scene;

  /// 全屏底色独立于主题。透明图使用和正文、导出相同的底色，避免文字看不清。
  RenderScene withBackground(ui.Color background) =>
      scene.background?.alpha == 255
      ? scene
      : RenderScene(
          size: scene.size,
          nodes: scene.nodes,
          background: core.Color(background.toARGB32()),
        );

  Future<Uint8List> toPng(ui.Color background) {
    final size = scene.size;
    final scale = _pixelScale(size.width, size.height);
    final opaque = withBackground(background);
    return renderSceneToPng(opaque, pixelRatio: scale);
  }
}

final class GraphvizFrame extends DiagramFrame {
  const GraphvizFrame(this.image);
  final ui.Image image;
  @override
  void dispose() => image.dispose();
}

/// 只在本地排版。串行限制同时运行的布局任务数，等待期间已离屏的任务直接跳过。
abstract final class DiagramRenderer {
  static const graphvizEngines = [
    'dot',
    'neato',
    'circo',
    'fdp',
    'osage',
    'twopi',
  ];
  static final _layout = Lock();

  static Future<DiagramFrame> render({
    required String source,
    required String? engine,
    required bool dark,
    required Future<void> cancelled,
  }) async {
    if (source.length > 50000 ||
        source.trim().isEmpty ||
        source.contains('\x00')) {
      throw const FormatException();
    }
    var stopped = false;
    cancelled.then((_) => stopped = true);
    void checkActive() {
      if (stopped) throw const FormatException();
    }

    if (engine == null) {
      final scene = await _layout.synchronized(() {
        checkActive();
        return layoutMermaid(source, dark, cancelled);
      });
      return MermaidFrame(scene);
    }

    final svg = await _layout.synchronized(() {
      checkActive();
      return layoutGraphviz(
        source,
        graphvizEngines.contains(engine) ? engine : graphvizEngines.first,
        cancelled,
      );
    });
    checkActive();
    // 复用静态 SVG 的后台光栅化、系统字体、同图合并与有界缓存。宽图保留放大分辨率。
    final size = _sizeFor(svg);
    final result = await SvgResvgService.renderWithinBounds(
      svg,
      maxWidth: size.$1,
      maxHeight: size.$2,
    );
    if (result == null) throw const FormatException();
    return GraphvizFrame(result.image);
  }

  // 只读本机 Graphviz 输出的根 viewBox，保持原来的 3 倍比例、单边和总像素限制。
  static final _viewBox = RegExp(r'<svg\s[^>]*\bviewBox="([^"]+)"');
  static (int, int) _sizeFor(String svg) {
    final match = _viewBox.firstMatch(svg);
    final box = match?[1]?.trim().split(RegExp(r'\s+'));
    if (box == null || box.length != 4) throw const FormatException();
    final w = double.parse(box[2]);
    final h = double.parse(box[3]);
    if (!(w > 0 && h > 0 && w.isFinite && h.isFinite)) {
      throw const FormatException();
    }
    final scale = _pixelScale(w, h);
    return ((w * scale).floor(), (h * scale).floor());
  }
}
