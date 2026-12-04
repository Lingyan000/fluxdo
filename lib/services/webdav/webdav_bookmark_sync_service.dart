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
///
/// 正文版本以条目的 `localContentSavedAt` 为准：本地记录的是本机文件的保存时间，
/// `bookmarks.json` 记录的是远端文件的保存时间，两边都有文件时较新的一方覆盖另一方。
/// 已删除的条目会清理两端的正文文件。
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

    final merged = mergeBookmarkLists(localItemsIncludingDeleted, remoteItems);
    final localByKey = {
      for (final i in localItemsIncludingDeleted) i.dedupeKey: i,
    };
    final remoteByKey = {for (final i in remoteItems) i.dedupeKey: i};

    // 2. 离线正文（articles/*.md）。未开启正文同步时只整理本地文件，不读写远端正文
    final localFiles = await articleStore.listArticleFileNames(accountId);
    final articlesDir = [...baseSegments, articlesDirName];
    Set<String>? remoteFiles;
    if (config.syncArticles) {
      await _client.ensureDirectory(articlesDir);
      remoteFiles = await _client.listFileNames(articlesDir);
    }

    var uploadedArticles = 0;
    var downloadedArticles = 0;
    var removedLocalArticles = 0;
    // 两份结果只在正文时间上可能不同：本地按本机文件，远端索引按远端文件
    final localResult = <CloudBookmarkItem>[];
    final remoteResult = <CloudBookmarkItem>[];

    for (final item in merged) {
      final key = item.dedupeKey;
      final fileName = item.localArticleFileName;
      final hasLocal = localFiles.contains(fileName);
      final hasRemote = remoteFiles?.contains(fileName) ?? false;

      if (item.isDeleted) {
        if (hasLocal) {
          await articleStore.deleteByFileName(accountId, fileName);
          removedLocalArticles++;
        }
        if (hasRemote) {
          try {
            await _client.deleteFile([...articlesDir, fileName]);
          } catch (e) {
            debugPrint('[WebDavSync] delete remote article $fileName failed: $e');
          }
        }
        final cleared = item.copyWith(clearLocalContentSavedAt: true);
        localResult.add(cleared);
        remoteResult.add(cleared);
        continue;
      }

      final localSavedAt = hasLocal
          ? localByKey[key]?.localContentSavedAt
          : null;
      final remoteSavedAt = remoteByKey[key]?.localContentSavedAt;

      if (remoteFiles == null) {
        // 远端索引保留原有正文时间，本地以实际文件为准
        localResult.add(
          _withSavedAt(
            item,
            hasLocal ? (localSavedAt ?? item.localContentSavedAt) : null,
            fallbackNow: hasLocal,
          ),
        );
        remoteResult.add(_withSavedAt(item, remoteSavedAt));
        continue;
      }

      DateTime? localVersion = localSavedAt;
      DateTime? remoteVersion = remoteSavedAt;
      var localExists = hasLocal;
      var remoteExists = hasRemote;

      if (hasLocal && (!hasRemote || _isNewer(localSavedAt, remoteSavedAt))) {
        final md = await articleStore.readByFileName(accountId, fileName);
        if (md != null && md.isNotEmpty) {
          await _client.putText(
            [...articlesDir, fileName],
            md,
            contentType: 'text/markdown',
          );
          uploadedArticles++;
          localVersion ??= DateTime.now();
          remoteVersion = localVersion;
          remoteExists = true;
        } else {
          localExists = false;
        }
      } else if (hasRemote &&
          (!hasLocal || _isNewer(remoteSavedAt, localSavedAt))) {
        try {
          final md = await _client.getText([...articlesDir, fileName]);
          if (md != null && md.isNotEmpty) {
            await articleStore.writeByFileName(accountId, fileName, md);
            downloadedArticles++;
            remoteVersion ??= DateTime.now();
            localVersion = remoteVersion;
            localExists = true;
          }
        } catch (e) {
          debugPrint('[WebDavSync] download article $fileName failed: $e');
        }
      } else if (hasLocal && hasRemote) {
        // 两边版本一致（或都没有记录时间）：视为同一份
        final version = localSavedAt ?? remoteSavedAt;
        localVersion = version;
        remoteVersion = version;
      }

      localResult.add(
        _withSavedAt(
          item,
          localExists ? localVersion : null,
          fallbackNow: localExists,
        ),
      );
      remoteResult.add(
        _withSavedAt(
          item,
          remoteExists ? remoteVersion : null,
          fallbackNow: remoteExists,
        ),
      );
    }

    // 3. 回写最新合并索引到远端
    final encoded = BookmarkExportImportService.encodeBookmarksJson(
      remoteResult,
      includeDeleted: true,
    );
    await _client.putText(
      indexPath,
      encoded,
      contentType: 'application/json',
    );

    final activeCount = localResult.where((i) => !i.isDeleted).length;
    final afterSnapshot = _snapshotSignature(localResult);
    final hasChanges =
        beforeSnapshot != afterSnapshot ||
        uploadedArticles > 0 ||
        downloadedArticles > 0 ||
        removedLocalArticles > 0;
    return WebDavSyncReport(
      mergedItems: localResult,
      totalActive: activeCount,
      uploadedArticles: uploadedArticles,
      downloadedArticles: downloadedArticles,
      hasChanges: hasChanges,
    );
  }

  /// [a] 是否比 [b] 新；没有时间记录的一方视为更旧。
  static bool _isNewer(DateTime? a, DateTime? b) {
    if (a == null) return false;
    return b == null || a.isAfter(b);
  }

  /// 写入正文时间；文件存在但历史数据没有记录时间时，用当前时间补齐。
  static CloudBookmarkItem _withSavedAt(
    CloudBookmarkItem item,
    DateTime? savedAt, {
    bool fallbackNow = false,
  }) {
    final resolved = savedAt ?? (fallbackNow ? DateTime.now() : null);
    return resolved == null
        ? item.copyWith(clearLocalContentSavedAt: true)
        : item.copyWith(localContentSavedAt: resolved);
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
