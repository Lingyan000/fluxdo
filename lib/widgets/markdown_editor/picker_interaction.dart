import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart'
    show
        LongPressGestureRecognizer,
        computeHitSlop,
        kPrimaryButton,
        PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'emoji_grid_cache.dart';

/// 分组标题是常驻的 sliver，只读取目标标题所在视口，避免连同外层弹窗一起滚动。
class PickerGroupNavigation {
  PickerGroupNavigation({this.gridCache});
  final EmojiGridCache? gridCache;
  Object? _flight;

  void interrupt() {
    _flight = null;
    gridCache?.value = null;
  }

  bool get isAnimating => _flight != null;

  Future<void> reveal(BuildContext header) async {
    final position = Scrollable.of(header, axis: Axis.vertical).position;
    final object = header.findRenderObject();
    if (object == null || !object.attached || !position.hasContentDimensions) {
      return;
    }
    final offset = RenderAbstractViewport.of(object)
        .getOffsetToReveal(object, 0)
        .offset
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    interrupt();
    final flight = _flight = Object();
    try {
      final delta = offset - position.pixels;
      if (isReducedMotionEnabled(header) || delta.abs() < 1) {
        // 再点当前类目也要停下上一轮尚未结束的滚动。
        position.jumpTo(offset);
        return;
      }
      // 远跳只在目标附近滑入。否则一帧内会创建、解码再丢弃数屏图片。
      final distance = math.min(position.viewportDimension * .4, 112.0);
      if (delta.abs() > position.viewportDimension) {
        final start = offset - delta.sign * distance;
        final cache = gridCache;
        if (cache != null) {
          if (position.isScrollingNotifier.value) {
            position.jumpTo(position.pixels);
          }
          final initial = position.pixels;
          await cache.prepare(
            start,
            position.viewportDimension,
            active: () => identical(_flight, flight),
          );
          if (!identical(_flight, flight) ||
              !header.mounted ||
              position.pixels != initial ||
              !identical(
                Scrollable.maybeOf(header, axis: Axis.vertical)?.position,
                position,
              )) {
            return;
          }
          cache.value = null;
        }
        position.jumpTo(start);
      }
      await position.animateTo(
        offset,
        duration: const Duration(milliseconds: 190),
        curve: Curves.easeOutCubic,
      );
    } finally {
      // 再次点击或手势接管会中止旧动画，旧 Future 不能覆盖下一次点击。
      if (identical(_flight, flight)) interrupt();
    }
  }
}

/// 标题高度随字体和分组内容变化，按布局结果二分查找，避免逐个转换全局坐标。
int pickerVisibleGroup(List<GlobalKey> keys, BuildContext area) {
  final box = area.findRenderObject();
  if (box == null || !box.attached) return 0;
  var low = 0;
  var high = keys.length;
  while (low + 1 < high) {
    final middle = (low + high) ~/ 2;
    final title = keys[middle].currentContext?.findRenderObject();
    if (title is RenderBox &&
        title.attached &&
        title.localToGlobal(Offset.zero, ancestor: box).dy <= 20) {
      low = middle;
    } else {
      high = middle;
    }
  }
  return low;
}

/// 整个分类槽都能点。按下时收紧图标，只有识别为点击时才触发触觉。
class PickerTabButton extends StatelessWidget {
  const PickerTabButton({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
    this.selected,
    this.radius = 8,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;
  final bool? selected;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      child: FluxPressable(
        cardPress: true,
        semanticLabel: label,
        borderRadius: context.shapes.borderRadius(radius),
        pressedColor: FluxTheme.of(context).colorScheme.primary
            .withValues(alpha: .14),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: child,
      ),
    );
  }
}

/// 触碰时立即点亮当前格，抬起后淡出。可选用按住滑选预览，贴纸仍保留自己的长按手势。
/// 只给真正触碰过的格子创建动画，滚动经过的图片不分配控制器。
class PickerCellFeedback extends StatefulWidget {
  const PickerCellFeedback({
    super.key,
    required this.child,
    this.previewBuilder,
    this.onPreviewSelected,
  }) : assert((previewBuilder == null) == (onPreviewSelected == null));

  /// 按住时在当前浮层坐标系中构建放大预览。
  final Widget Function(Rect anchor, Size overlaySize)? previewBuilder;
  final VoidCallback? onPreviewSelected;
  final Widget child;

  @override
  State<PickerCellFeedback> createState() => _PickerCellFeedbackState();
}

class _PickerCellFeedbackState extends State<PickerCellFeedback>
    with SingleTickerProviderStateMixin {
  AnimationController? _release;
  PointerDownEvent? _pointer;

  LongPressGestureRecognizer? _hold;
  OverlayEntry? _preview;
  RenderMetaData? _activeCell;
  Widget? _previewContent;

  // 以当前可点击的格子为准，跳过分组标题、悬浮工具栏和其他搜索视口。
  RenderMetaData? _cellAt(Offset position) {
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      hit,
      position,
      View.of(context).viewId,
    );
    for (final entry in hit.path) {
      final target = entry.target;
      if (target is RenderMetaData &&
          target.metaData is PickerCellFeedback &&
          RenderAbstractViewport.maybeOf(target) ==
              RenderAbstractViewport.maybeOf(context.findRenderObject())) {
        return target;
      }
    }
    return null;
  }

  void _updatePreview(Offset position) {
    final cell = _cellAt(position);
    if (cell == _activeCell) return;
    if (cell == null) {
      _dismissPreview();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    final target = overlay?.context.findRenderObject();
    if (overlay == null || target is! RenderBox || !target.hasSize) return;
    final rect = MatrixUtils.transformRect(
      cell.getTransformTo(target),
      Offset.zero & cell.size,
    );
    final feedback = cell.metaData as PickerCellFeedback;
    _activeCell = cell;
    _previewContent = InheritedTheme.captureAll(
      context,
      feedback.previewBuilder!(rect, target.size),
      to: overlay.context,
    );
    // 跨格时复用同一浮层和入场动画，避免气泡反复缩放。
    if (_preview != null) {
      _preview!.markNeedsBuild();
    } else {
      final entry = _preview = OverlayEntry(
        builder: (_) => _previewContent ?? const SizedBox.shrink(),
      );
      overlay.insert(entry);
    }
  }

  void _commitPreview(Offset position) {
    final feedback = _cellAt(position)?.metaData as PickerCellFeedback?;
    _dismissPreview();
    feedback?.onPreviewSelected?.call();
  }

  void _dismissPreview() {
    _activeCell = null;
    _previewContent = null;
    _preview?.remove();
    _preview?.dispose();
    _preview = null;
  }

  @override
  void deactivate() {
    // 按住时关闭面板，旧命中路径仍可能收到这根手指的抬起事件。
    _pointer = null;
    _hold?.dispose();
    _hold = null;
    _dismissPreview();
    super.deactivate();
  }

  void _down(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event;
    // 预览出现前仍可点按、滚动和翻页，出现后由长按手势独占本次滑选。
    if (widget.previewBuilder != null &&
        event.kind != PointerDeviceKind.mouse) {
      final hold = _hold ??=
          LongPressGestureRecognizer(
              debugOwner: this,
              duration: const Duration(milliseconds: 100),
            )
            ..onLongPressStart = (details) {
              _release!.value = 0;
              _updatePreview(details.globalPosition);
            }
            ..onLongPressMoveUpdate = (details) {
              _updatePreview(details.globalPosition);
            }
            ..onLongPressEnd = (details) {
              _commitPreview(details.globalPosition);
            }
            ..onLongPressCancel = _dismissPreview;
      hold.gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
      hold.addPointer(event);
    }
    final release = _release ??= AnimationController(vsync: this)
      ..addListener(_repaint);
    release.value = 1;
  }

  void _repaint() => setState(() {});

  void _move(PointerMoveEvent event) {
    final origin = _pointer;
    if (origin == null ||
        event.pointer != origin.pointer ||
        _release!.value == 0) {
      return;
    }
    final slop = computeHitSlop(
      event.kind,
      MediaQuery.maybeGestureSettingsOf(context),
    );
    if ((event.position - origin.position).distanceSquared > slop * slop) {
      _end(event);
    }
  }

  void _end(PointerEvent event) {
    if (event.pointer != _pointer?.pointer) return;
    _pointer = null;
    if (_release!.value == 0) return;
    if (event is PointerUpEvent && !isReducedMotionEnabled(context)) {
      FluxMotion.defaultEffects.animateTo(_release!, 0);
    } else {
      _release!.value = 0;
    }
  }

  @override
  void dispose() {
    _release?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final amount = _release?.value ?? 0;
    final listener = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _end,
      onPointerCancel: _end,
      child: DecoratedBox(
        decoration: amount == 0
            ? const BoxDecoration()
            : ShapeDecoration(
                color: FluxTheme.of(context).colorScheme.primary
                    .withValues(alpha: .18 * amount),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                ),
              ),
        child: Transform.scale(
          scale: amount == 0 || isReducedMotionEnabled(context)
              ? 1
              : 1 - .10 * amount,
          transformHitTests: false,
          child: widget.child,
        ),
      ),
    );
    if (widget.previewBuilder == null) return listener;
    return MetaData(metaData: widget, child: listener);
  }
}
