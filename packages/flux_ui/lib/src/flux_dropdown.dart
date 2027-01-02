import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, computeHitSlop, kLongPressTimeout;
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, RenderAbstractViewport, RenderMetaData;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_control_labels.dart';
import 'flux_emphasis.dart';
import 'flux_glyph.dart';
import 'flux_input_border.dart';
import 'flux_input_decoration.dart';
import 'flux_list_group.dart';
import 'flux_list_row.dart';
import 'flux_menu.dart';
import 'flux_popup_menu.dart' show FluxMenuPanel;
import 'flux_pressable.dart';
import 'flux_surface.dart';
import 'flux_swatch.dart';
import 'flux_input_tracker.dart';
import 'flux_theme.dart';
import 'flux_tooltip.dart';
import 'menu_anchor_gesture.dart';
import 'menu_selection.dart';
import 'motion.dart';
import 'route_interaction.dart';

/// [FluxDropdown] 与 [FluxDropdownFormField] 的单个选项描述。
class FluxDropdownItem<T> {
  const FluxDropdownItem({
    required this.value,
    required this.label,
    this.child,
    this.subtitle,
    this.leading,
    this.enabled = true,
  });

  final T value;

  /// 选项主文案，用于语义、展示及缺省触发器显示。
  final String label;

  /// 自定义选项主内容；为空时渲染 [label]。
  final Widget? child;

  /// 可选次要说明文案（仅在下拉浮层中展示）。
  final String? subtitle;

  /// 可选前置图标或徽标。
  final Widget? leading;

  /// 是否允许选择。
  final bool enabled;
}

/// 整行响应选择，菜单锚定在行尾的指示器。
/// 行控件负责按压与焦点反馈，禁用时点击回调为空。用 wrapValue 包住当前值，
/// 让它与指示器随菜单同步交接，标题和说明保持不动。
typedef FluxDropdownRowBuilder =
    Widget Function(
      BuildContext context,
      VoidCallback? onTap,
      FocusNode focusNode,
      Widget indicator,
      Widget Function(Widget) wrapValue,
    );

/// 宿主自行绘制触发器并处理短按，长按或纵向滑动可从同一位置展开并划选。
typedef FluxDropdownTriggerBuilder =
    Widget Function(
      BuildContext context,
      VoidCallback? open,
      FocusNode focusNode,
    );

/// 传入 [label] 时作为列表选择行，整行可点，菜单从当前值展开。
/// 设置等需要自定义布局的场景使用 [rowBuilder]，工具栏省略两者。
class FluxDropdown<T> extends StatefulWidget {
  const FluxDropdown({
    super.key,
    required this.items,
    this.value,
    this.onChanged,
    this.hint,
    this.label,
    this.errorText,
    this.isExpanded = false,
    this.isDense = false,
    this.compact = false,
    this.enabled = true,
    this.menuMaxHeight = FluxMenuStyle.dropdownMaxHeight,
    this.menuMinWidth,
    this.menuMaxWidth,
    this.selectedItemBuilder,
    this.rowBuilder,
    this.triggerBuilder,
    this.focusNode,
    this.tooltip,
    this.icon,
  }) : assert(triggerBuilder == null || (label == null && rowBuilder == null)),
       assert(label == null || rowBuilder == null),
       assert(errorText == null || label != null);

  final List<FluxDropdownItem<T>> items;
  final T? value;
  final ValueChanged<T?>? onChanged;

  /// 未选中值时的占位提示。
  final String? hint;

  /// 选择行的名称。与行尾值分开排版，不占用编辑框的焦点和输入状态。
  final String? label;
  final String? errorText;

  /// 独立入口是否撑满父容器并与菜单等宽。
  final bool isExpanded;

  /// 紧凑纵向内边距。
  final bool isDense;

  /// 轻量触发器外观（透明底，仅悬停/聚焦/展开时浮现底色，适合工具栏与筛选行）。
  final bool compact;

  final bool enabled;
  final double menuMaxHeight;
  final double? menuMinWidth;
  final double? menuMaxWidth;
  final Widget Function(BuildContext context, FluxDropdownItem<T> item)?
  selectedItemBuilder;

  /// 由宿主行显示标题和当前值。将传入的焦点节点与点击回调交给同一行，
  /// 把指示器放在行尾，菜单会向行内展开，宽度由选项决定。
  final FluxDropdownRowBuilder? rowBuilder;
  final FluxDropdownTriggerBuilder? triggerBuilder;
  final FocusNode? focusNode;
  final String? tooltip;

  /// 默认显示上下双箭头。自定义图标从 [IconTheme] 读取尺寸与颜色，展开时翻转。
  final Widget? icon;

  @override
  State<FluxDropdown<T>> createState() => _FluxDropdownState<T>();
}

class _FluxDropdownState<T> extends State<FluxDropdown<T>> {
  final GlobalKey _triggerKey = GlobalKey();
  FocusNode? _internalFocusNode;
  bool _isOpen = false;
  Animation<double>? _valueOpacity;
  bool _directTouch = false;
  bool _hovered = false;
  bool _focused = false;
  GlobalKey<_FluxDropdownMenuOverlayState<T>>? _heldMenu;
  Offset? _pressOrigin;
  PointerMoveEvent? _pendingMove;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  bool get _isInteractive =>
      widget.enabled && widget.onChanged != null && widget.items.isNotEmpty;

  bool get _rowMode => widget.label != null || widget.rowBuilder != null;

  FluxDropdownItem<T>? get _selectedItem {
    for (final item in widget.items) {
      if (item.value == widget.value) return item;
    }
    return null;
  }

  int get _selectedIndex {
    for (var i = 0; i < widget.items.length; i++) {
      if (widget.items[i].value == widget.value) return i;
    }
    return -1;
  }

  @override
  void initState() {
    super.initState();
    _effectiveFocusNode.addListener(_onFocusChanged);
    _focused = _effectiveFocusNode.hasFocus;
  }

  @override
  void didUpdateWidget(FluxDropdown<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _internalFocusNode)?.removeListener(
        _onFocusChanged,
      );
      _effectiveFocusNode.addListener(_onFocusChanged);
      _focused = _effectiveFocusNode.hasFocus;
    }
  }

  @override
  void dispose() {
    (widget.focusNode ?? _internalFocusNode)?.removeListener(_onFocusChanged);
    _internalFocusNode?.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final hasFocus = _effectiveFocusNode.hasFocus;
    if (hasFocus != _focused) {
      setState(() => _focused = hasFocus);
    }
  }

  Future<void> _openMenu({
    bool keyboard = false,
    PointerDownEvent? press,
  }) async {
    if (!_isInteractive || _isOpen) return;
    final triggerContext = _triggerKey.currentContext;
    if (triggerContext == null) return;
    final triggerBox = triggerContext.findRenderObject() as RenderBox?;
    final navigator = Navigator.of(context);
    final overlayBox =
        navigator.overlay?.context.findRenderObject() as RenderBox?;
    if (triggerBox == null || overlayBox == null || !triggerBox.hasSize) return;

    Rect readAnchor() => Rect.fromPoints(
      triggerBox.localToGlobal(Offset.zero, ancestor: overlayBox),
      triggerBox.localToGlobal(
        triggerBox.size.bottomRight(Offset.zero),
        ancestor: overlayBox,
      ),
    );
    var lastAnchor = readAnchor();
    var closing = false;

    // 键盘打开菜单时保留焦点历史，弹层关闭后回到原来的触发器。
    if (!_effectiveFocusNode.hasFocus) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    final selectedIndex = _selectedIndex;
    final directTouch = press != null
        ? _directInput(press.kind)
        : _directTouch && !keyboard;
    _directTouch = false;
    final matchWidth = !_rowMode && widget.isExpanded;
    final menuKey = widget.triggerBuilder == null
        ? null
        : GlobalKey<_FluxDropdownMenuOverlayState<T>>();
    if (press != null) {
      _heldMenu = menuKey;
      _pressOrigin = press.position;
      carryMenuPointer(navigator, press.pointer);
    }
    final route = _FluxDropdownRoute<T>(
      heldMenu: menuKey,
      items: widget.items,
      selectedValue: widget.value,
      selectedIndex: selectedIndex,
      // 当前值的位置决定选择菜单的展开起点，输入方式只影响反馈。
      // 独立等宽字段保留上下展开，避免遮住输入区域。
      alignSelection: !matchWidth && selectedIndex >= 0,
      readAnchor: () {
        // 回写可能改变当前值的宽度，离场仍沿原来的锚点收拢。
        if (!closing &&
            triggerBox.attached &&
            overlayBox.attached &&
            triggerBox.hasSize) {
          lastAnchor = readAnchor();
        }
        return lastAnchor;
      },
      matchTriggerWidth: matchWidth,
      rowMode: _rowMode,
      menuMaxHeight: widget.menuMaxHeight,
      menuMinWidth: widget.menuMinWidth,
      menuMaxWidth: widget.menuMaxWidth,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: FluxControlLabels.maybeOf(context)?.dismiss,
      reduced: isReducedMotionEnabled(context),
    );
    final popped = navigator.push<_DropdownResult<T>>(route);
    if (directTouch) _selectionFeedback(opening: true);
    CurvedAnimation? covered;
    if (route.alignSelection && _rowMode && !route.reduced) {
      // 面板从当前值中展开时，让原值先让位。沿用路由时钟，反向关闭也不叠字。
      covered = CurvedAnimation(
        parent: route.animation!,
        curve: const Interval(0, .15),
        reverseCurve: const Interval(0, .3, curve: Curves.easeIn),
      );
    }
    setState(() {
      _isOpen = true;
      if (covered != null) _valueOpacity = ReverseAnimation(covered);
    });
    final result = await popped;
    _pendingMove = null;
    _heldMenu = null;
    _pressOrigin = null;
    closing = true;
    // 选值在弹出路由返回时生效，入口的展开态则保留到面板真正离场。
    route.completed.whenComplete(() {
      covered?.dispose();
      if (mounted) {
        setState(() {
          _isOpen = false;
          _valueOpacity = null;
        });
      }
    });

    if (mounted &&
        result != null &&
        _isInteractive &&
        widget.items.any(
          (item) => item.enabled && item.value == result.value,
        )) {
      if (result.touch) _selectionFeedback(opening: false);
      widget.onChanged?.call(result.value);
    }
  }

  // 原地抬起或拖回起点只保留菜单，避免误提交手指下面的当前项。
  Offset? _dragPosition(PointerEvent? event) {
    final origin = _pressOrigin;
    if (event == null || origin == null) return null;
    final slop = computeHitSlop(
      event.kind,
      MediaQuery.maybeGestureSettingsOf(context),
    );
    return (event.position - origin).distance > slop ? event.position : null;
  }

  void _movePress(PointerMoveEvent event) {
    final menu = _heldMenu;
    if (menu == null) return;
    final overlay = menu.currentState;
    if (overlay != null) {
      overlay._dragTo(_dragPosition(event), touch: _directInput(event.kind));
      return;
    }
    // 触发菜单的那次移动早于首帧。合并同帧的移动，布局后更新指下选项。
    if (_pendingMove == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _heldMenu != menu) return;
        final move = _pendingMove;
        _pendingMove = null;
        if (move != null) {
          menu.currentState?._dragTo(
            _dragPosition(move),
            touch: _directInput(move.kind),
          );
        }
      });
    }
    _pendingMove = event;
  }

  void _endPress([PointerUpEvent? event]) {
    final menu = _heldMenu;
    final position = _dragPosition(event);
    _pendingMove = null;
    if (menu?.currentState != null) {
      menu!.currentState!._finishDrag(position);
    } else if (position != null && menu != null) {
      // 快速划过并松开也要使用真实的行框，不能凭行高猜测。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) menu.currentState?._finishDrag(position);
      });
    }
    _heldMenu = null;
    _pressOrigin = null;
  }

  // 每次操作独立判断输入来源，允许触屏打开后改用键鼠选择，反之亦然。
  void _selectionFeedback({required bool opening}) {
    if (kIsWeb || FluxMenuStyle.of(context).enableFeedback == false) return;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        if (opening) {
          HapticFeedback.heavyImpact();
        } else {
          HapticFeedback.successNotification();
        }
      case TargetPlatform.iOS:
        if (opening) {
          HapticFeedback.lightImpact();
        } else {
          HapticFeedback.selectionClick();
        }
      default:
        break;
    }
  }

  Widget _buildValueContent(
    BuildContext context,
    FluxDropdownItem<T>? selected,
  ) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final textStyle =
        (widget.compact
                ? theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  )
                : theme.textTheme.bodyLarge ?? theme.textTheme.bodyMedium)
            ?.copyWith(
              color: _isInteractive
                  ? cs.onSurface
                  : cs.onSurface.withValues(alpha: 0.38),
            );

    if (selected == null) {
      final placeholder = widget.hint;
      if (placeholder == null) return const SizedBox.shrink();
      return Text(
        placeholder,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textStyle?.copyWith(
          color: _isInteractive
              ? cs.onSurfaceVariant.withValues(alpha: 0.72)
              : cs.onSurface.withValues(alpha: 0.38),
          fontWeight: FontWeight.w400,
        ),
      );
    }

    if (widget.selectedItemBuilder != null) {
      return DefaultTextStyle.merge(
        style: textStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: widget.selectedItemBuilder!(context, selected),
      );
    }

    final Widget label = selected.child != null
        ? DefaultTextStyle.merge(
            style: textStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: selected.child!,
          )
        : Text(
            selected.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          );

    if (selected.leading == null) return label;
    return Row(
      mainAxisSize: widget.isExpanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        IconTheme.merge(
          data: IconThemeData(
            size: 18,
            fill: 1,
            color: _isInteractive
                ? cs.onSurfaceVariant
                : cs.onSurface.withValues(alpha: 0.38),
          ),
          child: selected.leading!,
        ),
        const SizedBox(width: 8),
        Flexible(child: label),
      ],
    );
  }

  Widget _buildChevron(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;
    final icon = IconTheme.merge(
      data: IconThemeData(
        size: widget.compact ? 18 : 20,
        color: !_isInteractive
            ? cs.onSurface.withValues(alpha: 0.38)
            : _isOpen
            ? context.emphasis.selected
            : cs.onSurfaceVariant,
      ),
      child: widget.icon ?? const FluxGlyph(FluxGlyphKind.unfold),
    );
    if (widget.icon == null) return icon;
    if (isReducedMotionEnabled(context)) {
      return Transform.rotate(angle: _isOpen ? math.pi : 0, child: icon);
    }
    return AnimatedRotation(
      turns: _isOpen ? 0.5 : 0.0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: icon,
    );
  }

  Widget _wrapValue(Widget value) {
    final opacity = _valueOpacity;
    if (opacity == null) return value;
    return FadeTransition(
      opacity: opacity,
      alwaysIncludeSemantics: true,
      child: value,
    );
  }

  Widget _buildSelectionRow(BuildContext context, String label) {
    final selected = _selectedItem;
    final value = selected?.label ?? widget.hint;
    final custom = widget.selectedItemBuilder;
    // 文案与指示器共同确定动画起点。大字或窄栏下，整个值可以移到标题下方。
    final trigger = Row(
      key: GlobalObjectKey(this),
      mainAxisSize: MainAxisSize.min,
      spacing: FluxSpacing.small,
      children: [
        ?selected?.leading,
        if (selected != null && custom != null)
          Flexible(child: custom(context, selected))
        else if (selected?.child case final child?)
          Flexible(child: child)
        else if (value != null)
          Flexible(child: Text(value)),
        _buildChevron(context),
      ],
    );
    return FluxListRow(
      title: Text(label),
      subtitle: widget.errorText == null
          ? null
          : Semantics(
              liveRegion: true,
              child: Text(
                widget.errorText!,
                style: TextStyle(
                  color: FluxTheme.of(context).colorScheme.error,
                ),
              ),
            ),
      enabled: _isInteractive,
      focusNode: _effectiveFocusNode,
      dense: widget.isDense,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: FluxSpacing.medium,
      ),
      onTap: _isInteractive ? _openMenu : null,
      // 锚点不随透明层的挂载而换父节点，避免首帧读取到未布局的行尾坐标。
      value: SizedBox(key: _triggerKey, child: _wrapValue(trigger)),
    );
  }

  Widget _buildStandaloneTrigger(
    BuildContext context,
    FluxDropdownItem<T>? selected,
  ) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final inputTheme = FluxInputTheme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bool isOutlineStyle =
        inputTheme.filled == false &&
        inputTheme.enabledBorder is! FluxUnderlineBorder &&
        inputTheme.enabledBorder != null &&
        inputTheme.enabledBorder != FluxInputBorder.none;
    final bool isUnderlineStyle =
        inputTheme.filled == false &&
        inputTheme.enabledBorder is FluxUnderlineBorder;

    final double radiusValue = widget.compact ? 10 : 12;
    final BorderRadius borderRadius = FluxTheme.of(
      context,
    ).shapes.borderRadius(radiusValue);

    Color fillColor;
    if (widget.compact) {
      if (_isOpen) {
        fillColor = cs.onSurface.withValues(alpha: isDark ? 0.12 : 0.08);
      } else if (_hovered && _isInteractive) {
        fillColor = cs.onSurface.withValues(alpha: isDark ? 0.08 : 0.05);
      } else {
        fillColor = FluxSwatches.transparent;
      }
    } else if (isOutlineStyle || isUnderlineStyle) {
      fillColor = _isOpen || (_hovered && _isInteractive)
          ? cs.onSurface.withValues(alpha: isDark ? 0.06 : 0.04)
          : FluxSwatches.transparent;
    } else {
      if (!_isInteractive) {
        fillColor = cs.onSurface.withValues(alpha: 0.03);
      } else if (_isOpen || _hovered) {
        fillColor = cs.onSurface.withValues(alpha: isDark ? 0.10 : 0.08);
      } else {
        fillColor = cs.onSurface.withValues(alpha: isDark ? 0.07 : 0.055);
      }
    }

    final focusOutline =
        (_isOpen || _focused) && FluxInputTracker.showFocusOf(context);
    BorderSide side;
    if (widget.compact) {
      side = focusOutline
          ? BorderSide(
              color: context.emphasis.selected.withValues(alpha: 0.5),
              width: 1.2,
            )
          : BorderSide.none;
    } else if (focusOutline) {
      side = BorderSide(color: context.emphasis.selected, width: 1.5);
    } else if (isOutlineStyle) {
      side = BorderSide(color: cs.outlineVariant);
    } else {
      side = BorderSide.none;
    }

    final fillShape = RoundedSuperellipseBorder(borderRadius: borderRadius);
    final borderShape = RoundedSuperellipseBorder(
      borderRadius: borderRadius,
      side: side,
    );

    final EdgeInsetsGeometry padding = widget.compact
        ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
        : widget.isDense
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
        : const EdgeInsets.symmetric(horizontal: 12, vertical: 10);

    final content = Row(
      mainAxisSize: widget.isExpanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (widget.isExpanded)
          Expanded(child: _buildValueContent(context, selected))
        else
          Flexible(child: _buildValueContent(context, selected)),
        SizedBox(width: widget.compact ? 4 : 8),
        _buildChevron(context),
      ],
    );

    // 边框必须画在 foregroundDecoration 而非 decoration：Container 会把
    // decoration.padding（即 BorderSide.width）累加进内边距，导致展开/聚焦时
    // 边框宽度从 0 变到 1.5 撑大触发器，进而引起自适应高度的 BottomSheet 抖动。
    final Decoration foregroundDecoration = isUnderlineStyle && !widget.compact
        ? BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: focusOutline ? context.emphasis.selected : cs.outline,
                width: focusOutline ? 1.5 : 1,
              ),
            ),
          )
        : ShapeDecoration(shape: borderShape);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      decoration: ShapeDecoration(color: fillColor, shape: fillShape),
      foregroundDecoration: foregroundDecoration,
      child: FluxSurface(
        kind: FluxSurfaceKind.clear,
        child: FluxPressable(
          onTap: _isInteractive ? _openMenu : null,
          shape: fillShape,
          canRequestFocus: false,
          child: Padding(padding: padding, child: content),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.rowBuilder;
    final triggerBuilder = widget.triggerBuilder;
    if (_rowMode || triggerBuilder != null) {
      final child = triggerBuilder != null
          ? RawGestureDetector(
              key: _triggerKey,
              excludeFromSemantics: true,
              gestures: {
                if (_isInteractive)
                  MenuAnchorRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        MenuAnchorRecognizer
                      >(
                        () => MenuAnchorRecognizer(debugOwner: this),
                        (recognizer) => recognizer
                          ..gestureSettings = MediaQuery.maybeGestureSettingsOf(
                            context,
                          )
                          ..delay = kLongPressTimeout
                          ..openOnDown = (() => !_isOpen)
                          ..openOnUp = false
                          ..openOnVerticalDrag = true
                          ..onOpen = ((down) => _openMenu(press: down))
                          ..onMove = _movePress
                          ..onUp = _endPress
                          ..onCancel = _endPress,
                      ),
              },
              child: Semantics(
                onLongPress: _isInteractive ? _openMenu : null,
                child: triggerBuilder(
                  context,
                  _isInteractive ? _openMenu : null,
                  _effectiveFocusNode,
                ),
              ),
            )
          : row == null
          ? _buildSelectionRow(context, widget.label!)
          : row(
              context,
              _isInteractive ? _openMenu : null,
              _effectiveFocusNode,
              SizedBox(
                key: _triggerKey,
                child: _wrapValue(_buildChevron(context)),
              ),
              _wrapValue,
            );
      return _trackInput(
        CallbackShortcuts(
          bindings: {
            if (_isInteractive) ...{
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _openMenu(keyboard: true),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _openMenu(keyboard: true),
            },
          },
          child: Semantics(expanded: _isOpen, child: child),
        ),
      );
    }
    final selected = _selectedItem;
    Widget trigger = KeyedSubtree(
      key: _triggerKey,
      child: _buildStandaloneTrigger(context, selected),
    );

    trigger = FocusableActionDetector(
      focusNode: _effectiveFocusNode,
      enabled: _isInteractive,
      onShowHoverHighlight: (hovered) {
        if (hovered != _hovered) setState(() => _hovered = hovered);
      },
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.arrowDown): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _openMenu(keyboard: true);
            return null;
          },
        ),
      },
      child: Semantics(
        button: true,
        enabled: _isInteractive,
        expanded: _isOpen,
        label: widget.hint,
        value: selected?.label,
        child: trigger,
      ),
    );

    if (widget.tooltip != null) {
      trigger = FluxTooltip(message: widget.tooltip!, child: trigger);
    }
    return _trackInput(trigger);
  }

  Widget _trackInput(Widget trigger) {
    return Listener(
      onPointerDown: (event) {
        _directTouch = _directInput(event.kind);
      },
      onPointerCancel: (_) => _directTouch = false,
      child: trigger,
    );
  }
}

/// 下拉框与表单校验、保存和重置联动。
class FluxDropdownFormField<T> extends FormField<T> {
  FluxDropdownFormField({
    super.key,
    required this.items,
    super.initialValue,
    this.onChanged,
    required this.label,
    this.hint,
    this.isDense = false,
    this.menuMaxHeight = FluxMenuStyle.dropdownMaxHeight,
    this.selectedItemBuilder,
    this.focusNode,
    super.onSaved,
    super.validator,
    super.forceErrorText,
    super.autovalidateMode,
    super.enabled = true,
    super.restorationId,
  }) : super(
         builder: (FormFieldState<T> field) {
           final error = field.errorText;
           return FluxListGroup(
             children: [
               FluxDropdown<T>(
                 label: label,
                 items: items,
                 value: field.value,
                 onChanged: enabled && onChanged != null
                     ? (T? value) {
                         field.didChange(value);
                         onChanged(value);
                       }
                     : null,
                 hint: hint,
                 isDense: isDense,
                 enabled: enabled,
                 menuMaxHeight: menuMaxHeight,
                 selectedItemBuilder: selectedItemBuilder,
                 focusNode: focusNode,
                 errorText: error,
               ),
             ],
           );
         },
       );

  final List<FluxDropdownItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final String label;
  final String? hint;
  final bool isDense;
  final double menuMaxHeight;
  final Widget Function(BuildContext context, FluxDropdownItem<T> item)?
  selectedItemBuilder;
  final FocusNode? focusNode;

  @override
  FormFieldState<T> createState() => _FluxDropdownFormFieldState<T>();
}

class _FluxDropdownFormFieldState<T> extends FormFieldState<T> {
  @override
  FluxDropdownFormField<T> get widget =>
      super.widget as FluxDropdownFormField<T>;

  @override
  void didUpdateWidget(FluxDropdownFormField<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue &&
        widget.initialValue != value) {
      setValue(widget.initialValue);
    }
  }
}

bool _directInput(PointerDeviceKind kind) => switch (kind) {
  PointerDeviceKind.touch ||
  PointerDeviceKind.stylus ||
  PointerDeviceKind.invertedStylus => true,
  _ => false,
};

/// 包装选中值，区分「选中 null 选项」与「取消关闭（返回 null）」。
class _DropdownResult<T> {
  const _DropdownResult(this.value, {this.touch = false});
  final T? value;
  final bool touch;
}

class _FluxDropdownRoute<T> extends PopupRoute<_DropdownResult<T>>
    with InterruptibleRoute<_DropdownResult<T>> {
  _FluxDropdownRoute({
    required this.heldMenu,
    required this.items,
    required this.selectedValue,
    required this.selectedIndex,
    required this.readAnchor,
    required this.matchTriggerWidth,
    required this.rowMode,
    required this.alignSelection,
    required this.menuMaxHeight,
    required this.menuMinWidth,
    required this.menuMaxWidth,
    required this.capturedThemes,
    required this.reduced,
    required this.barrierLabel,
  });

  final GlobalKey<_FluxDropdownMenuOverlayState<T>>? heldMenu;
  final List<FluxDropdownItem<T>> items;
  final T? selectedValue;
  final int selectedIndex;
  final Rect Function() readAnchor;
  final bool matchTriggerWidth;
  final bool rowMode;
  final bool alignSelection;
  final double menuMaxHeight;
  final double? menuMinWidth;
  final double? menuMaxWidth;
  final CapturedThemes capturedThemes;
  final bool reduced;

  @override
  final String? barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reduced ? Duration.zero : FluxMenuPanel.openDuration;

  @override
  Duration get reverseTransitionDuration => reduced
      ? Duration.zero
      : matchTriggerWidth
      ? FluxMenuPanel.closeDuration
      : FluxMenuPanel.dropdownCloseDuration;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final size = MediaQuery.sizeOf(context);
    final triggerRect = readAnchor();
    final alignment = size.width > 0 && size.height > 0
        ? Alignment(
            ((triggerRect.center.dx / size.width) * 2 - 1).clamp(-1.0, 1.0),
            ((triggerRect.center.dy / size.height) * 2 - 1).clamp(-1.0, 1.0),
          )
        : Alignment.center;
    return FluxPopupTransitions.wrapRoute(
      context,
      route: this,
      alignment: alignment,
      child: super.buildTransitions(
        context,
        animation,
        secondaryAnimation,
        child,
      ),
    );
  }

  @override
  Widget buildModalBarrier() {
    return RouteInputGate(
      route: this,
      child: _SwipeDismissDropdownBarrier(
        dismissible: barrierDismissible,
        semanticsLabel: barrierLabel,
        onDismiss: () {
          if (isCurrent) navigator?.pop();
        },
      ),
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final mediaQuery = MediaQuery.of(context);
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: capturedThemes.wrap(
        _FluxDropdownMenuOverlay<T>(
          key: heldMenu,
          items: items,
          selectedValue: selectedValue,
          selectedIndex: selectedIndex,
          readAnchor: readAnchor,
          matchTriggerWidth: matchTriggerWidth,
          rowMode: rowMode,
          alignSelection: alignSelection,
          menuMaxHeight: menuMaxHeight,
          menuMinWidth: menuMinWidth,
          menuMaxWidth: menuMaxWidth,
          screenPadding: mediaQuery.padding + mediaQuery.viewInsets,
          animation: animation,
          onSelected: (result) {
            if (isCurrent) navigator?.pop(result);
          },
          onCancel: () {
            if (isCurrent) navigator?.pop();
          },
        ),
      ),
    );
  }
}

/// 空白处点击或滑动即刻关闭下拉浮层。
class _SwipeDismissDropdownBarrier extends StatelessWidget {
  const _SwipeDismissDropdownBarrier({
    required this.dismissible,
    required this.semanticsLabel,
    required this.onDismiss,
  });

  final bool dismissible;
  final String? semanticsLabel;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    if (!dismissible) {
      return const ModalBarrier(
        dismissible: false,
        color: FluxSwatches.transparent,
      );
    }
    Offset? downPos;
    var dismissed = false;
    void dismiss() {
      if (dismissed) return;
      dismissed = true;
      onDismiss();
    }

    return Semantics(
      label: semanticsLabel,
      onTap: dismiss,
      child: Listener(
        // 遮罩在视觉上透明，但必须独占这次按下，避免同时操作下方的控件。
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => downPos = e.position,
        onPointerMove: (e) {
          if (downPos != null && (e.position - downPos!).distance > 8) {
            dismiss();
          }
        },
        onPointerUp: (_) => dismiss(),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _FluxDropdownMenuOverlay<T> extends StatefulWidget {
  const _FluxDropdownMenuOverlay({
    super.key,
    required this.items,
    required this.selectedValue,
    required this.selectedIndex,
    required this.readAnchor,
    required this.matchTriggerWidth,
    required this.rowMode,
    required this.alignSelection,
    required this.menuMaxHeight,
    required this.menuMinWidth,
    required this.menuMaxWidth,
    required this.screenPadding,
    required this.animation,
    required this.onSelected,
    required this.onCancel,
  });

  final List<FluxDropdownItem<T>> items;
  final T? selectedValue;
  final int selectedIndex;
  final Rect Function() readAnchor;
  final bool matchTriggerWidth;
  final bool rowMode;
  final bool alignSelection;
  final double menuMaxHeight;
  final double? menuMinWidth;
  final double? menuMaxWidth;
  final EdgeInsets screenPadding;
  final Animation<double> animation;
  final ValueChanged<_DropdownResult<T>> onSelected;
  final VoidCallback onCancel;

  @override
  State<_FluxDropdownMenuOverlay<T>> createState() =>
      _FluxDropdownMenuOverlayState<T>();
}

/// 只为已经挂载的选项定位，不为整份数据常驻创建焦点或全局键。
class _OptionKey extends GlobalObjectKey {
  const _OptionKey(super.value, this.index);
  final int index;

  @override
  bool operator ==(Object other) =>
      other is _OptionKey &&
      identical(value, other.value) &&
      index == other.index;

  @override
  int get hashCode => Object.hash(identityHashCode(value), index);
}

class _FluxDropdownMenuOverlayState<T>
    extends State<_FluxDropdownMenuOverlay<T>> {
  static const _menuGap = 6.0;
  static const _screenMargin = FluxMenuStyle.safeMargin;
  static const _centerKey = ValueKey('dropdown-center');

  final _scrollController = ScrollController();
  final _menuFocusNode = FocusNode();
  late final _hitKey = GlobalKey();
  late final _panelKey = GlobalKey();
  int? _draggedIndex;
  late int _highlightedIndex;
  bool _showFocus = false;
  bool _directTouch = false;
  late final bool _hasLeading = widget.items.any(
    (item) => item.leading != null,
  );
  late int _origin;
  final _heights = <int, double>{};

  // 短菜单只读取当前项及之前的真实高度。长列表以两段惰性列表的交界为锚点。
  double _selectedCenter(double height, double target, EdgeInsets padding) {
    final index = widget.selectedIndex;
    if (target * widget.items.length + padding.vertical > height) {
      return _listAnchor(index, height, target, padding) +
          (index == 0 ? padding.top : 0) +
          (_heights[index] ?? target) / 2;
    }
    var y = padding.top;
    for (var i = 0; i < index; i++) {
      y += _heights[i] ?? target;
    }
    return y + (_heights[index] ?? target) / 2;
  }

  double _listAnchor(
    int origin,
    double height,
    double target,
    EdgeInsets padding,
  ) {
    final before = origin == 0 ? 0.0 : origin * target + padding.top;
    final after =
        (widget.items.length - origin) * target +
        padding.bottom +
        (origin == 0 ? padding.top : 0);
    return ((height - target) / 2).clamp(
      math.max(0.0, height - after),
      math.min(height, before),
    );
  }

  @override
  void initState() {
    super.initState();
    final current = widget.selectedIndex;
    _highlightedIndex = current >= 0 && widget.items[current].enabled
        ? current
        : _nextEnabledIndex(current, 1);
    // 禁用的当前值仍是布局锚点，键盘候选项则跳过禁用项。
    _origin = widget.alignSelection ? current : math.max(0, _highlightedIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      _menuFocusNode.requestFocus();
      _reveal();
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _menuFocusNode.dispose();
    super.dispose();
  }

  int _nextEnabledIndex(int from, int delta) {
    final len = widget.items.length;
    if (len == 0) return -1;
    var index = from;
    for (var i = 0; i < len; i++) {
      index = (index + delta + len) % len;
      if (widget.items[index].enabled) return index;
    }
    return -1;
  }

  void _moveHighlight(int delta, {bool fromEdge = false}) {
    final from = fromEdge ? (delta > 0 ? -1 : 0) : _highlightedIndex;
    final next = _nextEnabledIndex(from, delta);
    if (next == -1 || next == _highlightedIndex) return;
    final far = _OptionKey(this, next).currentContext == null;
    if (far && _scrollController.hasClients) _scrollController.jumpTo(0);
    setState(() {
      _highlightedIndex = next;
      if (far) _origin = next;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && next == _highlightedIndex) _reveal();
    });
  }

  // 入口划选用面板最终的布局位置，避免展开动画缩放文字时命中相邻项。
  int? _optionAt(Offset? position) {
    if (position == null) return null;
    final box = _hitKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final hits = BoxHitTestResult();
    final panel = _panelKey.currentContext?.findRenderObject();
    if (panel is! RenderBox || !panel.attached || !panel.hasSize) return null;
    box.hitTest(hits, position: panel.globalToLocal(position));
    for (final hit in hits.path) {
      if (hit.target case RenderMetaData(metaData: final _OptionKey key)) {
        if (identical(key.value, this) && widget.items[key.index].enabled) {
          return key.index;
        }
      }
    }
    return null;
  }

  void _dragTo(Offset? position, {required bool touch}) {
    final index = _optionAt(position);
    if (index == _draggedIndex) return;
    setState(() => _draggedIndex = index);
    if (index != null &&
        touch &&
        !kIsWeb &&
        FluxMenuStyle.of(context).enableFeedback != false) {
      HapticFeedback.selectionClick();
    }
  }

  Widget _dragRegion(Widget child) {
    if (widget.key == null) return child;
    return RawGestureDetector(
      excludeFromSemantics: true,
      gestures: {
        MenuRowRecognizer:
            GestureRecognizerFactoryWithHandlers<MenuRowRecognizer>(
              () => MenuRowRecognizer(debugOwner: this),
              (r) => r
                ..onStart = ((event) => _optionAt(event.position) != null)
                ..onMove = ((position) =>
                    _dragTo(position, touch: _directTouch))
                ..onEnd = _finishDrag
                ..onCancel = () => _finishDrag(null),
            ),
      },
      child: child,
    );
  }

  void _finishDrag(Offset? position) {
    final index = _optionAt(position);
    if (_draggedIndex != null) setState(() => _draggedIndex = null);
    if (index != null) {
      widget.onSelected(_DropdownResult<T>(widget.items[index].value));
    }
  }

  void _reveal() {
    final target = _OptionKey(this, _highlightedIndex).currentContext;
    if (target == null || !_scrollController.hasClients) return;
    final box = target.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    // 长列表的零偏移在视口中间。按实际行框补足越界距离，兼顾反向列表和多行说明。
    final viewport = RenderAbstractViewport.of(box);
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (!top.isFinite) return;
    final position = _scrollController.position;
    final maxTop = math.max(0.0, position.viewportDimension - box.size.height);
    final delta = top - top.clamp(0.0, maxTop);
    if (delta == 0) return;
    final offset = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (offset != position.pixels) position.jumpTo(offset);
  }

  Widget _options({
    required bool showOutline,
    required double height,
    required double width,
    required double target,
    required EdgeInsets padding,
  }) {
    final count = widget.items.length;
    final short = target * count + padding.vertical <= height;
    Widget option(int index) {
      final item = widget.items[index];
      final focused = _showFocus && index == _highlightedIndex;
      void select({bool touch = false}) =>
          widget.onSelected(_DropdownResult<T>(item.value, touch: touch));
      final key = _OptionKey(this, index);
      final option = Semantics(
        key: key,
        container: true,
        button: true,
        focusable: item.enabled,
        focused: focused,
        onTap: item.enabled ? () => select() : null,
        selected: item.value == widget.selectedValue,
        enabled: item.enabled,
        inMutuallyExclusiveGroup: true,
        child: _FluxDropdownOptionTile<T>(
          item: item,
          hasLeading: _hasLeading,
          wrapText: widget.rowMode,
          selected: item.value == widget.selectedValue,
          focused: focused && showOutline,
          highlighted: index == _draggedIndex,
          onTap: item.enabled ? () => select(touch: _directTouch) : null,
        ),
      );
      final tile = widget.key == null
          ? option
          : MetaData(metaData: key, child: option);
      // 长列表已从当前项开始排版，只测这一行，保留副标题和大字的实际高度。
      if (widget.alignSelection &&
          (index == widget.selectedIndex ||
              (short && index < widget.selectedIndex))) {
        return MenuItemLayout(
          onLayout: (size) => _heights[index] = size.height,
          child: tile,
        );
      }
      return tile;
    }

    if (short) {
      // 能容纳的短菜单按内容收窄，大字和副标题撑高后仍可滚动。
      return IntrinsicWidth(
        child: SingleChildScrollView(
          controller: _scrollController,
          padding: padding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: List.generate(count, option),
          ),
        ),
      );
    }

    // 以当前选项为两段惰性列表的交界，不用猜测前面每个多行选项的高度。
    // 靠近首尾时按最小行高限制锚点，避免首屏露出无内容的空白。
    final anchor = _listAnchor(_origin, height, target, padding);

    Widget indexedOption(int index) => Padding(
      padding: EdgeInsets.fromLTRB(
        padding.left,
        index == 0 ? padding.top : 0,
        padding.right,
        index == count - 1 ? padding.bottom : 0,
      ),
      child: IndexedSemantics(index: index, child: option(index)),
    );
    return SizedBox(
      width: width,
      height: height,
      child: CustomScrollView(
        controller: _scrollController,
        center: _centerKey,
        anchor: anchor / height,
        semanticChildCount: count,
        slivers: [
          SliverList.builder(
            itemCount: _origin,
            addSemanticIndexes: false,
            itemBuilder: (_, i) => indexedOption(_origin - 1 - i),
          ),
          SliverList.builder(
            key: _centerKey,
            itemCount: count - _origin,
            addSemanticIndexes: false,
            itemBuilder: (_, i) => indexedOption(_origin + i),
          ),
        ],
      ),
    );
  }

  void _activateHighlighted() {
    if (_highlightedIndex >= 0 && _highlightedIndex < widget.items.length) {
      final item = widget.items[_highlightedIndex];
      if (item.enabled) widget.onSelected(_DropdownResult<T>(item.value));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final popupTheme = theme.popupMenuTheme;
    final padding =
        (popupTheme.menuPadding ??
                const EdgeInsets.symmetric(
                  vertical: FluxMenuStyle.verticalInset,
                ))
            .resolve(Directionality.of(context)) +
        const EdgeInsets.symmetric(horizontal: FluxMenuStyle.rowInset);

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenSize = constraints.biggest;
        final triggerRect = widget.readAnchor();
        final safeTop = widget.screenPadding.top + _screenMargin;
        final safeBottom =
            screenSize.height - widget.screenPadding.bottom - _screenMargin;
        final safeLeft = widget.screenPadding.left + _screenMargin;
        final safeRight =
            screenSize.width - widget.screenPadding.right - _screenMargin;
        final availWidth = math.max(0.0, safeRight - safeLeft);

        final spaceBelow = math.max(
          0.0,
          safeBottom - triggerRect.bottom - _menuGap,
        );
        final spaceAbove = math.max(0.0, triggerRect.top - safeTop - _menuGap);
        final target = theme.density.minTarget;
        final estimatedContentHeight =
            widget.items.length * target + padding.vertical;
        final desiredHeight = math.min(
          widget.menuMaxHeight,
          estimatedContentHeight,
        );
        final openUpward =
            spaceBelow < math.min(desiredHeight, 180.0) &&
            spaceAbove > spaceBelow;
        final maxHeight = math.min(
          safeBottom - safeTop,
          math.min(
            widget.menuMaxHeight,
            widget.alignSelection
                ? safeBottom - safeTop
                : math.max(80.0, openUpward ? spaceAbove : spaceBelow),
          ),
        );
        if (maxHeight <= 0 || availWidth <= 0) return const SizedBox.shrink();

        final double minW =
            widget.menuMinWidth ??
            (widget.matchTriggerWidth
                ? math.min(triggerRect.width, availWidth)
                : math.min(
                    math.max(triggerRect.width, FluxMenuStyle.minWidth),
                    availWidth,
                  ));
        final double preferredMaxW =
            widget.menuMaxWidth ??
            (widget.matchTriggerWidth
                ? math.min(math.max(triggerRect.width, minW), availWidth)
                : math.min(320.0, availWidth));
        final maxW = math.min(preferredMaxW, availWidth);
        final clampedMinW = math.min(minW, maxW);

        // 实际焦点留在菜单，只有可见的候选行承担焦点轮廓和读屏状态。
        final Widget menuList = Focus(
          canRequestFocus: false,
          includeSemantics: false,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
              _moveHighlight(1);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
              _moveHighlight(-1);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.home ||
                event.logicalKey == LogicalKeyboardKey.end) {
              _moveHighlight(
                event.logicalKey == LogicalKeyboardKey.home ? 1 : -1,
                fromEdge: true,
              );
              return KeyEventResult.handled;
            }
            if (event is KeyRepeatEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space) {
              _activateHighlighted();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              widget.onCancel();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: FocusableActionDetector(
            focusNode: _menuFocusNode,
            includeFocusSemantics: false,
            onShowFocusHighlight: (show) {
              if (mounted && _showFocus != show) {
                setState(() => _showFocus = show);
              }
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: clampedMinW,
                maxWidth: maxW,
                maxHeight: maxHeight,
              ),
              child: FluxMenuPanel(
                key: widget.key == null ? null : _panelKey,
                anchor: triggerRect,
                animation: widget.animation,
                overList: widget.rowMode,
                revealDirection: widget.matchTriggerWidth
                    ? (openUpward
                          ? VerticalDirection.up
                          : VerticalDirection.down)
                    : null,
                child: Listener(
                  key: widget.key == null ? null : _hitKey,
                  onPointerDown: (event) =>
                      _directTouch = _directInput(event.kind),
                  onPointerCancel: (_) => _directTouch = false,
                  child: _dragRegion(
                    _options(
                      showOutline:
                          _showFocus && FluxInputTracker.showFocusOf(context),
                      height: maxHeight,
                      width: maxW,
                      target: target,
                      padding: padding,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        return CustomSingleChildLayout(
          delegate: _DropdownPositionDelegate(
            triggerRect: triggerRect,
            selectionCenter: widget.alignSelection
                ? () => _selectedCenter(maxHeight, target, padding)
                : null,
            openUpward: openUpward,
            gap: _menuGap,
            safeLeft: safeLeft,
            safeRight: safeRight,
            safeTop: safeTop,
            safeBottom: safeBottom,
            alignRight:
                (Directionality.of(context) == TextDirection.rtl) !=
                widget.rowMode,
          ),
          child: menuList,
        );
      },
    );
  }
}

class _FluxDropdownOptionTile<T> extends StatelessWidget {
  const _FluxDropdownOptionTile({
    required this.item,
    required this.hasLeading,
    required this.wrapText,
    required this.selected,
    required this.focused,
    required this.highlighted,
    required this.onTap,
  });

  final FluxDropdownItem<T> item;
  final bool hasLeading;
  final bool wrapText;
  final bool selected;
  final bool focused;
  final bool highlighted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final enabled = item.enabled;
    final textColor = !enabled
        ? colors.disabled
        : selected
        ? colors.selectedForeground
        : colors.foreground;
    final labelStyle = FluxMenuStyle.label(theme, textColor);
    final shape = RoundedSuperellipseBorder(
      borderRadius: theme.shapes.borderRadius(FluxMenuStyle.rowRadius),
      side: focused
          ? BorderSide(color: colors.selectedForeground, width: 2)
          : BorderSide.none,
    );

    // 勾表示已提交的值，键盘候选项使用独立的焦点轮廓。
    return FluxSurface(
      kind: FluxSurfaceKind.clear,
      color: highlighted
          ? FluxStateLayer.resolve(context, const {WidgetState.pressed}).fill
          : focused
          ? colors.foreground.withValues(alpha: .08)
          : null,
      shape: shape,
      child: FluxPressable(
        onTap: onTap,
        excludeFromSemantics: true,
        canRequestFocus: false,
        shape: shape,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: theme.density.minTarget),
          child: Padding(
            padding: FluxMenuStyle.rowPadding,
            child: MenuSelectionLabel(
              checked: selected,
              enabled: enabled,
              child: Row(
                children: [
                  if (hasLeading) ...[
                    SizedBox(
                      width: 20,
                      child: item.leading == null
                          ? null
                          : Center(
                              heightFactor: 1,
                              child: IconTheme.merge(
                                data: IconThemeData(
                                  size: 20,
                                  fill: selected ? 1 : 0,
                                  color: enabled && !selected
                                      ? colors.secondary
                                      : textColor,
                                ),
                                child: item.leading!,
                              ),
                            ),
                    ),
                    const SizedBox(width: FluxSpacing.small),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (item.child != null)
                          DefaultTextStyle.merge(
                            style: labelStyle,
                            child: item.child!,
                          )
                        else
                          Text(
                            item.label,
                            style: labelStyle,
                            maxLines: wrapText ? null : 2,
                            overflow: wrapText
                                ? TextOverflow.clip
                                : TextOverflow.ellipsis,
                          ),
                        if (item.subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            item.subtitle!,
                            style: FluxMenuStyle.subtitle(
                              theme,
                              enabled ? colors.secondary : colors.disabled,
                            ),
                            maxLines: wrapText ? null : 2,
                            overflow: wrapText
                                ? TextOverflow.clip
                                : TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DropdownPositionDelegate extends SingleChildLayoutDelegate {
  const _DropdownPositionDelegate({
    required this.triggerRect,
    required this.openUpward,
    required this.selectionCenter,
    required this.gap,
    required this.safeLeft,
    required this.safeRight,
    required this.safeTop,
    required this.safeBottom,
    required this.alignRight,
  });

  final Rect triggerRect;
  final bool openUpward;
  final double Function()? selectionCenter;
  final double gap;
  final double safeLeft;
  final double safeRight;
  final double safeTop;
  final double safeBottom;
  final bool alignRight;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double preferredX = alignRight
        ? triggerRect.right - childSize.width
        : triggerRect.left;
    final double maxX = math.max(safeLeft, safeRight - childSize.width);
    final double x = preferredX.clamp(safeLeft, maxX);

    final double preferredY = selectionCenter != null
        ? triggerRect.center.dy - selectionCenter!()
        : openUpward
        ? triggerRect.top - gap - childSize.height
        : triggerRect.bottom + gap;
    final double maxY = math.max(safeTop, safeBottom - childSize.height);
    final double y = preferredY.clamp(safeTop, maxY);
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_DropdownPositionDelegate oldDelegate) =>
      triggerRect != oldDelegate.triggerRect ||
      alignRight != oldDelegate.alignRight ||
      openUpward != oldDelegate.openUpward ||
      selectionCenter != oldDelegate.selectionCenter ||
      safeLeft != oldDelegate.safeLeft ||
      safeRight != oldDelegate.safeRight ||
      safeTop != oldDelegate.safeTop ||
      safeBottom != oldDelegate.safeBottom;
}
