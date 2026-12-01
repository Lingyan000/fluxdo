import 'dart:ui' show ImageFilter;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import 'browser_page_preview.dart';

class BrowserTabOverview extends StatelessWidget {
  const BrowserTabOverview({
    super.key,
    required this.visible,
    required this.tabs,
    required this.blurEnabled,
    required this.onDismiss,
    required this.onRestore,
    required this.onCloseTab,
    required this.onCloseAll,
    this.iconBuilder,
    this.subtitleBuilder,
    this.animation,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
    this.activeTab,
    this.onNewPage,
    this.newPageKey,
    this.previewKeyBuilder,
    this.hiddenPreview,
  });
  final bool visible;
  final List<BrowserTabSession> tabs;
  final bool blurEnabled;
  final VoidCallback onDismiss, onCloseAll;
  final ValueChanged<BrowserTabSession> onRestore, onCloseTab;
  final Widget Function(BuildContext, BrowserTabSession, double)? iconBuilder;
  final String Function(BuildContext, BrowserTabSession)? subtitleBuilder;
  final Animation<double>? animation;
  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;
  final GestureDragCancelCallback? onDragCancel;
  final BrowserTabSession? activeTab;
  final VoidCallback? onNewPage;
  final Key? newPageKey;
  final Key Function(BrowserTabSession)? previewKeyBuilder;
  final BrowserTabSession? hiddenPreview;

  static double dragExtentOf(BuildContext context) =>
      (MediaQuery.sizeOf(context).height * .30).clamp(160.0, 280.0);

  double _panelTravel(BuildContext context) {
    if (activeTab == null) {
      return animation == null ? 28 : MediaQuery.sizeOf(context).height - 100;
    }
    // 有截图时由网页缩入卡片；截图尚未就绪时，面板自己跟手滑入。
    if (activeTab!.preview != null ||
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context)) {
      return 0;
    }
    return dragExtentOf(context);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final travel = _panelTravel(context);
    final panel = Material(
      key: const ValueKey('browser-overview-panel'),
      color: colors.surface,
      borderRadius: context.shapes.borderRadius(28),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          GestureDetector(
            key: const ValueKey('browser-overview-drag-area'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onVerticalDragStart: onDragStart,
            onVerticalDragUpdate: onDragUpdate,
            onVerticalDragEnd: onDragEnd,
            onVerticalDragCancel: onDragCancel,
            child: Stack(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    onDragStart == null ? 8 : 16,
                    8,
                    0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          activeTab == null
                              ? context.l10n.webview_minimizedPages
                              : context.l10n.webview_openPages,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      IconButton(
                        tooltip: context.l10n.common_close,
                        onPressed: onDismiss,
                        icon: const Icon(Symbols.close_rounded),
                      ),
                    ],
                  ),
                ),
                if (onDragStart != null)
                  Positioned(
                    top: 6,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Container(
                        width: 32,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colors.onSurfaceVariant.withValues(alpha: .42),
                          borderRadius: context.shapes.borderRadius(2),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.webview_minimizedCount(tabs.length),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
                TextButton(
                  onPressed: tabs.isEmpty ? null : onCloseAll,
                  child: Text(context.l10n.webview_closeAll),
                ),
              ],
            ),
          ),
          Expanded(
            child: _OverviewGrid(
              count: tabs.length,
              activeIndex: activeTab == null ? 0 : tabs.indexOf(activeTab!),
              buildCard: (context, index, height) => _card(
                context,
                activeTab == null ? tabs[tabs.length - 1 - index] : tabs[index],
                height,
              ),
            ),
          ),
          if (onNewPage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: FilledButton.icon(
                key: newPageKey,
                onPressed: onNewPage,
                icon: const Icon(Symbols.add_rounded),
                label: Text(context.l10n.webview_newPage),
              ),
            ),
        ],
      ),
    );
    Widget frame(BuildContext context, double value, Widget? child) =>
        value == 0 && !visible
        ? const SizedBox.shrink()
        : IgnorePointer(
            ignoring: !visible,
            child: ExcludeSemantics(
              excluding: !visible,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    onTap: onDismiss,
                    child: blurEnabled
                        ? BackdropFilter(
                            filter: ImageFilter.blur(
                              sigmaX: 10 * value,
                              sigmaY: 10 * value,
                            ),
                            child: ColoredBox(
                              color: colors.scrim.withValues(
                                alpha: .32 * value,
                              ),
                            ),
                          )
                        : ColoredBox(
                            color: colors.scrim.withValues(alpha: .32 * value),
                          ),
                  ),
                  SafeArea(
                    minimum: const EdgeInsets.all(16),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 960,
                          maxHeight: 800,
                        ),
                        child: Opacity(
                          opacity: value,
                          child: Transform.translate(
                            offset: Offset(0, travel * (1 - value)),
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
    if (animation case final progress?) {
      return AnimatedBuilder(
        animation: progress,
        builder: (context, child) => frame(context, progress.value, child),
        child: panel,
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1 : 0),
      duration:
          (MediaQuery.disableAnimationsOf(context) ||
              MediaQuery.reduceMotionOf(context))
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: frame,
      child: panel,
    );
  }

  Widget _card(
    BuildContext context,
    BrowserTabSession tab,
    double previewHeight,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final host = browserDisplayHost(tab.url);
    final start = tab.isStartPage;
    final subtitle = start ? '' : subtitleBuilder?.call(context, tab) ?? host;
    final title = start
        ? context.l10n.webview_startPage
        : tab.title.isNotEmpty
        ? tab.title
        : host.isNotEmpty
        ? host
        : context.l10n.webview_browser;
    return Dismissible(
      key: ObjectKey(tab),
      direction: DismissDirection.horizontal,
      onDismissed: (_) => onCloseTab(tab),
      child: Material(
        key: ValueKey(tab),
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: context.shapes.borderRadius(18),
          side: BorderSide(
            color: tab == activeTab
                ? context.emphasis.selected
                : colors.outlineVariant.withValues(alpha: .55),
            width: tab == activeTab ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          selected: activeTab == null ? null : tab == activeTab,
          child: InkWell(
            onTap: () => onRestore(tab),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  key: previewKeyBuilder?.call(tab),
                  height: previewHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeSemantics(
                        child: Opacity(
                          opacity: tab == hiddenPreview ? 0 : 1,
                          child: BrowserPagePreview(
                            session: tab,
                            showTitle: false,
                          ),
                        ),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: IconButton.filledTonal(
                          tooltip: context.l10n.common_close,
                          style: IconButton.styleFrom(
                            backgroundColor: colors.surface.withValues(
                              alpha: .94,
                            ),
                          ),
                          onPressed: () => onCloseTab(tab),
                          icon: const Icon(Symbols.close_rounded, size: 20),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        iconBuilder?.call(context, tab, 22) ??
                            Icon(
                              tab == activeTab
                                  ? Symbols.check_circle_rounded
                                  : start
                                  ? Symbols.explore_rounded
                                  : Symbols.language_rounded,
                              size: 22,
                              color: context.emphasis.accent,
                            ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge,
                              ),
                              if (subtitle.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OverviewGrid extends StatefulWidget {
  const _OverviewGrid({
    required this.count,
    required this.activeIndex,
    required this.buildCard,
  });
  final int count, activeIndex;
  final Widget Function(BuildContext, int, double) buildCard;
  @override
  State<_OverviewGrid> createState() => _OverviewGridState();
}

class _OverviewGridState extends State<_OverviewGrid> {
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final textSize = MediaQuery.textScalerOf(context).scale(14);
      final columns = constraints.maxWidth >= 840
          ? 3
          : constraints.maxWidth >= 340 && textSize <= 18
          ? 2
          : 1;
      final width = (constraints.maxWidth - 32 - 12 * (columns - 1)) / columns;
      final previewHeight = (width * .82).clamp(120.0, 210.0);
      final extent = previewHeight + textSize * 2.5 + 28;
      final rowStep = extent + 12;
      final maxOffset =
          ((widget.count / columns).ceil() * rowStep +
                  4 -
                  constraints.maxHeight)
              .clamp(0.0, double.infinity);
      final initialOffset =
          ((widget.activeIndex ~/ columns) * rowStep -
                  (constraints.maxHeight - extent) / 2)
              .clamp(0.0, maxOffset);
      _scroll ??= ScrollController(
        initialScrollOffset: initialOffset,
        keepScrollOffset: false,
      );
      return GridView.builder(
        key: const ValueKey('browser-overview-grid'),
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          mainAxisExtent: extent,
        ),
        itemCount: widget.count,
        itemBuilder: (context, index) =>
            widget.buildCard(context, index, previewHeight),
      );
    },
  );
}
