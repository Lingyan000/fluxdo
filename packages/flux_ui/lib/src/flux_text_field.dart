import 'dart:math' as math;

import 'package:flutter/gestures.dart' show TapDragDownDetails;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';
import 'flux_control_labels.dart';
import 'flux_input_decoration.dart';
import 'flux_input_decorator.dart';
import 'flux_menu.dart';
import 'flux_pressable.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';

part 'flux_selection.dart';

typedef FluxCounterBuilder =
    Widget? Function(
      BuildContext context, {
      required int currentLength,
      required bool isFocused,
      required int? maxLength,
    });

/// 文本、输入法组合区、撤销和粘贴交给 EditableText。外层只处理字段装饰与交互状态。
class FluxTextField extends StatefulWidget {
  const FluxTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.decoration = const FluxInputDecoration(),
    this.keyboardType,
    this.textInputAction,
    this.style,
    this.strutStyle,
    this.textHeightBehavior,
    this.textWidthBasis = TextWidthBasis.parent,
    this.textAlign = TextAlign.start,
    this.textAlignVertical,
    this.readOnly = false,
    this.showCursor,
    this.autofocus = false,
    this.obscuringCharacter = '•',
    this.obscureText = false,
    this.autocorrect = true,
    this.smartDashesType,
    this.smartQuotesType,
    this.enableSuggestions = true,
    this.enableIMEPersonalizedLearning = true,
    this.maxLines = 1,
    this.minLines,
    this.expands = false,
    this.maxLength,
    this.onChanged,
    this.onSubmitted,
    this.onEditingComplete,
    this.onSelectionChanged,
    this.inputFormatters,
    this.enabled,
    this.onTap,
    this.onTapOutside,
    this.canRequestFocus = true,
    this.scrollPhysics,
    this.autofillHints = const <String>[],
    this.undoController,
    this.contextMenuBuilder = FluxSelectionToolbar.forEditableText,
    this.contentInsertionConfiguration,
    this.buildCounter,
    this.forceLine = true,
    this.selectAllOnFocus,
  }) : assert(maxLength == null || maxLength > 0),
       assert(!expands || (minLines == null && maxLines == null)),
       assert(!obscureText || maxLines == 1);

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final FluxInputDecoration? decoration;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextHeightBehavior? textHeightBehavior;
  final TextWidthBasis textWidthBasis;
  final TextAlign textAlign;
  final TextAlignVertical? textAlignVertical;
  final bool readOnly;
  final bool? showCursor;
  final bool autofocus;
  final String obscuringCharacter;
  final bool obscureText;
  final bool autocorrect;
  final SmartDashesType? smartDashesType;
  final SmartQuotesType? smartQuotesType;
  final bool enableSuggestions;
  final bool enableIMEPersonalizedLearning;
  final int? maxLines;
  final int? minLines;
  final bool expands;
  final int? maxLength;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onEditingComplete;
  final SelectionChangedCallback? onSelectionChanged;
  final List<TextInputFormatter>? inputFormatters;
  final bool? enabled;
  final GestureTapCallback? onTap;
  final TapRegionCallback? onTapOutside;
  final bool canRequestFocus;
  final ScrollPhysics? scrollPhysics;
  final Iterable<String>? autofillHints;
  final UndoHistoryController? undoController;
  final EditableTextContextMenuBuilder? contextMenuBuilder;
  final ContentInsertionConfiguration? contentInsertionConfiguration;
  final FluxCounterBuilder? buildCounter;
  final bool forceLine;
  final bool? selectAllOnFocus;

  @override
  State<FluxTextField> createState() => _FieldState();
}

class _InputGestures extends TextSelectionGestureDetectorBuilder {
  _InputGestures(this.owner) : super(delegate: owner);
  final _FieldState owner;

  @override
  void onTapDown(TapDragDownDetails details) {
    super.onTapDown(details);
    // 从触摸切到鼠标时，点在原光标处也要收起手柄。
    if (!shouldShowSelectionHandles) owner._showHandles(false);
  }

  @override
  void onSecondaryTapDown(TapDownDetails details) {
    super.onSecondaryTapDown(details);
    // 右击已有选区时 Flutter 会沿用原选区，不一定触发 onSelectionChanged。
    if (!shouldShowSelectionHandles) owner._showHandles(false);
  }

  @override
  void onUserTap() => owner.widget.onTap?.call();
}

class _FieldState extends State<FluxTextField>
    implements TextSelectionGestureDetectorBuilderDelegate {
  @override
  final editableTextKey = GlobalKey<EditableTextState>();
  @override
  bool get forcePressEnabled => false;
  @override
  bool get selectionEnabled => !widget.obscureText || !widget.readOnly;
  late final _gestures = _InputGestures(this);
  TextEditingController? _localController;
  FocusNode? _localFocus;
  TextEditingController get _controller =>
      widget.controller ?? (_localController ??= TextEditingController());
  FocusNode get _focus => widget.focusNode ?? (_localFocus ??= FocusNode());
  bool get _enabled => widget.enabled ?? widget.decoration?.enabled ?? true;

  bool _isEmpty = true;
  int _length = 0;
  bool _hovering = false;
  bool _handles = false;

  @override
  void initState() {
    super.initState();
    _watchText();
    _watchFocus();
  }

  void _watchText() {
    _isEmpty = _controller.text.isEmpty;
    _length = widget.maxLength == null ? 0 : _controller.text.characters.length;
    _controller.addListener(_onText);
  }

  void _watchFocus() {
    _focus.canRequestFocus = _enabled && widget.canRequestFocus;
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(FluxTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      final old = oldWidget.controller ?? _localController!;
      old.removeListener(_onText);
      if (widget.controller == null) {
        _localController = TextEditingController.fromValue(old.value);
      } else {
        _localController?.dispose();
        _localController = null;
      }
      _watchText();
    } else if (widget.maxLength != oldWidget.maxLength) {
      _length = widget.maxLength == null
          ? 0
          : _controller.text.characters.length;
    }
    if (widget.focusNode != oldWidget.focusNode) {
      (oldWidget.focusNode ?? _localFocus!).removeListener(_onFocus);
      _localFocus?.dispose();
      _localFocus = null;
      _watchFocus();
    } else if (widget.enabled != oldWidget.enabled ||
        widget.canRequestFocus != oldWidget.canRequestFocus ||
        widget.decoration?.enabled != oldWidget.decoration?.enabled) {
      _focus.canRequestFocus = _enabled && widget.canRequestFocus;
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onText);
    _focus.removeListener(_onFocus);
    _localController?.dispose();
    _localFocus?.dispose();
    super.dispose();
  }

  void _onText() {
    final empty = _controller.text.isEmpty;
    final length = widget.maxLength == null
        ? 0
        : _controller.text.characters.length;
    if (empty == _isEmpty && length == _length) return;
    setState(() {
      _isEmpty = empty;
      _length = length;
    });
  }

  void _onFocus() {
    if (!_focus.hasFocus) _handles = false;
    setState(() {});
  }

  void _showHandles(bool visible) {
    if (_handles != visible) setState(() => _handles = visible);
  }

  void _onSelection(TextSelection selection, SelectionChangedCause? cause) {
    // 桌面聚焦时自动全选没有手势来源。保留已有触摸手柄，不凭空创建。
    final visible =
        _gestures.shouldShowSelectionHandles &&
        (cause != null ||
            _handles ||
            !FluxTheme.of(context).platform.isDesktopPlatform) &&
        cause != SelectionChangedCause.keyboard &&
        cause != SelectionChangedCause.stylusHandwriting &&
        (!widget.readOnly || !selection.isCollapsed) &&
        (!selection.isCollapsed ||
            !_isEmpty ||
            cause == SelectionChangedCause.longPress);
    _showHandles(visible);
    widget.onSelectionChanged?.call(selection, cause);
  }

  // EditableText 会在手柄回调变化时重建选区浮层。保持回调稳定，
  // 避免第一次长按获得焦点或父组件刷新时销毁正在拖动的放大镜。
  void _onSelectionHandleTapped() {
    if (_controller.selection.isCollapsed) {
      editableTextKey.currentState?.toggleToolbar(false);
    }
  }

  void _requestKeyboard() {
    if (!_controller.selection.isValid) {
      _controller.selection = TextSelection.collapsed(
        offset: _controller.text.length,
      );
    }
    editableTextKey.currentState?.requestKeyboard();
    widget.onTap?.call();
  }

  Widget? _counter(BuildContext context, FluxInputDecoration decoration) {
    final custom = widget.buildCounter;
    if (custom != null) {
      return custom(
        context,
        currentLength: _length,
        isFocused: _focus.hasFocus,
        maxLength: widget.maxLength,
      );
    }
    if (widget.maxLength == null || decoration.counterText != null) return null;
    return Text('$_length/${widget.maxLength}');
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final selection = DefaultSelectionStyle.of(context);
    final presentation = FluxSelectionTheme.maybeOf(context);
    final enabled = _enabled;
    final textStyle = theme.text.rowTitle.merge(widget.style);
    final style = enabled
        ? textStyle
        : textStyle.copyWith(color: theme.colors.disabled);
    final readOnly = widget.readOnly || !enabled;
    final apple =
        theme.platform == TargetPlatform.iOS ||
        theme.platform == TargetPlatform.macOS;
    final limit = widget.maxLength;
    final input = EditableText(
      key: editableTextKey,
      controller: _controller,
      focusNode: _focus,
      style: style,
      strutStyle: widget.strutStyle,
      textHeightBehavior: widget.textHeightBehavior,
      textWidthBasis: widget.textWidthBasis,
      readOnly: readOnly,
      showCursor: enabled ? widget.showCursor : false,
      cursorColor: selection.cursorColor ?? theme.colors.selected,
      backgroundCursorColor: theme.colors.disabled,
      selectionColor:
          selection.selectionColor ??
          theme.colors.selected.withValues(alpha: .34),
      cursorOpacityAnimates: apple,
      cursorRadius: apple ? const Radius.circular(1) : null,
      keyboardAppearance: theme.brightness,
      showSelectionHandles: _handles,
      selectionControls: enabled
          ? presentation?.handlesFor(theme.platform) ??
                FluxSelectionHandles.instance
          : null,
      magnifierConfiguration:
          presentation?.magnifierConfiguration ??
          TextMagnifierConfiguration.disabled,
      rendererIgnoresPointer: true,
      enableInteractiveSelection: enabled && selectionEnabled,
      autofocus: enabled && widget.autofocus,
      onSelectionChanged: _onSelection,
      onSelectionHandleTapped: _onSelectionHandleTapped,
      inputFormatters: limit == null
          ? widget.inputFormatters
          : [
              ...?widget.inputFormatters,
              LengthLimitingTextInputFormatter(limit),
            ],
      keyboardType: widget.keyboardType,
      textInputAction: widget.textInputAction,
      textAlign: widget.textAlign,
      obscuringCharacter: widget.obscuringCharacter,
      obscureText: widget.obscureText,
      autocorrect: widget.autocorrect,
      smartDashesType: widget.smartDashesType,
      smartQuotesType: widget.smartQuotesType,
      enableSuggestions: widget.enableSuggestions,
      enableIMEPersonalizedLearning: widget.enableIMEPersonalizedLearning,
      maxLines: widget.maxLines,
      minLines: widget.minLines,
      expands: widget.expands,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      onEditingComplete: widget.onEditingComplete,
      onTapOutside: widget.onTapOutside,
      scrollPhysics: widget.scrollPhysics,
      autofillHints: widget.autofillHints,
      undoController: widget.undoController,
      contextMenuBuilder: widget.contextMenuBuilder,
      contentInsertionConfiguration: widget.contentInsertionConfiguration,
      forceLine: widget.forceLine,
      selectAllOnFocus: widget.selectAllOnFocus,
    );
    final decoration = widget.decoration
        ?.applyDefaults(FluxInputTheme.of(context))
        .copyWith(enabled: enabled);
    final body = decoration == null
        ? input
        : FluxInputDecorator(
            decoration: decoration,
            isEmpty: _isEmpty,
            isFocused: _focus.hasFocus,
            isHovering: _hovering,
            expands: widget.expands,
            multiline: widget.maxLines != 1,
            textAlign: widget.textAlign,
            textAlignVertical: widget.textAlignVertical,
            style: style,
            counter: _counter(context, decoration),
            child: input,
          );
    return TextFieldTapRegion(
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.text : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Semantics(
          enabled: enabled,
          maxValueLength: limit,
          currentValueLength: limit == null ? null : _length,
          onTap: enabled && !readOnly ? _requestKeyboard : null,
          child: IgnorePointer(
            ignoring: !enabled,
            child: _gestures.buildGestureDetector(
              behavior: HitTestBehavior.translucent,
              child: body,
            ),
          ),
        ),
      ),
    );
  }
}
