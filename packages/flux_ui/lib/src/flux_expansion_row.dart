import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_list_item.dart';
import 'flux_list_row.dart';
import 'flux_motion.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 可展开的分组标题。只有标题负责切换，正文内的操作不会改变标题轮廓。
class FluxExpansionRow extends StatefulWidget {
  const FluxExpansionRow({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.leading,
    this.trailing,
    this.initiallyExpanded = false,
    this.controller,
    this.onExpansionChanged,
    this.shape,
    this.collapsedShape,
    this.contentPadding,
    this.childrenPadding,
    this.expandedCrossAxisAlignment = CrossAxisAlignment.center,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final List<Widget> children;
  final bool initiallyExpanded;

  /// 提供控制器时由宿主初始化并释放，避免程序展开时重复触发用户操作回调。
  final ExpansibleController? controller;
  final ValueChanged<bool>? onExpansionChanged;
  final ShapeBorder? shape;
  final ShapeBorder? collapsedShape;
  final EdgeInsetsGeometry? contentPadding;
  final EdgeInsetsGeometry? childrenPadding;
  final CrossAxisAlignment expandedCrossAxisAlignment;

  @override
  State<FluxExpansionRow> createState() => _FluxExpansionRowState();
}

class _FluxExpansionRowState extends State<FluxExpansionRow> {
  ExpansibleController? _owned;
  ExpansibleController get _controller =>
      widget.controller ?? (_owned ??= ExpansibleController());

  @override
  void initState() {
    super.initState();
    if (widget.controller == null && widget.initiallyExpanded) {
      _controller.expand();
    }
  }

  @override
  void dispose() {
    _owned?.dispose();
    super.dispose();
  }

  void _toggle() {
    _controller.toggle();
    widget.onExpansionChanged?.call(_controller.isExpanded);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final reduced = isReducedMotionEnabled(context);
    return Expansible(
      controller: _controller,
      maintainState: false,
      animationStyle: reduced
          ? AnimationStyle.noAnimation
          : AnimationStyle(
              duration: FluxMotion.controlDuration,
              curve: FluxMotion.controlCurve,
            ),
      headerBuilder: (context, progress) => Semantics(
        expanded: _controller.isExpanded,
        child: FluxListRow(
          title: widget.title,
          subtitle: widget.subtitle,
          leading: widget.leading,
          trailing:
              widget.trailing ??
              Transform.rotate(
                angle: progress.value * math.pi,
                child: CustomPaint(
                  painter: _DisclosurePainter(theme.colors.secondary),
                  size: const Size.square(24),
                ),
              ),
          contentPadding: widget.contentPadding,
          onTap: _toggle,
        ),
      ),
      bodyBuilder: (context, _) => FluxListItemSurface.independent(
        child: Padding(
          padding: widget.childrenPadding ?? EdgeInsets.zero,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: widget.expandedCrossAxisAlignment,
            children: widget.children,
          ),
        ),
      ),
      expansibleBuilder: (context, header, body, progress) {
        final layout = Column(
          mainAxisSize: MainAxisSize.min,
          children: [header, body],
        );
        final shape = ShapeBorder.lerp(
          widget.collapsedShape,
          widget.shape,
          progress.value,
        );
        if (shape == null) return layout;
        return DecoratedBox(
          decoration: ShapeDecoration(shape: shape),
          child: layout,
        );
      },
    );
  }
}

class _DisclosurePainter extends CustomPainter {
  const _DisclosurePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(6, 9)
      ..lineTo(12, 15)
      ..lineTo(18, 9);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_DisclosurePainter oldDelegate) =>
      color != oldDelegate.color;
}
