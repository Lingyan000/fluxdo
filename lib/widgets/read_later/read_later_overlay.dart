import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../l10n/s.dart';
import '../../models/read_later_item.dart';
import '../../providers/read_later_provider.dart';
import '../../providers/selected_topic_provider.dart';
import '../../pages/topic_detail_page/topic_detail_page.dart';
import '../../services/local_notification_service.dart'; // navigatorKey
import '../../theme/color_contrast.dart';
import '../../theme/theme_style.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/nav_chrome_metrics.dart';
import '../../utils/responsive.dart';
import '../common/emoji_text.dart';
import '../common/relative_time_text.dart';
import '../layout/master_detail_layout.dart';
import 'read_later_actions.dart';
import 'read_later_entry_switch.dart';

/// 稍后阅读浮层。横向浏览话题，整卡返回保存时的楼层。
class ReadLaterOverlay extends ConsumerStatefulWidget {
  const ReadLaterOverlay({super.key, required this.animation});

  /// 路由过渡动画,用于内部错峰入场
  final Animation<double> animation;

  /// 显示稍后阅读浮层
  static Future<void> show({bool fromFeed = false}) async {
    final context = navigatorKey.currentContext;
    if (context == null) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final open = container.read(readLaterOverlayOpenProvider.notifier);
    if (open.state || container.read(readLaterProvider).isEmpty) return;

    open.state = true;
    try {
      final selected = await showAppGeneralDialog<ReadLaterItem>(
        context: context,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(context)
            .modalBarrierDismissLabel,
        barrierColor: Theme.of(context).colorScheme.scrim
            .withValues(alpha: 0.6),
        transitionDuration: isReducedMotionEnabled(context)
            ? Duration.zero
            : const Duration(milliseconds: 340),
        pageBuilder: (context, animation, secondaryAnimation) =>
            ReadLaterOverlay(animation: animation),
        // 内容自带错峰动画，过渡层不再叠加整体效果。
        transitionBuilder: (context, animation, secondaryAnimation, child) =>
            child,
      );
      if (selected != null && context.mounted) {
        openTopic(selected, fromFeed: fromFeed);
      }
    } finally {
      if (open.mounted) open.state = false;
    }
  }

  /// 优先在当前话题内定位。从首页进入时沿用话题列表的双栏导航。
  static void openTopic(ReadLaterItem item, {bool fromFeed = false}) {
    final navigator = navigatorKey.currentState;
    if (navigator == null) return;
    if (TopicDetailPage.resumeIfCurrent(
      navigator,
      topicId: item.topicId,
      postNumber: item.scrollToPostNumber,
    )) {
      return;
    }
    // 切换入口后续读条可能已经卸载，仍按打开清单时的来源和当前窗口宽度导航。
    if (fromFeed && MasterDetailLayout.canShowBothPanesFor(navigator.context)) {
      ProviderScope.containerOf(navigator.context, listen: false)
          .read(selectedTopicProvider.notifier)
          .select(
            topicId: item.topicId,
            initialTitle: item.title,
            scrollToPostNumber: item.scrollToPostNumber,
          );
      return;
    }
    navigator.push(
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: item.topicId,
          initialTitle: item.title,
          scrollToPostNumber: item.scrollToPostNumber,
          autoSwitchToMasterDetail: fromFeed,
        ),
      ),
    );
  }

  @override
  ConsumerState<ReadLaterOverlay> createState() => _ReadLaterOverlayState();
}

class _ReadLaterOverlayState extends ConsumerState<ReadLaterOverlay> {
  static const double _margin = 20;
  static const double _gap = 12;
  final _scroll = ScrollController();
  final _directions = ValueNotifier((previous: false, next: false));

  /// 卡片弹入的弹簧曲线(与对话框入场同族,轻微过冲落座)
  static final Curve _springCurve = M3eMotion.defaultSpatial.curveFor(
    const Duration(milliseconds: 340),
  );

  /// 缓存各错峰区间的 CurvedAnimation，避免 build / 横向列表复用时重复向路由动画注册监听
  final Map<(double, double, Curve), CurvedAnimation> _intervalCache = {};

  @override
  void didUpdateWidget(covariant ReadLaterOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _disposeIntervals();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _directions.dispose();
    _disposeIntervals();
    super.dispose();
  }

  void _disposeIntervals() {
    for (final anim in _intervalCache.values) {
      anim.dispose();
    }
    _intervalCache.clear();
  }

  /// 错峰区间动画:整体 340ms 内各区各占一段
  Animation<double> _interval(double begin, double end, [Curve? curve]) {
    final resolvedCurve = curve ?? Curves.easeOutCubic;
    return _intervalCache.putIfAbsent(
      (begin, end, resolvedCurve),
      () => CurvedAnimation(
        parent: widget.animation,
        curve: Interval(begin, end, curve: resolvedCurve),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(readLaterProvider);
    // 清单退场时不再操作下层路由。
    ref.listen<List<ReadLaterItem>>(readLaterProvider, (prev, next) {
      if (next.isEmpty &&
          (prev?.isNotEmpty ?? false) &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop();
      }
    });
    if (items.isEmpty) return const SizedBox.shrink();

    final wide = Responsive.showNavigationRail(context);
    final rail = NavChromeMetrics.reservedWidth(showRailByBreakpoint: wide);
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.only(left: rail),
          child: LayoutBuilder(
            builder: (context, constraints) =>
                _buildShelf(context, items, constraints.maxWidth, wide),
          ),
        ),
      ),
    );
  }

  Widget _buildShelf(
    BuildContext context,
    List<ReadLaterItem> items,
    double width,
    bool wide,
  ) {
    // 单卡居中，手机多卡时露出下一张。宽屏按实际可用宽度放一至三张整卡。
    final available = math.max(0.0, width - 2 * _margin);
    final columns = wide
        ? ((available + _gap) / (240 + _gap)).floor().clamp(
            1,
            math.min(3, items.length),
          )
        : 1;
    final cardWidth = items.length == 1
        ? math.min(available, 344.0)
        : wide
        ? math.min((available + _gap) / columns - _gap, 312.0)
        : math.min(width * 0.74, 320.0);
    final previewNext = !wide && items.length > 1;
    final inset = previewNext ? _margin : 0.0;
    final contentWidth = previewNext
        ? width
        : columns * (cardWidth + _gap) - _gap;

    // 最多十条，以内容最高的一张对齐卡底。小窗、横屏和大字号可纵向滚动。
    final behavior = ScrollConfiguration.of(context);
    final colors = Theme.of(context).colorScheme;
    final foreground = ColorContrast.onFilled(
      colors.scrim,
      bg: colors.surfaceContainerLowest,
      fg: colors.onSurface,
    );
    return Center(
      child: SizedBox(
        width: contentWidth,
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: ReadLaterEntryControls(
            foreground: foreground,
            inset: inset,
            opacity: _interval(0.0, 0.55),
            headerBuilder: (entrySwitch) => _buildHeader(
              context,
              items.length,
              entrySwitch: entrySwitch,
              foreground: foreground,
              inset: inset,
              showArrows: wide && items.length > columns,
              step: cardWidth + _gap,
            ),
            cards: ScrollConfiguration(
              behavior: behavior.copyWith(
                scrollbars: false,
                dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
              ),
              child: NotificationListener<Notification>(
                onNotification: _updateDirections,
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, item) in items.indexed) ...[
                          if (index > 0) const SizedBox(width: _gap),
                          _buildCard(item, index, cardWidth),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    int count, {
    required Widget entrySwitch,
    required Color foreground,
    required double inset,
    required bool showArrows,
    required double step,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FadeTransition(
      opacity: _interval(0.0, 0.55),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -0.4),
          end: Offset.zero,
        ).animate(_interval(0.0, 0.7)),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: Row(
            children: [
              Icon(Symbols.book_ribbon_rounded, size: 24, color: foreground),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      context.l10n.readLater_title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '$count / $maxReadLaterItems',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: foreground,
                      ),
                    ),
                  ],
                ),
              ),
              if (showArrows) _buildScrollButtons(context, step, foreground),
              entrySwitch,
              const SizedBox(width: 4),
              IconButton.filledTonal(
                onPressed: () => Navigator.of(context).pop(),
                tooltip: context.l10n.common_close,
                style: IconButton.styleFrom(
                  backgroundColor: colors.surfaceContainerHigh,
                  foregroundColor: colors.onSurface,
                ),
                icon: const Icon(Symbols.close_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(ReadLaterItem item, int index, double width) {
    final begin = (0.12 + index * 0.06).clamp(0.0, 0.6);
    return FadeTransition(
      key: ValueKey(item.topicId),
      opacity: _interval(begin, begin + 0.35),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.12),
          end: Offset.zero,
        ).animate(_interval(begin, 1.0, _springCurve)),
        child: SizedBox(
          width: width,
          child: _ReadLaterCard(
            item: item,
            onOpen: () {
              if (ModalRoute.isCurrentOf(context) == true) {
                Navigator.of(context).pop(item);
              }
            },
            onRemove: () => removeReadLaterWithUndo(
              ref.read(readLaterProvider.notifier),
              item.topicId,
            ),
          ),
        ),
      ),
    );
  }

  // 滚动、增删卡片、窗口尺寸变化都会影响两端按钮，仅在可用状态改变时刷新。
  bool _updateDirections(Notification notification) {
    final metrics = switch (notification) {
      ScrollMetricsNotification(:final metrics) ||
      ScrollUpdateNotification(:final metrics) => metrics,
      _ => null,
    };
    if (metrics != null && metrics.axis == Axis.horizontal) {
      _directions.value = (
        previous: metrics.extentBefore > 0.5,
        next: metrics.extentAfter > 0.5,
      );
    }
    return false;
  }

  void _move(double step, int direction) {
    final position = _scroll.position;
    final target = ((position.pixels / step).round() + direction) * step;
    final offset = target.clamp(0.0, position.maxScrollExtent);
    if (isReducedMotionEnabled(context)) {
      _scroll.jumpTo(offset);
    } else {
      _scroll.animateTo(
        offset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Widget _buildScrollButtons(BuildContext context, double step, Color color) {
    final l10n = MaterialLocalizations.of(context);
    final style = IconButton.styleFrom(
      foregroundColor: color,
      disabledForegroundColor: color.withValues(alpha: 0.38),
    );
    return ValueListenableBuilder(
      valueListenable: _directions,
      builder: (context, directions, _) => Row(
        children: [
          IconButton(
            tooltip: l10n.previousPageTooltip,
            style: style,
            icon: const Icon(Symbols.chevron_left_rounded),
            onPressed: directions.previous ? () => _move(step, -1) : null,
          ),
          IconButton(
            tooltip: l10n.nextPageTooltip,
            style: style,
            icon: const Icon(Symbols.chevron_right_rounded),
            onPressed: directions.next ? () => _move(step, 1) : null,
          ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

class _ReadLaterCard extends StatelessWidget {
  const _ReadLaterCard({
    required this.item,
    required this.onOpen,
    required this.onRemove,
  });

  final ReadLaterItem item;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = context.themeStyle;
    final accent = context.emphasis.accent;
    final background = raisedOverlayColor(colors);
    final postNumber = item.scrollToPostNumber;
    final excerpt = item.excerpt?.trim();
    final hasExcerpt = excerpt != null && excerpt.isNotEmpty;
    final time = RelativeTimeText(
      dateTime: item.addedAt,
      builder: (text) => Text(
        context.l10n.readLater_addedTime(text),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
    );

    return Material(
      color: background,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(24),
        side: style.surfaces.hasOutline
            ? BorderSide(color: colors.outlineVariant)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 180),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 8, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: postNumber == null
                          ? time
                          : _ProgressPill(postNumber: postNumber),
                    ),
                    IconButton(
                      onPressed: onRemove,
                      tooltip: context.l10n.common_remove,
                      icon: const Icon(
                        Symbols.delete_outline_rounded,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: EmojiText(
                    item.title.trim().isEmpty
                        ? context.l10n.userProfile_topicHash('${item.topicId}')
                        : item.title,
                    maxLines: hasExcerpt ? 2 : 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
                if (hasExcerpt) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: EmojiText(
                      excerpt,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.only(top: 16, right: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: postNumber != null
                            ? time
                            : Text(
                                context.l10n.readLater_continueReading,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: accent,
                                ),
                              ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: context.l10n.readLater_continueReading,
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            shape: context.shapes.circle(),
                            color: accent,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Symbols.arrow_forward_rounded,
                              size: 18,
                              color: ColorContrast.onFilled(
                                accent,
                                bg: background,
                                fg: colors.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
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

class _ProgressPill extends StatelessWidget {
  const _ProgressPill({required this.postNumber});

  final int postNumber;

  @override
  Widget build(BuildContext context) {
    final accent = context.emphasis.accent;
    return Align(
      alignment: Alignment.centerLeft,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: accent.withValues(alpha: 0.11),
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(999),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.book, size: 15, color: accent),
              const SizedBox(width: 5),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    context.l10n.readLater_readAt(postNumber),
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: accent, fontWeight: FontWeight.w600),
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
