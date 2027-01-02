import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/slang/strings.g.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/cloud_bookmark.dart';
import 'package:fluxdo/models/search_filter.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/navigation/nav_action_bus.dart';
import 'package:fluxdo/pages/bookmarks_page.dart';
import 'package:fluxdo/pages/bookmarks/bookmarks_models.dart';
import 'package:fluxdo/pages/topics_page.dart';
import 'package:fluxdo/providers/bookmark_name_suggestions_provider.dart';
import 'package:fluxdo/providers/bookmarks_reconciler.dart';
import 'package:fluxdo/providers/bookmarks_repository.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/cloud_bookmark_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/providers/user_content_search_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/webdav/webdav_config.dart';
import 'package:fluxdo/storage/bookmark_cache_dao.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/widgets/bookmark/bookmarks_list_content.dart';
import 'package:fluxdo/widgets/bookmark/bookmarks_workspace_tab_bar.dart';
import 'package:fluxdo/widgets/bookmark/cloud_bookmarks_view.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/common/emoji_text.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/search/user_content_search_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';
import '../../storage/bookmark_hive_test_support.dart';

class _LocalStore extends CloudBookmarkStoreNotifier {
  _LocalStore({this.count = 3});

  final int count;
  final opened = <String>[];

  @override
  CloudBookmarkStoreState build() => CloudBookmarkStoreState(
    items: [
      for (var id = 11; id < 11 + count; id++)
        CloudBookmarkItem(
          remoteId: 'local-$id',
          topicId: id,
          title: '收藏 $id',
          url: 'https://example.org/t/$id',
          author: id == 11 ? 'pyteng' : '',
          authorAvatarTemplate: id == 11 ? '/avatars/pyteng/{size}.png' : null,
          tags: id == 11 ? const ['Flutter'] : const [],
          siteTags: id == 11
              ? const ['flutter', 'Dart', ' Dart ', '']
              : const [],
          note: id == 13 ? '' : '指定备注',
          category: id == 12 ? '其他' : '技术',
          bookmarkedAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
    ],
  );

  @override
  Future<void> recordOpened(CloudBookmarkItem item) async {
    opened.add(item.storageKey);
  }
}

Topic _bookmarkTopic({
  required int topicId,
  required int bookmarkId,
  required String title,
  String? bookmarkName,
  String? bookmarkableType,
}) {
  return Topic(
    id: topicId,
    title: title,
    slug: 'topic-$topicId',
    postsCount: 1,
    replyCount: 0,
    views: 0,
    likeCount: 0,
    categoryId: '1',
    bookmarkId: bookmarkId,
    bookmarkName: bookmarkName,
    bookmarkableType: bookmarkableType,
  );
}

Future<ProviderContainer> _createContainer({
  int forumCount = 2,
  List<String>? suggestionRequests,
  _LocalStore? store,
}) async {
  SharedPreferences.setMockInitialValues({
    'pref_bookmarks_open_mode': 'tabbedWorkspace',
    'bookmark_last_full_sync_test_user': DateTime.now()
        .toUtc()
        .toIso8601String(),
  });
  final prefs = await SharedPreferences.getInstance();

  // 用临时目录 Hive box 做 BookmarksRepository 的存储——避免 testWidgets 触发
  // 真实 path_provider 调用。
  final storage = await BookmarkHiveTestSupport.create();
  addTearDown(storage.dispose);

  final repo = BookmarksRepository(
    BookmarkCacheDao(boxFactory: storage.openBox),
  );
  addTearDown(repo.dispose);

  // 预填充书签，用 _bookmarkTopic 的原始 JSON 作 payload。
  Map<String, dynamic> payloadOf(Topic topic, int bookmarkId) {
    return {
      'id': topic.id,
      'title': topic.title,
      'slug': topic.slug,
      'posts_count': topic.postsCount,
      'reply_count': topic.replyCount,
      'views': topic.views,
      'like_count': topic.likeCount,
      'category_id': int.parse(topic.categoryId),
      '_bookmark_id': bookmarkId,
      if (topic.bookmarkName != null) '_bookmark_name': topic.bookmarkName,
      if (topic.bookmarkableType != null)
        '_bookmarkable_type': topic.bookmarkableType,
      '_bookmark_updated_at': DateTime.utc(2026, 5, 1).toIso8601String(),
    };
  }

  final preset = [
    _bookmarkTopic(
      topicId: 1,
      bookmarkId: 101,
      title: 'Alpha',
      bookmarkName: 'image',
      bookmarkableType: 'Post',
    ),
    _bookmarkTopic(
      topicId: 2,
      bookmarkId: 102,
      title: 'Beta',
      bookmarkName: 'beta',
      bookmarkableType: 'Topic',
    ),
    for (var id = 3; id <= forumCount; id++)
      _bookmarkTopic(topicId: id, bookmarkId: 100 + id, title: '书签 $id'),
  ];
  await repo.upsertEntries('test_user', [
    for (final t in preset)
      BookmarkCacheEntry(
        bookmarkId: t.bookmarkId!,
        topicId: t.id,
        nameNormalized: t.bookmarkName,
        updatedAt: DateTime.utc(2026, 5, 1),
        cachedAt: DateTime.utc(2026, 5, 1),
        payload: payloadOf(t, t.bookmarkId!),
      ),
  ]);

  return ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      categoryMapProvider.overrideWith(
        (ref) => const AsyncValue.data(<int, Category>{}),
      ),
      bookmarksRepositoryProvider.overrideWithValue(repo),
      currentUsernameProvider.overrideWith((ref) async => 'test_user'),
      if (store != null)
        cloudBookmarksProvider.overrideWith(() => store)
      else
        cloudBookmarksProvider.overrideWithBuild(
          (_, _) => const CloudBookmarkStoreState(),
        ),
      webDavConfigProvider.overrideWithBuild((_, _) => const WebDavConfig()),
      bookmarkRawPageLoaderProvider.overrideWithValue(
        (_) async => BookmarkPageParseResult(
          topics: const [],
          entries: const [],
          moreUrl: null,
        ),
      ),
      // 旧 provider stub，保留兼容（已不被新代码使用）。
      // ignore: deprecated_member_use_from_same_package
      bookmarkNameSuggestionPageLoaderProvider.overrideWithValue((
        page,
        limit,
      ) async {
        suggestionRequests?.add('$page:$limit');
        return TopicListResponse(topics: const []);
      }),
    ],
  );
}

Future<ProviderContainer> _createContainerForWidgetTest(
  WidgetTester tester, {
  int forumCount = 2,
  List<String>? suggestionRequests,
  _LocalStore? store,
}) async {
  final container = (await tester.runAsync(
    () => _createContainer(
      forumCount: forumCount,
      suggestionRequests: suggestionRequests,
      store: store,
    ),
  ))!;
  ProviderSubscription<AsyncValue<List<Topic>>>? sub;
  // 初始化或断言失败也先卸载页面，让延迟清理在容器仍存活时完成。
  // 此回调后注册，先于 repository 和 Hive 存储的清理执行。
  addTearDown(() async {
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      await tester.pumpAndSettle();
    } finally {
      try {
        sub?.close();
      } finally {
        container.dispose();
      }
    }
  });
  await tester.runAsync(() async {
    sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    await container.read(bookmarksProvider.future);
    await container
        .read(bookmarkNameSuggestionsProvider.notifier)
        .ensureLoaded();
  });
  return container;
}

Future<void> _pumpPage(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder _findBookmarkInList(Topic topic) {
  // 自绘卡片没有标题 Text，使用与生产代码一致的书签身份。
  return find.descendant(
    of: find.byType(BookmarksListContent),
    matching: find.byKey(ValueKey(bookmarkTopicIdentity(topic))),
  );
}

final _alphaBookmark = _bookmarkTopic(
  topicId: 1,
  bookmarkId: 101,
  title: 'Alpha',
  bookmarkName: 'image',
  bookmarkableType: 'Post',
);

Finder _findWorkspaceTab(String title) {
  return find.descendant(
    of: find.byType(BookmarksWorkspaceTabBar),
    matching: find.text(title),
  );
}

// Widget 测试的不变量检查早于 addTearDown，必须在测试体退出前
// 卸载页面并处理 disposeDeferred 的事件队列任务。
void _testPage(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }
  });
}

void main() {
  for (final mode in BookmarksOpenMode.values) {
    _testPage('${mode.name} 中横滑和点按都能切换书签页签，并保留所选分类', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      tester.view.display.devicePixelRatio = 1;
      tester.view.display.size = tester.view.physicalSize;
      addTearDown(tester.view.display.reset);

      final container = await _createContainerForWidgetTest(tester);
      await container
          .read(preferencesProvider.notifier)
          .setBookmarksOpenMode(mode);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const _BookmarksPageTestApp(),
        ),
      );
      await _pumpPage(tester);

      final tabBar = tester.widget<FluxTabBar>(find.byType(FluxTabBar));
      final category = find.text('image (1)');
      final localEmpty = find.text('还没有本地收藏');
      final summary = find.byKey(const ValueKey('bookmark-summary-dropdown'));
      final bar = find.byType(FluxPageBar);
      final top = tester.getBottomLeft(bar).dy;
      final content = tester.widget<BookmarksListContent>(
        find.byType(BookmarksListContent),
      );
      expect(content.topInset, top);
      expect(tester.getTopLeft(summary).dy, greaterThanOrEqualTo(top));
      final position = content.scrollController.position;
      final search = container.read(
        userContentSearchProvider(SearchInType.bookmarks).notifier,
      );
      search.enterSearchMode();
      await _pumpPage(tester);
      final searchView = find.byType(UserContentSearchView);
      final filter = find.descendant(
        of: searchView,
        matching: find.byType(FluxButton),
      );
      expect(tester.getRect(filter).bottom, tester.getRect(searchView).bottom);
      expect(tester.getCenter(filter).dx, greaterThan(195));
      search.exitSearchMode();
      await _pumpPage(tester);
      expect(content.scrollController.position, same(position));
      expect(tester.getBottomLeft(bar).dy, top);
      await tester.tap(summary);
      await tester.pumpAndSettle();
      await tester.tap(category);
      await tester.pumpAndSettle();

      await tester.fling(
        _findBookmarkInList(_alphaBookmark),
        const Offset(-160, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(tabBar.controller!.index, 1);
      expect(localEmpty.hitTestable(), findsOneWidget);

      // 未滚动的空收藏页不继承论坛书签的模糊。
      await tester.drag(localEmpty, const Offset(0, -80));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: bar, matching: find.byType(BackdropFilter)),
        findsNothing,
      );

      await tester.fling(localEmpty, const Offset(160, 0), 1000);
      await tester.pumpAndSettle();
      expect(tabBar.controller!.index, 0);
      expect(category.hitTestable(), findsOneWidget);
      expect(_findBookmarkInList(_alphaBookmark).hitTestable(), findsOneWidget);

      await tester.tap(find.text('本地收藏'));
      await tester.pumpAndSettle();
      expect(localEmpty.hitTestable(), findsOneWidget);
      await tester.tap(find.text('论坛书签'));
      await tester.pumpAndSettle();
      expect(category.hitTestable(), findsOneWidget);
    });

    _testPage('${mode.name} 手机书签两页可滚入顶栏，回顶和切页同步模糊', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 760);
      tester.view.padding = const FakeViewPadding(top: 32);
      tester.view.viewPadding = tester.view.padding;
      addTearDown(tester.view.reset);
      tester.view.display.devicePixelRatio = 1;
      tester.view.display.size = tester.view.physicalSize;
      addTearDown(tester.view.display.reset);
      final container = await _createContainerForWidgetTest(
        tester,
        forumCount: 12,
        store: _LocalStore(count: 12),
      );
      await container
          .read(preferencesProvider.notifier)
          .setBookmarksOpenMode(mode);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const _BookmarksPageTestApp(),
        ),
      );
      await _pumpPage(tester);
      final bar = find.byType(FluxPageBar);
      final top = tester.getBottomLeft(bar).dy;
      FluxBarSurface surface() => tester.widget<FluxBarSurface>(
        find.descendant(of: bar, matching: find.byType(FluxBarSurface)),
      );
      final blur = find.descendant(
        of: bar,
        matching: find.byType(BackdropFilter),
      );
      final summary = find.byKey(const ValueKey('bookmark-summary-dropdown'));
      expect(surface().mode, FluxBarBackground.solid);
      expect(surface().scrolledUnder, isFalse);
      expect(tester.getTopLeft(summary).dy, greaterThanOrEqualTo(top));
      final forum = Scrollable.of(
        tester.element(_findBookmarkInList(_alphaBookmark)),
      );
      forum.position.jumpTo(32);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(summary).dy, lessThan(top));
      expect(surface().mode, FluxBarBackground.blur);
      expect(blur, findsOneWidget);

      await tester.tap(find.text('本地收藏'));
      await tester.pumpAndSettle();
      expect(surface().scrolledUnder, isFalse);
      expect(blur, findsNothing);
      final first = find.text('收藏 11');
      final local = Scrollable.of(tester.element(first));
      expect(tester.getTopLeft(first).dy, greaterThanOrEqualTo(top));
      local.position.jumpTo(90);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(first).dy, lessThan(top));
      expect(surface().mode, FluxBarBackground.blur);
      expect(blur, findsOneWidget);
      await tester.tap(findAppIconButton(AppIcons.magnifier));
      await tester.pumpAndSettle();
      expect(find.byType(FluxSearchBar), findsOneWidget);
      expect(surface().mode, FluxBarBackground.blur);
      local.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(surface().scrolledUnder, isFalse);
      local.position.jumpTo(90);
      await tester.pumpAndSettle();
      expect(surface().mode, FluxBarBackground.blur);
      await tester.enterText(find.byType(FluxSearchBar), '收藏 11');
      await tester.pumpAndSettle();
      expect(local.position.pixels, 0);
      expect(surface().scrolledUnder, isFalse);
      await tester.tap(findAppIconButton(AppIcons.close));
      await tester.pumpAndSettle();
      expect(surface().scrolledUnder, isFalse);

      await tester.tap(find.text('论坛书签'));
      await tester.pumpAndSettle();
      expect(surface().scrolledUnder, isTrue);
      expect(tester.getBottomLeft(bar).dy, top);
      if (mode == BookmarksOpenMode.tabbedWorkspace) {
        await tester.tap(_findBookmarkInList(_alphaBookmark));
        await _pumpPage(tester);
        await tester.tap(
          find.byKey(const ValueKey('bookmark-workspace-mobile-back')),
        );
        await _pumpPage(tester);
        expect(forum.position.pixels, 32);
        expect(surface().mode, FluxBarBackground.blur);
      }
    });
  }

  for (final desktop in [false, true]) {
    final device = desktop ? '桌面' : '手机';
    _testPage('$device本地收藏使用信息流卡片，保留分类、备注和菜单', (tester) async {
      PlatformUtils.debugDesktopOverride = desktop;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(desktop ? 1200 : 390, 844);
      addTearDown(tester.view.reset);
      final container = await _createContainerForWidgetTest(
        tester,
        store: _LocalStore(),
      );
      await container
          .read(preferencesProvider.notifier)
          .setBookmarksOpenMode(BookmarksOpenMode.tabbedWorkspace);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const _BookmarksPageTestApp(),
        ),
      );
      await _pumpPage(tester);
      await tester.tap(find.text('本地收藏'));
      await tester.pumpAndSettle();

      final list = find.byType(CloudBookmarksView);
      final lines = find.descendant(
        of: list,
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.foregroundPainter is TopicDividerPainter,
        ),
      );
      final title = find.text('收藏 11');
      expect(tester.getTopLeft(title).dx - tester.getTopLeft(list).dx, 24);
      if (desktop) {
        expect(tester.getSize(list).width, Breakpoints.maxContentWidth + 24);
        expect(tester.getCenter(list).dx, 600);
      }
      expect(lines, findsNothing);
      expect(
        find.descendant(of: list, matching: find.byType(FeedCardFrame)),
        findsNWidgets(3),
      );
      expect(find.text('指定备注'), findsNWidgets(2));
      expect(find.text('@pyteng'), findsOneWidget);
      final avatar = tester.widget<SmartAvatar>(
        find.descendant(of: list, matching: find.byType(SmartAvatar)),
      );
      expect(avatar.imageUrl, endsWith('/avatars/pyteng/72.png'));
      expect(avatar.fallbackText, 'pyteng');
      expect(find.text('Flutter'), findsOneWidget);
      expect(find.text('#Dart', findRichText: true), findsOneWidget);
      expect(find.textContaining('#flutter', findRichText: true), findsNothing);
      expect(find.text('技术'), findsWidgets);
      expect(
        find.descendant(
          of: list,
          matching: find.byType(FluxMenuButton<String>),
        ),
        findsNWidgets(3),
      );
    });
  }

  _testPage('手机本地收藏在搜索框内即时过滤，清除不退出，关闭恢复标签栏', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    final container = await _createContainerForWidgetTest(tester);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageTestApp(),
      ),
    );
    await _pumpPage(tester);
    await tester.tap(find.text('本地收藏'));
    await tester.pumpAndSettle();
    await tester.tap(findAppIconButton(AppIcons.magnifier));
    await tester.pumpAndSettle();
    final field = find.byType(FluxSearchBar);
    expect(field, findsOneWidget);
    expect(find.byType(UserContentSearchView), findsNothing);
    expect(find.byType(FluxTabBar), findsNothing);
    await tester.enterText(field, '本地');
    await tester.pumpAndSettle();
    expect(container.read(cloudBookmarkFilterProvider).query, '本地');
    await tester.tap(findAppIconButton(AppIcons.cancelCircle));
    await tester.pumpAndSettle();
    expect(container.read(cloudBookmarkFilterProvider).query, isEmpty);
    expect(tester.widget<FluxSearchBar>(field).focusNode!.hasFocus, isTrue);
    await tester.tap(findAppIconButton(AppIcons.close));
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(
      tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller!.index,
      1,
    );
  });

  for (final mode in BookmarksOpenMode.values) {
    _testPage('桌面 ${mode.name} 共用书签顶栏、本地空态居中、搜索只保留一组操作', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1414, 998);
      addTearDown(tester.view.reset);
      final container = await _createContainerForWidgetTest(tester);
      await container
          .read(preferencesProvider.notifier)
          .setBookmarksOpenMode(mode);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const _BookmarksPageTestApp(),
        ),
      );
      await _pumpPage(tester);
      final bar = find.byType(FluxPageBar);
      final tabs = find.byType(FluxTabBar);
      final forum = find.byType(BookmarksListContent);
      expect(find.byType(BookmarksWorkspaceTabBar), findsNothing);
      expect(find.descendant(of: bar, matching: tabs), findsOneWidget);
      expect(tester.getCenter(forum).dx, closeTo(707, 1));
      expect(tester.getSize(forum).width, Breakpoints.maxContentWidth + 24);
      await tester.tap(find.text('本地收藏'));
      await tester.pumpAndSettle();
      final empty = find.byType(FluxEmptyState);
      expect(
        tester.getCenter(empty).dy,
        closeTo((tester.getBottomLeft(bar).dy + 998) / 2, 1),
      );
      await tester.tap(findAppIconButton(AppIcons.magnifier));
      await tester.pumpAndSettle();
      expect(find.byType(BookmarksWorkspaceTabBar), findsNothing);
      expect(tabs, findsNothing);
      expect(findAppIconButton(AppIcons.back), findsOneWidget);
      expect(find.byType(FluxTextField), findsOneWidget);
      await tester.tap(findAppIconButton(AppIcons.back));
      await tester.pumpAndSettle();
      expect(tester.widget<FluxTabBar>(tabs).controller!.index, 1);
      tester.view.physicalSize = const Size(500, 440);
      await _pumpPage(tester);
      expect(tester.getSize(empty).width, lessThanOrEqualTo(500));
      expect(tester.takeException(), isNull);
    });
  }

  _testPage('工作区会复用同一话题标签并在关闭后回到书签页', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);

    final suggestionRequests = <String>[];
    final container = await _createContainerForWidgetTest(
      tester,
      suggestionRequests: suggestionRequests,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageTestApp(),
      ),
    );
    await _pumpPage(tester);

    final loaded = await container
        .read(bookmarkNameSuggestionsProvider.notifier)
        .ensureLoaded();
    expect(loaded, ['beta', 'image']);
    expect(suggestionRequests, isEmpty);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsOneWidget);
    expect(_findWorkspaceTab('Alpha'), findsOneWidget);
    expect(find.byType(FluxTabBar), findsNothing);

    await tester.tap(_findWorkspaceTab('我的书签'));
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findWorkspaceTab('Alpha'), findsOneWidget);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);
    expect(find.byType(FluxTabBar), findsOneWidget);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsOneWidget);
    expect(_findWorkspaceTab('Alpha'), findsOneWidget);
    expect(_findBookmarkInList(_alphaBookmark), findsNothing);

    await tester.tap(findAppIcon(AppIcons.close));
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findWorkspaceTab('Alpha'), findsNothing);
    expect(find.byType(BookmarksWorkspaceTabBar), findsNothing);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);
  });

  _testPage('离开书签页时会清空工作区标签', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);

    final container = await _createContainerForWidgetTest(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageLifecycleHost(),
      ),
    );
    await _pumpPage(tester);

    final hostState = tester.state<_BookmarksPageLifecycleHostState>(
      find.byType(_BookmarksPageLifecycleHost),
    );

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(_findWorkspaceTab('Alpha'), findsOneWidget);
    expect(find.text('detail:1 active:true'), findsOneWidget);

    hostState.setActive(false);
    await _pumpPage(tester);

    hostState.setActive(true);
    await _pumpPage(tester);

    expect(_findWorkspaceTab('Alpha'), findsNothing);
    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(_findWorkspaceTab('Alpha'), findsOneWidget);

    hostState.setVisible(false);
    await _pumpPage(tester);

    hostState.setVisible(true);
    await _pumpPage(tester);

    expect(_findWorkspaceTab('Alpha'), findsNothing);
    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);
  });

  _testPage('打开书签话题时会把书签上下文传给工作区详情页', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);

    final container = await _createContainerForWidgetTest(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            locale: const Locale('zh'),
            navigatorKey: navigatorKey,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: BookmarksPage(
                workspaceTopicPageBuilder: (context, tab, parentActive) {
                  return Center(
                    child: Text(
                      'detail:${tab.topicId} bookmark:${tab.bookmarkId} type:${tab.bookmarkableType}',
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await _pumpPage(tester);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(find.text('detail:1 bookmark:101 type:Post'), findsOneWidget);
  });

  _testPage('手机端标签页模式会显示数字方框并可打开切换器', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(390, 844));

    final container = await _createContainerForWidgetTest(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageTestApp(),
      ),
    );
    await _pumpPage(tester);

    expect(find.byType(BookmarksWorkspaceTabBar), findsNothing);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsOneWidget);
    expect(container.read(barVisibilityProvider), 0);
    expect(
      find.byKey(const ValueKey('bookmark-workspace-mobile-back')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('bookmark-workspace-mobile-close')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('bookmark-workspace-mobile-count-button')),
      findsOneWidget,
    );
    expect(find.text('已打开 1 个'), findsNothing);
    expect(find.text('1'), findsOneWidget);

    final titleText = tester.widget<EmojiText>(
      find.byKey(const ValueKey('bookmark-workspace-mobile-title-text')),
    );
    expect(titleText.text, 'Alpha');
    expect(titleText.maxLines, 1);
    expect(titleText.overflow, TextOverflow.ellipsis);

    final backLeft = tester.getTopLeft(
      find.byKey(const ValueKey('bookmark-workspace-mobile-back')),
    );
    final closeLeft = tester.getTopLeft(
      find.byKey(const ValueKey('bookmark-workspace-mobile-close')),
    );
    final titleLeft = tester.getTopLeft(
      find.byKey(const ValueKey('bookmark-workspace-mobile-title-text')),
    );
    final countLeft = tester.getTopLeft(
      find.byKey(const ValueKey('bookmark-workspace-mobile-count-button')),
    );
    expect(backLeft.dx, lessThan(closeLeft.dx));
    expect(closeLeft.dx, lessThan(titleLeft.dx));
    expect(titleLeft.dx, lessThan(countLeft.dx));

    await tester.tap(
      find.byKey(const ValueKey('bookmark-workspace-mobile-count-button')),
    );
    await _pumpPage(tester);

    expect(
      find.byKey(const ValueKey('bookmark-workspace-switcher-sheet')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bookmark-workspace-switcher-sheet')),
        matching: find.text('Alpha'),
      ),
      findsOneWidget,
    );

    Navigator.of(
      tester.element(
        find.byKey(const ValueKey('bookmark-workspace-switcher-sheet')),
      ),
    ).pop();
    await _pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey('bookmark-workspace-mobile-back')),
    );
    await _pumpPage(tester);

    expect(container.read(barVisibilityProvider), 1);
    expect(
      find.byKey(const ValueKey('bookmark-workspace-mobile-count-button')),
      findsOneWidget,
    );
    expect(find.text('已打开 1 个'), findsNothing);
  });

  _testPage('手机端工作区返回按钮会回到书签列表并保留已打开话题', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(390, 844));

    final container = await _createContainerForWidgetTest(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageTestApp(),
      ),
    );
    await _pumpPage(tester);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('bookmark-workspace-mobile-back')),
    );
    await _pumpPage(tester);

    expect(container.read(barVisibilityProvider), 1);
    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);
    expect(
      find.byKey(const ValueKey('bookmark-workspace-mobile-title-bar')),
      findsNothing,
    );
  });

  _testPage('手机端工作区关闭按钮会关闭当前标签页', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(390, 844));

    final container = await _createContainerForWidgetTest(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageTestApp(),
      ),
    );
    await _pumpPage(tester);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey('bookmark-workspace-mobile-close')),
    );
    await _pumpPage(tester);

    expect(container.read(barVisibilityProvider), 1);
    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);
  });

  _testPage('手机端重选底栏书签会回到书签列表', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(390, 844));

    final container = await _createContainerForWidgetTest(tester);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _BookmarksPageTestApp(),
      ),
    );
    await _pumpPage(tester);

    await tester.tap(_findBookmarkInList(_alphaBookmark));
    await _pumpPage(tester);

    container.read(navActionBusProvider.notifier).state = const NavActionEvent(
      targetId: NavEntryIds.bookmarks,
      action: NavAction.scrollToTop,
      nonce: 1,
    );
    await _pumpPage(tester);

    expect(find.text('detail:1 active:true'), findsNothing);
    expect(_findBookmarkInList(_alphaBookmark), findsOneWidget);
  });
}

class _BookmarksPageTestApp extends StatelessWidget {
  const _BookmarksPageTestApp();

  @override
  Widget build(BuildContext context) {
    return TranslationProvider(
      child: AppWindow(
        locale: const Locale('zh'),
        theme: FluxThemeData.standard(
          platform: PlatformUtils.isDesktop
              ? TargetPlatform.windows
              : TargetPlatform.android,
        ),
        navigatorKey: navigatorKey,
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: FluxScaffold(
          body: BookmarksPage(
            workspaceTopicPageBuilder: (context, tab, parentActive) {
              return Center(
                child: Text('detail:${tab.topicId} active:$parentActive'),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _BookmarksPageLifecycleHost extends StatefulWidget {
  const _BookmarksPageLifecycleHost();

  @override
  State<_BookmarksPageLifecycleHost> createState() =>
      _BookmarksPageLifecycleHostState();
}

class _BookmarksPageLifecycleHostState
    extends State<_BookmarksPageLifecycleHost> {
  bool _isActive = true;
  bool _isVisible = true;

  void setActive(bool value) {
    setState(() {
      _isActive = value;
    });
  }

  void setVisible(bool value) {
    setState(() {
      _isVisible = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    return TranslationProvider(
      child: AppWindow(
        locale: const Locale('zh'),
        navigatorKey: navigatorKey,
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: FluxScaffold(
          body: _isVisible
              ? BookmarksPage(
                  isActive: _isActive,
                  workspaceTopicPageBuilder: (context, tab, parentActive) {
                    return Center(
                      child: Text('detail:${tab.topicId} active:$parentActive'),
                    );
                  },
                )
              : const SizedBox.shrink(),
        ),
      ),
    );
  }
}
