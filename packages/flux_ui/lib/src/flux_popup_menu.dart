import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show ImageFilter, TileMode;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'bar_menu_anchor.dart';
import 'flux_bar_actions.dart';
import 'flux_button_style.dart';
import 'flux_control_labels.dart';
import 'flux_edge_border.dart';
import 'flux_emphasis.dart';
import 'flux_glyph.dart';
import 'flux_icon_button.dart';
import 'flux_menu.dart';
import 'flux_motion.dart';
import 'flux_palette.dart';
import 'flux_pressable.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_tooltip.dart';
import 'menu_anchor_gesture.dart';
import 'menu_selection.dart';
import 'motion.dart';
import 'route_interaction.dart';

part 'popup_menu_morph.dart';
part 'popup_menu_interaction.dart';
part 'popup_menu_confirmation.dart';

// 路由决定交互持续时间。弹簧的采样区间单独控制中心、尺寸和箭头的先后。
const _kMenuDuration = Duration(milliseconds: 240);
const _kMenuCloseDuration = Duration(milliseconds: 180);
const _kBarCloseDuration = Duration(milliseconds: 160);
const _kSubmenuDuration = Duration(milliseconds: 280);
const _kSubmenuCloseDuration = Duration(milliseconds: 160);
const _kMenuScreenPadding = FluxMenuStyle.safeMargin;
const _kMenuPadding = EdgeInsets.symmetric(
  vertical: FluxMenuStyle.verticalInset,
);
const _kMenuFadeIn = Interval(0, 50 / 240);
const _kMenuFadeOut = FlippedCurve(Interval(0, 1));

/// 自定义菜单外壳，保留子树中的按压反馈与焦点。
typedef FluxMenuSurfaceBuilder =
    Widget Function(BuildContext context, Widget child);

// 菜单顶部圆形快捷按钮配置。
class FluxMenuAction {
  const FluxMenuAction({
    required this.icon,
    this.onTap,
    this.tooltip,
    this.enabled = true,
    this.active = false,
    this.submenu,
  }) : assert(onTap != null || submenu != null, 'onTap 和 submenu 至少要提供一个');

  final Widget icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool enabled;
  final bool active;

  /// 提供时,点击按钮会从按钮位置长大一个子面板,子项被点击时调用其 onTap。
  final FluxMenuActionSubmenu? submenu;
}

class FluxMenuActionSubmenu {
  const FluxMenuActionSubmenu({
    required this.icon,
    required this.label,
    required this.children,
    this.iconColor,
    this.labelColor,
  });

  final Widget icon;
  final String label;
  final List<FluxMenuActionItem> children;
  final Color? iconColor;
  final Color? labelColor;
}

class FluxMenuActionItem {
  const FluxMenuActionItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.selected = false,
  });

  final Widget icon;
  final String label;
  final VoidCallback onTap;
  final String? subtitle;
  final bool selected;
}

// 顶部圆形快捷按钮条。
class _QuickActionsHeader extends StatelessWidget {
  const _QuickActionsHeader({required this.actions, required this.onAfterTap});

  static const insets = EdgeInsets.fromLTRB(12, 6, 12, 2);
  static const diameter = 40.0;
  final List<FluxMenuAction> actions;
  final VoidCallback onAfterTap;

  @override
  Widget build(BuildContext context) {
    final FluxPalette cs = FluxTheme.of(context).colorScheme;
    return Padding(
      padding: insets,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: actions.length > 2
            ? MainAxisAlignment.spaceBetween
            : MainAxisAlignment.end,
        children: [
          for (int i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _QuickActionButton(
              action: actions[i],
              activeColor: cs.primaryContainer,
              inactiveColor: cs.surfaceContainerHighest,
              activeIconColor: cs.onPrimaryContainer,
              inactiveIconColor: cs.onSurface,
              onAfterTap: onAfterTap,
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  const _QuickActionButton({
    required this.action,
    required this.activeColor,
    required this.inactiveColor,
    required this.activeIconColor,
    required this.inactiveIconColor,
    required this.onAfterTap,
  });

  final FluxMenuAction action;
  final Color activeColor;
  final Color inactiveColor;
  final Color activeIconColor;
  final Color inactiveIconColor;
  final VoidCallback onAfterTap;

  Future<void> _openSubmenu(BuildContext context) async {
    final submenu = action.submenu!;
    await showFluxSubmenu(
      context: context,
      icon: submenu.icon,
      label: submenu.label,
      iconColor: submenu.iconColor,
      labelColor: submenu.labelColor,
      children: submenu.children,
      onSelected: (cb) {
        onAfterTap();
        cb();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tooltip = action.tooltip;
    if (tooltip == null) return _buildButton(context);
    return FluxTooltip(
      message: tooltip,
      child: Builder(builder: _buildButton),
    );
  }

  Widget _buildButton(BuildContext context) {
    final bool hasSubmenu = action.submenu != null;
    final bool enabled = action.enabled && (action.onTap != null || hasSubmenu);
    final Color bg = action.active ? activeColor : inactiveColor;
    final Color fg = action.active ? activeIconColor : inactiveIconColor;
    void activate() {
      if (hasSubmenu) {
        _openSubmenu(context);
      } else {
        onAfterTap();
        action.onTap!();
      }
    }

    final Widget button = _MenuDragTarget(
      enabled: enabled,
      opensSubmenu: hasSubmenu,
      round: true,
      onInvoke: activate,
      child: ClipOval(
        child: FluxPressable(
          onTap: enabled ? activate : null,
          child: SizedBox(
            width: _QuickActionsHeader.diameter,
            height: _QuickActionsHeader.diameter,
            child: IconTheme.merge(
              data: IconThemeData(
                size: 20,
                fill: action.active ? 1 : 0,
                color: enabled ? fg : fg.withValues(alpha: 0.38),
              ),
              child: action.icon,
            ),
          ),
        ),
      ),
    );
    // 保留按钮本身的实时图标和按压状态，交给子面板绘制，避免两份前景重叠。
    return hasSubmenu
        ? BarMenuAnchor(color: bg, shape: const CircleBorder(), child: button)
        : DecoratedBox(
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: button,
          );
  }
}

/// 标记:属于同一条"弹出菜单链"的 route(外层菜单 + 各级子面板)。
/// 点击/滑动 barrier 时,沿这个标记把整条链一次性全部关闭,而不是逐层关。
mixin _MenuChainRoute<T> on PopupRoute<T> {
  Future<void>? _submenuExit;
  _MenuPressSession? _ownPressSession;
  _MenuPressSession get pressSession =>
      belowChainRoute?.pressSession ??
      (_ownPressSession ??= _MenuPressSession());

  /// 紧邻其下方的同链 route(子面板指向其父菜单)。用于子面板判断"点在父菜单上"。
  _MenuChainRoute<dynamic>? belowChainRoute;

  /// 挂在本菜单内容根部的 key,用来反查本菜单当前的屏幕矩形 —— 子面板据此区分
  /// "点在父菜单区域(只关子面板)"还是"点在真正的空白(整链关闭)"。
  final GlobalKey menuContentKey = GlobalKey();

  /// 本菜单当前的全局矩形(尚未布局时返回 null)。
  Rect? currentMenuRect() {
    final RenderObject? ro = menuContentKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      return Rect.fromPoints(
        ro.localToGlobal(Offset.zero),
        ro.localToGlobal(ro.size.bottomRight(Offset.zero)),
      );
    }
    return null;
  }

  @override
  void dispose() {
    _ownPressSession?.dispose();
    super.dispose();
  }
}

/// 两级路由同时出栈，子面板随一级入口收拢，不等第一段动画播完。
void _dismissMenuChain(BuildContext context) {
  final NavigatorState navigator = Navigator.of(context);
  final ModalRoute<dynamic>? top = ModalRoute.of(context);
  if (top is! _MenuChainRoute<dynamic>) return;
  _MenuChainRoute<dynamic> bottom = top;
  for (
    _MenuChainRoute<dynamic>? below = bottom.belowChainRoute;
    below != null;
    below = bottom.belowChainRoute
  ) {
    if (bottom.isCurrent) navigator.pop();
    bottom = below;
  }
  if (bottom.isCurrent) navigator.pop();
}

/// 无入口矩形时的开合动画:从触发位置 [alignment] 缩放生长/收回(配合淡入淡出)。
class _MenuPopTransition extends StatefulWidget {
  const _MenuPopTransition({
    super.key,
    required this.animation,
    required this.alignment,
    required this.child,
  });

  final Animation<double> animation;
  final Alignment alignment;
  final Widget child;

  @override
  State<_MenuPopTransition> createState() => _MenuPopTransitionState();
}

class _MenuPopTransitionState extends State<_MenuPopTransition> {
  late final CurvedAnimation _scale = CurvedAnimation(
    parent: widget.animation,
    curve: _kMenuOpenGrow,
    reverseCurve: _kMenuCloseGrow,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: widget.animation,
    curve: _kMenuFadeIn,
    reverseCurve: _kMenuFadeOut,
  );

  @override
  void dispose() {
    _scale.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isReducedMotionEnabled(context)) {
      return widget.child;
    }
    return FadeTransition(
      opacity: _fade,
      child: ScaleTransition(
        scale: _scale,
        alignment: widget.alignment,
        child: widget.child,
      ),
    );
  }
}

/// 可展开的菜单项。点击后该行原地升起成子面板，向下揭开子项；
/// 子项被点击时关闭整链并把外层菜单的结果设为该子项 value。
class FluxSubmenuEntry<T> extends FluxMenuEntry<T> {
  const FluxSubmenuEntry({
    super.key,
    required this.icon,
    required this.label,
    required this.children,
    this.iconColor,
    this.labelColor,
  });

  final Widget icon;
  final String label;
  final List<FluxSubmenuItem<T>> children;
  final Color? iconColor;
  final Color? labelColor;

  @override
  bool represents(T? value) => children.any((c) => c.value == value);

  @override
  State<FluxSubmenuEntry<T>> createState() => _FluxSubmenuEntryState<T>();
}

class FluxSubmenuItem<T> {
  const FluxSubmenuItem({
    required this.value,
    required this.icon,
    required this.label,
    this.subtitle,
    this.selected = false,
  });

  final T value;
  final Widget icon;
  final String label;
  final String? subtitle;
  final bool selected;
}

class _FluxSubmenuEntryState<T> extends State<FluxSubmenuEntry<T>> {
  bool _covered = false;

  Future<void> _openSubmenu(BuildContext context) async {
    if (_covered) return;
    setState(() => _covered = true);
    try {
      final NavigatorState navigator = Navigator.of(context);
      T? selectedValue;
      await _showFluxSubmenu(
        fromMenuRow: true,
        context: context,
        icon: widget.icon,
        label: widget.label,
        iconColor: widget.iconColor,
        labelColor: widget.labelColor,
        children: [
          for (final child in widget.children)
            FluxMenuActionItem(
              icon: child.icon,
              label: child.label,
              subtitle: child.subtitle,
              selected: child.selected,
              onTap: () => selectedValue = child.value,
            ),
        ],
        // 子面板已开始退场，由外层菜单带着选择结果一起收回。
        onSelected: (cb) {
          cb();
          if (selectedValue != null && navigator.mounted) {
            navigator.pop<T>(selectedValue);
          }
        },
      );
    } finally {
      if (mounted) setState(() => _covered = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final FluxPalette cs = FluxTheme.of(context).colorScheme;
    // 子面板接管原行的图文，保留原位尺寸，整组收回时避免透出第二份标题。
    return Opacity(
      opacity: _covered ? 0 : 1,
      child: FluxSurface(
        kind: FluxSurfaceKind.clear,
        child: FluxPressable(
          onTap: () => _openSubmenu(context),
          child: _ExpandableHeader(
            icon: widget.icon,
            label: widget.label,
            iconColor: widget.iconColor ?? cs.onSurface,
            labelColor: widget.labelColor ?? cs.onSurface,
            trailing: const _SubmenuChevron(),
          ),
        ),
      ),
    );
  }
}

class _ExpandableHeader extends StatelessWidget {
  const _ExpandableHeader({
    required this.icon,
    required this.label,
    required this.iconColor,
    required this.labelColor,
    this.trailing,
  });

  final Widget icon;
  final String label;
  final Color iconColor;
  final Color labelColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final FluxThemeData theme = FluxTheme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: theme.density.minTarget),
      child: Padding(
        padding: FluxMenuStyle.rowPadding,
        child: Row(
          children: [
            IconTheme.merge(
              data: IconThemeData(size: 20, color: iconColor),
              child: icon,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label, style: FluxMenuStyle.label(theme, labelColor)),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// 子菜单入口的箭头:收起时指向行尾,展开时随 [turns] 转向上方。
class _SubmenuChevron extends StatelessWidget {
  const _SubmenuChevron({this.turns});

  final Animation<double>? turns;

  @override
  Widget build(BuildContext context) {
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final Widget icon = FluxGlyph(
      rtl ? FluxGlyphKind.chevronLeft : FluxGlyphKind.chevronRight,
      size: 20,
      color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
    );
    final Animation<double>? progress = turns;
    if (progress == null) return icon;
    return RotationTransition(
      turns: Tween<double>(begin: 0, end: rtl ? .25 : -.25).animate(progress),
      child: icon,
    );
  }
}

class _SubmenuRowTile extends StatelessWidget {
  const _SubmenuRowTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final Widget icon;
  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final FluxThemeData theme = FluxTheme.of(context);
    final FluxPalette cs = theme.colorScheme;
    final Color fg = selected ? cs.primary : cs.onSurface;
    return _MenuDragTarget(
      onInvoke: onTap,
      child: Semantics(
        selected: selected,
        child: FluxPressable(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: theme.density.minTarget),
            child: Padding(
              padding: FluxMenuStyle.rowPadding,
              child: Row(
                children: [
                  IconTheme.merge(
                    data: IconThemeData(
                      size: 20,
                      fill: selected ? 1 : 0,
                      color: fg,
                    ),
                    child: icon,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: FluxMenuStyle.label(
                            theme,
                            fg,
                            selected: selected,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: FluxMenuStyle.subtitle(
                              theme,
                              cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox.square(
                    dimension: 16,
                    child: selected
                        ? FluxGlyph(
                            FluxGlyphKind.check,
                            size: 16,
                            color: context.emphasis.selected,
                          )
                        : null,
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

// ============================================================
// Submenu route：以 PopupRoute 形式打开,从入口行原地揭开。
// ============================================================

class _SubmenuRoute extends PopupRoute<void>
    with _MenuChainRoute<void>, InterruptibleRoute<void> {
  _SubmenuRoute({
    required this.icon,
    required this.label,
    required this.iconColor,
    required this.labelColor,
    required this.tiles,
    required this.capturedThemes,
    this.parentBounds,
    this.anchor,
    this.actionOrigin,
    this.fromMenuRow = false,
    this.reducedMotion = false,
  });

  final Widget icon;
  final String label;
  final Color? iconColor;
  final Color? labelColor;
  final List<Widget> tiles;
  final CapturedThemes capturedThemes;
  final Rect? anchor;
  final Rect? parentBounds;
  final RenderBarMenuAnchor? actionOrigin;
  late final _headerIcon = actionOrigin == null ? null : GlobalKey();

  /// 由一级菜单里的可展开行打开:面板与该行同宽并原地升起。
  final bool fromMenuRow;
  final bool reducedMotion;

  @override
  Color? get barrierColor => null;
  // barrier 由 buildPage 自行处理:点空白处整链一次性关闭(支持 tap + 垂直滑动)。
  @override
  bool get barrierDismissible => false;
  @override
  String get barrierLabel => 'submenu';
  @override
  Duration get transitionDuration =>
      reducedMotion ? Duration.zero : _kSubmenuDuration;
  @override
  Duration get reverseTransitionDuration =>
      reducedMotion ? Duration.zero : _kSubmenuCloseDuration;

  // 子层安装后才有路由时钟。返回途中保持绑定，直到面板完全收起。
  _SwipeDismissiblePopupRoute<dynamic>? get _primary =>
      switch (belowChainRoute) {
        final _SwipeDismissiblePopupRoute<dynamic> route => route,
        _ => null,
      };

  @override
  void install() {
    super.install();
    _primary?.depth.parent = _motion.grow;
  }

  late final _MenuMorphMotion _motion = _MenuMorphMotion.submenu(animation!);
  late final CurvedAnimation _chevronTurns = CurvedAnimation(
    parent: animation!,
    curve: _kSubmenuChevronOpen,
    reverseCurve: _kSubmenuChevronClose,
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final size = MediaQuery.sizeOf(context);
    final anchorRect = anchor;
    final alignment = anchorRect != null && size.width > 0 && size.height > 0
        ? Alignment(
            ((anchorRect.center.dx / size.width) * 2 - 1).clamp(-1.0, 1.0),
            ((anchorRect.center.dy / size.height) * 2 - 1).clamp(-1.0, 1.0),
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
  void dispose() {
    final depth = _primary?.depth;
    if (depth != null && depth.parent == _motion.grow) {
      depth.parent = kAlwaysDismissedAnimation;
    }
    _motion.dispose();
    _chevronTurns.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final FluxThemeData theme = FluxTheme.of(context);
    final FluxPalette cs = theme.colorScheme;
    final FluxMenuStyle popupMenuTheme = FluxMenuStyle.of(context);
    final primary = _primary;
    final panelColor =
        primary?.color ?? popupMenuTheme.color ?? cs.surfaceContainerLow;
    final shape =
        primary?.shape ?? popupMenuTheme.panelShape(context, panelColor);
    final panelElevation = popupMenuTheme.panelElevation;
    final shadow = popupMenuTheme.shadowColor ?? theme.colors.shadow;
    final direction = Directionality.of(context);
    final row = anchor;
    final padding = (popupMenuTheme.menuPadding ?? _kMenuPadding).resolve(
      direction,
    );
    final collapsed = row == null || actionOrigin != null
        ? row
        : EdgeInsets.fromLTRB(
            fromMenuRow ? FluxMenuStyle.rowInset : 0,
            padding.top,
            fromMenuRow ? FluxMenuStyle.rowInset : 0,
            padding.bottom,
          ).inflateRect(row);

    final Widget panelContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _MenuDragTarget(
          opensSubmenu: true,
          onInvoke: () => Navigator.of(context).maybePop(),
          child: FluxSurface(
            kind: FluxSurfaceKind.clear,
            child: FluxPressable(
              onTap: () => Navigator.of(context).maybePop(),
              child: _ExpandableHeader(
                icon: _headerIcon == null
                    ? icon
                    : KeyedSubtree(key: _headerIcon, child: icon),
                label: label,
                iconColor: iconColor ?? cs.onSurface,
                labelColor: labelColor ?? cs.onSurface,
                trailing: _SubmenuChevron(turns: _chevronTurns),
              ),
            ),
          ),
        ),
        const FluxMenuDivider(),
        ...tiles,
      ],
    );

    final overlay = navigator?.overlay?.context.findRenderObject();
    final morph = collapsed != null && overlay is RenderBox && !reducedMotion;
    final Widget panel = FluxSurface(
      kind: FluxSurfaceKind.panel,
      shape: morph ? _panelFillShape(shape) : shape,
      color: panelColor,
      surfaceTintColor: FluxSwatches.transparent,
      elevation: panelElevation,
      shadowColor: morph ? FluxSwatches.transparent : shadow,
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(padding: padding, child: panelContent),
    );
    final EdgeInsets safeInsets = MediaQuery.paddingOf(context);
    final parentWidth = parentBounds?.width;
    // 整组关闭时二级仍贴着一级向最初的按钮收回。只退一级时该进度恒为 1。
    Widget followParent(Widget child) {
      final bounds = parentBounds;
      if (primary == null || bounds == null || reducedMotion) return child;
      final visible = primary.motion.grow;
      return FadeTransition(
        opacity: visible,
        child: AnimatedBuilder(
          animation: visible,
          child: child,
          builder: (context, panel) {
            // 复用一级正文的真实矩阵。不同入口的位移与缩放比例并不相同。
            final parent = primary.menuContentKey.currentContext
                ?.findRenderObject();
            return Transform(
              origin: bounds.topLeft,
              transform: parent is _RenderMenuMorph
                  ? parent.contentTransform
                  : Matrix4.identity(),
              child: panel,
            );
          },
        ),
      );
    }

    return capturedThemes.wrap(
      // 注意:anchor 用的是相对 overlay(含状态栏)的全局坐标,面板布局必须用同一套
      // 坐标系。这里不能套 SafeArea —— 它会把原点下移一个状态栏高度,导致移动端
      // 子面板整体下移、盖不住 header 那一行。改为手动用安全区 insets 做边界保护。
      Stack(
        children: [
          // 底层 barrier:点在父(一级)菜单区域 → 只关本子面板,回到上一层;
          // 点在真正的空白 / 垂直滑动 → 整条链一起同步关闭。
          _SwipeBarrier(
            onTapAt: (pos) {
              final Rect? belowRect = belowChainRoute?.currentMenuRect();
              if (belowRect != null && belowRect.contains(pos)) {
                Navigator.of(context).maybePop();
              } else {
                _dismissMenuChain(context);
              }
            },
            onSwipe: () => _dismissMenuChain(context),
          ),
          followParent(
            Builder(
              builder: (space) => CustomSingleChildLayout(
                delegate: _SubmenuLayout(
                  anchor: row == null
                      ? null
                      : Rect.fromLTRB(
                          collapsed!.left,
                          row.top,
                          collapsed.right,
                          row.bottom,
                        ),
                  direction: direction,
                  minWidth:
                      parentWidth ??
                      (fromMenuRow ? collapsed?.width : null) ??
                      FluxMenuStyle.minWidth,
                  margin: EdgeInsets.fromLTRB(
                    _kMenuScreenPadding,
                    safeInsets.top + 12,
                    _kMenuScreenPadding,
                    math.max(
                          safeInsets.bottom,
                          MediaQuery.viewInsetsOf(context).bottom,
                        ) +
                        12,
                  ),
                ),
                child: _MenuDragRegion(
                  route: this,
                  child: morph
                      ? _MenuMorphTransition(
                          key: menuContentKey,
                          motion: _motion,
                          anchor: collapsed,
                          anchorSpace: space,
                          barOrigin: actionOrigin,
                          headerIcon: _headerIcon,
                          scaleContent: false,
                          shape: shape,
                          shapes: FluxTheme.of(context).shapes,
                          color: panelColor,
                          shadowColor: shadow,
                          elevation: panelElevation,
                          textDirection: Directionality.of(context),
                          child: IntrinsicWidth(child: panel),
                        )
                      : _MenuPopTransition(
                          key: menuContentKey,
                          animation: animation,
                          alignment: Alignment.topCenter,
                          child: IntrinsicWidth(child: panel),
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 子面板默认与入口行同宽,内容放不下时才加宽;按实测尺寸贴入口行并避让屏幕边缘。
class _SubmenuLayout extends SingleChildLayoutDelegate {
  _SubmenuLayout({
    required this.anchor,
    required this.minWidth,
    required this.direction,
    required this.margin,
  });

  final Rect? anchor;
  final double minWidth;
  final EdgeInsets margin;

  final TextDirection direction;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final Size area = margin.deflateSize(constraints.biggest);
    final double maxWidth = math.max(
      0,
      math.min(math.max(FluxMenuStyle.maxWidth, minWidth), area.width),
    );
    return BoxConstraints(
      minWidth: math.min(minWidth, maxWidth),
      maxWidth: maxWidth,
      maxHeight: math.max(0, area.height),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final Rect area = margin.deflateRect(Offset.zero & size);
    final Rect? row = anchor;
    // 从原行起始边展开，仅在碰到安全区时移动面板。
    final double left = row == null
        ? (size.width - childSize.width) / 2
        : direction == TextDirection.rtl
        ? row.right - childSize.width
        : row.left;
    final double top = row?.top ?? size.height * .2;
    return Offset(
      left.clamp(area.left, math.max(area.left, area.right - childSize.width)),
      top.clamp(area.top, math.max(area.top, area.bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(_SubmenuLayout oldDelegate) =>
      anchor != oldDelegate.anchor ||
      minWidth != oldDelegate.minWidth ||
      direction != oldDelegate.direction ||
      margin != oldDelegate.margin;
}

// ------ _PopupMenu widget ------

class _PopupMenu<T> extends StatefulWidget {
  const _PopupMenu({
    super.key,
    required this.itemKeys,
    required this.route,
    required this.semanticLabel,
    this.constraints,
    required this.clipBehavior,
  });

  final List<GlobalKey> itemKeys;
  final _SwipeDismissiblePopupRoute<T> route;
  final String? semanticLabel;
  final BoxConstraints? constraints;
  final Clip clipBehavior;

  @override
  State<_PopupMenu<T>> createState() => _PopupMenuState<T>();
}

class _PopupMenuState<T> extends State<_PopupMenu<T>> {
  @override
  Widget build(BuildContext context) {
    final motion = widget.route.motion;
    final depth = widget.route.depth;
    final List<Widget> children = <Widget>[];
    final FluxThemeData theme = FluxTheme.of(context);
    final FluxMenuStyle popupMenuTheme = FluxMenuStyle.of(context);

    final menuColor =
        widget.route.color ??
        popupMenuTheme.color ??
        theme.colorScheme.surfaceContainerLow;
    final menuShape =
        widget.route.shape ?? popupMenuTheme.panelShape(context, menuColor);
    final fillShape = _panelFillShape(menuShape);

    for (int i = 0; i < widget.route.items.length; i += 1) {
      Widget item = widget.route.items[i];
      if (item is! FluxMenuDivider) {
        final entry = widget.route.items[i];
        final supported =
            entry is FluxMenuItem<T> || entry is FluxSubmenuEntry<T>;
        item = supported
            ? _MenuDragTarget(
                enabled: entry is! FluxMenuItem<T> || entry.enabled,
                opensSubmenu: entry is FluxSubmenuEntry<T>,
                onInvoke: entry is FluxMenuItem<T>
                    ? () => entry.activate(context)
                    : null,
                selected:
                    entry is! FluxCheckedMenuItem<T> &&
                    widget.route.initialValue != null &&
                    entry.represents(widget.route.initialValue),
                child: item,
              )
            : _MenuRowSurface(
                selected:
                    widget.route.initialValue != null &&
                    widget.route.items[i].represents(widget.route.initialValue),
                child: item,
              );
      }
      children.add(
        MenuItemLayout(
          onLayout: (Size size) {
            widget.route.itemSizes[i] = size;
          },
          child: KeyedSubtree(key: widget.itemKeys[i], child: item),
        ),
      );
    }

    final List<FluxMenuAction>? headerActions = widget.route.headerActions;
    final bool hasHeader = headerActions != null && headerActions.isNotEmpty;

    final Widget body = Semantics(
      role: SemanticsRole.menu,
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: widget.semanticLabel,
      child: SingleChildScrollView(
        padding:
            widget.route.menuPadding ??
            popupMenuTheme.menuPadding ??
            _kMenuPadding,
        child: ListBody(
          children: [
            if (hasHeader)
              _QuickActionsHeader(
                actions: headerActions,
                onAfterTap: () => Navigator.of(context).maybePop(),
              ),
            ...children,
          ],
        ),
      ),
    );

    // 按内容实宽排版；外层布局已扣除安全区和键盘，内容超出可用高度才滚动。
    final Widget child = ConstrainedBox(
      constraints:
          widget.constraints ??
          const BoxConstraints(
            minWidth: FluxMenuStyle.minWidth,
            maxWidth: FluxMenuStyle.maxWidth,
          ),
      child: IntrinsicWidth(child: body),
    );

    // pivot 按按钮在屏幕上的位置动态算:菜单从最贴近按钮的位置生长/收回,
    // 所以右上角的按钮就从右上角长出来,方向随位置变化,而不是固定某点。
    final RelativeRect pos = widget.route.position;
    final double originX = pos.right < pos.left
        ? 1.0
        : (pos.left < pos.right ? -1.0 : 0.0);
    double originY = pos.bottom < pos.top ? 1.0 : -1.0;
    final Rect? animationAnchorRect = widget.route.animationAnchorRect;
    if (animationAnchorRect != null) {
      final EdgeInsets menuPadding =
          (widget.route.menuPadding ??
                  popupMenuTheme.menuPadding ??
                  _kMenuPadding)
              .resolve(Directionality.of(context));
      final double estimatedMenuHeight =
          widget.route.items.fold<double>(
            menuPadding.vertical,
            (height, item) => height + item.heightFor(theme.density),
          ) +
          (hasHeader
              ? _QuickActionsHeader.diameter +
                    _QuickActionsHeader.insets.vertical
              : 0.0);
      if (estimatedMenuHeight > 0) {
        originY =
            ((animationAnchorRect.center.dy - pos.top) / estimatedMenuHeight) *
                2 -
            1;
      }
    }
    final Alignment originAlign = Alignment(originX, originY);

    final overlay = widget.route.navigator?.overlay?.context.findRenderObject();
    final anchor = widget.route.animationAnchorRect;
    final morph =
        anchor != null &&
        overlay is RenderBox &&
        (widget.route.confirmationAnchor != null ||
            !isReducedMotionEnabled(context));
    final elevation = widget.route.elevation ?? popupMenuTheme.panelElevation;
    final shadow =
        widget.route.shadowColor ??
        popupMenuTheme.shadowColor ??
        theme.colors.shadow;
    // 形变时由外轮廓独占阴影和描边，二级展开时的遮色层只画底色。
    final surface = Stack(
      children: [
        widget.route.surfaceBuilder?.call(context, child) ??
            FluxSurface(
              shape: morph ? fillShape : menuShape,
              color: menuColor,
              clipBehavior: widget.clipBehavior,
              kind: FluxSurfaceKind.panel,
              elevation: elevation,
              shadowColor: morph ? FluxSwatches.transparent : shadow,
              surfaceTintColor:
                  widget.route.surfaceTintColor ??
                  popupMenuTheme.surfaceTintColor,
              child: child,
            ),
        Positioned.fill(
          child: IgnorePointer(
            child: FadeTransition(
              opacity: depth,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color:
                      (theme.brightness == Brightness.dark
                              ? FluxSwatches.black
                              : FluxSwatches.white)
                          .withValues(alpha: .4),
                  shape: fillShape,
                ),
              ),
            ),
          ),
        ),
      ],
    );

    // 父层缩放、遮色与二级面板使用同一个动画值。
    Widget withDepth(Widget menu) {
      final panel = ScaleTransition(
        scale: Tween<double>(begin: 1, end: .95).animate(depth),
        alignment: originAlign,
        child: menu,
      );
      // 工具栏与菜单共用轮廓，不在交接处裁出缺口。
      if (widget.route.barOrigin != null) return panel;
      return _MenuAnchorGuard(
        anchorRectOf: widget.route.anchorRectOf,
        animation: motion.grow,
        child: panel,
      );
    }

    if (morph) {
      return _MenuDragRegion(
        route: widget.route,
        child: withDepth(
          _MenuMorphTransition(
            key: widget.route.menuContentKey,
            motion: motion,
            anchor: Rect.fromPoints(
              overlay.localToGlobal(anchor.topLeft),
              overlay.localToGlobal(anchor.bottomRight),
            ),
            shape: widget.route.surfaceBuilder == null ? menuShape : fillShape,
            shapes: FluxTheme.of(context).shapes,
            color: menuColor,
            shadowColor: widget.route.surfaceBuilder == null
                ? shadow
                : FluxSwatches.transparent,
            elevation: elevation,
            textDirection: Directionality.of(context),
            anchorRectOf:
                widget.route.confirmationAnchor ?? widget.route.anchorRectOf,
            anchorSpace: widget.route.confirmationAnchor == null
                ? null
                : widget.route.navigator!.overlay!.context,
            barOrigin: widget.route.barOrigin,
            child: surface,
          ),
        ),
      );
    }
    return _MenuDragRegion(
      route: widget.route,
      child: withDepth(
        _MenuPopTransition(
          key: widget.route.menuContentKey,
          animation: widget.route.animation!,
          alignment: originAlign,
          child: surface,
        ),
      ),
    );
  }
}

// ------ _PopupMenuRouteLayout ------

class _PopupMenuRouteLayout extends SingleChildLayoutDelegate {
  _PopupMenuRouteLayout(
    this.position,
    this.itemSizes,
    this.selectedItemIndex,
    this.textDirection,
    this.padding,
    this.avoidBounds,
    this.placement,
    this.button,
  );

  final RelativeRect position;
  final FluxMenuPosition placement;
  final Rect? button;
  List<Size?> itemSizes;
  final int? selectedItemIndex;
  final TextDirection textDirection;
  EdgeInsets padding;
  final Set<Rect> avoidBounds;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints.loose(
      constraints.biggest,
    ).deflate(const EdgeInsets.all(_kMenuScreenPadding) + padding);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    if (button case final source?) {
      final screens = DisplayFeatureSubScreen.subScreensInBounds(
        Offset.zero & size,
        avoidBounds,
      );
      final screen = _closestScreen(screens, source.center);
      // 固定按钮本身展开为菜单，靠近屏幕底部时保留下沿向上展开。
      final bottom = screen.bottom - padding.bottom - _kMenuScreenPadding;
      final top = screen.top + padding.top + _kMenuScreenPadding;
      final upward =
          bottom - source.top < childSize.height &&
          source.bottom - top > bottom - source.top;
      return _fitInsideScreen(
        screen,
        childSize,
        Offset(
          source.center.dx - childSize.width / 2,
          upward ? source.bottom - childSize.height : source.top,
        ),
      );
    }
    final double y = placement == FluxMenuPosition.above
        ? position.top - childSize.height
        : position.top;
    double x;
    if (position.left > position.right) {
      x = size.width - position.right - childSize.width;
    } else if (position.left < position.right) {
      x = position.left;
    } else {
      x = switch (textDirection) {
        TextDirection.rtl => size.width - position.right - childSize.width,
        TextDirection.ltr => position.left,
      };
    }
    final Offset wantedPosition = Offset(x, y);
    final Offset originCenter = position.toRect(Offset.zero & size).center;
    final Iterable<Rect> subScreens =
        DisplayFeatureSubScreen.subScreensInBounds(
          Offset.zero & size,
          avoidBounds,
        );
    final Rect subScreen = _closestScreen(subScreens, originCenter);
    if (placement == FluxMenuPosition.under) {
      // 下拉菜单以按钮整块区域为锚点。按实际高度与可用空间翻转，兼容换行和缩窗。
      final anchor = position.toRect(Offset.zero & size);
      const gap = 4.0;
      final below =
          subScreen.bottom -
          padding.bottom -
          _kMenuScreenPadding -
          anchor.bottom -
          gap;
      final above =
          anchor.top - gap - subScreen.top - padding.top - _kMenuScreenPadding;
      final openUp = below < childSize.height && above > below;
      return _fitInsideScreen(
        subScreen,
        childSize,
        Offset(
          x,
          openUp ? anchor.top - gap - childSize.height : anchor.bottom + gap,
        ),
      );
    }
    return _fitInsideScreen(subScreen, childSize, wantedPosition);
  }

  Rect _closestScreen(Iterable<Rect> screens, Offset point) {
    Rect closest = screens.first;
    for (final Rect screen in screens) {
      if ((screen.center - point).distance <
          (closest.center - point).distance) {
        closest = screen;
      }
    }
    return closest;
  }

  Offset _fitInsideScreen(Rect screen, Size childSize, Offset wantedPosition) {
    double x = wantedPosition.dx;
    double y = wantedPosition.dy;
    if (x < screen.left + _kMenuScreenPadding + padding.left) {
      x = screen.left + _kMenuScreenPadding + padding.left;
    } else if (x + childSize.width >
        screen.right - _kMenuScreenPadding - padding.right) {
      x = screen.right - childSize.width - _kMenuScreenPadding - padding.right;
    }
    if (y < screen.top + _kMenuScreenPadding + padding.top) {
      y = _kMenuScreenPadding + padding.top;
    } else if (y + childSize.height >
        screen.bottom - _kMenuScreenPadding - padding.bottom) {
      y =
          screen.bottom -
          childSize.height -
          _kMenuScreenPadding -
          padding.bottom;
    }
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_PopupMenuRouteLayout oldDelegate) {
    assert(itemSizes.length == oldDelegate.itemSizes.length);
    return placement != oldDelegate.placement ||
        button != oldDelegate.button ||
        position != oldDelegate.position ||
        selectedItemIndex != oldDelegate.selectedItemIndex ||
        textDirection != oldDelegate.textDirection ||
        !listEquals(itemSizes, oldDelegate.itemSizes) ||
        padding != oldDelegate.padding ||
        !setEquals(avoidBounds, oldDelegate.avoidBounds);
  }
}

// ============================================================
// 自定义 Route：barrier 支持滑动关闭
// ============================================================

class _SwipeDismissiblePopupRoute<T> extends PopupRoute<T>
    with _MenuChainRoute<T>, InterruptibleRoute<T> {
  _SwipeDismissiblePopupRoute({
    required this.position,
    required this.placement,
    required this.keyboardNavigation,
    this.confirmationAnchor,
    this.animationAnchorRect,
    required this.items,
    required this.itemKeys,
    this.initialValue,
    this.elevation,
    this.surfaceTintColor,
    this.shadowColor,
    required this.barrierLabel,
    this.semanticLabel,
    this.shape,
    this.menuPadding,
    this.color,
    required this.capturedThemes,
    this.constraints,
    required this.clipBehavior,
    super.settings,
    super.requestFocus,
    this.popUpAnimationStyle,
    this.headerActions,
    this.surfaceBuilder,
    this.anchorRectOf,
    this.barOrigin,
  }) : itemSizes = List<Size?>.filled(items.length, null),
       super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final RelativeRect position;
  final FluxMenuPosition placement;
  final bool keyboardNavigation;
  final Rect Function()? confirmationAnchor;
  final Rect? animationAnchorRect;
  final List<FluxMenuEntry<T>> items;
  final List<GlobalKey> itemKeys;
  final List<Size?> itemSizes;
  final T? initialValue;
  final double? elevation;
  final Color? surfaceTintColor;
  final Color? shadowColor;
  final String? semanticLabel;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? menuPadding;
  final Color? color;
  final CapturedThemes capturedThemes;
  final BoxConstraints? constraints;
  final Clip clipBehavior;
  final AnimationStyle? popUpAnimationStyle;
  final List<FluxMenuAction>? headerActions;
  final FluxMenuSurfaceBuilder? surfaceBuilder;
  final Rect? Function()? anchorRectOf;
  final RenderBarMenuAnchor? barOrigin;

  final depth = ProxyAnimation(kAlwaysDismissedAnimation);
  late final motion = confirmationAnchor != null
      ? _MenuMorphMotion.confirmation(animation!)
      : barOrigin == null
      ? _MenuMorphMotion.menu(animation!)
      : _MenuMorphMotion.bar(animation!);
  CurvedAnimation? _animation;

  @override
  Animation<double> createAnimation() {
    if (popUpAnimationStyle != AnimationStyle.noAnimation) {
      return _animation ??= CurvedAnimation(
        parent: super.createAnimation(),
        // 缓动统一交给形变与过渡组件的弹簧曲线,这里保持线性驱动。
        curve: popUpAnimationStyle?.curve ?? Curves.linear,
        reverseCurve: popUpAnimationStyle?.reverseCurve ?? Curves.linear,
      );
    }
    return super.createAnimation();
  }

  @override
  Duration get transitionDuration =>
      popUpAnimationStyle?.duration ?? _kMenuDuration;

  @override
  Duration get reverseTransitionDuration =>
      popUpAnimationStyle?.reverseDuration ??
      (barOrigin == null ? _kMenuCloseDuration : _kBarCloseDuration);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final size = MediaQuery.sizeOf(context);
    final anchorRect =
        animationAnchorRect ??
        anchorRectOf?.call() ??
        position.toRect(Offset.zero & size);
    final alignment = size.width > 0 && size.height > 0
        ? Alignment(
            ((anchorRect.center.dx / size.width) * 2 - 1).clamp(-1.0, 1.0),
            ((anchorRect.center.dy / size.height) * 2 - 1).clamp(-1.0, 1.0),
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

  // 关键：禁用框架自带的 barrier，改由 buildPage 中自行处理
  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  final String? barrierLabel;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    int? selectedItemIndex;
    if (initialValue != null) {
      for (
        int index = 0;
        selectedItemIndex == null && index < items.length;
        index += 1
      ) {
        if (items[index].represents(initialValue)) {
          selectedItemIndex = index;
        }
      }
    }

    final Widget menu = _PopupMenu<T>(
      route: this,
      itemKeys: itemKeys,
      semanticLabel: semanticLabel,
      constraints: constraints,
      clipBehavior: clipBehavior,
    );

    final MediaQueryData mediaQuery = MediaQuery.of(context);

    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: Builder(
        builder: (context) {
          return Stack(
            children: [
              // 底层：自定义 barrier（可响应 tap 和垂直滑动）。
              // 一级菜单没有上层,点/滑空白处即关闭(若有子面板会一并同步关闭)。
              _SwipeBarrier(
                onTapAt: (_) => _dismissMenuChain(context),
                onSwipe: () => _dismissMenuChain(context),
              ),
              // 上层：菜单内容（优先接收手势事件）
              LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  // 键盘保持展开时（requestFocus: false），将 viewInsets.bottom 纳入
                  // 底部安全区，确保菜单自动避让键盘、弹在工具栏上方不被遮挡。
                  final layoutPadding =
                      mediaQuery.viewInsets.bottom > mediaQuery.padding.bottom
                      ? EdgeInsets.only(
                          left: mediaQuery.padding.left,
                          top: mediaQuery.padding.top,
                          right: mediaQuery.padding.right,
                          bottom: mediaQuery.viewInsets.bottom,
                        )
                      : mediaQuery.padding;
                  final wrapped = capturedThemes.wrap(menu);
                  return CustomSingleChildLayout(
                    delegate: _PopupMenuRouteLayout(
                      position,
                      itemSizes,
                      selectedItemIndex,
                      Directionality.of(context),
                      layoutPadding,
                      DisplayFeatureSubScreen.avoidBounds(mediaQuery).toSet(),
                      placement,
                      confirmationAnchor?.call(),
                    ),
                    // requestFocus == false 时保持输入焦点不丢失，点击菜单内不触发
                    // TextField / FluxdoEditor 的 onTapOutside 失焦收键盘。
                    child: requestFocus == false
                        ? TextFieldTapRegion(child: wrapped)
                        : keyboardNavigation
                        ? _MenuKeyboard(child: wrapped)
                        : wrapped,
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    depth.parent = null;
    motion.dispose();
    _animation?.dispose();
    super.dispose();
  }
}

/// 显式请求菜单焦点时启用键盘操作。入口焦点随路由进出自动恢复。
class _MenuKeyboard extends StatelessWidget {
  const _MenuKeyboard({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    skipTraversal: true,
    includeSemantics: false,
    onKeyEvent: (node, event) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (event is KeyDownEvent && ModalRoute.isCurrentOf(context) == true) {
          Navigator.of(context).maybePop();
        }
        return KeyEventResult.handled;
      }
      final focus = FocusManager.instance.primaryFocus ?? node;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        focus.nextFocus();
      } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        focus.previousFocus();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    },
    child: child,
  );
}

/// 自定义 barrier：支持点击和垂直滑动关闭。
///
/// 在 [Stack] 中处于菜单内容的 **下层**，所以当手指在菜单上时，
/// 菜单内容会优先接收事件，此 barrier 不会响应。
class _SwipeBarrier extends StatefulWidget {
  const _SwipeBarrier({required this.onTapAt, required this.onSwipe});

  /// 点击 barrier:带上点击的全局坐标,调用方据此决定关一层还是整链。
  final void Function(Offset globalPosition) onTapAt;

  /// 垂直滑动 barrier 触发的关闭。
  final VoidCallback onSwipe;

  @override
  State<_SwipeBarrier> createState() => _SwipeBarrierState();
}

class _SwipeBarrierState extends State<_SwipeBarrier> {
  double _totalDragDistance = 0;
  bool _handled = false;
  static const double _dismissThreshold = 20.0;

  void _tap(Offset globalPosition) {
    if (_handled) return;
    _handled = true;
    widget.onTapAt(globalPosition);
  }

  void _swipe() {
    if (_handled) return;
    _handled = true;
    widget.onSwipe();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _tap(details.globalPosition),
        onVerticalDragStart: (_) {
          _totalDragDistance = 0;
        },
        onVerticalDragUpdate: (details) {
          _totalDragDistance += details.delta.dy.abs();
          if (_totalDragDistance >= _dismissThreshold) {
            _swipe();
          }
        },
      ),
    );
  }
}

// ============================================================
// 公开 API
// ============================================================

/// 显示支持滑动空白区域关闭的弹出菜单。
///
/// 弹出一个菜单。菜单外的空白区域
/// 除了支持点击关闭外，还支持垂直滑动关闭。
Future<T?> showFluxMenu<T>({
  FluxMenuPosition placement = FluxMenuPosition.over,
  required BuildContext context,
  required RelativeRect position,
  required List<FluxMenuEntry<T>> items,
  NavigatorState? navigator,
  Rect? animationAnchorRect,
  T? initialValue,
  double? elevation,
  Color? shadowColor,
  Color? surfaceTintColor,
  String? semanticLabel,
  ShapeBorder? shape,
  EdgeInsetsGeometry? menuPadding,
  Color? color,
  bool useRootNavigator = false,
  BoxConstraints? constraints,
  Clip clipBehavior = Clip.antiAlias,
  RouteSettings? routeSettings,
  AnimationStyle? popUpAnimationStyle,
  bool? requestFocus,
  List<FluxMenuAction>? headerActions,
  FluxMenuSurfaceBuilder? surfaceBuilder,
}) => _showFluxMenu<T>(
  placement: placement,
  context: context,
  position: position,
  items: items,
  navigator: navigator,
  animationAnchorRect: animationAnchorRect,
  initialValue: initialValue,
  elevation: elevation,
  shadowColor: shadowColor,
  surfaceTintColor: surfaceTintColor,
  semanticLabel: semanticLabel,
  shape: shape,
  menuPadding: menuPadding,
  color: color,
  useRootNavigator: useRootNavigator,
  constraints: constraints,
  clipBehavior: clipBehavior,
  routeSettings: routeSettings,
  popUpAnimationStyle: popUpAnimationStyle,
  requestFocus: requestFocus,
  headerActions: headerActions,
  surfaceBuilder: surfaceBuilder,
);

Future<T?> _showFluxMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<FluxMenuEntry<T>> items,
  NavigatorState? navigator,
  Rect? animationAnchorRect,
  T? initialValue,
  double? elevation,
  Color? shadowColor,
  Color? surfaceTintColor,
  String? semanticLabel,
  ShapeBorder? shape,
  EdgeInsetsGeometry? menuPadding,
  Color? color,
  bool useRootNavigator = false,
  BoxConstraints? constraints,
  Clip clipBehavior = Clip.antiAlias,
  RouteSettings? routeSettings,
  AnimationStyle? popUpAnimationStyle,
  bool? requestFocus,
  List<FluxMenuAction>? headerActions,
  FluxMenuSurfaceBuilder? surfaceBuilder,
  Rect? Function()? anchorRectOf,
  RenderBarMenuAnchor? barOrigin,
  _MenuPressSession? pressSession,
  Rect Function()? confirmationAnchor,
  FluxMenuPosition placement = FluxMenuPosition.over,
  VoidCallback? onCompleted,
}) {
  assert(items.isNotEmpty);
  if (isReducedMotionEnabled(context)) {
    popUpAnimationStyle = AnimationStyle.noAnimation;
  }

  switch (FluxTheme.of(context).platform) {
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
      break;
    case TargetPlatform.android:
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.windows:
      semanticLabel ??= FluxControlLabels.maybeOf(context)?.menu;
  }

  final List<GlobalKey> menuItemKeys = List<GlobalKey>.generate(
    items.length,
    (int index) => GlobalKey(),
  );
  final NavigatorState targetNavigator =
      navigator ?? Navigator.of(context, rootNavigator: useRootNavigator);
  // 外部传入的 navigator 可能是按钮子树的**兄弟**(如用户卡片浮层里的迷你
  // Navigator),不是 context 的祖先 —— InheritedTheme.capture 要求 `to` 必须
  // 是 `from` 的祖先,否则 debug 断言直接失败、菜单打不开。不是祖先时捕获到根。
  bool navigatorIsAncestor = false;
  context.visitAncestorElements((element) {
    if (element == targetNavigator.context) {
      navigatorIsAncestor = true;
      return false;
    }
    return true;
  });
  final route = _SwipeDismissiblePopupRoute<T>(
    position: position,
    placement: placement,
    keyboardNavigation: requestFocus == true,
    confirmationAnchor: confirmationAnchor,
    animationAnchorRect: animationAnchorRect,
    items: items,
    itemKeys: menuItemKeys,
    initialValue: initialValue,
    elevation: elevation,
    shadowColor: shadowColor,
    surfaceTintColor: surfaceTintColor,
    semanticLabel: semanticLabel,
    barrierLabel:
        FluxControlLabels.maybeOf(context)?.dismissMenu ??
        FluxControlLabels.maybeOf(context)?.dismiss,
    shape: shape,
    menuPadding: menuPadding,
    color: color,
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigatorIsAncestor ? targetNavigator.context : null,
    ),
    constraints: constraints,
    clipBehavior: clipBehavior,
    settings: routeSettings,
    requestFocus: requestFocus,
    popUpAnimationStyle: popUpAnimationStyle,
    headerActions: headerActions,
    surfaceBuilder: surfaceBuilder,
    anchorRectOf: anchorRectOf,
    barOrigin: barOrigin,
  );
  route._ownPressSession = pressSession;
  final result = targetNavigator.push(route);
  if (onCompleted != null) route.completed.whenComplete(onCompleted);
  if (barOrigin == null) return result;
  return result.then((value) {
    if (value != null &&
        items.whereType<FluxMenuItem<T>>().any(
          (item) => item.replacesAnchor && item.represents(value),
        )) {
      // pop 在退场开始时就会返回。此时操作组仍由菜单绘制，不能提前替换。
      return route.completed;
    }
    return value;
  });
}

/// 支持滑动空白区域关闭的 PopupMenuButton。
///
/// 可通过触发器、键盘和按住滑动操作的菜单。菜单外的空白区域
/// 上进行垂直滑动来关闭菜单，改善移动端体验。
class FluxMenuButton<T> extends StatefulWidget {
  const FluxMenuButton({
    super.key,
    required this.itemBuilder,
    this.initialValue,
    this.onOpened,
    this.onSelected,
    this.onCanceled,
    this.tooltip,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.padding = const EdgeInsets.all(8.0),
    this.menuPadding,
    this.child,
    this.borderRadius,
    this.splashRadius,
    this.icon,
    this.iconSize,
    this.offset = Offset.zero,
    this.enabled = true,
    this.shape,
    this.color,
    this.iconColor,
    this.enableFeedback,
    this.constraints,
    this.position,
    this.clipBehavior = Clip.antiAlias,
    this.useRootNavigator = false,
    this.popUpAnimationStyle,
    this.routeSettings,
    this.style,
    this.requestFocus,
    this.headerActions,
    this.menuNavigatorKey,
    this.openOnPress = true,
    this.pressDelay,
    this.onTap,
  }) : assert(
         !(child != null && icon != null),
         'You can only pass [child] or [icon], not both.',
       );

  final FluxMenuBuilder<T> itemBuilder;
  final T? initialValue;
  final VoidCallback? onOpened;
  final ValueChanged<T>? onSelected;
  final VoidCallback? onCanceled;
  final String? tooltip;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? menuPadding;
  final Widget? child;
  final BorderRadius? borderRadius;
  final double? splashRadius;
  final Widget? icon;
  final double? iconSize;
  final Offset offset;
  final bool enabled;
  final ShapeBorder? shape;
  final Color? color;
  final Color? iconColor;
  final bool? enableFeedback;
  final BoxConstraints? constraints;
  final FluxMenuPosition? position;
  final Clip clipBehavior;
  final bool useRootNavigator;
  final AnimationStyle? popUpAnimationStyle;
  final RouteSettings? routeSettings;
  final FluxButtonStyle? style;
  final bool? requestFocus;

  /// 可选：菜单顶部圆形快捷按钮条。
  /// 不为空时会在 items 上方多渲染一行圆形按钮，点击后菜单自动关闭并触发回调。
  final List<FluxMenuAction>? headerActions;

  /// 可选：把菜单 route 推到指定 Navigator 上。
  ///
  /// 用于按钮位于手动 OverlayEntry 内的场景：菜单仍复用同一套路由与样式，
  /// 但可以由后插入/更高层的 Navigator 承载，避免被外层 OverlayEntry 盖住。
  final GlobalKey<NavigatorState>? menuNavigatorKey;

  /// 按下后可继续拖动选项。位于可拖动的控件内时可改为确认点按后打开。
  final bool openOnPress;

  /// 入口也响应横拖时，可延后到按住足够久再接管这一根手指。
  final Duration? pressDelay;

  /// 短按有独立动作时交给按钮，菜单仍可在按住后打开。
  final VoidCallback? onTap;

  @override
  State<FluxMenuButton<T>> createState() => _FluxMenuButtonState<T>();
}

class _FluxMenuButtonState<T> extends State<FluxMenuButton<T>> {
  bool get _active => _session != null;
  bool _highlightButton = false;
  int? _pointer;
  Offset _pressOrigin = Offset.zero;
  bool _carrying = false;
  _MenuPressSession? _session;

  void _openFromPress(PointerDownEvent event) {
    if (_active || !widget.enabled) return;
    _pointer = event.pointer;
    _pressOrigin = event.position;
    _carrying = false;
    showButtonMenu(kind: event.kind);
  }

  void _movePress(PointerMoveEvent event) {
    if (event.pointer != _pointer || _session == null) return;
    if (!_carrying &&
        (event.position - _pressOrigin).distance >
            computeHitSlop(
              event.kind,
              MediaQuery.maybeGestureSettingsOf(context),
            )) {
      _carrying = true;
      _session!.begin(_pressOrigin);
    }
    if (_carrying) _session!.move(event.position);
  }

  void _endPress(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    if (_carrying) _session?.end(event.position);
    _session?.openingButton = null;
    _carrying = false;
  }

  void _cancelPress() {
    _pointer = null;
    _carrying = false;
    _session?.cancel();
  }

  @override
  void dispose() {
    _cancelPress();
    super.dispose();
  }

  void showButtonMenu({PointerDeviceKind? kind}) {
    if (!mounted || _active || !widget.enabled) return;
    final RenderBox button = context.findRenderObject()! as RenderBox;
    final NavigatorState navigator =
        widget.menuNavigatorKey?.currentState ??
        Navigator.of(context, rootNavigator: widget.useRootNavigator);
    final RenderBox overlay =
        navigator.overlay!.context.findRenderObject()! as RenderBox;

    final FluxMenuStyle popupMenuTheme = FluxMenuStyle.of(context);
    // 显式定位的菜单由调用方决定锚点。默认的工具栏菜单按本次输入区分，
    // 同一个窗口接上鼠标不会改变手指打开菜单时的行为。
    final placement = widget.position ?? popupMenuTheme.position;
    final anchorGroup = widget.offset == Offset.zero
        ? context.findAncestorRenderObjectOfType<RenderBarMenuAnchor>()
        : null;
    // 独立入口也可以从本身展开到下方，整组按钮仍只接管默认定位。
    final group = placement == null || anchorGroup?.decoration is! BarDecoration
        ? anchorGroup
        : null;
    final bar = kind == PointerDeviceKind.touch ? group : null;
    final detached = group != null && bar == null;
    final popupMenuPosition =
        placement ??
        (detached ? FluxMenuPosition.under : FluxMenuPosition.over);

    late Offset offset;
    switch (popupMenuPosition) {
      case FluxMenuPosition.above:
      case FluxMenuPosition.over:
        offset = widget.offset;
      case FluxMenuPosition.under:
        offset = Offset(0.0, button.size.height) + widget.offset;
        if (detached) {
          offset += const Offset(0, 4);
        } else if (widget.child == null) {
          offset -= Offset(0.0, widget.padding.vertical / 2);
        }
    }

    // 指尖返回时的保护区仍是被按的那一格。面板位置与动画起点使用同一个整组矩形。
    final buttonRect = _menuGlobalBounds(button);
    final anchor = bar ?? button;
    final origin = bar == null ? buttonRect : _menuGlobalBounds(bar);
    Rect inOverlay(Rect rect) => Rect.fromPoints(
      overlay.globalToLocal(rect.topLeft),
      overlay.globalToLocal(rect.bottomRight),
    );
    final RelativeRect position = RelativeRect.fromRect(
      inOverlay(
        offset == Offset.zero ? origin : _menuGlobalBounds(button, offset),
      ),
      Offset.zero & overlay.size,
    );

    final List<FluxMenuEntry<T>> items = widget.itemBuilder(context);
    if (items.isEmpty) return;

    setState(() {
      // 整组进入菜单时不再给单格叠加选中底色，独立入口仍保持选中。
      _highlightButton = bar == null;
      _session = _MenuPressSession()
        ..openingButton = bar == null ? null : buttonRect
        ..pointer = _pointer
        ..feedback =
            (widget.enableFeedback ?? popupMenuTheme.enableFeedback ?? true);
    });
    carryMenuPointer(Navigator.of(context), _pointer);
    if (navigator != Navigator.of(context)) {
      carryMenuPointer(navigator, _pointer);
    }
    widget.onOpened?.call();

    _showFluxMenu<T>(
      context: context,
      position: position,
      items: items,
      initialValue: widget.initialValue,
      elevation: widget.elevation,
      shadowColor: widget.shadowColor,
      surfaceTintColor: widget.surfaceTintColor,
      shape: widget.shape,
      menuPadding: widget.menuPadding,
      color: widget.color,
      constraints: widget.constraints,
      clipBehavior: widget.clipBehavior,
      navigator: navigator,
      animationAnchorRect: inOverlay(origin),
      barOrigin: isReducedMotionEnabled(context) ? null : bar,
      useRootNavigator: widget.useRootNavigator,
      popUpAnimationStyle: widget.popUpAnimationStyle,
      routeSettings: widget.routeSettings,
      requestFocus: widget.requestFocus,
      headerActions: widget.headerActions,
      // 选项可能立即替换入口页面。退场期间只读取仍挂载的锚点，否则沿用打开位置。
      anchorRectOf: () =>
          anchor.attached && anchor.hasSize ? _menuGlobalBounds(anchor) : null,
      pressSession: _session,
      placement: popupMenuPosition == FluxMenuPosition.above
          ? FluxMenuPosition.above
          : FluxMenuPosition.over,
      onCompleted: () {
        if (!mounted) return;
        // 弹层返回结果时仍在退场，等画面收回入口再解除保持态。
        setState(() => _session = null);
      },
    ).then<void>((T? newValue) {
      if (!mounted) return;
      if (newValue == null) {
        widget.onCanceled?.call();
        return;
      }
      widget.onSelected?.call(newValue);
    });
  }

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    excludeFromSemantics: true,
    gestures: {
      if (widget.enabled)
        MenuAnchorRecognizer:
            GestureRecognizerFactoryWithHandlers<MenuAnchorRecognizer>(
              () => MenuAnchorRecognizer(debugOwner: this),
              (recognizer) => recognizer
                ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                // 退场时按下的新指针也必须跟踪到抬手，否则按钮的无参回调会丢失输入类型。
                ..openOnDown = (() => widget.openOnPress && !_active)
                ..openOnUp = widget.onTap == null
                ..delay =
                    widget.pressDelay ??
                    (widget.onTap != null
                        ? kLongPressTimeout
                        : Scrollable.maybeOf(context) == null
                        ? Duration.zero
                        : kPressTimeout)
                ..onOpen = _openFromPress
                ..onMove = _movePress
                ..onUp = _endPress
                ..onCancel = _cancelPress,
            ),
    },
    child: RepaintBoundary(
      child: Semantics(
        expanded: _active,
        onLongPress: widget.enabled && widget.onTap != null
            ? showButtonMenu
            : null,
        child: _buildButton(context),
      ),
    ),
  );

  Widget _buildButton(BuildContext context) {
    final IconThemeData iconTheme = IconTheme.of(context);
    final FluxMenuStyle popupMenuTheme = FluxMenuStyle.of(context);
    final bool enableFeedback =
        widget.enableFeedback ?? popupMenuTheme.enableFeedback ?? true;

    if (widget.child != null) {
      return FluxTooltip(
        message:
            widget.tooltip ??
            FluxControlLabels.maybeOf(context)?.showMenu ??
            '',
        child: FluxPressable(
          shape: RoundedSuperellipseBorder(borderRadius: widget.borderRadius),
          onTap: widget.enabled ? widget.onTap ?? showButtonMenu : null,
          canRequestFocus: widget.enabled,
          enableFeedback: enableFeedback,
          child: widget.child!,
        ),
      );
    }

    // 顶栏里的菜单交给按钮解析普通、激活与禁用色，避免拿环境色覆盖它。
    final inBar = FluxBarActions.maybeForegroundOf(context) != null;
    return FluxIconButton(
      icon: widget.icon ?? const FluxGlyph(FluxGlyphKind.more),
      selected: _active && _highlightButton ? true : null,
      padding: widget.padding,
      iconSize: widget.iconSize ?? popupMenuTheme.iconSize ?? iconTheme.size,
      color:
          widget.iconColor ??
          popupMenuTheme.iconColor ??
          (inBar ? null : iconTheme.color),
      label: widget.tooltip ?? FluxControlLabels.maybeOf(context)?.showMenu,
      onPressed: widget.enabled ? widget.onTap ?? showButtonMenu : null,
      enableFeedback: enableFeedback,
      style: widget.style,
    );
  }
}

// ============================================================
// 公开 API:从一个 anchor 位置长出子面板
// ============================================================

/// 从 [context] 所在的 widget 位置长大一个子面板。子项被点击后菜单
/// 反向收回到 anchor,然后 [onSelected] 用对应的回调被调用。
///
/// - 适用于不在 menu 内部使用的场景(比如普通工具栏按钮);
/// - 如果有外层 menu(FluxMenuButton),会同时让外层
///   menu 缩放 + 蒙层。
Future<void> showFluxSubmenu({
  required BuildContext context,
  required Widget icon,
  required String label,
  required List<FluxMenuActionItem> children,
  Color? iconColor,
  Color? labelColor,
  void Function(VoidCallback selectedCallback)? onSelected,
}) => _showFluxSubmenu(
  context: context,
  icon: icon,
  label: label,
  children: children,
  iconColor: iconColor,
  labelColor: labelColor,
  onSelected: onSelected,
);

Future<void> _showFluxSubmenu({
  required BuildContext context,
  required Widget icon,
  required String label,
  required List<FluxMenuActionItem> children,
  Color? iconColor,
  Color? labelColor,
  void Function(VoidCallback selectedCallback)? onSelected,
  bool fromMenuRow = false,
}) async {
  final ModalRoute<dynamic>? belowRoute = ModalRoute.of(context);
  final NavigatorState navigator = Navigator.of(context);
  final overlay = navigator.overlay;
  if (belowRoute is _MenuChainRoute) {
    if (!belowRoute.isCurrent) return;
    // 返回后父菜单立即恢复命中，但退出中的子面板仍在绘制入口。
    // 保留这次点按，在上一层归位后重新测量，避免两层争用同一个按钮。
    if (belowRoute._submenuExit case final exit?) {
      await exit;
      if (!belowRoute.isCurrent) return;
    }
  }
  if (!context.mounted || !navigator.mounted) return;
  final RenderBox? box = context.findRenderObject() as RenderBox?;
  final actionOrigin = box is RenderBarMenuAnchor ? box : null;
  final RenderBox? overlayBox = overlay == null || !overlay.mounted
      ? null
      : overlay.context.findRenderObject() as RenderBox?;
  Rect? anchor;
  if (box != null && overlayBox != null && box.hasSize) {
    anchor = MatrixUtils.transformRect(
      box.getTransformTo(overlayBox),
      actionOrigin?.surfaceRect ?? Offset.zero & box.size,
    );
  }
  if (belowRoute is _MenuChainRoute) {
    carryMenuPointer(navigator, belowRoute.pressSession.pointer);
  }
  // 冻结父面板的静止位置，避免压缩和重建反过来改变子面板的宽度。
  final parent = belowRoute is _MenuChainRoute
      ? belowRoute.menuContentKey.currentContext?.findRenderObject()
      : null;
  final submenu =
      _SubmenuRoute(
          parentBounds:
              parent is RenderBox && parent.hasSize && overlayBox != null
              ? MatrixUtils.transformRect(
                  parent.getTransformTo(overlayBox),
                  Offset.zero & parent.size,
                )
              : null,
          icon: icon,
          label: label,
          iconColor: iconColor,
          labelColor: labelColor,
          tiles: [
            for (final c in children)
              Builder(
                builder: (ctx) => _SubmenuRowTile(
                  icon: c.icon,
                  label: c.label,
                  subtitle: c.subtitle,
                  selected: c.selected,
                  onTap: () {
                    if (ModalRoute.isCurrentOf(ctx) != true) return;
                    Navigator.of(ctx).pop();
                    if (onSelected != null) {
                      onSelected(c.onTap);
                    } else {
                      c.onTap();
                    }
                  },
                ),
              ),
          ],
          anchor: anchor,
          actionOrigin: actionOrigin,
          fromMenuRow: fromMenuRow,
          reducedMotion: isReducedMotionEnabled(context),
          capturedThemes: InheritedTheme.capture(
            from: context,
            to: navigator.context,
          ),
        )
        ..belowChainRoute = belowRoute is _MenuChainRoute<dynamic>
            ? belowRoute
            : null;
  final popped = navigator.push(submenu);
  if (belowRoute is _MenuChainRoute) {
    belowRoute._submenuExit = submenu.completed.whenComplete(() {
      belowRoute._submenuExit = null;
    });
  }
  await popped;
  if (fromMenuRow) await submenu.completed;
}
