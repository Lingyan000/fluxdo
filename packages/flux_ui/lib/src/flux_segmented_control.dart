import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'choice_interaction.dart';
import 'flux_adaptive.dart';
import 'flux_dropdown.dart';
import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'segment_track.dart';

/// 分段选项的值在组内唯一，文字可随语言变化。
@immutable
class FluxSegment<T extends Object> {
  const FluxSegment({
    required this.value,
    required this.label,
    this.enabled = true,
    this.key,
  });

  final T value;
  final String label;
  final bool enabled;
  final Key? key;
}

/// 并排比较少量短选项。由宿主回传当前值，选项过多或不够宽时使用下拉菜单。
/// 设计依据见 docs/component-guidelines.md「操作与提交」。
class FluxSegmentedControl<T extends Object> extends StatelessWidget {
  const FluxSegmentedControl({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    this.maxSegments = 4,
    this.desktopAlignment = Alignment.center,
    this.fallbackBuilder,
  }) : assert(maxSegments >= 2);

  final List<FluxSegment<T>> items;
  final T selected;
  final FutureOr<void> Function(T value)? onSelected;

  /// 并排项数的上限。即使未超出上限，也需要保证每个标签的宽度与最小热区。
  final int maxSegments;

  /// 宽桌面上的分段轨道相对于可用区域的对齐方式。
  final AlignmentGeometry desktopAlignment;

  /// 选项过多或标签放不下时的替代布局。需要常显全部选项的页面可提供单选列表。
  final WidgetBuilder? fallbackBuilder;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    assert(items.map((item) => item.value).toSet().length == items.length);
    final theme = FluxTheme.of(context);
    final style = theme.text.label.merge(theme.textTheme.titleSmall);
    final active = style.copyWith(fontWeight: FontWeight.w600);
    final index = items.indexWhere((item) => item.value == selected);
    final target = theme.density.minTarget;
    return LayoutBuilder(
      builder: (context, constraints) {
        Widget fallback() =>
            fallbackBuilder?.call(context) ??
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: target),
              child: FluxDropdown<T>(
                value: selected,
                isExpanded: constraints.hasBoundedWidth,
                compact: true,
                items: [
                  for (final item in items)
                    FluxDropdownItem(
                      value: item.value,
                      label: item.label,
                      enabled: item.enabled,
                    ),
                ],
                onChanged: onSelected == null
                    ? null
                    : (value) {
                        if (value != null && value != selected) {
                          onSelected!(value);
                        }
                      },
              ),
            );
        if (items.length < 2 ||
            items.length > maxSegments ||
            index < 0 ||
            constraints.maxWidth < target * items.length) {
          return fallback();
        }

        // 按最宽的选中标签预留空间，切换时不重新选择布局。
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: 1,
        );
        final measure = MediaQuery.boldTextOf(context)
            ? active.copyWith(fontWeight: FontWeight.bold)
            : active;
        var width = target;
        var height = target;
        try {
          for (final item in items) {
            painter.text = TextSpan(text: item.label, style: measure);
            painter.layout();
            width = math.max(
              width,
              painter.width.ceilToDouble() + 2 * FluxSpacing.small,
            );
            height = math.max(
              height,
              painter.height.ceilToDouble() +
                  SegmentTrack.inset.vertical +
                  FluxSpacing.small,
            );
            if (painter.didExceedMaxLines ||
                width * items.length > constraints.maxWidth ||
                height > constraints.maxHeight) {
              return fallback();
            }
          }
        } finally {
          painter.dispose();
        }
        final segments = _Segments<T>(
          control: this,
          index: index,
          height: height,
          normal: style.copyWith(color: theme.colors.secondary),
          active: active.copyWith(color: theme.colors.selected),
          reduced: isReducedMotionEnabled(context),
        );
        final requiredWidth = width * items.length;
        if (!constraints.hasBoundedWidth) {
          return SizedBox(width: requiredWidth, child: segments);
        }
        if (FluxAdaptive.of(context).platform.isDesktopPlatform) {
          // 连续几行沿用同一宽度，长译文或大字放得下时优先完整显示。
          return Align(
            alignment: desktopAlignment,
            heightFactor: 1,
            child: SizedBox(
              width: math.max(360.0, requiredWidth),
              child: segments,
            ),
          );
        }
        return SizedBox(width: constraints.maxWidth, child: segments);
      },
    );
  }
}

class _Segments<T extends Object> extends StatefulWidget {
  const _Segments({
    required this.control,
    required this.index,
    required this.height,
    required this.normal,
    required this.active,
    required this.reduced,
  });

  final FluxSegmentedControl<T> control;
  final int index;
  final double height;
  final TextStyle normal;
  final TextStyle active;
  final bool reduced;

  @override
  State<_Segments<T>> createState() => _SegmentsState<T>();
}

class _SegmentsState<T extends Object> extends State<_Segments<T>> {
  final _nodes = <T, FocusNode>{};
  final _confirmation = ChoiceConfirmation<T>();

  @override
  void didUpdateWidget(_Segments<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final control = widget.control;
    if (oldWidget.control.selected != control.selected) {
      _confirmation.confirm(control.selected);
    }
    _nodes.removeWhere((value, node) {
      if (control.items.any((item) => item.value == value)) return false;
      node.dispose();
      return true;
    });
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final radius = theme.shapes.borderRadius(FluxShapes.fullThreshold);
    final control = widget.control;
    final commit = control.onSelected;
    final values = [for (final item in control.items) item.value];
    bool enabled(int i) => commit != null && control.items[i].enabled;
    void activate(int i) {
      if (i != widget.index && commit != null && control.items[i].enabled) {
        _confirmation.request(values[i], control.selected, commit);
      }
    }

    Widget segment(int i) {
      final item = control.items[i];
      final selected = i == widget.index;
      return Expanded(
        key: ValueKey(item.value),
        child: FluxActionSurface(
          focusNode: _nodes.putIfAbsent(item.value, FocusNode.new),
          selected: selected,
          inMutuallyExclusiveGroup: true,
          onTap: enabled(i) ? () => activate(i) : null,
          feedbackBuilder: (states, child) => Padding(
            padding: SegmentTrack.inset,
            child: FluxStateLayer(
              states: states,
              shape: RoundedSuperellipseBorder(borderRadius: radius),
              child: child,
            ),
          ),
          child: Center(
            child: Builder(
              builder: (context) {
                final preview = SegmentTrack.previewOf(context, i);
                return AnimatedDefaultTextStyle(
                  style: !enabled(i)
                      ? widget.normal.copyWith(color: theme.colors.disabled)
                      : TextStyle.lerp(
                          widget.normal,
                          widget.active,
                          preview ?? (selected ? 1 : 0),
                        )!,
                  duration: widget.reduced || preview != null
                      ? Duration.zero
                      : FluxMotion.controlDuration,
                  curve: FluxMotion.controlCurve,
                  child: Text(
                    item.label,
                    key: item.key,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              },
            ),
          ),
        ),
      );
    }

    return ChoiceNavigation<T>(
      values: values,
      nodes: _nodes,
      enabled: enabled,
      child: SegmentTrack.draggable(
        values: values,
        selectedIndex: widget.index,
        onSelected: commit == null ? null : activate,
        enabled: enabled,
        height: widget.height,
        radius: radius,
        selectedColor: theme.colors.selected,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (var i = 0; i < control.items.length; i++) segment(i)],
        ),
      ),
    );
  }
}
