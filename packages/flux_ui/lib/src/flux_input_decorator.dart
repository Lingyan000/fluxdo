import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'flux_input_border.dart';
import 'flux_input_decoration.dart';
import 'flux_motion.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 表单和下拉框共用排版。焦点只改变边框与标签，编辑器不因输入状态而重建。
class FluxInputDecorator extends StatelessWidget {
  const FluxInputDecorator({
    super.key,
    required this.decoration,
    required this.child,
    this.isFocused = false,
    this.isHovering = false,
    this.isEmpty = false,
    this.expands = false,
    this.multiline = false,
    this.textAlign = TextAlign.start,
    this.textAlignVertical,
    this.style,
    this.counter,
  });

  final FluxInputDecoration decoration;
  final Widget child;
  final bool isFocused;
  final bool isHovering;

  final bool isEmpty;
  final bool expands;
  final bool multiline;
  final TextAlign textAlign;
  final TextAlignVertical? textAlignVertical;
  final TextStyle? style;
  final Widget? counter;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final d = decoration.applyDefaults(FluxInputTheme.of(context));
    final states = <WidgetState>{
      if (!d.enabled) WidgetState.disabled,
      if (isFocused) WidgetState.focused,
      if (isHovering) WidgetState.hovered,
      if (d.errorText != null) WidgetState.error,
    };
    final edge = d.resolveBorder(states, colors);
    final fill = d.filled == true
        ? WidgetStateProperty.resolveAs<Color?>(d.fillColor, states) ??
              colors.panelHighest
        : null;
    final bg = isHovering && d.enabled && d.hoverColor != null
        ? Color.alphaBlend(d.hoverColor!, fill ?? colors.surface)
        : fill;
    final labelText = d.labelText;
    final hasLabel = labelText != null && labelText.isNotEmpty;
    final behavior =
        d.floatingLabelBehavior == FluxLabelBehavior.inside &&
            (expands || multiline)
        ? FluxLabelBehavior.auto
        : d.floatingLabelBehavior;
    final inside = hasLabel && behavior == FluxLabelBehavior.inside;
    final floatLabel =
        hasLabel &&
        switch (behavior) {
          FluxLabelBehavior.always => true,
          FluxLabelBehavior.auto => isFocused || !isEmpty,
          FluxLabelBehavior.never => false,
          FluxLabelBehavior.inside =>
            !isEmpty || (isFocused && (d.hintText?.isNotEmpty ?? false)),
        };
    final inlineLabel = hasLabel && !floatLabel && isEmpty;
    final font = style ?? theme.text.rowTitle;
    final direction = Directionality.of(context);
    final dense = d.isDense == true;
    final fallbackPadding = EdgeInsets.symmetric(
      horizontal: edge.isOutline || d.filled == true ? 12 : 0,
      vertical: dense ? 8 : 12,
    );
    final pad = (d.contentPadding ?? fallbackPadding).resolve(direction);
    final double iconMin = dense ? 36 : theme.density.minTarget;
    final padStart = d.prefixIcon != null
        ? 0.0
        : direction == TextDirection.ltr
        ? pad.left
        : pad.right;
    final padEnd = d.suffixIcon != null
        ? 0.0
        : direction == TextDirection.ltr
        ? pad.right
        : pad.left;
    final supporting = d.errorText ?? d.helperText;
    final hasCounter = counter != null || (d.counterText?.isNotEmpty ?? false);
    final align = textAlignVertical?.y ?? (multiline ? -1.0 : 0.0);
    final iconTheme = IconThemeData(
      size: 22,
      color: !d.enabled
          ? colors.disabled
          : d.errorText != null
          ? colors.danger
          : isFocused
          ? colors.selectedForeground
          : colors.secondary,
    );
    Widget adornment(Widget icon, BoxConstraints? constraints) =>
        IconTheme.merge(
          data: iconTheme,
          child: ConstrainedBox(
            constraints:
                constraints ??
                BoxConstraints(minWidth: iconMin, minHeight: iconMin),
            child: Center(widthFactor: 1, heightFactor: 1, child: icon),
          ),
        );
    final showHint = isEmpty && !inlineLabel && d.hintText != null;
    // 框内标签沿用主题的静止文字色。聚焦由光标、描边提示，保留错误和禁用色。
    final labelStyle = WidgetStateProperty.resolveAs<TextStyle?>(
      d.floatingLabelStyle,
      inside
          ? (states.toSet()
              ..remove(WidgetState.focused)
              ..remove(WidgetState.hovered))
          : states,
    );
    final labelColor = !d.enabled
        ? colors.disabled
        : d.errorText != null
        ? colors.danger
        : isFocused && !inside
        ? colors.selectedForeground
        : colors.secondary;
    final input = Stack(
      alignment: AlignmentDirectional(-1, align),
      fit: expands ? StackFit.expand : StackFit.loose,
      children: [
        SizedBox(width: double.infinity, child: child),
        if (showHint)
          IgnorePointer(
            child: Text(
              d.hintText!,
              style: font.copyWith(color: colors.secondary).merge(d.hintStyle),
              textAlign: textAlign,
              maxLines: d.hintMaxLines ?? (multiline ? null : 1),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
    final fitLine = !multiline && !expands && !inside && pad.vertical > 0;
    final row = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: dense ? 0 : theme.density.minTarget,
      ),
      child: Row(
        crossAxisAlignment: d.alignLabelWithHint
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          if (d.prefixIcon != null)
            adornment(d.prefixIcon!, d.prefixIconConstraints),
          Expanded(
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                padStart,
                fitLine ? 0 : pad.top,
                d.suffixText == null ? padEnd : FluxSpacing.small,
                fitLine ? 0 : pad.bottom,
              ),
              child: inside
                  ? _InsideLabel(
                      text: labelText,
                      raised: floatLabel,
                      padding: pad,
                      style: font
                          .copyWith(
                            fontSize: 17,
                            height: 1.25,
                            fontWeight: FontWeight.w500,
                            color: labelColor,
                          )
                          .merge(labelStyle),
                      child: input,
                    )
                  : fitLine
                  ? _LinePadding(padding: pad, child: input)
                  : input,
            ),
          ),
          // 尾缀属于内容，末端留白应在计数或单位之后。
          if (d.suffixText case final suffix?)
            Padding(
              padding: EdgeInsetsDirectional.only(end: padEnd),
              child: Text(
                suffix,
                style: font
                    .copyWith(color: colors.secondary)
                    .merge(d.suffixStyle),
              ),
            ),
          if (d.suffixIcon != null)
            adornment(d.suffixIcon!, d.suffixIconConstraints),
        ],
      ),
    );
    final label = hasLabel && !inside
        ? IgnorePointer(
            child: Opacity(
              opacity: floatLabel || inlineLabel ? 1 : 0,
              child: Text(
                labelText,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
                style: font.copyWith(color: labelColor).merge(labelStyle),
              ),
            ),
          )
        : null;
    final gap = d.prefixIcon == null
        ? padStart
        : d.prefixIconConstraints?.minWidth ?? iconMin;
    Widget field(double t, Widget body) => _InputFrame(
      direction: direction,
      edge: edge,
      fill: bg,
      lift: t,
      align: d.alignLabelWithHint ? -1 : align,
      leading: gap,
      body: body,
      label: label,
    );
    final panel = label == null || isReducedMotionEnabled(context)
        ? field(floatLabel && !inside ? 1 : 0, row)
        : TweenAnimationBuilder<double>(
            duration: FluxMotion.controlDuration,
            curve: FluxMotion.controlCurve,
            tween: Tween(end: floatLabel ? 1.0 : 0.0),
            builder: (context, t, body) => field(t, body!),
            child: row,
          );
    if (supporting == null && !hasCounter) return panel;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(fit: expands ? FlexFit.tight : FlexFit.loose, child: panel),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 0),
          child: DefaultTextStyle(
            style: theme.text.detail.copyWith(
              color: d.errorText == null ? colors.secondary : colors.danger,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: supporting == null
                      ? const SizedBox.shrink()
                      : Semantics(
                          liveRegion: d.errorText != null,
                          child: Text(
                            supporting,
                            maxLines: d.errorText != null
                                ? d.errorMaxLines
                                : d.helperMaxLines,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                ),
                if (hasCounter) ...[
                  const SizedBox(width: 8),
                  counter ?? Text(d.counterText!),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 紧凑工具栏可能装不下主题的默认留白。先排版整行，再按原比例分配上下余量。
class _LinePadding extends SingleChildRenderObjectWidget {
  const _LinePadding({required this.padding, required super.child});

  final EdgeInsets padding;

  @override
  _RenderLinePadding createRenderObject(BuildContext context) =>
      _RenderLinePadding(padding);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLinePadding renderObject,
  ) {
    renderObject.padding = padding;
  }
}

class _RenderLinePadding extends RenderShiftedBox {
  _RenderLinePadding(this._padding) : super(null);

  EdgeInsets _padding;
  set padding(EdgeInsets value) {
    if (_padding == value) return;
    _padding = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      super.computeMinIntrinsicHeight(width) + _padding.vertical;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      super.computeMaxIntrinsicHeight(width) + _padding.vertical;

  Size _layout(BoxConstraints c, ChildLayouter measure) {
    final line = measure(child!, c.copyWith(minHeight: 0));
    return c.constrain(Size(line.width, line.height + _padding.vertical));
  }

  double _top(double space) => space * _padding.top / _padding.vertical;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, ChildLayoutHelper.dryLayoutChild);

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final inner = constraints.copyWith(minHeight: 0);
    final y = child!.getDryBaseline(inner, baseline);
    if (y == null) return null;
    return y +
        _top(
          getDryLayout(constraints).height - child!.getDryLayout(inner).height,
        );
  }

  @override
  void performLayout() {
    size = _layout(constraints, ChildLayoutHelper.layoutChild);
    (child!.parentData! as BoxParentData).offset = Offset(
      0,
      _top(size.height - child!.size.height),
    );
  }
}

/// 标签、正文共用前后缀之间的宽度。只移动文字，前后缀和外框不随输入跳动。
class _InsideLabel extends StatelessWidget {
  const _InsideLabel({
    required this.text,
    required this.raised,
    required this.padding,
    required this.style,
    required this.child,
  });

  final String text;
  final bool raised;
  final EdgeInsets padding;
  final TextStyle style;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shift = MediaQuery.textScalerOf(context).scale(8);
    // 放大字体时给上下两行同时留出空间，空值和有值共用相同高度。
    final room = shift + FluxSpacing.small;
    return Padding(
      padding: EdgeInsets.only(
        top: math.max(0, room - padding.top),
        bottom: math.max(0, room - padding.bottom),
      ),
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [
          IgnorePointer(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: raised ? 1.0 : 0.0),
              curve: FluxMotion.controlCurve,
              duration: isReducedMotionEnabled(context)
                  ? Duration.zero
                  : FluxMotion.controlDuration,
              builder: (context, t, label) => Transform.translate(
                offset: Offset(0, -shift * t),
                child: Transform.scale(
                  alignment: AlignmentDirectional.topStart,
                  scale: lerpDouble(1, 10 / 17, t)!,
                  child: label,
                ),
              ),
              child: Text(
                text,
                style: style,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          Transform.translate(
            offset: Offset(0, raised ? shift : 0),
            child: child,
          ),
        ],
      ),
    );
  }
}

typedef _FrameStyle = ({
  TextDirection direction,
  FluxInputBorder edge,
  Color? fill,
  double lift,
  double align,
  double leading,
});

/// 用实际排版后的标签宽度留缺口。动画只更新绘制变换，避免额外测量段落。
class _InputFrame extends MultiChildRenderObjectWidget {
  _InputFrame({
    required TextDirection direction,
    required FluxInputBorder edge,
    required Color? fill,
    required double lift,
    required double align,
    required double leading,
    required Widget body,
    required Widget? label,
  }) : style = (
         direction: direction,
         edge: edge,
         fill: fill,
         lift: lift,
         align: align,
         leading: leading,
       ),
       super(children: [body, ?label]);

  final _FrameStyle style;
  @override
  _RenderFrame createRenderObject(BuildContext context) => _RenderFrame(style);
  @override
  void updateRenderObject(BuildContext context, _RenderFrame renderObject) {
    renderObject.style = style;
  }
}

class _Data extends ContainerBoxParentData<RenderBox> {}

class _RenderFrame extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _Data>,
        RenderBoxContainerDefaultsMixin<RenderBox, _Data> {
  _RenderFrame(this._style);
  _FrameStyle _style;
  set style(_FrameStyle value) {
    if (value == _style) return;
    if (value.leading != _style.leading ||
        value.edge.isOutline != _style.edge.isOutline) {
      markNeedsLayout();
    } else {
      markNeedsPaint();
      markNeedsSemanticsUpdate();
    }
    _style = value;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _Data) child.parentData = _Data();
  }

  RenderBox? get _label => childCount > 1 ? lastChild : null;
  double _extra(double labelHeight) =>
      _style.edge.isOutline ? labelHeight * .4 : labelHeight * .75;

  @override
  double computeMinIntrinsicHeight(double width) =>
      firstChild!.getMinIntrinsicHeight(width) +
      _extra(_label?.getMinIntrinsicHeight(width) ?? 0);
  @override
  double computeMaxIntrinsicHeight(double width) =>
      firstChild!.getMaxIntrinsicHeight(width) +
      _extra(_label?.getMaxIntrinsicHeight(width) ?? 0);
  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    firstChild!.getMinIntrinsicWidth(height),
    _label?.getMinIntrinsicWidth(height) ?? 0,
  );
  @override
  double computeMaxIntrinsicWidth(double height) => math.max(
    firstChild!.getMaxIntrinsicWidth(height),
    _label?.getMaxIntrinsicWidth(height) ?? 0,
  );

  Size _layout(BoxConstraints c, ChildLayouter measure) {
    final label = _label;
    final labelSize = label == null
        ? Size.zero
        : measure(
            label,
            BoxConstraints(
              maxWidth: math.max(0, c.maxWidth - _style.leading - 12),
            ),
          );
    final top = _extra(labelSize.height);
    final body = measure(firstChild!, c.deflate(EdgeInsets.only(top: top)));
    return c.constrain(Size(body.width, body.height + top));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, ChildLayoutHelper.dryLayoutChild);

  @override
  void performLayout() {
    size = _layout(constraints, ChildLayoutHelper.layoutChild);
    (firstChild!.parentData! as _Data).offset = Offset(
      0,
      _extra(_label?.size.height ?? 0),
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  Matrix4 _labelMatrix(RenderBox label) {
    final y = (firstChild!.parentData! as _Data).offset.dy;
    final t = _style.lift;
    final scale = 1 - .25 * t;
    final start = lerpDouble(
      _style.leading,
      _style.edge.isOutline ? 14 : 0,
      t,
    )!;
    final dx = _style.direction == TextDirection.ltr
        ? start
        : size.width - start - label.size.width * scale;
    final dy = lerpDouble(
      y + (size.height - y - label.size.height) * (_style.align + 1) / 2,
      0,
      t,
    )!;
    return Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (child == _label) {
      transform.multiply(_labelMatrix(child));
    } else {
      super.applyPaintTransform(child, transform);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final body = firstChild!;
    final label = _label;
    final top = (body.parentData! as _Data).offset.dy;
    final rect = Rect.fromLTWH(
      offset.dx,
      offset.dy + top,
      size.width,
      size.height - top,
    );
    final edge = _style.edge;
    if (_style.fill case final fill?) {
      context.canvas.drawPath(
        edge.getOuterPath(rect, textDirection: _style.direction),
        Paint()..color = fill,
      );
    }
    edge.paint(
      context.canvas,
      rect,
      textDirection: _style.direction,
      gapStart: _style.direction == TextDirection.ltr
          ? rect.left + 14
          : rect.right - 14,
      gapExtent: (label?.size.width ?? 0) * .75,
      gapPercentage: _style.lift,
    );
    context.paintChild(body, rect.topLeft);
    if (label != null) {
      context.pushTransform(
        needsCompositing,
        offset,
        _labelMatrix(label),
        (ctx, p) => ctx.paintChild(label, p),
      );
    }
  }
}
