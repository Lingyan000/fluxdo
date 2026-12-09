import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart'
    show
        BlurReplaceSwitcher,
        BlurTransitionPreset,
        showInteractionDialog,
        UiEmphasisContext;
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../l10n/s.dart';
import '../models/category.dart';
import '../models/topic.dart';
import '../models/topic_card_style.dart';
import '../providers/preferences_provider.dart';
import '../utils/responsive.dart';
import '../widgets/topic/painted_topic_card.dart';
import '../widgets/topic/topic_card.dart';
import '../widgets/topic/topic_card_layout.dart';
import '../widgets/topic/topic_expandable_excerpt.dart';

/// 话题卡片样式设置页
///
/// 布局:顶部 = 实时预览卡片(假数据 + 真实自绘渲染,所见即所得),
/// 下方 = 元信息字段开关 / 头像布局 / 动态头像配置。改动即存即预览。
class TopicCardStyleSettingsPage extends ConsumerStatefulWidget {
  const TopicCardStyleSettingsPage({super.key});

  @override
  ConsumerState<TopicCardStyleSettingsPage> createState() =>
      _TopicCardStyleSettingsPageState();
}

class _TopicCardStyleSettingsPageState
    extends ConsumerState<TopicCardStyleSettingsPage> {
  /// 预览假数据:存 State 字段保证 identityHashCode 稳定
  /// (进 TopicCardLayout 的 stamp,实例漂移会导致每帧重排)
  Topic? _previewTopic;
  Category? _previewCategory;
  bool _confirmingExcerptFetch = false;

  void _ensurePreviewData(BuildContext context) {
    if (_previewTopic != null) return;
    final l10n = context.l10n;
    _previewTopic = Topic(
      id: 0,
      title: l10n.topicCardStyle_previewTopicTitle,
      slug: 'preview',
      postsCount: 25,
      replyCount: 24,
      views: 2048,
      likeCount: 128,
      excerpt: l10n.topicCardStyle_previewExcerpt,
      lastPostedAt: DateTime.now().subtract(const Duration(minutes: 5)),
      categoryId: '1',
      tags: [Tag(name: l10n.topicCardStyle_previewTag)],
      posters: [
        TopicPoster(
          userId: 0,
          description: '',
          extras: '',
          user: TopicUser(
            id: 0,
            username: 'fluxdo',
            name: l10n.topicCardStyle_previewUserName,
            avatarTemplate: '', // 空串 → 灰底占位,预览零网络依赖
          ),
        ),
      ],
    );
    _previewCategory = Category(
      id: 1,
      name: l10n.topicCardStyle_previewCategory,
      color: '25AAE2',
      textColor: 'FFFFFF',
      slug: 'preview',
    );
  }

  void _update(TopicCardStyle style) {
    ref.read(preferencesProvider.notifier).setTopicCardStyle(style);
  }

  Future<void> _setAllowExcerptFetch(bool value) async {
    if (value) {
      if (_confirmingExcerptFetch) return;
      _confirmingExcerptFetch = true;
      final l10n = context.l10n;
      final bool? confirmed;
      try {
        confirmed = await showInteractionDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(l10n.topicCardStyle_fetchWarningTitle),
            content: Text(l10n.topicCardStyle_fetchWarningMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(l10n.common_cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(l10n.topicCardStyle_confirmFetch),
              ),
            ],
          ),
        );
      } finally {
        _confirmingExcerptFetch = false;
      }
      if (!mounted || confirmed != true) return;
    }
    final style = ref.read(preferencesProvider).topicCardStyle;
    _update(style.copyWith(allowExcerptFetch: value));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final style = ref.watch(
      preferencesProvider.select((p) => p.topicCardStyle),
    );
    _ensurePreviewData(context);

    final listView = ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      children: [
        _buildSectionHeader(
          theme,
          l10n.topicCardStyle_preview,
          Symbols.preview_rounded,
        ),
        const SizedBox(height: 12),
        _buildPreviewCard(context, style),
        const SizedBox(height: 24),

        _buildSectionHeader(
          theme,
          l10n.topicCardStyle_titleFontSize,
          Symbols.format_size_rounded,
        ),
        const SizedBox(height: 12),
        SegmentedCardGroup(
          children: [_buildTitleFontSizeSlider(theme, l10n, style)],
        ),
        const SizedBox(height: 24),

        _buildSectionHeader(
          theme,
          l10n.topicCardStyle_avatarGroup,
          Symbols.account_circle_rounded,
        ),
        const SizedBox(height: 12),
        SegmentedCardGroup(
          children: [
            RadioGroup<TopicCardAvatarLayout>(
              groupValue: style.avatarLayout,
              onChanged: (v) {
                if (v != null) _update(style.copyWith(avatarLayout: v));
              },
              child: Column(
                children: [
                  RadioListTile<TopicCardAvatarLayout>(
                    title: Text(l10n.topicCardStyle_avatarLayoutInline),
                    subtitle: Text(l10n.topicCardStyle_avatarLayoutInlineDesc),
                    value: TopicCardAvatarLayout.inline,
                  ),
                  RadioListTile<TopicCardAvatarLayout>(
                    title: Text(l10n.topicCardStyle_avatarLayoutColumn),
                    subtitle: Text(l10n.topicCardStyle_avatarLayoutColumnDesc),
                    value: TopicCardAvatarLayout.column,
                  ),
                ],
              ),
            ),
            M3eSwitchListTile(
              title: Text(l10n.topicCardStyle_animatedAvatar),
              subtitle: Text(l10n.topicCardStyle_animatedAvatarDesc),
              secondary: Icon(
                Symbols.gif_box_rounded,
                color: style.animatedAvatar
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              value: style.animatedAvatar,
              onChanged: (v) => _update(style.copyWith(animatedAvatar: v)),
            ),
          ],
        ),
        const SizedBox(height: 24),

        _buildSectionHeader(
          theme,
          l10n.topicCardStyle_fieldsGroup,
          Symbols.checklist_rounded,
        ),
        const SizedBox(height: 4),
        // 骨架字段说明:分类/标题/时间/未读/头像恒定显示
        Padding(
          padding: const EdgeInsets.only(left: 26),
          child: Text(
            l10n.topicCardStyle_fieldsGroupDesc,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 12),
        SegmentedCardGroup(
          children: [
            _fieldSwitch(
              theme,
              icon: Symbols.person_rounded,
              title: l10n.topicCardStyle_showAuthor,
              value: style.showAuthor,
              onChanged: (v) => _update(style.copyWith(showAuthor: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.tag_rounded,
              title: l10n.topicCardStyle_showTags,
              value: style.showTags,
              onChanged: (v) => _update(style.copyWith(showTags: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.chat_bubble_rounded,
              title: l10n.topicCardStyle_showReplies,
              value: style.showReplies,
              onChanged: (v) => _update(style.copyWith(showReplies: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.favorite_rounded,
              title: l10n.topicCardStyle_showLikes,
              value: style.showLikes,
              onChanged: (v) => _update(style.copyWith(showLikes: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.visibility_rounded,
              title: l10n.topicCardStyle_showViews,
              subtitle: l10n.topicCardStyle_showViewsDesc,
              value: style.showViews,
              onChanged: (v) => _update(style.copyWith(showViews: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.subject_rounded,
              title: l10n.topicCardStyle_showExcerpt,
              subtitle: l10n.topicCardStyle_showExcerptDesc,
              value: style.showExcerpt,
              onChanged: (v) => _update(style.copyWith(showExcerpt: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.image_rounded,
              title: l10n.topicCardStyle_showImages,
              subtitle: l10n.topicCardStyle_showImagesDesc,
              value: style.showImages,
              onChanged: (v) => _update(style.copyWith(showImages: v)),
            ),
            _fieldSwitch(
              theme,
              icon: Symbols.cloud_download_rounded,
              title: l10n.topicCardStyle_allowExcerptFetch,
              subtitle: l10n.topicCardStyle_allowExcerptFetchDesc,
              value: style.allowExcerptFetch,
              onChanged: _setAllowExcerptFetch,
            ),
          ],
        ),
        const SizedBox(height: 24),

        Center(
          child: TextButton.icon(
            onPressed: style.isDefault
                ? null
                : () => _update(TopicCardStyle.defaults),
            icon: const Icon(Symbols.restart_alt_rounded),
            label: Text(l10n.topicCardStyle_resetDefault),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: Text(l10n.topicCardStyle_title)),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: Breakpoints.maxContentWidth,
          ),
          child: listView,
        ),
      ),
    );
  }

  /// 实时预览:所见即所得渲染(与首页真实卡片逐像素一致)。
  ///
  /// 离散开关与布局模式变化时使用原位柔焦过渡，连续字号滑块不纳入切换键以保持实时跟手。
  Widget _buildPreviewCard(BuildContext context, TopicCardStyle style) {
    final cardWidth = (MediaQuery.sizeOf(context).width - 32)
        .clamp(0.0, Breakpoints.maxContentWidth - 32)
        .toDouble();
    final discreteKey = ValueKey<Object>((
      style.avatarLayout,
      style.animatedAvatar,
      style.showAuthor,
      style.showTags,
      style.showReplies,
      style.showLikes,
      style.showViews,
      style.showExcerpt,
      style.showImages,
    ));

    // 内容预览关闭时保留原有自绘预览和统计展示方式。
    final Widget previewChild;
    if (!style.showExcerpt && !style.showImages) {
      final layout = TopicCardLayout.obtain(
        identity: 'style-preview:0',
        topic: _previewTopic!,
        width: cardWidth,
        theme: Theme.of(context),
        category: _previewCategory,
        emojiUrlOf: topicCardEmojiUrlResolver,
        statsAvailableWidth: 9999,
        style: style,
      );
      previewChild = IgnorePointer(
        key: discreteKey,
        child: SizedBox(
          width: cardWidth,
          child: PaintedTopicCard(layout: layout),
        ),
      );
    } else {
      previewChild = SizedBox(
        key: discreteKey,
        width: cardWidth,
        child: TopicCard(
          topic: _previewTopic!,
          categoryMap: {1: _previewCategory!},
          statsAvailableWidth: 9999,
          middleWidget: (style.showExcerpt || style.showImages)
              ? TopicExpandableExcerpt(
                  topic: _previewTopic!,
                  showText: style.showExcerpt,
                  showImages: style.showImages,
                  maxCollapsedLines: style.maxCollapsedLines,
                )
              : null,
        ),
      );
    }

    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: BlurReplaceSwitcher(
        preset: BlurTransitionPreset.content,
        alignment: Alignment.topCenter,
        layoutBuilder: BlurReplaceSwitcher.topLayoutBuilder,
        child: previewChild,
      ),
    );
  }

  /// 标题字号滑块:13~18sp、0.5 步进,默认 15(与 SettingsRenderer
  /// 的 DoubleSlider 同视觉;拖动即写入,预览实时重排)
  Widget _buildTitleFontSizeSlider(
    ThemeData theme,
    AppLocalizations l10n,
    TopicCardStyle style,
  ) {
    final value = style.titleFontSize;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Symbols.format_size_rounded,
                color: context.emphasis.accent,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.topicCardStyle_titleFontSize),
                    Text(
                      value == 15.0
                          ? '15 (${l10n.topicCardStyle_titleFontSizeDefault})'
                          : value.toStringAsFixed(
                              value == value.roundToDouble() ? 0 : 1,
                            ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: value != 15.0
                    ? () => _update(style.copyWith(titleFontSize: 15.0))
                    : null,
                child: Text(context.l10n.common_reset),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 滑块样式走全局主题(M3E 开 = year2023 新样式),不再本地覆盖
          Slider(
            value: value,
            min: 13,
            max: 18,
            divisions: 10,
            label: value.toStringAsFixed(
              value == value.roundToDouble() ? 0 : 1,
            ),
            onChanged: (v) => _update(style.copyWith(titleFontSize: v)),
          ),
        ],
      ),
    );
  }

  Widget _fieldSwitch(
    ThemeData theme, {
    required IconData icon,
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return M3eSwitchListTile(
      title: Text(title),
      subtitle: subtitle != null ? Text(subtitle) : null,
      secondary: Icon(
        icon,
        color: value
            ? context.emphasis.accent
            : theme.colorScheme.onSurfaceVariant,
      ),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _buildSectionHeader(ThemeData theme, String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 18, color: context.emphasis.accent),
        const SizedBox(width: 8),
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
