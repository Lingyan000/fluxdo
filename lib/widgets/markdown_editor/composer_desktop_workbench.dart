import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../l10n/s.dart';
import '../common/fading_edge_scroll_view.dart';
import 'composer_desktop_layout.dart';
import 'composer_island.dart';
import 'composer_shortcuts.dart';
import 'composer_tool_style.dart';
import 'composer_tools_anchor.dart';
import 'composer_tools_panel.dart';

/// 桌面工作区：宽屏分列操作与格式，窄窗收回同一条横栏。
/// 所有命令复用宿主的编辑器和选区；临时工具面板经 Overlay 弹出，不受较矮停靠窗裁切。
class ComposerDesktopWorkbench extends StatefulWidget {
  const ComposerDesktopWorkbench({
    super.key,
    required this.tools,
    required this.emoji,
    required this.controls,
    required this.history,
    this.contentActions,
    this.topBanner,
    this.anchor,
    this.onExpandTools,
    this.onResetPinned,
    this.formattingDisabled = false,
    this.formattingDisabledTooltip,
  });
  final List<Widget> tools;
  final Widget emoji;
  final List<Widget> controls;
  final List<Widget> history;
  final Widget? contentActions;
  final Widget? topBanner;
  final ComposerToolsAnchor? anchor;
  final VoidCallback? onExpandTools;
  final VoidCallback? onResetPinned;

  /// 是否禁用正文/块级格式工具（例如处于表格单元格编辑态时）。
  final bool formattingDisabled;

  /// 格式工具禁用时的悬停提示文案。
  final String? formattingDisabledTooltip;

  @override
  State<ComposerDesktopWorkbench> createState() =>
      _ComposerDesktopWorkbenchState();
}

class _ComposerDesktopWorkbenchState extends State<ComposerDesktopWorkbench>
    with SingleTickerProviderStateMixin {
  static const double _barExtent = 46;
  static const double _buttonStep = 38;

  late final AnimationController _animation;
  final _focus = FocusNode();
  final _barKey = GlobalKey();
  final _panelKey = GlobalKey();
  final _overlayPortal = OverlayPortalController();
  final _filterController = TextEditingController();
  LocalHistoryEntry? _history;
  bool _presenting = false;
  bool _reduced = false;
  bool _disposed = false;
  late final CurvedAnimation _panelAnimation;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 160),
    )..addStatusListener(_status);
    _panelAnimation = CurvedAnimation(
      parent: _animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    widget.anchor?.addListener(_changed);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced =
        (MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context)) ||
        !M3eFlags.of(context).enabled;
    if (_presenting && !TickerMode.valuesOf(context).enabled) {
      // 切换预览时编辑器会 Offstage。结束被暂停的退场，不能留下
      // 未完成的工具会话，等回到编辑页才突然继续播放。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || TickerMode.valuesOf(context).enabled || !_presenting) {
          return;
        }
        widget.anchor?.dismiss();
        _animation.value = 0;
        _status(AnimationStatus.dismissed);
      });
    }
  }

  @override
  void didUpdateWidget(covariant ComposerDesktopWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.anchor != widget.anchor) {
      oldWidget.anchor?.removeListener(_changed);
      widget.anchor?.addListener(_changed);
    }
  }

  bool _onKey(KeyEvent event) {
    if (!_presenting ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    widget.anchor?.collapse();
    return true;
  }

  void _changed() {
    if (_disposed || !mounted) return;
    final anchor = widget.anchor!;
    if (anchor.expanded && !_presenting) {
      _presenting = true;
      _filterController.clear();
      anchor.animation = _animation;
      _history = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          final systemDismissed = _history != null;
          _history = null;
          if (systemDismissed) anchor.dismiss();
        },
      );
      ModalRoute.of(context)?.addLocalHistoryEntry(_history!);
      if (!_overlayPortal.isShowing) _overlayPortal.show();
      _focus.requestFocus();
    }
    setState(() {});
    if (_reduced) {
      _animation.value = anchor.expanded ? 1 : 0;
      if (!anchor.expanded) _status(AnimationStatus.dismissed);
    } else if (anchor.expanded) {
      _animation.forward();
    } else if (_presenting) {
      _animation.reverse();
    }
  }

  void _status(AnimationStatus status) {
    if (status != AnimationStatus.dismissed || !_presenting || _disposed) {
      return;
    }
    _presenting = false;
    if (_overlayPortal.isShowing) _overlayPortal.hide();
    final history = _history;
    _history = null;
    history?.remove();
    widget.anchor?.finish();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _disposed = true;
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.anchor?.removeListener(_changed);
    final history = _history;
    _history = null;
    history?.remove();
    widget.anchor?.finish();
    _filterController.dispose();
    _panelAnimation.dispose();
    _animation.dispose();
    _focus.dispose();
    super.dispose();
  }

  Widget _surface({
    required Widget child,
    ComposerToolsAnchor? anchor,
    double radius = 23,
  }) => TextFieldTapRegion(
    child: TapRegion(
      groupId: this,
      onTapOutside: _presenting ? (_) => widget.anchor?.dismiss() : null,
      child: AnimatedBuilder(
        animation: _panelAnimation,
        builder: (context, child) => ComposerIsland(
          expansion: _panelAnimation.value,
          padding: EdgeInsets.zero,
          radius: radius,
          toolsAnchor: anchor,
          child: child!,
        ),
        child: IconButtonTheme(
          data: IconButtonThemeData(
            style: composerToolButtonStyle(context, compact: true),
          ),
          child: Padding(padding: const EdgeInsets.all(4), child: child),
        ),
      ),
    ),
  );

  Widget _divider(Axis axis) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.outlineVariant.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.55 : 0.45,
    );
    return Padding(
      padding: axis == Axis.vertical
          ? const EdgeInsets.symmetric(vertical: 4, horizontal: 9)
          : const EdgeInsets.symmetric(horizontal: 3, vertical: 10),
      child: axis == Axis.vertical
          ? Divider(height: 1, color: color)
          : VerticalDivider(width: 1, color: color),
    );
  }

  Widget _wrapFormatting(Widget child) {
    if (!widget.formattingDisabled) return child;
    final disabled = ExcludeFocus(
      child: AbsorbPointer(child: Opacity(opacity: 0.45, child: child)),
    );
    final tip = widget.formattingDisabledTooltip;
    return tip == null ? disabled : Tooltip(message: tip, child: disabled);
  }

  Widget get _expand => ComposerToolsToggle(
    anchor: widget.anchor,
    active: widget.anchor?.expanded ?? false,
    compact: true,
    axis: ComposerDesktopViewport.maybeOf(context)!.useRail
        ? Axis.vertical
        : Axis.horizontal,
    onPressed: widget.onExpandTools,
  );

  Widget _buildOverlayPanel(
    BuildContext context,
    ComposerDesktopViewport viewport,
  ) {
    if (!_presenting || widget.anchor == null) return const SizedBox.shrink();
    final rail = viewport.useRail;
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
    final overlayBox = overlay is RenderBox && overlay.hasSize ? overlay : null;
    final screen = overlayBox?.size ?? MediaQuery.sizeOf(context);
    final safeTop = math.max(
      MediaQuery.viewPaddingOf(context).top + 8,
      kToolbarHeight,
    );
    final barBox = _barKey.currentContext?.findRenderObject();
    Rect? barRect;
    if (barBox is RenderBox && barBox.hasSize && barBox.attached) {
      barRect = overlayBox != null
          ? barBox.localToGlobal(Offset.zero, ancestor: overlayBox) &
                barBox.size
          : barBox.localToGlobal(Offset.zero) & barBox.size;
    }

    final panelWidth = math.min(
      rail ? 440.0 : 540.0,
      math.max(240.0, screen.width - (rail ? 160 : 32)),
    );
    final maxHeight = rail
        ? math.min(540.0, math.max(0.0, screen.height - safeTop - 24))
        : math.min(
            400.0,
            math.max(
              0.0,
              (barRect != null ? barRect.top : screen.height - 64) -
                  safeTop -
                  12,
            ),
          );
    if (maxHeight <= 0) return const SizedBox.shrink();

    final double left;
    final double top;
    if (rail) {
      final anchorLeft = barRect?.left ?? (screen.width - 24 - _barExtent);
      left = (anchorLeft - 12 - panelWidth).clamp(
        16.0,
        math.max(16.0, screen.width - panelWidth - 16),
      );
      final preferredTop = barRect != null
          ? barRect.center.dy - maxHeight / 2
          : safeTop + (screen.height - safeTop - maxHeight) / 2;
      top = preferredTop.clamp(
        safeTop,
        math.max(safeTop, screen.height - maxHeight - 16),
      );
    } else {
      final anchorCenterX = barRect?.center.dx ?? screen.width / 2;
      left = (anchorCenterX - panelWidth / 2).clamp(
        16.0,
        math.max(16.0, screen.width - panelWidth - 16),
      );
      final anchorTop = barRect?.top ?? (screen.height - 64);
      top = (anchorTop - 10 - maxHeight).clamp(
        safeTop,
        math.max(safeTop, screen.height - maxHeight - 16),
      );
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final quickHint = composerQuickPanelActivator();
    final shortcutText =
        '${quickHint.meta ? '⌘' : 'Ctrl+'}⇧P';

    return Positioned(
      key: _panelKey,
      left: left,
      top: top,
      width: panelWidth,
      height: maxHeight,
      child: FadeTransition(
        opacity: _panelAnimation,
        child: SlideTransition(
          position: Tween(
            begin: rail ? const Offset(.04, 0) : const Offset(0, .04),
            end: Offset.zero,
          ).animate(_panelAnimation),
          child: AnimatedBuilder(
            animation: _animation,
            builder: (context, child) => IgnorePointer(
              ignoring: _animation.status != AnimationStatus.completed,
              child: child,
            ),
            child: _surface(
              radius: 18,
              child: Focus(
                focusNode: _focus,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 34,
                              child: DecoratedBox(
                                decoration: ShapeDecoration(
                                  color: colors.surfaceContainerHighest
                                      .withValues(alpha: 0.45),
                                  shape: RoundedSuperellipseBorder(
                                    borderRadius: context.shapes.borderRadius(
                                      10,
                                    ),
                                  ),
                                ),
                                child: TextField(
                                  key: const ValueKey('composer-tools-filter'),
                                  controller: _filterController,
                                  textAlignVertical: TextAlignVertical.center,
                                  style: theme.textTheme.bodySmall,
                                  decoration: InputDecoration(
                                    hintText: S.current.composer_searchTools,
                                    hintStyle: theme.textTheme.bodySmall
                                        ?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                    isDense: true,
                                    filled: false,
                                    contentPadding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                    ),
                                    prefixIcon: Icon(
                                      Symbols.search_rounded,
                                      size: 16,
                                      color: colors.onSurfaceVariant,
                                    ),
                                    prefixIconConstraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 34,
                                    ),
                                    suffixIcon: _filterController.text.isNotEmpty
                                        ? IconButton(
                                            tooltip: S.current.common_clear,
                                            onPressed: () {
                                              _filterController.clear();
                                              setState(() {});
                                            },
                                            icon: const Icon(
                                              Symbols.close_rounded,
                                              size: 15,
                                            ),
                                          )
                                        : Padding(
                                            padding: const EdgeInsets.only(
                                              right: 8,
                                            ),
                                            child: Center(
                                              widthFactor: 1,
                                              child: Text(
                                                shortcutText,
                                                style: theme
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      color: colors
                                                          .onSurfaceVariant
                                                          .withValues(
                                                            alpha: 0.7,
                                                          ),
                                                    ),
                                              ),
                                            ),
                                          ),
                                    suffixIconConstraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 34,
                                    ),
                                  ).withoutBorder(),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          if (widget.anchor!.customizing &&
                              widget.onResetPinned != null)
                            TextButton(
                              onPressed: widget.onResetPinned,
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 34),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                              ),
                              child: Text(S.current.common_reset),
                            ),
                          TextButton.icon(
                            onPressed: widget.anchor!.toggleCustomizing,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 34),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                            ),
                            icon: Icon(
                              widget.anchor!.customizing
                                  ? AppIcons.check
                                  : AppIcons.edit,
                              size: 16,
                            ),
                            label: Text(
                              widget.anchor!.customizing
                                  ? S.current.common_done
                                  : S.current.toolPanel_customize,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(
                      height: 1,
                      indent: 8,
                      endIndent: 8,
                      color: colors.outlineVariant.withValues(alpha: 0.35),
                    ),
                    Expanded(
                      child: ComposerExpandedTools(
                        anchor: widget.anchor!,
                        filterQuery: _filterController.text,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewport = ComposerDesktopViewport.maybeOf(context)!;
    final rail = viewport.useRail;
    final height = viewport.availableHeight;
    final showHistory = !viewport.compact;
    final history = [
      if (showHistory) ...widget.history,
      if (widget.contentActions != null) widget.contentActions!,
    ];
    final theme = Theme.of(context);
    final fadeSurface = PageBackgroundScope.isActive(context)
        ? null
        : theme.colorScheme.surface;
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);

    final normalHeight = math.min(
      height - 48,
      8 +
          (widget.tools.length +
                  widget.controls.length +
                  1 +
                  (widget.onExpandTools == null ? 0 : 1)) *
              _buttonStep +
          18.0,
    );

    return OverlayPortal(
      controller: _overlayPortal,
      overlayChildBuilder: (overlayContext) =>
          _buildOverlayPanel(overlayContext, viewport),
      child: Stack(
        key: const ValueKey('composer-desktop-workbench'),
        clipBehavior: Clip.none,
        children: [
          if (!rail && fadeSurface != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 76,
              child: IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey('composer-desktop-narrow-bottom-fade'),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        fadeSurface.withValues(alpha: 0),
                        fadeSurface.withValues(alpha: 0.78),
                        fadeSurface,
                      ],
                      stops: const [0.0, 0.55, 1.0],
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            left: rail ? ComposerDesktopViewport.documentSideInset : 16,
            right: rail ? ComposerDesktopViewport.documentSideInset : 16,
            bottom: viewport.bannerBottomMargin,
            child: AnimatedBuilder(
              animation: _panelAnimation,
              builder: (context, child) {
                final p = _panelAnimation.value;
                if (p <= 0) return child!;
                return IgnorePointer(
                  ignoring: p > 0.2,
                  child: Opacity(
                    opacity: (1 - p * 1.4).clamp(0.0, 1.0),
                    child: child,
                  ),
                );
              },
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: ComposerDesktopViewport.bannerMaxWidth,
                  ),
                  child: AnimatedSwitcher(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    reverseDuration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) => reduceMotion
                        ? child
                        : FadeTransition(
                            opacity: animation,
                            child: SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(0, 0.16),
                                end: Offset.zero,
                              ).animate(animation),
                              child: child,
                            ),
                          ),
                    child: widget.topBanner ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
          if (rail && history.isNotEmpty)
            Positioned(
              left: 24,
              top:
                  viewport.topInset +
                  (height - (history.length * _buttonStep + 8)) / 2,
              width: _barExtent,
              child: _surface(
                child: Column(
                  key: const ValueKey('composer-desktop-history'),
                  mainAxisSize: MainAxisSize.min,
                  children: history,
                ),
              ),
            ),
          if (rail)
            Positioned(
              right: 24,
              top: viewport.topInset + (height - normalHeight) / 2,
              width: _barExtent,
              height: normalHeight,
              child: KeyedSubtree(
                key: _barKey,
                child: _surface(
                  anchor: widget.anchor,
                  child: Column(
                    key: const ValueKey('composer-desktop-rail'),
                    children: [
                      _wrapFormatting(widget.emoji),
                      _divider(Axis.vertical),
                      Expanded(
                        child: _wrapFormatting(
                          FadingEdgeScrollView(
                            scrollDirection: Axis.vertical,
                            fadeLeft: true,
                            fadeRight: true,
                            fadePixels: 14,
                            child: SingleChildScrollView(
                              key: const ValueKey(
                                'composer-desktop-pinned-tools',
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: widget.tools,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _divider(Axis.vertical),
                      ...widget.controls,
                      if (widget.onExpandTools != null)
                        _wrapFormatting(_expand),
                    ],
                  ),
                ),
              ),
            )
          else
            Positioned(
              left: 16,
              right: 16,
              bottom: ComposerDesktopViewport.narrowBottomBarOffset,
              height: _barExtent,
              child: Center(
                child: SizedBox(
                  height: _barExtent,
                  child: KeyedSubtree(
                    key: _barKey,
                    child: _surface(
                      anchor: widget.anchor,
                      child: Row(
                        key: const ValueKey('composer-format-row'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ...history,
                          if (history.isNotEmpty) _divider(Axis.horizontal),
                          _wrapFormatting(widget.emoji),
                          Flexible(
                            fit: FlexFit.loose,
                            child: _wrapFormatting(
                              FadingEdgeScrollView(
                                fadeLeft: true,
                                fadeRight: true,
                                fadePixels: 14,
                                child: SingleChildScrollView(
                                  key: const ValueKey(
                                    'composer-desktop-pinned-tools',
                                  ),
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: widget.tools,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          _divider(Axis.horizontal),
                          ...widget.controls,
                          if (widget.onExpandTools != null)
                            _wrapFormatting(_expand),
                        ],
                      ),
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
