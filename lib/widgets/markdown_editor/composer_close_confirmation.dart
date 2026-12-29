import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';

/// 关闭时由用户决定是否放弃尚未保存的修改。
Future<bool> confirmComposerDiscard(
  BuildContext context, {
  required bool synchronizationFailed,
}) {
  final l10n = context.l10n;
  return showAppConfirmation(
    context: context,
    title: l10n.composer_discardChangesTitle,
    message: synchronizationFailed
        ? l10n.composer_closeSyncFailed
        : l10n.composer_discardChangesBody,
    cancelText: l10n.createTopic_continueEditing,
    confirmText: l10n.composer_discardAndClose,
    destructive: true,
  );
}
