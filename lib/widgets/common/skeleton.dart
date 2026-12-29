import 'package:common_ui/common_ui.dart' show UiShapesContext;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 骨架屏容器
///
/// 使用方式：
/// ```dart
/// Skeleton(
///   child: Column(
///     children: [
///       SkeletonBox(width: 100, height: 20),
///       SkeletonBox(width: 200, height: 16),
///     ],
///   ),
/// )
/// ```
class Skeleton extends StatefulWidget {
  final Widget child;
  final bool repeat;

  const Skeleton({required this.child, this.repeat = true, super.key});

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton>
    with SingleTickerProviderStateMixin {
  static const _period = Duration(milliseconds: 1400);
  late final AnimationController _sweep;
  bool _animate = false;
  late Color _tint;
  final _paints = <Color, Paint>{};
  double? _paintedValue;
  Size? _paintedSize;

  @override
  void initState() {
    super.initState();
    _sweep = AnimationController(vsync: this, duration: _period);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tint = FluxTheme.of(context).colorScheme.onSurface;
    _paints.clear();
    final animate =
        !isReducedMotionEnabled(context) &&
        TickerMode.valuesOf(context).enabled;
    if (animate == _animate) return;
    _animate = animate;
    _syncAnimation();
  }

  @override
  void didUpdateWidget(Skeleton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repeat != widget.repeat) _syncAnimation();
  }

  void _syncAnimation() {
    if (!_animate) {
      _sweep.stop();
    } else if (widget.repeat) {
      _sweep.repeat();
    } else {
      _sweep.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  // 同一帧、同一底色的所有占位共用一支画笔。保留原始透明度，
  // 让半透明占位下方的卡片底色在扫光经过时仍然保持不变。
  Paint _paintFor(Color base, Size size) {
    final value = _sweep.value;
    if (_paintedValue != value || _paintedSize != size) {
      _paints.clear();
      _paintedValue = value;
      _paintedSize = size;
    }
    return _paints.putIfAbsent(base, () {
      final x = value * 4 - 2;
      final highlight = Color.lerp(
        base,
        _tint.withValues(alpha: base.a),
        .065,
      )!;
      return Paint()
        ..shader = LinearGradient(
          colors: [base, highlight, base],
          begin: Alignment(x - .78, -.08),
          end: Alignment(x + .78, .08),
        ).createShader(Offset.zero & size);
    });
  }

  @override
  Widget build(BuildContext context) => _SweepScope(
    owner: _animate ? this : null,
    child: RepaintBoundary(child: widget.child),
  );
}

/// 普通内容、卡片和分隔线不参与扫光。嵌套占位只使用最近的光带。
class _SweepScope extends InheritedWidget {
  const _SweepScope({required this.owner, required super.child});
  final _SkeletonState? owner;

  @override
  bool updateShouldNotify(_SweepScope oldWidget) => owner != oldWidget.owner;
}

Widget _placeholder(
  BuildContext context, {
  required double? width,
  required double height,
  required Color color,
  required ShapeBorder shape,
}) {
  final owner = context
      .dependOnInheritedWidgetOfExactType<_SweepScope>()
      ?.owner;
  if (owner == null) {
    return Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(color: color, shape: shape),
    );
  }
  final placeholder = CustomPaint(
    size: Size(width ?? double.infinity, height),
    painter: _SweepPainter(context, owner, color, shape),
  );
  // 未指定宽度时沿用静态占位的布局，填满可用宽度，无界时收缩。
  return width == null
      ? LimitedBox(maxWidth: 0, child: placeholder)
      : placeholder;
}

class _SweepPainter extends CustomPainter {
  _SweepPainter(this.context, this.owner, this.color, this.shape)
    : super(repaint: owner._sweep);

  final BuildContext context;
  final _SkeletonState owner;
  final Color color;
  final ShapeBorder shape;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    // 将占位形状放到同一个渐变坐标系，滚动时仍是一条连续光带。
    final root = owner.context.findRenderObject()! as RenderBox;
    final box = context.findRenderObject()! as RenderBox;
    final offset = box.localToGlobal(Offset.zero, ancestor: root);
    canvas.save();
    canvas.translate(-offset.dx, -offset.dy);
    shape.paintInterior(
      canvas,
      offset & size,
      owner._paintFor(color, root.size),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SweepPainter oldDelegate) =>
      owner != oldDelegate.owner ||
      color != oldDelegate.color ||
      shape != oldDelegate.shape;
}

/// 骨架屏占位框
///
/// 这是一个简单的占位框，需要配合 [Skeleton] 使用
class SkeletonBox extends StatelessWidget {
  final double? width;
  final double height;
  final double borderRadius;
  final Color? color;

  const SkeletonBox({
    super.key,
    this.width,
    required this.height,
    this.borderRadius = 4,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return _placeholder(
      context,
      width: width,
      height: height,
      color: color ?? theme.colorScheme.surfaceContainerHighest.withAlpha(100),
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(borderRadius),
      ),
    );
  }
}

/// 圆形骨架屏占位框
class SkeletonCircle extends StatelessWidget {
  final double size;

  const SkeletonCircle({super.key, required this.size});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return _placeholder(
      context,
      width: size,
      height: size,
      color: theme.colorScheme.surfaceContainerHighest.withAlpha(100),
      shape: const CircleBorder(),
    );
  }
}
