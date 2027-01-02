import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/cloud_bookmark.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/services/bookmarks/bookmark_export_import_service.dart';
import 'package:fluxdo/utils/url_helper.dart';

void main() {
  const creator = {
    'id': 12,
    'username': 'Author',
    'avatar_template': '/user_avatar/linux.do/author/{size}/123.png',
  };
  const reply = {
    'id': 42,
    'username': 'Reply',
    'post_number': 5,
    'avatar_template': '/user_avatar/linux.do/reply/{size}/456.png',
  };

  test('从话题详情收藏时分别保留主楼及具体回复的作者头像', () {
    final detail = TopicDetail.fromJson({
      'id': 7,
      'post_stream': {
        'posts': [
          {...creator, 'post_number': 1},
          reply,
        ],
      },
    });
    final topic = CloudBookmarkItem.fromTopicDetail(detail: detail);
    final post = CloudBookmarkItem.fromTopicDetail(
      detail: detail,
      post: detail.postStream.posts.last,
    );
    expect(topic.authorAvatarTemplate, creator['avatar_template']);
    expect(post.author, 'Reply');
    expect(post.authorAvatarTemplate, reply['avatar_template']);
    expect(post.authorAvatarUrl(size: 64), endsWith('/reply/72/456.png'));
  });

  test('主楼未加载时取话题创建者，不将当前可见的回复当主楼', () {
    final detail = TopicDetail.fromJson({
      'id': 7,
      'post_stream': {
        'posts': [reply],
      },
      'details': {'created_by': creator},
    });
    final item = CloudBookmarkItem.fromTopicDetail(detail: detail);
    expect(item.author, 'Author');
    expect(item.authorAvatarTemplate, creator['avatar_template']);
  });

  test('从话题卡片收藏使用发帖人，不误取最后回复人', () {
    final item = CloudBookmarkItem.fromOfficialTopic(
      topic: Topic.fromJson({
        'id': 7,
        'last_poster_username': 'Reply',
        'posters': [
          {'user': creator},
          {'user': reply},
        ],
      }),
    );
    expect(item.author, 'Author');
    expect(item.authorAvatarTemplate, creator['avatar_template']);
  });

  test('论坛书签从缓存导入后编辑和再保存仍保留头像，按当前 CDN 及尺寸解析', () {
    UrlHelper.debugSetOverrides(cdnUrl: 'https://cdn.example.org');
    addTearDown(UrlHelper.debugClearOverrides);
    final normalized = normalizeBookmarkListEntry({
      'id': 77,
      'topic_id': 7,
      'bookmarkable_type': 'Post',
      'linked_post_number': 5,
      'user': reply,
    }, userMap: {});
    final item = CloudBookmarkItem.fromOfficialTopic(
      topic: Topic.fromJson(normalized),
    );
    final backup = BookmarkExportImportService.encodeBookmarksJson([
      item.copyWith(note: '备注'),
    ]);
    final restored = BookmarkExportImportService.decodeBookmarksJson(backup)
        .single;
    expect(restored.author, 'Reply');
    expect(restored.authorAvatarTemplate, reply['avatar_template']);
    expect(
      restored.authorAvatarUrl(size: 64),
      'https://cdn.example.org/user_avatar/linux.do/reply/72/456.png',
    );
    expect(restored.copyWith(author: 'Other').authorAvatarTemplate, isNull);
  });

  test('旧收藏按用户名回退，无用户名不加载，不请求外部导入的非可信域名', () {
    final item = CloudBookmarkItem.fromCacheJson({'author': 'Author'});
    const url = 'https://linux.do/user_avatar/linux.do/author/72/1.png';
    expect(item.authorAvatarUrl(size: 64), url);
    expect(item.copyWith(author: '').authorAvatarUrl(size: 64), isNull);
    final imported = item.copyWith(
      authorAvatarTemplate: 'https://untrusted.example.org/{size}/foo.png',
    );
    expect(imported.authorAvatarUrl(size: 64), url);
  });

  test('合并旧端更新时仅保留同一作者的头像', () {
    final local = CloudBookmarkItem.fromCacheJson({
      'topic_id': 7,
      'author': 'Author',
      'author_avatar_template': creator['avatar_template'],
      'updated_at': '2026-01-01T00:00:00Z',
    });
    final newer = CloudBookmarkItem.fromCacheJson({
      'topic_id': 7,
      'author': 'Author',
      'updated_at': '2026-02-01T00:00:00Z',
    });
    final merged = mergeBookmarkLists([local], [newer]).single;
    expect(merged.authorAvatarTemplate, local.authorAvatarTemplate);
    final changed = mergeBookmarkLists(
      [local],
      [newer.copyWith(author: 'Reply')],
    );
    expect(changed.single.authorAvatarTemplate, isNull);
  });
}
