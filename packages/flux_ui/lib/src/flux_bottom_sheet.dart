import 'package:flutter/widgets.dart';

import 'flux_control_labels.dart';
import 'flux_dialog.dart';
import 'flux_resizable_sheet.dart';
import 'flux_sheet_header.dart';
import 'flux_sheet_surface.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';

/// 面板只处理外观和拖动。路由提供唯一的进度源并负责决定能否关闭，
/// 这样普通面板与从锚点展开的面板可以使用不同的退场路径。
class FluxBottomSheet extends StatefulWidget {
  const FluxBottomSheet({
    super.key,
    required this.animationController,
    required this.builder,
    required this.onClosing,
    this.onDragStart,
    this.onDragEnd,
    this.enableDrag = true,
    this.showDragHandle = false,
    this.backgroundColor,
    this.elevation,
    this.shape,
    this.clipBehavior = Clip.none,
    this.constraints,
  });

  final AnimationController? animationController;
  final WidgetBuilder builder;
  final VoidCallback onClosing;
  final GestureDragStartCallback? onDragStart;

  /// 路由接手松手后的运动。速度以面板高度每秒为单位，向上为正。
  final void Function(double velocity, {required bool dismiss})? onDragEnd;
  final bool enableDrag;
  final bool showDragHandle;
  final Color? backgroundColor;
  final double? elevation;
  final ShapeBorder? shape;
  final Clip clipBehavior;
  final BoxConstraints? constraints;

  @override
  State<FluxBottomSheet> createState() => _FluxBottomSheetState();
}

class _FluxBottomSheetState extends State<FluxBottomSheet> {
  static const _dismissSpeed = 700.0;
  bool _dragging = false;

  void _start(DragStartDetails details) {
    final control = widget.animationController;
    if (control == null || control.status == AnimationStatus.reverse) return;
    control.stop();
    _dragging = true;
    widget.onDragStart?.call(details);
  }

  void _update(DragUpdateDetails details) {
    final height = context.size?.height ?? 0;
    final control = widget.animationController;
    if (!_dragging || height <= 0 || control == null) return;
    control.value = (control.value - details.delta.dy / height).clamp(
      .001,
      1.0,
    );
  }

  void _end(DragEndDetails? details) {
    if (!_dragging) return;
    _dragging = false;
    final control = widget.animationController;
    if (control == null || control.status == AnimationStatus.reverse) return;
    final velocity = details?.primaryVelocity ?? 0;
    final dismiss =
        details != null &&
        (velocity > _dismissSpeed ||
            (velocity >= -_dismissSpeed && control.value < .5));
    if (widget.onDragEnd case final onDragEnd?) {
      final height = context.size?.height ?? 0;
      onDragEnd(height > 0 ? -velocity / height : 0, dismiss: dismiss);
    } else if (dismiss) {
      _close();
    } else {
      control.forward();
    }
  }

  void _close() {
    final control = widget.animationController;
    if (control?.status == AnimationStatus.reverse) return;
    control?.reverse();
    widget.onClosing();
  }

  bool _onExtent(DraggableScrollableNotification notification) {
    if (notification.depth == 0 &&
        notification.shouldCloseOnMinExtent &&
        notification.extent <= notification.minExtent) {
      _close();
    }
    return false;
  }

  Widget _dragRegion(Widget child) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onVerticalDragStart: _start,
    onVerticalDragUpdate: _update,
    onVerticalDragEnd: _end,
    onVerticalDragCancel: () => _end(null),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.bottomSheetTheme;
    Widget content = Builder(builder: widget.builder);
    if (widget.showDragHandle && widget.enableDrag) {
      final grip = Semantics(
        button: true,
        label: FluxControlLabels.maybeOf(context)?.dismiss,
        onTap: _close,
        child: const FluxSheetGrip(height: 32),
      );
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          grip,
          Flexible(child: content),
        ],
      );
    }
    final shape =
        widget.shape ??
        style.shape ??
        RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: theme.shapes.radius(28)),
        );
    final fill =
        widget.backgroundColor ??
        style.backgroundColor ??
        theme.colorScheme.surfaceContainerLow;
    content = NotificationListener<FluxSheetDismissNotification>(
      onNotification: (_) {
        _close();
        return true;
      },
      child: NotificationListener<DraggableScrollableNotification>(
        onNotification: _onExtent,
        child: content,
      ),
    );
    Widget result = fill.a != 0 && widget.shape == null
        ? FluxSheetSurface(color: fill, child: content)
        : FluxSurface(
            color: fill,
            shape: shape,
            clipBehavior: widget.clipBehavior,
            elevation: fill.a == 0
                ? 0
                : widget.elevation ?? style.elevation ?? 1,
            child: content,
          );
    if (widget.enableDrag) result = _dragRegion(result);
    final constraints = widget.constraints ?? style.constraints;
    return constraints == null
        ? result
        : ConstrainedBox(constraints: constraints, child: result);
  }
}
