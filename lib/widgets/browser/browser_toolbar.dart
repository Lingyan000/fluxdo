import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';

import '../../l10n/s.dart';
import '../../services/browser_navigation.dart';
import '../common/search_capsule.dart';
import 'browser_layout.dart';

class BrowserToolbar extends StatelessWidget implements PreferredSizeWidget {
  const BrowserToolbar({
    super.key,
    required this.title,
    required this.background,
    required this.onNew,
    required this.url,
    required this.startPage,
    required this.onAddressTap,
    required this.onMinimize,
    required this.onReload,
    required this.onHistory,
    required this.loading,
    required this.progress,
    this.tabletActions,
    required this.searchReveal,
    required this.editing,
  });
  final String title, url;
  final Color background;
  final VoidCallback onNew;
  final bool startPage, loading;
  final double progress;
  final ({
    BrowserNavigationActions navigation,
    Widget menu,
    bool bookmarked,
    VoidCallback onBookmark,
  })?
  tabletActions;
  final Animation<double> searchReveal;
  final bool editing;
  final VoidCallback onAddressTap, onReload, onHistory;
  final VoidCallback? onMinimize;

  @override
  Size get preferredSize => Size.fromHeight(
    tabletActions == null
        ? browserMobileToolbarHeight
        : browserTabletToolbarHeight,
  );

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final host = browserDisplayHost(url);
    final colors = theme.colorScheme;
    final display = host.isEmpty ? (title.isEmpty ? url : title) : host;
    final tablet = tabletActions;
    final large = tablet != null;
    final side = large ? browserTabletButton : browserMobileSideButton;
    final hit = BoxConstraints.tightFor(width: side, height: side);
    final radius = context.shapes.borderRadius(browserMobileAddressHeight / 2);
    final addressColor = SearchCapsule.backgroundOf(theme, 0);
    final leading = FluxIconButton(
      key: const ValueKey('browser-leading'),
      label: l10n.webview_minimize,
      onPressed: onMinimize,
      constraints: hit,
      icon: AppIcon(AppIcons.chevronDown, size: 24),
    );
    final history = FluxIconButton(
      label: l10n.myBrowser_history,
      onPressed: onHistory,
      constraints: hit,
      icon: AppIcon(AppIcons.history, size: 21),
    );
    final add = FluxIconButton(
      key: const ValueKey('browser-new-page'),
      label: l10n.webview_newPage,
      onPressed: onNew,
      constraints: hit,
      icon: AppIcon(AppIcons.add),
    );
    final refresh = FluxIconButton(
      label: loading ? l10n.webview_stopLoading : l10n.common_refresh,
      onPressed: onReload,
      constraints: hit,
      icon: AppIcon(loading ? AppIcons.close : AppIcons.reload, size: 21),
    );
    final displayField = FluxTooltip(
      message: title,
      child: FluxPressable(
        key: const ValueKey('browser-address-display'),
        semanticLabel: l10n.webview_editAddress,
        onTap: onAddressTap,
        quiet: FluxSearchSurface.useFor(context),
        borderRadius: radius,
        // 保持完整热区，只有域名的底色收窄。
        child: SizedBox(
          height: side,
          child: Center(
            child: FluxInputShell(
              key: const ValueKey('browser-address-capsule'),
              height: browserMobileAddressHeight,
              padding: EdgeInsets.symmetric(
                horizontal: large ? browserTabletButton : 14,
              ),
              radius: browserMobileAddressHeight / 2,
              color: addressColor,
              surfaceBuilder: FluxSearchSurface.useFor(context)
                  ? (_, child) => FluxSearchSurface(
                      backgroundColor: addressColor,
                      borderRadius: radius,
                      child: child,
                    )
                  : null,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppIcon(
                    Uri.tryParse(url)?.scheme == 'https'
                        ? AppIcons.topicClosed
                        : AppIcons.about,
                    size: 15,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      display,
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final Widget row;
    if (tablet != null) {
      final buttons = tablet.navigation.buttons(context, tablet: true);
      row = LayoutBuilder(
        builder: (context, bounds) {
          final width = bounds.maxWidth + browserTabletGutter * 2;
          return Row(
            children: [
              Expanded(child: Row(children: [leading, ...buttons.navigation])),
              if (!startPage)
                SizedBox(
                  width: browserAddressWidth(width, tablet: true),
                  height: side,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      displayField,
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: refresh,
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (startPage)
                      history
                    else if (width >= browserWideToolbarWidth)
                      FluxIconButton(
                        label: tablet.bookmarked
                            ? l10n.webview_removeBookmark
                            : l10n.webview_addBookmark,
                        constraints: hit,
                        icon: AppIcon(
                          AppIcons.bookmark,
                          fill: tablet.bookmarked ? 1 : 0,
                        ),
                        onPressed: tablet.onBookmark,
                      ),
                    add,
                    buttons.tabs,
                    tablet.menu,
                  ],
                ),
              ),
            ],
          );
        },
      );
    } else {
      row = Row(
        children: [
          leading,
          if (startPage) ...[
            const Spacer(),
            history,
            add,
          ] else ...[
            const SizedBox(width: browserMobileAddressGap),
            Expanded(child: displayField),
            const SizedBox(width: browserMobileAddressGap),
            refresh,
          ],
        ],
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AdaptiveSurfaceColors.overlay(background, background),
      child: AnimatedBuilder(
        animation: searchReveal,
        builder: (_, child) {
          final opacity =
              1 - const Interval(0, .34).transform(searchReveal.value);
          return Offstage(
            // 取消后立即恢复命中，不必等到退出动画把顶栏重新画出来。
            offstage: editing && opacity == 0,
            child: Opacity(opacity: opacity, child: child),
          );
        },
        child: FluxBarActions(
          child: Stack(
            fit: StackFit.expand,
            children: [
              SafeArea(
                bottom: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: large
                          ? double.infinity
                          : browserMobileToolbarMaxWidth,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: large
                            ? browserTabletGutter
                            : browserMobileSidePadding,
                      ),
                      child: row,
                    ),
                  ),
                ),
              ),
              if (!startPage &&
                  (loading ||
                      tablet == null ||
                      tablet.navigation.tabCount == 1))
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: loading
                      ? FluxLinearProgress(
                          value: progress.clamp(0.0, 1.0),
                          minHeight: 2,
                        )
                      : const FluxDivider(height: 1),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class BrowserAddressInput extends StatelessWidget {
  const BrowserAddressInput({
    super.key,
    required this.controller,
    required this.focus,
    required this.onSubmit,
    this.compact = false,
    this.searchIcon = false,
    this.expansion,
    this.textInset = 0,
    this.toolbarVisibility = 1,
    this.toolbarInteractive = true,
    this.onTap,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final ValueChanged<String> onSubmit;
  final bool compact, searchIcon;

  /// 移动端编辑框的放大进度。
  final double? expansion;
  final double textInset;
  final double toolbarVisibility;
  final bool toolbarInteractive;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final height = compact ? 36.0 : SearchCapsule.editHeight;
    final theme = FluxTheme.of(context);
    final mobile = expansion != null;
    // 收起途中提前切回横向滚动，视口继续变窄时才能跟随长网址末尾的光标。
    // 含换行的输入始终保留原文和选区。
    final multiline =
        mobile && (expansion! > .35 || controller.text.contains('\n'));
    final textStyle = compact
        ? theme.textTheme.bodyMedium!
        : theme.textTheme.bodyLarge!;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(textStyle.fontSize!) *
        (textStyle.height ?? 1.0);
    final inset = ((height - lineHeight) / 2).clamp(0.0, height / 2);
    final padding = mobile
        ? EdgeInsetsDirectional.fromSTEB(
            16 + (textInset - 16) * toolbarVisibility,
            inset + (16 - inset) * expansion!,
            12,
            inset,
          )
        : EdgeInsetsDirectional.only(
            start: searchIcon
                ? 0
                : compact
                ? 12
                : 16,
          );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (controller.text.isNotEmpty)
          TextFieldTapRegion(
            child: FluxIconButton(
              label: context.l10n.common_clear,
              constraints: BoxConstraints.tightFor(
                width: height,
                height: height,
              ),
              padding: EdgeInsets.zero,
              icon: AppIcon(
                AppIcons.cancelCircle,
                color: mobile ? theme.colorScheme.onSurfaceVariant : null,
                size: 20,
                fill: !mobile || FluxSearchSurface.useFor(context) ? 1 : 0,
              ),
              onPressed: () {
                controller.clear();
                focus.requestFocus();
              },
            ),
          )
        else
          SizedBox(width: 0, height: height),
      ],
    );
    final visible = toolbarVisibility > 0;
    return FluxTextField(
      key: const ValueKey('browser-address-input'),
      controller: controller,
      focusNode: focus,
      scrollPhysics: mobile ? _AddressViewportPhysics(focus) : null,
      maxLines: multiline ? null : 1,
      expands: multiline,
      // Android 关闭候选词会附加可见密码标记，地址和中文搜索共用网页输入模式。
      keyboardType: TextInputType.webSearch,
      textInputAction: TextInputAction.go,
      autocorrect: false,
      enableSuggestions: true,
      enableIMEPersonalizedLearning: false,
      textAlignVertical: mobile
          ? TextAlignVertical.top
          : TextAlignVertical.center,
      style: textStyle,
      decoration: FluxInputDecoration(
        hintText: context.l10n.webview_addressHint,
        hintMaxLines: mobile ? 1 : null,
        isDense: compact || mobile,
        // 从展开第一帧起固定首行，避免输入区增高时文字先下沉再跳回。
        alignLabelWithHint: mobile,
        contentPadding: padding,
        hintStyle: TextStyle(
          color: mobile
              ? theme.inputDecorationTheme.hintStyle?.color ??
                    theme.colors.secondary
              : theme.colorScheme.onSurfaceVariant,
        ),
        prefixIcon: searchIcon
            ? Padding(
                padding: const EdgeInsetsDirectional.only(start: 12, end: 9),
                child: AppIcon(AppIcons.magnifier, size: 16),
              )
            : null,
        prefixIconConstraints: searchIcon
            ? const BoxConstraints.tightFor(width: 37)
            : null,
        // 有无清空按钮时保持相同行高，首个字符不会改变光标位置。
        suffixIconConstraints: mobile
            ? const BoxConstraints()
            : BoxConstraints(minHeight: height),
        suffixIcon: !mobile
            ? actions
            : ClipRect(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  widthFactor: toolbarVisibility,
                  heightFactor: 1,
                  child: Offstage(
                    offstage: !visible,
                    child: ExcludeFocus(
                      excluding: !toolbarInteractive,
                      child: ExcludeSemantics(
                        excluding: !toolbarInteractive,
                        child: IgnorePointer(
                          ignoring: !toolbarInteractive,
                          child: Opacity(
                            opacity: toolbarVisibility,
                            child: actions,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ),
      onTap: onTap,
      onSubmitted: onSubmit,
    );
  }
}

/// 缩小视口时在布局阶段保住光标位置，避免上一帧先裁掉文字、下一帧才滚回来。
class _AddressViewportPhysics extends ScrollPhysics {
  const _AddressViewportPhysics(this.focus, {super.parent});

  final FocusNode focus;

  @override
  _AddressViewportPhysics applyTo(ScrollPhysics? ancestor) =>
      _AddressViewportPhysics(focus, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final fallback = super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
    if (!focus.hasFocus ||
        oldPosition.viewportDimension == newPosition.viewportDimension) {
      return fallback;
    }
    final editable = focus.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (editable == null || !editable.textEditingValue.selection.isValid) {
      return fallback;
    }
    final render = editable.renderEditable;
    // 布局期间只读取文本内的选区端点，不依赖祖先尚未完成的屏幕坐标变换。
    final selection = TextSelection.fromPosition(
      editable.textEditingValue.selection.extent,
    );
    final endpoint = render.getEndpointsForSelection(selection).single.point;
    final vertical = newPosition.axis == Axis.vertical;
    final length = vertical ? render.preferredLineHeight : render.cursorWidth;
    final center = vertical
        ? endpoint.dy - length / 2
        : endpoint.dx + length / 2;
    final viewport = newPosition.viewportDimension;
    final delta = length >= viewport
        ? center - viewport / 2
        : 0.0.clamp(center + length / 2 - viewport, center - length / 2);
    return (newPosition.pixels + delta).clamp(
      newPosition.minScrollExtent,
      newPosition.maxScrollExtent,
    );
  }
}

class BrowserNavigationActions {
  const BrowserNavigationActions({
    required this.canGoBack,
    required this.canGoForward,
    required this.startPage,
    required this.tabCount,
    required this.onBack,
    required this.onForward,
    required this.onHome,
    required this.onTabs,
    this.onBackHistory,
    this.onForwardHistory,
  });
  final bool canGoBack, canGoForward, startPage;
  final int tabCount;
  final VoidCallback onBack, onForward, onHome, onTabs;
  final ValueChanged<BuildContext>? onBackHistory, onForwardHistory;

  /// 保持两种布局的语义、长按历史和标签数量一致。
  ({List<Widget> navigation, Widget tabs}) buttons(
    BuildContext context, {
    required bool tablet,
  }) {
    final l10n = context.l10n;
    Widget item(
      String label,
      Widget icon,
      VoidCallback? action, {
      Key? key,
      bool selected = false,
      ValueChanged<BuildContext>? onHistory,
    }) {
      final button = FluxIconButton(
        key: key,
        label: label,
        tooltipTriggerMode: onHistory == null
            ? TooltipTriggerMode.longPress
            : TooltipTriggerMode.manual,
        onPressed: action,
        color: selected ? context.emphasis.selected : null,
        padding: EdgeInsets.zero,
        icon: ExcludeSemantics(child: icon),
      );
      final actionButton = Builder(
        builder: (anchor) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: onHistory == null ? null : () => onHistory(anchor),
          child: button,
        ),
      );
      return tablet
          ? SizedBox.square(dimension: browserTabletButton, child: actionButton)
          : Expanded(child: actionButton);
    }

    final buttons = <Widget>[
      item(
        l10n.webview_goBack,
        AppIcon(AppIcons.chevronLeft),
        canGoBack ? onBack : null,
        key: const ValueKey('browser-back'),
        onHistory: canGoBack ? onBackHistory : null,
      ),
      item(
        l10n.webview_goForward,
        AppIcon(AppIcons.chevronRight),
        canGoForward ? onForward : null,
        key: const ValueKey('browser-forward'),
        onHistory: canGoForward ? onForwardHistory : null,
      ),
      item(
        l10n.webview_startPage,
        AppIcon(AppIcons.home, fill: startPage ? 1 : 0),
        onHome,
        selected: startPage,
      ),
    ];
    final tabs = item(
      l10n.webview_minimizedCount(tabCount),
      SizedBox.square(
        dimension: 26,
        child: Stack(
          children: [
            AppIcon(AppIcons.tabs, size: 26),
            Positioned(
              left: 4,
              top: 10,
              width: 14,
              height: 11,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  tabCount.toString(),
                  textScaler: TextScaler.noScaling,
                  style: FluxTheme.of(context).textTheme.labelSmall
                      ?.copyWith(fontSize: 10, height: 1),
                ),
              ),
            ),
          ],
        ),
      ),
      onTabs,
      key: const ValueKey('browser-tabs-button'),
    );
    return (navigation: buttons, tabs: tabs);
  }
}

class BrowserBottomToolbar extends StatelessWidget {
  const BrowserBottomToolbar({
    super.key,
    required this.actions,
    required this.onMenu,
    this.menu,
  });
  final BrowserNavigationActions actions;
  final VoidCallback onMenu;
  final Widget? menu;

  @override
  Widget build(BuildContext context) {
    final buttons = actions.buttons(context, tablet: false);
    return BrowserActionBar(
      panel: menu,
      children: [
        ...buttons.navigation,
        buttons.tabs,
        Expanded(
          child: FluxIconButton(
            key: const ValueKey('browser-menu'),
            label: menu == null
                ? context.l10n.common_more
                : context.l10n.common_close,
            onPressed: onMenu,
            color: menu != null ? context.emphasis.selected : null,
            padding: EdgeInsets.zero,
            icon: AppIcon(menu == null ? AppIcons.menu : AppIcons.chevronDown),
          ),
        ),
      ],
    );
  }
}

/// 网页、起始页与标签管理共用同一条底边。只有面板向上展开，操作行保持原位。
class BrowserActionBar extends StatelessWidget {
  const BrowserActionBar({super.key, required this.children, this.panel});

  final List<Widget> children;
  final Widget? panel;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AdaptiveSurfaceColors.overlay(colors.surface, colors.surface),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (panel case final content?)
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: FluxSurface(
                  color: colors.surfaceContainerLow,
                  borderRadius: context.shapes
                      .borderRadius(24)
                      .copyWith(
                        bottomLeft: Radius.zero,
                        bottomRight: Radius.zero,
                      ),
                  clipBehavior: Clip.antiAlias,
                  child: SafeArea(top: false, bottom: false, child: content),
                ),
              ),
            ),
          FluxBarSurface(
            mode: FluxBarBackground.solid,
            color: colors.surface,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: colors.outlineVariant, width: 0),
                ),
              ),
              child: SafeArea(
                top: false,
                maintainBottomViewPadding: true,
                child: SizedBox(
                  width: double.infinity,
                  height: browserMobileBarHeight,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: children,
                        ),
                      ),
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

/// 菜单和最近关闭列表共用拖动区域，内部滚动手势仍交给列表。
class BrowserPullDownPanel extends StatefulWidget {
  const BrowserPullDownPanel({
    super.key,
    required this.animation,
    required this.handleKey,
    required this.onDismiss,
    required this.child,
    this.header,
  });

  final Animation<double> animation;
  final Key handleKey;
  final VoidCallback onDismiss;
  final Widget child;
  final Widget? header;

  @override
  State<BrowserPullDownPanel> createState() => _BrowserPullDownPanelState();
}

/// 手势释放时从当前高度继续退出，避免先等待路由动画追上拖动位置。
class _PanelProgress extends CompoundAnimation<double> {
  _PanelProgress(Animation<double> route, Animation<double> drag)
    : super(first: route, next: drag);

  @override
  double get value => first.value * next.value;
}

class _BrowserPullDownPanelState extends State<BrowserPullDownPanel>
    with SingleTickerProviderStateMixin {
  late final _drag = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 180),
  );
  final _content = GlobalKey();
  late final _route = CurvedAnimation(
    parent: widget.animation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final _progress = _PanelProgress(_route, _drag);
  bool _dragging = false;
  double get _height => _content.currentContext?.size?.height ?? 1;

  @override
  void dispose() {
    _route.dispose();
    _drag.dispose();
    super.dispose();
  }

  void _cancelDrag() {
    if (!_dragging) return;
    _dragging = false;
    _reset();
  }

  void _reset() => _drag.animateTo(
    1,
    duration: isReducedMotionEnabled(context) ? Duration.zero : null,
    curve: Curves.easeOutCubic,
  );

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    return SizeTransition(
      sizeFactor: _progress,
      alignment: Alignment.topCenter,
      child: Column(
        key: _content,
        mainAxisSize: MainAxisSize.min,
        children: [
          Listener(
            onPointerCancel: (_) => _cancelDrag(),
            child: GestureDetector(
              key: widget.handleKey,
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragStart: (_) {
                _drag.stop();
                _dragging = true;
              },
              onVerticalDragUpdate: (d) => _drag.value -= d.delta.dy / _height,
              onVerticalDragCancel: _cancelDrag,
              onVerticalDragEnd: (d) {
                if (!_dragging) return;
                _dragging = false;
                final velocity = d.primaryVelocity ?? 0;
                if (velocity > 520 || (_drag.value < .72 && velocity > -520)) {
                  widget.onDismiss();
                } else {
                  _reset();
                }
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Center(
                      child: Container(
                        width: 34,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colors.onSurfaceVariant.withValues(alpha: .35),
                          borderRadius: context.shapes.borderRadius(2),
                        ),
                      ),
                    ),
                  ),
                  ?widget.header,
                ],
              ),
            ),
          ),
          Flexible(child: widget.child),
        ],
      ),
    );
  }
}

/// 底栏与标签卡片共用横滑判定。卡片把纵向拖动留给外层列表。
class BrowserSwipeRegion extends StatelessWidget {
  const BrowserSwipeRegion({
    super.key,
    this.enabled = true,
    required this.child,
    required this.onHorizontalDragStart,
    required this.onHorizontalDragUpdate,
    required this.onHorizontalDragEnd,
    required this.onHorizontalDragCancel,
    this.onVerticalDragStart,
    this.onVerticalDragUpdate,
    this.onVerticalDragEnd,
    this.onVerticalDragCancel,
  });
  static const flingSpeed = 365.0;
  final bool enabled;
  final Widget child;
  final GestureDragStartCallback onHorizontalDragStart;
  final GestureDragUpdateCallback onHorizontalDragUpdate;
  final GestureDragEndCallback onHorizontalDragEnd;
  final GestureDragCancelCallback onHorizontalDragCancel;
  final GestureDragStartCallback? onVerticalDragStart;
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;
  final GestureDragCancelCallback? onVerticalDragCancel;

  @override
  Widget build(BuildContext context) {
    final settings = MediaQuery.gestureSettingsOf(context);
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        if (enabled)
          DirectionalHorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                DirectionalHorizontalDragGestureRecognizer
              >(
                DirectionalHorizontalDragGestureRecognizer.new,
                (gesture) => gesture
                  ..gestureSettings = settings
                  ..dragStartBehavior = DragStartBehavior.down
                  ..minFlingVelocity = flingSpeed
                  ..onStart = onHorizontalDragStart
                  ..onUpdate = onHorizontalDragUpdate
                  ..onEnd = onHorizontalDragEnd
                  ..onCancel = onHorizontalDragCancel,
              ),
        if (enabled && onVerticalDragStart != null)
          VerticalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                VerticalDragGestureRecognizer
              >(
                VerticalDragGestureRecognizer.new,
                (gesture) => gesture
                  ..gestureSettings = settings
                  ..dragStartBehavior = DragStartBehavior.down
                  ..onStart = onVerticalDragStart
                  ..onUpdate = onVerticalDragUpdate
                  ..onEnd = onVerticalDragEnd
                  ..onCancel = onVerticalDragCancel,
              ),
      },
      child: child,
    );
  }
}
