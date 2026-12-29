import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 页面决定大小标题的交接时机，顶栏标题共用上移、对焦和退场动效。
class CompactTitleController extends AnimationController {
  CompactTitleController({required super.vsync, bool visible = false})
    : super(value: visible ? 1 : 0);

  // 临界阻尼，进入响应 300ms，反向退出 150ms。刚度为 (2π / 响应秒数)²。
  static const _show = FluxSpring(dampingRatio: 1, stiffness: 438.65);
  static const _hide = FluxSpring(dampingRatio: 1, stiffness: 1754.6);

  void setVisible(bool visible, {required bool reduced}) {
    final target = visible ? 1.0 : 0.0;
    if (reduced) {
      value = target;
    } else {
      (visible ? _show : _hide).animateTo(this, target);
    }
  }

  static bool blurEnabledOf(BuildContext context) =>
      (FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur) ==
      FluxBarBackground.blur;

  Widget transition(BuildContext context, Widget child) => BlurFadeTransition(
    animation: this,
    initialScale: 1,
    maxSigma: 4,
    blurEnabled: blurEnabledOf(context),
    tileMode: TileMode.decal,
    slideOffset: Offset(0, 20 / MediaQuery.devicePixelRatioOf(context)),
    child: child,
  );
}

/// 直接进入正文中段或从搜索恢复时，首帧即使用当前标题状态。
class CompactTitleTransition extends StatefulWidget {
  const CompactTitleTransition({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  State<CompactTitleTransition> createState() => _CompactTitleTransitionState();
}

class _CompactTitleTransitionState extends State<CompactTitleTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = CompactTitleController(
    vsync: this,
    visible: widget.visible,
  );

  @override
  void didUpdateWidget(CompactTitleTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      _controller.setVisible(
        widget.visible,
        reduced: isReducedMotionEnabled(context),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _controller.transition(context, widget.child);
}
