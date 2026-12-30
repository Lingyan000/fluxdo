import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_input_decoration.dart';
import 'flux_motion.dart';
import 'flux_text_field.dart';
import 'motion.dart';

/// 提交失败时聚焦首个错误项。等提示完成布局后再让整个输入框可见，
/// 避免只滚到光标、把下方的错误文字留在键盘或弹窗操作区后面。
void fluxFocusInvalidField(FocusNode node) {
  if (node.context?.mounted != true) {
    // 校验可能刚刚展开了折叠区，只等这一帧，不追踪已移除的字段。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (node.context?.mounted == true) _focusInvalidField(node);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    return;
  }
  _focusInvalidField(node);
}

void _focusInvalidField(FocusNode node) {
  if (!node.canRequestFocus) return;
  node.requestFocus();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final context = node.context;
    if (context == null || !context.mounted || !node.hasFocus) return;
    BuildContext target = context;
    context.visitAncestorElements((element) {
      if (element.widget is! FluxTextField) return true;
      target = element;
      return false;
    });
    target.findRenderObject()?.showOnScreen(
      duration: isReducedMotionEnabled(target)
          ? Duration.zero
          : FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
    );
  });
}

/// 表单拥有初始值。外部控制器的程序化编辑同步到校验，输入和重置各通知一次。
class FluxTextFormField extends FormField<String> {
  FluxTextFormField({
    super.key,
    this.controller,
    String? initialValue,
    this.onChanged,
    ValueChanged<String>? onFieldSubmitted,
    super.enabled,
    super.autovalidateMode,
    super.forceErrorText,
    super.validator,
    super.onSaved,
    FocusNode? focusNode,
    FluxInputDecoration? decoration = const FluxInputDecoration(),
    TextInputType? keyboardType,
    TextInputAction? textInputAction,
    TextStyle? style,
    bool autofocus = false,
    bool obscureText = false,
    bool autocorrect = true,
    bool enableSuggestions = true,
    int? maxLines = 1,
    int? minLines,
    int? maxLength,
    GestureTapCallback? onTap,
    FluxCounterBuilder? buildCounter,
  }) : assert(controller == null || initialValue == null),
       super(
         initialValue: controller?.text ?? initialValue ?? '',
         builder: (field) {
           final state = field as _FormInputState;
           return FluxTextField(
             controller: state.controller,
             enabled: enabled,
             decoration: decoration?.copyWith(errorText: field.errorText),
             onSubmitted: onFieldSubmitted,
             onChanged: onChanged,
             focusNode: focusNode,
             keyboardType: keyboardType,
             textInputAction: textInputAction,
             style: style,
             autofocus: autofocus,
             obscureText: obscureText,
             autocorrect: autocorrect,
             enableSuggestions: enableSuggestions,
             maxLines: maxLines,
             minLines: minLines,
             maxLength: maxLength,
             onTap: onTap,
             buildCounter: buildCounter,
           );
         },
       );

  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;

  @override
  FormFieldState<String> createState() => _FormInputState();
}

class _FormInputState extends FormFieldState<String> {
  TextEditingController? _local;
  FluxTextFormField get _field => widget as FluxTextFormField;
  TextEditingController get controller =>
      _field.controller ??
      (_local ??= TextEditingController(text: widget.initialValue));

  @override
  void initState() {
    super.initState();
    controller.addListener(_sync);
  }

  @override
  void didUpdateWidget(FluxTextFormField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == _field.controller) return;
    final old = oldWidget.controller ?? _local!;
    old.removeListener(_sync);
    if (_field.controller == null) {
      _local = TextEditingController.fromValue(old.value);
    } else {
      _local?.dispose();
      _local = null;
    }
    setValue(controller.text);
    controller.addListener(_sync);
  }

  void _sync() {
    if (controller.text != value) didChange(controller.text);
  }

  @override
  void didChange(String? value) {
    super.didChange(value);
    if (controller.text != (value ?? '')) controller.text = value ?? '';
  }

  @override
  void reset() {
    super.reset();
    controller.text = widget.initialValue ?? '';
    _field.onChanged?.call(controller.text);
  }

  @override
  void dispose() {
    controller.removeListener(_sync);
    _local?.dispose();
    super.dispose();
  }
}
