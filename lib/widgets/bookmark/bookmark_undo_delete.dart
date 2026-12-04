import 'dart:async';

import '../../l10n/s.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../models/cloud_bookmark.dart';
import '../../services/toast_service.dart';

/// 删除后可撤销的时长，与提示停留时间一致。
const Duration kBookmarkUndoWindow = Duration(seconds: 4);

/// 删除本地收藏并弹出带「撤销」的提示；撤销时连同离线正文一起恢复。
Future<void> deleteLocalBookmarkWithUndo(
  CloudBookmarkStoreNotifier store,
  CloudBookmarkItem item,
) async {
  final deleted = await store.deleteLocal(item);
  ToastService.show(
    S.current.cloudBookmark_deleted,
    type: ToastType.success,
    duration: kBookmarkUndoWindow,
    actionLabel: S.current.common_undo,
    onAction: () => unawaited(
      store
          .restoreLocal(deleted)
          .then<void>(
            (_) {},
            onError: (Object e) =>
                ToastService.showError(formatBookmarkErrorMessage(e)),
          ),
    ),
  );
}

/// 弹出带「撤销」的删除提示，撤销窗口结束后才执行 [commit] 真正删除。
///
/// 返回 true 表示已删除；用户点了撤销或 [commit] 失败时返回 false，
/// 调用方据此恢复已乐观移除的本地状态。
Future<bool> runUndoableDelete({
  required String message,
  required Future<bool> Function() commit,
}) async {
  final undo = Completer<bool>();
  ToastService.show(
    message,
    type: ToastType.success,
    duration: kBookmarkUndoWindow,
    actionLabel: S.current.common_undo,
    onAction: () {
      if (!undo.isCompleted) undo.complete(true);
    },
  );
  final timer = Timer(kBookmarkUndoWindow, () {
    if (!undo.isCompleted) undo.complete(false);
  });
  final undone = await undo.future;
  timer.cancel();
  if (undone) return false;
  return commit();
}
