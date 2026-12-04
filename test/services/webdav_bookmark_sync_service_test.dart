import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/cloud_bookmark.dart';
import 'package:fluxdo/services/bookmarks/bookmark_export_import_service.dart';
import 'package:fluxdo/services/webdav/webdav_bookmark_sync_service.dart';
import 'package:fluxdo/services/webdav/webdav_client.dart';
import 'package:fluxdo/services/webdav/webdav_config.dart';
import 'package:fluxdo/storage/bookmark_article_store.dart';

/// 用内存表模拟 WebDAV 远端文件。
class _FakeWebDavClient implements WebDavClient {
  final Map<String, String> files = {};

  @override
  WebDavConfig get config => const WebDavConfig();

  @override
  String buildUrl(List<String> extraSegments, {bool trailingSlash = false}) =>
      extraSegments.join('/');

  @override
  Future<void> testConnection() async {}

  @override
  Future<void> ensureDirectory(List<String> pathSegments) async {}

  @override
  Future<String?> getText(List<String> pathSegments) async =>
      files[pathSegments.join('/')];

  @override
  Future<void> putText(
    List<String> pathSegments,
    String content, {
    String contentType = 'application/octet-stream',
  }) async {
    files[pathSegments.join('/')] = content;
  }

  @override
  Future<void> deleteFile(List<String> pathSegments) async {
    files.remove(pathSegments.join('/'));
  }

  @override
  Future<Set<String>> listFileNames(List<String> dirSegments) async {
    final prefix = '${dirSegments.join('/')}/';
    return {
      for (final key in files.keys)
        if (key.startsWith(prefix) && !key.substring(prefix.length).contains('/'))
          key.substring(prefix.length),
    };
  }
}

const _account = 'tester';
const _config = WebDavConfig(remotePath: '/root');
const _indexPath = 'root/bookmarks.json';
const _articlePath = 'root/articles/topic_1.md';

final _t0 = DateTime.utc(2026, 1, 1);
final _t1 = DateTime.utc(2026, 1, 2);
final _t2 = DateTime.utc(2026, 1, 3);

CloudBookmarkItem _item({
  DateTime? savedAt,
  DateTime? deletedAt,
  DateTime? updatedAt,
}) {
  return CloudBookmarkItem(
    remoteId: '1:0',
    topicId: 1,
    title: 'topic',
    url: 'https://linux.do/t/topic/1',
    bookmarkedAt: _t0,
    updatedAt: updatedAt ?? _t0,
    deletedAt: deletedAt,
    localContentSavedAt: savedAt,
  );
}

void main() {
  late Directory root;
  late BookmarkArticleStore store;
  late _FakeWebDavClient client;
  late WebDavBookmarkSyncService service;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('webdav_sync_test');
    store = BookmarkArticleStore(rootDirProvider: () async => root);
    client = _FakeWebDavClient();
    service = WebDavBookmarkSyncService(
      config: _config,
      articleStore: store,
      client: client,
    );
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  void putRemoteIndex(List<CloudBookmarkItem> items) {
    client.files[_indexPath] = BookmarkExportImportService.encodeBookmarksJson(
      items,
      includeDeleted: true,
    );
  }

  List<CloudBookmarkItem> remoteIndex() =>
      BookmarkExportImportService.decodeBookmarksJson(client.files[_indexPath]!);

  Future<WebDavSyncReport> sync(List<CloudBookmarkItem> local) =>
      service.sync(accountId: _account, localItemsIncludingDeleted: local);

  test('本地正文较新时覆盖远端', () async {
    await store.writeByFileName(_account, 'topic_1.md', 'new');
    client.files[_articlePath] = 'old';
    putRemoteIndex([_item(savedAt: _t1)]);

    final report = await sync([_item(savedAt: _t2)]);

    expect(client.files[_articlePath], 'new');
    expect(report.uploadedArticles, 1);
    expect(remoteIndex().single.localContentSavedAt?.toUtc(), _t2);
    expect(report.mergedItems.single.localContentSavedAt?.toUtc(), _t2);
  });

  test('远端正文较新时下载覆盖本地', () async {
    await store.writeByFileName(_account, 'topic_1.md', 'old');
    client.files[_articlePath] = 'new';
    putRemoteIndex([_item(savedAt: _t2)]);

    final report = await sync([_item(savedAt: _t1)]);

    expect(await store.readByFileName(_account, 'topic_1.md'), 'new');
    expect(report.downloadedArticles, 1);
    expect(report.mergedItems.single.localContentSavedAt?.toUtc(), _t2);
  });

  test('两端版本一致时不传输', () async {
    await store.writeByFileName(_account, 'topic_1.md', 'same');
    client.files[_articlePath] = 'same';
    putRemoteIndex([_item(savedAt: _t1)]);

    final report = await sync([_item(savedAt: _t1)]);

    expect(report.uploadedArticles, 0);
    expect(report.downloadedArticles, 0);
    expect(report.hasChanges, isFalse);
  });

  test('已删除的收藏清理两端正文', () async {
    await store.writeByFileName(_account, 'topic_1.md', 'body');
    client.files[_articlePath] = 'body';
    putRemoteIndex([_item(savedAt: _t1)]);

    final report = await sync([
      _item(savedAt: _t1, deletedAt: _t2, updatedAt: _t2),
    ]);

    expect(client.files.containsKey(_articlePath), isFalse);
    expect(await store.readByFileName(_account, 'topic_1.md'), isNull);
    expect(report.mergedItems.single.isDeleted, isTrue);
  });

  test('收到其他设备的删除记录时清理本地正文', () async {
    await store.writeByFileName(_account, 'topic_1.md', 'body');
    putRemoteIndex([_item(deletedAt: _t2, updatedAt: _t2)]);

    await sync([_item(savedAt: _t1)]);

    expect(await store.readByFileName(_account, 'topic_1.md'), isNull);
  });

  test('两端都没有正文文件时清除已离线标记', () async {
    putRemoteIndex([_item(savedAt: _t1)]);

    final report = await sync([_item()]);

    expect(report.mergedItems.single.localContentSavedAt, isNull);
    expect(remoteIndex().single.localContentSavedAt, isNull);
  });

  test('关闭正文同步时本地按实际文件显示，远端索引保持原样', () async {
    final offService = WebDavBookmarkSyncService(
      config: _config.copyWith(syncArticles: false),
      articleStore: store,
      client: client,
    );
    client.files[_articlePath] = 'body';
    putRemoteIndex([_item(savedAt: _t1)]);

    final report = await offService.sync(
      accountId: _account,
      localItemsIncludingDeleted: [_item()],
    );

    expect(report.mergedItems.single.localContentSavedAt, isNull);
    expect(remoteIndex().single.localContentSavedAt?.toUtc(), _t1);
    expect(client.files[_articlePath], 'body');
  });
}
