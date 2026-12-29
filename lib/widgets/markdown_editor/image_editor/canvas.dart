import 'dart:math' as math;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import 'document.dart';
import 'geometry.dart';
import 'layers.dart';
import 'renderer.dart';

typedef PenSettings = ({
  MarkTool tool,
  Color color,
  double width,
  bool fill,
  ArrowTips tips,
});

class PhotoCanvas extends StatefulWidget {
  const PhotoCanvas({
    super.key,
    required this.source,
    required this.history,
    required this.cropping,
    required this.cropRatio,
    required this.pen,
    required this.selection,
    required this.select,
    required this.edit,
  });

  final PhotoSource source;
  final PhotoHistory history;
  final bool cropping;
  final double? cropRatio;
  final PenSettings? pen;
  final int? selection;
  final ValueChanged<int?> select;
  final ValueChanged<int> edit;

  @override
  State<PhotoCanvas> createState() => PhotoCanvasState();
}

enum _Drag { pan, crop, mark, erase, move, transform }

class PhotoCanvasState extends State<PhotoCanvas> {
  PhotoViewport? _view;
  final _trail = _Trail();
  _Drag? _drag;
  Offset? _down;
  Offset _origin = Offset.zero;
  PhotoViewport? _startView;
  PhotoDocument? _start;
  int? _moving;
  Alignment? _edge;
  double _tolerance = 20;
  Offset? _previousTap;
  Duration? _previousTime;
  Duration _pressTime = Duration.zero;

  PhotoDocument get _doc => widget.history.current;
  int? get _selected {
    final i = widget.selection;
    return i != null && i < _doc.layers.length ? i : null;
  }

  /// 新的文字和表情插在当前可见图片中心。
  Offset get insertionPoint =>
      _view?.frame(_view!.box.center(Offset.zero)) ?? _doc.frame.crop.center;

  void fit() => setState(() => _view = null);

  void zoomBy(double factor, {Offset? anchor}) {
    final view = _view;
    if (view == null || _drag != null) return;
    setState(
      () => _view = view.zoomAt(anchor ?? view.box.center(Offset.zero), factor),
    );
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || _drag != null) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (mounted) {
        zoomBy(
          math.exp((-event.scrollDelta.dy / 450).clamp(-2.0, 2.0)),
          anchor: event.localPosition,
        );
      }
    });
  }

  @override
  void dispose() {
    _trail.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(PhotoCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cropping != widget.cropping) _view = null;
  }

  void _pointerDown(PointerDownEvent e) {
    _pressTime = e.timeStamp;
    _tolerance =
        e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.stylus
        ? 10
        : 22;
    if (_drag != null && e.pointer != 0) {
      _cancel();
      _down = null;
      return;
    }
    _down = e.localPosition;
  }

  void _tap(TapUpDetails details) {
    final v = _view;
    if (v == null) return;
    final p = details.localPosition;
    final point = v.frame(p);
    final pen = widget.pen;
    final doc = _doc;
    if (pen != null) {
      if (!v.bounds.contains(point)) return;
      if (pen.tool == MarkTool.eraser) {
        final hit = doc.hit(point, _tolerance / v.scale, inkOnly: true);
        if (hit != null) widget.history.commit(doc.remove(hit));
      } else if (pen.tool == MarkTool.free) {
        final layer = _stroke(point, pen).finish(doc.frame);
        if (layer != null) widget.history.commit(doc.add(layer));
      }
      return;
    }
    final hit = widget.cropping || !v.bounds.contains(point)
        ? null
        : doc.hit(point, _tolerance / v.scale);
    final twice =
        _previousTap != null &&
        _previousTime != null &&
        (_pressTime - _previousTime!) < kDoubleTapTimeout &&
        (p - _previousTap!).distance <= kDoubleTapSlop;
    _previousTap = twice ? null : p;
    _previousTime = _pressTime;
    widget.select(hit);
    if (!twice) return;
    if (hit != null && doc.layers[hit].graphic is PhotoLabel) {
      widget.edit(hit);
    } else if (hit == null) {
      if (v.zoom == 1) {
        zoomBy(2, anchor: p);
      } else {
        fit();
      }
    }
  }

  StrokeDraft _stroke(Offset at, PenSettings pen) => StrokeDraft(
    tool: pen.tool,
    start: at,
    color: pen.color,
    fill: pen.fill,
    tips: pen.tips,
    width: pen.width / _view!.scale,
  );

  void _begin(ScaleStartDetails details) {
    _previousTap = null;
    _drag = _Drag.pan;
    final view = _startView = _view!;
    final doc = _start = _doc;
    final p = _origin = details.pointerCount == 1
        ? _down ?? details.localFocalPoint
        : details.localFocalPoint;
    if (details.pointerCount > 1) return;
    final point = view.frame(p);
    if (widget.cropping) {
      final rect = view.project(doc.frame.crop);
      if (!rect.inflate(_tolerance).contains(p)) return;
      double axis(double min, double max, double x) {
        if ((x - min).abs() <= _tolerance && x < (min + max) / 2) return -1;
        if ((x - max).abs() <= _tolerance) return 1;
        return 0;
      }

      _edge = Alignment(
        axis(rect.left, rect.right, p.dx),
        axis(rect.top, rect.bottom, p.dy),
      );
      _drag = _Drag.crop;
      widget.history.begin();
      return;
    }
    final pen = widget.pen;
    if (pen != null) {
      if (!view.bounds.contains(point)) return;
      if (pen.tool == MarkTool.eraser) {
        _drag = _Drag.erase;
        widget.history.begin();
        _erase(point, view);
      } else {
        _drag = _Drag.mark;
        _trail.setStroke(_stroke(point, pen));
      }
      return;
    }
    final selected = _selected;
    if (selected != null) {
      final layer = doc.layers[selected];
      final handle = view.local(
        doc.frame.toFrame(layer.source(layer.graphic.bounds.bottomRight)),
      );
      if ((handle - p).distance <= _tolerance) {
        _moving = selected;
        _drag = _Drag.transform;
        widget.history.begin();
        return;
      }
    }
    final hit = view.bounds.contains(point)
        ? doc.hit(point, _tolerance / view.scale)
        : null;
    widget.select(hit);
    if (hit != null) {
      _drag = _Drag.move;
      _moving = hit;
      widget.history.begin();
    }
  }

  void _erase(Offset point, PhotoViewport view) {
    final doc = _doc;
    final hit = doc.hit(point, _tolerance / view.scale, inkOnly: true);
    if (hit != null) widget.history.preview(doc.remove(hit));
  }

  void _update(ScaleUpdateDetails details) {
    final view = _startView, doc = _start;
    if (_drag == null || view == null || doc == null) return;
    final p = details.localFocalPoint;
    final point = view.frame(p);
    final frame = doc.frame;
    final delta = (p - _origin) / view.scale;
    switch (_drag!) {
      case _Drag.pan:
        setState(
          () => _view = view.zoomAt(_origin, details.scale, delta: p - _origin),
        );
      case _Drag.mark:
        _trail.add(
          Offset(
            point.dx.clamp(view.bounds.left, view.bounds.right),
            point.dy.clamp(view.bounds.top, view.bounds.bottom),
          ),
        );
      case _Drag.erase:
        _erase(point, view);
      case _Drag.crop:
        final next = frame.resize(
          _edge!,
          delta,
          minExtent: math.min(32 / view.scale, frame.crop.shortestSide),
          ratio: widget.cropRatio,
        );
        widget.history.preview(doc.copyWith(frame: next));
      case _Drag.transform || _Drag.move:
        final index = _moving!;
        final layer = doc.layers[index];
        final center = frame.toFrame(layer.position);
        final next = center + delta;
        if (_drag == _Drag.transform) {
          final a = view.frame(_origin) - center;
          final b = point - center;
          if (a.distance * view.scale < 1) return;
          final scale = (layer.scale * b.distance / a.distance).clamp(
            .02,
            30.0,
          );
          widget.history.preview(
            doc.replace(
              index,
              layer.copyWith(
                scale: scale,
                angle:
                    layer.angle + frame.direction * (b.direction - a.direction),
              ),
            ),
          );
        } else {
          widget.history.preview(
            doc.replace(
              index,
              layer.copyWith(
                position: frame.toSource(
                  Offset(
                    next.dx.clamp(view.bounds.left, view.bounds.right),
                    next.dy.clamp(view.bounds.top, view.bounds.bottom),
                  ),
                ),
              ),
            ),
          );
        }
    }
  }

  void _end() {
    if (_drag == _Drag.mark) {
      final layer = _trail.stroke?.finish(_doc.frame);
      _trail.setStroke(null);
      if (layer != null) widget.history.commit(_doc.add(layer));
    } else if (_drag != null && _drag != _Drag.pan) {
      widget.history.finish();
    }
    _clear();
  }

  void _cancel() {
    if (_drag != null && _drag != _Drag.pan) {
      widget.history.finish(cancel: true);
    }
    _trail.setStroke(null);
    _clear();
  }

  void _clear() {
    _drag = null;
    _down = null;
    _start = null;
    _startView = null;
    _moving = null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    final labels = context.l10n;
    return Semantics(
      label: labels.imageEditor_canvas,
      onIncrease: () => zoomBy(1.2),
      onDecrease: () => zoomBy(1 / 1.2),
      child: MouseRegion(
        cursor: widget.cropping || widget.pen != null
            ? SystemMouseCursors.precise
            : _selected == null
            ? SystemMouseCursors.grab
            : SystemMouseCursors.move,
        child: Listener(
          onPointerDown: _pointerDown,
          onPointerCancel: (_) => _cancel(),
          onPointerSignal: _wheel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _begin,
            onScaleUpdate: _update,
            onScaleEnd: (_) => _end(),
            onTapUp: _tap,
            child: ClipRect(
              child: LayoutBuilder(
                builder: (context, limits) {
                  return ListenableBuilder(
                    listenable: widget.history,
                    builder: (context, _) {
                      final doc = _doc;
                      final bounds = widget.cropping
                          ? doc.frame.bounds
                          : doc.frame.crop;
                      final box = limits.biggest;
                      if (box.isEmpty || !box.isFinite) {
                        return const SizedBox.shrink();
                      }
                      if (_view?.box != box || _view?.bounds != bounds) {
                        _view = PhotoViewport(bounds: bounds, box: box);
                      }
                      final view = _view!;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: _PhotoPainter(widget.source, doc, view),
                            ),
                          ),
                          if (doc.layers.isNotEmpty || widget.cropping)
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _LayersPainter(
                                  widget.source,
                                  doc,
                                  view,
                                  widget.cropping,
                                  _selected,
                                  colors.accent,
                                ),
                              ),
                            ),
                          if (widget.pen != null)
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _ActiveStrokePainter(
                                  widget.source,
                                  doc,
                                  view,
                                  _trail,
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Trail extends ChangeNotifier {
  StrokeDraft? stroke;
  void setStroke(StrokeDraft? next) {
    stroke = next;
    notifyListeners();
  }

  void add(Offset p) {
    stroke?.extend(p);
    notifyListeners();
  }
}

class _PhotoPainter extends CustomPainter {
  const _PhotoPainter(this.source, this.document, this.viewport);
  final PhotoSource source;
  final PhotoDocument document;
  final PhotoViewport viewport;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    viewport.apply(canvas);
    canvas.clipRect(viewport.bounds);
    document.frame.apply(canvas);
    source.drawPhoto(canvas, document.look);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PhotoPainter oldDelegate) {
    final before = oldDelegate.document.frame;
    final after = document.frame;
    return source != oldDelegate.source ||
        oldDelegate.viewport != viewport ||
        oldDelegate.document.look != document.look ||
        before.turns != after.turns ||
        before.flipped != after.flipped ||
        before.tilt != after.tilt;
  }
}

class _LayersPainter extends CustomPainter {
  const _LayersPainter(
    this.source,
    this.document,
    this.viewport,
    this.cropping,
    this.selection,
    this.accent,
  );
  final PhotoSource source;
  final PhotoDocument document;
  final PhotoViewport viewport;
  final bool cropping;
  final int? selection;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = document.frame;
    if (document.layers.isNotEmpty) {
      canvas.save();
      viewport.apply(canvas);
      canvas.clipRect(viewport.bounds);
      frame.apply(canvas);
      source.drawLayers(canvas, document);
      canvas.restore();
    }
    if (cropping) {
      final rect = viewport.project(frame.crop);
      final path = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(viewport.project(frame.bounds))
        ..addRect(rect);
      canvas.drawPath(path, Paint()..color = FluxSwatches.black54);
      final pen = Paint()
        ..color = FluxSwatches.white70
        ..strokeWidth = 1
        ..style = PaintingStyle.stroke;
      canvas.drawRect(rect, pen);
      for (final f in [1 / 3, 2 / 3]) {
        final x = rect.left + rect.width * f, y = rect.top + rect.height * f;
        canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), pen);
        canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), pen);
      }
      pen
        ..strokeWidth = 3
        ..color = FluxSwatches.white;
      final length = math.min(18.0, rect.shortestSide / 4);
      for (final corner in [
        Alignment.topLeft,
        Alignment.topRight,
        Alignment.bottomLeft,
        Alignment.bottomRight,
      ]) {
        final p = corner.withinRect(rect);
        canvas.drawLine(p, p - Offset(corner.x * length, 0), pen);
        canvas.drawLine(p, p - Offset(0, corner.y * length), pen);
      }
    } else if (selection case final i?) {
      final layer = document.layers[i];
      final bounds = layer.graphic.bounds;
      Offset screen(Offset p) => viewport.local(frame.toFrame(layer.source(p)));
      final outline = Path()
        ..addPolygon([
          screen(bounds.topLeft),
          screen(bounds.topRight),
          screen(bounds.bottomRight),
          screen(bounds.bottomLeft),
        ], true);
      final pen = Paint()
        ..style = PaintingStyle.stroke
        ..color = FluxSwatches.black54
        ..strokeWidth = 2.5;
      canvas.drawPath(outline, pen);
      pen
        ..color = FluxSwatches.white
        ..strokeWidth = 1.5;
      canvas.drawPath(outline, pen);
      final handle = screen(bounds.bottomRight);
      canvas.drawCircle(handle, 8, Paint()..color = accent);
      canvas.drawCircle(handle, 8, pen);
    }
  }

  @override
  bool shouldRepaint(_LayersPainter oldDelegate) =>
      document != oldDelegate.document ||
      source != oldDelegate.source ||
      viewport != oldDelegate.viewport ||
      cropping != oldDelegate.cropping ||
      selection != oldDelegate.selection ||
      accent != oldDelegate.accent;
}

class _ActiveStrokePainter extends CustomPainter {
  _ActiveStrokePainter(this.source, this.document, this.viewport, this.trail)
    : super(repaint: trail);
  final PhotoSource source;
  final PhotoDocument document;
  final PhotoViewport viewport;
  final _Trail trail;

  @override
  void paint(Canvas canvas, Size size) {
    final graphic = trail.stroke?.preview;
    if (graphic == null) return;
    canvas.save();
    viewport.apply(canvas);
    canvas.clipRect(viewport.bounds);
    if (graphic.tool.masks) {
      canvas.clipPath(graphic.path);
      document.frame.apply(canvas);
      source.drawMask(canvas, graphic, document.look);
    } else {
      graphic.paint(canvas);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ActiveStrokePainter oldDelegate) =>
      oldDelegate.trail != trail ||
      oldDelegate.source != source ||
      oldDelegate.viewport != viewport ||
      oldDelegate.document.look != document.look;
}
