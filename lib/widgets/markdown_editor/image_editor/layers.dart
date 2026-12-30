import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import 'geometry.dart';

enum MarkTool {
  free,
  arrow,
  line,
  rectangle,
  circle,
  dashed,
  dashDot,
  hexagon,
  polygon,
  eraser;

  bool get canFill => switch (this) {
    rectangle || circle || hexagon || polygon => true,
    _ => false,
  };
}

enum ArrowTips { none, end, start, both }

enum LabelFill { none, dark, light, ink }

// 列表和导出段落使用同一组系统彩色表情字体，避免被正文的单色字形截获。
const photoEmojiFonts = [
  'Apple Color Emoji',
  'Segoe UI Emoji',
  'Noto Color Emoji',
];

/// 标注使用局部坐标。图层变换与底图的裁剪、旋转相互独立。
@immutable
class PhotoLayer {
  const PhotoLayer({
    required this.graphic,
    required this.position,
    this.scale = 1,
    this.angle = 0,
    this.flipped = false,
  });

  factory PhotoLayer.place(PhotoFrame frame, Graphic graphic, Offset at) =>
      PhotoLayer(
        graphic: graphic,
        position: frame.toSource(at),
        scale: 1 / frame.scale,
        angle: -frame.angle,
        flipped: frame.flipped,
      );

  final Graphic graphic;
  final Offset position;
  final double scale;
  final double angle;
  final bool flipped;

  PhotoLayer copyWith({
    Graphic? graphic,
    Offset? position,
    double? angle,
    double? scale,
    bool? flipped,
  }) => PhotoLayer(
    graphic: graphic ?? this.graphic,
    position: position ?? this.position,
    angle: angle ?? this.angle,
    scale: scale ?? this.scale,
    flipped: flipped ?? this.flipped,
  );

  double get _sx => flipped ? -scale : scale;

  Offset local(Offset source) {
    final d = rotatePoint(source - position, -angle);
    return Offset(d.dx / _sx, d.dy / scale);
  }

  Offset source(Offset local) =>
      position + rotatePoint(Offset(local.dx * _sx, local.dy * scale), angle);

  void apply(Canvas canvas) {
    canvas.translate(position.dx, position.dy);
    canvas.rotate(angle);
    canvas.scale(_sx, scale);
  }

  bool hit(Offset source, double tolerance) =>
      graphic.hit(local(source), tolerance / scale);
}

sealed class Graphic {
  Rect get bounds;
  bool get canEdit => this is PhotoLabel || this is PhotoSticker;
  bool get isSticker => switch (this) {
    PhotoSticker() || PhotoLabel(emoji: true) => true,
    _ => false,
  };
  bool hit(Offset point, double tolerance) =>
      bounds.inflate(tolerance).contains(point);
  void paint(Canvas canvas);
}

/// 段落只在新增或编辑文本时排版。缩放、移动和旋转复用字形。
final class PhotoLabel extends Graphic {
  PhotoLabel({
    required this.text,
    required this.color,
    required this.fontSize,
    required this.maxWidth,
    this.fontSizeBasis,
    this.emoji = false,
    this.bold = false,
    this.outline = false,
    this.shadow = false,
    this.align = TextAlign.center,
    this.fill = LabelFill.none,
    this.direction = TextDirection.ltr,
    this.fontFamily,
    this.fontFamilyFallback,
  });

  final String text;
  final Color color;
  final double fontSize;
  final double maxWidth;

  /// 首次放置时的裁框短边。重开文字面板时沿用同一字号刻度。
  final double? fontSizeBasis;
  final bool emoji;
  final bool bold, outline, shadow;
  final TextAlign align;
  final LabelFill fill;
  final TextDirection direction;
  final String? fontFamily;
  final List<String>? fontFamilyFallback;

  Color? get _background => switch (fill) {
    LabelFill.none => null,
    LabelFill.dark => FluxSwatches.black87,
    LabelFill.light => FluxSwatches.white,
    LabelFill.ink => color,
  };

  late final ui.Paragraph _paragraph = _layout();

  late final ui.Paragraph _stroke = _layout(stroke: true);
  ui.Paragraph _layout({bool stroke = false}) {
    final foreground = fill != LabelFill.ink
        ? color
        : color.computeLuminance() > .4
        ? FluxSwatches.black
        : FluxSwatches.white;
    final edge = foreground.computeLuminance() > .4
        ? FluxSwatches.black
        : FluxSwatches.white;
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textDirection: direction,
              textAlign: align,
              fontSize: fontSize,
              fontFamily: fontFamily,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: stroke ? null : foreground,
              foreground: !stroke
                  ? null
                  : (Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeJoin = StrokeJoin.round
                      ..strokeWidth = fontSize * .12
                      ..color = edge.withValues(alpha: color.a)),
              shadows: shadow && (stroke || !outline)
                  ? [
                      Shadow(
                        color: FluxSwatches.black.withValues(
                          alpha: color.a * .76,
                        ),
                        offset: Offset(fontSize * .04, fontSize * .08),
                        blurRadius: fontSize * .13,
                      ),
                    ]
                  : null,
              // 指定后备字体时，段落样式中的主字体不会自动加入这个文字片段。
              fontFamily: fontFamily,
              fontFamilyFallback: fontFamilyFallback,
              fontWeight: bold ? FontWeight.w800 : FontWeight.normal,
            ),
          )
          ..addText(text);
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: maxWidth));
    final width = math.min(
      maxWidth,
      paragraph.maxIntrinsicWidth.ceilToDouble() + 1,
    );
    if (width < maxWidth) {
      paragraph.layout(ui.ParagraphConstraints(width: width));
    }
    return paragraph;
  }

  @override
  late final Rect bounds = Rect.fromCenter(
    center: Offset.zero,
    width: _paragraph.width + fontSize * (emoji ? .12 : .48),
    height: _paragraph.height + fontSize * (emoji ? 0 : .24),
  );

  @override
  void paint(Canvas canvas) {
    final background = _background;
    if (background != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(bounds, Radius.circular(fontSize * .16)),
        Paint()..color = background,
      );
    }
    if (outline) {
      canvas.drawParagraph(
        _stroke,
        Offset(-_paragraph.width / 2, -_paragraph.height / 2),
      );
    }
    canvas.drawParagraph(
      _paragraph,
      Offset(-_paragraph.width / 2, -_paragraph.height / 2),
    );
  }
}

/// 本机图片贴纸保留透明通道，副本共享同一份解码结果。
final class PhotoSticker extends Graphic {
  PhotoSticker(this.image, Size area) {
    final size = Size(image.width.toDouble(), image.height.toDouble());
    final target =
        size *
        math.min(
          area.width * .38 / size.width,
          area.height * .38 / size.height,
        );
    bounds = Rect.fromCenter(
      center: Offset.zero,
      width: target.width,
      height: target.height,
    );
  }

  final ui.Image image;
  @override
  late final Rect bounds;

  @override
  void paint(Canvas canvas) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      bounds,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }
}

/// 签名整组作为矢量图层保留，缩放和导出时无需放大位图。
final class PhotoSignature extends Graphic {
  PhotoSignature({
    required this.path,
    required this.color,
    required this.width,
  });

  final Path path;
  final Color color;
  final double width;
  @override
  late final Rect bounds = path.getBounds().inflate(width * 2);

  @override
  void paint(Canvas canvas) {
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }
}

final class InkGraphic extends Graphic {
  InkGraphic({
    required this.tool,
    required this.path,
    required this.width,
    required this.color,
    required this.filled,
  });
  final MarkTool tool;
  final Path path;
  final double width;
  final Color color;
  final bool filled;

  @override
  late final Rect bounds = path.getBounds().inflate(filled ? 0 : width / 2);

  @override
  bool hit(Offset point, double tolerance) {
    if (!super.hit(point, tolerance)) return false;
    if (filled) return path.contains(point);
    // 先通过包围框筛选，细线和空心形状只有靠近笔迹时命中。
    final radius = width / 2 + tolerance;
    for (final metric in path.computeMetrics()) {
      final step = math.max(1.0, radius / 2);
      for (
        double distance = 0;
        distance < metric.length + step;
        distance += step
      ) {
        final tangent = metric.getTangentForOffset(
          math.min(distance, metric.length),
        );
        if (tangent != null &&
            (tangent.position - point).distanceSquared <= radius * radius) {
          return true;
        }
      }
    }
    return false;
  }

  @override
  void paint(Canvas canvas) => canvas.drawPath(
    path,
    Paint()
      ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round,
  );
}

/// 自由笔迹按采样增量扩展路径，抬笔时再把路径转换为以图层中心为原点的局部坐标。
class StrokeDraft {
  StrokeDraft({
    required this.tool,
    required this.start,
    required this.width,
    required this.color,
    required bool fill,
    this.tips = ArrowTips.none,
  }) : filled = tool.canFill && fill,
       end = start,
       _first = start,
       _last = start {
    _path.moveTo(start.dx, start.dy);
  }

  final MarkTool tool;
  final Offset start;
  final Color color;
  final double width;
  final bool filled;
  final ArrowTips tips;
  Offset end, _first, _last;
  Path _path = Path();

  void extend(Offset next) {
    if ((next - end).distanceSquared < math.min(.25, width * width * .01)) {
      return;
    }
    if (tool == MarkTool.free || tool == MarkTool.polygon) {
      if ((_first - start).distance < width * 2) _first = next;
      if ((_last - next).distance > width * 2) _last = end;
      if (tool == MarkTool.free) {
        final mid = (next + end) / 2;
        _path.quadraticBezierTo(end.dx, end.dy, mid.dx, mid.dy);
      } else {
        _path.lineTo(next.dx, next.dy);
      }
    } else {
      _path = _shape(next);
    }
    end = next;
  }

  Path _shape(Offset next) {
    final path = Path();
    final bounds = Rect.fromPoints(start, next);
    switch (tool) {
      case MarkTool.circle:
        path.addOval(bounds);
      case MarkTool.rectangle:
        path.addRect(bounds);
      case MarkTool.hexagon:
        path.addPolygon([
          for (int i = 0; i < 6; i++)
            bounds.center +
                Offset(
                  math.cos(i * math.pi / 3) * bounds.width / 2,
                  math.sin(i * math.pi / 3) * bounds.height / math.sqrt(3),
                ),
        ], true);
      case MarkTool.dashed || MarkTool.dashDot:
        final d = next - start;
        final length = d.distance;
        if (length == 0) return path;
        final v = d / length;
        final step = math.max(.25, width);
        for (
          var t = 0.0;
          t < length;
          t += step * (tool == MarkTool.dashed ? 5 : 7)
        ) {
          final a = start + v * t,
              b = start + v * math.min(t + step * 3, length);
          path
            ..moveTo(a.dx, a.dy)
            ..lineTo(b.dx, b.dy);
          if (tool == MarkTool.dashDot && t + step * 5 < length) {
            final dot = start + v * (t + step * 5);
            path
              ..moveTo(dot.dx, dot.dy)
              ..lineTo(dot.dx + .01, dot.dy);
          }
        }
      case MarkTool.arrow || MarkTool.line:
        path
          ..moveTo(start.dx, start.dy)
          ..lineTo(next.dx, next.dy);
        if (tool == MarkTool.arrow) _arrow(path, next, start);
      case MarkTool.eraser || MarkTool.polygon || MarkTool.free:
        break;
    }
    return path;
  }

  void _arrow(Path path, Offset tip, Offset from) {
    if (tip == from) return;
    final angle = (from - tip).direction;
    final length = math.min(
      tool == MarkTool.arrow
          ? (tip - from).distance * .6
          : (end - start).distance,
      width * 4.5,
    );
    for (final sign in [-1, 1]) {
      final p = tip + Offset.fromDirection(angle + sign * .56, length);
      path
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(p.dx, p.dy);
    }
  }

  InkGraphic _ink(Path path, {bool? solid}) => InkGraphic(
    tool: tool,
    path: path,
    width: width,
    color: color,
    filled: solid ?? filled,
  );

  InkGraphic get preview => _ink(_path);

  PhotoLayer? finish(PhotoFrame frame) {
    if (start == end && _path.getBounds().isEmpty) {
      if (tool != MarkTool.free) return null;
      final dot = Path()
        ..addOval(Rect.fromCircle(center: Offset.zero, radius: width / 2));
      return PhotoLayer.place(frame, _ink(dot, solid: true), start);
    }
    if (tool == MarkTool.polygon) _path.close();
    if (tool == MarkTool.free) {
      _path.lineTo(end.dx, end.dy);
      if (tips == ArrowTips.both || tips == ArrowTips.end) {
        _arrow(_path, end, _last);
      }
      if (tips == ArrowTips.both || tips == ArrowTips.start) {
        _arrow(_path, start, _first);
      }
    }
    final rect = _path.getBounds();
    if (rect.isEmpty && filled) return null;
    return PhotoLayer.place(
      frame,
      _ink(_path.shift(-rect.center)),
      rect.center,
    );
  }
}
