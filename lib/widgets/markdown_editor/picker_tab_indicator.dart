import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

const _tabDuration = Duration(milliseconds: 200);
const _tabCurve = Curves.easeOut;

/// 两种表情面板的分类条共用同一段首尾留白。
const pickerTabPadding = 4.0;

/// 分类条尽量居中当前项，指示器与分类条同步移动。
void centerPickerTab(
  ScrollController controller,
  int index,
  double slotWidth, {
  required bool reduced,
}) {
  if (!controller.hasClients) return;
  final position = controller.position;
  if (!position.hasContentDimensions) return;
  final center = pickerTabPadding + (index + 0.5) * slotWidth;
  final target = (center - position.viewportDimension / 2).clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
  if ((target - position.pixels).abs() < 0.5) {
    // 快速切回原项时，旧的居中动画可能还没走出第一帧。
    if (position.isScrollingNotifier.value) position.jumpTo(target);
    return;
  }
  if (reduced) {
    position.jumpTo(target);
    return;
  }
  position.animateTo(target, duration: _tabDuration, curve: _tabCurve);
}

/// 位置变化仅平移绘制，避免逐帧重新布局整行分类图标。
class PickerTabIndicator extends StatelessWidget {
  const PickerTabIndicator({
    super.key,
    required this.activeIndex,
    required this.count,
    required this.slotWidth,
    required this.width,
    required this.margin,
  });

  final ValueNotifier<int> activeIndex;
  final int count;
  final double slotWidth;
  final double width;
  final double margin;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final theme = FluxTheme.of(context);
    final sign = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    final reduced = isReducedMotionEnabled(context);
    return PositionedDirectional(
      start: margin,
      end: margin,
      top: 4,
      bottom: 4,
      child: IgnorePointer(
        child: RepaintBoundary(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: ValueListenableBuilder<int>(
              valueListenable: activeIndex,
              builder: (_, raw, child) {
                final index = raw.clamp(0, count - 1);
                return AnimatedSlide(
                  offset: Offset(sign * index * slotWidth / width, 0),
                  duration: reduced ? Duration.zero : _tabDuration,
                  curve: _tabCurve,
                  child: child!,
                );
              },
              child: SizedBox(
                width: width,
                height: double.infinity,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: theme.colorScheme.primaryContainer,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(13),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 分类标题跟随系统字号增长，小字号下保持各分组的基线和留白一致。
class PickerSectionHeader extends StatelessWidget {
  const PickerSectionHeader(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 26),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(17, 4, 17, 2),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
