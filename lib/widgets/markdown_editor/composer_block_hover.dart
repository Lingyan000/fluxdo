import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerHoverEvent;
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import 'composer_object_adapter.dart';
import 'composer_elements.dart';
import 'composer_object_surface.dart';

/// A single gutter follows block identity, never the pointer's line within it.
/// The same control stays mounted while its anchored menu opens and closes.
class ComposerBlockHover extends StatefulWidget {
  const ComposerBlockHover({
    super.key,
    required this.editor,
    required this.contentActions,
    required this.focusNode,
    required this.onMenu,
    required this.onPicker,
    required this.topInset,
    required this.bottomInset,
    required this.desktop,
    required this.child,
  });
  static const expandedControlWidth = 840.0;

  /// 桌面端正文左侧的把手栏。编辑页顶栏的返回键也放在这一栏里（见
  /// ComposerPageGrid），所以最窄也要放得下 48 的返回键胶囊加两侧留白
  static double gutterFor(double width, {required bool desktop}) => desktop
      ? 64 + 20 * ((width - 640) / (expandedControlWidth - 640)).clamp(0.0, 1.0)
      : 64;

  final EditorState editor;
  final FluxdoEditorContentActions contentActions;
  final FocusNode focusNode;
  final Future<void> Function(EditorObjectTarget, Rect) onMenu;
  final Future<void> Function(EditorObjectTarget, Rect) onPicker;
  final double topInset;
  final double bottomInset;
  final bool desktop;
  final Widget child;
  @override
  State<ComposerBlockHover> createState() => _ComposerBlockHoverState();
}

class _BlockHandleSnapshot {
  const _BlockHandleSnapshot({
    required this.target,
    required this.localRect,
    required this.anchorLeft,
    required this.revision,
  });

  final EditorObjectTarget target;
  final Rect localRect;
  final double anchorLeft;
  final int revision;

  @override
  bool operator ==(Object other) =>
      other is _BlockHandleSnapshot &&
      other.target == target &&
      other.localRect == localRect &&
      other.anchorLeft == anchorLeft &&
      other.revision == revision;

  @override
  int get hashCode => Object.hash(target, localRect, anchorLeft, revision);
}

class _ComposerBlockHoverState extends State<ComposerBlockHover> {
  final _root = GlobalKey();
  _BlockHandleSnapshot? _hover;
  _BlockHandleSnapshot? _active;
  _BlockHandleSnapshot? _menuTarget;
  Animation<double>? _routeAnimation;
  Rect? _handleLocal;
  Rect? _visibleLocal;
  Size? _lastViewportSize;
  bool _scheduled = false;
  bool _dragging = false;
  bool _pressingHandle = false;

  @override
  void initState() {
    super.initState();
    widget.editor.addListener(_changed);
    widget.focusNode.addListener(_changed);
    _scheduleRefresh();
  }

  @override
  void didUpdateWidget(ComposerBlockHover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editor != widget.editor) {
      oldWidget.editor.removeListener(_changed);
      widget.editor.addListener(_changed);
      _hover = null;
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_changed);
      widget.focusNode.addListener(_changed);
    }
    _scheduleRefresh();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.sizeOf(context);
    _bindRouteAnimation(ModalRoute.of(context)?.animation);
    _scheduleRefresh();
  }

  @override
  void dispose() {
    _bindRouteAnimation(null);
    widget.editor.removeListener(_changed);
    widget.focusNode.removeListener(_changed);
    super.dispose();
  }

  void _bindRouteAnimation(Animation<double>? animation) {
    if (_routeAnimation == animation) return;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = animation;
    _routeAnimation?.addStatusListener(_onRouteAnimationStatus);
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _scheduleRefresh();
    }
  }

  void _changed() {
    if (_menuTarget == null) _hover = null;
    _scheduleRefresh();
  }

  RenderBox? _rootBox() {
    final box = _root.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  /// 将编辑器返回的全局坐标即时折算到 `_root` 局部坐标系，
  /// 抵消外层路由转场缩放（如 `ModalComposerPageRoute`）导致的跨帧偏移。
  Rect? _toLocalRect(Rect globalRect) {
    final box = _rootBox();
    if (box == null) return null;
    final transform = box.getTransformTo(null);
    if (transform.determinant().abs() < 1e-6) return null;
    final topLeft = box.globalToLocal(globalRect.topLeft);
    if (!topLeft.dx.isFinite || !topLeft.dy.isFinite) return null;
    return topLeft & globalRect.size;
  }

  _BlockHandleSnapshot? _snapshot(EditorObjectTarget target) {
    final object = resolveEditorObject(widget.editor, target);
    if (object == null) return null;
    // A standalone image has image commands; mixed text keeps paragraph commands.
    if (target is EditorBlockTarget && object.block is TextBlock) {
      final block = object.block as TextBlock;
      if (block.content.length == 1 && block.content.atoms[0] is ImageRun) {
        target = EditorImageTarget(
          block.id,
          0,
          (block.content.atoms[0] as ImageRun).src,
        );
      }
    }
    final globalRect = widget.contentActions.objectBounds(target);
    if (globalRect == null) return null;
    final localRect = _toLocalRect(globalRect);
    if (localRect == null) return null;
    // 桌面端嵌套容器内的块把手对齐最外层容器左缘（即编辑区统一 gutter），
    // 避免叠加容器缩进后盖住左侧竖条或边框。
    var anchorLeft = localRect.left;
    final block = object.block;
    if (widget.desktop && block.containers.isNotEmpty) {
      final outer = widget.contentActions.objectBounds(
        EditorContainerTarget(block.id, block.containers.first.groupId),
      );
      final outerLocal = outer == null ? null : _toLocalRect(outer);
      if (outerLocal != null) {
        anchorLeft = math.min(anchorLeft, outerLocal.left);
      }
    }
    return _BlockHandleSnapshot(
      target: target,
      localRect: localRect,
      anchorLeft: anchorLeft,
      revision: widget.editor.docRevision,
    );
  }

  void _scheduleRefresh() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _BlockHandleSnapshot? active;
      final object = widget.contentActions.objectSelection;
      final caret = widget.editor.selection;
      if (object != null) {
        active = _snapshot(object.target);
      } else if (widget.focusNode.hasFocus &&
          caret != null &&
          caret.isCollapsed) {
        active = _snapshot(EditorBlockTarget(caret.extent.blockId));
      }
      final hover = _hover == null ? null : _snapshot(_hover!.target);
      if (active != _active || hover != _hover) {
        setState(() {
          _active = active;
          _hover = hover;
        });
      }
    });
  }

  void _onHover(PointerHoverEvent event) {
    if (!widget.desktop ||
        event.kind != PointerDeviceKind.mouse ||
        _menuTarget != null ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final localPoint = event.localPosition;
    if (_visibleLocal?.contains(localPoint) != true) return;
    if (_handleLocal?.contains(localPoint) == true) return;
    final old = _hover ?? _active;
    // Preserve the child paragraph while crossing its gutter inside a container.
    if (old != null &&
        _handleLocal != null &&
        localPoint.dx < old.localRect.left &&
        old.localRect.expandToInclude(_handleLocal!).contains(localPoint)) {
      return;
    }
    final hit = widget.contentActions.blockAt(event.position, leadingSlop: 144);
    final next = hit == null ? null : _snapshot(hit.target);
    if (next != _hover) setState(() => _hover = next);
  }

  Future<void> _open(
    _BlockHandleSnapshot target,
    Rect anchor, {
    required bool picker,
  }) async {
    if (_menuTarget != null) return;
    setState(() => _menuTarget = target);
    try {
      await (picker ? widget.onPicker : widget.onMenu)(target.target, anchor);
    } finally {
      if (mounted) {
        setState(() {
          _menuTarget = null;
          _hover = null;
        });
        _scheduleRefresh();
      }
    }
  }

  static const List<double> _headingScale = [2.0, 1.5, 1.17, 1.0, 0.83, 0.67];
  static const List<double> _headingMargin = [0.67, 0.83, 1.0, 1.33, 1.67, 2.33];

  /// 计算左侧块操作胶囊相对于块顶缘的纵坐标偏移：
  /// 普通段落保持 4px 贴齐；标题块按字号倍率与上边距居中对齐首行文字视觉中线。
  static double _handleTopOffset(
    BuildContext context,
    EditorBlock? block,
    double handleSize,
  ) {
    if (block is! TextBlock || !block.isHeading) return 4.0;
    final level = block.headingLevel.clamp(1, 6);
    final baseFontSize = Theme.of(context).textTheme.bodyLarge?.fontSize ?? 16.0;
    final scaledEm = MediaQuery.textScalerOf(context).scale(baseFontSize);
    final topMargin = baseFontSize * _headingMargin[level - 1] / 2;
    final firstLineHeight = scaledEm * _headingScale[level - 1] * 1.2;
    final firstLineCenter = 4.0 + topMargin + firstLineHeight / 2;
    return math.max(4.0, firstLineCenter - handleSize / 2);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final viewportSize = bounds.biggest;
      if (_lastViewportSize != null && _lastViewportSize != viewportSize) {
        _scheduleRefresh();
      }
      _lastViewportSize = viewportSize;
      final visible = Rect.fromLTRB(
        8,
        widget.topInset + 8,
        bounds.maxWidth - 8,
        bounds.maxHeight - widget.bottomInset - 8,
      );
      _visibleLocal = visible;
      final target = _menuTarget ?? _hover ?? _active;
      final object = target == null
          ? null
          : resolveEditorObject(widget.editor, target.target);
      final block = object?.block;
      final empty =
          target?.target is EditorBlockTarget &&
          block is TextBlock &&
          block.content.length == 0;
      final rect = target?.localRect;
      final anchorLeft = target?.anchorLeft;
      final size = widget.desktop ? 32.0 : 48.0;
      final compact =
          widget.desktop &&
          bounds.maxWidth < ComposerBlockHover.expandedControlWidth;
      final canChangeType =
          target?.target is EditorBlockTarget &&
          block is TextBlock &&
          object?.image == null;
      final splitControls = canChangeType && !compact;
      final width = empty || compact ? size : size * 2;
      final show =
          !_dragging &&
          object != null &&
          rect != null &&
          anchorLeft != null &&
          (widget.desktop || empty) &&
          rect.overlaps(visible) &&
          anchorLeft >= width + 16 &&
          visible.height >= size;
      // Anchor to the block's first line; only clamp while its top is offscreen.
      final topOffset = _handleTopOffset(context, block, size);
      final handle = show
          ? Rect.fromLTWH(
              anchorLeft - width - 8,
              (rect.top + topOffset).clamp(visible.top, visible.bottom - size),
              width,
              size,
            )
          : null;
      _handleLocal = handle;
      final label = object == null
          ? ''
          : ComposerObjectAdapter.forObject(object).label;
      final colors = Theme.of(context).colorScheme;
      Widget button({
        required Key key,
        required String tooltip,
        required Widget icon,
        required bool picker,
      }) => Builder(
        builder: (buttonContext) => IconButton(
          key: key,
          tooltip: tooltip,
          style: IconButton.styleFrom(
            minimumSize: Size.square(size),
            maximumSize: Size.square(size),
            padding: const EdgeInsets.all(5),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(6),
            ),
            foregroundColor: picker ? colors.primary : colors.onSurfaceVariant,
          ),
          onPressed: target == null
              ? null
              : () {
                  final buttonBox =
                      buttonContext.findRenderObject() as RenderBox;
                  _open(
                    target,
                    buttonBox.localToGlobal(Offset.zero) & buttonBox.size,
                    picker: picker,
                  );
                },
          icon: icon,
        ),
      );
      Widget unifiedMenuButton() => Builder(
        builder: (buttonContext) => Tooltip(
          message: '$label操作',
          child: TextButton(
            key: const ValueKey('composer-block-hover-select'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.standard,
              minimumSize: Size(width, size),
              maximumSize: Size(width, size),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: colors.onSurfaceVariant,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(7),
              ),
            ),
            onPressed: target == null
                ? null
                : () {
                    final buttonBox =
                        buttonContext.findRenderObject() as RenderBox;
                    _open(
                      target,
                      buttonBox.localToGlobal(Offset.zero) & buttonBox.size,
                      picker: false,
                    );
                  },
            child: ExcludeSemantics(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _BlockTypeIcon(object: object),
                  if (!compact)
                    const Icon(Icons.drag_indicator_rounded, size: 20),
                ],
              ),
            ),
          ),
        ),
      );
      return MouseRegion(
        key: _root,
        onHover: _onHover,
        onExit: (_) {
          if (_hover != null && _menuTarget == null) {
            setState(() => _hover = null);
          }
        },
        child: Listener(
          onPointerDown: (event) {
            _pressingHandle =
                _handleLocal?.contains(event.localPosition) == true;
            if (!_pressingHandle && _hover != null) {
              setState(() => _hover = null);
            }
          },
          onPointerMove: (_) {
            if (!_pressingHandle && !_dragging) {
              setState(() => _dragging = true);
            }
          },
          onPointerUp: (_) {
            _pressingHandle = false;
            if (_dragging) setState(() => _dragging = false);
          },
          onPointerCancel: (_) {
            _pressingHandle = false;
            if (_dragging) setState(() => _dragging = false);
          },
          child: NotificationListener<Notification>(
            onNotification: (notification) {
              if (notification is ScrollUpdateNotification ||
                  notification is ScrollMetricsNotification) {
                _scheduleRefresh();
              }
              return false;
            },
            child: Stack(
              children: [
                Positioned.fill(child: widget.child),
                Positioned.fromRect(
                  key: const ValueKey('composer-block-hover-handle-position'),
                  rect: handle ?? Rect.fromLTWH(0, 0, width, size),
                  child: Visibility(
                    visible: handle != null,
                    maintainState: true,
                    child: GestureDetector(
                      onSecondaryTapUp: target == null
                          ? null
                          : (details) => _open(
                              target,
                              details.globalPosition & Size.zero,
                              picker: false,
                            ),
                      child: TextFieldTapRegion(
                        child: ComposerObjectSurface(
                          key: const ValueKey('composer-block-control-surface'),
                          compact: true,
                          radius: 8,
                          child: Material(
                            color: _menuTarget != null
                                ? colors.primary.withValues(alpha: .12)
                                : Colors.transparent,
                            child: Row(
                              children: [
                                if (empty)
                                  button(
                                    key: const ValueKey('composer-block-add'),
                                    tooltip: '添加块',
                                    icon: const Icon(
                                      Icons.add_rounded,
                                      size: 22,
                                    ),
                                    picker: true,
                                  )
                                else if (!splitControls)
                                  unifiedMenuButton()
                                else ...[
                                  button(
                                    key: const ValueKey('composer-block-type'),
                                    tooltip: '切换$label类型',
                                    icon: _BlockTypeIcon(object: object),
                                    picker: true,
                                  ),
                                  button(
                                    key: const ValueKey(
                                      'composer-block-hover-select',
                                    ),
                                    tooltip: '$label操作',
                                    icon: const Icon(
                                      Icons.drag_indicator_rounded,
                                      size: 20,
                                    ),
                                    picker: false,
                                  ),
                                ],
                              ],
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
      );
    },
  );
}

class _BlockTypeIcon extends StatelessWidget {
  const _BlockTypeIcon({required this.object});
  final ResolvedEditorObject? object;
  @override
  Widget build(BuildContext context) {
    final object = this.object;
    if (object == null) return const Icon(Icons.title_rounded, size: 20);
    final block = object.block;
    if (object.target is EditorBlockTarget &&
        block is TextBlock &&
        block.isHeading) {
      return Text(
        'H${block.headingLevel}',
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      );
    }
    final icon = object.image != null
        ? Icons.image_outlined
        : switch (object.frame) {
            DetailsFrame() => Icons.expand_more_rounded,
            QuoteFrame() || QuoteCardFrame() => Icons.format_quote_rounded,
            CalloutFrame() => Icons.info_outline_rounded,
            TocFrame() => ComposerElement.toc.icon,
            ExcerptFrame() => Icons.short_text_rounded,
            SpoilerFrame() => Icons.blur_on_rounded,
            null => switch (block) {
              TextBlock(:final isListItem, :final ordered) when isListItem =>
                ordered
                    ? Icons.format_list_numbered_rounded
                    : Icons.format_list_bulleted_rounded,
              TextBlock() => Icons.title_rounded,
              IslandBlock(:final node) => switch (node) {
                ParagraphNode() || HeadingNode() => Icons.title_rounded,
                ListNode() => Icons.format_list_bulleted_rounded,
                BlockquoteNode() ||
                QuoteCardNode() => Icons.format_quote_rounded,
                SpoilerBlockNode() => Icons.blur_on_rounded,
                OneboxNode() => Icons.link_rounded,
                CalloutNode() => Icons.info_outline_rounded,
                DetailsNode() => Icons.expand_more_rounded,
                ImageGridNode(:final mode) =>
                  mode == ImageGridMode.carousel
                      ? Icons.view_carousel_outlined
                      : Icons.grid_view_rounded,
                TableNode() => Icons.table_chart_outlined,
                PluginBlockNode(:final kind) => kind.icon,
                CodeBlockNode(:final isMermaid, :final graphvizEngine) =>
                  isMermaid || graphvizEngine != null
                      ? Icons.account_tree_outlined
                      : Icons.code_rounded,
                HorizontalRuleNode() => Icons.horizontal_rule_rounded,
                BlankLineNode() => Icons.space_bar_rounded,
                FootnotesSectionNode() => Icons.superscript_rounded,
                VideoNode() || LazyVideoNode() => Icons.videocam_outlined,
                AudioNode(:final voice) =>
                  voice ? Icons.mic_rounded : Icons.audiotrack_rounded,
                IframeNode() => Icons.web_asset_rounded,
                PolicyNode() => Icons.fact_check_outlined,
                MathBlockNode() => Icons.functions_rounded,
                SvgNode() => Icons.draw_outlined,
                PollNode() => Icons.poll_outlined,
                ChatTranscriptNode() => Icons.forum_outlined,
                DefinitionListNode() => Icons.menu_book_outlined,
              },
            },
          };
    return Icon(icon, size: 20);
  }
}
