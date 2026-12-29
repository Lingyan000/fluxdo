import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_motion.dart';
import 'motion.dart';

/// 同一页面内切换浏览和选择等工具行。仅切换前景，沿用外层栏面的材质和安全区。
/// [child] 使用不同的类型或键标识模式，同一模式内的计数、标题更新不会重播。
class FluxBarModeSwitcher extends StatefulWidget {
  const FluxBarModeSwitcher({super.key, required this.child});

  final Widget child;

  @override
  State<FluxBarModeSwitcher> createState() => _FluxBarModeSwitcherState();
}

class _FluxBarModeSwitcherState extends State<FluxBarModeSwitcher>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: FluxMotion.controlDuration,
    value: 1,
  );
  late final _reverse = ReverseAnimation(_controller);
  Widget? _outgoing;
  bool _forward = true;
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = isReducedMotionEnabled(context);
    if (_reduced && _outgoing != null) {
      _outgoing = null;
      _controller.value = _forward ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(FluxBarModeSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_reduced || Widget.canUpdate(oldWidget.child, widget.child)) return;
    // 退场完成前切回原模式，沿当前进度原路返回，不创建第三份工具行。
    final reversing =
        _outgoing != null && Widget.canUpdate(_outgoing!, widget.child);
    _outgoing = oldWidget.child;
    _forward = !_forward;
    final transition = _forward
        ? _controller.forward(from: reversing ? null : 0)
        : _controller.reverse(from: reversing ? null : 1);
    transition.then((_) {
      if (mounted) setState(() => _outgoing = null);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _entry(Widget child, bool active) => ExcludeSemantics(
    key: ValueKey(active == _forward),
    excluding: !active,
    child: ExcludeFocus(
      excluding: !active,
      child: IgnorePointer(
        ignoring: !active,
        child: BarModeMotion(
          progress: active == _forward ? _controller : _reverse,
          child: child,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      // 反向时保持原有绘制顺序，避免浅底操作组盖到退场的主按钮文字上。
      if (_forward) _entry(widget.child, true),
      if (_outgoing case final previous?) _entry(previous, false),
      if (!_forward) _entry(widget.child, true),
    ],
  );
}

class BarModeMotion extends InheritedWidget {
  const BarModeMotion({
    super.key,
    required this.progress,
    required super.child,
  });

  final Animation<double> progress;

  static BarModeMotion? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BarModeMotion>();

  // 底色持续交接，前景分时显隐，避免同一位置同时出现图标与文字。
  Animation<double> _fade(double start) => progress.drive(
    CurveTween(curve: Interval(start, .96, curve: Curves.easeOutCubic)),
  );

  Widget title(Widget child) {
    final opacity = _fade(.50);
    return FadeTransition(
      opacity: opacity,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, .18),
          end: Offset.zero,
        ).animate(opacity),
        child: child,
      ),
    );
  }

  Widget icons(Widget child) =>
      FadeTransition(opacity: _fade(.56), child: child);

  Widget group(
    Widget child, {
    required bool standalone,
    required Alignment anchor,
  }) {
    final opacity = standalone
        ? _fade(.44)
        : progress.drive(CurveTween(curve: Curves.easeInOut));
    return FadeTransition(
      opacity: opacity,
      child: ScaleTransition(
        alignment: anchor,
        scale: Tween(begin: .90, end: 1.0).animate(opacity),
        child: child,
      ),
    );
  }

  @override
  bool updateShouldNotify(BarModeMotion oldWidget) =>
      oldWidget.progress != progress;
}

/// 页面、工具行和弹框共用的前景布局。两侧操作按自身需要占宽。
class BarToolbar extends StatelessWidget {
  const BarToolbar({
    super.key,
    this.padding = EdgeInsets.zero,
    required this.leading,
    required this.middle,
    required this.trailing,
    required this.middleSpacing,
    this.centerMiddle = true,
  });

  final EdgeInsetsGeometry padding;
  final Widget? leading;
  final Widget? middle;
  final Widget? trailing;
  final double middleSpacing;
  final bool centerMiddle;

  @override
  Widget build(BuildContext context) {
    final middle = this.middle == null
        ? null
        : BarModeMotion.of(context)?.title(this.middle!) ?? this.middle;
    // 搜索框、栏目切换等从起始侧排布的内容使用所有剩余宽度。
    if (!centerMiddle) {
      return Padding(
        padding: padding,
        child: NavigationToolbar(
          leading: leading,
          middle: middle,
          trailing: trailing,
          centerMiddle: false,
          middleSpacing: middleSpacing,
        ),
      );
    }

    final direction = Directionality.of(context);
    final insets = padding.resolve(direction);
    return Padding(
      padding: insets,
      child: CustomMultiChildLayout(
        delegate: _CenteredBarLayout(
          rtl: direction == TextDirection.rtl,
          spacing: middleSpacing,
          centerOffset: (insets.right - insets.left) / 2,
        ),
        children: [
          if (leading != null) LayoutId(id: _Slot.leading, child: leading!),
          if (middle != null) LayoutId(id: _Slot.middle, child: middle),
          if (trailing != null) LayoutId(id: _Slot.trailing, child: trailing!),
        ],
      ),
    );
  }
}

enum _Slot { leading, middle, trailing }

class _CenteredBarLayout extends MultiChildLayoutDelegate {
  _CenteredBarLayout({
    required this.rtl,
    required this.spacing,
    required this.centerOffset,
  });

  final bool rtl;
  final double spacing;
  final double centerOffset;

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size);
    double placeAction(_Slot slot) {
      if (!hasChild(slot)) return spacing;
      final leading = slot == _Slot.leading;
      final bounds = layoutChild(
        slot,
        leading ? loose.tighten(height: size.height) : loose,
      );
      final x = leading == rtl ? size.width - bounds.width : 0.0;
      positionChild(slot, Offset(x, (size.height - bounds.height) / 2));
      return bounds.width + spacing;
    }

    final start = placeAction(_Slot.leading);
    final end = placeAction(_Slot.trailing);
    if (!hasChild(_Slot.middle)) return;

    // 布局原点在内边距以内，标题中心仍以整栏为准。
    final center = size.width / 2 + centerOffset;
    final left = rtl ? end : start;
    final right = rtl ? start : end;
    // 给标题两组操作之间的全部净宽。以整栏中心为首选位置，
    // 只有碰到操作区时才向空的一侧挪动，余宽仍不足时由标题自行省略。
    final available = math.max(0.0, size.width - left - right);
    final title = layoutChild(
      _Slot.middle,
      loose.copyWith(maxWidth: available),
    );
    final x = (center - title.width / 2)
        .clamp(left, left + math.max(0.0, available - title.width))
        .toDouble();
    positionChild(_Slot.middle, Offset(x, (size.height - title.height) / 2));
  }

  @override
  bool shouldRelayout(_CenteredBarLayout oldDelegate) =>
      rtl != oldDelegate.rtl ||
      spacing != oldDelegate.spacing ||
      centerOffset != oldDelegate.centerOffset;
}
