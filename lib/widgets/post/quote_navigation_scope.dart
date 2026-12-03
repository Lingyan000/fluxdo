import 'package:flutter/widgets.dart';

class QuoteNavigationScope extends InheritedWidget {
  const QuoteNavigationScope({
    super.key,
    required this.topicId,
    required this.onJump,
    required super.child,
  });

  final int topicId;
  final ValueChanged<int> onJump;

  static ValueChanged<int>? jumpFor(BuildContext context, int topicId) {
    final scope = context.getInheritedWidgetOfExactType<QuoteNavigationScope>();
    return scope != null && scope.topicId == topicId ? scope.onJump : null;
  }

  /// 点击当前话题的楼层链接时，由最近的话题页或回复弹层负责定位。
  static bool maybeJumpToPost(BuildContext context, int topicId, int? number) {
    if (number == null || number < 1) return false;
    final jump = jumpFor(context, topicId);
    if (jump == null) return false;
    jump(number);
    return true;
  }

  @override
  bool updateShouldNotify(QuoteNavigationScope oldWidget) =>
      topicId != oldWidget.topicId || onJump != oldWidget.onJump;
}
