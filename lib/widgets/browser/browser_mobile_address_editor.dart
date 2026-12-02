import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import 'browser_layout.dart';
import 'browser_toolbar.dart';

/// 顶栏和展开编辑共用同一个输入节点，保留选区、组合输入与键盘连接。
class BrowserMobileAddressEditor extends StatefulWidget {
  const BrowserMobileAddressEditor({
    super.key,
    required this.active,
    required this.reveal,
    required this.expanded,
    required this.controller,
    required this.focus,
    required this.suggestions,
    required this.onCancel,
    required this.onToggleExpanded,
    required this.onSubmit,
  });

  final bool active, expanded;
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
      _panel.animateTo(
        target,
        duration: _reduceMotion
            ? Duration.zero
            : Duration(
                milliseconds:
                    ((widget.active ? 300 : 155) *
                            (target - _panel.value).abs())
                        .round(),
              ),
        // 入场时让下缘逐步加速，给系统键盘同时缩小可用高度留出空间。
        curve: widget.active ? Curves.easeInOutSine : Curves.easeInOut,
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
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: AnimatedBuilder(
        animation: Listenable.merge([widget.reveal, _expansion, _panel]),
        builder: (context, _) {
          final reveal = widget.reveal.value;
          final toolbarReveal = const Interval(
            .12,
            .72,
            curve: Curves.easeOut,
          ).transform(reveal);
          final t = _expansion.value;
          final resizing = widget.expanded || t > 0;
          final compactVisibility =
              1 - const Interval(0, .50, curve: Curves.easeInOut).transform(t);
          final suggestionsReveal = _panel.value * compactVisibility;
          final actionsVisibility = const Interval(
            .55,
            .95,
            curve: Curves.easeInOut,
          ).transform(t);
          return Offstage(
            offstage: !widget.active && reveal == 0,
            child: ExcludeFocus(
              excluding: !widget.active,
              child: TextFieldTapRegion(
                child: IgnorePointer(
                  ignoring: !widget.active,
                  child: ExcludeSemantics(
                    excluding: !widget.active,
                    child: Material(
                      type: MaterialType.transparency,
                      child: Stack(
                        children: [
                          // 系统状态栏和普通顶栏共用底色，遮罩只从页面内容开始。
                          Positioned.fill(
                            top:
                                MediaQuery.paddingOf(context).top +
                                browserMobileToolbarHeight,
                            child: ModalBarrier(
                              key: const ValueKey('browser-address-scrim'),
                              color: theme.colorScheme.scrim.withValues(
                                alpha: .16 * reveal,
                              ),
                              onDismiss: widget.onCancel,
                              semanticsLabel: l10n.common_cancel,
                            ),
                          ),
                          if (t > 0)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              height:
                                  MediaQuery.paddingOf(context).top +
                                  browserMobileToolbarHeight,
                              child: IgnorePointer(
                                child: ColoredBox(
                                  color: theme.colorScheme.scrim.withValues(
                                    alpha: .16 * reveal * t,
                                  ),
                                ),
                              ),
                            ),
                          SafeArea(
                            child: LayoutBuilder(
                              builder: (context, bounds) {
                                final width = bounds.maxWidth;
                                final height = bounds.maxHeight;
                                final contentWidth = math.min(
                                  width,
                                  browserAddressMaxWidth + 120,
                                );
                                final inset = (width - contentWidth) / 2;
                                final fieldWidth = math.min(
                                  width - 96,
                                  browserAddressMaxWidth -
                                      browserAddressGutter * 2,
                                );
                                final fieldLeft =
                                    width >= browserWideToolbarWidth
                                    ? (width - fieldWidth) / 2
                                    : 48.0;
                                final compact = Rect.fromLTWH(
                                  fieldLeft,
                                  8 + 5 * (1 - toolbarReveal),
                                  fieldWidth,
                                  48,
                                );
                                final expanded = Rect.fromLTRB(
                                  inset + 12,
                                  12,
                                  width - inset - 12,
                                  math.max(60, height - 12),
                                );
                                final fieldRect = Rect.lerp(
                                  compact,
                                  expanded,
                                  t,
                                )!;
                                final send =
                                    widget.controller.text.trim().isEmpty
                                    ? null
                                    : () => widget.onSubmit(
                                        widget.controller.text,
                                      );
                                return Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    // 确认搜索时先布局列表，入场期间复用同一棵内容子树。
                                    if ((widget.active || _panel.value > 0) &&
                                        compactVisibility > 0)
                                      Positioned(
                                        top: browserMobileToolbarHeight,
                                        left:
                                            (width -
                                                math.min(
                                                  width,
                                                  browserAddressMaxWidth,
                                                )) /
                                            2,
                                        right:
                                            (width -
                                                math.min(
                                                  width,
                                                  browserAddressMaxWidth,
                                                )) /
                                            2,
                                        bottom: 12,
                                        child: IgnorePointer(
                                          ignoring:
                                              resizing ||
                                              suggestionsReveal == 0,
                                          child: ExcludeSemantics(
                                            excluding:
                                                resizing ||
                                                suggestionsReveal == 0,
                                            child: Align(
                                              alignment: Alignment.topCenter,
                                              child: ClipRSuperellipse(
                                                key: const ValueKey(
                                                  'browser-address-panel-clip',
                                                ),
                                                clipper: _HistoryPanelClip(
                                                  suggestionsReveal,
                                                  context.shapes.radius(24),
                                                ),
                                                child: RepaintBoundary(
                                                  child: widget.suggestions,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    // 保持输入节点挂载，只改变它的约束。
                                    Positioned.fromRect(
                                      key: const ValueKey(
                                        'browser-address-field',
                                      ),
                                      rect: fieldRect,
                                      child: Opacity(
                                        opacity: toolbarReveal,
                                        child: ClipRSuperellipse(
                                          borderRadius: context.shapes
                                              .borderRadius(24 - 8 * t),
                                          child: InputFieldShell(
                                            key: const ValueKey(
                                              'browser-address-capsule',
                                            ),
                                            radius: 24 - 8 * t,
                                            color: theme
                                                .colorScheme
                                                .surfaceContainerLow,
                                            child: Column(
                                              children: [
                                                Expanded(
                                                  child: BrowserAddressInput(
                                                    controller:
                                                        widget.controller,
                                                    focus: widget.focus,
                                                    expansion: t,
                                                    toolbarVisibility:
                                                        compactVisibility,
                                                    toolbarInteractive:
                                                        !resizing,
                                                    onSubmit: widget.onSubmit,
                                                    trailing: Padding(
                                                      padding:
                                                          const EdgeInsets.only(
                                                            right: 4,
                                                          ),
                                                      child: _editorSizeButton(
                                                        context,
                                                        expanded: false,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                // 操作跟随输入框出现，隐藏时不能抢焦点或接收点击。
                                                Offstage(
                                                  offstage:
                                                      actionsVisibility == 0,
                                                  child: ClipRect(
                                                    child: Align(
                                                      heightFactor:
                                                          actionsVisibility,
                                                      child: IgnorePointer(
                                                        ignoring:
                                                            !widget.expanded ||
                                                            actionsVisibility ==
                                                                0,
                                                        child: ExcludeFocus(
                                                          excluding:
                                                              !widget
                                                                  .expanded ||
                                                              actionsVisibility ==
                                                                  0,
                                                          child: ExcludeSemantics(
                                                            excluding:
                                                                !widget
                                                                    .expanded ||
                                                                actionsVisibility ==
                                                                    0,
                                                            child: Opacity(
                                                              opacity:
                                                                  actionsVisibility,
                                                              child: Padding(
                                                                padding:
                                                                    const EdgeInsets.fromLTRB(
                                                                      8,
                                                                      0,
                                                                      8,
                                                                      8,
                                                                    ),
                                                                child:
                                                                    _expandedActions(
                                                                      context,
                                                                      send,
                                                                    ),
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
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (compactVisibility > 0)
                                      Positioned(
                                        left: compact.left - 48,
                                        right: width - compact.right - 48,
                                        top: compact.top,
                                        child: IgnorePointer(
                                          ignoring: resizing,
                                          child: ExcludeSemantics(
                                            excluding: resizing,
                                            child: Opacity(
                                              opacity:
                                                  compactVisibility *
                                                  toolbarReveal,
                                              child: TopBarIconScope(
                                                child: Row(
                                                  children: [
                                                    IconButton(
                                                      key: const ValueKey(
                                                        'browser-leading',
                                                      ),
                                                      tooltip:
                                                          l10n.common_cancel,
                                                      onPressed:
                                                          widget.onCancel,
                                                      icon: const Icon(
                                                        Symbols
                                                            .arrow_back_rounded,
                                                      ),
                                                    ),
                                                    const Spacer(),
                                                    IconButton(
                                                      tooltip: l10n.webview_go,
                                                      onPressed: send,
                                                      icon: const Icon(
                                                        Symbols
                                                            .arrow_forward_rounded,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                );
                              },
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
      ),
    );
  }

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
              _editorSizeButton(context, expanded: true),
              IconButton(
                tooltip: l10n.common_clear,
                onPressed: widget.controller.text.isEmpty
                    ? null
                    : widget.controller.clear,
                icon: const Icon(Symbols.close_rounded),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: widget.onCancel,
                child: Text(l10n.common_cancel),
              ),
              const SizedBox(width: 8),
              FilledButton(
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

  Widget _editorSizeButton(BuildContext context, {required bool expanded}) {
    final l10n = context.l10n;
    return IconButton(
      key: ValueKey(
        expanded ? 'browser-collapse-address' : 'browser-expand-address',
      ),
      tooltip: expanded
          ? l10n.webview_collapseEditor
          : l10n.webview_expandEditor,
      onPressed: widget.onToggleExpanded,
      icon: Icon(
        expanded
            ? Symbols.close_fullscreen_rounded
            : Symbols.open_in_full_rounded,
        size: 20,
      ),
    );
  }
}

/// 保留面板的最终布局尺寸，只在绘制和命中测试时揭开实际可见的一段。
class _HistoryPanelClip extends CustomClipper<RSuperellipse> {
  const _HistoryPanelClip(this.progress, this.radius);
  final double progress;
  final Radius radius;

  @override
  Rect getApproximateClipRect(Size size) =>
      Rect.fromLTWH(0, 0, size.width, size.height * progress);

  @override
  RSuperellipse getClip(Size size) => RSuperellipse.fromRectAndCorners(
    getApproximateClipRect(size),
    bottomLeft: radius,
    bottomRight: radius,
  );

  @override
  bool shouldReclip(_HistoryPanelClip oldClipper) =>
      oldClipper.progress != progress || oldClipper.radius != radius;
}
