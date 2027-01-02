import 'package:flutter/widgets.dart';

import '../../models/notification.dart';
import 'notification_item.dart';

/// 历史通知页使用日期分组内的位置，切换阅读栏时保持同一套通知布局。
class NotificationCard extends StatelessWidget {
  const NotificationCard({
    super.key,
    required this.notification,
    required this.position,
    required this.onTap,
    this.systemAvatarTemplate,
  });

  final DiscourseNotification notification;
  final ({int index, int count}) position;
  final VoidCallback onTap;
  final String? systemAvatarTemplate;

  @override
  Widget build(BuildContext context) {
    return NotificationItem(
      notification: notification,
      position: position,
      systemAvatarTemplate: systemAvatarTemplate,
      onTap: onTap,
    );
  }
}
