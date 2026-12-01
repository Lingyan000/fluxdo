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
    required this.expanded,
    required this.controller,
    required this.focus,
    required this.suggestions,
    required this.onCancel,
    required this.onToggleExpanded,
    required this.onSubmit,
  });

  final bool active, expanded;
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
  late final _reveal = AnimationController(
    vsync: this,
    value: widget.active ? 1 : 0,
  );
  late final _expansion = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
  );

  bool get _reduceMotion =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context);

  @override
  void didUpdateWidget(BrowserMobileAddressEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _reveal.animateTo(
        widget.active ? 1 : 0,
        duration: _reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
      );
    }
    if (oldWidget.expanded != widget.expanded) {
      _expansion.animateTo(
        widget.expanded ? 1 : 0,
        duration: _reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeInOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return AnimatedBuilder(
      animation: Listenable.merge([_reveal, _expansion]),
      builder: (context, _) {
        final t = _expansion.value;
        final multiline = widget.expanded || t > 0;
        final compactVisibility = 1 - const Interval(0, .5).transform(t);
        final actionsVisibility = const Interval(.65, 1).transform(t);
        return Offstage(
          offstage: !widget.active && _reveal.value == 0,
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
                        Positioned.fill(
                          child: ModalBarrier(
                            key: const ValueKey('browser-address-scrim'),
                            color: theme.colorScheme.scrim.withValues(
                              alpha: .16 * _reveal.value,
                            ),
                            onDismiss: widget.onCancel,
                            semanticsLabel: l10n.common_cancel,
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
                              final fieldLeft = width >= browserWideToolbarWidth
                                  ? (width - fieldWidth) / 2
                                  : 48.0;
                              final compact = Rect.fromLTWH(
                                fieldLeft,
                                8,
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
                              final send = widget.controller.text.trim().isEmpty
                                  ? null
                                  : () =>
                                        widget.onSubmit(widget.controller.text);
                              return Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (compactVisibility > 0)
                                    Positioned(
                                      top: 66,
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
                                        ignoring: multiline,
                                        child: ExcludeSemantics(
                                          excluding: multiline,
                                          child: Align(
                                            alignment: Alignment.topCenter,
                                            child: ClipRSuperellipse(
                                              key: const ValueKey(
                                                'browser-address-panel-clip',
                                              ),
                                              borderRadius: BorderRadius.only(
                                                bottomLeft: context.shapes
                                                    .radius(24),
                                                bottomRight: context.shapes
                                                    .radius(24),
                                              ),
                                              child: Align(
                                                heightFactor:
                                                    _reveal.value *
                                                    compactVisibility,
                                                alignment: Alignment.topCenter,
                                                child: widget.suggestions,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (compactVisibility > 0)
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      top: 0,
                                      height: 66,
                                      child: Opacity(
                                        opacity: compactVisibility,
                                        child: ColoredBox(
                                          color: theme.colorScheme.surface,
                                        ),
                                      ),
                                    ),
                                  // 保持输入节点挂载，只改变它的约束。
                                  Positioned.fromRect(
                                    key: const ValueKey(
                                      'browser-address-field',
                                    ),
                                    rect: fieldRect,
                                    child: ClipRSuperellipse(
                                      borderRadius: context.shapes.borderRadius(
                                        24 - 8 * t,
                                      ),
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
                                                controller: widget.controller,
                                                focus: widget.focus,
                                                expanded: multiline,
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
                                              offstage: actionsVisibility == 0,
                                              child: ClipRect(
                                                child: Align(
                                                  heightFactor:
                                                      actionsVisibility,
                                                  child: IgnorePointer(
                                                    ignoring:
                                                        !widget.expanded ||
                                                        actionsVisibility == 0,
                                                    child: ExcludeFocus(
                                                      excluding:
                                                          !widget.expanded ||
                                                          actionsVisibility ==
                                                              0,
                                                      child: ExcludeSemantics(
                                                        excluding:
                                                            !widget.expanded ||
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
                                  if (compactVisibility > 0)
                                    Positioned(
                                      left: compact.left - 48,
                                      right: width - compact.right - 48,
                                      top: 8,
                                      child: IgnorePointer(
                                        ignoring: multiline,
                                        child: ExcludeSemantics(
                                          excluding: multiline,
                                          child: Opacity(
                                            opacity: compactVisibility,
                                            child: TopBarIconScope(
                                              child: Row(
                                                children: [
                                                  IconButton(
                                                    key: const ValueKey(
                                                      'browser-leading',
                                                    ),
                                                    tooltip: l10n.common_cancel,
                                                    onPressed: widget.onCancel,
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
