import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';
import 'flux_bar_surface.dart';
import 'flux_edge_border.dart';
import 'flux_input_decoration.dart';
import 'flux_input_shell.dart';
import 'flux_motion.dart';
import 'flux_text_field.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 清空入口只在有文字时参与命中和读屏，收回时保留输入框的焦点与高度。
class FluxSearchClearAction extends StatelessWidget {
  const FluxSearchClearAction({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: visible ? 1 : 0),
    curve: FluxMotion.controlCurve,
    duration: isReducedMotionEnabled(context)
        ? Duration.zero
        : FluxMotion.controlDuration,
    child: child,
    builder: (context, t, button) {
      if (!visible && t == 0) return const SizedBox.shrink();
      return ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          child: IgnorePointer(
            ignoring: !visible,
            child: Opacity(opacity: t, child: button),
          ),
        ),
      );
    },
  );
}

/// 关键字搜索独立于页面导航，复用表单焦点、键盘动作和边框。
class FluxSearchBar extends StatelessWidget {
  static const double _iconInset = 16;
  static const double iconSize = 20;
  static const double iconCenter = _iconInset + iconSize / 2;

  const FluxSearchBar({
    super.key,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.hintText,
    this.leading,
    this.trailing = const [],
    this.constraints = const BoxConstraints(minHeight: 48),
    this.backgroundColor,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? hintText;
  final Widget? leading;
  final List<Widget> trailing;
  final BoxConstraints constraints;
  final Color? backgroundColor;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: constraints,
    child: FluxInputShell(
      surfaceBuilder: FluxSearchSurface.useFor(context)
          ? (_, child) => FluxSearchSurface(
              backgroundColor: backgroundColor,
              child: child,
            )
          : null,
      radius: 999,
      color: backgroundColor ?? FluxTheme.of(context).colors.panel,
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: Row(
        children: [
          Expanded(
            child: FluxTextField(
              controller: controller,
              focusNode: focusNode,
              autofocus: autofocus,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              decoration: FluxInputDecoration(
                hintText: hintText,
                // 放大镜和周围留白一起交给输入框处理点击与键盘唤起。
                prefixIcon: leading == null
                    ? null
                    : Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: _iconInset,
                          end: 12,
                        ),
                        child: IconTheme(
                          data: IconTheme.of(context),
                          child: leading!,
                        ),
                      ),
                prefixIconConstraints: const BoxConstraints(),
                contentPadding: const EdgeInsetsDirectional.fromSTEB(
                  16,
                  10,
                  0,
                  10,
                ),
              ).withoutBorder(),
            ),
          ),
          ...trailing,
        ],
      ),
    ),
  );
}

/// 搜索入口与输入态共用底色。触摸反馈不参与手势竞争，光标和选区由输入框管理。
class FluxSearchSurface extends StatefulWidget {
  const FluxSearchSurface({
    super.key,
    this.backgroundColor,
    this.borderRadius,
    required this.child,
  });

  static bool useFor(BuildContext context) =>
      FluxAdaptive.of(context).input == FluxInput.touchOnly &&
      !MediaQuery.highContrastOf(context);

  final Color? backgroundColor;

  /// 输入框展开成多行面板时，让按压底色和高光跟随同一轮廓。
  final BorderRadius? borderRadius;
  final Widget child;

  @override
  State<FluxSearchSurface> createState() => _FluxSearchSurfaceState();
}

class _FluxSearchSurfaceState extends State<FluxSearchSurface> {
  int? _pointer;

  void _release(PointerEvent event) {
    // 转屏或分屏可能在手指离开前替换原来的搜索框，抬手仍会沿命中路径送达。
    if (!mounted || event.pointer != _pointer) return;
    setState(() => _pointer = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final fill = widget.backgroundColor ?? theme.colors.panel;
    final radius = widget.borderRadius ?? theme.shapes.borderRadius(999);
    return Listener(
      onPointerDown: (event) => setState(() => _pointer = event.pointer),
      onPointerUp: _release,
      onPointerCancel: _release,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: FluxEdgeBorder.resolve(
            context,
            borderRadius: radius,
            surface: fill,
            intensity: FluxBarSurface.edgeProgressOf(context),
          ),
        ),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: _pointer == null ? 0 : .10),
          duration: isReducedMotionEnabled(context)
              ? Duration.zero
              : const Duration(milliseconds: 110),
          builder: (context, press, child) => DecoratedBox(
            decoration: ShapeDecoration(
              color: Color.alphaBlend(
                theme.colors.foreground.withValues(alpha: press),
                fill,
              ),
              shape: RoundedSuperellipseBorder(borderRadius: radius),
            ),
            child: child,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
