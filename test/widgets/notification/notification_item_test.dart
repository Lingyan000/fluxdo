import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/notification.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/common/emoji_text.dart';
import 'package:fluxdo/widgets/common/relative_time_text.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/notification/notification_card.dart';
import 'package:fluxdo/widgets/notification/notification_item.dart';
import 'package:fluxdo/widgets/notification/notification_list_skeleton.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/user/activity_card_layout.dart';

import '../../helpers/app_icon_finder.dart';

void main() {
  setUpAll(() {
    LocaleSettings.setLocaleSync(AppLocale.zh);
  });

  DiscourseNotification buildNotification({
    required int id,
    required NotificationType type,
    required bool read,
    String username = 'sparkssssssss',
    String? topicTitle = '应用日志反馈',
    String? badgeName,
  }) {
    return DiscourseNotification(
      id: id,
      userId: 1,
      notificationType: type,
      read: read,
      highPriority: type == NotificationType.privateMessage,
      createdAt: DateTime.utc(2026, 11, 18, 2, 0),
      topicId: topicTitle == null ? null : 100,
      postNumber: 1,
      data: NotificationData(
        displayUsername: username,
        topicTitle: topicTitle,
        badgeName: badgeName,
      ),
    );
  }

  Widget wrap(Widget child, {FluxThemeData? theme}) {
    return ProviderScope(
      child: TranslationProvider(
        child: AppWindow(
          theme: theme,
          navigatorKey: navigatorKey,
          home: FluxScaffold(body: child),
        ),
      ),
    );
  }

  testWidgets('通知独立成卡，未读使用时间、角标和标题字重区分', (tester) async {
    final unread = buildNotification(
      id: 1,
      type: NotificationType.privateMessage,
      read: false,
    );
    final read = buildNotification(
      id: 2,
      type: NotificationType.reaction,
      read: true,
      username: 'ciarany',
      topicTitle: 'FluxDO 客户端体验反馈',
    );

    await tester.pumpWidget(
      wrap(
        Column(
          children: [
            NotificationItem(
              notification: unread,
              position: (index: 0, count: 2),
              onTap: () {},
            ),
            NotificationItem(
              notification: read,
              position: (index: 1, count: 2),
              onTap: () {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(NotificationItem).first);
    final surfaces = find.byType(TopicCardInteractiveSurface);
    expect(find.byType(FeedCardFrame), findsNWidgets(2));
    expect(find.byType(FluxDivider), findsNothing);
    final first = tester.getRect(surfaces.first);
    final last = tester.getRect(surfaces.last);
    expect(
      first.left - tester.getTopLeft(find.byType(NotificationItem).first).dx,
      12,
    );
    expect(last.top - first.bottom, 6);
    expect(
      tester.widget<TopicCardInteractiveSurface>(surfaces.first).borderRadius,
      context.shapes.borderRadius(16),
    );
    final avatar = tester.getRect(find.byType(NotificationAvatar).first);
    expect(avatar.top - first.top, 11);
    expect(avatar.left - first.left, 12);
    expect(avatar.width, 36);
    expect(
      tester.getTopLeft(find.byType(EmojiText).first).dx - avatar.right,
      12,
    );
    final times = tester.widgetList<RelativeTimeText>(
      find.byType(RelativeTimeText),
    );
    expect(times.first.style?.color, context.emphasis.selected);
    expect(
      times.last.style?.color,
      FluxTheme.of(context).colorScheme.onSurfaceVariant,
    );

    // 角标统一走当前主题单色体系：未读取主题选中色，已读退回中性次要色，不引入杂色
    expect(find.textContaining('回应了你的帖子'), findsOneWidget);
    final unreadBadgeIcon = tester.widget<AppIcon>(findAppIcon(AppIcons.mail));
    final readBadgeIcon = tester.widget<AppIcon>(findAppIcon(AppIcons.react));
    expect(unreadBadgeIcon.fill, isNull);
    expect(unreadBadgeIcon.color, context.emphasis.selected);
    expect(readBadgeIcon.fill, isNull);
    expect(
      readBadgeIcon.color,
      FluxTheme.of(context).colorScheme.onSurfaceVariant,
    );

    // 话题标题在未读时采用中粗强调，已读退回常规字重
    final emojiTexts = tester
        .widgetList<EmojiText>(find.byType(EmojiText))
        .toList();
    expect(emojiTexts[0].style?.fontWeight, FontWeight.w500);
    expect(emojiTexts[1].style?.fontWeight, FontWeight.w400);
  });

  testWidgets('关注、关注用户发帖和回帖使用不同的 12 dp 角标', (tester) async {
    for (final (type, icon) in [
      (NotificationType.following, AppIcons.addUser),
      (NotificationType.followingCreatedTopic, AppIcons.followedUserTopic),
      (NotificationType.followingReplied, AppIcons.followedUserReply),
    ]) {
      await tester.pumpWidget(
        wrap(
          NotificationAvatar(
            notification: buildNotification(id: 1, type: type, read: false),
          ),
        ),
      );
      expect(tester.getSize(findAppIcon(icon)), const Size.square(12));
    }
  });

  testWidgets('未读状态不占用阅读栏当前选中卡片的高亮', (tester) async {
    final unread = buildNotification(
      id: 10,
      type: NotificationType.replied,
      read: false,
    );
    final read = buildNotification(
      id: 11,
      type: NotificationType.replied,
      read: true,
    );

    await tester.pumpWidget(
      wrap(
        Column(
          children: [
            NotificationCard(
              notification: unread,
              position: (index: 0, count: 2),
              onTap: () {},
            ),
            NotificationItem(
              notification: read,
              selected: true,
              position: (index: 1, count: 2),
              onTap: () {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final items = tester
        .widgetList<ActivityCardFrame>(find.byType(ActivityCardFrame))
        .toList();
    expect(items.first.highlighted, isFalse);
    expect(items.last.highlighted, isTrue);
  });

  testWidgets('单行关注通知居中，窄屏大字仍可点击整张卡片', (tester) async {
    final notification = buildNotification(
      id: 12,
      type: NotificationType.following,
      read: false,
      username: 'Leo',
      topicTitle: null,
    );
    var opened = 0;
    for (final scale in [1.0, 1.8]) {
      await tester.pumpWidget(
        wrap(
          Center(
            child: SizedBox(
              width: 360,
              child: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: NotificationItem(
                  notification: notification,
                  onTap: () => opened++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(EmojiText), findsNothing);
      expect(
        tester.getCenter(find.byType(ActivityCardHeader)).dy,
        closeTo(tester.getCenter(find.byType(NotificationAvatar)).dy, .01),
      );
      await tester.tap(find.byType(NotificationAvatar));
      await tester.pump();
    }
    expect(opened, 2);
  });

  testWidgets('平铺通知实卡和两种骨架的分隔线都从正文开始，末端不内移', (tester) async {
    final theme = FluxThemeData.standard(
      extensions: const [ThemeStyle(surfaces: SurfaceStyle.flat)],
    );
    for (final body in [
      NotificationItem(
        notification: buildNotification(
          id: 1,
          type: NotificationType.replied,
          read: true,
        ),
        position: (index: 1, count: 2),
        onTap: () {},
      ),
      const NotificationListSkeleton(),
      const NotificationCardListSkeleton(itemCount: 2),
    ]) {
      await tester.pumpWidget(
        wrap(SizedBox(width: 390, child: body), theme: theme),
      );
      final line = find
          .byWidgetPredicate(
            (w) =>
                w is CustomPaint && w.foregroundPainter is TopicDividerPainter,
          )
          .first;
      final text = find
          .descendant(
            of: line,
            matching: find.byType(
              body is NotificationItem ? ActivityCardHeader : SkeletonBox,
            ),
          )
          .first;
      final divider =
          tester.widget<CustomPaint>(line).foregroundPainter!
              as TopicDividerPainter;
      final bounds = tester.getRect(line);
      expect(bounds.left + divider.insets.left, tester.getTopLeft(text).dx);
      expect(divider.insets.right, 12);
    }
  });

  testWidgets('通知历史和快捷面板骨架使用同一张卡片的头像起点', (tester) async {
    for (final skeleton in const [
      NotificationListSkeleton(topInset: 8),
      NotificationCardListSkeleton(itemCount: 2),
    ]) {
      await tester.pumpWidget(wrap(SizedBox(width: 390, child: skeleton)));
      final list = find.byType(ListView);
      expect(find.byType(FeedCardFrame), findsWidgets);
      expect(
        tester.getTopLeft(find.byType(SkeletonCircle).first) -
            tester.getTopLeft(list),
        const Offset(24, 23),
      );
    }
  });
}
