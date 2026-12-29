import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';

/// 分类和标签共用搜索、可移除的已选项与按需构建的候选列表。
/// 唯一的纵向视口直接接收宿主的控制器，搜索无结果时也能继续拖动。
class TopicSelectionList extends StatefulWidget {
  TopicSelectionList({
    super.key,
    required this.hint,
    required this.onSearch,
    required this.empty,
    required this.itemCount,
    required this.itemBuilder,
    this.scrollController,
    this.busy = false,
    this.notice,
    this.selected = const [],
    this.onRemove,
  }) : assert(selected.isEmpty || onRemove != null);

  final String hint;
  final ValueChanged<String> onSearch;
  final String empty;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ScrollController? scrollController;
  final bool busy;
  final String? notice;
  final List<String> selected;
  final ValueChanged<int>? onRemove;

  @override
  State<TopicSelectionList> createState() => _TopicSelectionListState();
}

class _TopicSelectionListState extends State<TopicSelectionList> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _hasText = false;

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Widget _search(BuildContext context) {
    final theme = FluxTheme.of(context);
    void query(String value) {
      final position = Scrollable.of(context).position;
      if (position.pixels > 0) position.jumpTo(0);
      if (_hasText != value.isNotEmpty) {
        setState(() => _hasText = value.isNotEmpty);
      }
      widget.onSearch(value);
    }

    return ColoredBox(
      color: theme.colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 12),
        child: FluxInputShell(
          radius: 24,
          color: theme.colors.panelHigh,
          child: FluxTextField(
            controller: _controller,
            focusNode: _focus,
            onChanged: query,
            textInputAction: TextInputAction.search,
            textAlignVertical: TextAlignVertical.center,
            decoration: FluxInputDecoration(
              hintText: widget.hint,
              prefixIcon: widget.busy
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: FluxSpinner(size: 20),
                    )
                  : AppIcon(AppIcons.magnifier, size: 20),
              suffixIcon: !_hasText
                  ? null
                  : FluxIconButton(
                      label: context.l10n.common_clear,
                      icon: AppIcon(AppIcons.close, size: 18),
                      onPressed: () {
                        _controller.clear();
                        _focus.requestFocus();
                        query('');
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final selected = widget.selected;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: CustomScrollView(
        primary: false,
        controller: widget.scrollController,
        slivers: [
          PinnedHeaderSliver(child: Builder(builder: _search)),
          if (widget.notice case final message?)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  message,
                  style: theme.text.detail.copyWith(color: colors.accent),
                ),
              ),
            ),
          // 论坛偏好可选数百项，横向按需创建，给候选列表留出空间。
          if (selected.isNotEmpty)
            SliverToBoxAdapter(
              child: SizedBox(
                height: theme.density.minTarget + FluxSpacing.small,
                child: LayoutBuilder(
                  builder: (context, bounds) => ListView.separated(
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(bottom: 8),
                    itemCount: selected.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, index) => ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: bounds.maxWidth),
                      child: FluxInputChip(
                        label: Text(selected[index]),
                        deleteIcon: AppIcon(AppIcons.close, size: 16),
                        onDeleted: () => widget.onRemove!(index),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (widget.itemCount == 0)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: widget.busy
                    ? const SizedBox.shrink()
                    : Text(
                        widget.empty,
                        style: theme.text.body.copyWith(
                          color: colors.secondary,
                        ),
                      ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 16),
              sliver: SliverList.builder(
                itemCount: widget.itemCount,
                itemBuilder: widget.itemBuilder,
              ),
            ),
        ],
      ),
    );
  }
}
