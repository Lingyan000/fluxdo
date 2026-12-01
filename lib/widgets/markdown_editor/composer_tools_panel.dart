import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../common/fading_edge_scroll_view.dart';
import 'composer_chrome.dart';
import 'composer_tool_action.dart';
import 'composer_tool_cell.dart';
import 'composer_tools_anchor.dart';
export 'composer_tool_action.dart';

/// 工具属于浮岛的展开态，不推路由、不创建另一个表面。
Future<bool> showComposerTools(
  BuildContext context,
  List<ComposerToolAction> actions, {
  ComposerToolsAnchor? anchor,
  List<String> pinnedIds = const [],
}) async {
  if (anchor == null) return false;
  final release = ComposerChromeScope.maybeOf(context)?.hold();
  ComposerToolAction? picked;
  try {
    picked = await anchor.expand(actions, pinnedIds);
  } finally {
    release?.call();
  }
  if (!context.mounted || picked == null || !picked.enabled) return false;
  picked.run();
  return true;
}

class ComposerExpandedTools extends StatefulWidget {
  const ComposerExpandedTools({
    super.key,
    required this.anchor,
    this.filterQuery = '',
    this.showBottomDivider = false,
    this.onCollapseStart,
    this.onCollapseUpdate,
    this.onCollapseEnd,
    this.onCollapseCancel,
  });
  final ComposerToolsAnchor anchor;
  final String filterQuery;
  final bool showBottomDivider;
  final GestureDragStartCallback? onCollapseStart;

  /// 返回未被面板消耗的距离，用于反向还原后继续滚动工具列表。
  final double Function(double delta)? onCollapseUpdate;
  final ValueChanged<double>? onCollapseEnd;
  final VoidCallback? onCollapseCancel;
  @override
  State<ComposerExpandedTools> createState() => _ComposerExpandedToolsState();
}

class _ComposerExpandedToolsState extends State<ComposerExpandedTools> {
  final _scroll = ScrollController();
  bool _pulling = false;
  late final _physics = _ToolsPullPhysics(
    pulling: () => _pulling,
    updatePull: _updatePull,
    parent: const AlwaysScrollableScrollPhysics(),
  );

  double _updatePull(double delta) {
    final remaining = widget.onCollapseUpdate!(delta);
    if (delta < 0 && remaining < -.01) {
      _pulling = false;
      widget.onCollapseEnd?.call(0);
      return remaining;
    }
    return 0;
  }

  void _cancelPull() {
    if (!_pulling) return;
    _pulling = false;
    widget.onCollapseCancel?.call();
  }

  bool _onScroll(ScrollNotification notification) {
    if (widget.onCollapseUpdate == null || notification.depth != 0) {
      return false;
    }
    if (notification is OverscrollNotification &&
        notification.dragDetails != null &&
        notification.overscroll < 0 &&
        notification.metrics.pixels <=
            notification.metrics.minScrollExtent + .5 &&
        !_pulling) {
      final details = notification.dragDetails!;
      _pulling = true;
      widget.onCollapseStart?.call(
        DragStartDetails(
          sourceTimeStamp: details.sourceTimeStamp,
          globalPosition: details.globalPosition,
          localPosition: details.localPosition,
        ),
      );
      // 列表已经消耗了滚回顶部的距离，只交出边界之外的余量。
      _updatePull(-notification.overscroll);
    } else if (notification is ScrollEndNotification && _pulling) {
      final details = notification.dragDetails;
      if (details == null) {
        _cancelPull();
      } else {
        _pulling = false;
        widget.onCollapseEnd?.call(
          details.primaryVelocity ?? details.velocity.pixelsPerSecond.dy,
        );
      }
    }
    return false;
  }

  late List<ComposerToolAction> _pinned = _computePinned();
  late bool _wasCustomizing = widget.anchor.customizing;
  late int _lastPinnedRevision = widget.anchor.pinnedRevision;
  ComposerToolAction? _parent;

  List<ComposerToolAction> _computePinned() => <ComposerToolAction>[
    for (final id in widget.anchor.pinnedIds)
      ...widget.anchor.actions.where(
        (a) => a.keyId == id && a.isPinned?.call() == true,
      ),
    ...widget.anchor.actions.where(
      (a) =>
          a.isPinned?.call() == true &&
          !widget.anchor.pinnedIds.contains(a.keyId),
    ),
  ];

  @override
  void initState() {
    super.initState();
    widget.anchor.addListener(_refresh);
  }

  void _refresh() {
    if (!mounted) return;
    // 自定义期间保持网格原地不动方便连点；完成编辑或重置后立即重排分组。
    final finishedCustomizing = _wasCustomizing && !widget.anchor.customizing;
    final resetTriggered = _lastPinnedRevision != widget.anchor.pinnedRevision;
    _wasCustomizing = widget.anchor.customizing;
    _lastPinnedRevision = widget.anchor.pinnedRevision;
    setState(() {
      if (finishedCustomizing || resetTriggered) {
        _pinned = _computePinned();
      }
    });
  }

  @override
  void dispose() {
    widget.anchor.removeListener(_refresh);
    _scroll.dispose();
    super.dispose();
  }

  void _choose(ComposerToolAction action) {
    if (widget.anchor.customizing) {
      if (action.togglePinned != null) setState(action.togglePinned!);
    } else if (action.children.isNotEmpty) {
      setState(() => _parent = action);
      _scroll.jumpTo(0);
    } else if (action.enabled) {
      widget.anchor.collapse(action);
    }
  }

  Widget _cell(ComposerToolAction action) {
    final canPin = action.togglePinned != null;
    final targetKey = widget.anchor.targets.putIfAbsent(
      action.keyId,
      GlobalKey.new,
    );
    final icon = ComposerToolGlyph(key: targetKey, icon: action.icon);
    return Semantics(
      button: true,
      label: action.label,
      toggled: widget.anchor.customizing && canPin
          ? action.isPinned?.call() == true
          : null,
      child: Opacity(
        opacity: (widget.anchor.customizing ? canPin : action.enabled)
            ? 1
            : .38,
        child: ToolCell(
          key: ValueKey('composer-tool-${action.keyId}'),
          onLongPress: canPin && !widget.anchor.customizing
              ? widget.anchor.toggleCustomizing
              : null,
          icon: icon,
          label: action.label,
          pinned: widget.anchor.customizing
              ? action.isPinned?.call() == true
              : action.active,
          showPinBadge: widget.anchor.customizing && canPin,
          onTap: (widget.anchor.customizing ? canPin : action.enabled)
              ? () => _choose(action)
              : null,
        ),
      ),
    );
  }

  List<ComposerToolAction> _filteredActions(String query) {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) return const [];
    final tokens = normalized.split(RegExp(r'\s+'));
    List<ComposerToolAction> flatten(List<ComposerToolAction> items) => [
      for (final item in items)
        if (item.children.isEmpty) item else ...flatten(item.children),
    ];
    final pool = widget.anchor.customizing
        ? widget.anchor.actions
        : flatten(widget.anchor.actions);
    return pool.where((action) {
      final text =
          '${(action.quickLabel ?? action.label).toLowerCase()} ${action.label.toLowerCase()} ${action.searchText.toLowerCase()}';
      return tokens.every(text.contains);
    }).toList();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final scaler = MediaQuery.textScalerOf(context);
      final columns = (bounds.maxWidth / math.max(71.0, scaler.scale(48) + 23))
          .floor()
          .clamp(3, 6);
      const gridInset = 4.0;
      final columnWidth = (bounds.maxWidth - gridInset * 2) / columns;
      // 图标卡片在列内居中，分类名对齐卡片边缘，而不是列的外边缘。
      final headingInset =
          gridInset +
          math.max(0.0, (columnWidth - ToolCellBody.iconExtent) / 2);
      final gridDelegate = SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisExtent: math.max(77, scaler.scale(11.5) * 2.35 + 50),
        mainAxisSpacing: 4,
      );
      Widget grid(List<ComposerToolAction> actions) => SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: gridInset),
        sliver: SliverGrid(
          gridDelegate: gridDelegate,
          delegate: SliverChildBuilderDelegate(
            (_, index) => _cell(actions[index]),
            childCount: actions.length,
          ),
        ),
      );
      final query =
          (widget.filterQuery.isNotEmpty
                  ? widget.filterQuery
                  : widget.anchor.searchQuery)
              .trim();
      final filtering = query.isNotEmpty;
      final filtered = filtering ? _filteredActions(query) : const <ComposerToolAction>[];
      final nested = !filtering && _parent != null && !widget.anchor.customizing;
      final groups = {
        for (final group in ComposerToolGroup.values)
          group: widget.anchor.actions
              .where((a) => a.group == group && !_pinned.contains(a))
              .toList(),
      };
      final theme = Theme.of(context);
      return Column(
        key: const ValueKey('composer-tools-panel'),
        children: [
          if (nested) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 12, 2),
              child: Row(
                children: [
                  BackButton(
                    onPressed: () => setState(() => _parent = null),
                  ),
                  Expanded(
                    child: Text(
                      _parent!.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  Text(
                    '${_parent!.children.length}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              indent: 12,
              endIndent: 12,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ],
          Expanded(
            child: ClipRect(
              child: Listener(
                onPointerCancel: (_) => _cancelPull(),
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: NotificationListener<OverscrollIndicatorNotification>(
                    onNotification: (notification) {
                      if (widget.onCollapseUpdate != null &&
                          notification.leading) {
                        notification.disallowIndicator();
                      }
                      return false;
                    },
                    child: FadingEdgeScrollView(
                      scrollDirection: Axis.vertical,
                      fadeLeft: true,
                      fadeRight: true,
                      fadePixels: 10,
                      child: CustomScrollView(
                        controller: _scroll,
                        physics: widget.onCollapseUpdate == null
                            ? null
                            : _physics,
                        slivers: [
                          const SliverToBoxAdapter(child: SizedBox(height: 8)),
                          if (filtering)
                            if (filtered.isEmpty)
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: Center(
                                  child: Text(
                                    S.current.composer_noTools,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              )
                            else
                              grid(filtered)
                          else if (nested)
                            grid(_parent!.children)
                          else ...[
                            // 固定工具保留底栏顺序，方便展开后继续定位。
                            if (_pinned.isNotEmpty) grid(_pinned),
                            for (final entry in groups.entries)
                              if (entry.value.isNotEmpty) ...[
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: EdgeInsets.fromLTRB(
                                      headingInset,
                                      10,
                                      headingInset,
                                      4,
                                    ),
                                    child: Semantics(
                                      headingLevel: 2,
                                      child: Text(
                                        entry.key.label,
                                        key: ValueKey(
                                          'composer-tools-group-${entry.key.name}',
                                        ),
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                                grid(entry.value),
                              ],
                          ],
                          const SliverToBoxAdapter(child: SizedBox(height: 10)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.showBottomDivider)
            Divider(
              height: 1,
              thickness: 0.6,
              indent: 10,
              endIndent: 10,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.32),
            ),
        ],
      );
    },
  );
}

/// 沿用 Scrollable 的同一个拖拽识别器。面板接管期间冻结列表；
/// 反向还原后的余量再交回列表，不抢手势，也不带出惯性滚动。
class _ToolsPullPhysics extends ClampingScrollPhysics {
  const _ToolsPullPhysics({
    required this.pulling,
    required this.updatePull,
    super.parent,
  });
  final bool Function() pulling;
  final double Function(double) updatePull;

  @override
  _ToolsPullPhysics applyTo(ScrollPhysics? ancestor) => _ToolsPullPhysics(
    pulling: pulling,
    updatePull: updatePull,
    parent: buildParent(ancestor),
  );

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      pulling()
      ? updatePull(offset)
      : super.applyPhysicsToUserOffset(position, offset);

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => pulling() ? null : super.createBallisticSimulation(position, velocity);
}
