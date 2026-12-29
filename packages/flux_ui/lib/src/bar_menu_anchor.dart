import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'bar_action_dock.dart';
import 'flux_edge_border.dart';

// 触控下保留整格点击范围，背景只画到可见边界。紧凑布局沿用实际高度。
Rect _surfaceRect(Size size) {
  final inset = math.max(
    0.0,
    (size.shortestSide - BarMenuAnchor.maxVisualExtent) / 2,
  );
  return (Offset.zero & size).deflate(inset);
}

/// 同组各操作独立响应触摸，反馈层与组底色遵循相同的可见边界。
class BarButtonScope extends InheritedWidget {
  const BarButtonScope({super.key, required super.child});

  @override
  bool updateShouldNotify(BarButtonScope oldWidget) => false;
}

/// 让确认菜单能单独接管按钮底色和轮廓，前景只绘制一次。
class ButtonFaceDecoration extends ShapeDecoration {
  const ButtonFaceDecoration({
    required super.shape,
    super.color,
    super.shadows,
  });
}

class BarDecoration extends ShapeDecoration {
  const BarDecoration({required super.color, required super.shape});

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _BarPainter(super.createBoxPainter(onChanged));
}

class _BarPainter extends BoxPainter {
  _BarPainter(this.painter);
  final BoxPainter painter;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = _surfaceRect(configuration.size!);
    painter.paint(
      canvas,
      offset + rect.topLeft,
      configuration.copyWith(size: rect.size),
    );
  }

  @override
  void dispose() {
    painter.dispose();
    super.dispose();
  }
}

/// 工具栏保留布局、焦点和命中区域。菜单接管绘制时只借用整组前景。
class BarMenuAnchor extends DecoratedBox {
  static const double maxVisualExtent = 44;

  BarMenuAnchor({
    required Color color,
    required ShapeBorder shape,
    this.dock,
    required super.child,
    super.key,
  }) : super(
         decoration: BarDecoration(color: color, shape: shape),
       );

  /// 独立按钮由自身绘制底色和状态层，不采用工具栏的可见高度限制。
  const BarMenuAnchor.button({super.key, required super.child})
    : dock = null,
      super(decoration: const ShapeDecoration(shape: StadiumBorder()));

  final Animation<FluxBarDockFrame>? dock;

  @override
  RenderBarMenuAnchor createRenderObject(BuildContext context) =>
      RenderBarMenuAnchor(
        decoration: decoration,
        configuration: createLocalImageConfiguration(context),
      )..dock = dock;

  @override
  void updateRenderObject(
    BuildContext context,
    RenderBarMenuAnchor renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.dock = dock;
  }
}

class RenderBarMenuAnchor extends RenderDecoratedBox {
  RenderBarMenuAnchor({
    required super.decoration,
    required super.configuration,
  });

  RenderDecoratedBox? _buttonFace;

  // 仅在打开时定位一次按钮的实际可见区域，跳过热区和按压反馈。
  // 自定义操作没有独立的背景时，直接交接整个前景。
  void prepareButtonFace() {
    _buttonFace = null;
    void locate(RenderObject node) {
      if (_buttonFace != null) return;
      if (node is RenderDecoratedBox && node.decoration is ButtonFaceDecoration) {
        _buttonFace = node;
      } else {
        node.visitChildren(locate);
      }
    }
    visitChildren(locate);
  }

  RenderDecoratedBox get _face {
    final face = _buttonFace;
    return face != null && face.attached && face.hasSize ? face : this;
  }

  Rect get surfaceRect {
    if (decoration is BarDecoration) return _surfaceRect(size);
    final face = _face;
    if (face == this) return Offset.zero & size;
    return MatrixUtils.transformRect(face.getTransformTo(this), Offset.zero & face.size);
  }

  ShapeDecoration get surface => _face.decoration as ShapeDecoration;
  Animation<FluxBarDockFrame>? _dock;
  set dock(Animation<FluxBarDockFrame>? value) {
    if (_dock == value) return;
    if (attached) _dock?.removeListener(markNeedsPaint);
    _dock = value;
    if (attached) _dock?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _dock?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _dock?.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  Rect get paintBounds {
    final moving = _dock?.value;
    if (moving == null) return super.paintBounds;
    return super.paintBounds.expandToInclude(
      moving.face(surfaceRect, configuration.textDirection!),
    );
  }

  Object? _owner;
  bool get isFollowing => _owner != null;

  void follow(Object owner) {
    if (!attached) return;
    _owner = owner;
    markNeedsPaint();
  }

  void release(Object owner) {
    if (_owner != owner) return;
    _owner = null;
    _buttonFace = null;
    if (attached) markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_owner != null) return;
    final moving = _dock?.value;
    if (moving == null || moving.progress == 1) {
      super.paint(context, offset);
      return;
    }
    final rect = surfaceRect.shift(offset);
    final direction = configuration.textDirection!;
    final outline = moving.outline(rect, direction);
    final border = surface.shape as RoundedSuperellipseBorder;
    final side = border.side;
    final canvas = context.canvas;
    canvas.drawPath(outline, Paint()..color = surface.color!);
    if (side.color.a > 0 && side.style != BorderStyle.none) {
      final bounds = rect.expandToInclude(moving.face(rect, direction));
      final paint = border is FluxEdgeBorder
          ? border.strokePaint(bounds)
          : side.toPaint();
      // 与落位后的内描边走同一条中心线，避免切回静态胶囊时边缘亮度跳变。
      final stroke = moving.outline(rect.deflate(side.width / 2), direction);
      canvas.drawPath(stroke, paint);
    }
    if (child case final icons?) context.paintChild(icons, offset);
  }

  // 同一帧只有一个绘制位置。直接复用按钮子树和已有合成层，避免截图和二次布局。
  void paintActions(
    Object owner,
    PaintingContext context,
    Offset offset,
    Rect frame,
    double opacity,
  ) {
    final face = _face;
    final actions = face.child;
    if (_owner != owner ||
        !attached ||
        !hasSize ||
        size.isEmpty ||
        actions == null) {
      return;
    }
    final surface = surfaceRect;
    final scale = math.min(
      frame.width / surface.width,
      frame.height / surface.height,
    );
    final origin = frame.center - face.size.center(Offset.zero) * scale;
    final transform = Matrix4.identity()
      ..translateByDouble(origin.dx, origin.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    context.pushTransform(true, offset, transform, (context, offset) {
      void paint(PaintingContext context, Offset offset) =>
          context.paintChild(actions, offset);
      if (opacity == 1) {
        paint(context, offset);
      } else {
        context.pushOpacity(offset, (255 * opacity).round(), paint);
      }
    });
  }
}
