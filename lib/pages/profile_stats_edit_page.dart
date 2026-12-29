import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/profile_stats_config.dart';
import '../models/user.dart';
import '../models/connect_stats.dart';
import '../providers/core_providers.dart';
import '../providers/directory_providers.dart';
import '../providers/profile_stats_provider.dart';
import '../widgets/profile_stats_card.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_section_header.dart';
import '../widgets/settings/settings_segment_row.dart';
import '../l10n/s.dart';

/// 统计卡片编辑页
class ProfileStatsEditPage extends ConsumerStatefulWidget {
  const ProfileStatsEditPage({super.key});

  @override
  ConsumerState<ProfileStatsEditPage> createState() =>
      _ProfileStatsEditPageState();
}

class _ProfileStatsEditPageState extends ConsumerState<ProfileStatsEditPage> {
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(profileStatsConfigProvider);
    final notifier = ref.read(profileStatsConfigProvider.notifier);
    final inset = SettingsPresentation.pageInsetOf(context);
    final gap = SettingsPresentation.groupGapOf(context);

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(S.current.profileStats_editTitle),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => notifier.update(const ProfileStatsConfig()),
            child: Text(S.current.common_reset),
          ),
        ],
      ),
      scrollBody: (topInset) => ListView(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(inset, 12 + topInset, inset, 48),
        children: [
          // 预览（可拖拽排序）
          _PreviewSection(
            config: config,
            onReorder: notifier.reorderStats,
            scrollController: _scrollController,
          ),
          SizedBox(height: gap),

          // 数据源
          SettingsSectionHeader(title: S.current.profileStats_dataSource),
          const SizedBox(height: 8),
          _DataSourceSelector(config: config),
          SizedBox(height: gap),

          // 统计项选择
          SettingsSectionHeader(
            title: S.current.profileStats_selectItems,
            trailing: Padding(
              padding: const EdgeInsetsDirectional.only(
                end: FluxSpacing.medium,
              ),
              child: Text(
                '${config.enabledStats.length}',
                style: FluxTheme.of(context).textTheme.labelMedium?.copyWith(
                  color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          _StatChipGrid(config: config),
          SizedBox(height: gap),

          // 布局设置
          _LayoutSettings(config: config),
        ],
      ),
    );
  }
}

/// 预览区域（带防抖 + 拖拽排序支持）
class _PreviewSection extends ConsumerStatefulWidget {
  final ProfileStatsConfig config;
  final void Function(int oldIndex, int newIndex)? onReorder;
  final ScrollController? scrollController;
  const _PreviewSection({
    required this.config,
    this.onReorder,
    this.scrollController,
  });

  @override
  ConsumerState<_PreviewSection> createState() => _PreviewSectionState();
}

class _PreviewSectionState extends ConsumerState<_PreviewSection> {
  late StatsDataSource _effectiveSource;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _effectiveSource = widget.config.dataSource;
  }

  @override
  void didUpdateWidget(_PreviewSection old) {
    super.didUpdateWidget(old);
    if (old.config.dataSource != widget.config.dataSource) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 300), () {
        if (mounted) {
          setState(() => _effectiveSource = widget.config.dataSource);
        }
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final displayConfig = widget.config.copyWith(dataSource: _effectiveSource);
    final providerState = _watchSourceState(ref);
    final isLoading = providerState.isLoading && !providerState.hasValue;
    final hasError = providerState.hasError && !providerState.hasValue;

    return Stack(
      children: [
        ProfileStatsCardPreview(
          config: widget.config,
          values: _resolveValues(ref, displayConfig),
          onReorder: widget.onReorder,
          scrollController: widget.scrollController,
        ),
        if (isLoading)
          const Positioned(right: 12, bottom: 8, child: FluxSpinner(size: 16)),
        if (hasError)
          Positioned(
            right: 8,
            bottom: 6,
            child: FluxTooltip(
              message: S.current.profileStats_loadError,
              child: AppIcon(
                AppIcons.error,
                size: 16,
                color: FluxTheme.of(context).colorScheme.error
                    .withValues(alpha: 0.6),
              ),
            ),
          ),
      ],
    );
  }

  AsyncValue _watchSourceState(WidgetRef ref) {
    switch (_effectiveSource) {
      case StatsDataSource.summary:
        return ref.watch(userSummaryProvider);
      case StatsDataSource.connect:
        return ref.watch(connectStatsProvider);
    }
  }

  Map<ProfileStatType, int> _resolveValues(
    WidgetRef ref,
    ProfileStatsConfig config,
  ) {
    switch (config.dataSource) {
      case StatsDataSource.summary:
        return _fromSummary(ref.watch(userSummaryProvider).value);
      case StatsDataSource.connect:
        final c = ref.watch(connectStatsProvider).value;
        if (c != null) return _fromConnect(c);
        return _fromSummary(ref.watch(userSummaryProvider).value);
    }
  }

  Map<ProfileStatType, int> _fromSummary(UserSummary? s) {
    if (s == null) return {};
    return {
      ProfileStatType.daysVisited: s.daysVisited,
      ProfileStatType.postsReadCount: s.postsReadCount,
      ProfileStatType.likesReceived: s.likesReceived,
      ProfileStatType.likesGiven: s.likesGiven,
      ProfileStatType.topicCount: s.topicCount,
      ProfileStatType.postCount: s.postCount,
      ProfileStatType.timeRead: s.timeRead,
      ProfileStatType.recentTimeRead: s.recentTimeRead,
      ProfileStatType.bookmarkCount: s.bookmarkCount,
      ProfileStatType.topicsEntered: s.topicsEntered,
    };
  }

  Map<ProfileStatType, int> _fromConnect(ConnectStats c) {
    return {
      ProfileStatType.daysVisited: c.daysVisited,
      ProfileStatType.postsReadCount: c.postsRead,
      ProfileStatType.likesReceived: c.likesReceived,
      ProfileStatType.likesGiven: c.likesGiven,
      ProfileStatType.topicsEntered: c.topicsViewed,
      ProfileStatType.topicsRepliedTo: c.topicsRepliedTo,
      ProfileStatType.likesReceivedDays: c.likesReceivedDays,
      ProfileStatType.likesReceivedUsers: c.likesReceivedUsers,
    };
  }
}

/// 数据源选择
class _DataSourceSelector extends ConsumerWidget {
  final ProfileStatsConfig config;
  const _DataSourceSelector({required this.config});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(profileStatsConfigProvider.notifier);
    return Wrap(
      spacing: FluxSpacing.small,
      children: [
        for (final source in StatsDataSource.values)
          FluxChoiceChip(
            label: Text(getDataSourceLabel(source)),
            selected: config.dataSource == source,
            onSelected: (_) => notifier.setDataSource(source),
          ),
      ],
    );
  }
}

/// 统计项 Chip 网格（点击切换选中/取消，排序通过预览卡片拖拽）
class _StatChipGrid extends ConsumerWidget {
  final ProfileStatsConfig config;
  const _StatChipGrid({required this.config});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(profileStatsConfigProvider.notifier);
    final selected = config.enabledStats;
    final unselected = ProfileStatType.values
        .where((s) => !selected.contains(s))
        .toList();

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final stat in selected)
          FluxFilterChip(
            label: Text(getStatLabel(stat)),
            selected: true,
            onSelected: (_) => notifier.removeStat(stat),
            showCheckmark: false,
            density: FluxDensity.compact,
          ),
        for (final stat in unselected)
          FluxFilterChip(
            label: Text(getStatLabel(stat)),
            selected: false,
            onSelected: !isStatCompatible(stat, config.dataSource)
                ? null
                : (_) => notifier.addStat(stat),
            showCheckmark: false,
            density: FluxDensity.compact,
            tooltip: !isStatCompatible(stat, config.dataSource)
                ? S.current.profileStats_incompatibleSource
                : null,
          ),
      ],
    );
  }
}

/// 布局设置
class _LayoutSettings extends ConsumerWidget {
  final ProfileStatsConfig config;
  const _LayoutSettings({required this.config});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(profileStatsConfigProvider.notifier);

    return FluxCard(
      margin: EdgeInsets.zero,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            SettingsSegmentRow(
              label: S.current.profileStats_layoutMode,
              child: FluxSegmentedControl<StatsLayoutMode>(
                items: [
                  FluxSegment(
                    value: StatsLayoutMode.grid,
                    label: S.current.profileStats_layoutGrid,
                  ),
                  FluxSegment(
                    value: StatsLayoutMode.scroll,
                    label: S.current.profileStats_layoutScroll,
                  ),
                ],
                selected: config.layoutMode,
                onSelected: notifier.setLayoutMode,
              ),
            ),
            if (config.layoutMode == StatsLayoutMode.grid)
              SettingsSegmentRow(
                label: S.current.profileStats_columnsPerRow,
                child: FluxSegmentedControl<int>(
                  items: const [
                    FluxSegment(value: 2, label: '2'),
                    FluxSegment(value: 3, label: '3'),
                    FluxSegment(value: 4, label: '4'),
                  ],
                  selected: config.columnsPerRow,
                  onSelected: notifier.setColumnsPerRow,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
