import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'bar_toolbar.dart';
import 'flux_bar_surface.dart';
import 'flux_bar_theme.dart';
import 'flux_control_labels.dart';
import 'flux_glyph.dart';
import 'flux_icon_button.dart';
import 'flux_bar_transition.dart';
import 'flux_pressable.dart';
import 'flux_theme.dart';

/// 标题面板和仅有操作列表的面板使用同一个拖柄。
class FluxSheetGrip extends StatelessWidget {
  const FluxSheetGrip({super.key, this.height = 16});

  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return SizedBox(
      height: height,
      child: Center(
        child: SizedBox(
          width: 36,
          height: 5,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: theme.colors.secondary.withValues(alpha: .42),
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.shapes.borderRadius(2.5),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 关闭、标题和操作共用一行。只有存在第二个高度时才提供切换动作。
class FluxSheetHeader extends StatelessWidget {
  static double _rowHeight(BuildContext context) {
    final title = FluxBarTheme.titleOf(context);
    final size = MediaQuery.textScalerOf(
      context,
    ).scale(title.fontSize ?? FluxBarTheme.titleSize);
    return math.max(FluxSpacing.touchTarget, size * (title.height ?? 1.25));
  }

  static const _gripHeight = 16.0;
  static const _gripOnlyHeight = 24.0;
  static double gripTop(bool compact) => _padding(true, compact).top;
  static EdgeInsets _padding(bool handle, bool compact) => compact && handle
      ? EdgeInsets.zero
      : EdgeInsets.only(top: handle ? 4 : 10, bottom: 6);

  /// 带标题的滚动面板把这段空间留在内容开头，避免字号变化或拖柄隐藏时遮挡。
  static double heightOf(
    BuildContext context, {
    required bool showDragHandle,
    bool compact = false,
    bool hasRow = true,
  }) {
    final padding = _padding(showDragHandle, compact).vertical;
    if (!hasRow) return showDragHandle ? padding + _gripOnlyHeight : 0;
    return padding + (showDragHandle ? _gripHeight : 0) + _rowHeight(context);
  }

  const FluxSheetHeader({
    super.key,
    required this.title,
    required this.actions,
    required this.showCloseButton,
    this.onClose,
    this.onBack,
    required this.showDragHandle,
    this.externalDragHandle = false,
    this.compact = false,
    this.expanded,
    this.onToggle,
  });

  final Widget? title;
  final List<Widget> actions;
  final bool showCloseButton;
  final VoidCallback? onClose;

  /// 子页返回上一级，根页才关闭整个面板。
  final VoidCallback? onBack;
  final bool showDragHandle;

  /// 多页共用外壳上的拖柄，页内仅预留相同的高度。
  final bool externalDragHandle;

  /// 键盘挤压可用高度时收起外部留白，保留拖柄与操作热区。
  final bool compact;
  final bool? expanded;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final hasRow = title != null || actions.isNotEmpty;
    final height = _rowHeight(context);
    if (!hasRow && !showDragHandle) return const SizedBox.shrink();

    Widget? heading = title;
    if (heading != null) {
      heading = DefaultTextStyle(
        textAlign: TextAlign.center,
        style: FluxBarTheme.titleOf(context),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        child: heading,
      );
      if (onToggle != null) {
        heading = FluxPressable(
          onTap: onToggle,
          borderRadius: theme.shapes.borderRadius(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: FluxSpacing.touchTarget,
            ),
            child: Center(widthFactor: 1, child: heading),
          ),
        );
      }
      heading = Semantics(header: true, expanded: expanded, child: heading);
    }
    final labels = FluxControlLabels.maybeOf(context);
    final motion = externalDragHandle
        ? FluxPageBarTransition.of(context)
        : null;
    final toolbar = SizedBox(
      height: height,
      child: BarToolbar(
        leading: !showCloseButton
            ? null
            : Center(
                widthFactor: 1,
                child: FluxBarActionGroup(
                  side: motion == null ? null : BarSide.leading,
                  sheet: true,
                  child: FluxIconButton(
                    icon: FluxGlyph(
                      onBack == null ? FluxGlyphKind.close : FluxGlyphKind.back,
                    ),
                    label: onBack == null ? labels?.close : labels?.back,
                    onPressed:
                        onBack ??
                        onClose ??
                        () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
        middle: heading == null
            ? null
            : motion?.heading(heading, sheet: true) ?? heading,
        middleSpacing: FluxSpacing.small,
        trailing: actions.isEmpty
            ? null
            : FluxBarActionGroup.actions(
                actions,
                side: motion == null ? null : BarSide.trailing,
                sheet: true,
              ),
      ),
    );
    return Padding(
      padding: _padding(showDragHandle, compact),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDragHandle && externalDragHandle)
            SizedBox(height: hasRow ? _gripHeight : _gripOnlyHeight)
          else if (showDragHandle)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: hasRow,
              onTap: onToggle,
              child: FluxSheetGrip(
                height: hasRow ? _gripHeight : _gripOnlyHeight,
              ),
            ),
          if (hasRow) toolbar,
        ],
      ),
    );
  }
}
