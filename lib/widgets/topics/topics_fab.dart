import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show MatrixUtils, RenderStack;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/shortcut_binding.dart';
import '../../providers/shortcut_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../utils/responsive.dart';
import '../../pages/topics_page.dart'
    show barVisibilityProvider, refreshHomeTopics;
import '../layout/bottom_nav_clearance.dart';

/// 首页快捷刷新位于创作按钮上方，访客只显示独立刷新按钮。
class TopicsFab extends ConsumerStatefulWidget {
  const TopicsFab({
    super.key,
    required this.onCreateTopic,
    required this.onOpenDrafts,
    this.onPrepareCreateTopic,
    this.canCreate = true,
    this.isActive = true,
  });

  final VoidCallback onCreateTopic;
  final VoidCallback onOpenDrafts;

  /// 展开创作菜单时触发，用于提前预热分类与草稿数据。
  final VoidCallback? onPrepareCreateTopic;
  final bool canCreate;
  final bool isActive;

  @override
  ConsumerState<TopicsFab> createState() => _TopicsFabState();
}

class _TopicsFabState extends ConsumerState<TopicsFab> {
  final _portal = OverlayPortalController();
  final _tapGroup = Object();
  final _triggerFocus = FocusNode();
  final _menuFocus = FocusNode();
  bool _present = false;
  bool _reduceMotion = false;
  bool _closeQueued = false;
  double _scrollVisibility = 1;
  late final ShortcutSurfaceBinding _shortcutSurface;

  @override
  void initState() {
    super.initState();
    _shortcutSurface = ShortcutSurfaceBinding(
      ref: ref,
      id: 'home.fabMenu',
      triggerAction: ShortcutAction.createTopic,
      enabled: () => mounted && _present && _scrollVisibility == 1,
    );
  }

  LocalHistoryEntry? _history;
  bool _expanded = false;

  void _queueHiddenMenuClose() {
    if (_closeQueued) return;
    _closeQueued = true;
    // OverlayPortal 不允许在 build/didUpdateWidget 中直接隐藏。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _closeQueued = false;
      if (!mounted) return;
      if (_expanded) {
        _close(immediately: true, restoreFocus: false);
      } else {
        _onMenuDismissed();
      }
    });
  }

  @override
  void dispose() {
    final history = _history;
    _history = null;
    history?.remove();
    _shortcutSurface.disposeDeferred();
    _triggerFocus.dispose();
    _menuFocus.dispose();
    super.dispose();
  }

  void _onMenuDismissed() {
    if (mounted && !_expanded && _portal.isShowing) setState(_portal.hide);
  }

  void _toggle() {
    if (!_present || _scrollVisibility < 1) return;
    if (_expanded) {
      _close();
      return;
    }
    setState(() => _expanded = true);
    final route = ModalRoute.of(context);
    if (route != null) {
      final entry = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (_history == null) return;
          _history = null;
          if (mounted) _close();
        },
      );
      _history = entry;
      route.addLocalHistoryEntry(entry);
    }
    _shortcutSurface.register(context, onClose: _scheduleClose);
    _portal.show();
    _menuFocus.requestFocus();
    widget.onPrepareCreateTopic?.call();
    HapticFeedback.lightImpact();
  }

  void _scheduleClose() {
    // 焦点与全局 HardwareKeyboard 都会收到同一事件，本帧保留 surface
    // 拦截，避免 ESC 同时关闭右侧详情，或 Enter 同时打开列表话题。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _expanded) _close();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _close({bool immediately = false, bool restoreFocus = true}) {
    final history = _history;
    _history = null;
    history?.remove();
    if (!_expanded) return;
    setState(() => _expanded = false);
    _shortcutSurface.clearDeferred();
    if (restoreFocus) _triggerFocus.requestFocus();
    if (immediately || _reduceMotion) _portal.hide();
  }

  void _select(VoidCallback action) {
    _close(immediately: true, restoreFocus: false);
    action();
  }

  @override
  Widget build(BuildContext context) {
    final barVisibility = ref.watch(barVisibilityProvider).clamp(0.0, 1.0);
    final hideBarOnScroll = ref.watch(
      preferencesProvider.select((p) => p.hideBarOnScroll),
    );
    // 与底栏使用相同规则和同一逐帧进度，不再叠加延迟动画。
    // 宽屏使用 NavigationRail，没有滚动隐藏的底栏，FAB 保持可见。
    final visibility =
        Responsive.showBottomNavigation(context) &&
            (hideBarOnScroll || barVisibility == 0)
        ? barVisibility
        : 1.0;
    _present = widget.isActive && (ModalRoute.isCurrentOf(context) ?? true);
    _reduceMotion = isReducedMotionEnabled(context);
    _scrollVisibility = visibility;
    if (_portal.isShowing &&
        (!_present || !widget.canCreate || visibility < 1)) {
      _queueHiddenMenuClose();
    }
    final showRefresh = ref.watch(
      preferencesProvider.select((p) => p.homeRefreshButton),
    );
    if (!widget.canCreate && !showRefresh) return const SizedBox.shrink();

    final extraHeight = widget.canCreate && showRefresh
        ? BottomNavClearance.quickRefreshHeight
        : 0.0;
    return BottomNavClearance(
      mediaQuery: MediaQuery.of(context),
      active: widget.isActive,
      extraHeight: extraHeight,
      visibility: visibility,
      child: widget.canCreate
          ? _creationControls(context, extraHeight)
          : Center(child: _refreshButton(context)),
    );
  }

  Widget _creationControls(BuildContext context, double extraHeight) {
    // 刷新退出时保持占位，展开菜单不会移动主按钮。
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Padding(
          padding: EdgeInsets.only(top: extraHeight),
          child: TapRegion(
            groupId: _tapGroup,
            consumeOutsideTaps: _expanded,
            onTapOutside: (_) {
              if (_expanded) _close(restoreFocus: false);
            },
            child: OverlayPortal.overlayChildLayoutBuilder(
              controller: _portal,
              overlayChildBuilder: _buildMenu,
              child: FluxFabMenuButton(
                key: const ValueKey('topics-create-menu'),
                expanded: _expanded,
                focusNode: _triggerFocus,
                tooltip: _expanded
                    ? context.l10n.common_close
                    : context.l10n.topicsScreen_createTopic,
                icon: AppIcon(AppIcons.add),
                closeIcon: AppIcon(AppIcons.close),
                onPressed: _toggle,
              ),
            ),
          ),
        ),
        if (extraHeight > 0)
          Positioned(
            left: 0,
            top: 0,
            right: 0,
            child: Center(child: _refreshButton(context)),
          ),
      ],
    );
  }

  Widget _refreshButton(BuildContext context) {
    final theme = FluxTheme.of(context);
    final color = theme.colors.panelHigh;
    final radius = theme.shapes.borderRadius(FluxShapes.fullThreshold);
    final visible = !_portal.isShowing;
    final label = context.l10n.common_refresh;
    return ExcludeFocus(
      excluding: !visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: IgnorePointer(
          ignoring: !visible,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: visible ? 1.0 : 0.0),
            duration: _reduceMotion
                ? Duration.zero
                : Duration(milliseconds: visible ? 180 : 100),
            curve: Curves.easeOutCubic,
            builder: (context, t, child) {
              if (t == 0) return const SizedBox.shrink();
              return Opacity(
                opacity: t,
                child: Transform.scale(
                  scale: t,
                  alignment: Alignment.bottomCenter,
                  child: child,
                ),
              );
            },
            child: FluxTooltip(
              message: label,
              excludeFromSemantics: true,
              child: FluxPressable(
                key: const ValueKey('topics-refresh'),
                semanticLabel: label,
                onTap: () => refreshHomeTopics(ref),
                borderRadius: radius,
                minimumTarget: BottomNavClearance.refreshTarget,
                child: SizedBox.square(
                  dimension: BottomNavClearance.refreshDiameter,
                  child: FluxSurface(
                    elevation: theme.floatingActionButtonTheme.elevation ?? 0,
                    shape: FluxEdgeBorder.resolve(
                      context,
                      borderRadius: radius,
                      surface: color,
                    ),
                    color: color,
                    child: Center(
                      child: AppIcon(
                        AppIcons.reload,
                        size: 21,
                        color: theme.colors.foreground,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMenu(BuildContext context, OverlayChildLayoutInfo layout) {
    final media = MediaQuery.of(context);
    final anchor = MatrixUtils.transformPoint(
      layout.childPaintTransform,
      layout.childSize.topRight(Offset.zero),
    );
    // 最近的 Stack 就是 master 格，不能用整窗宽度让菜单侵入导航栏。
    final pane = this.context.findAncestorRenderObjectOfType<RenderStack>();
    final overlay = Overlay.of(this.context).context.findRenderObject();
    final paneLeft =
        pane?.localToGlobal(Offset.zero, ancestor: overlay).dx ?? 0;
    final availableWidth = anchor.dx - paneLeft - 16;
    final menuBottom = anchor.dy - 8;
    final availableHeight = menuBottom - media.viewPadding.top - 16;
    final menuVisible = _present && _scrollVisibility == 1;
    return Stack(
      children: [
        Positioned(
          right: layout.overlaySize.width - anchor.dx,
          bottom: layout.overlaySize.height - menuBottom,
          child: Visibility(
            visible: menuVisible,
            maintainState: true,
            child: TapRegion(
              groupId: _tapGroup,
              child: FocusScope(
                child: Focus(
                  focusNode: _menuFocus,
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.escape) {
                      _scheduleClose();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: availableWidth.clamp(0.0, 320.0),
                      maxHeight: availableHeight.clamp(0.0, media.size.height),
                    ),
                    child: FluxFabMenuItems(
                      expanded: _expanded,
                      onDismissed: _onMenuDismissed,
                      minWidth: 154,
                      iconAlignment: FluxIconAlignment.end,
                      items: [
                        FluxFabMenuItem(
                          label: Text(context.l10n.topicsScreen_myDrafts),
                          icon: AppIcon(AppIcons.draft, size: 24),
                          onPressed: () => _select(widget.onOpenDrafts),
                        ),
                        FluxFabMenuItem(
                          label: Text(context.l10n.topicsScreen_createTopic),
                          icon: AppIcon(AppIcons.compose, size: 24),
                          onPressed: () => _select(widget.onCreateTopic),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
