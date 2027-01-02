import 'dart:math' as math;
import 'dart:ui' show SemanticsRole, lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'flux_button_style.dart';
import 'flux_pressable.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';

/// 面板独立于对话框，可以只对上沿做圆角处理。
@immutable
class FluxSheetStyle extends FluxThemeExtension<FluxSheetStyle> {
  const FluxSheetStyle({
    this.shape,
    this.backgroundColor,
    this.modalBarrierColor,
    this.elevation,
    this.dragHandleColor,
    this.constraints,
  });
  final ShapeBorder? shape;
  final Color? backgroundColor;
  final Color? modalBarrierColor;
  final double? elevation;
  final Color? dragHandleColor;
  final BoxConstraints? constraints;

  @override
  FluxSheetStyle copyWith({
    ShapeBorder? shape,
    Color? backgroundColor,
    Color? modalBarrierColor,
    double? elevation,
    Color? dragHandleColor,
    BoxConstraints? constraints,
  }) => FluxSheetStyle(
    shape: shape ?? this.shape,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    modalBarrierColor: modalBarrierColor ?? this.modalBarrierColor,
    elevation: elevation ?? this.elevation,
    dragHandleColor: dragHandleColor ?? this.dragHandleColor,
    constraints: constraints ?? this.constraints,
  );

  @override
  FluxSheetStyle lerp(covariant FluxSheetStyle? other, double t) =>
      other == null
      ? this
      : FluxSheetStyle(
          shape: ShapeBorder.lerp(shape, other.shape, t),
          backgroundColor: Color.lerp(
            backgroundColor,
            other.backgroundColor,
            t,
          ),
          modalBarrierColor: Color.lerp(
            modalBarrierColor,
            other.modalBarrierColor,
            t,
          ),
          elevation: lerpDouble(elevation, other.elevation, t),
          constraints: BoxConstraints.lerp(constraints, other.constraints, t),
          dragHandleColor: Color.lerp(
            dragHandleColor,
            other.dragHandleColor,
            t,
          ),
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxSheetStyle &&
          shape == other.shape &&
          backgroundColor == other.backgroundColor &&
          modalBarrierColor == other.modalBarrierColor &&
          elevation == other.elevation &&
          dragHandleColor == other.dragHandleColor &&
          constraints == other.constraints;

  @override
  int get hashCode => Object.hash(
    shape,
    backgroundColor,
    modalBarrierColor,
    elevation,
    dragHandleColor,
    constraints,
  );
}

/// 遮罩只承担前后层次和焦点区分，透明度由弹层动画驱动。
extension FluxModalColors on FluxThemeData {
  Color get modalScrim => colorScheme.scrim.withValues(alpha: .32);
  Color get sheetBarrierColor =>
      bottomSheetTheme.modalBarrierColor ?? modalScrim;
  Color get dialogBarrierColor => dialogTheme.barrierColor ?? modalScrim;
}

extension FluxSheetStyleDefaults on FluxThemeData {
  FluxSheetStyle get bottomSheetTheme =>
      extension<FluxSheetStyle>() ?? const FluxSheetStyle();
}

@immutable
class FluxDialogStyle extends FluxThemeExtension<FluxDialogStyle> {
  const FluxDialogStyle({
    this.shape,
    this.backgroundColor,
    this.surfaceTintColor,
    this.elevation,
    this.barrierColor,
  });

  final ShapeBorder? shape;
  final Color? backgroundColor;
  final Color? surfaceTintColor;
  final Color? barrierColor;
  final double? elevation;

  @override
  FluxDialogStyle copyWith({
    ShapeBorder? shape,
    Color? backgroundColor,
    Color? surfaceTintColor,
    Color? barrierColor,
    double? elevation,
  }) => FluxDialogStyle(
    shape: shape ?? this.shape,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    surfaceTintColor: surfaceTintColor ?? this.surfaceTintColor,
    barrierColor: barrierColor ?? this.barrierColor,
    elevation: elevation ?? this.elevation,
  );

  @override
  FluxDialogStyle lerp(covariant FluxDialogStyle? other, double t) =>
      other == null
      ? this
      : FluxDialogStyle(
          shape: ShapeBorder.lerp(shape, other.shape, t),
          backgroundColor: Color.lerp(
            backgroundColor,
            other.backgroundColor,
            t,
          ),
          surfaceTintColor: Color.lerp(
            surfaceTintColor,
            other.surfaceTintColor,
            t,
          ),
          barrierColor: Color.lerp(barrierColor, other.barrierColor, t),
          elevation: lerpDouble(elevation, other.elevation, t),
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxDialogStyle &&
          shape == other.shape &&
          backgroundColor == other.backgroundColor &&
          surfaceTintColor == other.surfaceTintColor &&
          barrierColor == other.barrierColor &&
          elevation == other.elevation;

  @override
  int get hashCode => Object.hash(
    shape,
    backgroundColor,
    surfaceTintColor,
    barrierColor,
    elevation,
  );
}

extension FluxDialogDefaults on FluxThemeData {
  FluxDialogStyle get dialogTheme =>
      extension<FluxDialogStyle>() ?? const FluxDialogStyle();
}

/// 软键盘避让仅在弹窗外层发生一次。自定义面板可以按内容选择宽度。
class FluxDialog extends StatelessWidget {
  const FluxDialog({
    super.key,
    required this.child,
    this.insetPadding,
    this.shape,
    this.clipBehavior = Clip.none,
    this.alignment = Alignment.center,
    this.backgroundColor,
    this.elevation,
    this.constraints = const BoxConstraints(minWidth: 280),
    this.role = SemanticsRole.dialog,
  });

  final Widget child;
  final EdgeInsets? insetPadding;
  final ShapeBorder? shape;
  final Clip clipBehavior;
  final AlignmentGeometry alignment;
  final Color? backgroundColor;
  final double? elevation;
  final BoxConstraints constraints;
  final SemanticsRole role;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.dialogTheme;
    // 系统逐帧更新键盘高度。直接用当帧可用空间排版，避免键盘先盖住操作区。
    return Padding(
      padding:
          (insetPadding ?? const EdgeInsets.all(24)) +
          MediaQuery.viewInsetsOf(context),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        removeTop: true,
        removeRight: true,
        removeLeft: true,
        child: Align(
          alignment: alignment,
          child: ConstrainedBox(
            constraints: constraints,
            child: Semantics(
              role: role,
              container: true,
              explicitChildNodes: true,
              child: FluxSurface(
                shape:
                    shape ??
                    style.shape ??
                    RoundedSuperellipseBorder(
                      borderRadius: theme.shapes.borderRadius(28),
                    ),
                elevation: elevation ?? style.elevation ?? 3,
                surfaceTintColor: style.surfaceTintColor,
                color:
                    backgroundColor ??
                    style.backgroundColor ??
                    theme.colors.panelHigh,
                clipBehavior: clipBehavior,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _dialogWidth = BoxConstraints(minWidth: 280, maxWidth: 420);

class _DialogTitle extends StatelessWidget {
  const _DialogTitle(this.child, {this.hasIcon = false});

  final Widget child;
  final bool hasIcon;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(24, hasIcon ? 12 : 24, 24, 0),
      child: Semantics(
        header: true,
        namesRoute: true,
        container: true,
        child: DefaultTextStyle(
          style: theme.text.title.copyWith(
            color: theme.colors.foreground,
            fontSize: 18,
            fontWeight: FontWeight.w500,
          ),
          textAlign: TextAlign.center,
          child: child,
        ),
      ),
    );
  }
}

/// 直接放在 [FluxAlertDialog.actions] 中，标记取消操作。
///
/// 横排时取消在起始侧，纵排时在底部。按钮本身的行为和语义由 [child] 提供。
class FluxDialogAction extends StatelessWidget {
  const FluxDialogAction.cancel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

class _DialogActions extends StatelessWidget {
  const _DialogActions(this.children, {this.padding});
  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  // 以纵排顺序挂载，换行只调整位置，保留原按钮的焦点和状态。
  List<Widget> get _stacked {
    if (children.length == 2) {
      return children.last is FluxDialogAction
          ? children
          : [children.last, children.first];
    }
    return [
      ...children.where((child) => child is! FluxDialogAction),
      ...children.whereType<FluxDialogAction>(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final inherited = FluxButtonTheme.maybeOf(context);
    final label = theme.text.label.copyWith(fontSize: 16);
    final base = FluxButtonStyle.fixed(
      minimumSize: const Size(64, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      textStyle: label.copyWith(fontWeight: FontWeight.w600),
    );
    final secondary = base.merge(
      FluxButtonStyle.fixed(
        backgroundColor: theme.colors.foreground.withValues(
          alpha: theme.brightness == Brightness.dark ? .09 : .065,
        ),
        foregroundColor: theme.colors.foreground,
        textStyle: label.copyWith(fontWeight: FontWeight.w500),
      ),
    );
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(24, 12, 24, 20),
      child: FluxButtonTheme(
        icon: inherited?.icon,
        filled: base.merge(inherited?.filled),
        plain: secondary.merge(inherited?.plain),
        tonal: secondary.merge(inherited?.tonal),
        outlined: base.merge(inherited?.outlined),
        child: _ActionLayout(children: _stacked),
      ),
    );
  }
}

class _ActionLayout extends MultiChildRenderObjectWidget {
  const _ActionLayout({required super.children});

  @override
  _RenderActionLayout createRenderObject(BuildContext context) =>
      _RenderActionLayout(Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderActionLayout renderObject,
  ) {
    renderObject.textDirection = Directionality.of(context);
  }
}

class _RenderActionLayout extends RenderFlex {
  _RenderActionLayout(TextDirection direction)
    : super(
        direction: Axis.vertical,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        textDirection: direction,
        spacing: 4,
      );

  // 只测两个按钮自身的实际宽度，包含图标、内边距和文字缩放。
  Size? _pairSlot(BoxConstraints limits, ChildLayouter measure) {
    if (childCount != 2 || !limits.hasBoundedWidth) return null;
    final width = (limits.maxWidth - 12) / 2;
    if (width <= 0) return null;
    final loose = BoxConstraints(maxWidth: limits.maxWidth);
    final primary = measure(firstChild!, loose);
    if (primary.width > width) return null;
    final secondary = measure(lastChild!, loose);
    if (secondary.width > width) return null;
    return Size(width, math.max(primary.height, secondary.height));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final slot = _pairSlot(constraints, ChildLayoutHelper.dryLayoutChild);
    return slot == null
        ? super.computeDryLayout(constraints)
        : constraints.constrain(Size(constraints.maxWidth, slot.height));
  }

  @override
  void performLayout() {
    final slot = _pairSlot(constraints, ChildLayoutHelper.layoutChild);
    if (slot == null) return super.performLayout();

    size = constraints.constrain(Size(constraints.maxWidth, slot.height));
    final tight = BoxConstraints.tight(slot);
    firstChild!.layout(tight, parentUsesSize: true);
    lastChild!.layout(tight, parentUsesSize: true);
    final right = Offset(size.width - slot.width, 0);
    final ltr = textDirection == TextDirection.ltr;
    (firstChild!.parentData! as FlexParentData).offset = ltr
        ? right
        : Offset.zero;
    (lastChild!.parentData! as FlexParentData).offset = ltr
        ? Offset.zero
        : right;
  }
}

/// 正文和操作可独立滚动。键盘压缩高度时为正文保留两行，至多占可用高度的一半。
class _DialogColumn extends StatelessWidget {
  const _DialogColumn({required this.children, this.actions});

  final List<Widget> children;
  final _DialogActions? actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, limits) {
      final reserve = math.min(
        limits.maxHeight / 2,
        FluxTheme.of(context).density.minTarget * 2,
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...children,
          if (actions != null)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: limits.maxHeight - reserve,
              ),
              child: SingleChildScrollView(primary: false, child: actions),
            ),
        ],
      );
    },
  );
}

/// 操作区在窄屏自动换行，大字号和软键盘压缩空间时正文可以单独滚动。
class FluxAlertDialog extends StatelessWidget {
  const FluxAlertDialog({
    super.key,
    this.icon,
    this.title,
    this.content,
    this.actions,
    this.scrollable = false,
    this.insetPadding,
    this.contentPadding,
    this.actionsPadding,
  });

  final Widget? icon;
  final Widget? title;
  final Widget? content;

  /// 两个操作默认按次、主传入；横排放不下时主操作在上。多个操作按顺序
  /// 纵排，使用 [FluxDialogAction.cancel] 将取消操作排到最后。
  final List<Widget>? actions;
  final bool scrollable;
  final EdgeInsets? insetPadding;
  final EdgeInsetsGeometry? contentPadding;
  final EdgeInsetsGeometry? actionsPadding;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final intro = <Widget>[
      if (icon != null)
        Padding(
          padding: const EdgeInsets.only(top: 24, left: 24, right: 24),
          child: IconTheme.merge(
            data: IconThemeData(color: colors.accentForeground, size: 24),
            child: Center(child: icon),
          ),
        ),
      if (title != null) _DialogTitle(title!, hasIcon: icon != null),
    ];
    final body = content == null
        ? null
        : Padding(
            padding:
                contentPadding ??
                EdgeInsets.fromLTRB(24, intro.isEmpty ? 24 : 12, 24, 0),
            child: DefaultTextStyle(
              style: theme.text.body.copyWith(
                color: colors.secondary,
                fontSize: content is Text ? 16 : null,
              ),
              textAlign: content is Text ? TextAlign.center : TextAlign.start,
              child: content!,
            ),
          );
    return FluxDialog(
      role: SemanticsRole.alertDialog,
      insetPadding: insetPadding,
      constraints: _dialogWidth,
      child: _DialogColumn(
        actions: actions?.isNotEmpty == true
            ? _DialogActions(actions!, padding: actionsPadding)
            : null,
        children: [
          if (scrollable || content is Text || content == null)
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [...intro, ?body],
                ),
              ),
            )
          else ...[
            ...intro,
            if (body != null) Flexible(child: body),
          ],
          if (actions?.isNotEmpty != true) const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// 选择型弹窗和确认弹窗的阅读顺序相同，选项数量超过视口时标题固定。
class FluxChoiceDialog extends StatelessWidget {
  const FluxChoiceDialog({super.key, this.title, this.action, this.children});
  final Widget? title;
  final List<Widget>? children;

  /// 关闭等独立操作不随选项滚动。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return FluxDialog(
      constraints: _dialogWidth,
      child: _DialogColumn(
        actions: action == null ? null : _DialogActions([action!]),
        children: [
          if (title != null) _DialogTitle(title!),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                top: 12,
                bottom: action == null ? 12 : 0,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children ?? const [],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class FluxDialogOption extends StatelessWidget {
  const FluxDialogOption({
    super.key,
    required this.child,
    required this.onPressed,
  });
  final Widget child;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FluxPressable(
    onTap: onPressed,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: FluxTheme.of(context).density.minTarget,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          heightFactor: 1,
          child: child,
        ),
      ),
    ),
  );
}
