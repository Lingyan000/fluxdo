import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../common/fading_edge_scroll_view.dart';

enum PhotoTool {
  paint,
  text,
  privacy,
  crop,
  tune,
  filter,
  emoji;

  (Object, String) describe(AppLocalizations s) => switch (this) {
    paint => (AppIcons.paintBrush, s.imageEditor_mark),
    text => (AppIcons.textSize, s.imageEditor_text),
    privacy => (AppIcons.privacy, s.imageEditor_maskTool),
    crop => (AppIcons.crop, s.imageEditor_crop),
    tune => (AppIcons.tune, s.imageEditor_adjustTool),
    filter => (AppIcons.photoFilter, s.imageEditor_filter),
    emoji => (AppIcons.smile, s.imageEditor_emoji),
  };
}

class PhotoToolbar extends StatelessWidget {
  const PhotoToolbar({
    super.key,
    required this.side,
    required this.selected,
    required this.onSelected,
  });
  final bool side;
  final PhotoTool? selected;
  final ValueChanged<PhotoTool> onSelected;

  @override
  Widget build(BuildContext context) {
    // 表情和图片贴纸由标注工具的同一选择器承载。
    final tools = PhotoTool.values
        .where((tool) => tool != PhotoTool.emoji)
        .toList();
    if (FluxAdaptive.of(context).platform.isDesktopPlatform) {
      final theme = FluxTheme.of(context);
      return PhotoStrip(
        side: true,
        columns: side ? 3 : tools.length,
        minWidth: 86,
        children: [
          for (final tool in tools)
            Semantics(
              selected: selected == tool,
              child: FluxButton(
                variant: selected == tool
                    ? FluxButtonVariant.tonal
                    : FluxButtonVariant.plain,
                style: FluxButtonStyle.fixed(
                  foregroundColor: selected == tool
                      ? theme.colors.selected
                      : theme.colors.secondary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  iconSize: 19,
                ),
                icon: FluxNavigationIcon(
                  selected: selected == tool,
                  child: AppIcon(tool.describe(context.l10n).$1),
                ),
                onPressed: () => onSelected(tool),
                child: Text(tool.describe(context.l10n).$2),
              ),
            ),
        ],
      );
    }
    final labelSize = MediaQuery.textScalerOf(context).scale(12);
    Widget row(List<PhotoTool> items) {
      final index = items.indexWhere((tool) => tool == selected);
      return FadingEdgeScrollView(
        fadeLeft: true,
        fadePixels: 24,
        child: FluxNavigationBar.strip(
          minItemWidth: math.max(84, 48 + labelSize * 3),
          selectedIndex: index,
          showIndicator: index >= 0,
          onDestinationSelected: (i) => onSelected(items[i]),
          destinations: [
            for (final tool in items) _destination(tool, context.l10n),
          ],
        ),
      );
    }

    if (!side) return row(tools);
    final columns = (tools.length / 2).ceil();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row(tools.take(columns).toList()),
        row(tools.skip(columns).toList()),
      ],
    );
  }

  FluxDestination _destination(PhotoTool tool, AppLocalizations s) {
    final (icon, label) = tool.describe(s);
    return FluxDestination(
      id: tool,
      label: label,
      icon: FluxNavigationIcon(
        selected: tool == selected,
        child: AppIcon(icon),
      ),
    );
  }
}

/// 横排优先等分，窄屏和大字允许横滑；侧栏按相同的最小热区自动分行。
class PhotoStrip extends StatelessWidget {
  const PhotoStrip({
    super.key,
    required this.children,
    required this.side,
    this.spacing = 6,
    this.columns,
    this.minWidth = 64,
  });
  final List<Widget> children;
  final bool side;
  final double spacing;
  final int? columns;
  final double minWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final minimum = math.max(
        48.0,
        minWidth * MediaQuery.textScalerOf(context).scale(12) / 12,
      );
      final capacity = columns == null
          ? null
          : side
          ? math.min(
              columns!,
              math.max(
                1,
                ((box.maxWidth + spacing) / (minimum + spacing)).floor(),
              ),
            )
          : columns!;
      // 侧栏和窄窗均分各行，避免六个入口排成五加一。
      final count =
          side &&
              capacity != null &&
              children.length > capacity &&
              FluxAdaptive.of(context).platform.isDesktopPlatform
          ? (children.length / (children.length / capacity).ceil()).ceil()
          : capacity;
      // 横排还有工具时，露出下一项的一部分来提示可横滑。
      final peek = !side && count != null && children.length > count ? .4 : .0;
      final items = count == null
          ? children
          : [
              for (final item in children)
                SizedBox(
                  width: math.max(
                    minimum,
                    (box.maxWidth + spacing) / (count + peek) - spacing,
                  ),
                  child: item,
                ),
            ];
      if (side) {
        return Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: spacing,
          runSpacing: spacing,
          children: items,
        );
      }
      return SingleChildScrollView(
        primary: false,
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: spacing,
            children: items,
          ),
        ),
      );
    },
  );
}

class PhotoCategory extends StatelessWidget {
  const PhotoCategory(this.name, this.active, this.choose, {super.key});
  final String name;
  final bool active;
  final VoidCallback choose;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Semantics(
      selected: active,
      child: FluxPressable(
        onTap: choose,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 48),
          child: Center(
            widthFactor: 1,
            child: Text(
              name,
              style: theme.text.body.copyWith(
                color: active
                    ? theme.colors.foreground
                    : theme.colors.secondary,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PhotoOption extends StatelessWidget {
  const PhotoOption({
    super.key,
    required this.title,
    this.icon,
    required this.onTap,
    this.active,
    this.sample,
  });
  final String title;
  final Widget? icon;
  final bool? active;
  final VoidCallback? onTap;
  final Widget? sample;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final selected = active == true;
    final radius = context.shapes.borderRadius(16);
    final fg = onTap == null
        ? colors.disabled
        : selected
        ? colors.selected
        : colors.foreground;
    final body = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        ?icon,
        const SizedBox(height: 4),
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.text.detail.copyWith(
            color: fg,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
    return Semantics(
      selected: active,
      child: FluxPressable(
        onTap: onTap == null
            ? null
            : () {
                final scroll = Scrollable.maybeOf(
                  context,
                  axis: Axis.horizontal,
                );
                final item = context.findRenderObject();
                if (scroll != null &&
                    item != null &&
                    scroll.position.maxScrollExtent > 0) {
                  scroll.position.ensureVisible(
                    item,
                    alignment: .5,
                    duration: isReducedMotionEnabled(context)
                        ? Duration.zero
                        : FluxMotion.controlDuration,
                    curve: FluxMotion.controlCurve,
                  );
                }
                onTap!();
              },
        semanticLabel: title,
        borderRadius: radius,
        child: AnimatedContainer(
          duration: isReducedMotionEnabled(context)
              ? Duration.zero
              : FluxMotion.controlDuration,
          curve: FluxMotion.controlCurve,
          padding: const EdgeInsets.all(4),
          foregroundDecoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: colors.selected.withValues(alpha: selected ? 1 : 0),
              width: 2,
            ),
          ),
          child: FluxCard(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Container(
              alignment: Alignment.center,
              constraints: const BoxConstraints(minHeight: 60),
              child: sample != null
                  ? Stack(
                      children: [
                        sample!,
                        if (selected)
                          PositionedDirectional(
                            top: 4,
                            end: 4,
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: ShapeDecoration(
                                shape: theme.shapes.circle(
                                  side: BorderSide(
                                    color: colors.onSelected.withValues(
                                      alpha: .6,
                                    ),
                                  ),
                                ),
                                color: colors.selected,
                              ),
                              child: AppIcon(
                                AppIcons.check,
                                size: 13,
                                color: colors.onSelected,
                              ),
                            ),
                          ),
                      ],
                    )
                  : IconTheme.merge(
                      data: IconThemeData(
                        size: 23,
                        color: fg,
                        fill: selected ? 1 : 0,
                      ),
                      child: body,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 隐藏非当前操作时保留热区布局，拖动中的刻度尺和画布不移位。
class PhotoChrome extends StatelessWidget {
  const PhotoChrome({super.key, required this.hidden, required this.child});
  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: hidden,
    child: AnimatedOpacity(
      duration: isReducedMotionEnabled(context)
          ? Duration.zero
          : FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
      opacity: hidden ? 0 : 1,
      child: child,
    ),
  );
}

/// 侧栏使用绝对位置滑杆，允许鼠标直接点选，也可以用方向键微调。
class PhotoValueSlider extends StatelessWidget {
  const PhotoValueSlider({
    super.key,
    required this.label,
    required this.value,
    required this.format,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions = 100,
    this.onStart,
    this.onEnd,
    this.onCancel,
    this.onReset,
  });

  final String label;
  final double min, max, value;
  final int divisions;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  final VoidCallback? onStart, onEnd, onCancel, onReset;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final number = Text(
      format(value),
      style: theme.text.label,
      textAlign: TextAlign.end,
    );
    return Row(
      spacing: 8,
      children: [
        SizedBox(
          width: MediaQuery.textScalerOf(context).scale(60).clamp(56, 92),
          child: Text(
            label,
            style: theme.text.body,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Expanded(
          child: FluxSlider(
            semanticLabel: label,
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            formatValue: format,
            onChanged: onChanged,
            onChangeStart: onStart == null ? null : (_) => onStart!(),
            onChangeEnd: onEnd == null ? null : (_) => onEnd!(),
            onChangeCancel: onCancel,
            showIndicator: false,
          ),
        ),
        SizedBox(
          width: math.max(52, MediaQuery.textScalerOf(context).scale(52)),
          child: onReset == null
              ? number
              : FluxTooltip(
                  message: context.l10n.common_reset,
                  child: FluxPressable(
                    onTap: onReset,
                    semanticLabel:
                        '$label ${format(value)} ${context.l10n.common_reset}',
                    borderRadius: context.shapes.borderRadius(8),
                    child: Container(
                      alignment: AlignmentDirectional.centerEnd,
                      constraints: BoxConstraints(
                        minHeight: theme.density.minTarget,
                      ),
                      child: number,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class PhotoRuler extends StatelessWidget {
  const PhotoRuler({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    required this.format,
    this.min = 0,
    this.max = 1,
    this.divisions = 100,
    this.ticks,
    this.onStart,
    this.onEnd,
    this.onCancel,
  });
  final String label;
  final double value, min, max;
  final int divisions;
  final int? ticks;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  final VoidCallback? onStart, onEnd, onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    final count = ticks ?? math.min(90, divisions);
    return FluxSlider(
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      semanticLabel: label,
      formatValue: format,
      onChanged: onChanged,
      onChangeStart: (_) => onStart?.call(),
      onChangeEnd: (_) => onEnd?.call(),
      onChangeCancel: onCancel,
      dragTrack: true,
      showIndicator: onStart == null,
      relativeExtent: count * _Ticks.step,
      painterBuilder: (_, g) => _Ticks(
        g,
        colors.secondary,
        colors.selected,
        count,
        min < 0 && min == -max,
      ),
    );
  }
}

class _Ticks extends CustomPainter {
  const _Ticks(this.track, this.tick, this.cursor, this.count, this.centered);
  static const step = 10.0;
  final int count;
  final bool centered;
  final FluxSliderGeometry track;
  final Color tick, cursor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || track.start == track.end) return;
    final center = size.center(Offset.zero);
    final position =
        (track.thumb - track.start) / (track.end - track.start) * count;
    final brush = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.4;
    final direction = track.end > track.start ? 1 : -1;
    for (var i = 0; i <= count; i++) {
      final dx = (i - position) * step * direction;
      final fade = ((1 - dx.abs() / center.dx) * 3).clamp(0.0, 1.0);
      if (fade <= 0 || dx.abs() < 2) continue;
      final h = i % 5 == 0 ? 8.0 : 5.5;
      brush.color = tick.withValues(alpha: fade * .82);
      canvas.drawLine(center + Offset(dx, -h), center + Offset(dx, h), brush);
      if (centered && i * 2 == count) {
        canvas.drawCircle(center + Offset(dx, -13), 1.6, brush);
      }
    }
    final h = 12.0 + track.press * 2;
    canvas.drawLine(
      center - Offset(0, h),
      center + Offset(0, h),
      brush
        ..color = cursor
        ..strokeWidth = track.highlighted ? 3.8 : 2.7,
    );
  }

  @override
  bool shouldRepaint(_Ticks old) =>
      track != old.track ||
      tick != old.tick ||
      cursor != old.cursor ||
      count != old.count ||
      centered != old.centered;
}
