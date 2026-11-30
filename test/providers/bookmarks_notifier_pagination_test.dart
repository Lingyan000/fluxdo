import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/bookmarks_reconciler.dart';
import 'package:fluxdo/providers/bookmarks_repository.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/storage/bookmark_cache_dao.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/bookmark_hive_test_support.dart';

BookmarkCacheEntry _entry({
  required int bookmarkId,
  required DateTime updatedAt,
  String? name,
}) {
  return BookmarkCacheEntry(
    bookmarkId: bookmarkId,
    topicId: bookmarkId,
    nameNormalized: name,
    updatedAt: updatedAt,
    cachedAt: updatedAt,
    payload: {
      'id': bookmarkId,
      '_bookmark_id': bookmarkId,
      '_bookmark_updated_at': updatedAt.toUtc().toIso8601String(),
      '_bookmark_name': ?name,
      'title': 'Topic $bookmarkId',
    },
  );
}

Topic _remoteTopic(int id) {
  return Topic.fromJson({
    'id': id,
    'title': 'Remote Topic $id',
    'slug': 'remote-$id',
    '_bookmark_id': id,
  });
}

Future<List<BookmarkCacheEntry>> _preset(int count) async {
  return [
    for (var i = count; i >= 1; i--)
      _entry(
        bookmarkId: i,
        updatedAt: DateTime.utc(2026, 1, i),
        name: 'name_$i',
      ),
  ];
}

void main() {
  late BookmarkHiveTestSupport storage;
  late BookmarksRepository repo;
  const username = 'acct';

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    storage = await BookmarkHiveTestSupport.create();
    repo = BookmarksRepository(BookmarkCacheDao(boxFactory: storage.openBox));
  });

  tearDown(() async {
    await repo.dispose();
    await storage.dispose();
  });

  test('首屏仅 hydrate 前 20 条本地缓存，且后台最多只拉第 0 页不做全量翻页', () async {
    await repo.upsertEntries(username, await _preset(25));
    final fetchedRawPages = <int>[];

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) async => username),
        bookmarkRawPageLoaderProvider.overrideWithValue((page) async {
          fetchedRawPages.add(page);
          return BookmarkPageParseResult(
            topics: const [],
            entries: const [],
            moreUrl: null,
          );
        }),
      ],
    );
    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    addTearDown(sub.close);
    addTearDown(container.dispose);

    final topics = await container.read(bookmarksProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(topics, hasLength(20));
    expect(topics.first.bookmarkId, 25);
    expect(container.read(bookmarksProvider.notifier).hasMore, isTrue);
    // 后台仅保鲜第 0 页，不会触发全量多页扫描
    expect(fetchedRawPages, [0]);
  });

  test('首屏缓存少于一页（20 条）时 hasMore=false', () async {
    await repo.upsertEntries(username, await _preset(12));

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) async => username),
        bookmarkRawPageLoaderProvider.overrideWithValue(
          (_) async => BookmarkPageParseResult(
            topics: const [],
            entries: const [],
            moreUrl: null,
          ),
        ),
      ],
    );
    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    addTearDown(sub.close);
    addTearDown(container.dispose);

    final topics = await container.read(bookmarksProvider.future);
    expect(topics, hasLength(12));
    expect(container.read(bookmarksProvider.notifier).hasMore, isFalse);
  });

  test('loadMore 在线按需拉取下一页并在无 moreTopicsUrl 时收尾', () async {
    await repo.upsertEntries(username, await _preset(20));
    final requestedPages = <int>[];

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) async => username),
        bookmarkRawPageLoaderProvider.overrideWithValue(
          (_) async => BookmarkPageParseResult(
            topics: const [],
            entries: const [],
            moreUrl: null,
          ),
        ),
        bookmarksPageLoaderProvider.overrideWithValue((page, limit) async {
          requestedPages.add(page);
          if (page == 1) {
            return TopicListResponse(
              topics: [for (var i = 101; i <= 105; i++) _remoteTopic(i)],
              moreTopicsUrl: '/u/acct/bookmarks.json?page=2',
            );
          }
          return TopicListResponse(
            topics: [for (var i = 201; i <= 203; i++) _remoteTopic(i)],
            moreTopicsUrl: null,
          );
        }),
      ],
    );
    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    addTearDown(sub.close);
    addTearDown(container.dispose);

    await container.read(bookmarksProvider.future);
    final notifier = container.read(bookmarksProvider.notifier);

    await notifier.loadMore();
    expect(container.read(bookmarksProvider).value, hasLength(25));
    expect(notifier.hasMore, isTrue);

    await notifier.loadMore();
    expect(container.read(bookmarksProvider).value, hasLength(28));
    expect(notifier.hasMore, isFalse);
    expect(requestedPages, [1, 2]);
  });

  test('loadAllPages 逐页拉完剩余全部书签并在完成后收尾', () async {
    await repo.upsertEntries(username, await _preset(20));
    final requestedPages = <int>[];

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) async => username),
        bookmarkRawPageLoaderProvider.overrideWithValue(
          (_) async => BookmarkPageParseResult(
            topics: const [],
            entries: const [],
            moreUrl: null,
          ),
        ),
        bookmarksPageLoaderProvider.overrideWithValue((page, limit) async {
          requestedPages.add(page);
          if (page == 1) {
            return TopicListResponse(
              topics: [for (var i = 101; i <= 105; i++) _remoteTopic(i)],
              moreTopicsUrl: '/u/acct/bookmarks.json?page=2',
            );
          }
          return TopicListResponse(
            topics: [for (var i = 201; i <= 204; i++) _remoteTopic(i)],
            moreTopicsUrl: null,
          );
        }),
      ],
    );
    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    addTearDown(sub.close);
    addTearDown(container.dispose);

    await container.read(bookmarksProvider.future);
    final notifier = container.read(bookmarksProvider.notifier);

    await notifier.loadAllPages(pageDelay: Duration.zero);
    expect(container.read(bookmarksProvider).value, hasLength(29));
    expect(notifier.hasMore, isFalse);
    expect(notifier.isLoadingAll, isFalse);
    expect(requestedPages, [1, 2]);
  });
}
