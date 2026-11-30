import '../../models/cloud_bookmark.dart';
import '../../models/topic.dart';

/// 增量/全量拉取结果。
class CloudBookmarkFetchResult {
  const CloudBookmarkFetchResult({
    required this.items,
    required this.isFullSnapshot,
    this.deletedRemoteIds = const {},
  });

  final List<CloudBookmarkItem> items;

  /// `true` 表示返回了云端全量快照（可直接替换本地镜像）；
  /// `false` 表示仅返回了自上次游标之后的增量变更（合并写入本地镜像）。
  final bool isFullSnapshot;

  /// 增量拉取时已知被远端归档/删除的记录 ID。
  final Set<String> deletedRemoteIds;
}

/// 云端书签库后端抽象（Notion / 飞书共同实现）。
///
/// 职责边界：
/// - 书签元数据（增删改查、分类/标签/备注）与帖子正文备份彻底分离；
/// - 任何元数据更新都必须原地更新字段，不得破坏已备份的正文文档。
abstract class CloudBookmarkBackend {
  CloudBookmarkBackendType get type;

  /// 拉取云端全量书签元数据。
  Future<CloudBookmarkFetchResult> fetchAll();

  /// 拉取自 [sinceUtc] 之后发生变更的书签元数据。
  /// 不支持服务端增量过滤的后端可直接回退为 [fetchAll]。
  Future<CloudBookmarkFetchResult> fetchSince(DateTime sinceUtc);

  /// 幂等写入或更新书签元数据（按 remoteId 或 `(topicId, postId)` 去重）。
  /// 若目标记录已存在，原地更新元数据字段并保留已有正文。
  Future<CloudBookmarkItem> upsertMetadata(CloudBookmarkItem draft);

  /// 删除或归档云端书签记录。
  Future<void> deleteItem(String remoteId);

  /// 手动或日常单条收藏时，把帖子正文写入该条书签对应的云端文档，
  /// 并返回更新了 `contentSyncedAt` / `docUrl` 的 [CloudBookmarkItem]。
  ///
  /// [detail] 与 [post] 优先使用调用方当前页内存中的对象，避免重复请求 L 站。
  Future<CloudBookmarkItem> syncContent({
    required CloudBookmarkItem item,
    required TopicDetail detail,
    Post? post,
    required bool includeAllPosts,
    void Function(int current, int total)? onProgress,
  });
}
