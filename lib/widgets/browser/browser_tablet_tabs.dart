import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_tabs.dart';
import 'browser_layout.dart';
import 'browser_page_preview.dart';

const _tabDuration = Duration(milliseconds: 150);
const _tabCurve = Cubic(.21, .76, .25, 1);
const _bottomGap = 6.0;

/// 标签栏始终位于地址行下方，只有当前页显示关闭按钮。长按后才接管排序，
/// 正常横滑只滚动这一行，不和地址栏的切页手势竞争。
class BrowserTabletTabs extends StatefulWidget {
  const BrowserTabletTabs({
    super.key,
    required this.pages,
    required this.active,
    required this.startPage,
    required this.title,
    required this.url,
    required this.onSelect,
    required this.onClose,
    required this.onReorder,
    this.swipeOffset,
  });

  final List<BrowserTabSession> pages;
  final BrowserTabSession active;
  final bool startPage;
  final String title, url;
  final ValueChanged<BrowserTabSession> onSelect, onClose;
  final void Function(BrowserTabSession, BrowserTabSession) onReorder;
  final Animation<double>? swipeOffset;

  @override
  State<BrowserTabletTabs> createState() => _BrowserTabletTabsState();
}

class _BrowserTabletTabsState extends State<BrowserTabletTabs>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late final _progress = AnimationController(
    vsync: this,
    duration: _tabDuration,
    value: 1,
  );
  late _Selection _selection = _Selection(widget.pages.indexOf(widget.active));
  bool _reduced = false;
  (double, double, int)? _layout;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = isReducedMotionEnabled(context);
    if (_reduced && !_progress.isCompleted) _progress.value = 1;
  }

  @override
  void didUpdateWidget(BrowserTabletTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = widget.pages.indexOf(widget.active);
    if (widget.swipeOffset != null ||
        oldWidget.swipeOffset != null ||
        widget.pages.length != oldWidget.pages.length ||
        widget.active == oldWidget.active ||
        _reduced ||
        index < 0) {
      // 横滑已经随手指到达终点。拖排、增删和标题更新也不应重播切页动画。
      if (_selection.index != index || widget.swipeOffset != null) {
        _selection = _Selection(index);
        _progress.value = 1;
      }
      return;
    }
    _selection = _Selection(index, _selection.at(_progress.value));
    _progress.forward(from: 0);
  }

  @override
  void dispose() {
    _progress.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reveal(double width, double extent, int index) {
    final next = (width, extent, index);
    if (index < 0 || _layout == next) return;
    final animate = _layout?.$1 == width && _layout?.$2 == extent;
    _layout = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || next != _layout || !_scroll.hasClients) return;
      final position = _scroll.position;
      final left = extent * index;
      final offset = position.pixels
          .clamp(left + extent - width, left)
          .clamp(0.0, position.maxScrollExtent);
      if ((offset - position.pixels).abs() <= .5) return;
      if (animate && !_reduced) {
        _scroll.animateTo(offset, duration: _tabDuration, curve: _tabCurve);
      } else {
        _scroll.jumpTo(offset);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.pages;
    final colors = FluxTheme.of(context).colorScheme;
    final lip = context.shapes.resolve(10).clamp(0.0, 18.0);
    final gutter = lip.clamp(10.0, 18.0);
    return ColoredBox(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final width = bounds.maxWidth - 2 * gutter;
            final extent = (width / pages.length).clamp(174.0, 264.0);
            _reveal(width, extent, _selection.index);
            final painter = _SelectionPainter(
              selection: _selection,
              progress: _progress,
              scroll: _scroll,
              swipe: widget.swipeOffset,
              pageWidth: MediaQuery.sizeOf(context).width,
              rtl: Directionality.of(context) == TextDirection.rtl,
              extent: extent,
              gutter: gutter,
              corner: context.shapes.resolve(12),
              lip: lip,
              color: colors.surface,
            );
            return RepaintBoundary(
              child: CustomPaint(
                painter: painter,
                child: ReorderableList(
                  key: const PageStorageKey('browser-tablet-tab-strip'),
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  controller: _scroll,
                  itemExtent: extent,
                  itemCount: pages.length,
                  onReorderItem: (from, to) =>
                      widget.onReorder(pages[from], pages[to]),
                  itemBuilder: (context, index) =>
                      _buildTab(context, index, painter),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTab(BuildContext context, int index, _SelectionPainter painter) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final pages = widget.pages;
    final tab = pages[index];
    final current = tab == widget.active;
    final start = current ? widget.startPage : tab.isStartPage;
    final label = browserTabLabel(
      context,
      startPage: start,
      title: current ? widget.title : tab.title,
      url: current ? widget.url : tab.url,
    );
    final iconColor = current
        ? context.emphasis.selected
        : colors.onSurfaceVariant;
    final title = Row(
      children: [
        if (tab.pinned || start)
          AppIcon(
            tab.pinned ? AppIcons.pin : AppIcons.compass,
            size: 18,
            fill: tab.pinned ? 1 : 0,
            color: iconColor,
          )
        else
          BrowserSiteIcon(
            url: current ? widget.url : tab.url,
            size: 18,
            color: iconColor,
          ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge?.copyWith(
              color: current ? colors.onSurface : colors.onSurfaceVariant,
              fontWeight: current ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ],
    );
    return Semantics(
      key: ObjectKey(tab),
      selected: current,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          if (current && widget.swipeOffset == null)
            Positioned(
              left: -painter.lip,
              right: -painter.lip,
              top: 0,
              bottom: _bottomGap,
              child: IgnorePointer(
                child: CustomPaint(painter: _AttachedSelection(painter)),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: ReorderableDelayedDragStartListener(
                  index: index,
                  child: FluxPressable(
                    onTap: () => widget.onSelect(tab),
                    borderRadius: context.shapes.borderRadius(10),
                    hoverColor: current ? FluxSwatches.transparent : null,
                    pressedColor: current ? FluxSwatches.transparent : null,
                    semanticLabel: label,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 14,
                        end: 4,
                        bottom: _bottomGap,
                      ),
                      child: title,
                    ),
                  ),
                ),
              ),
              if (current)
                FluxIconButton(
                  label: context.l10n.webview_closeNamedPage(label),
                  onPressed: () => widget.onClose(tab),
                  constraints: const BoxConstraints.tightFor(
                    width: browserTabletButton,
                    height: browserTabletButton,
                  ),
                  padding: const EdgeInsets.only(bottom: _bottomGap),
                  icon: AppIcon(AppIcons.close, size: 17),
                )
              else if (index + 1 < pages.length &&
                  pages[index + 1] != widget.active)
                const FluxDivider.vertical(width: 1, indent: 12, endIndent: 18),
            ],
          ),
        ],
      ),
    );
  }
}

/// 用标签序号记录位置，尺寸改变时由新宽度换算。连点直接接续当前可见的轮廓。
class _Selection {
  const _Selection(this.index, [this.from = const {}]);
  final int index;
  final Map<double, double> from;

  Map<double, double> at(double progress) {
    final target = index.toDouble();
    if (progress >= 1 || from.isEmpty) return {target: 1};
    final t = _tabCurve.transform(progress);
    if (from.length == 1) {
      final start = from.keys.single;
      if ((target - start).abs() <= 1) {
        return {start + (target - start) * t: 1};
      }
    }
    // 跨页只在两端交叉淡化，避免扫亮中间无关的标签。
    return {
      for (final entry in from.entries)
        if (entry.key != target && entry.value * (1 - t) > .005)
          entry.key: entry.value * (1 - t),
      target: t + (from[target] ?? 0) * (1 - t),
    };
  }
}

/// 静止时轮廓随标签一起滚动和拖排。切换时交给整行绘制，避免滑过相邻标签时盖住文字。
class _AttachedSelection extends CustomPainter {
  _AttachedSelection(this.marker) : super(repaint: marker.progress);
  final _SelectionPainter marker;

  @override
  void paint(Canvas canvas, Size size) {
    if (marker.progress.isCompleted) marker.drawOutline(canvas, 0, 1);
  }

  @override
  bool shouldRepaint(_AttachedSelection old) =>
      marker.shouldRepaint(old.marker);
}

/// 在整行文字下方独立绘制。切页和手势只移动轮廓，不逐帧布局标签或网页。
class _SelectionPainter extends CustomPainter {
  _SelectionPainter({
    required this.selection,
    required this.progress,
    required this.scroll,
    required this.swipe,
    required this.pageWidth,
    required this.rtl,
    required this.extent,
    required this.gutter,
    required this.corner,
    required this.lip,
    required this.color,
  }) : super(repaint: Listenable.merge([progress, scroll, swipe]));

  final _Selection selection;
  final Animation<double> progress;
  final ScrollController scroll;
  final Animation<double>? swipe;
  final double pageWidth, extent, gutter, corner, lip;
  final bool rtl;
  final Color color;

  late final _outline = browserTabOutline(
    Size(extent + 2 * lip, browserTabletTabHeight - _bottomGap),
    corner: corner,
    lip: lip,
  );

  void drawOutline(Canvas canvas, double x, double opacity) {
    canvas.save();
    canvas.translate(x, browserTabletTabHeight - _bottomGap);
    canvas.scale(1, -1);
    canvas.drawPath(
      _outline,
      Paint()..color = color.withValues(alpha: color.a * opacity),
    );
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (selection.index < 0 || (swipe == null && progress.isCompleted)) return;
    final origin = gutter - (scroll.hasClients ? scroll.offset : 0.0);
    void draw(double index, double opacity) {
      final offset = origin + index * extent;
      final left = rtl ? size.width - offset - extent : offset;
      if (left > size.width + lip || left + extent + lip < 0) return;
      drawOutline(canvas, left - lip, opacity);
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (swipe != null && pageWidth > 0) {
      final fraction = (swipe!.value / pageWidth).clamp(-1.0, 1.0);
      draw(selection.index + (rtl ? fraction : -fraction), 1);
    } else {
      selection.at(progress.value).forEach(draw);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SelectionPainter old) =>
      selection != old.selection ||
      progress != old.progress ||
      scroll != old.scroll ||
      swipe != old.swipe ||
      pageWidth != old.pageWidth ||
      rtl != old.rtl ||
      extent != old.extent ||
      gutter != old.gutter ||
      corner != old.corner ||
      lip != old.lip ||
      color != old.color;
}
