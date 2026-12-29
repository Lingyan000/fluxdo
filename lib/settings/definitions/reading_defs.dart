import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../pages/topic_detail_page/widgets/progress_gesture_action_meta.dart';
import '../../pages/topic_detail_page/widgets/progress_gesture_menu_settings_page.dart';
import '../../providers/preferences_provider.dart';
import '../../services/preloaded_data_service.dart';
import '../../widgets/settings/settings_tiles.dart';
import '../settings_catalog.g.dart' as settings;
import '../settings_model.dart';

/// 阅读设置数据声明
List<SettingsGroup> buildReadingGroups(BuildContext context) {
  final l10n = context.l10n;
  return [
    SettingsGroup(
      title: '',
      wrapInCard: false,
      icon: AppIcons.reading,
      items: [
        DoubleSliderModel(
          id: 'contentFontScale',
          title: l10n.appearance_contentFontSize,
          subtitle: l10n.reading_fontPreview,
          previewText: l10n.reading_fontPreviewText,
          icon: AppIcons.textSize,
          min: 0.8,
          max: 1.4,
          divisions: 12,
          labelBuilder: (v) => '${(v * 100).round()}%',
          getValue: (ref) => ref.watch(preferencesProvider).contentFontScale,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setContentFontScale(v),
          onReset: (ref) =>
              ref.read(preferencesProvider.notifier).setContentFontScale(1.0),
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.reading_contentGroup,
      icon: AppIcons.reading,
      trailing: SettingsHelpAction(
        title: l10n.reading_contentGroup,
        data: (
          summary: null,
          items: [
            (
              icon: AppIcons.boost,
              title: l10n.reading_boostDanmaku,
              body: l10n.reading_boostDanmakuDesc,
              note: null,
            ),
            (
              icon: AppIcons.motion,
              title: l10n.reading_autoPlayAnimatedSvg,
              body: l10n.reading_autoPlayAnimatedSvgDesc,
              note: null,
            ),
            if (PreloadedDataService().signaturesEnabled)
              (
                icon: AppIcons.speed,
                title: l10n.reading_adaptiveSignatureFrameRate,
                body: l10n.reading_adaptiveSignatureFrameRateDesc,
                note: null,
              ),
          ],
        ),
      ),
      items: [
        ...settings.readingTypography(l10n),
        // 服务端未启用签名插件时隐藏该开关
        if (PreloadedDataService().signaturesEnabled)
          SwitchModel(
            id: 'showSignatures',
            descriptionMode: SettingsDescriptionMode.searchOnly,
            title: l10n.reading_showSignatures,
            subtitle: l10n.reading_showSignaturesDesc,
            icon: AppIcons.pen,
            getValue: (ref) => ref.watch(preferencesProvider).showSignatures,
            onChanged: (ref, v) =>
                ref.read(preferencesProvider.notifier).setShowSignatures(v),
          ),
        SwitchModel(
          id: 'boostDanmaku',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.reading_boostDanmaku,
          subtitle: l10n.reading_boostDanmakuDesc,
          icon: AppIcons.boost,
          getValue: (ref) => ref.watch(preferencesProvider).boostDanmaku,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setBoostDanmaku(v),
        ),
        SwitchModel(
          id: 'autoPlayAnimatedSvg',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.reading_autoPlayAnimatedSvg,
          subtitle: l10n.reading_autoPlayAnimatedSvgDesc,
          icon: AppIcons.motion,
          getValue: (ref) => ref.watch(preferencesProvider).autoPlayAnimatedSvg,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setAutoPlayAnimatedSvg(v),
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.reading_browsingGroup,
      icon: AppIcons.fingerTap,
      items: [
        SwitchModel(
          id: 'longPressPreview',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.preferences_longPressPreview,
          subtitle: l10n.preferences_longPressPreviewDesc,
          icon: AppIcons.fingerTap,
          getValue: (ref) => ref.watch(preferencesProvider).longPressPreview,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setLongPressPreview(v),
        ),
        SwitchModel(
          id: 'showSuggestedTopics',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.reading_showSuggestedTopics,
          subtitle: l10n.reading_showSuggestedTopicsDesc,
          icon: AppIcons.chat,
          getValue: (ref) => ref.watch(preferencesProvider).showSuggestedTopics,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setShowSuggestedTopics(v),
        ),
        SwitchModel(
          id: 'expandRelatedLinks',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.reading_expandRelatedLinks,
          subtitle: l10n.reading_expandRelatedLinksDesc,
          icon: AppIcons.link,
          getValue: (ref) => ref.watch(preferencesProvider).expandRelatedLinks,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setExpandRelatedLinks(v),
        ),
        SwitchModel(
          id: 'openExternalLinksInAppBrowser',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.preferences_openLinksInApp,
          subtitle: l10n.preferences_openLinksInAppDesc,
          icon: AppIcons.webView,
          getValue: (ref) =>
              ref.watch(preferencesProvider).openExternalLinksInAppBrowser,
          onChanged: (ref, v) => ref
              .read(preferencesProvider.notifier)
              .setOpenExternalLinksInAppBrowser(v),
        ),
        ChoiceModel<bool>(
          id: 'readLaterInFeed',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.readLater_entry,
          icon: AppIcons.readLater,
          subtitle: l10n.reading_laterDescription,
          options: {
            false: l10n.readLater_floatingButton,
            true: l10n.readLater_homeFeed,
          },
          getValue: (ref) =>
              ref.watch(preferencesProvider.select((p) => p.readLaterInFeed)),
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setReadLaterInFeed(v),
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.reading_moreGroup,
      icon: AppIcons.chat,
      items: [
        SwitchModel(
          id: 'hideBarOnScroll',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.preferences_hideBarOnScroll,
          subtitle: l10n.preferences_hideBarOnScrollDesc,
          icon: AppIcons.traffic,
          getValue: (ref) => ref.watch(preferencesProvider).hideBarOnScroll,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setHideBarOnScroll(v),
        ),
        if (PreloadedDataService().signaturesEnabled)
          SwitchModel(
            id: 'adaptiveSignatureFrameRate',
            descriptionMode: SettingsDescriptionMode.searchOnly,
            title: l10n.reading_adaptiveSignatureFrameRate,
            subtitle: l10n.reading_adaptiveSignatureFrameRateDesc,
            icon: AppIcons.speed,
            getValue: (ref) =>
                ref.watch(preferencesProvider).adaptiveSignatureFrameRate,
            onChanged: (ref, v) => ref
                .read(preferencesProvider.notifier)
                .setAdaptiveSignatureFrameRate(v),
          ),
        ChoiceModel<BookmarksOpenMode>(
          id: 'bookmarksOpenMode',
          icon: AppIcons.tab,
          title: l10n.reading_bookmarksOpenMode,
          options: {
            BookmarksOpenMode.defaultRoute:
                l10n.reading_bookmarksOpenModeDefault,
            BookmarksOpenMode.tabbedWorkspace:
                l10n.reading_bookmarksOpenModeTabbedWorkspace,
          },
          getValue: (ref) =>
              ref.watch(preferencesProvider.select((p) => p.bookmarksOpenMode)),
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setBookmarksOpenMode(v),
        ),
        ChoiceModel<ReplyComposerMode>(
          id: 'replyComposerMode',
          descriptionMode: SettingsDescriptionMode.helpOnly,
          title: l10n.reading_replyComposerMode,
          icon: AppIcons.draft,
          subtitle: l10n.reading_replyComposerModeAuto,
          options: {
            ReplyComposerMode.auto: l10n.appearance_modeAuto,
            ReplyComposerMode.quick: l10n.reading_replyComposerModeQuick,
            ReplyComposerMode.full: l10n.reading_replyComposerModeFull,
          },
          getValue: (ref) =>
              ref.watch(preferencesProvider.select((p) => p.replyComposerMode)),
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setReplyComposerMode(v),
        ),
        PlatformConditionalModel(
          inner: SwitchModel(
            id: 'aiSwipeEntry',
            descriptionMode: SettingsDescriptionMode.searchOnly,
            title: l10n.reading_aiSwipeEntry,
            subtitle: l10n.reading_aiSwipeEntryDesc,
            icon: AppIcons.swipeLeft,
            getValue: (ref) => ref.watch(preferencesProvider).aiSwipeEntry,
            onChanged: (ref, v) =>
                ref.read(preferencesProvider.notifier).setAiSwipeEntry(v),
          ),
          condition: () => Platform.isIOS || Platform.isAndroid,
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.progressGesture_title,
      icon: AppIcons.gesture,
      trailing: SettingsHelpAction(
        title: l10n.progressGesture_title,
        data: (
          summary: l10n.progressGesture_enableDesc,
          items: [
            (
              icon: AppIcons.swipe,
              title: l10n.progressGesture_dragToLocate,
              body: l10n.progressGesture_dragToLocateDesc,
              note: null,
            ),
            (
              icon: AppIcons.fingerTap,
              title: l10n.progressGesture_longPressMenu,
              body: l10n.progressGesture_longPressMenuDesc,
              note: null,
            ),
          ],
        ),
      ),
      items: [
        SwitchModel(
          id: 'topicBarAutoHide',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.reading_topicBarAutoHide,
          subtitle: l10n.reading_topicBarAutoHideDesc,
          icon: AppIcons.fold,
          getValue: (ref) => ref.watch(preferencesProvider).topicBarAutoHide,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setTopicBarAutoHide(v),
        ),
        SwitchModel(
          id: 'progressGesturesEnabled',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.progressGesture_enable,
          subtitle: l10n.progressGesture_enableDesc,
          searchTerms: [
            l10n.progressGesture_dragToLocate,
            l10n.progressGesture_dragToLocateDesc,
          ],
          icon: AppIcons.swipe,
          getValue: (ref) =>
              ref.watch(preferencesProvider).progressGesturesEnabled,
          onChanged: (ref, v) => ref
              .read(preferencesProvider.notifier)
              .setProgressGesturesEnabled(v),
        ),
        CustomModel(
          id: 'progressGestureSwipeUp',
          title: l10n.progressGesture_swipeUp,
          builder: (context, ref) {
            final enabled = ref.watch(
              preferencesProvider.select((p) => p.progressGesturesEnabled),
            );
            final current = ref.watch(
              preferencesProvider.select((p) => p.progressGestureSwipeUp),
            );
            final meta = progressGestureActionMeta(context, current);
            return SettingsActionTile(
              enabled: enabled,
              title: l10n.progressGesture_swipeUp,
              value: meta.label,
              onTap: enabled
                  ? () => _showGestureActionPicker(
                      context,
                      ref,
                      current,
                      (a) => ref
                          .read(preferencesProvider.notifier)
                          .setProgressGestureSwipeUp(a),
                    )
                  : null,
            );
          },
        ),
        CustomModel(
          id: 'progressGestureMenuActions',
          title: l10n.progressGesture_longPressMenu,
          subtitle: l10n.progressGesture_longPressMenuDesc,
          builder: (context, ref) {
            final enabled = ref.watch(
              preferencesProvider.select((p) => p.progressGesturesEnabled),
            );
            final items = ref.watch(
              preferencesProvider.select((p) => p.progressGestureMenuActions),
            );
            return SettingsActionTile(
              enabled: enabled,
              title: l10n.progressGesture_longPressMenu,
              value: '${items.length}/$kProgressGestureMenuMax',
              onTap: enabled
                  ? () => Navigator.of(context).push(
                      InteractionPageRoute(
                        builder: (_) => const ProgressGestureMenuSettingsPage(),
                      ),
                    )
                  : null,
            );
          },
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.nested_title,
      icon: AppIcons.nestedView,
      items: [
        SwitchModel(
          id: 'defaultNestedView',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.nested_defaultView,
          subtitle: l10n.nested_defaultViewDesc,
          icon: AppIcons.nestedView,
          getValue: (ref) => ref.watch(preferencesProvider).defaultNestedView,
          onChanged: (ref, v) =>
              ref.read(preferencesProvider.notifier).setDefaultNestedView(v),
        ),
        ActionModel(
          id: 'nestedLineStyle',
          title: l10n.nested_lineStyle,
          icon: AppIcons.steps,
          getDynamicSubtitle: (ref) =>
              switch (ref.watch(preferencesProvider).nestedLineStyle) {
                NestedLineStyle.auto => l10n.nested_lineStyleAuto,
                NestedLineStyle.timeline => l10n.nested_lineStyleTimeline,
                NestedLineStyle.lLine => l10n.nested_lineStyleL,
                NestedLineStyle.straight => l10n.nested_lineStyleStraight,
              },
          onTap: (context, ref) => _showLineStylePicker(
            context,
            ref,
            ref.read(preferencesProvider).nestedLineStyle,
          ),
        ),
      ],
    ),
  ];
}

void _showLineStylePicker(
  BuildContext context,
  WidgetRef ref,
  NestedLineStyle current,
) {
  final l10n = context.l10n;
  final options = [
    (
      NestedLineStyle.auto,
      l10n.nested_lineStyleAuto,
      l10n.nested_lineStyleAutoDesc,
    ),
    (
      NestedLineStyle.timeline,
      l10n.nested_lineStyleTimeline,
      l10n.nested_lineStyleTimelineDesc,
    ),
    (NestedLineStyle.lLine, l10n.nested_lineStyleL, l10n.nested_lineStyleLDesc),
    (
      NestedLineStyle.straight,
      l10n.nested_lineStyleStraight,
      l10n.nested_lineStyleStraightDesc,
    ),
  ];

  showInteractionDialog<NestedLineStyle>(
    context: context,
    builder: (context) => FluxChoiceDialog(
      title: Text(l10n.nested_lineStyle),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: FluxListGroup(
            children: [
              for (final (style, label, desc) in options)
                FluxChoiceRow(
                  selected: style == current,
                  title: Text(label),
                  subtitle: Text(desc),
                  onTap: () => Navigator.pop(context, style),
                ),
            ],
          ),
        ),
      ],
    ),
  ).then((selected) {
    if (selected != null) {
      ref.read(preferencesProvider.notifier).setNestedLineStyle(selected);
    }
  });
}

void _showGestureActionPicker(
  BuildContext context,
  WidgetRef ref,
  ProgressGestureAction current,
  void Function(ProgressGestureAction) onPicked,
) {
  final l10n = context.l10n;
  showInteractionDialog<ProgressGestureAction>(
    context: context,
    builder: (dialogContext) {
      final screen = MediaQuery.of(dialogContext).size;
      // 桌面端拉宽到 560，移动端贴近全宽；自动按列宽切换 1/2/3 列
      final dialogWidth = math.min(screen.width - 48, 560.0);
      final dialogMaxHeight = math.min(screen.height * 0.85, 640.0);
      return FluxDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: dialogWidth,
            maxHeight: dialogMaxHeight,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                child: Text(
                  l10n.progressGesture_pickAction,
                  style: FluxTheme.of(dialogContext).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Flexible(
                child: GridView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  shrinkWrap: true,
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 240,
                    mainAxisExtent: 52,
                    crossAxisSpacing: 4,
                    mainAxisSpacing: 4,
                  ),
                  itemCount: ProgressGestureAction.values.length,
                  itemBuilder: (context, index) {
                    final action = ProgressGestureAction.values[index];
                    final meta = progressGestureActionMeta(context, action);
                    final isCurrent = action == current;
                    return FluxChoiceRow(
                      selected: isCurrent,
                      onTap: () => Navigator.pop(dialogContext, action),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                      title: Row(
                        children: [
                          AppIcon(meta.icon, fill: isCurrent ? 1 : 0, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              meta.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(l10n.common_cancel),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  ).then((selected) {
    if (selected != null) onPicked(selected);
  });
}
