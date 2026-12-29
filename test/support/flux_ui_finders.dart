import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// 提示可能已由按钮朗读，按实际气泡查找以覆盖去重场景。
Finder findFluxTooltip(Pattern message) => find.byWidgetPredicate(
  (widget) =>
      widget is FluxTooltip &&
      (message is String
          ? widget.message == message
          : message.allMatches(widget.message).isNotEmpty),
  description: 'FluxTooltip($message)',
);

/// 只检查按钮自身绘制的底色和轮廓，排除前景状态层及外部触控留白。
Finder findFluxButtonFace(Finder button) => find.descendant(
  of: button,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is DecoratedBox &&
        widget.position == DecorationPosition.background &&
        widget.decoration is ShapeDecoration,
  ),
);

/// 可选择的静态文本也复用底层输入框，只匹配能接受新内容的编辑区。
Finder findFluxEditableField() => find.byWidgetPredicate(
  (widget) =>
      widget is FluxTextField && !widget.readOnly && widget.enabled != false,
  description: '可编辑的 FluxTextField',
);
