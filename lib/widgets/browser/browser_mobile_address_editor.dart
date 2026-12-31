import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../common/search_capsule.dart';
import 'browser_layout.dart';
import 'browser_toolbar.dart';

/// 顶栏和展开编辑共用同一个输入节点，保留选区、组合输入与键盘连接。
class BrowserMobileAddressEditor extends StatefulWidget {
  const BrowserMobileAddressEditor({
    super.key,
    required this.active,
    required this.startPage,
    this.tablet = false,
    this.startSearchRect,
    required this.reveal,
    required this.expanded,
    required this.controller,
    required this.focus,
    required this.suggestions,
    required this.onCancel,
    required this.onToggleExpanded,
    required this.onSubmit,
  });

  final bool active, expanded, startPage, tablet;
  final Rect? startSearchRect;
  final Animation<double> reveal;
  final TextEditingController controller;
  final FocusNode focus;
  final Widget suggestions;
  final VoidCallback onCancel, onToggleExpanded;
  final ValueChanged<String> onSubmit;

  @override
  State<BrowserMobileAddressEditor> createState() =>
      _BrowserMobileAddressEditorState();
}

class _BrowserMobileAddressEditorState extends State<BrowserMobileAddressEditor>
    with TickerProviderStateMixin {
  late final _expansion = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
  );
  late final _panel = AnimationController(
    vsync: this,
    value: widget.active ? 1 : 0,
  );

  bool get _reduceMotion =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context);

  @override
  void didUpdateWidget(BrowserMobileAddressEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      final target = widget.active ? 1.0 : 0.0;
      // 起始页需要先给搜索框移入顶栏留出时间。
      final enterDuration = widget.startSearchRect == null ? 300 : 340;
      _panel.animateTo(
        target,
        duration: _reduceMotion
            ? Duration.zero
            : Duration(
                milliseconds:
                    ((widget.active ? enterDuration : 155) *
                            (target - _panel.value).abs())
                        .round(),
              ),
        // 入场时让下缘逐步加速，给系统键盘同时缩小可用高度留出空间。
        curve: widget.active && widget.startSearchRect != null
            ? const Interval(.32, 1, curve: Curves.easeInOutSine)
            : Curves.easeInOutSine,
      );
    }
    if (oldWidget.expanded != widget.expanded) {
      final target = widget.expanded ? 1.0 : 0.0;
      _expansion.animateTo(
        target,
        duration: _reduceMotion
            ? Duration.zero
            : Duration(
                milliseconds:
                    ((widget.expanded ? 265 : 225) *
                            (target - _expansion.value).abs())
                        .round(),
              ),
        curve: Curves.easeInOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _panel.dispose();
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final base = colors.surfaceContainerLow;
    final safe = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.reveal, _expansion, _panel]),
      builder: (context, _) {
        final reveal = widget.reveal.value;
        final surface = const Interval(
          0,
          .72,
          curve: Curves.easeOut,
        ).transform(reveal);
        return Offstage(
          offstage: !widget.active && reveal == 0,
          child: ExcludeFocus(
            excluding: !widget.active,
            child: TextFieldTapRegion(
              child: IgnorePointer(
                ignoring: !widget.active,
                child: ExcludeSemantics(
                  excluding: !widget.active,
                  child: AnnotatedRegion<SystemUiOverlayStyle>(
                    value: AdaptiveSurfaceColors.overlay(colors.surface, base),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // 平板让建议浮在网页上，展开输入时再连续过渡到全屏底色。
                        ModalBarrier(
                          key: const ValueKey('browser-address-scrim'),
                          color: widget.tablet
                              ? Color.lerp(
                                  theme.modalScrim.withValues(
                                    alpha: theme.modalScrim.a * surface,
                                  ),
                                  colors.surface.withValues(alpha: surface),
                                  _expansion.value,
                                )
                              : Color.lerp(
                                  base,
                                  colors.surface,
                                  _expansion.value,
                                )!.withValues(alpha: surface),
                          onDismiss: widget.onCancel,
                          semanticsLabel: context.l10n.common_cancel,
                        ),
                        // 状态栏和编辑栏共用同一底色，收放键盘、切换分屏时保持节点不变。
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: safe.top + SearchCapsule.editRowHeight,
                          child: IgnorePointer(
                            child: ColoredBox(
                              color: colors.surface.withValues(alpha: surface),
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.only(bottom: keyboard),
                          child: SafeArea(
                            child: LayoutBuilder(
                              builder: (context, bounds) =>
                                  _layoutEditor(context, bounds, safe),
                            ),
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
      },
    );
  }

  Widget _layoutEditor(
    BuildContext context,
    BoxConstraints bounds,
    EdgeInsets safe,
  ) {
    final reveal = widget.reveal.value;
    final t = _expansion.value;
    final compact =
        1 - const Interval(0, .5, curve: Curves.easeInOut).transform(t);
    final width = bounds.maxWidth;
    final height = bounds.maxHeight;
    const barHeight = SearchCapsule.editRowHeight;
    final inset = math.max(0.0, (width - browserAddressMaxWidth) / 2);
    final margin = inset + SearchCapsule.inset;
    // 与全局搜索共用输入框和关闭按钮的间隔，起始页飞入时保留独立定位。
    final trailing =
        FluxPageBar.searchFieldStart(context) - SearchCapsule.inset;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final target = Rect.fromLTWH(
      margin + (rtl ? trailing : 0),
      (barHeight - SearchCapsule.editHeight) / 2,
      math.max(0, width - margin * 2 - trailing),
      SearchCapsule.editHeight,
    );
    final source = widget.startSearchRect?.shift(Offset(-safe.left, -safe.top));
    // 网页从原位的域名框展开，起始页从按下的搜索框移入。
    final origin =
        source ??
        (widget.startPage
            ? target
            : Rect.fromCenter(
                center: Offset(
                  width / 2,
                  (widget.tablet
                          ? browserTabletToolbarHeight
                          : browserMobileToolbarHeight) /
                      2,
                ),
                width: browserAddressWidth(width, tablet: widget.tablet),
                height: browserMobileAddressHeight,
              ));
    final anchor = Rect.lerp(origin, target, reveal)!;
    final expanded = Rect.fromLTRB(
      margin,
      target.top,
      width - margin,
      math.max(target.bottom, height - 8),
    );
    final field = Rect.lerp(anchor, expanded, t)!;
    final suggestions = _panel.value;
    final listOpacity =
        1 - const Interval(0, .2, curve: Curves.easeOut).transform(t);
    final resizing = widget.expanded || t > 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 建议紧随搜索框下沿移动，保持列表的布局高度，避免露出被压住的半行。
        if ((widget.active || _panel.value > 0) && listOpacity > 0)
          Positioned(
            top:
                barHeight +
                (field.bottom - target.bottom) +
                (widget.tablet ? 4 : 0),
            left: inset,
            right: inset,
            height: math.max(
              0.0,
              height - barHeight - (widget.tablet ? 16 : 0),
            ),
            child: IgnorePointer(
              ignoring: resizing || suggestions == 0,
              child: ExcludeSemantics(
                excluding: resizing || suggestions == 0,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ClipRect(
                    key: const ValueKey('browser-address-panel-clip'),
                    clipper: _HistoryPanelClip(suggestions),
                    child: Opacity(
                      opacity: listOpacity,
                      child: RepaintBoundary(
                        child: ClipRSuperellipse(
                          borderRadius: context.shapes.borderRadius(
                            widget.tablet ? 20 : 0,
                          ),
                          clipBehavior: widget.tablet
                              ? Clip.antiAlias
                              : Clip.none,
                          child: widget.suggestions,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (compact > 0 && reveal > 0)
          PositionedDirectional(
            end: margin,
            top: 0,
            height: barHeight,
            child: IgnorePointer(
              ignoring: resizing,
              child: Opacity(
                opacity: compact * reveal,
                child: Center(
                  child: FluxBarActions(
                    child: FluxBarActionGroup.actions([
                      FluxIconButton(
                        key: const ValueKey('browser-cancel-address'),
                        icon: AppIcon(AppIcons.close),
                        label: context.l10n.common_close,
                        onPressed: widget.onCancel,
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        Positioned.fromRect(
          key: const ValueKey('browser-address-field'),
          rect: field,
          child: Opacity(
            opacity: source == null
                ? const Interval(
                    0,
                    .45,
                    curve: Curves.easeOut,
                  ).transform(reveal)
                : reveal == 0
                ? 0
                : 1,
            child: _field(context, field.height, compact, resizing),
          ),
        ),
      ],
    );
  }

  Widget _field(
    BuildContext context,
    double height,
    double compact,
    bool resizing,
  ) {
    final t = _expansion.value;
    final actions = const Interval(
      .55,
      .95,
      curve: Curves.easeInOut,
    ).transform(t);
    final send = widget.controller.text.trim().isEmpty
        ? null
        : () => widget.onSubmit(widget.controller.text);
    final progress = widget.startPage ? 1.0 : widget.reveal.value;
    final radius = context.shapes.borderRadius(
      math.min(height, SearchCapsule.editHeight) / 2 * (1 - t) + 16 * t,
    );
    return SearchCapsule(
      key: const ValueKey('browser-address-capsule'),
      hintOpacity: 0,
      editProgress: progress,
      // 文字向起始侧移动前先让出放大镜的区域。
      iconOpacity: const Interval(.625, 1).transform(compact),
      borderRadius: radius,
      editor: SearchCapsuleInputShell(
        height: height,
        progress: progress,
        borderRadius: radius,
        child: Column(
          children: [
            Expanded(
              child: BrowserAddressInput(
                controller: widget.controller,
                focus: widget.focus,
                expansion: t,
                textInset: const SearchCapsule().textInset(progress),
                toolbarVisibility: compact,
                toolbarInteractive: !resizing,
                onSubmit: widget.onSubmit,
              ),
            ),
            _controls(
              visibility: actions,
              interactive: widget.expanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: _expandedActions(context, send),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls({
    required double visibility,
    required bool interactive,
    required Widget child,
  }) => Offstage(
    offstage: visibility == 0,
    child: ClipRect(
      child: Align(
        heightFactor: visibility,
        child: IgnorePointer(
          ignoring: !interactive,
          child: ExcludeFocus(
            excluding: !interactive,
            child: ExcludeSemantics(
              excluding: !interactive,
              child: Opacity(opacity: visibility, child: child),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _expandedActions(BuildContext context, VoidCallback? send) {
    final l10n = context.l10n;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FluxIconButton(
                key: const ValueKey('browser-collapse-address'),
                label: l10n.webview_collapseEditor,
                onPressed: widget.onToggleExpanded,
                icon: AppIcon(AppIcons.collapse, size: 20),
              ),
              FluxIconButton(
                label: l10n.common_clear,
                onPressed: widget.controller.text.isEmpty
                    ? null
                    : widget.controller.clear,
                icon: AppIcon(AppIcons.close),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: widget.onCancel,
                child: Text(l10n.common_cancel),
              ),
              const SizedBox(width: 8),
              FluxButton(
                key: const ValueKey('browser-expanded-submit'),
                onPressed: send,
                child: Text(l10n.webview_go),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 保留面板的最终布局尺寸，只在绘制和命中测试时揭开实际可见的一段。
class _HistoryPanelClip extends CustomClipper<Rect> {
  const _HistoryPanelClip(this.progress);
  final double progress;

  @override
  Rect getApproximateClipRect(Size size) =>
      Rect.fromLTWH(0, 0, size.width, size.height * progress);

  @override
  Rect getClip(Size size) => getApproximateClipRect(size);

  @override
  bool shouldReclip(_HistoryPanelClip oldClipper) =>
      oldClipper.progress != progress;
}
