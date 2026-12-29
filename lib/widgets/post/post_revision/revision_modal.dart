import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/responsive.dart';
import 'revision_view.dart';

/// 显示帖子编辑历史 Modal。
///
/// - 移动端: 底部 sheet,高度固定 85%vh(避免内容加载后跳变)
/// - 桌面/平板: 居中 Dialog,宽 720,高度最多 70%vh(超出滚动)
///
/// [initialRevision] 默认 null,加载 latest revision;
/// 通知跳转携带的 revision_number 通过此参数定位到指定版本。
Future<void> showPostRevisionSheet({
  required BuildContext context,
  required int postId,
  int? initialRevision,
  bool useRootNavigator = true,
}) async {
  final isMobile = Responsive.isMobile(context);
  if (isMobile) {
    await _showAsBottomSheet(
      context: context,
      postId: postId,
      initialRevision: initialRevision,
      useRootNavigator: useRootNavigator,
    );
  } else {
    await _showAsDialog(
      context: context,
      postId: postId,
      initialRevision: initialRevision,
      useRootNavigator: useRootNavigator,
    );
  }
}

Future<void> _showAsBottomSheet({
  required BuildContext context,
  required int postId,
  required int? initialRevision,
  required bool useRootNavigator,
}) async {
  await showAppBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: FluxSwatches.transparent,
    useRootNavigator: useRootNavigator,
    builder: (ctx) => FluxSheetScaffold(
      title: ctx.l10n.postRevision_modalTitle,
      showDragHandle: false,
      showTitleDivider: true,
      contentPadding: EdgeInsets.zero,
      maxHeightFactor: .85,
      // 换版本或加载时保持视口稳定。
      child: SizedBox.expand(
        child: PostRevisionView(
          postId: postId,
          initialRevision: initialRevision,
        ),
      ),
    ),
  );
}

Future<void> _showAsDialog({
  required BuildContext context,
  required int postId,
  required int? initialRevision,
  required bool useRootNavigator,
}) async {
  await showAppDialog<void>(
    context: context,
    useRootNavigator: useRootNavigator,
    builder: (dialogContext) {
      final size = MediaQuery.sizeOf(dialogContext);
      final width = size.width.clamp(480.0, 880.0);
      // 限制弹窗高度,内部用 ScrollView 滚动,不让 dialog 跟随内容长度跳变
      final height = (size.height * 0.78).clamp(360.0, 720.0);
      return FluxDialog(
        clipBehavior: Clip.antiAlias,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
        child: SizedBox(
          width: width,
          height: height,
          child: FluxSheetScaffold(
            title: dialogContext.l10n.postRevision_modalTitle,
            showDragHandle: false,
            expandToFill: true,
            borderRadius: dialogContext.shapes.borderRadius(12),
            showTitleDivider: true,
            contentPadding: EdgeInsets.zero,
            child: PostRevisionView(
              postId: postId,
              initialRevision: initialRevision,
            ),
          ),
        ),
      );
    },
  );
}
