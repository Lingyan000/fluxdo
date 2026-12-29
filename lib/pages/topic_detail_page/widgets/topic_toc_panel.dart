import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit, ScrollDirection;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';
import '../controllers/topic_toc_controller.dart';

/// 正文左侧的目录大纲。展开和收起时，靠近正文的一侧保持固定。
class TopicTocSidePanel extends StatelessWidget {
  const TopicTocSidePanel({
    super.key,
    required this.controller,
    required this.visible,
    required this.onToggleVisible,
    required this.onEntryTap,
    required this.maxHeight,
  });

  final TopicTocController controller;
  final bool visible;
  final VoidCallback onToggleVisible;
  final ValueChanged<TocEntry> onEntryTap;
  final double maxHeight;

  static const double expandedWidth = 240;
  static const double collapsedWidth = 44;

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    return AnimatedContainer(
      duration: _tocMotion(context),
      curve: Curves.easeOutCubic,
      width: visible ? expandedWidth : collapsedWidth,
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: ClipRect(
        child: FluxSurface(
          kind: FluxSurfaceKind.clear,
          child: visible
              ? OverflowBox(
                  // 只裁剪宽度动画，面板高度取标题和列表的实际高度。
                  fit: OverflowBoxFit.deferToChild,
                  alignment: Alignment.topRight,
                  minWidth: expandedWidth,
                  maxWidth: expandedWidth,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        button: true,
                        expanded: true,
                        child: FluxTooltip(
                          message: context.l10n.topicDetail_tocCollapse,
                          child: FluxListRow(
                            onTap: onToggleVisible,
                            minHeight: collapsedWidth,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                            ),
                            shape: RoundedSuperellipseBorder(
                              borderRadius: context.shapes.borderRadius(8),
                            ),
                            title: _TocTitle(controller: controller),
                            trailing: AppIcon(
                              AppIcons.chevronLeft,
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      Flexible(
                        child: _TocTree(
                          controller: controller,
                          onEntryTap: onEntryTap,
                        ),
                      ),
                    ],
                  ),
                )
              : Align(
                  alignment: Alignment.topRight,
                  heightFactor: 1,
                  child: Semantics(
                    expanded: false,
                    child: FluxIconButton(
                      label: context.l10n.topicDetail_tocExpand,
                      onPressed: onToggleVisible,
                      icon: AppIcon(AppIcons.tableOfContents),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

Duration _tocMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 180);

class _TocTitle extends StatelessWidget {
  const _TocTitle({required this.controller});

  final TopicTocController controller;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(
          AppIcons.tableOfContents,
          size: 20,
          color: context.emphasis.accent,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            context.l10n.topicDetail_toc,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Text(
            '${controller.tocData?.flat.length ?? 0}',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// 正文两侧放不下大纲时从底栏上方打开目录。
class TopicTocFab extends StatelessWidget {
  const TopicTocFab({
    super.key,
    required this.controller,
    required this.onEntryTap,
  });

  final TopicTocController controller;
  final ValueChanged<TocEntry> onEntryTap;

  @override
  Widget build(BuildContext context) => FluxFloatingButton.small(
    heroTag: null,
    tooltip: context.l10n.topicDetail_toc,
    onPressed: () => showTocBottomSheet(
      context: context,
      controller: controller,
      onEntryTap: onEntryTap,
    ),
    child: AppIcon(AppIcons.tableOfContents, size: 22),
  );
}

Future<void> showTocBottomSheet({
  required BuildContext context,
  required TopicTocController controller,
  required ValueChanged<TocEntry> onEntryTap,
}) async {
  final entry = await showAppBottomSheet<TocEntry>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: FluxSwatches.transparent,
    showDragHandle: false,
    builder: (_) => _TocSheet(controller: controller),
  );
  if (entry != null && context.mounted) onEntryTap(entry);
}

class _TocSheet extends StatelessWidget {
  const _TocSheet({required this.controller});

  final TopicTocController controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // 短目录按内容收高。长目录预览保留原有的六成高度，切换档位不重建列表。
      final preview =
          constraints.maxHeight * .6 - MediaQuery.paddingOf(context).bottom;
      final listRoom = preview - FluxPageBar.standardHeight - 24;
      final count = controller.tocData?.flat.length ?? 0;
      final title = _TocTitle(controller: controller);
      Widget tree(
        BuildContext context,
        ScrollController? scroll,
        double topInset,
      ) => _TocTree(
        controller: controller,
        inSheet: true,
        topInset: topInset,
        scrollController: scroll,
        onEntryTap: (entry) => Navigator.of(context).pop(entry),
      );
      if (count * FluxSpacing.touchTarget <= listRoom) {
        return FluxSheetScaffold(
          titleWidget: title,
          contentPadding: EdgeInsets.zero,
          scrollBuilder: (ctx, topInset) => tree(ctx, null, topInset),
        );
      }
      return FluxResizableSheet.scrollable(
        title: title,
        minInitialHeight: preview.clamp(0.0, constraints.maxHeight),
        scrollBody: tree,
      );
    },
  );
}

/// 侧栏与弹层共用同一棵目录树，标题可换行，定位按条目索引进行。
class _TocTree extends StatefulWidget {
  const _TocTree({
    required this.controller,
    required this.onEntryTap,
    this.inSheet = false,
    this.topInset = 0,
    this.scrollController,
  });

  final TopicTocController controller;
  final ValueChanged<TocEntry> onEntryTap;
  final bool inSheet;
  final double topInset;
  final ScrollController? scrollController;

  @override
  State<_TocTree> createState() => _TocTreeState();
}

class _TocTreeState extends State<_TocTree> {
  final _list = ListController();
  TocData? _data;
  List<({TocEntry entry, int depth})> _items = const [];
  String? _activeId;

  @override
  void initState() {
    super.initState();
    _readController();
    widget.controller.addListener(_onTocChanged);
  }

  @override
  void didUpdateWidget(_TocTree oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTocChanged);
      widget.controller.addListener(_onTocChanged);
      _readController();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTocChanged);
    _list.dispose();
    super.dispose();
  }

  void _readController() {
    _activeId = widget.controller.activeHeadingId;
    final data = widget.controller.tocData;
    if (identical(data, _data)) return;
    _data = data;
    final items = <({TocEntry entry, int depth})>[];
    void walk(List<TocEntry> entries, int depth) {
      for (final entry in entries) {
        items.add((entry: entry, depth: depth));
        walk(entry.subItems, depth + 1);
      }
    }

    if (data != null) walk(data.tree, 0);
    _items = items;
  }

  void _onTocChanged() {
    final previous = _activeId;
    setState(_readController);
    // 弹层只在打开时定位，翻目录时不随正文移动。
    if (!widget.inSheet && _activeId != previous && _activeId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _followActive());
    }
  }

  int? get _activeIndex {
    if (_activeId == null) return null;
    final index = _items.indexWhere((item) => item.entry.id == _activeId);
    return index < 0 ? null : index;
  }

  void _followActive() {
    if (!mounted || !_list.isAttached) return;
    // 鼠标滚轮、拖动或惯性滚动期间，保留读者自行浏览的位置。
    if (_list.scrollPosition?.userScrollDirection != ScrollDirection.idle) {
      return;
    }
    final index = _activeIndex;
    if (index == null) return;
    final visible = _list.computeItemPositions();
    if (visible != null &&
        visible.any(
          (item) =>
              item.index == index &&
              item.itemLeadingEdge >= 0 &&
              item.itemTrailingEdge <= 1,
        )) {
      return;
    }
    _list.scrollToIndex(
      index,
      alignment: .35,
      duration: _tocMotion(context),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final inSheet = widget.inSheet;
    final sheetInset = widget.scrollController == null
        ? 16.0
        : FluxSpacing.small;
    return SuperListView.builder(
      key: ObjectKey(widget.controller),
      primary: false,
      controller: widget.scrollController,
      listController: _list,
      shrinkWrap: widget.scrollController == null,
      initialIndex: _activeIndex,
      initialAlignment: .35,
      padding: EdgeInsets.fromLTRB(
        inSheet ? sheetInset : 8,
        widget.topInset + 2,
        inSheet ? sheetInset : 4,
        inSheet ? 12 : 4,
      ),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final item = _items[index];
        return _TocTile(
          entry: item.entry,
          depth: item.depth,
          inSheet: inSheet,
          isActive: item.entry.id == _activeId,
          isAncestor: widget.controller.activeAncestorIds.contains(
            item.entry.id,
          ),
          onTap: () => widget.onEntryTap(item.entry),
        );
      },
    );
  }
}

class _TocTile extends StatelessWidget {
  const _TocTile({
    required this.entry,
    required this.depth,
    required this.inSheet,
    required this.isActive,
    required this.isAncestor,
    required this.onTap,
  });

  final TocEntry entry;
  final int depth;
  final bool inSheet;
  final bool isActive;
  final bool isAncestor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(8),
    );
    final selectedColor = context.emphasis.selected;
    final prominent = depth == 0 || isAncestor;
    final label = Text(
      entry.text,
      maxLines: inSheet ? null : 2,
      overflow: inSheet ? null : TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: isActive
            ? selectedColor
            : prominent
            ? scheme.onSurface
            : scheme.onSurfaceVariant,
        fontWeight: isActive || isAncestor
            ? FontWeight.w600
            : prominent
            ? FontWeight.w500
            : FontWeight.normal,
      ),
    );
    return Semantics(
      button: true,
      selected: isActive,
      child: FluxSurface(
        shape: shape,
        color: isActive
            ? selectedColor.withValues(alpha: .08)
            : FluxSwatches.transparent,
        child: FluxPressable(
          onTap: onTap,
          shape: shape,
          child: Stack(
            children: [
              PositionedDirectional(
                start: 1,
                top: isActive ? 5 : 0,
                bottom: isActive ? 5 : 0,
                width: isActive ? 3 : 1,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: isActive ? selectedColor : scheme.outlineVariant,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(2),
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: inSheet ? FluxSpacing.touchTarget : 36,
                ),
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    14.0 + depth * 14,
                    inSheet ? 10 : 6,
                    8,
                    inSheet ? 10 : 6,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    heightFactor: 1,
                    child: inSheet
                        ? label
                        : FluxTooltip(
                            message: entry.text,
                            excludeFromSemantics: true,
                            child: label,
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
