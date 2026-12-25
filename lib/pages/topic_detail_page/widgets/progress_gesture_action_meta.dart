import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../../l10n/s.dart';
import '../../../providers/preferences_provider.dart';

/// 进度悬浮条手势动作的元数据（图标 + 本地化标签）
/// 半圆菜单、设置 picker、subtitle 等多处共用
({AppIconSpec icon, String label}) progressGestureActionMeta(
  BuildContext context,
  ProgressGestureAction action,
) {
  final l = context.l10n;
  switch (action) {
    case ProgressGestureAction.none:
      return (
        icon: AppIcons.block,
        label: l.progressGesture_action_none,
      );
    case ProgressGestureAction.openTimeline:
      return (
        icon: AppIcons.unfold,
        label: l.progressGesture_action_openTimeline,
      );
    case ProgressGestureAction.scrollToTop:
      return (
        icon: AppIcons.toTop,
        label: l.progressGesture_action_scrollToTop,
      );
    case ProgressGestureAction.jumpToUnread:
      return (
        icon: AppIcons.unread,
        label: l.progressGesture_action_jumpToUnread,
      );
    case ProgressGestureAction.nextPost:
      return (
        icon: AppIcons.down,
        label: l.progressGesture_action_nextPost,
      );
    case ProgressGestureAction.previousPost:
      return (
        icon: AppIcons.up,
        label: l.progressGesture_action_previousPost,
      );
    case ProgressGestureAction.reply:
      return (
        icon: AppIcons.reply,
        label: l.progressGesture_action_reply,
      );
    case ProgressGestureAction.share:
      return (
        icon: AppIcons.link,
        label: l.progressGesture_action_share,
      );
    case ProgressGestureAction.shareImage:
      return (
        icon: AppIcons.photo,
        label: l.progressGesture_action_shareImage,
      );
    case ProgressGestureAction.exportArticle:
      return (
        icon: AppIcons.download,
        label: l.progressGesture_action_exportArticle,
      );
    case ProgressGestureAction.openInBrowser:
      return (
        icon: AppIcons.network,
        label: l.progressGesture_action_openInBrowser,
      );
    case ProgressGestureAction.bookmark:
      return (
        icon: AppIcons.bookmark,
        label: l.progressGesture_action_bookmark,
      );
    case ProgressGestureAction.readLater:
      return (
        icon: AppIcons.readLater,
        label: l.progressGesture_action_readLater,
      );
    case ProgressGestureAction.notification:
      return (
        icon: AppIcons.notification,
        label: l.progressGesture_action_notification,
      );
    case ProgressGestureAction.filter:
      return (
        icon: AppIcons.filter,
        label: l.progressGesture_action_filter,
      );
    case ProgressGestureAction.toggleNestedView:
      return (
        icon: AppIcons.nestedView,
        label: l.progressGesture_action_toggleNestedView,
      );
    case ProgressGestureAction.aiAssistant:
      return (
        icon: AppIcons.assistant,
        label: l.progressGesture_action_aiAssistant,
      );
    case ProgressGestureAction.readingSettings:
      return (
        icon: AppIcons.readingSettings,
        label: l.progressGesture_action_readingSettings,
      );
    case ProgressGestureAction.search:
      return (
        icon: AppIcons.magnifier,
        label: l.progressGesture_action_search,
      );
    case ProgressGestureAction.refresh:
      return (
        icon: AppIcons.reload,
        label: l.progressGesture_action_refresh,
      );
    case ProgressGestureAction.goBack:
      return (
        icon: AppIcons.back,
        label: l.progressGesture_action_goBack,
      );
  }
}
