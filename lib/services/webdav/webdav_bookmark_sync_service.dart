import 'package:flutter/foundation.dart';

import '../../models/cloud_bookmark.dart';
import '../../storage/bookmark_article_store.dart';
import '../bookmarks/bookmark_export_import_service.dart';
import 'webdav_client.dart';
import 'webdav_config.dart';

/// WebDAV 双向同步结果汇总。
class WebDavSyncReport {
  const WebDavSyncReport({
    required this.mergedItems,
    required this.totalActive,
    required this.uploadedArticles,
    required this.downloadedArticles,
    required this.hasChanges,
  });

  final List<CloudBookmarkItem> mergedItems;
  final int totalActive;
  final int uploadedArticles;
  final int downloadedArticles;

  /// 本次同步是否带来了本地数据或离线正文变化（无变化时下拉刷新保持静默不打扰）。
  final bool hasChanges;
}

/// WebDAV 书签与离线正文双向同步服务。
///
/// 远程目录结构：
/// - `<remotePath>/bookmarks.json`：完整书签索引（含软删除墓碑）
/// - `<remotePath>/articles/topic_<id>.md`：按需保存的离线帖子 Markdown 正文
class WebDavBookmarkSyncService {
  WebDavBookmarkSyncService({
    required this.config,
    required this.articleStore,
    WebDavClient? client,
  }) : _client = client ?? WebDavClient(config);

  final WebDavConfig config;
  final BookmarkArticleStore articleStore;
  final WebDavClient _client;

  static const String indexFileName = 'bookmarks.json';
  static const String articlesDirName = 'articles';

  Future<WebDavSyncReport> sync({
    required String accountId,
    required List<CloudBookmarkItem> localItemsIncludingDeleted,
  }) async {
    final baseSegments = config.remotePathSegments;
    await _client.ensureDirectory(baseSegments);

    final beforeSnapshot = _snapshotSignature(localItemsIncludingDeleted);

    // 1. 拉取远端 bookmarks.json 并与本地执行最新优先双向合并
    final indexPath = [...baseSegments, indexFileName];
    final remoteRaw = await _client.getText(indexPath);
    final remoteItems = (remoteRaw != null && remoteRaw.trim().isNotEmpty)
        ? BookmarkExportImportService.decodeBookmarksJson(remoteRaw)
        : const <CloudBookmarkItem>[];

    var merged = mergeBookmarkLists(localItemsIncludingDeleted, remoteItems);

    var uploadedArticles = 0;
    var downloadedArticles = 0;

    // 2. 可选同步离线正文（articles/*.md）
    if (config.syncArticles) {
      final articlesDir = [...baseSegments, articlesDirName];
      await _client.ensureDirectory(articlesDir);

      final localFiles = await articleStore.listArticleFileNames(accountId);
      final remoteFiles = await _client.listFileNames(articlesDir);
      final updatedList = <CloudBookmarkItem>[];

      for (final item in merged) {
        if (item.isDeleted) {
          updatedList.add(item);
          continue;
        }
        final fileName = item.localArticleFileName;
        final hasLocal = localFiles.contains(fileName);
        final hasRemote = remoteFiles.contains(fileName);

        if (hasLocal && !hasRemote) {
          final md = await articleStore.readByFileName(accountId, fileName);
          if (md != null && md.isNotEmpty) {
            await _client.putText(
              [...articlesDir, fileName],
              md,
              contentType: 'text/markdown',
            );
            uploadedArticles++;
          }
          updatedList.add(
            item.localContentSavedAt == null
                ? item.copyWith(localContentSavedAt: DateTime.now())
                : item,
          );
        } else if (!hasLocal && hasRemote) {
          try {
            final md = await _client.getText([...articlesDir, fileName]);
            if (md != null && md.isNotEmpty) {
              await articleStore.writeByFileName(accountId, fileName, md);
              downloadedArticles++;
              updatedList.add(
                item.copyWith(
                  localContentSavedAt:
                      item.localContentSavedAt ?? DateTime.now(),
                ),
              );
              continue;
            }
          } catch (e) {
            debugPrint('[WebDavSync] download article $fileName failed: $e');
          }
          updatedList.add(item);
        } else {
          updatedList.add(item);
        }
      }
      merged = updatedList;
    }

    // 3. 回写最新合并索引到远端
    final encoded = BookmarkExportImportService.encodeBookmarksJson(
      merged,
      includeDeleted: true,
    );
    await _client.putText(
      indexPath,
      encoded,
      contentType: 'application/json',
    );

    final activeCount = merged.where((i) => !i.isDeleted).length;
    final afterSnapshot = _snapshotSignature(merged);
    final hasChanges =
        beforeSnapshot != afterSnapshot ||
        uploadedArticles > 0 ||
        downloadedArticles > 0;
    return WebDavSyncReport(
      mergedItems: merged,
      totalActive: activeCount,
      uploadedArticles: uploadedArticles,
      downloadedArticles: downloadedArticles,
      hasChanges: hasChanges,
    );
  }

  static String _snapshotSignature(List<CloudBookmarkItem> items) {
    final lines = items
        .map(
          (i) =>
              '${i.dedupeKey}|${i.updatedAt.toUtc().millisecondsSinceEpoch}|'
              '${i.deletedAt?.toUtc().millisecondsSinceEpoch ?? 0}|'
              '${i.category ?? ''}|${i.tags.join(',')}|${i.note}|'
              '${i.localContentSavedAt?.toUtc().millisecondsSinceEpoch ?? 0}|'
              '${i.effectiveNotionPageId ?? ''}',
        )
        .toList()
      ..sort();
    return lines.join('\n');
  }
}
