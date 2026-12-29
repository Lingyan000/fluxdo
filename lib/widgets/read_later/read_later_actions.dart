import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/read_later_item.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/read_later_provider.dart';
import '../../services/toast_service.dart';
import 'read_later_overlay.dart';

/// 预览和详情共用同一套操作。仅在加入时提取摘录，清单已满时返回 false。
bool toggleReadLater(
  WidgetRef ref,
  int topicId,
  ReadLaterItem Function() buildItem,
) {
  final notifier = ref.read(readLaterProvider.notifier);
  if (notifier.contains(topicId)) {
    removeReadLaterWithUndo(notifier, topicId);
    return true;
  }

  final success = notifier.add(buildItem());
  // 首次加入时介绍当前入口，连续加入时只提示操作结果。
  final l10n = S.current;
  final String message;
  if (!success) {
    message = l10n.topicDetail_readLaterFull(maxReadLaterItems);
  } else if (ref.read(appReadyProvider) &&
      ref.read(readLaterProvider).length == 1) {
    message = ref.read(preferencesProvider).readLaterInFeed
        ? l10n.readLater_addedInFeed
        : l10n.readLater_addedWithHint;
  } else {
    message = l10n.topicDetail_addToReadLaterSuccess;
  }
  ToastService.show(
    message,
    type: success ? ToastType.success : ToastType.error,
    actionLabel: l10n.common_view,
    onAction: ReadLaterOverlay.show,
  );
  return success;
}

/// 清单移除最后一条后会关闭。撤销只依赖原来的数据源，不再访问弹层。
void removeReadLaterWithUndo(ReadLaterNotifier notifier, int topicId) {
  final removal = notifier.remove(topicId);
  if (removal == null) return;
  ToastService.showUndo(
    S.current.topicDetail_removeFromReadLaterSuccess,
    group: notifier,
    batchMessage: S.current.topicDetail_readLaterRemovedCount,
    type: ToastType.success,
    duration: const Duration(seconds: 4),
    actionLabel: S.current.common_undo,
    onUndo: () {
      if (notifier.mounted && !notifier.restore(removal)) {
        ToastService.showError(
          S.current.topicDetail_readLaterFull(maxReadLaterItems),
        );
      }
    },
  );
}
