import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/cloud_bookmark.dart';
import 'package:fluxdo/services/bookmarks/bookmark_export_import_service.dart';
import 'package:fluxdo/services/notion/notion_bookmark_backend.dart';
import 'package:fluxdo/services/notion/notion_client.dart';
import 'package:fluxdo/services/webdav/webdav_client.dart';
import 'package:fluxdo/services/webdav/webdav_config.dart';

void main() {
  group('本地收藏过滤与聚合', () {
    final t1 = DateTime.utc(2026, 11, 1, 10, 0).toLocal();
    final t2 = DateTime.utc(2026, 11, 2, 10, 0).toLocal();
    final t3 = DateTime.utc(2026, 11, 3, 10, 0).toLocal();

    final items = [
      CloudBookmarkItem(
        remoteId: '101:0',
        topicId: 101,
        title: 'Flutter 性能调优实战',
        url: 'https://linux.do/t/flutter/101',
        author: 'alice',
        siteCategory: '开发调优',
        siteTags: const ['flutter', 'perf'],
        category: '开发资料',
        tags: const ['Flutter', '性能'],
        note: '重点看 impeller 章节',
        bookmarkedAt: t1,
        updatedAt: t3,
        localContentSavedAt: t2,
      ),
      CloudBookmarkItem(
        remoteId: '102:0',
        topicId: 102,
        title: 'Rust 网络库架构复盘',
        url: 'https://linux.do/t/rust/102',
        author: 'bob',
        siteCategory: '开发调优',
        siteTags: const ['rust'],
        category: '开发资料',
        tags: const ['Rust', '性能'],
        note: '',
        bookmarkedAt: t2,
        updatedAt: t2,
      ),
      CloudBookmarkItem(
        remoteId: '103:0',
        topicId: 103,
        title: '搞机折腾笔记',
        url: 'https://linux.do/t/notes/103',
        author: 'charlie',
        siteCategory: '搞七捻三',
        siteTags: const ['日常'],
        category: null,
        tags: const ['随手记'],
        note: '周末试试',
        bookmarkedAt: t3,
        updatedAt: t1,
      ),
      CloudBookmarkItem(
        remoteId: '104:0',
        topicId: 104,
        title: '已删除的墓碑条目',
        url: 'https://linux.do/t/deleted/104',
        bookmarkedAt: t3,
        updatedAt: t3,
        deletedAt: t3,
      ),
    ];

    test('facets 聚合统计正确且自动排除软删除墓碑', () {
      final facets = buildCloudBookmarkFacets(items);
      expect(facets.totalCount, 3);
      expect(facets.unsetCategoryCount, 1);
      expect(facets.categoryCounts['开发资料'], 2);
      expect(facets.tagCounts['性能'], 2);
      expect(facets.siteCategoryCounts['开发调优'], 2);
      expect(facets.syncedContentCount, 1);
      expect(facets.unsyncedContentCount, 2);
    });

    test('支持我的分类、未分类与多标签 OR / AND 筛选', () {
      final unset = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(category: kCloudBookmarkUnsetCategory),
      );
      expect(unset.map((e) => e.topicId), [103]);

      final orTags = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(
          tags: {'Flutter', 'Rust'},
          matchAllTags: false,
        ),
      );
      expect(orTags.map((e) => e.topicId), [102, 101]);

      final andTags = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(tags: {'Flutter', '性能'}, matchAllTags: true),
      );
      expect(andTags.map((e) => e.topicId), [101]);
    });

    test('支持原站维度、正文状态、关键词与排序切换', () {
      final byContent = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(
          contentFilter: CloudBookmarkContentFilter.synced,
        ),
      );
      expect(byContent.map((e) => e.topicId), [101]);

      final byNoteKeyword = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(query: 'impeller'),
      );
      expect(byNoteKeyword.map((e) => e.topicId), [101]);

      final bySiteTag = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(siteTag: 'rust'),
      );
      expect(bySiteTag.map((e) => e.topicId), [102]);

      final byUpdated = filterCloudBookmarks(
        items,
        const CloudBookmarkFilter(sortBy: CloudBookmarkSortBy.updatedAtDesc),
      );
      expect(byUpdated.map((e) => e.topicId), [101, 102, 103]);
    });
  });

  group('多端合并、JSON 与 Markdown 导出导入', () {
    final t1 = DateTime.utc(2026, 11, 1, 10, 0).toLocal();
    final t2 = DateTime.utc(2026, 11, 2, 10, 0).toLocal();
    final t3 = DateTime.utc(2026, 11, 3, 10, 0).toLocal();

    test('mergeBookmarkLists 按最新时间胜出并保留双方关联字段与墓碑', () {
      final local = [
        CloudBookmarkItem(
          remoteId: '10:0',
          topicId: 10,
          title: '旧标题',
          url: 'https://linux.do/t/x/10',
          category: '旧分类',
          bookmarkedAt: t1,
          updatedAt: t1,
          localContentSavedAt: t1,
        ),
        CloudBookmarkItem(
          remoteId: '20:0',
          topicId: 20,
          title: '已被本机删除',
          url: 'https://linux.do/t/y/20',
          bookmarkedAt: t1,
          updatedAt: t3,
          deletedAt: t3,
        ),
      ];
      final remote = [
        CloudBookmarkItem(
          remoteId: 'page-uuid-10',
          backendType: CloudBookmarkBackendType.notion,
          topicId: 10,
          title: '新标题',
          url: 'https://linux.do/t/x/10',
          category: '新分类',
          notionPageId: 'page-uuid-10',
          docUrl: 'https://www.notion.so/page10',
          bookmarkedAt: t1,
          updatedAt: t2,
        ),
        CloudBookmarkItem(
          remoteId: '20:0',
          topicId: 20,
          title: '旧设备未删除版本',
          url: 'https://linux.do/t/y/20',
          bookmarkedAt: t1,
          updatedAt: t2,
        ),
      ];

      final merged = mergeBookmarkLists(local, remote);
      final item10 = merged.firstWhere((e) => e.topicId == 10);
      expect(item10.category, '新分类');
      expect(item10.effectiveNotionPageId, 'page-uuid-10');
      expect(item10.localContentSavedAt, t1);
      expect(item10.isDeleted, isFalse);

      final item20 = merged.firstWhere((e) => e.topicId == 20);
      expect(item20.isDeleted, isTrue);
    });

    test('JSON 编码解码往返无损且 Markdown 清单按分类分组', () {
      final items = [
        CloudBookmarkItem(
          remoteId: '42:0',
          topicId: 42,
          title: '深度剖析 Dart 并发',
          url: 'https://linux.do/t/dart/42',
          author: 'alice',
          category: '技术',
          tags: const ['Dart', '并发'],
          note: '值得精读',
          bookmarkedAt: t2,
          updatedAt: t2,
          localContentSavedAt: t2,
        ),
        CloudBookmarkItem(
          remoteId: '43:0',
          topicId: 43,
          title: '随手收藏',
          url: 'https://linux.do/t/misc/43',
          bookmarkedAt: t1,
          updatedAt: t1,
        ),
      ];

      final jsonStr = BookmarkExportImportService.encodeBookmarksJson(items);
      final decoded = BookmarkExportImportService.decodeBookmarksJson(jsonStr);
      expect(decoded.length, 2);
      expect(decoded.first.topicId, 42);
      expect(decoded.first.tags, ['Dart', '并发']);
      expect(decoded.first.hasLocalArticle, isTrue);

      final md = BookmarkExportImportService.buildMarkdownCatalog(
        items,
        documentTitle: '本地收藏',
        unsetCategoryLabel: '未分类',
      );
      expect(md, contains('# 本地收藏'));
      expect(md, contains('## 技术 (1)'));
      expect(md, contains('## 未分类 (1)'));
      expect(md, contains('[深度剖析 Dart 并发](https://linux.do/t/dart/42)'));
      expect(md, contains('> 值得精读'));
    });
  });

  group('WebDAV 客户端辅助工具', () {
    test('buildUrl 正确处理斜杠与路径拼接', () {
      final client = WebDavClient(
        const WebDavConfig(
          serverUrl: 'https://dav.jianguoyun.com/dav/',
          username: 'u',
          password: 'p',
          remotePath: '/FluxDO/bookmarks/',
        ),
      );
      expect(
        client.buildUrl([...client.config.remotePathSegments, 'bookmarks.json']),
        'https://dav.jianguoyun.com/dav/FluxDO/bookmarks/bookmarks.json',
      );
      expect(
        client.buildUrl(client.config.remotePathSegments, trailingSlash: true),
        'https://dav.jianguoyun.com/dav/FluxDO/bookmarks/',
      );
    });

    test('parsePropfindFileNames 能解析不同命名空间的 href 并忽略目录自身', () {
      const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response><D:href>/dav/FluxDO/bookmarks/articles/</D:href></D:response>
  <D:response><D:href>/dav/FluxDO/bookmarks/articles/topic_101.md</D:href></D:response>
  <D:response><d:href>/dav/FluxDO/bookmarks/articles/topic_202_post_9.md</d:href></D:response>
</D:multistatus>
''';
      final files = WebDavClient.parsePropfindFileNames(
        xml,
        expectedDirName: 'articles',
      );
      expect(files, {'topic_101.md', 'topic_202_post_9.md'});
    });
  });

  group('Notion URL 解析与字段映射', () {
    test('extractNotionIdFromInput 支持完整 URL、UUID 与 32 位 hex', () {
      expect(
        extractNotionIdFromInput(
          'https://www.notion.so/myworkspace/FluxDO-0123456789abcdef0123456789abcdef?v=99999999999999999999999999999999',
        ),
        '0123456789abcdef0123456789abcdef',
      );
      expect(
        extractNotionIdFromInput('01234567-89ab-cdef-0123-456789abcdef'),
        '01234567-89ab-cdef-0123-456789abcdef',
      );
      expect(extractNotionIdFromInput('not-an-id'), isNull);
    });

    test('Notion parsePageToItem 能正确还原书签元数据与 notionPageId', () {
      final page = <String, dynamic>{
        'id': 'page-1',
        'url': 'https://www.notion.so/page1',
        'created_time': '2026-11-01T00:00:00.000Z',
        'last_edited_time': '2026-11-02T00:00:00.000Z',
        'properties': {
          'Name': {
            'type': 'title',
            'title': [
              {'plain_text': '测试标题'},
            ],
          },
          'URL': {'type': 'url', 'url': 'https://linux.do/t/test/42/3'},
          'Topic ID': {'type': 'number', 'number': 42},
          'Post ID': {'type': 'number', 'number': 999},
          'Post Number': {'type': 'number', 'number': 3},
          'Author': {
            'type': 'rich_text',
            'rich_text': [
              {'plain_text': 'alice'},
            ],
          },
          'Category': {
            'type': 'select',
            'select': {'name': '必读'},
          },
          'Tags': {
            'type': 'multi_select',
            'multi_select': [
              {'name': '架构'},
            ],
          },
          'Bookmarked At': {
            'type': 'date',
            'date': {'start': '2026-11-01T00:00:00.000Z'},
          },
          'Content Synced At': {'type': 'date', 'date': null},
        },
      };

      final parsed = NotionBookmarkBackend.parsePageToItem(page);
      expect(parsed, isNotNull);
      expect(parsed!.effectiveNotionPageId, 'page-1');
      expect(parsed.topicId, 42);
      expect(parsed.postId, 999);
      expect(parsed.category, '必读');
      expect(parsed.hasContentBackup, isFalse);
    });

    test('Notion buildPageProperties 兼容中文标题列且新建时不发送空 select / 空 date', () {
      final item = CloudBookmarkItem(
        remoteId: '77:0',
        topicId: 77,
        title: '测试中文标题列',
        url: 'https://linux.do/t/test/77',
        bookmarkedAt: DateTime.utc(2026, 11, 20, 8, 0).toLocal(),
        updatedAt: DateTime.utc(2026, 11, 20, 8, 0).toLocal(),
      );
      final props = NotionBookmarkBackend.buildPageProperties(
        item,
        titlePropertyName: '名称',
        allowedPropertyTypes: const {
          '名称': 'title',
          'URL': 'url',
          'Topic ID': 'number',
          'Category': 'select',
          'Content Synced At': 'date',
        },
        isUpdate: false,
      );
      expect(props.containsKey('名称'), isTrue);
      expect(props.containsKey('Name'), isFalse);
      expect(props.containsKey('Category'), isFalse);
      expect(props.containsKey('Content Synced At'), isFalse);
    });
  });
}
