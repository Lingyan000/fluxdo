import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_input_decoration.dart';
import 'flux_text_field.dart';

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
