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

  @override
  void initState() {
    super.initState();
    _sweep = AnimationController(vsync: this, duration: _period);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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

  @override
  Widget build(BuildContext context) {
    if (!_animate) return widget.child;
    final tint = FluxTheme.of(context).colorScheme.onSurface;
    final clear = tint.withAlpha(0);
    final colors = [clear, tint.withValues(alpha: .065), clear];
    // 整个列表共用一个光带。由绘制时的真实边界计算渐变，
    // 首帧和后续帧保持同一棵列表树，不再先布局一次再插入遮罩。
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _sweep,
        child: widget.child,
        builder: (context, child) {
          final x = _sweep.value * 4 - 2;
          return ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (bounds) {
              final gradient = LinearGradient(
                colors: colors,
                begin: Alignment(x - .78, -.08),
                end: Alignment(x + .78, .08),
              );
              return gradient.createShader(bounds);
            },
            child: child,
          );
        },
      ),
    );
  }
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
    return Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(
        color:
            color ?? theme.colorScheme.surfaceContainerHighest.withAlpha(100),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(borderRadius),
        ),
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
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withAlpha(100),
        shape: BoxShape.circle,
      ),
    );
  }
}
