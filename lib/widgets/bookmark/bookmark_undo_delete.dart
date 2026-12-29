import 'dart:async';

import '../../l10n/s.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../models/cloud_bookmark.dart';
import '../../services/auth_session.dart';
import '../../services/toast_service.dart';

/// 删除后可撤销的时长，与提示停留时间一致。
const Duration kBookmarkUndoWindow = Duration(seconds: 4);
final _forumDeletes = Object();

/// 删除本地收藏并弹出带「撤销」的提示；撤销时连同离线正文一起恢复。
Future<void> deleteLocalBookmarkWithUndo(
  CloudBookmarkStoreNotifier store,
  CloudBookmarkItem item,
) async {
  final generation = AuthSession().generation;
  final deleted = await store.deleteLocal(item);
  if (!AuthSession().isValid(generation)) return;
  ToastService.showUndo(
    S.current.cloudBookmark_deleted,
    group: (store, generation),
    batchMessage: S.current.cloudBookmark_deletedCount,
    type: ToastType.success,
    duration: kBookmarkUndoWindow,
    actionLabel: S.current.common_undo,
    onUndo: () {
      if (!AuthSession().isValid(generation)) return;
      unawaited(
        store
            .restoreLocal(deleted)
            .then<void>(
              (_) {},
              onError: (Object e) =>
                  ToastService.showError(formatBookmarkErrorMessage(e)),
            ),
      );
    },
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
  final generation = AuthSession().generation;
  final undone = await ToastService.showUndo(
    message,
    group: (_forumDeletes, generation),
    batchMessage: S.current.bookmarks_deletedCount,
    type: ToastType.success,
    duration: kBookmarkUndoWindow,
    actionLabel: S.current.common_undo,
  );
  if (undone || !AuthSession().isValid(generation)) return false;
  return commit();
}
