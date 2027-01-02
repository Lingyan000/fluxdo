import 'package:common_ui/common_ui.dart' show showInteractionDialog;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/settings/settings_tiles.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_section_header.dart';
import '../l10n/s.dart';
import '../models/category.dart';
import '../models/topic.dart';
import '../models/topic_card_style.dart';
import '../providers/preferences_provider.dart';
import '../utils/responsive.dart';
import '../widgets/topic/painted_topic_card.dart';
import '../widgets/topic/topic_card.dart';
import '../widgets/topic/topic_card_appearance.dart';
import '../widgets/topic/topic_card_layout.dart';
import '../widgets/topic/topic_expandable_excerpt.dart';

/// 话题卡片样式设置页
///
/// 用实际排版预览手机话题列表，布局、字号和内容选项改动即存。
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
          builder: (ctx) => FluxAlertDialog(
            title: Text(l10n.topicCardStyle_fetchWarningTitle),
            content: Text(l10n.topicCardStyle_fetchWarningMessage),
            actions: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(l10n.common_cancel),
              ),
              FluxButton(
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
    final theme = FluxTheme.of(context);
    final style = ref.watch(
      preferencesProvider.select((p) => p.topicCardStyle),
    );
    _ensurePreviewData(context);

    final inset = SettingsPresentation.pageInsetOf(context);
    final gap = SettingsPresentation.groupGapOf(context);
    Widget buildList(double topInset) => ListView(
      padding: EdgeInsets.fromLTRB(inset, topInset + 12, inset, 12),
      children: [
        Center(
          child: ConstrainedBox(
            // 模拟 390dp 宽的首页，列表两侧各留 12dp。较窄时沿用可用宽度。
            constraints: const BoxConstraints(
              maxWidth: 390 - 2 * TopicCardAppearance.listInset,
            ),
            child: Semantics(
              label: l10n.topicCardStyle_preview,
              child: LayoutBuilder(
                builder: (context, bounds) =>
                    _buildPreviewCard(context, style, bounds.maxWidth),
              ),
            ),
          ),
        ),
        SizedBox(height: gap),
        FluxListGroup(
          children: [_buildTitleFontSizeSlider(theme, l10n, style)],
        ),
        SizedBox(height: gap),
        SettingsSectionHeader(title: l10n.topicCardStyle_avatarGroup),
        const SizedBox(height: 8),
        RadioGroup<TopicCardAvatarLayout>(
          groupValue: style.avatarLayout,
          onChanged: (v) {
            if (v != null) _update(style.copyWith(avatarLayout: v));
          },
          child: FluxListGroup(
            children: [
              SettingsRadioTile<TopicCardAvatarLayout>(
                title: l10n.topicCardStyle_avatarLayoutInline,
                description: l10n.topicCardStyle_avatarLayoutInlineDesc,
                value: TopicCardAvatarLayout.inline,
              ),
              SettingsRadioTile<TopicCardAvatarLayout>(
                title: l10n.topicCardStyle_avatarLayoutColumn,
                description: l10n.topicCardStyle_avatarLayoutColumnDesc,
                value: TopicCardAvatarLayout.column,
              ),
              SettingsSwitchTile(
                title: l10n.topicCardStyle_animatedAvatar,
                description: l10n.topicCardStyle_animatedAvatarDesc,
                value: style.animatedAvatar,
                onChanged: (v) => _update(style.copyWith(animatedAvatar: v)),
              ),
            ],
          ),
        ),
        SizedBox(height: gap),
        SettingsSectionHeader(title: l10n.topicCardStyle_fieldsGroup),
        const SizedBox(height: 8),
        FluxListGroup(
          children: [
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showAuthor,
              value: style.showAuthor,
              onChanged: (v) => _update(style.copyWith(showAuthor: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showTags,
              value: style.showTags,
              onChanged: (v) => _update(style.copyWith(showTags: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showReplies,
              value: style.showReplies,
              onChanged: (v) => _update(style.copyWith(showReplies: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showLikes,
              value: style.showLikes,
              onChanged: (v) => _update(style.copyWith(showLikes: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showViews,
              description: l10n.topicCardStyle_showViewsDesc,
              value: style.showViews,
              onChanged: (v) => _update(style.copyWith(showViews: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showExcerpt,
              description: l10n.topicCardStyle_showExcerptDesc,
              value: style.showExcerpt,
              onChanged: (v) => _update(style.copyWith(showExcerpt: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_showImages,
              description: l10n.topicCardStyle_showImagesDesc,
              value: style.showImages,
              onChanged: (v) => _update(style.copyWith(showImages: v)),
            ),
            SettingsSwitchTile(
              title: l10n.topicCardStyle_allowExcerptFetch,
              description: l10n.topicCardStyle_allowExcerptFetchDesc,
              compactDescription: l10n.topicCardStyle_allowExcerptFetchDesc,
              value: style.allowExcerptFetch,
              onChanged: _setAllowExcerptFetch,
            ),
          ],
        ),
        const SizedBox(height: 6),
        SettingsSectionNote(l10n.topicCardStyle_fieldsGroupDesc),
        SizedBox(height: gap),
        Center(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: style.isDefault
                ? null
                : () => _update(TopicCardStyle.defaults),
            icon: AppIcon(AppIcons.reset),
            child: Text(l10n.topicCardStyle_resetDefault),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );

    return SettingsScaffold(
      title: l10n.topicCardStyle_title,
      scrollBody: (topInset) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: Breakpoints.maxContentWidth,
          ),
          child: buildList(topInset),
        ),
      ),
    );
  }

  /// 实时预览:所见即所得渲染(与首页真实卡片逐像素一致)。
  ///
  /// 离散开关与布局模式变化时使用原位柔焦过渡，连续字号滑块不纳入切换键以保持实时跟手。
  Widget _buildPreviewCard(
    BuildContext context,
    TopicCardStyle style,
    double cardWidth,
  ) {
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

    final statsAvailableWidth = TopicCardAppearance.metadataWidth(
      cardWidth,
      continuous: false,
      avatarLayout: style.avatarLayout,
    );
    final Widget previewChild;
    if (!style.showExcerpt && !style.showImages) {
      final layout = TopicCardLayout.obtain(
        identity: 'style-preview:0',
        topic: _previewTopic!,
        width: cardWidth,
        theme: FluxTheme.of(context),
        category: _previewCategory,
        emojiUrlOf: topicCardEmojiUrlResolver,
        statsAvailableWidth: statsAvailableWidth,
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
          statsAvailableWidth: statsAvailableWidth,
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
    FluxThemeData theme,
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
              Expanded(
                child: FluxRowContent(
                  title: Text(
                    l10n.topicCardStyle_titleFontSize,
                    style: theme.text.rowTitle,
                  ),
                  value: Text(
                    value == 15.0
                        ? '15 (${l10n.topicCardStyle_titleFontSizeDefault})'
                        : value.toStringAsFixed(
                            value == value.roundToDouble() ? 0 : 1,
                          ),
                    style: theme.text.body.copyWith(
                      color: theme.colors.secondary,
                    ),
                  ),
                ),
              ),
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: value != 15.0
                    ? () => _update(style.copyWith(titleFontSize: 15.0))
                    : null,
                child: Text(context.l10n.common_reset),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FluxSlider(
            semanticLabel: l10n.topicCardStyle_titleFontSize,
            value: value,
            min: 13,
            max: 18,
            divisions: 10,
            formatValue: (value) =>
                value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1),
            onChanged: (v) => _update(style.copyWith(titleFontSize: v)),
          ),
        ],
      ),
    );
  }
}
