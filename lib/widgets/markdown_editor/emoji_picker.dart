import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/emoji.dart';
import '../../providers/discourse_providers.dart';
import '../../services/emoji_handler.dart';
import '../../services/discourse_cache_manager.dart';
import '../../utils/dialog_utils.dart';
import '../common/scroll_image_loader.dart';
import 'emoji_grid_cache.dart';
import 'emoji_keycap.dart';
import 'picker_interaction.dart';
import 'picker_search_header.dart';
import 'picker_tab_indicator.dart';

import '../../l10n/s.dart';

const _emojiGrid = SliverGridDelegateWithMaxCrossAxisExtent(
  maxCrossAxisExtent: 46,
  mainAxisExtent: 38,
);

/// 常用表情的 Key
const String _recentEmojisKey = 'recent_emojis';

/// 最多保存的常用表情数量
const int _maxRecentEmojis = 30;

/// 最近使用的表情名（新 → 旧）。表情面板与快捷回复的最近表情条共用
Future<List<String>> loadRecentEmojiNames() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getStringList(_recentEmojisKey) ?? const [];
}

/// 记一次表情使用（挪到最前）
Future<void> recordRecentEmoji(String name) async {
  final prefs = await SharedPreferences.getInstance();
  final names = [
    name,
    ...?prefs.getStringList(_recentEmojisKey)?.where((n) => n != name),
  ];
  await prefs.setStringList(
    _recentEmojisKey,
    names.length > _maxRecentEmojis
        ? names.sublist(0, _maxRecentEmojis)
        : names,
  );
}

class EmojiPicker extends ConsumerStatefulWidget {
  final Function(Emoji) onEmojiSelected;
  final ScrollController? scrollController;

  /// 列表末尾的留白，方便将最后一排滚到悬浮工具栏上方。
  final double bottomPadding;

  /// 搜索用内联视图(桌面悬浮弹层场景:bottomSheet 会被压在
  /// OverlayEntry 弹层下面,且交互割裂),false 走 bottomSheet
  final bool inlineSearch;

  /// 紧凑模式(桌面悬浮弹层):顶部圆角交给弹层壳,分类栏收紧
  final bool compact;

  /// 组合面板统一从底栏搜索，独立选择器保留顶部入口。
  final bool showSearchButton;

  /// 非空则挂载后自动弹出搜索面板并预填该词(编辑器 `:` 浮层的
  /// 「更多」入口)。
  final String? initialSearch;

  const EmojiPicker({
    super.key,
    required this.onEmojiSelected,
    this.scrollController,
    this.bottomPadding = 0,
    this.inlineSearch = false,
    this.compact = false,
    this.showSearchButton = true,
    this.initialSearch,
  });

  @override
  ConsumerState<EmojiPicker> createState() => EmojiPickerState();
}

class EmojiPickerState extends ConsumerState<EmojiPicker>
    with AutomaticKeepAliveClientMixin {
  List<String> _recentEmojiNames = [];

  /// 面板打开时快照，避免实时刷新影响体验
  List<String> _recentEmojiSnapshot = const [];

  final ScrollController _tabScrollController = ScrollController();
  final GlobalKey _contentAreaKey = GlobalKey();
  List<GlobalKey> _groupKeys = [];

  /// 当前激活的 group index。用 ValueNotifier 不用 setState ——
  /// 滚动时这个值频繁变,如果走 setState 会 rebuild 整个 emoji panel,
  /// 几十张 emoji widget 全 build 一遍,卡。改 notifier 后只 TabBar 监听。
  final ValueNotifier<int> _activeGroupIndex = ValueNotifier<int>(0);

  final _cache = EmojiGridCache();
  late final _navigation = PickerGroupNavigation(gridCache: _cache);
  bool _scrollThrottled = false;

  /// 内联搜索态(仅 widget.inlineSearch 时进入):内容区切换为搜索视图
  bool _searching = false;

  /// initialSearch 只消费一次 —— 面板保活(wantKeepAlive),不设标志会在
  /// 每次 rebuild 时反复弹搜索面板。
  bool _initialSearchHandled = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadRecentEmojis();
  }

  @override
  void dispose() {
    _navigation.interrupt();
    _cache.dispose();
    _activeGroupIndex.dispose();
    _tabScrollController.dispose();
    super.dispose();
  }

  // ==================== 常用表情 ====================

  Future<void> _loadRecentEmojis() async {
    final prefs = await SharedPreferences.getInstance();
    final names = prefs.getStringList(_recentEmojisKey) ?? [];
    if (mounted && names.isNotEmpty) {
      setState(() {
        _recentEmojiNames = names;
        _recentEmojiSnapshot = names.toList();
      });
    }
  }

  Future<void> _saveRecentEmoji(String emojiName) async {
    _recentEmojiNames.remove(emojiName);
    _recentEmojiNames.insert(0, emojiName);
    if (_recentEmojiNames.length > _maxRecentEmojis) {
      _recentEmojiNames = _recentEmojiNames.sublist(0, _maxRecentEmojis);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_recentEmojisKey, _recentEmojiNames);
    // 不调用 setState，下次打开面板时才更新显示
  }

  void _onEmojiTap(Emoji emoji) {
    _saveRecentEmoji(emoji.name);
    widget.onEmojiSelected(emoji);
  }

  // ==================== 滚动锚点 ====================

  void _interruptNavigation(PointerEvent _) {
    if (!_navigation.isAnimating) return;
    _navigation.interrupt();
    _onScroll();
  }

  void _onScroll() {
    if (_navigation.isAnimating || _scrollThrottled) return;
    _scrollThrottled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scrollThrottled = false;
      if (mounted && !_navigation.isAnimating) _updateActiveGroup();
    });
  }

  void _updateActiveGroup() {
    final area = _contentAreaKey.currentContext;
    if (area == null || _groupKeys.isEmpty) return;
    final activeIndex = pickerVisibleGroup(_groupKeys, area);
    if (_activeGroupIndex.value != activeIndex) {
      _activeGroupIndex.value = activeIndex;
      _ensureTabVisible(activeIndex);
    }
  }

  Future<void> _scrollToGroup(int index) async {
    if (index < 0 || index >= _groupKeys.length) return;
    final ctx = _groupKeys[index].currentContext;
    if (ctx == null) return;
    _activeGroupIndex.value = index;
    _ensureTabVisible(index);
    await _navigation.reveal(ctx);
  }

  void _ensureTabVisible(int index) {
    centerPickerTab(
      _tabScrollController,
      index,
      _minTabWidth,
      reduced: isReducedMotionEnabled(context),
    );
  }

  // ==================== 搜索 ====================

  void openSearch() {
    final emojiGroups = ref.read(emojiGroupsProvider).value;
    if (emojiGroups == null || emojiGroups.isEmpty) return;
    if (widget.inlineSearch) {
      setState(() => _searching = true);
    } else {
      _showSearchDialog(context, emojiGroups);
    }
  }

  Future<void> _showSearchDialog(
    BuildContext context,
    Map<String, List<Emoji>>? emojiGroups, {
    String? initialQuery,
  }) async {
    if (emojiGroups == null || emojiGroups.isEmpty) return;
    final allEmojis = emojiGroups.values.expand((e) => e).toList();
    final onSelected = widget.onEmojiSelected;

    final selectedEmoji = await showAppBottomSheet<Emoji>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: FluxSwatches.transparent,
      builder: (context) =>
          _EmojiSearchSheet(allEmojis: allEmojis, initialQuery: initialQuery),
    );

    if (selectedEmoji != null) {
      _saveRecentEmoji(selectedEmoji.name);
      onSelected(selectedEmoji);
    }
  }

  // ==================== 构建 ====================

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final emojisAsync = ref.watch(emojiGroupsProvider);

    // 从编辑器 `:` 浮层的「更多」进来:等 emoji 表就绪后自动开搜索并预填
    final pendingSearch = widget.initialSearch;
    if (!_initialSearchHandled &&
        pendingSearch != null &&
        pendingSearch.isNotEmpty &&
        emojisAsync.value != null) {
      _initialSearchHandled = true;
      final groups = emojisAsync.value;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _showSearchDialog(context, groups, initialQuery: pendingSearch);
      });
    }

    return ClipRect(
      child: Container(
        decoration: ShapeDecoration(
          color: FluxTheme.of(context).colorScheme.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: widget.compact
                ? null
                : BorderRadius.vertical(top: context.shapes.radius(16)),
          ),
        ),
        child: (() {
          final emojis = emojisAsync.value;
          if (emojis != null) return _buildContent(emojis);
          return emojisAsync.when(
            data: _buildContent,
            loading: () => const Center(child: FluxSpinner()),
            error: (err, stack) => Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppIcon(
                    AppIcons.error,
                    size: 48,
                    color: FluxTheme.of(context).colorScheme.outline,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    S.current.emoji_loadFailed,
                    style: TextStyle(
                      color: FluxTheme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                  FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: () => ref.invalidate(emojiGroupsProvider),
                    child: Text(S.current.common_retry),
                  ),
                ],
              ),
            ),
          );
        })(),
      ),
    );
  }

  Widget _buildContent(Map<String, List<Emoji>> emojiGroups) {
    final groupKeys = [
      for (final entry in emojiGroups.entries)
        if (entry.value.isNotEmpty) entry.key,
    ];
    if (groupKeys.isEmpty) {
      return Center(child: Text(S.current.emoji_notFound));
    }

    // 内联搜索态:整个内容区切换为搜索视图(桌面悬浮弹层场景)
    if (_searching) {
      return _EmojiSearchView(
        allEmojis: emojiGroups.values.expand((e) => e).toList(),
        onSelected: _onEmojiTap,
        onClose: () => setState(() => _searching = false),
        bottomPadding: widget.bottomPadding,
      );
    }

    // 构建最近使用的表情（使用快照）
    final recentEmojis = <Emoji>[];
    final recentNames = _recentEmojiSnapshot;
    if (recentNames.isNotEmpty) {
      final allEmojisMap = <String, Emoji>{};
      for (final group in emojiGroups.values) {
        for (final emoji in group) {
          allEmojisMap[emoji.name] = emoji;
        }
      }
      for (final name in recentNames) {
        final emoji = allEmojisMap[name];
        if (emoji != null) recentEmojis.add(emoji);
      }
    }

    final hasRecent = recentEmojis.isNotEmpty;
    final totalGroups = (hasRecent ? 1 : 0) + groupKeys.length;

    // 确保 keys 数量正确
    while (_groupKeys.length < totalGroups) {
      _groupKeys.add(GlobalKey());
    }
    if (_groupKeys.length > totalGroups) {
      _groupKeys = _groupKeys.sublist(0, totalGroups);
    }

    return Column(
      children: [
        _buildTabBar(emojiGroups, groupKeys, hasRecent),
        Expanded(
          key: _contentAreaKey,
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (event) {
              if (event.depth == 0) _onScroll();
              return false;
            },
            child: Listener(
              onPointerDown: _interruptNavigation,
              onPointerSignal: _interruptNavigation,
              child: CustomScrollView(
                primary: false,
                controller: widget.scrollController,
                scrollCacheExtent: const ScrollCacheExtent.pixels(
                  EmojiGridCache.margin,
                ),
                slivers: _buildSlivers(
                  emojiGroups,
                  groupKeys,
                  hasRecent,
                  recentEmojis,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  double get _minTabWidth => widget.compact ? 34 : 36;

  Widget _buildTabBar(
    Map<String, List<Emoji>> emojiGroups,
    List<String> groupKeys,
    bool hasRecent,
  ) {
    final colors = FluxTheme.of(context).colorScheme;
    final compact = widget.compact;
    final count = (hasRecent ? 1 : 0) + groupKeys.length;
    final indicatorWidth = compact ? 30.0 : 34.0;

    return RepaintBoundary(
      child: Padding(
        padding: compact
            ? EdgeInsets.zero
            : const EdgeInsets.fromLTRB(4, 5, 4, 3),
        child: Row(
          children: [
            if (widget.showSearchButton) ...[
              FluxIconButton(
                icon: AppIcon(AppIcons.magnifier, size: 20),
                density: compact ? FluxDensity.compact : null,
                onPressed: openSearch,
                label: S.current.emoji_searchTooltip,
              ),
              Container(height: 20, width: 1, color: colors.outlineVariant),
            ],
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // 一屏放得下就均分，溢出后按最小槽宽滚动，和居中定位共用尺寸。
                  final slot =
                      ((constraints.maxWidth - 2 * pickerTabPadding) / count)
                          .clamp(_minTabWidth, compact ? 38.0 : 46.0);
                  return SizedBox(
                    height: compact ? 36 : 42,
                    child: SingleChildScrollView(
                      controller: _tabScrollController,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: pickerTabPadding,
                      ),
                      child: SizedBox(
                        width: count * slot,
                        child: Stack(
                          children: [
                            PickerTabIndicator(
                              activeIndex: _activeGroupIndex,
                              count: count,
                              slotWidth: slot,
                              width: indicatorWidth,
                              margin: (slot - indicatorWidth) / 2,
                            ),
                            Row(
                              children: List.generate(count, (index) {
                                return _category(
                                  index,
                                  slot,
                                  emojiGroups,
                                  groupKeys,
                                  hasRecent,
                                );
                              }),
                            ),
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
      ),
    );
  }

  Widget _category(
    int index,
    double slot,
    Map<String, List<Emoji>> groups,
    List<String> groupKeys,
    bool hasRecent,
  ) {
    final colors = FluxTheme.of(context).colorScheme;
    final count = groupKeys.length + (hasRecent ? 1 : 0);
    final key = hasRecent && index == 0
        ? null
        : groupKeys[hasRecent ? index - 1 : index];
    final label = key == null
        ? S.current.common_recentlyUsed
        : _formatGroupName(key);
    return ValueListenableBuilder<int>(
      valueListenable: _activeGroupIndex,
      child: key == null
          ? null
          : _EmojiCell(
              name: groups[key]!.first.name,
              width: 22,
              height: 22,
              decodeSize: 48,
            ),
      builder: (_, raw, icon) {
        final selected = raw.clamp(0, count - 1) == index;
        return PickerTabButton(
          label: label,
          radius: 13,
          selected: selected,
          onTap: () => _scrollToGroup(index),
          child: SizedBox(
            width: slot,
            child: Center(
              child: icon == null
                  ? AppIcon(
                      AppIcons.clock,
                      size: 20,
                      color: selected
                          ? colors.onPrimaryContainer
                          : colors.onSurfaceVariant,
                    )
                  : Transform.scale(scale: selected ? 1.12 : 1, child: icon),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildSlivers(
    Map<String, List<Emoji>> emojiGroups,
    List<String> groupKeys,
    bool hasRecent,
    List<Emoji> recentEmojis,
  ) {
    final slivers = <Widget>[];
    int keyIndex = 0;

    if (hasRecent) {
      slivers.add(
        SliverToBoxAdapter(
          child: PickerSectionHeader(
            S.current.common_recentlyUsed,
            key: _groupKeys[keyIndex],
          ),
        ),
      );
      slivers.add(_buildEmojiSliverGrid(recentEmojis));
      keyIndex++;
    }

    for (final groupKey in groupKeys) {
      slivers.add(
        SliverToBoxAdapter(
          child: PickerSectionHeader(
            _formatGroupName(groupKey),
            key: _groupKeys[keyIndex],
          ),
        ),
      );
      slivers.add(_buildEmojiSliverGrid(emojiGroups[groupKey]!));
      keyIndex++;
    }

    // 底部留白
    if (widget.bottomPadding > 0) {
      slivers.add(
        SliverToBoxAdapter(child: SizedBox(height: widget.bottomPadding)),
      );
    }

    return slivers;
  }

  Widget _buildEmojiSliverGrid(List<Emoji> emojis) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      sliver: CachedEmojiGrid(
        cache: _cache,
        child: SliverGrid(
          delegate: SliverChildBuilderDelegate(
            (_, index) =>
                _EmojiButton(emoji: emojis[index], onSelected: _onEmojiTap),
            addAutomaticKeepAlives: false,
            childCount: emojis.length,
          ),
          gridDelegate: _emojiGrid,
        ),
      ),
    );
  }

  String _formatGroupName(String name) {
    if (name.isEmpty) return S.current.emoji_tab;
    if (name == 'smileys_&_emotion') return S.current.emoji_smileys;
    if (name == 'people_&_body') return S.current.emoji_people;
    if (name == 'animals_&_nature') return S.current.emoji_animals;
    if (name == 'food_&_drink') return S.current.emoji_food;
    if (name == 'activities') return S.current.emoji_activities;
    if (name == 'travel_&_places') return S.current.emoji_travel;
    if (name == 'objects') return S.current.emoji_objects;
    if (name == 'symbols') return S.current.emoji_symbols;
    if (name == 'flags') return S.current.emoji_flags;
    return name.replaceAll('_&_', ' & ').replaceAll('_', ' ').capitalize();
  }
}

/// 网格委托已隔离每格重绘，分类和两种搜索共用同一套触摸反馈。
class _EmojiButton extends StatelessWidget {
  const _EmojiButton({
    required this.emoji,
    required this.onSelected,
    this.decodeSize = 64,
  });
  final Emoji emoji;
  final ValueChanged<Emoji> onSelected;
  final int decodeSize;

  @override
  Widget build(BuildContext context) {
    void select() {
      HapticFeedback.selectionClick();
      onSelected(emoji);
    }

    return FluxPressable(
      onTap: select,
      quiet: true,
      borderRadius: context.shapes.borderRadius(8),
      child: PickerCellFeedback(
        onPreviewSelected: select,
        previewBuilder: (anchor, size) => EmojiKeycap(
          anchor: anchor,
          overlaySize: size,
          name: emoji.name,
          // 直接复用格子已解码的图片，长按不发起第二次网络请求。
          image: _EmojiCell(name: emoji.name, decodeSize: decodeSize),
        ),
        child: FluxTooltip(
          triggerMode: TooltipTriggerMode.manual,
          message: ':${emoji.name}:',
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: _EmojiCell(name: emoji.name, decodeSize: decodeSize),
          ),
        ),
      ),
    );
  }
}

extension StringExtension on String {
  String capitalize() {
    if (isEmpty) return this;
    // 按字素簇取首字符:分组名可能以增补平面 emoji 开头(如 "🍟 藤田言音"),
    // this[0] 会把代理对从中间切开,渲染成乱码。
    final chars = characters;
    return "${chars.first.toUpperCase()}${chars.skip(1).join()}";
  }
}

/// 单个 emoji 图片 cell:BlobImageProvider(零 sqlite 寻址)+ 解码
/// 尺寸约束 + 淡底占位。
///
/// 占位是 Telegram 双端同款的 ~6% alpha 圆角底 —— 几乎不可见,但消除
/// 冷缓存下"空白格子逐个蹦图"的观感;图就绪直接替换,无过渡动画,
/// 稳态零视觉差异。
class _EmojiCell extends StatelessWidget {
  const _EmojiCell({
    required this.name,
    required this.decodeSize,
    this.width,
    this.height,
  });

  final String name;
  final int decodeSize;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    return Image(
      image: ResizeImage(
        emojiImageProvider(EmojiHandler().getEmojiUrl(name)),
        width: decodeSize,
        height: decodeSize,
        policy: ResizeImagePolicy.fit,
      ),
      width: width,
      height: height,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) return child;
        ScrollImageLoader.pending(context);
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: FluxTheme.of(context).colorScheme.onSurfaceVariant
                .withValues(alpha: 0.06),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
            ),
          ),
          child: SizedBox(width: width, height: height),
        );
      },
      errorBuilder: (_, _, _) => SizedBox(width: width, height: height),
    );
  }
}

/// 内联表情搜索视图(桌面悬浮弹层用:替换面板内容区,不弹 sheet)。
///
/// 顶部小搜索框(自动聚焦)+ 结果 grid;返回按钮/Esc 由外层弹层管,
/// 这里只提供关闭回调按钮。选中走 [onSelected](记最近使用后回调编辑器),
/// 不自动退出搜索态 —— 与弹层"连续选择"语义一致。
class _EmojiSearchView extends StatefulWidget {
  final List<Emoji> allEmojis;
  final ValueChanged<Emoji> onSelected;
  final VoidCallback onClose;

  /// 沿用独立选择器的底部留白。
  final double bottomPadding;

  const _EmojiSearchView({
    required this.allEmojis,
    required this.onSelected,
    required this.onClose,
    this.bottomPadding = 0,
  });

  @override
  State<_EmojiSearchView> createState() => _EmojiSearchViewState();
}

class _EmojiSearchViewState extends State<_EmojiSearchView> {
  final _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      setState(() => _query = _searchController.text.toLowerCase().trim());
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    final results = _query.isEmpty
        ? <Emoji>[]
        : widget.allEmojis.where((emoji) {
            return emoji.name.toLowerCase().contains(_query) ||
                emoji.searchAliases.any(
                  (alias) => alias.toLowerCase().contains(_query),
                );
          }).toList();

    return Column(
      children: [
        PickerSearchInlineHeader(
          controller: _searchController,
          focusNode: _searchFocusNode,
          hintText: S.current.emoji_searchHint,
          showClear: _query.isNotEmpty,
          onClose: widget.onClose,
        ),
        Expanded(
          child: _query.isEmpty
              ? Center(
                  child: Text(
                    S.current.emoji_searchPrompt,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              : results.isEmpty
              ? Center(
                  child: Text(
                    S.current.emoji_searchNotFound,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              : GridView.builder(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    8,
                    12,
                    12 + widget.bottomPadding,
                  ),
                  gridDelegate: _emojiGrid,
                  itemCount: results.length,
                  addAutomaticKeepAlives: false,
                  itemBuilder: (context, index) => _EmojiButton(
                    emoji: results[index],
                    onSelected: widget.onSelected,
                  ),
                ),
        ),
      ],
    );
  }
}

/// 表情搜索面板 (Bottom Sheet)
class _EmojiSearchSheet extends StatefulWidget {
  final List<Emoji> allEmojis;

  /// 预填的搜索词(从编辑器 `:` 浮层带过来)。
  final String? initialQuery;

  const _EmojiSearchSheet({required this.allEmojis, this.initialQuery});

  @override
  State<_EmojiSearchSheet> createState() => _EmojiSearchSheetState();
}

class _EmojiSearchSheetState extends State<_EmojiSearchSheet> {
  final _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      setState(() => _query = _searchController.text.toLowerCase().trim());
    });
    final initial = widget.initialQuery;
    if (initial != null && initial.isNotEmpty) {
      // 先塞文本再让 listener 同步 _query;光标落到词尾方便接着改
      _searchController.value = TextEditingValue(
        text: initial,
        selection: TextSelection.collapsed(offset: initial.length),
      );
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final mediaQuery = MediaQuery.of(context);

    final results = _query.isEmpty
        ? <Emoji>[]
        : widget.allEmojis.where((emoji) {
            return emoji.name.toLowerCase().contains(_query) ||
                emoji.searchAliases.any(
                  (alias) => alias.toLowerCase().contains(_query),
                );
          }).toList();

    return FluxSheetScaffold(
      showCloseButton: false,
      contentPadding: EdgeInsets.zero,
      maxHeightFactor: 0.8,
      child: Column(
        children: [
          PickerSearchSheetHeader(
            controller: _searchController,
            focusNode: _searchFocusNode,
            hintText: S.current.emoji_searchHint,
            showClear: _query.isNotEmpty,
          ),

          // 内容区域
          Expanded(
            child: _query.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AppIcon(
                          AppIcons.smile,
                          size: 48,
                          color: theme.colorScheme.outline.withValues(
                            alpha: 0.5,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          S.current.emoji_searchPrompt,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                : results.isEmpty
                ? Center(
                    child: Text(
                      S.current.emoji_searchNotFound,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : GridView.builder(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      16,
                      16,
                      mediaQuery.viewInsets.bottom + 16,
                    ),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 48,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                        ),
                    itemCount: results.length,
                    addAutomaticKeepAlives: false,
                    itemBuilder: (context, index) => _EmojiButton(
                      emoji: results[index],
                      decodeSize: 80,
                      onSelected: (emoji) {
                        FocusScope.of(context).unfocus();
                        Navigator.pop(context, emoji);
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
