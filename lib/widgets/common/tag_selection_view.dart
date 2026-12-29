import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../l10n/s.dart';
import '../../models/tag_search_result.dart';
import '../../utils/color_utils.dart';
import '../../utils/tag_icon_list.dart';
import 'topic_selection_view.dart';

/// 搜索源由使用方提供，返回值同时包含候选项和发帖约束。
typedef TagSearch = Future<TagSearchResult> Function({
  required String query,
  required int? categoryId,
  required List<String> selectedTags,
  required int limit,
  required bool filterForInput,
});

/// 每次选择回传独立的草稿快照，提交或取消交给宿主。
class TagSelectionView extends StatefulWidget {
  final TagSearch searchTags;
  final ScrollController? scrollController;
  final ValueChanged<List<String>> onChanged;

  /// 分类 ID（用于联动过滤标签）
  final int? categoryId;

  /// 初始可用标签（降级使用）
  final List<String> availableTags;

  /// 浏览模式下将站点热门标签补在空查询结果之后，输入关键词后仅展示匹配项。
  final bool showAvailableOnEmpty;

  /// 已选中的标签
  final List<String> selectedTags;

  /// 最大可选标签数
  final int maxTags;

  /// 最小必选标签数（仅 filterForInput=true 时有效）
  final int minTags;

  /// 是否为创建话题模式（true=创建话题，false=筛选/浏览）
  ///
  /// 创建话题时：发送 filterForInput 给 API，显示必选标签组提示和最小标签数约束
  /// 筛选浏览时：不发送 filterForInput，不显示必选标签组和最小标签数约束
  final bool filterForInput;

  const TagSelectionView({
    super.key,
    required this.searchTags,
    this.scrollController,
    required this.onChanged,
    this.categoryId,
    this.availableTags = const [],
    this.showAvailableOnEmpty = false,
    required this.selectedTags,
    this.maxTags = 5,
    this.minTags = 0,
    this.filterForInput = false,
  });

  @override
  State<TagSelectionView> createState() => _TagSelectionViewState();
}

class _TagSelectionViewState extends State<TagSelectionView> {
  String _query = '';
  int _request = 0;
  late List<String> _currentSelectedTags;

  /// 动态标签搜索结果
  List<TagInfo> _searchResults = [];

  /// 必选标签组信息
  RequiredTagGroup? _requiredTagGroup;

  /// 是否正在加载
  bool _isLoading = false;

  /// 搜索防抖计时器
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    _currentSelectedTags = List.from(widget.selectedTags);
    // 初始化加载标签
    _searchTags('');
  }

  @override
  void didUpdateWidget(TagSelectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        !listEquals(oldWidget.selectedTags, widget.selectedTags) &&
        !listEquals(_currentSelectedTags, widget.selectedTags);
    if (changed) _currentSelectedTags = List.of(widget.selectedTags);
    final sourceChanged =
        oldWidget.categoryId != widget.categoryId ||
        oldWidget.filterForInput != widget.filterForInput;
    if (sourceChanged) {
      _searchResults = [];
      _requiredTagGroup = null;
    }
    if (changed || sourceChanged) {
      _searchTags(_query);
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    super.dispose();
  }

  /// 搜索标签（带防抖）
  void _onSearchChanged(String query) {
    _debounceTimer?.cancel();
    _query = query;
    if (query.isEmpty) {
      _searchTags('');
      return;
    }
    _request++;
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _searchTags(query);
    });
  }

  /// 调用 API 搜索标签
  Future<void> _searchTags(String query) async {
    _debounceTimer?.cancel();
    // 切换分类或修改已选标签都会发起新查询，只接受最新结果。
    final request = ++_request;
    setState(() => _isLoading = true);

    try {
      final result = await widget.searchTags(
        query: query,
        categoryId: widget.categoryId,
        selectedTags: List.of(_currentSelectedTags),
        limit: 8,
        filterForInput: widget.filterForInput,
      );

      if (!mounted || request != _request) return;

      setState(() {
        _searchResults = result.results;
        // 仅创建话题模式下处理必选标签组
        _requiredTagGroup = widget.filterForInput
            ? result.requiredTagGroup
            : null;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _isLoading = false;

        // 失败时也按本次查询过滤，不继续显示上一次请求的候选项。
        final needle = query.trim().toLowerCase();
        _searchResults = widget.availableTags
            .where((tag) => tag.toLowerCase().contains(needle))
            .map((tag) => TagInfo(name: tag, text: tag, count: 0))
            .toList();
      });
    }
  }

  void _setTag(String tag, bool selected) {
    final current = _currentSelectedTags;
    // 列表更新前同一帧的连续点击不能反向操作或越过上限。
    if (current.contains(tag) == selected) return;
    if (selected && current.length >= widget.maxTags) return;
    final next = List<String>.unmodifiable([
      for (final item in current)
        if (item != tag) item,
      if (selected) tag,
    ]);
    setState(() => _currentSelectedTags = next);
    widget.onChanged(next);

    // 选中后重新搜索以更新 required_tag_group 状态
    _searchTags(_query);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = _currentSelectedTags;
    final count = selected.length;
    final full = count >= widget.maxTags;
    final required = _requiredTagGroup;
    final notice = switch (required) {
      final group? => l10n.tag_requiredGroupWarning(group.name, group.minCount),
      _ when full => l10n.tag_maxTagsReached(widget.maxTags),
      _ when widget.filterForInput && count < widget.minTags =>
        l10n.createTopic_minTags(widget.minTags),
      _ => null,
    };

    final names = selected.toSet();
    final candidates = [
      for (final tag in _searchResults)
        if (names.add(tag.name)) tag,
      if (widget.showAvailableOnEmpty &&
          !widget.filterForInput &&
          _query.isEmpty)
        for (final name in widget.availableTags)
          if (names.add(name)) TagInfo(name: name, text: name, count: 0),
    ];
    return TopicSelectionList(
      scrollController: widget.scrollController,
      hint: widget.filterForInput
          ? l10n.tag_searchWithMax(count, widget.maxTags)
          : count == 0
          ? l10n.tag_searchHint
          : l10n.tag_searchWithCount(count),
      onSearch: _onSearchChanged,
      busy: _isLoading,
      empty: _query.isEmpty ? l10n.tag_noTags : l10n.tag_noTagsFound,
      selected: selected,
      onRemove: (index) => _setTag(selected[index], false),
      notice: notice,
      itemCount: candidates.length,
      itemBuilder: (_, index) {
        final tag = candidates[index];
        return FluxListItem(
          key: ValueKey(tag.name),
          index: index,
          count: candidates.length,
          color: FluxTheme.of(context).colors.panel,
          gap: FluxListGroup.defaultGap,
          child: FluxListRow(
            leading: TopicTagIcon(name: tag.name),
            title: Text(tag.text, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: tag.count > 0
                ? Text(l10n.tag_topicCount(tag.count))
                : null,
            trailing: AppIcon(full ? AppIcons.block : AppIcons.plusCircle),
            enabled: !full,
            onTap: () => _setTag(tag.name, true),
          ),
        );
      },
    );
  }
}

/// 标签列表和快捷筛选共用站点图标，图标缺失时使用标签轮廓。
class TopicTagIcon extends StatelessWidget {
  const TopicTagIcon({super.key, required this.name, this.size = 20});

  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final info = TagIconList.get(name);
    return SizedBox.square(
      dimension: size,
      child: info == null
          ? AppIcon(AppIcons.tag, size: size)
          : FittedBox(
              child: FaIcon(
                info.icon,
                size: size,
                color: ColorUtils.themed(info.color, FluxTheme.of(context)),
              ),
            ),
    );
  }
}
