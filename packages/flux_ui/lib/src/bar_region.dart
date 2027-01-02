import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'bar_blur_host.dart';
import 'bar_variable_blur.dart';
import 'flux_swatch.dart';
import 'flux_blur_surface.dart';

/// 两个背景均可独立绘制，提交场景时只选择其中之一。
/// 列表重绘可能不经过顶栏的 build 或 paint，不能缓存上一帧的选择。
class BarBackdrop extends StatelessWidget {
  const BarBackdrop({
    super.key,
    required this.program,
    required this.filter,
    required this.tint,
    this.radius,
    this.opacity = 1,
  });

  final ui.FragmentProgram? program;
  final ui.ImageFilter filter;
  final Color tint;
  final BorderRadiusGeometry? radius;
  final double opacity;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      // 面板不能按窗口坐标取样。只有局部合成层确认了原点才选择可变半径。
      final fallback = BarGradientBackdrop(
        filter: filter,
        tint: tint,
        radius: radius,
        opacity: opacity,
      );
      final shader = program;
      if (shader == null) return fallback;
      final view = View.of(context);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      if (!bounds.isTight ||
          !bounds.biggest.isFinite ||
          bounds.maxWidth <= 0 ||
          bounds.maxHeight <= BarVariableBlur.fadeAbove ||
          (bounds.maxHeight + BarVariableBlur.extensionBelow) * dpr >=
              view.physicalSize.height) {
        return fallback;
      }
      // 无法对齐取样原点时，回退仍保持渐隐区与静止时对齐，
      // 预热和帧预算不足时也走这条路径，不额外叠加背景滤镜。
      // 仍由顶栏本身拦截点击，向下溢出的渐隐部分不扩大命中范围。
      if (radius == null &&
          (bounds.maxWidth * dpr - view.physicalSize.width).abs() > .001) {
        return fallback;
      }
      return _Backdrops(
        localOnly: radius != null,
        children: [
          fallback,
          BarVariableBlur(
            height: bounds.maxHeight,
            width: bounds.maxWidth,
            program: shader,
            tint: tint,
            radius: radius,
            opacity: opacity,
          ),
        ],
      );
    },
  );
}

/// 只画底色的遮罩。渐隐区锚定在栏底，增加状态栏或分段行不会拉长它。
class BarGradientMask extends CustomPainter {
  const BarGradientMask(this.color);
  final Color color;

  static const overhang = 10.0;
  static const _fadeHeight = 36.0 + overhang;
  static final _stops = [for (var i = 0; i <= 16; i++) i / 16];
  static final _alpha = _stops
      .map((t) {
        // 两端的一、二阶导数均为零，实色段和透明段交界处不留折线。
        return .9 * (1 - t * t * t * (t * (6 * t - 15) + 10));
      })
      .toList(growable: false);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final shader = ui.Gradient.linear(
      Offset(0, (size.height - _fadeHeight).clamp(0.0, size.height)),
      bounds.bottomLeft,
      [for (final a in _alpha) color.withValues(alpha: color.a * a)],
      _stops,
    );
    canvas.drawRect(bounds, Paint()..shader = shader);
    shader.dispose();
  }

  @override
  bool shouldRepaint(BarGradientMask oldDelegate) => color != oldDelegate.color;
}

/// 局部坐标下的渐变，用于移动中的页面和任意宽度的面板。
class BarGradientBackdrop extends StatelessWidget {
  const BarGradientBackdrop({
    super.key,
    required ui.ImageFilter this.filter,
    required this.tint,
    this.radius,
    this.opacity = 1,
  });

  const BarGradientBackdrop.mask({super.key, required this.tint, this.radius})
    : filter = null,
      opacity = 1;

  final ui.ImageFilter? filter;
  final Color tint;
  final BorderRadiusGeometry? radius;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final blur = filter;
    final backdrop = blur == null
        ? CustomPaint(painter: BarGradientMask(tint))
        : BackdropFilter(
            filter: blur,
            child: CustomPaint(
              willChange: true,
              painter: BarEdgePainter(tint, opacity: opacity),
            ),
          );
    // 栏内由背景拦截空白处的点击。溢出 Stack 的渐隐部分只绘制，不扩大命中区域。
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          bottom: blur == null
              ? -BarGradientMask.overhang
              : -BarVariableBlur.extensionBelow,
          child: radius == null
              ? ClipRect(child: backdrop)
              : ClipRSuperellipse(borderRadius: radius!, child: backdrop),
        ),
      ],
    );
  }
}

/// 复用背景滤镜的目标层，不擦除正文或前景。
class BarEdgePainter extends CustomPainter {
  const BarEdgePainter(this.tint, {this.opacity = 1});
  final Color tint;
  final double opacity;

  // 沿用可变半径的细节恢复区。固定滤镜在末端仍会压低对比度，
  // 额外淡出一部分覆盖，避免预热或平移时正文突然变暗。
  static final _stops = [for (var i = 0; i <= 24; i++) i / 24];
  static final _mask = _stops.map(_edgeAlpha).toList(growable: false);

  static Color _edgeAlpha(double t) {
    final detail = t * t * (3 - 2 * t);
    final reveal = detail * detail;
    final coverage = (1 - reveal) * (1 - reveal * detail);
    return FluxSwatches.white.withValues(alpha: coverage);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bottom = size.height - BarVariableBlur.extensionBelow;
    // 遮色先淡出，细节稍后恢复。与可变半径路径使用同一段过渡范围。
    final edge = Rect.fromLTRB(
      0,
      size.height - BarVariableBlur.detailSpan,
      size.width,
      size.height,
    );
    paintMask(canvas, edge);
    BarTint(tint, bottom).paint(canvas, size);
    if (opacity < 1) {
      // 只让下沿跟随进度，过渡范围与可变半径滤镜一致。
      const span = BarVariableBlur.detailSpan;
      final ramp = ui.Gradient.linear(
        Offset(0, size.height - 1.5 * span),
        Offset(0, size.height - 1.25 * span),
        [FluxSwatches.white, FluxSwatches.white.withValues(alpha: opacity)],
      );
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ramp,
      );
      ramp.dispose();
    }
  }

  static void paintMask(Canvas canvas, Rect edge) {
    final ramp = ui.Gradient.linear(
      edge.topCenter,
      edge.bottomCenter,
      _mask,
      _stops,
    );
    canvas.drawRect(
      edge,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = ramp,
    );
    ramp.dispose();
  }

  @override
  bool shouldRepaint(BarEdgePainter oldDelegate) =>
      oldDelegate.tint != tint || oldDelegate.opacity != opacity;
}

class _Backdrops extends Stack {
  const _Backdrops({required this.localOnly, required super.children})
    : super(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        alignment: Alignment.topLeft,
      );

  final bool localOnly;

  @override
  RenderStack createRenderObject(BuildContext context) =>
      _RenderBackdrops(MediaQuery.devicePixelRatioOf(context), localOnly);

  @override
  void updateRenderObject(BuildContext context, _RenderBackdrops renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject.dpr = MediaQuery.devicePixelRatioOf(context);
    if (renderObject.localOnly != localOnly) {
      renderObject.localOnly = localOnly;
      renderObject.markNeedsPaint();
    }
  }
}

class _RenderBackdrops extends RenderStack {
  _RenderBackdrops(this.dpr, this.localOnly)
    : super(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        alignment: Alignment.topLeft,
      );

  @override
  bool get alwaysNeedsCompositing => true;

  double dpr;
  bool localOnly;

  @override
  void paintStack(PaintingContext context, Offset offset) {
    context.pushLayer(BarBackdropLayer._(offset & size, this), (inner, origin) {
      for (final child in [firstChild!, lastChild!]) {
        inner.pushLayer(ContainerLayer(), (part, point) {
          // 可变滤镜始终在局部原点绘制，合成时再一次性定位。
          part.paintChild(child, child == lastChild ? Offset.zero : point);
        }, origin);
      }
    }, offset);
  }
}

// 平移不改变半径曲线。纵向只校正动画末尾的浮点余量，
// 横向还要确认左侧可见边界，以便各遍滤镜从同一列开始压缩。
Offset? _windowShift(RenderBox box, Layer layer, Rect area, double dpr) {
  if (!box.attached) return null;
  final transform = box.getTransformTo(null);
  if (transform.isIdentity()) return Offset.zero;
  final shift = MatrixUtils.getAsTranslation(transform);
  if (shift == null ||
      !shift.isFinite ||
      shift.dx.abs() >= area.width ||
      shift.dy.abs() * dpr >= .001) {
    return null;
  }
  var offset = area.topLeft;
  for (var parent = layer.parent; parent != null; parent = parent.parent) {
    if (parent is FollowerLayer ||
        parent is LeaderLayer ||
        (parent is TransformLayer && parent.parent != null)) {
      return null;
    }
    if (parent is OffsetLayer && parent.offset != Offset.zero) {
      if (offset != Offset.zero) return null;
      offset = parent.offset;
    }
  }
  return offset == shift ? shift : null;
}

/// 取样坐标以窗口左上角为原点。转场只移动祖先时也要重新判断，
/// 正文无需能被重放，普通合成同样使用本帧真实的栏后内容。
class BarBackdropLayer extends ContainerLayer {
  BarBackdropLayer._(this.area, this._box);
  final Rect area;
  final _RenderBackdrops _box;
  Offset? get _shift => _windowShift(_box, this, area, _box.dpr);

  // 局部合成时由取样层传入已校正的偏移，直接合成时以窗口左缘为原点。
  Offset? _sampleCorrection;
  bool _variable = false;

  @visibleForTesting
  bool get variable => _variable;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void addToScene(ui.SceneBuilder builder) {
    final local = _sampleCorrection;
    if (local != null) {
      _addVariable(builder, local);
      return;
    }
    final shift = _box.localOnly ? null : _shift;
    // 直接合成时右移会裁掉压缩纹理的首列，保留固定滤镜。
    if (shift == null || shift.dx * _box.dpr >= .001) {
      _variable = false;
      (firstChild! as ContainerLayer).addChildrenToScene(builder);
      return;
    }
    final delta = area.topLeft - shift;
    if (shift.dx * _box.dpr > -.001) {
      _addVariable(builder, delta);
      return;
    }
    // 左移后滤镜从窗口左缘开始，输出仍限于本页，避免盖住相邻页面。
    final clip = builder.pushClipRect(
      Rect.fromLTRB(
        area.left,
        area.top,
        area.right,
        area.bottom + BarVariableBlur.extensionBelow,
      ),
      clipBehavior: Clip.hardEdge,
    );
    try {
      _addVariable(builder, delta);
    } finally {
      builder.pop();
      clip.dispose();
    }
  }

  void _addVariable(ui.SceneBuilder builder, Offset delta) {
    _variable = true;
    final branch = lastChild! as ContainerLayer;
    if (delta == Offset.zero) {
      branch.addChildrenToScene(builder);
      return;
    }
    final correction = builder.pushOffset(delta.dx, delta.dy);
    try {
      branch.addChildrenToScene(builder);
    } finally {
      builder.pop();
      correction.dispose();
    }
  }
}

/// 只改变合成范围，子节点、测量与手势顺序和普通多子布局相同。
class BarRegionLayout extends CustomMultiChildLayout {
  const BarRegionLayout({
    super.key,
    required super.delegate,
    required super.children,
    required this.viewport,
    required this.color,
  });

  final (Size, double)? viewport;
  final Color color;

  @override
  RenderCustomMultiChildLayoutBox createRenderObject(BuildContext context) =>
      _BarLayout(delegate, viewport, color);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderCustomMultiChildLayoutBox renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _BarLayout).configure(viewport, color);
  }
}

class _BarLayout extends RenderCustomMultiChildLayoutBox {
  _BarLayout(MultiChildLayoutDelegate delegate, this._viewport, this._color)
    : super(delegate: delegate);

  (Size, double)? _viewport;
  Color _color;

  @override
  bool get alwaysNeedsCompositing => _viewport != null;

  void configure((Size, double)? viewport, Color color) {
    if (_viewport == viewport && _color == color) return;
    final changeCompositing = (_viewport == null) != (viewport == null);
    _viewport = viewport;
    _color = color;
    if (changeCompositing) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final viewport = _viewport;
    if (viewport == null || viewport.$1 != size || _color.a != 1) {
      super.paint(context, offset);
      return;
    }
    final body = firstChild!;
    final bar = childAfter(body)!;
    final height = bar.size.height;
    final dpr = viewport.$2;
    final end = (height * dpr).round();
    final extension = (BarVariableBlur.extensionBelow * dpr).ceil();
    final sampleRows =
        (end + extension + 3 * FluxBlurRecipe.toolbar.blurSigmaPx).ceil();
    if (bar.size.width != size.width ||
        height <= 0 ||
        (end - height * dpr).abs() > .001 ||
        sampleRows >= size.height * dpr) {
      super.paint(context, offset);
      return;
    }
    final header = _Header();
    final area = offset & size;
    final region = BarRegionLayer._(
      offset & bar.size,
      Rect.fromLTWH(offset.dx, offset.dy, size.width, sampleRows / dpr),
      Rect.fromLTRB(area.left, area.top + height, area.right, area.bottom),
      header,
      extension / dpr,
      dpr,
      this,
    );
    void paintChild(PaintingContext inner, Offset origin, RenderBox child) {
      final shift = (child.parentData! as MultiChildLayoutParentData).offset;
      inner.paintChild(child, origin + shift);
    }

    context.pushLayer(region, (inner, origin) {
      inner.canvas.drawRect(
        origin & Size(size.width, (sampleRows + 1) / dpr),
        Paint()..color = _color,
      );
      paintChild(inner, origin, body);
    }, offset);
    context.pushLayer(
      header,
      (inner, origin) => paintChild(inner, origin, bar),
      offset,
    );
    for (var next = childAfter(bar); next != null; next = childAfter(next)) {
      paintChild(context, offset, next);
    }
  }
}

/// 面板由正文决定高度。只在着色器可用时建立局部取样区，
/// 不改变原有的布局、裁切和命中顺序。
class BarSheetStack extends Stack {
  const BarSheetStack({super.key, required this.color, required super.children})
    : super(fit: StackFit.passthrough, alignment: Alignment.topLeft);

  final Color color;

  double? _density(BuildContext context) =>
      color.a == 1 && BarBlurScope.maybeOf(context)?.program != null
      ? MediaQuery.devicePixelRatioOf(context)
      : null;

  @override
  RenderStack createRenderObject(BuildContext context) =>
      _SheetStack(_density(context), color);

  @override
  void updateRenderObject(BuildContext context, RenderStack renderObject) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _SheetStack).configure(_density(context), color);
  }
}

class _SheetStack extends RenderStack {
  _SheetStack(this._dpr, this._color)
    : super(fit: StackFit.passthrough, alignment: Alignment.topLeft);

  double? _dpr;
  Color _color;

  @override
  bool get alwaysNeedsCompositing => _dpr != null;

  void configure(double? dpr, Color color) {
    if (_dpr == dpr && _color == color) return;
    if ((_dpr == null) != (dpr == null)) markNeedsCompositingBitsUpdate();
    _dpr = dpr;
    _color = color;
    markNeedsPaint();
  }

  @override
  void paintStack(PaintingContext context, Offset offset) {
    final dpr = _dpr;
    final bar = lastChild!;
    final height = bar.size.height;
    if (dpr == null || height <= 0 || bar.size.width != size.width) {
      super.paintStack(context, offset);
      return;
    }
    final sample = BarVariableBlur.sampleRows(height, dpr) / dpr;
    if (sample >= size.height) {
      super.paintStack(context, offset);
      return;
    }
    final header = _Header(sheet: true);
    final area = offset & size;
    final region = BarRegionLayer._(
      offset & bar.size,
      offset & Size(size.width, sample),
      Rect.fromLTRB(area.left, area.top + height, area.right, area.bottom),
      header,
      BarVariableBlur.extensionBelow,
      dpr,
      this,
    );
    context.pushLayer(region, (inner, origin) {
      inner.canvas.drawRect(
        origin & Size(size.width, sample),
        Paint()..color = _color,
      );
      inner.paintChild(firstChild!, origin);
    }, offset);
    context.pushLayer(
      header,
      (inner, origin) => inner.paintChild(bar, origin),
      offset,
    );
  }
}

/// 顶栏与正文有独立的重绘边界，只在提交当前帧时检查是否需要取样。
class _Header extends ContainerLayer {
  _Header({this.sheet = false});

  final bool sheet;
  bool inSample = false;

  BarBackdropLayer? get choice {
    final root = firstChild;
    if (sheet) return root is BarBackdropLayer ? root : null;
    if (root is! AnnotatedRegionLayer<SystemUiOverlayStyle>) return null;
    final layer = root.firstChild;
    return layer is BarBackdropLayer ? layer : null;
  }

  double? extensionFor(Rect area, double extension) {
    if (sheet) return choice?.area == area ? extension : null;
    final root = firstChild;
    if (root is! AnnotatedRegionLayer<SystemUiOverlayStyle>) return null;
    final clip = root.firstChild;
    if (clip is BarBackdropLayer) return clip.area == area ? extension : null;
    if (clip is! ClipRectLayer || clip.firstChild is! BackdropFilterLayer) {
      return null;
    }
    if (clip.clipRect == area) return 0;
    return clip.clipRect ==
            Rect.fromLTRB(
              area.left,
              area.top,
              area.right,
              area.bottom + BarVariableBlur.extensionBelow,
            )
        ? extension
        : null;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (!inSample) super.addToScene(builder);
  }
}

/// 在不透明页面与面板内使用。图层原件只提交一次，正文继续由框架保留。
class BarRegionLayer extends ContainerLayer {
  BarRegionLayer._(
    this.visible,
    this._fullSample,
    this.content,
    this._header,
    this.extension,
    this._dpr,
    this._box,
  );

  final RenderBox _box;

  final double extension;

  final Rect visible;
  final Rect content;
  final _Header _header;
  final double _dpr;
  final Rect _fullSample;
  // 当前图层的几何固定。正文独立滚动和重复合成时直接复用上界。
  late final Rect _variableSample = _header.sheet
      ? _fullSample
      : Rect.fromLTWH(
          visible.left,
          visible.top,
          visible.width,
          BarVariableBlur.sampleRows(visible.height, _dpr) / _dpr,
        ).intersect(_fullSample);

  @visibleForTesting
  Rect get sample => variableSampled ? _variableSample : _fullSample;

  @visibleForTesting
  bool get sampled => _header.inSample;

  @visibleForTesting
  bool get variableSampled => sampled && (_header.choice?._variable ?? false);

  // 面板的局部画布从自身左上角开始。缩放、旋转或滑出屏幕时，
  // 纹理与逻辑尺寸不再一一对应，这一帧交给固定滤镜。
  Offset? _sheetOrigin() {
    if (!_box.attached) return null;
    final origin = MatrixUtils.getAsTranslation(_box.getTransformTo(null));
    if (origin == null || !origin.isFinite) return null;
    final bounds = origin & _fullSample.size;
    final view = _box.owner?.rootNode;
    if (view is! RenderView ||
        !(Offset.zero & view.size).contains(bounds.topLeft) ||
        bounds.right > view.size.width ||
        bounds.bottom > view.size.height) {
      return null;
    }
    return Offset.zero;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    assert(nextSibling == _header);
    // 不跨帧保存 Picture。重绘边界可能独立更新，先验证整个取样区，
    // 确认可以重放后才向场景写入第一条指令。
    final below = _header.extensionFor(visible, extension);
    final shift = below == null
        ? null
        : _header.sheet
        ? _sheetOrigin()
        : _windowShift(_box, this, visible, _dpr);
    final choice = _header.choice;
    if (below == null ||
        shift == null ||
        (choice == null && shift.dx.abs() * _dpr >= .001)) {
      _header.inSample = false;
      super.addToScene(builder);
      return;
    }
    final commands = <(Offset, Layer?)>[];
    // 右移时局部纹理从页面左缘开始，左移时从窗口左缘开始。
    // 将裁切与滤镜对齐到同一物理列，正文仍保留亚像素位移。
    final variable = _header.sheet || choice?._shift == shift;
    var region = variable ? _variableSample : _fullSample;
    var correction = visible.topLeft - shift;
    if (variable && shift.dx * _dpr >= .001) {
      final left = (shift.dx * _dpr).round() / _dpr;
      correction = correction.translate(left, 0);
      region = Rect.fromLTRB(
        correction.dx,
        region.top,
        region.right,
        region.bottom,
      );
    }
    if (!_collect(this, Offset.zero, commands, region)) {
      _header.inSample = false;
      super.addToScene(builder);
      return;
    }

    _header.inSample = true;
    if (variable) choice!._sampleCorrection = correction;
    final head = builder.pushClipRect(
      region,
      clipBehavior: Clip.antiAliasWithSaveLayer,
    );
    try {
      _replay(builder, commands.iterator);
      _header.addChildrenToScene(builder);
    } finally {
      choice?._sampleCorrection = null;
      builder.pop();
      head.dispose();
    }

    // 覆盖仅供卷积取样的余量。正文始终走原生保留图层，不展平成绘制指令。
    final rest = below == 0
        ? content
        : Rect.fromLTRB(
            content.left,
            content.top + below,
            content.right,
            content.bottom,
          );
    final tail = builder.pushClipRect(rest, clipBehavior: Clip.hardEdge);
    try {
      super.addToScene(builder);
    } finally {
      builder.pop();
      tail.dispose();
    }
  }

  // 取样只重放绘制指令和相交的裁剪。每个裁剪以空层结束，递归消费同一迭代器，
  // 让嵌套的卡片和头像在原位置各自裁剪，不触碰正文保留的引擎图层。
  void _replay(ui.SceneBuilder builder, Iterator<(Offset, Layer?)> commands) {
    while (commands.moveNext()) {
      final (origin, layer) = commands.current;
      if (layer == null) return;
      if (layer is PictureLayer) {
        builder.addPicture(
          origin,
          layer.picture!,
          isComplexHint: layer.isComplexHint,
          willChangeHint: layer.willChangeHint,
        );
        continue;
      }
      final clip = switch (layer) {
        ClipRectLayer() => builder.pushClipRect(
          layer.clipRect!.shift(origin),
          clipBehavior: layer.clipBehavior,
        ),
        ClipRRectLayer() => builder.pushClipRRect(
          layer.clipRRect!.shift(origin),
          clipBehavior: layer.clipBehavior,
        ),
        ClipRSuperellipseLayer() => builder.pushClipRSuperellipse(
          layer.clipRSuperellipse!.shift(origin),
          clipBehavior: layer.clipBehavior,
        ),
        ClipPathLayer() => builder.pushClipPath(
          origin == Offset.zero
              ? layer.clipPath!
              : layer.clipPath!.shift(origin),
          clipBehavior: layer.clipBehavior,
        ),
        _ => throw StateError('无法重放的裁剪层'),
      };
      try {
        _replay(builder, commands);
      } finally {
        builder.pop();
        clip.dispose();
      }
    }
  }

  bool _collect(
    ContainerLayer parent,
    Offset origin,
    List<(Offset, Layer?)>? commands,
    Rect sample,
  ) {
    for (
      var layer = parent.firstChild;
      layer != null;
      layer = layer.nextSibling
    ) {
      final type = layer.runtimeType;
      if (type == PictureLayer) {
        commands?.add((origin, layer));
        continue;
      }
      if (type == OffsetLayer ||
          type == TransformLayer ||
          type == OpacityLayer) {
        final child = layer as OffsetLayer;
        var offset = child.offset;
        if (child is TransformLayer) {
          final delta = MatrixUtils.getAsTranslation(child.transform!);
          if (delta == null || !delta.isFinite) return false;
          offset += delta;
        } else if (child is OpacityLayer && child.alpha != 255) {
          return false;
        }
        final next = commands == null || offset == Offset.zero
            ? origin
            : origin + offset;
        if (!_collect(child, next, commands, sample)) return false;
        continue;
      }
      final Clip clip;
      if (type == ClipRectLayer) {
        clip = (layer as ClipRectLayer).clipBehavior;
      } else if (type == ClipRRectLayer) {
        clip = (layer as ClipRRectLayer).clipBehavior;
      } else if (type == ClipRSuperellipseLayer) {
        clip = (layer as ClipRSuperellipseLayer).clipBehavior;
      } else if (type == ClipPathLayer) {
        clip = (layer as ClipPathLayer).clipBehavior;
      } else {
        return false;
      }
      if (clip != Clip.hardEdge && clip != Clip.antiAlias) return false;
      var output = commands;
      var replayClip = false;
      if (output != null) {
        final rect = layer.describeClipBounds()!.shift(origin);
        final bounds = clip == Clip.hardEdge ? rect : rect.inflate(1 / _dpr);
        if (!bounds.overlaps(sample)) {
          // 裁剪外的绘制不重放，但仍需排除可能读取顶栏背后像素的背景滤镜。
          output = null;
        } else if (type != ClipRectLayer || rect.intersect(sample) != sample) {
          output.add((origin, layer));
          replayClip = true;
        }
      }
      if (!_collect(layer as ContainerLayer, origin, output, sample)) {
        return false;
      }
      if (replayClip) output!.add((origin, null));
    }
    return true;
  }
}
