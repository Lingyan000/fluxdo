import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import 'inline_search_bar.dart';

/// 可搜索的 AppBar
/// 支持正常模式（显示标题）和搜索模式（显示输入框）之间的切换
class SearchableAppBar extends StatefulWidget implements FluxBarWithBackground {
  /// 正常模式下显示的标题
  final String title;
  final bool? centerTitle;
  @override
  final FluxBarBackground? backgroundMode;

  /// 搜索模式下是否显示右侧提交搜索图标（即时过滤场景可关闭）。
  final bool showSubmitSearchButton;

  /// 非搜索模式下附加在底部的组件（如 [FluxMenuTabBar] / [FluxTabBar]）。
  final PreferredSizeWidget? bottom;

  /// 是否处于搜索模式
  final bool isSearchMode;

  /// 手机搜索已有结果列表，允许其滚入顶栏下方。
  final bool scrollResults;

  /// 即时过滤同一个列表，进入和退出搜索时保留原来的滚动遮挡。
  final bool searchInPlace;

  /// 点击搜索按钮时的回调
  final VoidCallback onSearchPressed;

  /// 点击关闭搜索按钮时的回调
  final VoidCallback onCloseSearch;

  /// 提交搜索时的回调
  final ValueChanged<String> onSearch;

  /// 搜索框文字变化时的回调
  final ValueChanged<String>? onSearchChanged;

  /// 非竖屏手机的搜索栏可在提交操作旁提供筛选。竖屏手机由结果区承接。
  final VoidCallback? onFilterPressed;

  /// 过滤器是否激活（显示指示点）
  final bool filterActive;

  /// 搜索框的初始值
  final String? initialSearchText;

  /// 搜索框提示文字
  final String searchHint;

  /// 返回按钮回调（为 null 则使用默认返回逻辑）
  final VoidCallback? onBackPressed;

  /// 非搜索模式下是否显示搜索按钮
  final bool showSearchButton;

  /// 注入到 actions 末尾的额外按钮（仅在非搜索模式生效）。
  final List<Widget> trailingActions;

  const SearchableAppBar({
    super.key,
    required this.title,
    this.centerTitle,
    this.backgroundMode,
    this.showSubmitSearchButton = true,
    this.bottom,
    required this.isSearchMode,
    this.scrollResults = false,
    this.searchInPlace = false,
    required this.onSearchPressed,
    required this.onCloseSearch,
    required this.onSearch,
    this.onSearchChanged,
    this.onFilterPressed,
    this.filterActive = false,
    this.initialSearchText,
    this.searchHint = '',
    this.onBackPressed,
    this.showSearchButton = true,
    this.trailingActions = const [],
  });

  @override
  State<SearchableAppBar> createState() => _SearchableAppBarState();

  @override
  Size get preferredSize => Size.fromHeight(
    FluxPageBar.standardHeight +
        (!isSearchMode && bottom != null ? bottom!.preferredSize.height : 0),
  );
}

class _SearchableAppBarState extends State<SearchableAppBar> {
  late final _searchController = TextEditingController(
    text: widget.initialSearchText,
  );
  final _focusNode = FocusNode();

  @override
  void didUpdateWidget(SearchableAppBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isSearchMode && widget.isSearchMode) {
      // 上一次的文字保留到退场结束。重新进入时取当前搜索范围的初始值。
      _searchController.text = widget.initialSearchText ?? '';
      _focusNode.requestFocus();
    } else if (oldWidget.isSearchMode && !widget.isSearchMode) {
      _focusNode.unfocus();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleSubmit(String value) {
    final trimmed = value.trim();
    // 手机搜索栏清除输入时也要清掉上一次提交的结果。
    if (trimmed.isNotEmpty || FluxAdaptive.isPortraitPhone(context)) {
      widget.onSearch(trimmed);
    }
  }

  void _handleClear() {
    _searchController.clear();
    widget.onSearchChanged?.call('');
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final hint = widget.searchHint.isEmpty
        ? context.l10n.common_searchHint
        : widget.searchHint;
    if (widget.isSearchMode && FluxAdaptive.isPortraitPhone(context)) {
      // 与普通状态共用 FluxPageBar 节点，退出时恢复原列表的滚动遮挡。
      return InlineSearchBar.pageBar(
        context,
        controller: _searchController,
        focusNode: _focusNode,
        hintText: hint,
        onSubmitted: _handleSubmit,
        onChanged: widget.onSearchChanged,
        onClose: widget.onCloseSearch,
        scrollResults: widget.scrollResults,
        searchInPlace: widget.searchInPlace,
      );
    }
    final theme = FluxTheme.of(context);

    return FluxPageBar(
      // 搜索结果从栏下开始，不能沿用原列表的模糊或滚动阴影。
      backgroundMode: widget.isSearchMode
          ? FluxBarBackground.solid
          : widget.backgroundMode,
      scrolledUnderElevation: widget.isSearchMode ? 0 : null,
      centerTitle: widget.isSearchMode ? false : widget.centerTitle,
      leading: widget.isSearchMode
          ? FluxIconButton(
              icon: AppIcon(AppIcons.back),
              onPressed: widget.onCloseSearch,
            )
          : (widget.onBackPressed != null
                ? FluxIconButton(
                    icon: AppIcon(AppIcons.back),
                    onPressed: widget.onBackPressed,
                  )
                : null),
      titleSpacing: widget.isSearchMode ? 0 : null,
      title: TweenAnimationBuilder<double>(
        tween: Tween(end: widget.isSearchMode ? 1.0 : 0.0),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
        builder: (context, opacity, child) {
          if (!widget.isSearchMode && opacity == 0) return Text(widget.title);
          return Opacity(
            opacity: opacity,
            child: FluxTextField(
              controller: _searchController,
              focusNode: _focusNode,
              autofocus: widget.isSearchMode,
              onSubmitted: _handleSubmit,
              onChanged: widget.onSearchChanged,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              style: theme.textTheme.bodyLarge,
              decoration: FluxInputDecoration(
                hintText: hint,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 12,
                ),
                suffixIcon: _searchController.text.isNotEmpty
                    ? FluxIconButton(
                        icon: AppIcon(AppIcons.close, size: 20),
                        onPressed: _handleClear,
                      )
                    : null,
              ).withoutBorder(),
            ),
          );
        },
      ),
      actions: widget.isSearchMode
          ? [
              if (widget.showSubmitSearchButton)
                FluxIconButton(
                  icon: AppIcon(AppIcons.magnifier),
                  onPressed: () => _handleSubmit(_searchController.text),
                  label: context.l10n.common_search,
                ),
              if (widget.onFilterPressed != null) _buildFilterButton(theme),
            ]
          : [
              if (widget.showSearchButton)
                FluxSearchAnchor(
                  child: FluxIconButton(
                    icon: AppIcon(AppIcons.magnifier),
                    onPressed: widget.onSearchPressed,
                    label: context.l10n.common_search,
                  ),
                ),
              ...widget.trailingActions,
            ],
      bottom: widget.isSearchMode ? null : widget.bottom,
    );
  }

  Widget _buildFilterButton(FluxThemeData theme) {
    return Stack(
      children: [
        FluxIconButton(
          icon: AppIcon(AppIcons.tune, fill: widget.filterActive ? 1 : 0),
          color: widget.filterActive ? theme.colors.selected : null,
          onPressed: widget.onFilterPressed,
          label: context.l10n.common_filter,
        ),
        if (widget.filterActive)
          Positioned(
            right: 8,
            top: 8,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                shape: BoxShape.circle,
              ),
            ),
          ),
      ],
    );
  }
}
