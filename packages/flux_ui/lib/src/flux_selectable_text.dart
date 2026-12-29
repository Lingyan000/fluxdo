import 'package:flutter/widgets.dart';

import 'flux_text_field.dart';

/// 只读文本沿用输入控件的选区、复制和键盘操作。更新富文本时尽量保留原有选区。
class FluxSelectableText extends StatefulWidget {
  const FluxSelectableText(
    String this.data, {
    super.key,
    this.style,
    this.maxLines,
    this.onSelectionChanged,
  }) : textSpan = null;
  const FluxSelectableText.rich(
    TextSpan this.textSpan, {
    super.key,
    this.style,
    this.maxLines,
    this.onSelectionChanged,
  }) : data = null;
  final String? data;
  final TextSpan? textSpan;
  final TextStyle? style;
  final int? maxLines;
  final SelectionChangedCallback? onSelectionChanged;

  @override
  State<FluxSelectableText> createState() => _SelectableTextState();
}

class _SelectableTextState extends State<FluxSelectableText> {
  TextSpan get span => widget.textSpan ?? TextSpan(text: widget.data);
  late final _SpanController _controller = _SpanController(span);
  // 只读段落可以主动选中，但不应插入表单的 Tab 顺序。
  late final _focus = FocusNode(skipTraversal: true)..addListener(_onFocus);

  void _onFocus() {
    if (!_focus.hasFocus &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        _controller.selection.isValid) {
      _controller.value = TextEditingValue(text: _controller.text);
    }
  }

  @override
  void didUpdateWidget(FluxSelectableText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data != oldWidget.data ||
        widget.textSpan != oldWidget.textSpan) {
      _controller.update(span);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    // 段落的基准行高取根文本样式。让行内字号和占位组件撑开所在行，
    // 同时让光标、选区端点和放大镜使用相同的度量。
    return FluxTextField(
      controller: _controller,
      focusNode: _focus,
      // 移动端触摸外部默认会保留输入焦点。只读段落要结束选择，
      // 手柄和菜单仍在文本点击区域内，区域外的点击继续交给原控件。
      onTapOutside: (_) => _focus.unfocus(),
      decoration: null,
      readOnly: true,
      showCursor: false,
      forceLine: false,
      selectAllOnFocus: false,
      maxLines: widget.maxLines ?? defaults.maxLines,
      style: defaults.style
          .merge(widget.style ?? widget.textSpan?.style)
          .copyWith(inherit: false),
      strutStyle: const StrutStyle(),
      textAlign: defaults.textAlign ?? TextAlign.start,
      textWidthBasis: defaults.textWidthBasis,
      textHeightBehavior: defaults.textHeightBehavior,
      onSelectionChanged: widget.onSelectionChanged,
    );
  }
}

class _SpanController extends TextEditingController {
  _SpanController(this.span)
    : super(text: span.toPlainText(includeSemanticsLabels: false));
  TextSpan span;

  void update(TextSpan next) {
    span = next;
    final plain = span.toPlainText(includeSemanticsLabels: false);
    if (plain == text) {
      notifyListeners();
    } else {
      value = TextEditingValue(
        text: plain,
        selection: selection.end <= plain.length
            ? selection
            : const TextSelection.collapsed(offset: -1),
      );
    }
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) => TextSpan(style: style, children: [span]);
}
