part of 'flux_popup_menu.dart';

/// 让按钮与确认菜单共用一份前景。菜单接管绘制时保留按钮的布局与焦点。
class FluxConfirmationAnchor extends StatelessWidget {
  const FluxConfirmationAnchor({super.key, required this.builder});

  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) =>
      BarMenuAnchor.button(child: builder(context));
}

/// 仅用于可恢复的低风险操作。点击外部、滑动或返回均取消。
Future<bool> showFluxConfirmationMenu({
  required BuildContext context,
  required String title,
  required String confirmText,
  String? message,
  Widget? icon,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final overlay = navigator.overlay?.context.findRenderObject();
  final button = context.findRenderObject();
  if (overlay is! RenderBox || button is! RenderBarMenuAnchor || !button.hasSize) {
    return false;
  }
  button.prepareButtonFace();
  // 分栏或键盘改变窗口大小时重新定位。动作执行后入口可能先于菜单卸载。
  var last = Rect.zero;
  Rect readButton() {
    if (button.attached && button.hasSize && !button.size.isEmpty) {
      final rect = MatrixUtils.transformRect(
        button.getTransformTo(overlay),
        button.surfaceRect,
      );
      if (rect.isFinite && !rect.isEmpty) last = rect;
    }
    return last;
  }

  final anchor = readButton();
  if (anchor.isEmpty) return false;
  final theme = FluxTheme.of(context);
  // 按菜单字号的实际缩放预留空间，避免非线性字体缩放误用面板宽度。
  final fontSize = FluxMenuStyle.label(
    theme,
    theme.colors.foreground,
  ).fontSize!;
  final scale = MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
  final result = await _showFluxMenu<bool>(
    context: context,
    navigator: navigator,
    position: RelativeRect.fromRect(anchor, Offset.zero & overlay.size),
    animationAnchorRect: anchor,
    confirmationAnchor: readButton,
    barOrigin: button,
    requestFocus: true,
    semanticLabel: title,
    color: FluxMenuStyle.of(context).panelColor(theme, overList: true),
    popUpAnimationStyle: const AnimationStyle(
      duration: _MenuMorphMotion.confirmationOpen,
      reverseDuration: _MenuMorphMotion.confirmationClose,
    ),
    constraints: BoxConstraints.tightFor(width: (224 * scale).clamp(224, 270)),
    items: [
      _ConfirmationNote(title, message),
      _ConfirmationAction(label: confirmText, icon: icon),
    ],
  );
  return result == true;
}

/// 说明跟菜单一起滚动，不参与滑选或键盘焦点遍历。
class _ConfirmationNote extends FluxMenuEntry<Never> {
  const _ConfirmationNote(this.title, this.message);

  final String title;
  final String? message;

  @override
  bool represents(Object? value) => false;

  @override
  State<_ConfirmationNote> createState() => _ConfirmationNoteState();
}

class _ConfirmationNoteState extends State<_ConfirmationNote> {
  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 6),
      child: DefaultTextStyle(
        style: FluxMenuStyle.subtitle(theme, theme.colors.secondary),
        textAlign: TextAlign.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(child: Text(widget.title)),
            if (widget.message case final detail?) Text(detail),
          ],
        ),
      ),
    );
  }
}

class _ConfirmationAction extends FluxMenuItem<bool> {
  _ConfirmationAction({
    required String label,
    required Widget? icon,
  }) : super(
         value: true,
         child: Builder(
           builder: (context) {
             final ink = FluxTheme.of(context).colors.foreground;
             return Row(
               spacing: 12,
               children: [
                 if (icon != null)
                   IconTheme.merge(
                     data: IconThemeData(color: ink),
                     child: icon,
                   ),
                 Expanded(
                   child: Text(label, style: TextStyle(color: ink)),
                 ),
               ],
             );
           },
         ),
       );

  @override
  void activate(BuildContext context) {
    // 连点、键盘和滑选都经过这里。展开前和退场中均不接受确认。
    final route = ModalRoute.of(context);
    if (route != null &&
        route.isCurrent &&
        route.animation?.isCompleted == true) {
      super.activate(context);
    }
  }
}
