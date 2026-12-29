import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/emoji.dart';
import '../../providers/emoji_provider.dart';
import '../../providers/sticker_favorites_provider.dart';
import '../../providers/sticker_provider.dart';
import '../../utils/platform_utils.dart';
import 'emoji_backspace_repeat.dart';
import 'emoji_picker.dart';
import 'picker_interaction.dart';
import 'sticker_picker.dart';

/// 表情和表情包共用悬浮工具栏，仅列表末尾留出避让空间。
class EmojiStickerPanel extends StatefulWidget {
  /// 选中内置表情的回调
  final ValueChanged<Emoji> onEmojiSelected;

  /// 选中表情包的回调，参数为 Markdown 图片文本
  final ValueChanged<String> onStickerSelected;

  /// 退格回调(移动端表情键盘标配:面板打开时软键盘收起,没有它
  /// 就只能切回键盘删)。null 或桌面端不显示退格键(桌面端焦点常驻
  /// 输入框,物理退格直接可用)。
  final VoidCallback? onBackspace;

  /// 搜索用内联视图(桌面悬浮弹层场景:bottomSheet 会被压在
  /// OverlayEntry 弹层下面,且交互割裂),false 走 bottomSheet。
  final bool inlineSearch;

  /// 紧凑模式(桌面悬浮弹层):切换胶囊/间距按小窗比例收紧,
  /// 圆角背景交给弹层壳,面板自身不再画顶部圆角。
  final bool compact;

  /// 请求宿主收起面板(桌面悬浮弹层:面板内要弹 Navigator 层的 sheet
  /// 时先收弹层,否则 sheet 被 root overlay 的弹层压住)
  final VoidCallback? onDismissRequested;

  /// 从编辑器 `:` 浮层的「更多」进来时带的搜索词:非空则自动弹出
  /// 搜索面板并预填。
  final String? initialSearch;

  const EmojiStickerPanel({
    super.key,
    required this.onEmojiSelected,
    required this.onStickerSelected,
    this.onBackspace,
    this.inlineSearch = false,
    this.compact = false,
    this.onDismissRequested,
    this.initialSearch,
  });

  @override
  State<EmojiStickerPanel> createState() => _EmojiStickerPanelState();
}

class _EmojiStickerPanelState extends State<EmojiStickerPanel> {
  final _pageController = PageController();
  final _emoji = GlobalKey<EmojiPickerState>();
  final _stickers = GlobalKey<StickerPickerState>();
  final _page = ValueNotifier(0);
  final _toolsVisible = ValueNotifier(true);
  late final _tools = Listenable.merge([_page, _toolsVisible]);
  double _scrollDelta = 0;

  @override
  void dispose() {
    _pageController.dispose();
    _page.dispose();
    _toolsVisible.dispose();
    super.dispose();
  }

  void _switchPage(int page) {
    if (isReducedMotionEnabled(context)) {
      _pageController.jumpToPage(page);
    } else {
      _pageController.animateToPage(
        page,
        duration: FluxMotion.controlDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _showTools() {
    _scrollDelta = 0;
    _toolsVisible.value = true;
  }

  bool _onScroll(ScrollUpdateNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;
    // 回到顶部时无法再下拉，末尾留白正好放工具栏。惯性和分类跳转也要复位。
    if (metrics.pixels <= metrics.minScrollExtent ||
        metrics.pixels >= metrics.maxScrollExtent) {
      _showTools();
      return false;
    }
    // 其余位置只跟随手指，避免分类定位过程中工具栏突然消失。
    if (notification.dragDetails == null) return false;
    final delta = notification.scrollDelta ?? 0;
    if (_scrollDelta * delta < 0) _scrollDelta = 0;
    _scrollDelta += delta;
    if (_toolsVisible.value && _scrollDelta > 80) {
      _toolsVisible.value = false;
      _scrollDelta = 0;
    } else if (!_toolsVisible.value && _scrollDelta < -40) {
      _showTools();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    final extent = compact ? 36.0 : 44.0;
    final bottom = MediaQuery.viewPaddingOf(context).bottom
        .clamp(6.0, double.infinity);
    final bottomPadding = bottom + extent + 4;
    final showDelete = widget.onBackspace != null && PlatformUtils.isMobile;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          NotificationListener<ScrollUpdateNotification>(
            onNotification: _onScroll,
            child: DirectionalPageView(
              controller: _pageController,
              onPageChanged: (index) {
                _showTools();
                _page.value = index;
              },
              children: [
                EmojiPicker(
                  key: _emoji,
                  showSearchButton: false,
                  bottomPadding: bottomPadding,
                  onEmojiSelected: widget.onEmojiSelected,
                  inlineSearch: widget.inlineSearch,
                  compact: compact,
                  initialSearch: widget.initialSearch,
                ),
                StickerPicker(
                  key: _stickers,
                  showSearchButton: false,
                  bottomPadding: bottomPadding,
                  onStickerSelected: widget.onStickerSelected,
                  compact: compact,
                  inlineSearch: widget.inlineSearch,
                  onDismissRequested: widget.onDismissRequested,
                ),
              ],
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            bottom: bottom,
            height: extent,
            child: ListenableBuilder(
              listenable: _tools,
              builder: (context, _) {
                final visible = _toolsVisible.value;
                final page = _page.value;
                return ExcludeSemantics(
                  excluding: !visible,
                  child: IgnorePointer(
                    ignoring: !visible,
                    child: AnimatedSlide(
                      offset: visible
                          ? Offset.zero
                          : Offset(0, (bottomPadding + 8) / extent),
                      duration: isReducedMotionEnabled(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      curve: Curves.easeInOut,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _searchAction(page),
                          Flexible(child: _modes(page)),
                          if (showDelete)
                            EmojiBackspaceRepeat(
                              key: ValueKey(page),
                              onDelete: visible ? widget.onBackspace : null,
                              child: _action(
                                AppIcons.backspace,
                                S.current.common_delete,
                                widget.onBackspace,
                                tooltipTriggerMode: TooltipTriggerMode.manual,
                              ),
                            )
                          else
                            SizedBox(width: extent),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchAction(int page) {
    final emoji = page == 0;
    return Consumer(
      builder: (context, ref, _) {
        final enabled = emoji
            ? ref.watch(
                emojiGroupsProvider.select(
                  (data) =>
                      data.value?.values.any((group) => group.isNotEmpty) ??
                      false,
                ),
              )
            : ref.watch(
                    subscribedStickerGroupsProvider.select(
                      (groups) => groups.isNotEmpty,
                    ),
                  ) ||
                  ref.watch(
                    stickerFavoritesProvider.select(
                      (groups) => groups.any((group) => group.items.isNotEmpty),
                    ),
                  );
        void open() {
          if (emoji) {
            _emoji.currentState?.openSearch();
          } else {
            _stickers.currentState?.openSearch();
          }
        }

        return _action(
          AppIcons.magnifier,
          emoji
              ? S.current.emoji_searchTooltip
              : S.current.sticker_searchTooltip,
          enabled ? open : null,
        );
      },
    );
  }

  Widget _action(
    AppIconSpec icon,
    String label,
    VoidCallback? onTap, {
    TooltipTriggerMode tooltipTriggerMode = TooltipTriggerMode.longPress,
  }) {
    final colors = FluxTheme.of(context).colorScheme;
    final compact = widget.compact;
    final side = compact ? 36.0 : 44.0;
    return SizedBox.square(
      dimension: side,
      child: Center(
        child: FluxIconButton(
          label: label,
          tooltipTriggerMode: tooltipTriggerMode,
          icon: AppIcon(icon, size: compact ? 18 : 21),
          onPressed: onTap,
          density: compact ? FluxDensity.compact : null,
          style: FluxButtonStyle.fixed(
            backgroundColor: colors.surfaceContainerHigh,
            foregroundColor: colors.onSurface,
            shape: RoundedRectangleBorder(
              borderRadius: context.shapes.borderRadius(999),
            ),
          ),
          constraints: BoxConstraints.tightFor(
            width: side - 6,
            height: side - 6,
          ),
        ),
      ),
    );
  }

  Widget _modes(int current) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final compact = widget.compact;
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(24),
    );
    Widget label(int index, AppIconSpec icon, String text) {
      final selected = index == current;
      final color = selected ? colors.primary : colors.onSurfaceVariant;
      return Expanded(
        child: PickerTabButton(
          label: text,
          selected: selected,
          radius: 24,
          onTap: () => _switchPage(index),
          child: Center(
            child: ExcludeSemantics(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    icon,
                    size: compact ? 16 : 17,
                    fill: selected ? 1 : 0,
                    color: color,
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (compact
                                  ? theme.textTheme.labelMedium
                                  : theme.textTheme.labelLarge)
                              ?.copyWith(
                                color: color,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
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

    return Container(
      width: compact ? 172 : 202,
      height: compact ? 34 : 40,
      padding: const EdgeInsets.all(3),
      decoration: ShapeDecoration(
        color: colors.surfaceContainerHigh,
        shape: shape,
        shadows: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: .12),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 指示器跟随手势平移，翻页只更新工具栏，不重建两个网格。
          IgnorePointer(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: .5,
                heightFactor: 1,
                child: AnimatedBuilder(
                  animation: _pageController,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: Color.alphaBlend(
                        colors.primary.withValues(alpha: .19),
                        colors.surface,
                      ),
                      shape: shape,
                    ),
                  ),
                  builder: (context, child) {
                    final page = _pageController.hasClients
                        ? _pageController.page
                        : null;
                    final sign = Directionality.of(context) == TextDirection.rtl
                        ? -1
                        : 1;
                    return FractionalTranslation(
                      translation: Offset(
                        sign * (page ?? current.toDouble()),
                        0,
                      ),
                      child: child,
                    );
                  },
                ),
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              label(0, AppIcons.smile, S.current.emoji_tab),
              label(1, AppIcons.stickerOutline, S.current.sticker_tab),
            ],
          ),
        ],
      ),
    );
  }
}
