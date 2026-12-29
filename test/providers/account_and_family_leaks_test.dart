import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/cdk_user_info.dart';
import 'package:fluxdo/models/cloud_bookmark.dart';
import 'package:fluxdo/models/connect_stats.dart';
import 'package:fluxdo/models/ldc_user_info.dart';
import 'package:fluxdo/models/notification.dart';
import 'package:fluxdo/models/pending_post.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/sticker.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/ldc_reward/providers/ldc_reward_provider.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import 'package:fluxdo/plugins/plugins.dart';
import 'package:fluxdo/providers/app_state_refresher.dart';
import 'package:fluxdo/providers/bookmark_name_suggestions_provider.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/cdk_providers.dart';
import 'package:fluxdo/providers/cloud_bookmark_providers.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/directory_providers.dart';
import 'package:fluxdo/providers/export_history_provider.dart';
import 'package:fluxdo/providers/ldc_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/notion_config_provider.dart';
import 'package:fluxdo/providers/pinned_categories_provider.dart';
import 'package:fluxdo/providers/recent_notifications_provider.dart';
import 'package:fluxdo/providers/search_provider.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/sticker_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/topic_detail_provider.dart';
import 'package:fluxdo/providers/topic_list/tab_state_provider.dart';
import 'package:fluxdo/providers/topic_list/topic_list_provider.dart';
import 'package:fluxdo/providers/topic_search_provider.dart';
import 'package:fluxdo/providers/topic_session_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/notion/notion_bookmark_auto_sync.dart';
import 'package:fluxdo/services/notion/notion_bookmark_backend.dart';
import 'package:fluxdo/services/notion/notion_client.dart';
import 'package:fluxdo/services/notion/notion_config.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/sticker_market_service.dart';
import 'package:fluxdo/services/webdav/webdav_client.dart';
import 'package:fluxdo/services/webdav/webdav_config.dart';
import 'package:fluxdo/storage/app_database.dart';
import 'package:fluxdo/storage/bookmark_article_store.dart';
import 'package:fluxdo/storage/cloud_bookmark_mirror_dao.dart';
import 'package:fluxdo/storage/export_history_dao.dart';
import 'package:fluxdo/utils/export_utils.dart';
import 'package:fluxdo/widgets/bookmark/cloud_bookmarks_view.dart';
import 'package:fluxdo/widgets/layout/master_detail_pane_host.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_footer_section/post_footer_section.dart';
import 'package:fluxdo/widgets/share/export_sheet.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

User _makeUser(int id, String username, {int unread = 0}) {
  return User(
    id: id,
    username: username,
    trustLevel: 1,
    unreadNotifications: unread,
    allUnreadNotificationsCount: unread,
  );
}

TopicDetail _makeTopicDetail(
  int topicId, {
  int? replyCost,
  bool withFirstPost = false,
}) {
  final firstPostId = topicId * 100 + 1;
  return TopicDetail.fromJson({
    'id': topicId,
    'title': 'Topic $topicId',
    'slug': 'topic-$topicId',
    'posts_count': 1,
    'post_stream': {
      'posts': withFirstPost
          ? [
              {
                'id': firstPostId,
                'username': 'alice',
                'post_number': 1,
                'cooked': '<p>Topic $topicId first post</p>',
                'created_at': '2026-02-10T00:00:00.000Z',
                'updated_at': '2026-02-10T00:00:00.000Z',
              },
            ]
          : const <Map<String, dynamic>>[],
      'stream': withFirstPost ? [firstPostId] : const <int>[],
    },
    'category_id': 1,
    'details': const <String, dynamic>{},
    'reply_cost': ?replyCost,
  });
}

Topic _makeTopic(int id, {List<Tag> tags = const []}) {
  return Topic(
    id: id,
    title: 'Topic $id',
    slug: 'topic-$id',
    categoryId: '2',
    postsCount: 1,
    replyCount: 0,
    views: 1,
    likeCount: 0,
    tags: tags,
  );
}

class _MutableCurrentUser extends CurrentUserNotifier {
  _MutableCurrentUser(this._current);

  User? _current;

  @override
  FutureOr<User?> build() => _current;

  void emit(User? user) {
    _current = user;
    state = AsyncData(user);
  }

  @override
  Future<void> clearCache() async {
    _current = null;
  }
}

class _AsyncCurrentUser extends CurrentUserNotifier {
  _AsyncCurrentUser(this.completer);

  final Completer<User?> completer;

  @override
  Future<User?> build() => completer.future;

  @override
  Future<void> clearCache() async {}
}

class _QueuedCurrentUser extends CurrentUserNotifier {
  _QueuedCurrentUser(this._builder);

  FutureOr<User?> Function() _builder;

  void setNextBuilder(FutureOr<User?> Function() builder) {
    _builder = builder;
  }

  void emit(User? user) {
    state = AsyncData(user);
  }

  @override
  FutureOr<User?> build() => _builder();

  @override
  Future<void> clearCache() async {}
}

Future<void> _waitUntil(
  bool Function() condition, {
  int maxTurns = 80,
}) async {
  for (var i = 0; i < maxTurns; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _FakeUserSummary extends UserSummaryNotifier {
  @override
  Future<UserSummary?> build() async => null;

  @override
  Future<void> clearCache() async {}
}

class _FakeConnectStats extends ConnectStatsNotifier {
  @override
  Future<ConnectStats?> build() async => null;

  @override
  Future<void> clearCache() async {}
}

class _FakeBookmarkNameSuggestions extends BookmarkNameSuggestionsNotifier {
  @override
  List<String> build() => const <String>[];

  @override
  void clearCache() {}
}

class _FakeRecentSearches extends RecentSearchesNotifier {
  @override
  RecentSearchesState build() => const RecentSearchesState(hasLoaded: true);

  @override
  void clearCache() {}
}

class _FakeLdcUserInfo extends LdcUserInfoNotifier {
  @override
  Future<LdcUserInfo?> build() async => null;

  @override
  Future<void> disable() async {
    state = const AsyncData(null);
  }
}

class _FakeCdkUserInfo extends CdkUserInfoNotifier {
  @override
  Future<CdkUserInfo?> build() async => null;

  @override
  Future<void> disable() async {
    state = const AsyncData(null);
  }
}

class _FakeMetaversePlugins extends MetaversePluginsController {
  @override
  List<InstalledMetaversePlugin> build() => const <InstalledMetaversePlugin>[];

  @override
  Future<void> signOutAll() async {}
}

class _FakeTracking extends TopicTrackingStateNotifier {
  @override
  Map<int, TrackedTopicState> build() => const <int, TrackedTopicState>{};
}

class _FakeDiscourseService extends Fake implements DiscourseService {
  int recentNotificationsCalls = 0;
  int getPostsCalls = 0;
  int getPostRawCalls = 0;
  List<DiscourseNotification> recentNotifications = const [];
  bool authenticated = false;
  bool loggedIn = false;
  String? storedUsername;
  Future<String?> Function()? onGetUsername;
  Future<TopicDetail> Function(int topicId)? onGetTopicDetail;
  Future<PostStream> Function(int topicId, List<int> postIds)? onGetPosts;
  Future<String?> Function(int postId)? onGetPostRaw;
  Future<int> Function(int postId)? onBookmarkPost;
  Future<SearchResult> Function(String query, int page)? onSearch;
  Future<TopicListResponse> Function(int? categoryId, int page)?
  onFetchTopics;

  @override
  bool get isAuthenticated => authenticated;

  @override
  Future<bool> isLoggedIn() async => loggedIn;

  @override
  Future<String?> getUsername() async {
    final handler = onGetUsername;
    if (handler != null) return handler();
    return storedUsername;
  }

  @override
  Future<PostStream> getPosts(
    int topicId,
    List<int> postIds, {
    bool includeSuggested = false,
  }) async {
    getPostsCalls++;
    final handler = onGetPosts;
    if (handler != null) return handler(topicId, postIds);
    return PostStream(posts: const [], stream: postIds);
  }

  @override
  Future<String?> getPostRaw(int postId) async {
    getPostRawCalls++;
    final handler = onGetPostRaw;
    if (handler != null) return handler(postId);
    return 'raw content for post $postId';
  }

  @override
  Future<int> bookmarkPost(
    int postId, {
    String? name,
    DateTime? reminderAt,
    int? autoDeletePreference,
  }) async {
    final handler = onBookmarkPost;
    if (handler != null) return handler(postId);
    return 1;
  }

  @override
  Future<NotificationListResponse> getRecentNotifications({
    List<String>? types,
    bool silent = false,
    bool allowCoalescing = false,
  }) async {
    recentNotificationsCalls++;
    return NotificationListResponse(
      notifications: recentNotifications,
      totalRowsNotifications: recentNotifications.length,
      seenNotificationId: 0,
    );
  }

  @override
  Future<TopicDetail> getTopicDetail(
    int id, {
    int? postNumber,
    bool trackVisit = false,
    String? filter,
    String? usernameFilters,
    bool filterTopLevelReplies = false,
  }) {
    final handler = onGetTopicDetail;
    if (handler != null) return handler(id);
    return Future.value(_makeTopicDetail(id));
  }

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) {
    final handler = onSearch;
    if (handler != null) return handler(query, page);
    return Future.value(
      SearchResult(
        posts: const [],
        users: const [],
        groupedResult: GroupedSearchResult.fromJson(const {}),
      ),
    );
  }

  @override
  Future<TopicListResponse> getLatestTopics({
    int page = 0,
    String? order,
    bool? ascending,
  }) {
    final handler = onFetchTopics;
    if (handler != null) return handler(null, page);
    return Future.value(TopicListResponse(topics: [_makeTopic(1)]));
  }

  @override
  Future<TopicListResponse> getFilteredTopics({
    required String filter,
    int? categoryId,
    String? categorySlug,
    String? parentCategorySlug,
    List<String>? tags,
    String? period,
    int page = 0,
    String? order,
    bool? ascending,
    String? subset,
    List<int>? topicIds,
  }) {
    final handler = onFetchTopics;
    if (handler != null) return handler(categoryId, page);
    return Future.value(TopicListResponse(topics: [_makeTopic(2)]));
  }
}

class _FakeStickerMarketService extends StickerMarketService {
  _FakeStickerMarketService(
    super.prefs, {
    required Dio dio,
    required List<StickerGroup> initialSubscribed,
  }) : _subscribed = List<StickerGroup>.from(initialSubscribed),
       super(dio: dio);

  final List<StickerGroup> _subscribed;

  @override
  List<StickerGroup> getSubscribedGroups() =>
      List<StickerGroup>.unmodifiable(_subscribed);

  @override
  bool isSubscribed(String groupId) => _subscribed.any((g) => g.id == groupId);

  @override
  bool isSubscribedMetaFresh(StickerGroup group) => true;

  @override
  Future<void> subscribe(StickerGroup group) async {
    if (!_subscribed.any((g) => g.id == group.id)) {
      _subscribed.add(group);
    }
  }

  @override
  Future<void> unsubscribe(String groupId) async {
    _subscribed.removeWhere((g) => g.id == groupId);
  }

  @override
  Future<StickerGroupDetail> getGroupDetail(String groupId) async {
    return StickerGroupDetail(
      id: groupId,
      name: 'Group $groupId',
      icon: 'https://example.com/$groupId.png',
      emojis: [
        StickerItem(
          id: '$groupId-1',
          name: 'smile',
          url: 'https://example.com/$groupId-1.png',
          width: 64,
          height: 64,
          groupId: groupId,
        ),
      ],
    );
  }
}

class _StubWebDavConfigNotifier extends WebDavConfigNotifier {
  _StubWebDavConfigNotifier(this._config);

  final WebDavConfig _config;

  @override
  WebDavConfig build() => _config;

  @override
  Future<void> ensureLoaded() async {}
}

class _StubNotionConfigNotifier extends NotionConfigNotifier {
  _StubNotionConfigNotifier(SharedPreferences prefs, NotionConfig config)
    : super(
        repo: NotionConfigRepository(prefs),
        accountIdResolver: () async => 'alice',
      ) {
    state = config;
  }

  @override
  Future<void> ensureLoaded() async {}
}

class _InMemoryCloudBookmarkMirrorDao extends CloudBookmarkMirrorDao {
  final Map<String, List<CloudBookmarkItem>> _store = {};

  String _bucket(String accountId, CloudBookmarkBackendType type) =>
      '$accountId:${type.code}';

  @override
  Future<List<CloudBookmarkItem>> readAll(
    String accountId, [
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
  ]) async {
    final all = await readAllIncludingDeleted(accountId, backendType);
    return List.unmodifiable(all.where((i) => !i.isDeleted));
  }

  @override
  Future<List<CloudBookmarkItem>> readAllIncludingDeleted(
    String accountId, [
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
  ]) async {
    return List.unmodifiable(
      _store[_bucket(accountId, backendType)] ?? const [],
    );
  }

  @override
  Future<void> replaceAll(
    String accountId,
    CloudBookmarkBackendType backendType,
    List<CloudBookmarkItem> items,
  ) async {
    _store[_bucket(accountId, backendType)] = List<CloudBookmarkItem>.from(
      items,
    );
  }

  @override
  Future<void> upsertOne(
    String accountId,
    CloudBookmarkBackendType backendType,
    CloudBookmarkItem item,
  ) async {
    final list = _store.putIfAbsent(_bucket(accountId, backendType), () => []);
    list.removeWhere((e) => e.dedupeKey == item.dedupeKey);
    list.add(item);
  }
}

class _RecordingHttpAdapter implements HttpClientAdapter {
  _RecordingHttpAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;
  int closeCalls = 0;
  bool? lastForce;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _handler(options);

  @override
  void close({bool force = false}) {
    closeCalls++;
    lastForce = force;
  }
}

ResponseBody _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('L-P1-14: currentUsernameProvider 随 currentUserProvider 切号/登出联动', () {
    test('切号与登出自动通知下游，同账号非 username 变更不重建', () async {
      SharedPreferences.setMockInitialValues({
        'official_bookmark_pinned_ids_v1_alice': ['101'],
        'official_bookmark_pinned_ids_v1_bob': ['202'],
      });
      final prefs = await SharedPreferences.getInstance();
      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice', unread: 1));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(container.dispose);

      final seenUsernames = <String?>[];
      final sub = container.listen<AsyncValue<String?>>(
        currentUsernameProvider,
        (_, next) {
          if (next.hasValue) seenUsernames.add(next.value);
        },
        fireImmediately: true,
      );
      addTearDown(sub.close);

      expect(await container.read(currentUsernameProvider.future), 'alice');
      final prefsSub = container.listen(
        officialBookmarkViewPrefsProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(prefsSub.close);
      expect(
        container.read(officialBookmarkViewPrefsProvider).pinnedBookmarkIds,
        [101],
      );

      final countBeforeSameUserUpdate = seenUsernames.length;
      // 同账号未读数变更不应触发 currentUsernameProvider 重建
      userNotifier.emit(_makeUser(1, 'alice', unread: 9));
      await container.pump();
      expect(seenUsernames.length, countBeforeSameUserUpdate);

      // 切号 alice -> bob
      userNotifier.emit(_makeUser(2, 'bob'));
      expect(await container.read(currentUsernameProvider.future), 'bob');
      await container.pump();
      expect(
        container.read(officialBookmarkViewPrefsProvider).pinnedBookmarkIds,
        [202],
      );

      // 登出 bob -> null
      userNotifier.emit(null);
      expect(await container.read(currentUsernameProvider.future), isNull);
      await container.pump();
      expect(
        container.read(officialBookmarkViewPrefsProvider).pinnedBookmarkIds,
        isEmpty,
      );
    });

    test('currentUserProvider 异步首次解析完成后 currentUsernameProvider 自动就绪', () async {
      final completer = Completer<User?>();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          currentUserProvider.overrideWith(() => _AsyncCurrentUser(completer)),
        ],
      );
      addTearDown(container.dispose);

      final future = container.read(currentUsernameProvider.future);
      completer.complete(_makeUser(7, 'carol'));
      expect(await future, 'carol');
    });

    test('离线启动缺用户缓存时回退本地凭证用户名并读到本人书签，明确登出返回 null', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'offline_username_test_',
      );
      await AppDatabase.debugReset();
      Hive.init(tempDir.path);
      AppDatabase.debugMarkInitialized();
      addTearDown(() async {
        await AppDatabase.closeAccountBoxes();
        await AppDatabase.debugReset();
        await Hive.close();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
      });

      final dao = CloudBookmarkMirrorDao();
      final now = DateTime.utc(2026, 2, 1);
      await dao.upsertOne(
        'alice',
        CloudBookmarkBackendType.local,
        CloudBookmarkItem(
          remoteId: '777:0',
          topicId: 777,
          title: 'Alice 离线本地收藏',
          url: 'https://linux.do/t/topic/777',
          bookmarkedAt: now,
          updatedAt: now,
        ),
      );
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = _FakeDiscourseService()
        ..authenticated = true
        ..loggedIn = true
        ..storedUsername = 'alice';
      final userNotifier = _QueuedCurrentUser(
        () async => throw Exception('offline network error'),
      );
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
        ],
      );
      addTearDown(container.dispose);

      // 断网启动（currentUserProvider 为 AsyncError 且 value == null），
      // 存在本地登录凭证时应回退到本地用户名，而不是退回 default。
      expect(await container.read(currentUsernameProvider.future), 'alice');

      final sub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);
      await _waitUntil(
        () => container.read(cloudBookmarksProvider).items.isNotEmpty,
      );
      expect(
        container.read(cloudBookmarksProvider).items.map((i) => i.topicId),
        [777],
      );

      // 明确登出（AsyncData(null)）后，绝不走本地回退，严格返回 null
      AuthSession().advance();
      service
        ..authenticated = false
        ..loggedIn = false
        ..storedUsername = null;
      userNotifier.emit(null);
      expect(await container.read(currentUsernameProvider.future), isNull);
      await _waitUntil(
        () => container.read(cloudBookmarksProvider).items.isEmpty,
      );
      expect(container.read(cloudBookmarksProvider).items, isEmpty);
    });

    test('冷启动凭据 getUsername 挂起期间明确登出立即解阻返回 null，晚到旧值不重开 A 的书签', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'offline_logout_unblock_test_',
      );
      await AppDatabase.debugReset();
      Hive.init(tempDir.path);
      AppDatabase.debugMarkInitialized();
      addTearDown(() async {
        await AppDatabase.closeAccountBoxes();
        await AppDatabase.debugReset();
        await Hive.close();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
      });

      final dao = CloudBookmarkMirrorDao();
      final now = DateTime.utc(2026, 2, 1);
      await dao.upsertOne(
        'alice',
        CloudBookmarkBackendType.local,
        CloudBookmarkItem(
          remoteId: '778:0',
          topicId: 778,
          title: 'Alice 待检收藏',
          url: 'https://linux.do/t/topic/778',
          bookmarkedAt: now,
          updatedAt: now,
        ),
      );
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final getUsernameStarted = Completer<void>();
      final getUsernameCompleter = Completer<String?>();
      final service = _FakeDiscourseService()
        ..authenticated = true
        ..loggedIn = true
        ..onGetUsername = () {
          if (!getUsernameStarted.isCompleted) {
            getUsernameStarted.complete();
          }
          return getUsernameCompleter.future;
        };
      final userNotifier = _QueuedCurrentUser(
        () async => throw Exception('offline cold start error'),
      );
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
        ],
      );
      addTearDown(container.dispose);

      final observedValues = <AsyncValue<String?>>[];
      final usernameSub = container.listen<AsyncValue<String?>>(
        currentUsernameProvider,
        (_, next) => observedValues.add(next),
        fireImmediately: true,
      );
      addTearDown(usernameSub.close);
      final bookmarkSub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(bookmarkSub.close);

      // 确认已落入错误态并卡在挂起的 getUsername() I/O 上
      await getUsernameStarted.future;
      expect(getUsernameCompleter.isCompleted, isFalse);

      // 在不放行 getUsername() 的前提下发布明确登出 AsyncData(null)
      AuthSession().advance();
      service
        ..authenticated = false
        ..loggedIn = false;
      userNotifier.emit(null);

      // 必须立即解阻并返回 null，绝不卡死在旧 getUsername() 上
      expect(await container.read(currentUsernameProvider.future), isNull);
      expect(getUsernameCompleter.isCompleted, isFalse);
      expect(
        observedValues.any((v) => v.hasValue && v.value == null),
        isTrue,
      );

      // 随后放行晚到的旧 'alice'：既不得覆盖为 'alice'，也不得重新打开 A 的书签箱
      getUsernameCompleter.complete('alice');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await container.pump();

      expect(container.read(currentUsernameProvider).value, isNull);
      expect(container.read(cloudBookmarksProvider).items, isEmpty);
      expect(Hive.isBoxOpen('cloud_bookmark_mirror_local_alice'), isFalse);
      expect(
        AppDatabase.debugOpenBoxNames,
        isNot(contains('cloud_bookmark_mirror_local_alice')),
      );
    });
  });

  group('L-P1-14: AppDatabase 关闭旧账号 Hive Box 与并发安全', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('app_db_leak_test_');
      await AppDatabase.debugReset();
      Hive.init(tempDir.path);
      AppDatabase.debugMarkInitialized();
    });

    tearDown(() async {
      await AppDatabase.closeAccountBoxes();
      if (Hive.isBoxOpen('local_drafts')) {
        await Hive.box<Map>('local_drafts').close();
      }
      await AppDatabase.debugReset();
      await Hive.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('切号仅关闭旧账号全部 box（含 chat），登出关闭全部账号 box 并保留全局草稿 box', () async {
      final aliceBookmark = await AppDatabase.bookmarkBox('alice');
      final aliceCloud = await AppDatabase.cloudBookmarkBox('alice', 'local');
      final aliceExport = await AppDatabase.exportHistoryBox('alice');
      final aliceChat = await AppDatabase.namedBox('chat_cache_alice');
      final bobBookmark = await AppDatabase.bookmarkBox('bob');
      final draftsBox = await AppDatabase.namedBox('local_drafts');

      await aliceBookmark.put(1, {'k': 'v'});
      await aliceChat.put('snap', {'ok': true});
      await bobBookmark.put(2, {'k': 'bob'});
      await draftsBox.put('d1', {'draft': 'hello'});

      // 切号到 bob：关闭 alice 全部 4 个 box，保留 bob 与全局 local_drafts
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      expect(aliceBookmark.isOpen, isFalse);
      expect(aliceCloud.isOpen, isFalse);
      expect(aliceExport.isOpen, isFalse);
      expect(aliceChat.isOpen, isFalse);
      expect(bobBookmark.isOpen, isTrue);
      expect(draftsBox.isOpen, isTrue);
      expect(
        AppDatabase.debugOpenBoxNames,
        containsAll(['bookmark_cache_bob', 'local_drafts']),
      );
      expect(
        AppDatabase.debugOpenBoxNames,
        isNot(contains('chat_cache_alice')),
      );

      // 登出：关闭剩余所有账号级 box，保留全局 local_drafts
      await AppDatabase.closeAccountBoxes();
      expect(bobBookmark.isOpen, isFalse);
      expect(draftsBox.isOpen, isTrue);

      // 并发重复关闭应幂等不抛 HiveError，且重开后可正常读写
      await Future.wait([
        AppDatabase.closeAccountBoxes(),
        AppDatabase.closeBoxesForAccount('alice'),
        AppDatabase.closeBookmarkBox('alice'),
        AppDatabase.closeChatCacheBox('alice'),
      ]);

      final reopened = await AppDatabase.bookmarkBox('alice');
      expect(reopened.isOpen, isTrue);
      expect(reopened.get(1)?['k'], 'v');
    });

    test('_ensureInitialized 挂起期触发 closeAccountBoxes 时取消旧箱打开且协调表无残留', () async {
      await AppDatabase.debugReset();
      final initStarted = Completer<void>();
      final initGate = Completer<void>();
      AppDatabase.debugInitializer = () async {
        if (!initStarted.isCompleted) initStarted.complete();
        await initGate.future;
        Hive.init(tempDir.path);
      };

      final openFuture = AppDatabase.bookmarkBox('alice');
      await initStarted.future;
      // 尚未完成初始化时协调器已同步登记，关箱可准确命中该旧账号箱
      expect(AppDatabase.debugCoordinatorCount, 1);

      await AppDatabase.closeAccountBoxes();
      initGate.complete();

      await expectLater(openFuture, throwsA(isA<HiveError>()));
      expect(Hive.isBoxOpen('bookmark_cache_alice'), isFalse);
      expect(AppDatabase.debugOpenBoxNames, isEmpty);
      expect(AppDatabase.debugCoordinatorCount, 0);
    });

    test('replaceAll 在 clear 与 putAll 之间触发 closeAccountBoxes 时等待原子落盘完成且不留空库', () async {
      final dao = CloudBookmarkMirrorDao();
      final now = DateTime.utc(2026, 2, 2);
      final initialItem = CloudBookmarkItem(
        remoteId: '10:0',
        topicId: 10,
        title: '旧条目',
        url: 'https://linux.do/t/topic/10',
        bookmarkedAt: now,
        updatedAt: now,
      );
      final nextItem1 = CloudBookmarkItem(
        remoteId: '11:0',
        topicId: 11,
        title: '新条目 1',
        url: 'https://linux.do/t/topic/11',
        bookmarkedAt: now.add(const Duration(minutes: 1)),
        updatedAt: now.add(const Duration(minutes: 1)),
      );
      final nextItem2 = CloudBookmarkItem(
        remoteId: '12:0',
        topicId: 12,
        title: '新条目 2',
        url: 'https://linux.do/t/topic/12',
        bookmarkedAt: now.add(const Duration(minutes: 2)),
        updatedAt: now.add(const Duration(minutes: 2)),
      );

      await dao.upsertOne(
        'alice',
        CloudBookmarkBackendType.local,
        initialItem,
      );

      final reachedMidReplace = Completer<void>();
      final allowPutAll = Completer<void>();
      dao.debugBeforeReplaceAllPutAll = () async {
        if (!reachedMidReplace.isCompleted) reachedMidReplace.complete();
        await allowPutAll.future;
      };

      final replaceFuture = dao.replaceAll(
        'alice',
        CloudBookmarkBackendType.local,
        [nextItem1, nextItem2],
      );
      await reachedMidReplace.future;

      var closeCompleted = false;
      final closeFuture = AppDatabase.closeAccountBoxes().then((_) {
        closeCompleted = true;
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      // 关箱必须等待 clear -> putAll 原子区间完成，不可提前关箱炸空主库
      expect(closeCompleted, isFalse);

      allowPutAll.complete();
      await Future.wait([replaceFuture, closeFuture]);

      expect(closeCompleted, isTrue);
      expect(Hive.isBoxOpen('cloud_bookmark_mirror_local_alice'), isFalse);
      expect(AppDatabase.debugOpenBoxNames, isEmpty);
      expect(AppDatabase.debugCoordinatorCount, 0);

      // 重开校验落盘数据完整不为空
      dao.debugBeforeReplaceAllPutAll = null;
      final reloaded = await dao.readAll('alice');
      expect(reloaded.map((i) => i.topicId).toSet(), {11, 12});

      await AppDatabase.closeAccountBoxes();
      expect(AppDatabase.debugCoordinatorCount, 0);
    });

    test('混合大小写 replaceAll(Alice) 停在 clear 后调用 closeCloudBookmarkBox(alice) 仍受原子保护且无残留', () async {
      final dao = CloudBookmarkMirrorDao();
      final now = DateTime.utc(2026, 2, 3);
      final oldItem = CloudBookmarkItem(
        remoteId: '20:0',
        topicId: 20,
        title: '旧条目',
        url: 'https://linux.do/t/topic/20',
        bookmarkedAt: now,
        updatedAt: now,
      );
      final newItem1 = CloudBookmarkItem(
        remoteId: '21:0',
        topicId: 21,
        title: '混合大小写条目 1',
        url: 'https://linux.do/t/topic/21',
        bookmarkedAt: now.add(const Duration(minutes: 1)),
        updatedAt: now.add(const Duration(minutes: 1)),
      );
      final newItem2 = CloudBookmarkItem(
        remoteId: '22:0',
        topicId: 22,
        title: '混合大小写条目 2',
        url: 'https://linux.do/t/topic/22',
        bookmarkedAt: now.add(const Duration(minutes: 2)),
        updatedAt: now.add(const Duration(minutes: 2)),
      );

      await dao.upsertOne('Alice', CloudBookmarkBackendType.local, oldItem);

      final reachedMidReplace = Completer<void>();
      final allowPutAll = Completer<void>();
      dao.debugBeforeReplaceAllPutAll = () async {
        if (!reachedMidReplace.isCompleted) reachedMidReplace.complete();
        await allowPutAll.future;
      };

      final replaceFuture = dao.replaceAll(
        'Alice',
        CloudBookmarkBackendType.local,
        [newItem1, newItem2],
      );
      await reachedMidReplace.future;

      var closeCompleted = false;
      final closeFuture = AppDatabase.closeCloudBookmarkBox(
        'alice',
        'local',
      ).then((_) => closeCompleted = true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      // 必须命中同一规范小写协调器并等待 putAll() 完成，绝不绕过锁提前关箱炸空主库
      expect(closeCompleted, isFalse);

      allowPutAll.complete();
      await Future.wait([replaceFuture, closeFuture]);

      expect(closeCompleted, isTrue);
      expect(Hive.isBoxOpen('cloud_bookmark_mirror_local_alice'), isFalse);
      expect(AppDatabase.debugOpenBoxNames, isEmpty);
      expect(AppDatabase.debugCoordinatorCount, 0);

      dao.debugBeforeReplaceAllPutAll = null;
      final reloaded = await dao.readAll('Alice');
      expect(reloaded.map((i) => i.topicId).toSet(), {21, 22});
      await AppDatabase.closeCloudBookmarkBox('ALICE', 'LOCAL');
      expect(AppDatabase.debugCoordinatorCount, 0);
    });

    test('空闲箱以不同大小写别名关闭后协调表条目数归零', () async {
      final bmBox = await AppDatabase.bookmarkBox('Alice');
      final exportBox = await AppDatabase.exportHistoryBox('Alice');
      final chatBox = await AppDatabase.namedBox('chat_cache_Alice');
      expect(bmBox.isOpen, isTrue);
      expect(exportBox.isOpen, isTrue);
      expect(chatBox.isOpen, isTrue);
      expect(AppDatabase.debugCoordinatorCount, 3);

      await AppDatabase.closeBookmarkBox('aLiCe');
      await AppDatabase.closeExportHistoryBox('ALICE');
      await AppDatabase.closeChatCacheBox('alice');

      expect(bmBox.isOpen, isFalse);
      expect(exportBox.isOpen, isFalse);
      expect(chatBox.isOpen, isFalse);
      expect(AppDatabase.debugOpenBoxNames, isEmpty);
      expect(AppDatabase.debugCoordinatorCount, 0);
    });
  });

  group('L-P1-14: AppStateRefresher.resetForLogout 登出收口', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('logout_refresher_test_');
      await AppDatabase.debugReset();
      Hive.init(tempDir.path);
      AppDatabase.debugMarkInitialized();
      PendingReplyTargetRegistry.debugReset();
      PreloadedDataService().debugSeed(currentUser: null, siteSettings: null);
    });

    tearDown(() async {
      PendingReplyTargetRegistry.debugReset();
      await AppDatabase.closeAccountBoxes();
      await AppDatabase.debugReset();
      await Hive.close();
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      '登出主动 invalidate recentNotificationsProvider、清待审记录、释放旧分类 tab 并关闭旧 Box',
      () async {
        SharedPreferences.setMockInitialValues({
          'pinned_category_ids': ['2'],
          // 即使本次启动没打开过搜索，也要清掉上次的本机浏览记录。
          'recently_viewed_topics_v1':
              '{"userId":1,"username":"alice","topics":[{"id":42}]}',
        });
        final prefs = await SharedPreferences.getInstance();
        final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
        final service = _FakeDiscourseService()
          ..recentNotifications = [
            DiscourseNotification.fromJson({
              'id': 10,
              'user_id': 1,
              'notification_type': 2,
              'read': false,
            }),
          ];

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            discourseServiceProvider.overrideWithValue(service),
            currentUserProvider.overrideWith(() => userNotifier),
            userSummaryProvider.overrideWith(_FakeUserSummary.new),
            connectStatsProvider.overrideWith(_FakeConnectStats.new),
            bookmarkNameSuggestionsProvider.overrideWith(
              _FakeBookmarkNameSuggestions.new,
            ),
            recentSearchesProvider.overrideWith(_FakeRecentSearches.new),
            ldcUserInfoProvider.overrideWith(_FakeLdcUserInfo.new),
            cdkUserInfoProvider.overrideWith(_FakeCdkUserInfo.new),
            metaversePluginsProvider.overrideWith(_FakeMetaversePlugins.new),
            topicTrackingStateProvider.overrideWith(_FakeTracking.new),
            categoryMapProvider.overrideWith(
              (ref) => AsyncData({
                2: Category(
                  id: 2,
                  name: '开发',
                  color: '0088CC',
                  textColor: 'FFFFFF',
                  slug: 'dev',
                ),
              }),
            ),
          ],
        );
        addTearDown(container.dispose);

        // 预热旧账号数据：通知、Hive box、待审目标、分类列表与标签筛选
        final beforeNotifications = await container.read(
          recentNotificationsProvider.future,
        );
        expect(beforeNotifications, hasLength(1));
        expect(service.recentNotificationsCalls, 1);

        final bookmarkBox = await AppDatabase.bookmarkBox('alice');
        final chatBox = await AppDatabase.namedBox('chat_cache_alice');
        expect(bookmarkBox.isOpen, isTrue);
        expect(chatBox.isOpen, isTrue);

        PendingReplyTargetRegistry.record(88, 5);
        expect(PendingReplyTargetRegistry.contains(88), isTrue);

        container.read(tabTagsProvider(2).notifier).state = ['flutter'];
        await container.read(topicListProvider(2).future);
        expect(container.read(topicListProvider(2).exists), isTrue);

        // 执行登出收口
        await AppStateRefresher.resetForLogout(container);
        await container.pump();
        expect(prefs.containsKey('recently_viewed_topics_v1'), isFalse);
        expect(container.read(recentlyViewedTopicsProvider), isEmpty);

        // 1. 旧账号 Hive Box 已全部关闭
        expect(bookmarkBox.isOpen, isFalse);
        expect(chatBox.isOpen, isFalse);
        // 2. 待审回复目标注册表已清空
        expect(PendingReplyTargetRegistry.contains(88), isFalse);
        // 3. 无监听的非活跃分类列表自动回收，标签筛选已重置
        expect(container.read(topicListProvider(2).exists), isFalse);
        expect(container.read(tabTagsProvider(2)), isEmpty);
        // 4. recentNotificationsProvider 已失效；在明确登出态下返回空且不发多余请求
        expect(await container.read(currentUserProvider.future), isNull);
        final afterNotifications = await container.read(
          recentNotificationsProvider.future,
        );
        expect(afterNotifications, isEmpty);
        expect(service.recentNotificationsCalls, 1);
      },
    );

    test('已挂载 recentNotificationsProvider 从登出态刷新登录并延迟返回 B 时自动拉取 B 的通知', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final userNotifier = _QueuedCurrentUser(() async => null);
      final service = _FakeDiscourseService();

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(container.dispose);

      // 持续挂载监听器（模拟快捷通知面板保持监听状态，全程不重开）
      final sub = container.listen(
        recentNotificationsProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);

      // 初始为明确登出态：返回空列表且零请求
      expect(await container.read(recentNotificationsProvider.future), isEmpty);
      expect(service.recentNotificationsCalls, 0);

      // 从登出态开始刷新登录：currentUserProvider 进入 AsyncLoading 并保留旧值 null
      final loginCompleter = Completer<User?>();
      userNotifier.setNextBuilder(() => loginCompleter.future);
      service.recentNotifications = [
        DiscourseNotification.fromJson({
          'id': 901,
          'user_id': 2,
          'notification_type': 2,
          'read': false,
        }),
      ];

      container.invalidate(currentUserProvider);
      container.invalidate(recentNotificationsProvider);
      await container.pump();

      final loadingUser = container.read(currentUserProvider);
      expect(loadingUser.isLoading, isTrue);
      expect(loadingUser.hasValue, isTrue);
      expect(loadingUser.value, isNull);
      expect(service.recentNotificationsCalls, 0);

      // 登录延迟返回 B：无需关闭/重开监听，自动拉取到 B 的通知
      loginCompleter.complete(_makeUser(2, 'bob'));
      await _waitUntil(
        () => (container.read(recentNotificationsProvider).value ?? const [])
            .any((n) => n.id == 901),
      );
      expect(service.recentNotificationsCalls, 1);
      expect(
        container.read(recentNotificationsProvider).value?.map((n) => n.id),
        [901],
      );

      // 同账号非身份字段变更（未读数刷新）不触发多余重建
      userNotifier.emit(_makeUser(2, 'bob', unread: 5));
      await container.pump();
      expect(service.recentNotificationsCalls, 1);
    });

    test('保持同一订阅不手工 invalidate，仅切换 currentUserProvider 身份即自动重载与清零', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final userNotifier = _MutableCurrentUser(null);
      final service = _FakeDiscourseService();

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(container.dispose);

      // 全程只保持这一个订阅，绝不手工 invalidate(recentNotificationsProvider)
      final sub = container.listen(
        recentNotificationsProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);

      // 1. 登出态：空列表且零请求
      expect(await container.read(recentNotificationsProvider.future), isEmpty);
      expect(service.recentNotificationsCalls, 0);

      // 2. 仅切换身份到 alice：自动拉取 A 的通知
      service.recentNotifications = [
        DiscourseNotification.fromJson({
          'id': 1001,
          'user_id': 1,
          'notification_type': 2,
          'read': false,
        }),
      ];
      userNotifier.emit(_makeUser(1, 'alice'));
      await _waitUntil(
        () => (container.read(recentNotificationsProvider).value ?? const [])
            .any((n) => n.id == 1001),
      );
      expect(service.recentNotificationsCalls, 1);
      expect(
        container.read(recentNotificationsProvider).value?.map((n) => n.id),
        [1001],
      );

      // 3. 仅切换身份到 bob：自动拉取 B 的通知
      service.recentNotifications = [
        DiscourseNotification.fromJson({
          'id': 2002,
          'user_id': 2,
          'notification_type': 2,
          'read': false,
        }),
      ];
      userNotifier.emit(_makeUser(2, 'bob'));
      await _waitUntil(
        () => (container.read(recentNotificationsProvider).value ?? const [])
            .any((n) => n.id == 2002),
      );
      expect(service.recentNotificationsCalls, 2);
      expect(
        container.read(recentNotificationsProvider).value?.map((n) => n.id),
        [2002],
      );

      // 4. 仅切换回明确登出态：自动归空且不再发匿名请求
      userNotifier.emit(null);
      await _waitUntil(
        () =>
            container.read(recentNotificationsProvider).hasValue &&
            (container.read(recentNotificationsProvider).value ?? const [])
                .isEmpty,
      );
      expect(container.read(recentNotificationsProvider).value, isEmpty);
      expect(service.recentNotificationsCalls, 2);
    });
  });

  group('L-P1-15 / P-P1-17: 平行视界宿主栈与高频 family 自动释放', () {
    testWidgets('MasterDetailPaneHost 卸载后清理单实例栈状态', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: AppWindow(
            home: MasterDetailPaneHost(
              stackProvider: selectedHistoryPaneProvider,
              clearOnInit: false,
              emptyDetail: const SizedBox.shrink(),
              master: const FluxScaffold(body: Text('历史列表')),
            ),
          ),
        ),
      );
      await tester.pump();

      // 写入栈状态后立刻卸载宿主（不渲染真实详情子树，专注验证 dispose 清理语义）
      container.read(selectedHistoryPaneProvider.notifier).select(topicId: 99);
      expect(container.read(selectedHistoryPaneProvider).hasSelection, isTrue);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const SizedBox.shrink(),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(container.read(selectedHistoryPaneProvider).hasSelection, isFalse);
    });

    test('selectedUserProfile/Category/Tag family 在无监听后自动释放', () async {
      final container = ProviderContainer(retry: (_, _) => null);
      addTearDown(container.dispose);

      final userProvider = selectedUserProfilePaneProvider('alice');
      final catProvider = selectedCategoryPaneProvider(12);
      final tagProvider = selectedTagPaneProvider('dart');

      final sub1 = container.listen(userProvider, (_, _) {});
      final sub2 = container.listen(catProvider, (_, _) {});
      final sub3 = container.listen(tagProvider, (_, _) {});

      container.read(userProvider.notifier).select(topicId: 1);
      container.read(catProvider.notifier).select(topicId: 2);
      container.read(tagProvider.notifier).select(topicId: 3);

      expect(container.read(userProvider.exists), isTrue);
      expect(container.read(catProvider.exists), isTrue);
      expect(container.read(tagProvider.exists), isTrue);

      sub1.close();
      sub2.close();
      sub3.close();
      await container.pump();

      expect(container.read(userProvider.exists), isFalse);
      expect(container.read(catProvider.exists), isFalse);
      expect(container.read(tagProvider.exists), isFalse);
    });

    test(
      'detailScrollPositionProvider / topicSearchProvider / topicSessionProvider 自动释放与安全退出',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final searchCompleter = Completer<SearchResult>();
        final service = _FakeDiscourseService()
          ..onSearch = (_, _) => searchCompleter.future;
        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            discourseServiceProvider.overrideWithValue(service),
          ],
        );
        addTearDown(container.dispose);

        // 1. detailScrollPositionProvider
        const scrollKey = (topicId: 42, instanceId: 'uuid-scroll-1');
        final scrollSub = container.listen(
          detailScrollPositionProvider(scrollKey),
          (_, _) {},
        );
        container.read(detailScrollPositionProvider(scrollKey).notifier).state =
            88;
        expect(container.read(detailScrollPositionProvider(scrollKey)), 88);
        scrollSub.close();
        await container.pump();
        expect(
          container.read(detailScrollPositionProvider(scrollKey).exists),
          isFalse,
        );

        // 2. topicSessionProvider
        final sessionSub = container.listen(topicSessionProvider(42), (_, _) {});
        container.read(topicSessionProvider(42).notifier)
          ..markAsRead({1, 2})
          ..setTopicTitle('测试标题')
          ..setDanmakuOff(100, true);
        expect(
          container.read(topicSessionProvider(42)).readPostNumbers,
          {1, 2},
        );
        sessionSub.close();
        await container.pump();
        expect(container.read(topicSessionProvider(42).exists), isFalse);

        // 3. topicSearchProvider：释放后延迟 exitSearchMode 与在途搜索返回均不抛异常
        final searchSub = container.listen(topicSearchProvider(42), (_, _) {});
        final searchNotifier = container.read(topicSearchProvider(42).notifier);
        searchNotifier.enterSearchMode();
        final pendingSearch = searchNotifier.search('flutter');
        searchSub.close();
        await container.pump();
        expect(container.read(topicSearchProvider(42).exists), isFalse);

        // 模拟 TopicDetailPage.dispose() 中 Future(_topicSearchNotifier.exitSearchMode)
        expect(() => searchNotifier.exitSearchMode(), returnsNormally);
        searchCompleter.complete(
          SearchResult(
            posts: const [],
            users: const [],
            groupedResult: GroupedSearchResult.fromJson(const {}),
          ),
        );
        await pendingSearch;
        expect(container.read(topicSearchProvider(42).exists), isFalse);
      },
    );

    test('topicListProvider 取消置顶时释放分类列表与标签，且 _knownTags 有上限保护', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();
      PreloadedDataService().debugSeed(currentUser: null, siteSettings: null);
      final manyTags = [
        for (var i = 1; i <= 550; i++) Tag(id: i, name: 'tag-$i'),
      ];
      final service = _FakeDiscourseService()
        ..onFetchTopics = (categoryId, page) async => TopicListResponse(
          topics: [_makeTopic(categoryId ?? 1)],
          tags: manyTags,
        );
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          topicTrackingStateProvider.overrideWith(_FakeTracking.new),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(tabTagsProvider(2).notifier).state = ['dart'];
      await container.read(topicListProvider(2).future);
      await container.pump();

      // 已置顶分类无 widget watcher 时仍保持存活（模拟 tab 切换保留状态）
      expect(container.read(topicListProvider(2).exists), isTrue);
      // knownTags 受 500 条上限约束，保留最新的 500 条
      expect(
        container.read(topicListProvider(2).notifier).knownTags.length,
        500,
      );

      // 取消置顶分类 2：应清理标签并释放 topicListProvider(2)
      container.read(pinnedCategoriesProvider.notifier).remove(2);
      await container.pump();
      expect(container.read(topicListProvider(2).exists), isFalse);
      expect(container.read(tabTagsProvider(2)), isEmpty);
    });

    test('stickerGroupDetailProvider 已订阅常驻、退订后自动释放', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dummyDio = Dio();
      addTearDown(dummyDio.close);
      const group = StickerGroup(
        id: 'pack-1',
        name: '测试包',
        icon: 'https://example.com/icon.png',
        order: 0,
        emojiCount: 1,
        isArchived: false,
      );
      final stickerService = _FakeStickerMarketService(
        prefs,
        dio: dummyDio,
        initialSubscribed: [group],
      );
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          stickerMarketServiceProvider.overrideWithValue(stickerService),
        ],
      );
      addTearDown(container.dispose);

      final detail = await container.read(
        stickerGroupDetailProvider('pack-1').future,
      );
      await container.pump();
      expect(detail.id, 'pack-1');
      // 已订阅分组即使无 widget watch 也应常驻内存
      expect(
        container.read(stickerGroupDetailProvider('pack-1').exists),
        isTrue,
      );

      // 退订后释放 keepAlive，自动回收
      await container
          .read(subscribedStickerGroupsProvider.notifier)
          .unsubscribe('pack-1');
      await container.pump();
      expect(
        container.read(stickerGroupDetailProvider('pack-1').exists),
        isFalse,
      );
    });
  });

  group(
    'L-P2-12: TopicDetailNotifier await 期间 dispose/invalidate 不残留写入 TopicPluginData',
    () {
      setUp(TopicPluginData.clear);
      tearDown(TopicPluginData.clear);

      test('build() 在 await 期间 container.dispose() 后，晚到响应不写 TopicPluginData', () async {
        final completer = Completer<TopicDetail>();
        final service = _FakeDiscourseService()
          ..onGetTopicDetail = (_) => completer.future;
        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [discourseServiceProvider.overrideWithValue(service)],
        );

        const params = TopicDetailParams(301, instanceId: 'inst-dispose');
        final sub = container.listen(topicDetailProvider(params), (_, _) {});
        // 同时验证 detailScrollPositionProvider 与 topicSessionProvider 已随详情实例保活
        expect(
          container.read(
            detailScrollPositionProvider((
              topicId: 301,
              instanceId: 'inst-dispose',
            )).exists,
          ),
          isTrue,
        );
        expect(container.read(topicSessionProvider(301).exists), isTrue);

        sub.close();
        container.dispose();

        // 在途请求晚到返回，包含插件扩展字段 reply_cost
        completer.complete(_makeTopicDetail(301, replyCost: 9));
        await Future<void>.delayed(Duration.zero);

        expect(TopicPluginData.of(301), isEmpty);
        expect(TopicDetailNotifier.activeParamsFor(301), isNull);
      });

      test('build() 发生 invalidate 重跑时，旧请求晚到不得覆盖新世代 TopicPluginData', () async {
        final first = Completer<TopicDetail>();
        final second = Completer<TopicDetail>();
        var callCount = 0;
        final service = _FakeDiscourseService()
          ..onGetTopicDetail = (_) {
            callCount++;
            return callCount == 1 ? first.future : second.future;
          };
        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [discourseServiceProvider.overrideWithValue(service)],
        );
        addTearDown(container.dispose);

        const params = TopicDetailParams(302, instanceId: 'inst-gen');
        final sub = container.listen(topicDetailProvider(params), (_, _) {});
        addTearDown(sub.close);

        // 触发 invalidate，使第一代请求失效
        container.invalidate(topicDetailProvider(params));
        await container.pump();

        // 第二代请求先返回（reply_cost = 3）
        second.complete(_makeTopicDetail(302, replyCost: 3));
        await container.read(topicDetailProvider(params).future);
        expect(TopicPluginData.of(302)['reply_cost'], 3);

        // 第一代旧请求晚到（reply_cost = 99），不应覆盖新值
        first.complete(_makeTopicDetail(302, replyCost: 99));
        await Future<void>.delayed(Duration.zero);
        expect(TopicPluginData.of(302)['reply_cost'], 3);
      });
    },
  );

  group('L-P2-12: _RewardCooldown 与 PendingReplyTargetRegistry 过期及容量淘汰', () {
    tearDown(() {
      debugResetRewardCooldown();
      PendingReplyTargetRegistry.debugReset();
    });

    test('_RewardCooldown 淘汰过期条目并受容量上限约束', () {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      debugResetRewardCooldown(clock: () => now);

      debugMarkRewardCooldown(topicId: 1, postId: 1, userId: 1);
      debugMarkRewardCooldown(topicId: 2, postId: 2, userId: 1);
      expect(debugRewardCooldownLength, 2);
      expect(checkRewardCooldown(topicId: 1, postId: 1, userId: 1), 120);

      // 推进 3 分钟超过 2 分钟冷却期，检查任意条目时一并淘汰过期记录
      now = now.add(const Duration(minutes: 3));
      expect(
        checkRewardCooldown(topicId: 999, postId: 999, userId: 999),
        isNull,
      );
      expect(debugRewardCooldownLength, 0);

      // 连续标记超过上限 128 条时严格淘汰最早条
      for (var i = 1; i <= 150; i++) {
        debugMarkRewardCooldown(topicId: i, postId: i, userId: 1);
      }
      expect(debugRewardCooldownLength, 128);
      expect(checkRewardCooldown(topicId: 1, postId: 1, userId: 1), isNull);
      expect(
        checkRewardCooldown(topicId: 150, postId: 150, userId: 1),
        isNotNull,
      );
    });

    test('PendingReplyTargetRegistry 保留 null 语义、淘汰过期条目并受容量上限约束', () {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      PendingReplyTargetRegistry.debugReset(clock: () => now);

      // null 代表确认直接回复话题，应与未记录区分
      PendingReplyTargetRegistry.record(1, null);
      PendingReplyTargetRegistry.record(2, 15);
      expect(PendingReplyTargetRegistry.contains(1), isTrue);
      expect(PendingReplyTargetRegistry.lookup(1), isNull);
      expect(PendingReplyTargetRegistry.lookup(2), 15);
      expect(PendingReplyTargetRegistry.contains(999), isFalse);

      // 推进 25 小时超过 24 小时 TTL，过期淘汰
      now = now.add(const Duration(hours: 25));
      expect(PendingReplyTargetRegistry.contains(1), isFalse);
      expect(PendingReplyTargetRegistry.debugLength, 0);

      // 连续记录超过 100 条上限时淘汰最早条
      for (var i = 1; i <= 120; i++) {
        PendingReplyTargetRegistry.record(i, i);
      }
      expect(PendingReplyTargetRegistry.debugLength, 100);
      expect(PendingReplyTargetRegistry.contains(1), isFalse);
      expect(PendingReplyTargetRegistry.contains(20), isFalse);
      expect(PendingReplyTargetRegistry.contains(21), isTrue);
      expect(PendingReplyTargetRegistry.lookup(120), 120);
    });
  });

  group('L-P2-12: 云书签同步路径瞬时 Dio 正常与异常均显式关闭', () {
    late Directory articleDir;

    setUp(() async {
      articleDir = await Directory.systemTemp.createTemp('cloud_bm_dio_test_');
      NotionBookmarkBackend.clearSchemaCache();
    });

    tearDown(() async {
      NotionBookmarkBackend.clearSchemaCache();
      if (await articleDir.exists()) {
        try {
          await articleDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    Future<ProviderContainer> createCloudContainer({
      required _RecordingHttpAdapter adapter,
      required WebDavConfig webDavConfig,
      required NotionConfig notionConfig,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dao = _InMemoryCloudBookmarkMirrorDao();
      return ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUsernameProvider.overrideWith((ref) async => 'alice'),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          webDavConfigProvider.overrideWith(
            () => _StubWebDavConfigNotifier(webDavConfig),
          ),
          notionConfigProvider.overrideWith(
            (ref) => _StubNotionConfigNotifier(prefs, notionConfig),
          ),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
    }

    const webDavCfg = WebDavConfig(
      serverUrl: 'https://dav.example.com/dav',
      username: 'alice',
      password: 'secret',
      remotePath: '/FluxDO',
      syncArticles: false,
    );
    const notionCfg = NotionConfig(
      integrationToken: 'secret_token',
      databaseId: 'db_123456',
    );

    CloudBookmarkItem makeBookmark() {
      final now = DateTime.utc(2026, 1, 1);
      return CloudBookmarkItem(
        remoteId: '100:0',
        topicId: 100,
        title: 'Test Bookmark',
        url: 'https://linux.do/t/topic/100',
        bookmarkedAt: now,
        updatedAt: now,
      );
    }

    test('syncWithWebDav 正常完成与抛异常均关闭瞬时 Dio', () async {
      final okAdapter = _RecordingHttpAdapter((options) async {
        if (options.method == 'MKCOL') {
          return ResponseBody.fromString('', 201);
        }
        if (options.method == 'GET') {
          return ResponseBody.fromString('', 404);
        }
        if (options.method == 'PUT') {
          return ResponseBody.fromString('', 201);
        }
        return ResponseBody.fromString('', 200);
      });
      final okContainer = await createCloudContainer(
        adapter: okAdapter,
        webDavConfig: webDavCfg,
        notionConfig: notionCfg,
      );
      addTearDown(okContainer.dispose);

      await okContainer.read(cloudBookmarksProvider.notifier).syncWithWebDav();
      expect(okAdapter.closeCalls, 1);

      final errAdapter = _RecordingHttpAdapter(
        (_) async => ResponseBody.fromString('Unauthorized', 401),
      );
      final errContainer = await createCloudContainer(
        adapter: errAdapter,
        webDavConfig: webDavCfg,
        notionConfig: notionCfg,
      );
      addTearDown(errContainer.dispose);

      await expectLater(
        errContainer.read(cloudBookmarksProvider.notifier).syncWithWebDav(),
        throwsA(isA<WebDavException>()),
      );
      expect(errAdapter.closeCalls, 1);
    });

    test('syncToNotionSingle 正常完成与抛异常均关闭瞬时 Dio', () async {
      final dbProps = <String, dynamic>{
        for (final entry in NotionClient.bookmarkDatabaseProperties.entries)
          entry.key: {'type': entry.value.keys.first},
      };
      final okAdapter = _RecordingHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.method == 'GET' && path.endsWith('/databases/db_123456')) {
          return _jsonResponse({'id': 'db_123456', 'properties': dbProps});
        }
        if (options.method == 'POST' && path.endsWith('/query')) {
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'POST' && path.endsWith('/pages')) {
          return _jsonResponse({
            'id': 'page-1',
            'url': 'https://www.notion.so/page1',
            'properties': const <String, dynamic>{},
          });
        }
        return _jsonResponse(const {});
      });
      final okContainer = await createCloudContainer(
        adapter: okAdapter,
        webDavConfig: webDavCfg,
        notionConfig: notionCfg,
      );
      addTearDown(okContainer.dispose);

      final result = await okContainer
          .read(cloudBookmarksProvider.notifier)
          .syncToNotionSingle(item: makeBookmark());
      expect(result.effectiveNotionPageId, 'page-1');
      expect(okAdapter.closeCalls, 1);

      NotionBookmarkBackend.clearSchemaCache();
      final errAdapter = _RecordingHttpAdapter(
        (_) async =>
            _jsonResponse({'message': 'Invalid token'}, statusCode: 401),
      );
      final errContainer = await createCloudContainer(
        adapter: errAdapter,
        webDavConfig: webDavCfg,
        notionConfig: notionCfg,
      );
      addTearDown(errContainer.dispose);

      await expectLater(
        errContainer
            .read(cloudBookmarksProvider.notifier)
            .syncToNotionSingle(item: makeBookmark()),
        throwsA(isA<NotionApiException>()),
      );
      expect(errAdapter.closeCalls, 1);
    });

    test('syncAllWithNotion 正常完成与抛异常均关闭瞬时 Dio', () async {
      final okAdapter = _RecordingHttpAdapter((options) async {
        if (options.method == 'POST' && options.uri.path.endsWith('/query')) {
          return _jsonResponse({'results': const [], 'has_more': false});
        }
        return _jsonResponse(const {});
      });
      final okContainer = await createCloudContainer(
        adapter: okAdapter,
        webDavConfig: webDavCfg,
        notionConfig: notionCfg,
      );
      addTearDown(okContainer.dispose);

      final report = await okContainer
          .read(cloudBookmarksProvider.notifier)
          .syncAllWithNotion();
      expect(report.pulled, 0);
      expect(report.pushed, 0);
      expect(okAdapter.closeCalls, 1);

      final errAdapter = _RecordingHttpAdapter(
        (_) async =>
            _jsonResponse({'message': 'Unauthorized'}, statusCode: 401),
      );
      final errContainer = await createCloudContainer(
        adapter: errAdapter,
        webDavConfig: webDavCfg,
        notionConfig: notionCfg,
      );
      addTearDown(errContainer.dispose);

      await expectLater(
        errContainer.read(cloudBookmarksProvider.notifier).syncAllWithNotion(),
        throwsA(isA<NotionApiException>()),
      );
      expect(errAdapter.closeCalls, 1);
    });
  });

  group('L-P1-14: 云书签同步在途切号不跨账号写库且不覆写新账号界面', () {
    late Directory hiveDir;
    late Directory articleDir;

    setUp(() async {
      hiveDir = await Directory.systemTemp.createTemp('cloud_bm_switch_hive_');
      articleDir = await Directory.systemTemp.createTemp(
        'cloud_bm_switch_art_',
      );
      NotionBookmarkBackend.clearSchemaCache();
      await AppDatabase.debugReset();
      Hive.init(hiveDir.path);
      AppDatabase.debugMarkInitialized();
    });

    tearDown(() async {
      NotionBookmarkBackend.clearSchemaCache();
      await AppDatabase.closeAccountBoxes();
      await AppDatabase.debugReset();
      await Hive.close();
      for (final dir in [hiveDir, articleDir]) {
        if (await dir.exists()) {
          try {
            await dir.delete(recursive: true);
          } catch (_) {}
        }
      }
    });

    const webDavCfg = WebDavConfig(
      serverUrl: 'https://dav.example.com/dav',
      username: 'alice',
      password: 'secret',
      remotePath: '/FluxDO',
      syncArticles: false,
    );
    const notionCfg = NotionConfig(
      integrationToken: 'secret_token',
      databaseId: 'db_123456',
    );

    CloudBookmarkItem makeBookmark(int topicId, String title) {
      final now = DateTime.utc(2026, 2, 10, 0, topicId % 60);
      return CloudBookmarkItem(
        remoteId: '$topicId:0',
        topicId: topicId,
        title: title,
        url: 'https://linux.do/t/topic/$topicId',
        bookmarkedAt: now,
        updatedAt: now,
      );
    }

    test('挂起 A 的 Notion 单条同步期间切到 B 并完成 B 加载后，放行 A 不污染 B 的 Hive 库与界面列表', () async {
      final dao = CloudBookmarkMirrorDao();
      final aliceItem = makeBookmark(101, 'Alice 书签');
      final bobItem = makeBookmark(202, 'Bob 书签');
      await dao.upsertOne('alice', CloudBookmarkBackendType.local, aliceItem);
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      final dbProps = <String, dynamic>{
        for (final entry in NotionClient.bookmarkDatabaseProperties.entries)
          entry.key: {'type': entry.value.keys.first},
      };
      final notionRequestStarted = Completer<void>();
      final notionResponseGate = Completer<void>();
      final adapter = _RecordingHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.method == 'GET' && path.endsWith('/databases/db_123456')) {
          return _jsonResponse({'id': 'db_123456', 'properties': dbProps});
        }
        if (options.method == 'POST' && path.endsWith('/query')) {
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'POST' && path.endsWith('/pages')) {
          if (!notionRequestStarted.isCompleted) {
            notionRequestStarted.complete();
          }
          await notionResponseGate.future;
          return _jsonResponse({
            'id': 'notion-page-alice',
            'url': 'https://www.notion.so/alice101',
            'properties': const <String, dynamic>{},
          });
        }
        return _jsonResponse(const {});
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          webDavConfigProvider.overrideWith(
            () => _StubWebDavConfigNotifier(webDavCfg),
          ),
          notionConfigProvider.overrideWith(
            (ref) => _StubNotionConfigNotifier(prefs, notionCfg),
          ),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);
      await _waitUntil(
        () => container.read(cloudBookmarksProvider).items.any(
          (i) => i.topicId == 101,
        ),
      );

      // 发起账号 A 的 Notion 单条同步，并等待远端请求挂起
      final syncFuture = container
          .read(cloudBookmarksProvider.notifier)
          .syncToNotionSingle(item: aliceItem);
      await notionRequestStarted.future;

      // 切换到账号 B 并关闭 A 的旧账号箱，等待 B 的本地书签加载完成
      AuthSession().advance();
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(() {
        final ids = container
            .read(cloudBookmarksProvider)
            .items
            .map((i) => i.topicId)
            .toList();
        return ids.length == 1 && ids.first == 202;
      });

      // 放行账号 A 的 Notion 响应
      notionResponseGate.complete();
      final syncedAlice = await syncFuture;
      expect(syncedAlice.effectiveNotionPageId, 'notion-page-alice');
      expect(adapter.closeCalls, 1);

      // 1. 界面仍严格展示 B 的书签，绝未被 A 污染
      expect(
        container.read(cloudBookmarksProvider).items.map((i) => i.topicId),
        [202],
      );
      // 2. B 的真实 Hive 本地库仍只有 B 自己的书签
      final bobStored = await dao.readAll('bob');
      expect(bobStored.map((i) => i.topicId), [202]);
      // 3. 回写 A 后顺手关闭了旧账号 A 的箱子（不滞留泄漏）
      expect(
        AppDatabase.debugOpenBoxNames,
        isNot(contains('cloud_bookmark_mirror_local_alice')),
      );
      // 4. A 的结果已正确写回 A 自己的库
      final aliceStored = await dao.readAll('alice');
      expect(aliceStored.map((i) => i.topicId), [101]);
      expect(aliceStored.single.effectiveNotionPageId, 'notion-page-alice');
    });

    test('挂起 A 的 WebDAV 同步期间切到 B 并完成 B 加载后，放行 A 不覆写 B 的 Hive 库与界面列表', () async {
      final dao = CloudBookmarkMirrorDao();
      final aliceItem = makeBookmark(101, 'Alice 本地书签');
      final aliceRemoteOnly = makeBookmark(103, 'Alice 远端书签');
      final bobItem = makeBookmark(202, 'Bob 书签');
      await dao.upsertOne('alice', CloudBookmarkBackendType.local, aliceItem);
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      final webDavRequestStarted = Completer<void>();
      final webDavResponseGate = Completer<void>();
      final remoteJson = jsonEncode({
        'version': 1,
        'items': [aliceItem.toCacheJson(), aliceRemoteOnly.toCacheJson()],
      });
      final adapter = _RecordingHttpAdapter((options) async {
        if (options.method == 'MKCOL') {
          return ResponseBody.fromString('', 201);
        }
        if (options.method == 'GET') {
          if (!webDavRequestStarted.isCompleted) {
            webDavRequestStarted.complete();
          }
          await webDavResponseGate.future;
          return ResponseBody.fromString(
            remoteJson,
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (options.method == 'PUT') {
          return ResponseBody.fromString('', 201);
        }
        return ResponseBody.fromString('', 200);
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          webDavConfigProvider.overrideWith(
            () => _StubWebDavConfigNotifier(webDavCfg),
          ),
          notionConfigProvider.overrideWith(
            (ref) => _StubNotionConfigNotifier(prefs, notionCfg),
          ),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(sub.close);
      await _waitUntil(
        () => container.read(cloudBookmarksProvider).items.any(
          (i) => i.topicId == 101,
        ),
      );

      // 发起账号 A 的 WebDAV 批量同步并挂起在远端 GET 响应
      final syncFuture = container
          .read(cloudBookmarksProvider.notifier)
          .syncWithWebDav();
      await webDavRequestStarted.future;
      expect(container.read(cloudBookmarksProvider).isSyncing, isTrue);

      // 切到账号 B（同时验证仅靠 provider 自身代际切换也能阻断跨账号覆写）
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(() {
        final s = container.read(cloudBookmarksProvider);
        return !s.isSyncing &&
            s.items.length == 1 &&
            s.items.first.topicId == 202;
      });

      // 放行账号 A 的 WebDAV 响应
      webDavResponseGate.complete();
      await syncFuture;
      expect(adapter.closeCalls, 1);

      // 1. 界面列表与同步状态仍严格属于 B，绝未被 A 的 [101, 103] 覆写
      final currentState = container.read(cloudBookmarksProvider);
      expect(currentState.items.map((i) => i.topicId), [202]);
      expect(currentState.isSyncing, isFalse);
      expect(currentState.lastError, isNull);
      // 2. B 的 Hive 本地库仍只有 B 的书签
      final bobStored = await dao.readAll('bob');
      expect(bobStored.map((i) => i.topicId), [202]);
      // 3. 旧账号 A 的箱子已关闭不滞留
      expect(
        AppDatabase.debugOpenBoxNames,
        isNot(contains('cloud_bookmark_mirror_local_alice')),
      );
      // 4. A 的合并结果只落盘在 A 自己的库中
      final aliceStored = await dao.readAll('alice');
      expect(aliceStored.map((i) => i.topicId).toSet(), {101, 103});
    });

    test('入口级：挂起 getTopicDetail 期间切到已配置 Notion 的 B，放行后中止且零 Notion 请求、B 书签与导出历史零污染', () async {
      final dao = CloudBookmarkMirrorDao();
      final historyDao = ExportHistoryDao();
      final aliceItem = makeBookmark(301, 'Alice 推送条目');
      final bobItem = makeBookmark(202, 'Bob 本地条目');
      await dao.upsertOne('alice', CloudBookmarkBackendType.local, aliceItem);
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notionRepo = NotionConfigRepository(prefs);
      await notionRepo.write(
        'alice',
        const NotionConfig(
          integrationToken: 'token_alice',
          databaseId: 'db_alice',
          autoSyncOnBookmark: true,
          syncContentOnBookmark: false,
        ),
      );
      await notionRepo.write(
        'bob',
        const NotionConfig(
          integrationToken: 'token_bob',
          databaseId: 'db_bob',
          autoSyncOnBookmark: true,
          syncContentOnBookmark: false,
        ),
      );

      final recordedNotionRequests = <RequestOptions>[];
      final adapter = _RecordingHttpAdapter((options) async {
        recordedNotionRequests.add(options);
        return _jsonResponse(const {});
      });

      final detailStarted = <int, Completer<void>>{
        301: Completer<void>(),
        302: Completer<void>(),
      };
      final detailGates = <int, Completer<TopicDetail>>{
        301: Completer<TopicDetail>(),
        302: Completer<TopicDetail>(),
      };
      final service = _FakeDiscourseService()
        ..onGetTopicDetail = (topicId) {
          final started = detailStarted[topicId];
          if (started != null && !started.isCompleted) started.complete();
          return detailGates[topicId]!.future;
        };

      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          exportHistoryDaoProvider.overrideWithValue(historyDao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          categoryMapProvider.overrideWith((ref) => const AsyncData({})),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final bmSub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(bmSub.close);
      final histSub = container.listen(
        exportHistoryProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(histSub.close);
      final cfgSub = container.listen(
        notionConfigProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(cfgSub.close);

      await _waitUntil(
        () =>
            container.read(cloudBookmarksProvider).items.any(
              (i) => i.topicId == 301,
            ) &&
            container.read(notionConfigProvider).integrationToken ==
                'token_alice',
      );

      // 同时触发两个详情加载入口：收藏视图点击推送 + 论坛书签自动同步
      final viewPushFuture = pushBookmarkItemToNotion(
        container: container,
        item: aliceItem,
      );
      final autoSyncFuture = NotionBookmarkAutoSync.runTopicForContainer(
        container: container,
        topicId: 302,
      );

      await detailStarted[301]!.future;
      await detailStarted[302]!.future;

      // 详情挂起期间切到已配置 Notion 的账号 B
      AuthSession().advance();
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(() {
        final ids = container
            .read(cloudBookmarksProvider)
            .items
            .map((i) => i.topicId)
            .toList();
        return ids.length == 1 &&
            ids.first == 202 &&
            container.read(notionConfigProvider).integrationToken ==
                'token_bob';
      });

      // 放行两路详情响应
      detailGates[301]!.complete(_makeTopicDetail(301, withFirstPost: true));
      detailGates[302]!.complete(_makeTopicDetail(302, withFirstPost: true));

      final stillActive = await viewPushFuture;
      await autoSyncFuture;

      expect(stillActive, isFalse);
      // 1. 绝未用 B（或 A）发出任何 Notion HTTP 请求
      expect(recordedNotionRequests, isEmpty);
      // 2. B 的界面书签与 Hive 书签库均只含 B 自己的 202
      expect(
        container.read(cloudBookmarksProvider).items.map((i) => i.topicId),
        [202],
      );
      expect((await dao.readAll('bob')).map((i) => i.topicId), [202]);
      // 3. B 的导出历史界面与 Hive 库均无 A 数据
      expect(container.read(exportHistoryProvider), isEmpty);
      expect(await historyDao.readAll('bob'), isEmpty);
    });

    test('入口级：挂起 Notion 响应期间切到已配置 Notion 的 B，放行后 B 书签、导出历史与 Notion 请求均无 A 数据', () async {
      final dao = CloudBookmarkMirrorDao();
      final historyDao = ExportHistoryDao();
      final bobItem = makeBookmark(202, 'Bob 本地条目');
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notionRepo = NotionConfigRepository(prefs);
      await notionRepo.write(
        'alice',
        const NotionConfig(
          integrationToken: 'token_alice',
          databaseId: 'db_alice',
          autoSyncOnBookmark: true,
          syncContentOnBookmark: false,
        ),
      );
      await notionRepo.write(
        'bob',
        const NotionConfig(
          integrationToken: 'token_bob',
          databaseId: 'db_bob',
          autoSyncOnBookmark: true,
          syncContentOnBookmark: false,
        ),
      );

      final dbProps = <String, dynamic>{
        for (final entry in NotionClient.bookmarkDatabaseProperties.entries)
          entry.key: {'type': entry.value.keys.first},
      };
      final recordedAuthHeaders = <String>[];
      final recordedPaths = <String>[];
      final pageRequestsStarted = <Completer<void>>[
        Completer<void>(),
        Completer<void>(),
      ];
      final pageResponseGate = Completer<void>();
      var pageCreateCount = 0;

      final adapter = _RecordingHttpAdapter((options) async {
        recordedAuthHeaders.add('${options.headers['Authorization'] ?? ''}');
        final path = options.uri.path;
        recordedPaths.add('${options.method} $path');
        if (options.method == 'GET' && path.endsWith('/databases/db_alice')) {
          return _jsonResponse({'id': 'db_alice', 'properties': dbProps});
        }
        if (options.method == 'POST' && path.endsWith('/query')) {
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'POST' && path.endsWith('/pages')) {
          final index = pageCreateCount++;
          if (index < pageRequestsStarted.length &&
              !pageRequestsStarted[index].isCompleted) {
            pageRequestsStarted[index].complete();
          }
          await pageResponseGate.future;
          return _jsonResponse({
            'id': 'page-alice-$index',
            'url': 'https://www.notion.so/alice-page-$index',
            'properties': const <String, dynamic>{},
          });
        }
        if (options.method == 'PATCH' && path.contains('/blocks/')) {
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'PATCH' && path.contains('/pages/')) {
          final pageId = path.split('/').last;
          return _jsonResponse({
            'id': pageId,
            'url': 'https://www.notion.so/$pageId',
            'properties': const <String, dynamic>{},
          });
        }
        return _jsonResponse(const {});
      });

      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(_FakeDiscourseService()),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          exportHistoryDaoProvider.overrideWithValue(historyDao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          categoryMapProvider.overrideWith((ref) => const AsyncData({})),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final bmSub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(bmSub.close);
      final histSub = container.listen(
        exportHistoryProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(histSub.close);
      final cfgSub = container.listen(
        notionConfigProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(cfgSub.close);

      await _waitUntil(
        () =>
            container.read(notionConfigProvider).integrationToken ==
            'token_alice',
      );

      // 同时发起两条写入 exportHistoryProvider 的入口：
      // 1. 分享导出到 Notion（export_sheet.dart）
      // 2. 论坛书签自动同步到 Notion（notion_bookmark_auto_sync.dart）
      final shareExportFuture = exportTopicToNotionForContainer(
        container: container,
        detail: _makeTopicDetail(401, withFirstPost: true),
        includeAllPosts: false,
        postCount: 1,
        syncContent: false,
      );
      final autoSyncFuture = NotionBookmarkAutoSync.runTopicForContainer(
        container: container,
        topicId: 402,
        detail: _makeTopicDetail(402, withFirstPost: true),
      );

      await pageRequestsStarted[0].future;
      await pageRequestsStarted[1].future;

      // Notion 响应挂起期间切到已配置 Notion 的账号 B
      AuthSession().advance();
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(() {
        final ids = container
            .read(cloudBookmarksProvider)
            .items
            .map((i) => i.topicId)
            .toList();
        return ids.length == 1 &&
            ids.first == 202 &&
            container.read(notionConfigProvider).integrationToken ==
                'token_bob';
      });

      // 放行 A 的 Notion 响应
      pageResponseGate.complete();
      final exportOutcome = await shareExportFuture;
      await autoSyncFuture;

      expect(exportOutcome, ExportToNotionOutcome.aborted);
      // 1. 全部 Notion 请求均使用 A 的 token / db，绝无 B 的 token 或 db_bob
      expect(recordedAuthHeaders, isNotEmpty);
      expect(
        recordedAuthHeaders.every((h) => h == 'Bearer token_alice'),
        isTrue,
      );
      expect(recordedPaths.any((p) => p.contains('db_bob')), isFalse);
      // 2. B 的界面书签与 Hive 书签库均只含 B 自己的 202
      expect(
        container.read(cloudBookmarksProvider).items.map((i) => i.topicId),
        [202],
      );
      expect((await dao.readAll('bob')).map((i) => i.topicId), [202]);
      // 3. B 的导出历史界面与 Hive 导出历史库均为空，绝未被 A 的文档链接污染
      expect(container.read(exportHistoryProvider), isEmpty);
      expect(await historyDao.readAll('bob'), isEmpty);
      // 4. 切号后回写 A 的旧账号书签箱与导出历史箱均已顺手关闭不滞留
      expect(
        AppDatabase.debugOpenBoxNames,
        isNot(contains('cloud_bookmark_mirror_local_alice')),
      );
      expect(
        AppDatabase.debugOpenBoxNames,
        isNot(contains('export_history_alice')),
      );
      // 5. A 自己的书签与导出历史正确写回 A 自己的库
      expect(
        (await dao.readAll('alice')).map((i) => i.topicId).toSet(),
        {401, 402},
      );
      expect(
        (await historyDao.readAll('alice')).map((e) => e.sourceTopicId).toSet(),
        {401, 402},
      );
    });

    test('正文同步 syncContent 挂起 A 建页响应期间切到 B：放行后 getPosts 与 getPostRaw 为 0 且不向 A 写正文块', () async {
      final dao = CloudBookmarkMirrorDao();
      final bobItem = makeBookmark(202, 'Bob 本地条目');
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notionRepo = NotionConfigRepository(prefs);
      await notionRepo.write(
        'alice',
        const NotionConfig(
          integrationToken: 'token_alice',
          databaseId: 'db_alice',
        ),
      );
      await notionRepo.write(
        'bob',
        const NotionConfig(
          integrationToken: 'token_bob',
          databaseId: 'db_bob',
        ),
      );

      final dbProps = <String, dynamic>{
        for (final entry in NotionClient.bookmarkDatabaseProperties.entries)
          entry.key: {'type': entry.value.keys.first},
      };
      final createPageStarted = Completer<void>();
      final createPageGate = Completer<void>();
      var blockPatchCalls = 0;
      var pageUpdateCalls = 0;

      final adapter = _RecordingHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.method == 'GET' && path.endsWith('/databases/db_alice')) {
          return _jsonResponse({'id': 'db_alice', 'properties': dbProps});
        }
        if (options.method == 'POST' && path.endsWith('/query')) {
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'POST' && path.endsWith('/pages')) {
          if (!createPageStarted.isCompleted) createPageStarted.complete();
          await createPageGate.future;
          return _jsonResponse({
            'id': 'page-alice-501',
            'url': 'https://www.notion.so/alice501',
            'properties': const <String, dynamic>{},
          });
        }
        if (options.method == 'PATCH' && path.contains('/blocks/')) {
          blockPatchCalls++;
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'PATCH' && path.contains('/pages/')) {
          pageUpdateCalls++;
          return _jsonResponse({
            'id': 'page-alice-501',
            'url': 'https://www.notion.so/alice501',
            'properties': const <String, dynamic>{},
          });
        }
        return _jsonResponse(const {});
      });

      final service = _FakeDiscourseService();
      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final bmSub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(bmSub.close);
      final cfgSub = container.listen(
        notionConfigProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(cfgSub.close);
      await _waitUntil(
        () =>
            container.read(notionConfigProvider).integrationToken ==
            'token_alice',
      );

      // includeAllPosts: true 同时覆盖 fetchPostsForExport(getPosts) 与 renderMarkdown(getPostRaw)
      final syncFuture = container
          .read(cloudBookmarksProvider.notifier)
          .syncToNotionSingle(
            item: makeBookmark(501, 'Alice 正文同步'),
            detail: _makeTopicDetail(501, withFirstPost: true),
            syncContent: true,
            includeAllPosts: true,
          );
      await createPageStarted.future;

      // 建页挂起期间切到账号 B
      AuthSession().advance();
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(
        () =>
            container.read(cloudBookmarksProvider).items.length == 1 &&
            container.read(cloudBookmarksProvider).items.first.topicId == 202 &&
            container.read(notionConfigProvider).integrationToken ==
                'token_bob',
      );

      createPageGate.complete();
      await syncFuture;

      // 1. 绝未用 B 的论坛会话调用 getPosts 或 getPostRaw
      expect(service.getPostsCalls, 0);
      expect(service.getPostRawCalls, 0);
      // 2. 绝未向 A 的 Notion 写入任何正文块或正文同步时间戳
      expect(blockPatchCalls, 0);
      expect(pageUpdateCalls, 0);
      // 3. B 的书签库与界面列表零污染
      expect(
        container.read(cloudBookmarksProvider).items.map((i) => i.topicId),
        [202],
      );
      expect((await dao.readAll('bob')).map((i) => i.topicId), [202]);
    });

    test('正文同步 syncContent 在 getPostRaw 挂起期间切到 B：放行后仍中止且不向 A 写正文块', () async {
      final dao = CloudBookmarkMirrorDao();
      final bobItem = makeBookmark(202, 'Bob 本地条目');
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notionRepo = NotionConfigRepository(prefs);
      await notionRepo.write(
        'alice',
        const NotionConfig(
          integrationToken: 'token_alice',
          databaseId: 'db_alice',
        ),
      );
      await notionRepo.write(
        'bob',
        const NotionConfig(
          integrationToken: 'token_bob',
          databaseId: 'db_bob',
        ),
      );

      final dbProps = <String, dynamic>{
        for (final entry in NotionClient.bookmarkDatabaseProperties.entries)
          entry.key: {'type': entry.value.keys.first},
      };
      var blockPatchCalls = 0;
      var pageUpdateCalls = 0;
      final adapter = _RecordingHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.method == 'GET' && path.endsWith('/databases/db_alice')) {
          return _jsonResponse({'id': 'db_alice', 'properties': dbProps});
        }
        if (options.method == 'POST' && path.endsWith('/query')) {
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'POST' && path.endsWith('/pages')) {
          return _jsonResponse({
            'id': 'page-alice-502',
            'url': 'https://www.notion.so/alice502',
            'properties': const <String, dynamic>{},
          });
        }
        if (options.method == 'PATCH' && path.contains('/blocks/')) {
          blockPatchCalls++;
          return _jsonResponse({'results': const []});
        }
        if (options.method == 'PATCH' && path.contains('/pages/')) {
          pageUpdateCalls++;
          return _jsonResponse({
            'id': 'page-alice-502',
            'url': 'https://www.notion.so/alice502',
            'properties': const <String, dynamic>{},
          });
        }
        return _jsonResponse(const {});
      });

      final rawStarted = Completer<void>();
      final rawGate = Completer<String?>();
      final service = _FakeDiscourseService()
        ..onGetPostRaw = (_) {
          if (!rawStarted.isCompleted) rawStarted.complete();
          return rawGate.future;
        };

      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final bmSub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(bmSub.close);
      final cfgSub = container.listen(
        notionConfigProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(cfgSub.close);
      await _waitUntil(
        () =>
            container.read(notionConfigProvider).integrationToken ==
            'token_alice',
      );

      final syncFuture = container
          .read(cloudBookmarksProvider.notifier)
          .syncToNotionSingle(
            item: makeBookmark(502, 'Alice 首帖正文同步'),
            detail: _makeTopicDetail(502, withFirstPost: true),
            syncContent: true,
            includeAllPosts: false,
          );
      await rawStarted.future;

      // getPostRaw 挂起期间切到 B
      AuthSession().advance();
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(
        () =>
            container.read(cloudBookmarksProvider).items.length == 1 &&
            container.read(cloudBookmarksProvider).items.first.topicId == 202,
      );

      rawGate.complete('B 会话返回的正文，绝不可写入 A 的 Notion');
      await syncFuture;

      expect(service.getPostRawCalls, 1);
      expect(blockPatchCalls, 0);
      expect(pageUpdateCalls, 0);
      expect((await dao.readAll('bob')).map((i) => i.topicId), [202]);
    });

    test('论坛书签点击与自动同步交接：挂起书签请求期间切号后丢弃旧点击、零自动同步请求', () async {
      final dao = CloudBookmarkMirrorDao();
      final historyDao = ExportHistoryDao();
      final bobItem = makeBookmark(202, 'Bob 既有条目');
      await dao.upsertOne('bob', CloudBookmarkBackendType.local, bobItem);
      await AppDatabase.closeAccountBoxes();

      SharedPreferences.setMockInitialValues({
        'local_bookmark_auto_collect_official_v1': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final notionRepo = NotionConfigRepository(prefs);
      await notionRepo.write(
        'alice',
        const NotionConfig(
          integrationToken: 'token_alice',
          databaseId: 'db_alice',
          autoSyncOnBookmark: true,
          syncContentOnBookmark: true,
        ),
      );
      await notionRepo.write(
        'bob',
        const NotionConfig(
          integrationToken: 'token_bob',
          databaseId: 'db_bob',
          autoSyncOnBookmark: true,
          syncContentOnBookmark: true,
        ),
      );

      final recordedNotionRequests = <RequestOptions>[];
      final adapter = _RecordingHttpAdapter((options) async {
        recordedNotionRequests.add(options);
        return _jsonResponse(const {});
      });

      final bookmarkStarted = Completer<void>();
      final bookmarkGate = Completer<int>();
      var detailFetchCalls = 0;
      final service = _FakeDiscourseService()
        ..onBookmarkPost = (_) {
          if (!bookmarkStarted.isCompleted) bookmarkStarted.complete();
          return bookmarkGate.future;
        }
        ..onGetTopicDetail = (topicId) async {
          detailFetchCalls++;
          return _makeTopicDetail(topicId, withFirstPost: true);
        };

      final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(() => userNotifier),
          cloudBookmarkMirrorDaoProvider.overrideWithValue(dao),
          exportHistoryDaoProvider.overrideWithValue(historyDao),
          bookmarkArticleStoreProvider.overrideWithValue(
            BookmarkArticleStore(rootDirProvider: () async => articleDir),
          ),
          categoryMapProvider.overrideWith((ref) => const AsyncData({})),
          cloudBookmarkSyncDioFactoryProvider.overrideWithValue(
            (options) => Dio(options)..httpClientAdapter = adapter,
          ),
        ],
      );
      addTearDown(container.dispose);

      final bmSub = container.listen(
        cloudBookmarksProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(bmSub.close);
      final histSub = container.listen(
        exportHistoryProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(histSub.close);
      final cfgSub = container.listen(
        notionConfigProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(cfgSub.close);

      await _waitUntil(
        () =>
            container.read(notionConfigProvider).integrationToken ==
            'token_alice',
      );

      // 1. 在发起论坛书签请求（首个 await）之前捕获原账号 A 的上下文
      final capturedContext =
          NotionBookmarkAutoSync.captureAccountContextForContainer(container);
      expect(
        NotionBookmarkAutoSync.isAccountContextValidForContainer(
          container,
          capturedContext,
        ),
        isTrue,
      );

      // 2. 发起论坛书签请求并挂起
      final bookmarkFuture = service.bookmarkPost(60101);
      await bookmarkStarted.future;

      // 3. 挂起期间切到已开启自动同步与 Notion 的账号 B
      AuthSession().advance();
      userNotifier.emit(_makeUser(2, 'bob'));
      await AppDatabase.closeAccountBoxes(keepAccountId: 'bob');
      await _waitUntil(
        () =>
            container.read(cloudBookmarksProvider).items.length == 1 &&
            container.read(cloudBookmarksProvider).items.first.topicId == 202 &&
            container.read(notionConfigProvider).integrationToken ==
                'token_bob',
      );

      // 4. 放行旧论坛书签请求
      bookmarkGate.complete(9901);
      expect(await bookmarkFuture, 9901);

      // 交接点校验必须立刻判定为失效
      expect(
        NotionBookmarkAutoSync.isAccountContextValidForContainer(
          container,
          capturedContext,
        ),
        isFalse,
      );

      // 即使直接将旧上下文交接给自动同步入口（话题级与帖子级），也必须立刻丢弃
      final detail601 = _makeTopicDetail(601, withFirstPost: true);
      await NotionBookmarkAutoSync.runTopicForContainer(
        container: container,
        topicId: 601,
        detail: detail601,
        accountContext: capturedContext,
      );
      await NotionBookmarkAutoSync.runPostForContainer(
        container: container,
        topicId: 602,
        postId: 60201,
        accountContext: capturedContext,
      );

      // 零详情请求、零 Notion 请求、B 与 A 均未写入新书签或导出历史
      expect(detailFetchCalls, 0);
      expect(recordedNotionRequests, isEmpty);
      expect(
        container.read(cloudBookmarksProvider).items.map((i) => i.topicId),
        [202],
      );
      expect((await dao.readAll('bob')).map((i) => i.topicId), [202]);
      expect(await dao.readAll('alice'), isEmpty);
      expect(container.read(exportHistoryProvider), isEmpty);
      expect(await historyDao.readAll('bob'), isEmpty);
      expect(await historyDao.readAll('alice'), isEmpty);
    });

    test(
      'Notion 正文块 PATCH 挂起期切号：放行后中止后续正文批次 PATCH 且零页面属性 PATCH',
      () async {
        final firstBlockPatchStarted = Completer<void>();
        final firstBlockPatchGate = Completer<void>();
        var blockPatchCalls = 0;
        var pageUpdateCalls = 0;

        final adapter = _RecordingHttpAdapter((options) async {
          final path = options.uri.path;
          final method = options.method.toUpperCase();
          if (method == 'GET' && path.contains('/databases/')) {
            return _jsonResponse({
              'id': 'db_alice',
              'properties': {
                'Name': {'type': 'title'},
                'Topic ID': {'type': 'number'},
                'Post ID': {'type': 'number'},
                'Content Synced At': {'type': 'date'},
                'Synced': {'type': 'date'},
              },
            });
          }
          if (method == 'POST' && path.endsWith('/query')) {
            return _jsonResponse({'results': const <dynamic>[]});
          }
          if (method == 'POST' && path.endsWith('/pages')) {
            return _jsonResponse({
              'id': 'page_alice_702',
              'url': 'https://www.notion.so/alice702',
              'properties': const <String, dynamic>{},
            });
          }
          if (method == 'PATCH' &&
              path.contains('/blocks/') &&
              path.endsWith('/children')) {
            blockPatchCalls++;
            if (blockPatchCalls == 1) {
              if (!firstBlockPatchStarted.isCompleted) {
                firstBlockPatchStarted.complete();
              }
              await firstBlockPatchGate.future;
            }
            return _jsonResponse({'results': const <dynamic>[]});
          }
          if (method == 'PATCH' && path.contains('/pages/')) {
            pageUpdateCalls++;
            return _jsonResponse({
              'id': 'page_alice_702',
              'url': 'https://www.notion.so/alice702',
              'properties': const <String, dynamic>{},
            });
          }
          return _jsonResponse(const {});
        });

        // 构造 >100 段落（触发 Notion 100 块/批的 2 批 appendBlockChildren）
        final longMarkdown = List<String>.generate(
          110,
          (i) => '第 ${i + 1} 段正文内容',
        ).join('\n\n');
        final service = _FakeDiscourseService();
        service.onGetPostRaw = (_) async => longMarkdown;

        final dio = Dio(BaseOptions(baseUrl: 'https://api.notion.com/v1/'))
          ..httpClientAdapter = adapter;
        addTearDown(() => dio.close(force: true));
        final client = NotionClient('token_alice', dio: dio);
        final backend = NotionBookmarkBackend(
          config: const NotionConfig(
            integrationToken: 'token_alice',
            databaseId: 'db_alice',
          ),
          client: client,
        );

        var accountValid = true;
        final syncFuture = backend.syncContent(
          item: makeBookmark(702, 'Alice 长正文'),
          detail: _makeTopicDetail(702, withFirstPost: true),
          includeAllPosts: false,
          isAccountStillValid: () => accountValid,
          discourseService: service,
        );

        await firstBlockPatchStarted.future;
        // 首个正文块 PATCH 挂起期间切号令原代际失效
        accountValid = false;
        firstBlockPatchGate.complete();

        final result = await syncFuture;
        expect(result.notionPageId, 'page_alice_702');
        expect(result.contentSyncedAt, isNull);
        // 仅发出已起飞的第 1 批正文块 PATCH，绝不发第 2 批正文块 PATCH，也不发页面属性 PATCH
        expect(blockPatchCalls, 1);
        expect(pageUpdateCalls, 0);
      },
    );

    test(
      'ExportUtils.renderMarkdown 首帖进度回调使原代际失效时绝不发起 getPostRaw',
      () async {
        final service = _FakeDiscourseService();
        final detail = _makeTopicDetail(703, withFirstPost: true);
        final posts = detail.postStream.posts;
        var accountValid = true;

        await expectLater(
          ExportUtils.renderMarkdown(
            detail: detail,
            posts: posts,
            isAccountStillValid: () => accountValid,
            discourseService: service,
            onProgress: (current, total) {
              // 首帖进度回调同步切号令原代际失效
              accountValid = false;
            },
          ),
          throwsA(isA<ExportAccountSwitchedException>()),
        );

        expect(service.getPostRawCalls, 0);
      },
    );
  });

  group('L-P1-14: 楼层书签异常回滚跨账号隔离', () {
    testWidgets(
      '旧楼层书签请求抛出 DioException 且期间已切号：绝不回滚新账号 B 当前话题与楼层的书签状态',
      (tester) async {
        SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
        final prefs = await SharedPreferences.getInstance();
        await LocaleSettings.setLocale(AppLocale.zh);

        const topicId = 701;
        const postId = 70101;
        final params = TopicDetailParams(topicId);
        final alicePost = Post.fromJson({
          'id': postId,
          'username': 'author_x',
          'post_number': 1,
          'cooked': '<p>hello</p>',
          'created_at': '2026-02-10T00:00:00.000Z',
          'updated_at': '2026-02-10T00:00:00.000Z',
          'bookmarked': false,
        });
        final aliceDetail = TopicDetail.fromJson({
          'id': topicId,
          'title': 'Topic $topicId',
          'slug': 'topic-$topicId',
          'posts_count': 1,
          'bookmarked': false,
          'post_stream': {
            'posts': [
              {
                'id': postId,
                'username': 'author_x',
                'post_number': 1,
                'cooked': '<p>hello</p>',
                'created_at': '2026-02-10T00:00:00.000Z',
                'updated_at': '2026-02-10T00:00:00.000Z',
                'bookmarked': false,
              },
            ],
            'stream': [postId],
          },
          'category_id': 1,
          'details': const <String, dynamic>{},
        });
        final bobDetail = TopicDetail.fromJson({
          'id': topicId,
          'title': 'Topic $topicId',
          'slug': 'topic-$topicId',
          'posts_count': 1,
          'bookmarked': true,
          'post_stream': {
            'posts': [
              {
                'id': postId,
                'username': 'author_x',
                'post_number': 1,
                'cooked': '<p>hello</p>',
                'created_at': '2026-02-10T00:00:00.000Z',
                'updated_at': '2026-02-10T00:00:00.000Z',
                'bookmarked': true,
                'bookmark_id': 888,
              },
            ],
            'stream': [postId],
          },
          'category_id': 1,
          'details': const <String, dynamic>{},
        });

        var currentDetailResponse = aliceDetail;
        final bookmarkStarted = Completer<void>();
        final bookmarkGate = Completer<int>();
        final service = _FakeDiscourseService();
        service.onGetTopicDetail = (_) async => currentDetailResponse;
        service.onBookmarkPost = (id) {
          expect(id, postId);
          if (!bookmarkStarted.isCompleted) bookmarkStarted.complete();
          return bookmarkGate.future;
        };
        final userNotifier = _MutableCurrentUser(_makeUser(1, 'alice'));

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            discourseServiceProvider.overrideWithValue(service),
            currentUserProvider.overrideWith(() => userNotifier),
          ],
        );
        addTearDown(container.dispose);

        // 挂载话题详情 Provider 使 activeParamsFor(topicId) 生效
        final detailSub = container.listen(
          topicDetailProvider(params),
          (_, _) {},
          fireImmediately: true,
        );
        addTearDown(detailSub.close);
        await container.read(topicDetailProvider(params).future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: AppWindow(
                home: FluxScaffold(
                  body: PostFooterSection(
                    post: alicePost,
                    topicId: topicId,
                    topicHasAcceptedAnswer: false,
                    padding: EdgeInsets.zero,
                    onReply: null,
                    onEdit: null,
                    onShareAsImage: null,
                    onRefreshPost: null,
                    onJumpToPost: null,
                    onSolutionChanged: null,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. A 点击更多菜单 -> 添加书签，挂起 bookmarkPost 请求
        await tester.tap(
          find.descendant(
            of: find.byType(PostFooterSection),
            matching: findAppIcon(AppIcons.moreHoriz),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(findAppIcon(AppIcons.bookmark));
        await tester.pump();
        await bookmarkStarted.future;

        // 2. 挂起期间切到账号 B，并重载 B 当前已书签的话题与楼层状态
        AuthSession().advance();
        currentDetailResponse = bobDetail;
        userNotifier.emit(_makeUser(2, 'bob'));
        container.invalidate(topicDetailProvider(params));
        await tester.pump();
        await tester.pump();

        expect(
          container.read(topicDetailProvider(params)).value?.bookmarked,
          isTrue,
        );
        expect(
          container
              .read(topicDetailProvider(params))
              .value
              ?.postStream
              .posts
              .first
              .bookmarkId,
          888,
        );

        // 3. A 的旧书签请求抛出 DioException，放行并处理异常分支
        bookmarkGate.completeError(
          DioException(
            requestOptions: RequestOptions(path: '/bookmarks.json'),
            type: DioExceptionType.connectionTimeout,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 4. 断言 B 的话题与楼层书签状态完好保留，未被 A 的 prevTopicBookmarked=false 回滚
        final finalDetail = container.read(topicDetailProvider(params)).value;
        expect(finalDetail?.bookmarked, isTrue);
        expect(finalDetail?.postStream.posts.first.bookmarked, isTrue);
        expect(finalDetail?.postStream.posts.first.bookmarkId, 888);

        // 清理子树，避免遗留待调度动画/定时器
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
