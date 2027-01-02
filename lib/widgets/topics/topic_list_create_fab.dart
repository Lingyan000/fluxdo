import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../layout/bottom_nav_clearance.dart';

/// 独立分类和标签列表直接发帖，嵌入首页时由首页提供创作入口。
class TopicListCreateFab extends StatelessWidget {
  const TopicListCreateFab({super.key, required this.onPressed});

  final VoidCallback onPressed;

  double bottomInset(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom +
      BottomNavClearance.extraInset(context);

  @override
  Widget build(BuildContext context) => BottomNavClearance(
    mediaQuery: MediaQuery.of(context),
    active: true,
    child: FluxFloatingButton(
      onPressed: onPressed,
      tooltip: context.l10n.categoryTopics_createPost,
      child: AppIcon(AppIcons.compose),
    ),
  );
}
