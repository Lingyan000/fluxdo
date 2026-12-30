import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import 'correction.dart';
import 'document.dart';
import 'geometry.dart';
import 'layers.dart';
import 'privacy.dart';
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
    this.editDraft,
    this.onDraftChanged,
    this.duplicate,
    this.remove,
    this.flip,
    this.compare = false,
    this.privacy,
    this.freeTransform = false,
    this.correcting = false,
  });

  final PhotoSource source;
  final PhotoHistory history;
  final bool cropping;
  final bool compare;
  final PhotoPrivacy? privacy;
  final bool freeTransform;
  final bool correcting;
  final double? cropRatio;
  final PenSettings? pen;
  final int? selection;
  final ValueChanged<int?> select;
  final ValueChanged<int> edit;
  final VoidCallback? duplicate, remove, flip;
  final ValueChanged<PhotoLayer>? editDraft;
  final VoidCallback? onDraftChanged;

  @override
  State<PhotoCanvas> createState() => PhotoCanvasState();
}

enum _Drag { pan, mask, crop, corner, mark, erase, move, transform, pinch }

class PhotoCanvasState extends State<PhotoCanvas> {
  PhotoViewport? _view;
  final _trail = _Trail();
  _Drag? _drag;
  Rect? _maskDraft;
  Offset? _down;
  Offset _origin = Offset.zero;
  PhotoViewport? _startView;
  PhotoDocument? _start;
  int? _moving;
  Alignment? _edge;
  int? _corner;
  double _tolerance = 20;
  Offset? _previousTap;
  Duration? _previousTime;
  Duration _pressTime = Duration.zero;

  // 文字占位只存在于画布上。用户可以先摆放，再输入，空占位不会进入历史或导出。
  PhotoLayer? _draft;
  Graphic? get draftGraphic => _draft?.graphic;

  void placeText(PhotoLabel placeholder) {
    setState(
      () => _draft = PhotoLayer.place(
        widget.history.current.frame,
        placeholder,
        insertionPoint,
      ),
    );
    widget.onDraftChanged?.call();
  }

  void dismissDraft() {
    if (_draft == null) return;
    setState(() => _draft = null);
    widget.onDraftChanged?.call();
  }

  void editDraft() {
    final draft = _draft;
    if (draft == null) return;
    dismissDraft();
    widget.editDraft?.call(draft);
  }

  PhotoDocument get _doc {
    final doc = widget.history.current;
    return _draft == null ? doc : doc.add(_draft!);
  }

  void _preview(PhotoDocument doc) {
    if (_draft != null) {
      setState(() => _draft = doc.layers.last);
    } else {
      widget.history.preview(doc);
    }
  }

  int? get _selected {
    if (_draft != null) return widget.history.current.layers.length;
    final i = widget.selection;
    return i != null && i < _doc.layers.length ? i : null;
  }

  /// 新的文字和表情插在当前可见图片中心。
  Offset get insertionPoint =>
      _view?.frame(_view!.box.center(Offset.zero)) ?? _doc.frame.crop.center;

  /// 落点要按当前的缩放、平移和裁框换算，留白区域不接收贴纸。
  Offset? stickerDropPoint(Offset global) {
    final view = _view;
    final box = context.findRenderObject();
    if (view == null || box is! RenderBox) return null;
    final local = box.globalToLocal(global);
    if (!(Offset.zero & box.size).contains(local)) return null;
    final point = view.frame(local);
    return view.bounds.contains(point) ? point : null;
  }

  /// 点选时先尝试可见中心。中心被占用时就近错开，便于继续选中上一张。
  Offset stickerPosition(Size size) {
    final view = _view;
    final center = insertionPoint;
    if (view == null || _doc.layers.isEmpty) return center;
    final visible = Rect.fromPoints(
      view.frame(Offset.zero),
      view.frame(view.box.bottomRight(Offset.zero)),
    ).intersect(view.bounds);
    final step = math.min(size.longestSide, visible.shortestSide * .32);
    if (step <= 0) return center;
    for (final y in [0, 1, -1]) {
      for (final x in [0, 1, -1]) {
        final p = center + Offset(x * step, y * step);
        if (!visible.contains(p)) continue;
        if (_doc.hit(p, step * .12) == null) return p;
      }
    }
    return center;
  }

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
    final privacy = widget.privacy;
    if (privacy != null) {
      if (v.bounds.contains(point)) privacy.tap(doc.frame.pixelAt(point));
      return;
    }
    if (_draft != null) {
      if (doc.hit(point, _tolerance / v.scale) == _selected) {
        editDraft();
      } else {
        dismissDraft();
      }
      return;
    }
    if (pen != null) {
      if (!v.bounds.contains(point)) return;
      if (pen.tool == MarkTool.eraser) {
        final hit = doc.hit(point, _tolerance / v.scale, inkOnly: true);
        if (hit != null) widget.history.commit(doc.remove(hit));
      } else {
        // 轻点已放好的对象即可重新选中。直接拖仍按当前画笔绘制。
        final hit = doc.hit(point, _tolerance / v.scale);
        if (hit != null && doc.layers[hit].graphic is! InkGraphic) {
          widget.select(hit);
        } else if (pen.tool == MarkTool.free) {
          final layer = _stroke(point, pen).finish(doc.frame);
          if (layer != null) widget.history.commit(doc.add(layer));
        }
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
    final selected = _selected;
    widget.select(hit);
    if (!twice && (selected == null || selected != hit)) return;
    if (hit != null && doc.layers[hit].graphic.canEdit) {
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
    if (details.pointerCount > 1) {
      final i = _selected;
      if (i != null &&
          !widget.cropping &&
          doc.layers[i].hit(
            doc.frame.toSource(view.frame(p)),
            _tolerance / view.scale / doc.frame.scale,
          )) {
        _drag = _Drag.pinch;
        _moving = i;
        if (_draft == null) widget.history.begin();
      }
      return;
    }
    final point = view.frame(p);
    if (widget.cropping) {
      if (widget.freeTransform) {
        final rect = view.project(doc.frame.bounds);
        var nearest = _tolerance;
        for (final (i, corner) in doc.frame.correction.quad.handles.indexed) {
          final distance = (_projectCorner(rect, corner) - p).distance;
          if (distance < nearest) {
            _corner = i;
            nearest = distance;
          }
        }
        if (_corner != null) {
          _drag = _Drag.corner;
          if (_draft == null) widget.history.begin();
        }
        return;
      }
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
      if (_draft == null) widget.history.begin();
      return;
    }
    if (widget.privacy != null) {
      if (widget.privacy!.mode == MaskMode.manual &&
          view.bounds.contains(point)) {
        _drag = _Drag.mask;
      }
      return;
    }
    final pen = _draft == null ? widget.pen : null;
    if (pen != null) {
      if (!view.bounds.contains(point)) return;
      if (pen.tool == MarkTool.eraser) {
        _drag = _Drag.erase;
        if (_draft == null) widget.history.begin();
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
      final handle = _selectionCorners(layer, doc.frame, view)[2];
      if ((handle - p).distance <= _tolerance) {
        _moving = selected;
        _drag = _Drag.transform;
        if (_draft == null) widget.history.begin();
        return;
      }
    }
    final hit = view.bounds.contains(point)
        ? doc.hit(point, _tolerance / view.scale)
        : null;
    if (_draft != null && hit != selected) return;
    if (_draft == null) widget.select(hit);
    if (hit != null) {
      _drag = _Drag.move;
      _moving = hit;
      if (_draft == null) widget.history.begin();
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
      case _Drag.mask:
        setState(
          () => _maskDraft = Rect.fromPoints(
            view.frame(_origin),
            point,
          ).intersect(view.bounds),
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
      case _Drag.corner:
        final correction = frame.correction;
        final quad = correction.quad.move(
          _corner!,
          Offset(delta.dx / frame.size.width, delta.dy / frame.size.height),
        );
        _preview(
          doc.copyWith(frame: frame.correct(correction.copyWith(quad: quad))),
        );
      case _Drag.crop:
        final next = frame.resize(
          _edge!,
          delta,
          minExtent: math.min(32 / view.scale, frame.crop.shortestSide),
          ratio: widget.cropRatio,
        );
        widget.history.preview(doc.copyWith(frame: next));
      case _Drag.pinch:
        final i = _moving!;
        final layer = doc.layers[i];
        final center = frame.toFrame(layer.position);
        final scale = (layer.scale * details.scale).clamp(.02, 30.0);
        final next =
            point +
            rotatePoint(center - view.frame(_origin), details.rotation) *
                (scale / layer.scale);
        _preview(
          doc.replace(
            i,
            layer.copyWith(
              scale: scale,
              angle: layer.angle + frame.direction * details.rotation,
              position: frame.toSource(
                Offset(
                  next.dx.clamp(view.bounds.left, view.bounds.right),
                  next.dy.clamp(view.bounds.top, view.bounds.bottom),
                ),
              ),
            ),
          ),
        );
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
          _preview(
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
          _preview(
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
    if (_drag == _Drag.mask) {
      final draft = _maskDraft;
      if (draft != null && draft.shortestSide * _startView!.scale >= 4) {
        widget.privacy?.add(_start!.frame.pixelBounds(draft));
      }
    } else if (_drag == _Drag.mark) {
      final layer = _trail.stroke?.finish(_doc.frame);
      _trail.setStroke(null);
      if (layer != null) widget.history.commit(_doc.add(layer));
    } else if (_draft == null && _drag != null && _drag != _Drag.pan) {
      widget.history.finish();
    }
    _clear();
  }

  void _cancel() {
    if (_drag != null && _drag != _Drag.pan) {
      if (_draft != null) {
        setState(() => _draft = _start!.layers.last);
      } else {
        widget.history.finish(cancel: true);
      }
    }
    _trail.setStroke(null);
    _clear();
  }

  void _clear() {
    if (_maskDraft != null) setState(() => _maskDraft = null);
    _drag = null;
    _down = null;
    _start = null;
    _startView = null;
    _moving = null;
    _corner = null;
  }

  List<Widget> _handles(
    BuildContext context,
    PhotoDocument doc,
    PhotoViewport view,
    int index,
  ) {
    final s = context.l10n;
    final layer = doc.layers[index];
    final corners = _selectionCorners(layer, doc.frame, view);
    Widget button(int i, Object icon, String name, VoidCallback? tap) {
      final center = corners[i];
      final face = Center(
        child: Container(
          width: 25,
          height: 25,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: FluxSwatches.white,
            shape: FluxTheme.of(context).shapes.circle(),
            shadows: const [
              BoxShadow(color: FluxSwatches.black54, blurRadius: 3),
            ],
          ),
          child: AppIcon(icon, size: 16, color: FluxSwatches.black),
        ),
      );
      return Positioned(
        left: center.dx - 21,
        top: center.dy - 21,
        width: 42,
        height: 42,
        child: tap == null
            ? Semantics(
                container: true,
                label: name,
                child: IgnorePointer(child: face),
              )
            : FluxPressable(semanticLabel: name, onTap: tap, child: face),
      );
    }

    return [
      if (_draft != null)
        button(0, AppIcons.edit, s.common_edit, editDraft)
      else if (widget.duplicate != null)
        button(0, AppIcons.copy, s.imageEditor_duplicate, widget.duplicate),
      if (widget.remove != null)
        button(
          1,
          AppIcons.close,
          s.common_delete,
          _draft == null ? widget.remove : dismissDraft,
        ),
      button(2, AppIcons.expand, s.imageEditor_rotateScale, null),
      if (widget.flip != null &&
          (layer.graphic is PhotoSignature || layer.graphic.isSticker))
        button(
          3,
          AppIcons.flipHorizontal,
          s.imageEditor_flipHorizontal,
          widget.flip,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    return Semantics(
      label: labels.imageEditor_canvas,
      onIncrease: () => zoomBy(1.2),
      onDecrease: () => zoomBy(1 / 1.2),
      child: MouseRegion(
        cursor:
            widget.cropping ||
                widget.pen != null ||
                widget.privacy?.mode == MaskMode.manual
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
                      final doc = widget.compare
                          ? widget.history.initial
                          : _doc;
                      final bounds = widget.cropping
                          ? doc.frame.bounds
                          : doc.frame.crop;
                      final box = limits.biggest;
                      if (box.isEmpty || !box.isFinite) {
                        return const SizedBox.shrink();
                      }
                      final old = _view;
                      final inset = widget.freeTransform ? 12.0 : 0.0;
                      final view =
                          old == null ||
                              old.bounds != bounds ||
                              old.inset != inset
                          ? PhotoViewport(
                              bounds: bounds,
                              box: box,
                              inset: inset,
                            )
                          : old.resized(box);
                      if (!widget.compare) _view = view;
                      final free = widget.freeTransform && !widget.compare;
                      final photo = free
                          ? doc.copyWith(
                              frame: doc.frame.correct(
                                doc.frame.correction.copyWith(
                                  quad: const PhotoQuad(),
                                ),
                              ),
                            )
                          : doc;
                      final source = widget.compare
                          ? widget.source
                          : widget.source.protectedFor(doc.masks);
                      return _PhotoOrientation(
                        frame: doc.frame,
                        view: view,
                        enabled:
                            widget.cropping &&
                            !widget.correcting &&
                            !isReducedMotionEnabled(context),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _PhotoPainter(source, photo, view),
                              ),
                            ),
                            if (!widget.compare &&
                                (doc.layers.isNotEmpty || widget.cropping))
                              RepaintBoundary(
                                child: CustomPaint(
                                  painter: _LayersPainter(
                                    source,
                                    doc,
                                    view,
                                    widget.cropping && !widget.correcting,
                                    _selected,
                                    widget.history.previewing,
                                    free,
                                  ),
                                ),
                              ),
                            if (!widget.compare && widget.privacy != null)
                              RepaintBoundary(
                                child: CustomPaint(
                                  painter: _MaskGuides(
                                    source,
                                    doc,
                                    view,
                                    widget.privacy!,
                                    _maskDraft,
                                    FluxTheme.of(context).colors.selected,
                                  ),
                                ),
                              ),
                            if (!widget.compare && _selected != null)
                              ..._handles(context, doc, view, _selected!),
                            if (widget.pen != null &&
                                _draft == null &&
                                !widget.compare)
                              RepaintBoundary(
                                child: CustomPaint(
                                  painter: _ActiveStrokePainter(view, _trail),
                                ),
                              ),
                          ],
                        ),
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

/// 仅翻转和整角旋转需要过渡，连续手势始终直接绘制当前参数。
class _PhotoOrientation extends StatefulWidget {
  const _PhotoOrientation({
    required this.frame,
    required this.view,
    required this.enabled,
    required this.child,
  });
  final PhotoFrame frame;
  final PhotoViewport view;
  final bool enabled;
  final Widget child;

  @override
  State<_PhotoOrientation> createState() => _PhotoOrientationState();
}

class _PhotoOrientationState extends State<_PhotoOrientation>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    value: 1,
  );
  double _rotation = 0;
  double _scale = 1;
  bool _mirror = false, _vertical = false;

  @override
  void didUpdateWidget(_PhotoOrientation oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.frame, after = widget.frame;
    if (!widget.enabled || !oldWidget.enabled) {
      if (_progress.isAnimating) _progress.value = 1;
      return;
    }
    if (before.turns == after.turns && before.flipped == after.flipped) return;
    final turns = (before.turns - after.turns) % 4;
    _mirror = before.flipped != after.flipped;
    _vertical = _mirror && turns == 2;
    _rotation = (turns == 3 ? -1 : turns) * after.direction * math.pi / 2;
    _scale = oldWidget.view.scale / widget.view.scale;
    _progress.forward(from: 0);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _progress,
    child: widget.child,
    builder: (context, child) {
      final t = 1 - Curves.easeInOutCubic.transform(_progress.value);
      final matrix = Matrix4.identity();
      if (_mirror) {
        matrix.setEntry(3, 2, -.0006);
        if (_vertical) {
          matrix.rotateX(t * math.pi);
        } else {
          matrix.rotateY(t * math.pi);
        }
      } else {
        final scale = 1 + (_scale - 1) * t;
        matrix
          ..rotateZ(t * _rotation)
          ..scaleByDouble(scale, scale, 1, 1);
      }
      return Transform(
        alignment: Alignment.center,
        transform: matrix,
        child: child,
      );
    },
  );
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
    source.drawPhoto(canvas, document.look, frame: document.frame);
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
        before.tilt != after.tilt ||
        before.correction != after.correction;
  }
}

// 绘制和命中共享四角，小图层也留出足够的手指间距。镜像时操作位置保持稳定。
List<Offset> _selectionCorners(
  PhotoLayer layer,
  PhotoFrame frame,
  PhotoViewport view,
) {
  final rect = layer.graphic.bounds;
  final scale = layer.scale * frame.scale * view.scale;
  final expanded = Rect.fromCenter(
    center: rect.center,
    width: math.max(rect.width + 12 / scale, 52 / scale),
    height: math.max(rect.height + 12 / scale, 46 / scale),
  );
  Offset corner(Offset p) {
    final v = frame.flipped == layer.flipped
        ? p
        : Offset(2 * rect.center.dx - p.dx, p.dy);
    return view.local(frame.toFrame(layer.source(v)));
  }

  return [
    corner(expanded.topLeft),
    corner(expanded.topRight),
    corner(expanded.bottomRight),
    corner(expanded.bottomLeft),
  ];
}

Offset _projectCorner(Rect rect, Offset uv) =>
    rect.topLeft + Offset(uv.dx * rect.width, uv.dy * rect.height);

class _LayersPainter extends CustomPainter {
  const _LayersPainter(
    this.source,
    this.document,
    this.viewport,
    this.cropping,
    this.selection,
    this.grid,
    this.free,
  );
  final PhotoSource source;
  final PhotoDocument document;
  final PhotoViewport viewport;
  final bool cropping;
  final int? selection;
  final bool grid;
  final bool free;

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
    if (free) {
      final rect = viewport.project(frame.bounds);
      final points = frame.correction.quad.handles
          .map((p) => _projectCorner(rect, p))
          .toList();
      final shade = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect)
        ..addPolygon(points, true);
      canvas.drawPath(shade, Paint()..color = FluxSwatches.black54);
      final line = Paint()
        ..color = FluxSwatches.white
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke;
      canvas.drawPath(Path()..addPolygon(points, true), line);
      for (final p in points) {
        canvas.drawCircle(p, 5, Paint()..color = FluxSwatches.black54);
        canvas.drawCircle(p, 4, Paint()..color = FluxSwatches.white);
      }
    } else if (cropping) {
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
      if (grid) {
        for (final f in [1 / 3, 2 / 3]) {
          final x = rect.left + rect.width * f, y = rect.top + rect.height * f;
          canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), pen);
          canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), pen);
        }
      }
      // 照片和页面底色都可能接近白色，四角始终保留一圈暗边。
      const stroke = 3.0;
      final handles = Path();
      final length = math.min(18.0, rect.shortestSide / 4);
      for (final corner in [
        Alignment.topLeft,
        Alignment.topRight,
        Alignment.bottomLeft,
        Alignment.bottomRight,
      ]) {
        final p = corner.withinRect(rect.deflate(stroke / 2));
        handles
          ..moveTo(p.dx - corner.x * length, p.dy)
          ..lineTo(p.dx, p.dy)
          ..lineTo(p.dx, p.dy - corner.y * length);
      }
      canvas.drawPath(
        handles,
        pen
          ..strokeWidth = stroke + 1.5
          ..color = FluxSwatches.black54,
      );
      canvas.drawPath(
        handles,
        pen
          ..strokeWidth = stroke
          ..color = FluxSwatches.white,
      );
    } else if (selection case final i?) {
      final layer = document.layers[i];
      final outline = Path()
        ..addPolygon(_selectionCorners(layer, frame, viewport), true);
      final pen = Paint()
        ..style = PaintingStyle.stroke
        ..color = FluxSwatches.black54
        ..strokeWidth = 2.5;
      canvas.drawPath(outline, pen);
      pen
        ..color = FluxSwatches.white
        ..strokeWidth = 1.5;
      canvas.drawPath(outline, pen);
    }
  }

  @override
  bool shouldRepaint(_LayersPainter oldDelegate) =>
      document != oldDelegate.document ||
      source != oldDelegate.source ||
      viewport != oldDelegate.viewport ||
      cropping != oldDelegate.cropping ||
      free != oldDelegate.free ||
      selection != oldDelegate.selection ||
      grid != oldDelegate.grid;
}

class _MaskGuides extends CustomPainter {
  _MaskGuides(
    this.source,
    this.doc,
    this.view,
    PhotoPrivacy privacy,
    this.draft,
    this.ink,
  ) : automatic = privacy.mode == MaskMode.automatic,
      suggestions = [for (final r in privacy.found) r.bounds],
      lines = privacy.lines;
  final PhotoSource source;
  final PhotoDocument doc;
  final PhotoViewport view;
  final List<Rect> suggestions, lines;
  final bool automatic;
  final Rect? draft;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    view.apply(canvas);
    canvas.clipRect(view.bounds);
    canvas.save();
    doc.frame.apply(canvas);
    final stroke = 1 / (view.scale * doc.frame.scale);
    source.drawGuides(canvas, doc.frame, (c) {
      final pen = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke;
      void outline(Rect rect, bool selected) {
        c.drawRect(
          rect,
          pen
            ..color = FluxSwatches.black54
            ..strokeWidth = 2.5 * stroke,
        );
        c.drawRect(
          rect,
          pen
            ..color = selected ? ink : ink.withValues(alpha: .55)
            ..strokeWidth = (selected ? 1.8 : 1.1) * stroke,
        );
        if (!selected) {
          c.drawRect(rect, Paint()..color = ink.withValues(alpha: .1));
        }
      }

      if (automatic) {
        pen.color = ink.withValues(alpha: .26);
        for (final line in lines) {
          c.drawRect(line, pen);
        }
        for (final box in suggestions) {
          outline(box, doc.masks.detected.contains(box));
        }
      }
      for (final rect in doc.masks.manual) {
        outline(rect, true);
      }
    });
    canvas.restore();
    if (draft case final rect?) {
      canvas.drawRect(rect, Paint()..color = ink.withValues(alpha: .34));
      canvas.drawRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / view.scale
          ..color = ink,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MaskGuides old) =>
      old.doc != doc ||
      old.view != view ||
      old.ink != ink ||
      old.automatic != automatic ||
      old.lines != lines ||
      old.suggestions.length != suggestions.length ||
      old.draft != draft;
}

class _ActiveStrokePainter extends CustomPainter {
  _ActiveStrokePainter(this.viewport, this.trail) : super(repaint: trail);
  final PhotoViewport viewport;
  final _Trail trail;

  @override
  void paint(Canvas canvas, Size size) {
    final graphic = trail.stroke?.preview;
    if (graphic == null) return;
    canvas.save();
    viewport.apply(canvas);
    canvas.clipRect(viewport.bounds);
    graphic.paint(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ActiveStrokePainter oldDelegate) =>
      oldDelegate.trail != trail || oldDelegate.viewport != viewport;
}
