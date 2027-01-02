import 'dart:async';
import 'dart:ui' show GestureSettings;

import '../helpers/flux_button_finder.dart';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/models/search_filter.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/tag_search_result.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/topic_card_style.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/search_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/search_provider.dart';
import 'package:fluxdo/providers/search_settings_provider.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/providers/user_content_search_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/theme/scene/theme_scene.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/utils/scroll_busy_signal.dart';
import 'package:fluxdo/widgets/common/category_selection_view.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_shell.dart';
import 'package:fluxdo/widgets/common/search_capsule.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/common/tag_selection_view.dart';
import 'package:fluxdo/widgets/common/theme_decor.dart';
import 'package:fluxdo/widgets/search/search_filter_panel.dart';
import 'package:fluxdo/widgets/search/search_list_row.dart';
import 'package:fluxdo/widgets/search/search_list_skeleton.dart';
import 'package:fluxdo/widgets/search/search_post_card.dart';
import 'package:fluxdo/widgets/search/search_query_assistant.dart';
import 'package:fluxdo/widgets/search/user_content_search_view.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart' show TopicCardInteractiveSurface;
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/topic/topic_card_prewarmer.dart';
import 'package:fluxdo/widgets/topic/topic_expandable_excerpt.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

class _TestCurrentUserNotifier extends CurrentUserNotifier {
  _TestCurrentUserNotifier(this._user);

  User? _user;

  @override
  FutureOr<User?> build() => _user;

  void switchUser(User? user) {
    _user = user;
    state = AsyncValue.data(user);
  }
}

/// 每次搜索挂一个 Completer，由测试决定何时、以什么结果返回
class _SearchService extends Fake implements DiscourseService {
  final suggestions = <String, Completer<SearchSuggestions>>{};
  final tokens = <CancelToken>[];
  final searchTokens = <CancelToken>[];
  final historyPages = <int>[];

  @override
  Future<TopicListResponse> getBrowsingHistory({int page = 0}) async {
    historyPages.add(page);
    return TopicListResponse(
      topics: [
        Topic.fromJson({'id': 70 + page, 'title': '其他设备'}),
      ],
      moreTopicsUrl: page == 0 ? '/read?page=1' : null,
    );
  }

  @override
  Future<SearchSuggestions> searchSuggestions({
    required String query,
    required CancelToken cancelToken,
  }) {
    tokens.add(cancelToken);
    final pending = Completer<SearchSuggestions>();
    suggestions[query] = pending;
    return pending.future;
  }

  final pending = <Completer<SearchResult>>[];
  final queries = <String>[];
  final pages = <int>[];
  final aiPending = <Completer<SearchResult>>[];
  final aiQueries = <String>[];
  final authors = <String, Completer<MentionSearchResult>>{};
  final tags = <String>[];
  bool failTagSuggestions = false;
  final recentPending = <Completer<List<String>>>[];
  int recentFetchCount = 0;
  int clearRecentCount = 0;
  bool holdRecentSearches = false;
  List<String> recentSearchesResult = const [];

  @override
  Future<SearchResult> searchTopics({
    required String query,
    required int page,
    required CancelToken cancelToken,
  }) {
    searchTokens.add(cancelToken);
    queries.add(query);
    pages.add(page);
    final completer = Completer<SearchResult>();
    pending.add(completer);
    return completer.future;
  }

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) async {
    queries.add(query);
    return _result();
  }

  @override
  Future<SearchResult> semanticSearch({required String query}) {
    aiQueries.add(query);
    final completer = Completer<SearchResult>();
    aiPending.add(completer);
    return completer.future;
  }

  @override
  Future<MentionSearchResult> searchUsers({
    required String term,
    int? topicId,
    int? categoryId,
    bool includeGroups = true,
    bool includeMessageableGroups = false,
    bool throwOnError = false,
    int limit = 6,
  }) {
    expect(includeGroups, isFalse);
    final pending = Completer<MentionSearchResult>();
    authors[term] = pending;
    return pending.future;
  }

  @override
  Future<TagSearchResult> searchTags({
    String query = '',
    int? categoryId,
    List<String>? selectedTags,
    int? limit,
    bool filterForInput = false,
    bool silent = false,
  }) async {
    if (selectedTags != null) {
      // 筛选中的显式选择和输入框的静默联想共用数据源。
      expect(filterForInput, isFalse);
      expect(limit, 8);
    } else {
      expect(silent, isTrue);
      tags.add(query);
      if (failTagSuggestions) throw StateError('offline');
    }
    return TagSearchResult(
      results: [TagInfo(name: 'flutter', text: 'Flutter', count: 1)],
    );
  }

  @override
  Future<List<String>> getRecentSearches({bool throwOnError = false}) {
    recentFetchCount++;
    if (holdRecentSearches) {
      final completer = Completer<List<String>>();
      recentPending.add(completer);
      return completer.future;
    }
    return Future.value(recentSearchesResult);
  }

  @override
  Future<void> clearRecentSearches() async {
    clearRecentCount++;
  }
}

User _user(String username) => User(id: 1, username: username, trustLevel: 2);

TopicDetail _visitedTopic(int id, {bool private = false}) => TopicDetail(
  id: id,
  title: '旧电脑 $id',
  slug: 'old-pc',
  categoryId: 2,
  postsCount: 3,
  postStream: PostStream(posts: const [], stream: const []),
  closed: false,
  archived: false,
  archetype: private ? 'private_message' : 'regular',
  views: 12,
  likeCount: 1,
);

SearchResult _result({
  List<String> usernames = const [],
  List<String> blurbs = const [],
  bool hasMorePosts = false,
  bool hasMoreUsers = false,
}) => SearchResult.fromJson({
  'posts': [
    for (var i = 0; i < blurbs.length; i++)
      {'id': i + 1, 'username': 'author', 'blurb': blurbs[i]},
  ],
  'users': [
    for (var i = 0; i < usernames.length; i++)
      {'id': i + 1, 'username': usernames[i]},
  ],
  'grouped_search_result': {
    'more_full_page_results': hasMorePosts,
    'more_users': hasMoreUsers,
  },
});

Future<ProviderContainer> _pumpSearch(
  WidgetTester tester,
  _SearchService service, {
  String? initialQuery,
  SearchFilter? initialFilter,
  Size size = const Size(390, 844),
  VoidCallback? onClose,
  User? currentUser,
  List<TopicDetail> viewed = const [],
  ThemeScene? scene,
  Map<String, Object> mockPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(mockPrefs);
  final prefs = await SharedPreferences.getInstance();
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      discourseServiceProvider.overrideWithValue(service),
      categoriesProvider.overrideWith(
        (ref) async => [
          Category(
            id: 2,
            name: '开发',
            slug: 'dev',
            icon: 'book',
            color: '000000',
            textColor: 'FFFFFF',
          ),
          Category(
            id: 3,
            parentCategoryId: 2,
            name: '移动开发',
            slug: 'flutter',
            color: '000000',
            textColor: 'FFFFFF',
          ),
        ],
      ),
      tagsProvider.overrideWith((ref) async => ['dart']),
      currentUserProvider.overrideWith(
        () => _TestCurrentUserNotifier(currentUser),
      ),
    ],
  );
  for (final detail in viewed) {
    container.read(recentlyViewedTopicsProvider.notifier).record(detail);
  }
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    ScrollBusySignal.reset();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          scrollBehavior: appScrollBehavior,
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: ThemeDecor(
            scene: scene,
            child: SearchPage(
              initialQuery: initialQuery,
              initialFilter: initialFilter,
              embeddedMaster: onClose != null,
              onClose: onClose,
            ),
          ),
        ),
      ),
    ),
  );
  // 首帧后的回调里才发首页搜索；站点 AI 开关也在这之后读到
  await tester.pump();
  return container;
}

Future<void> _submit(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(FluxTextField), query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

Future<void> _chooseTip(WidgetTester tester, String label) async {
  final tips = find.text(S.current.search_tips);
  if (tips.evaluate().isEmpty) {
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
  }
  await tester.tap(tips.last);
  await tester.pumpAndSettle();
  final option = find.text(label);
  await tester.ensureVisible(option);
  await tester.pumpAndSettle();
  await tester.tap(option);
  await tester.pumpAndSettle();
}

Finder get _closeFilter => find.descendant(
  of: find.byType(SearchFilterPanel),
  matching: findAppIcon(AppIcons.close),
);

Finder get _categoryPicker =>
    find.byKey(const ValueKey<String>('search-category-picker'));

Finder _pickerText(String label) =>
    find.descendant(of: _categoryPicker, matching: find.text(label));

Finder _categoryOption(String label) => find.descendant(
  of: find.byType(CategorySelectionView),
  matching: find.text(label),
);

Future<void> _expandAdvanced(WidgetTester tester, Finder option) async {
  await tester.tap(find.text(S.current.search_advancedSearch));
  await tester.pumpAndSettle();
  await tester.ensureVisible(option);
  await tester.pumpAndSettle();
}

Future<void> _scrollToBottom(WidgetTester tester) async {
  final controller = tester.widget<ListView>(find.byType(ListView)).controller!;
  controller.jumpTo(controller.position.maxScrollExtent);
  await tester.pump();
}

void _seedSite({bool aiSearch = false}) {
  PreloadedDataService().debugSeed(
    siteSettings: {'ai_embeddings_semantic_search_enabled': aiSearch},
    loaded: true,
  );
}

void main() {
  setUp(() => PlatformUtils.debugDesktopOverride = false);
  tearDown(() {
    PlatformUtils.debugDesktopOverride = null;
    PreloadedDataService().debugSeed(
      currentUser: null,
      siteSettings: null,
      loaded: false,
    );
  });

  testWidgets('搜完是零结果显示空态，而不是一直骨架屏', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: '逆向geminiapp');

    expect(service.queries, hasLength(1));
    expect(find.byType(SearchListSkeleton), findsOneWidget);
    expect(find.text('没有找到相关结果'), findsNothing);

    service.pending.single.complete(_result());
    await tester.pump();

    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(find.text('没有找到相关结果'), findsOneWidget);
    expect(find.text('请尝试其他关键词'), findsOneWidget);
    expect(find.text(S.current.search_clearKeyword), findsNothing);
    expect(find.text(S.current.search_clearFiltersKeepQuery), findsNothing);
  });

  testWidgets('无结果可直接移除筛选，保留关键词重搜一次', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(
      tester,
      service,
      initialQuery: '星际旅行',
      initialFilter: const SearchFilter(titleOnly: true),
    );
    expect(service.queries, ['星际旅行 in:title']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_tryOtherKeywords), findsNothing);
    await tester.tap(find.text(S.current.search_clearFiltersKeepQuery));
    await tester.pump();
    expect(service.queries, ['星际旅行 in:title', '星际旅行']);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '星际旅行',
    );
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_titleOnly), findsNothing);
    expect(find.text(S.current.search_clearFiltersKeepQuery), findsNothing);
    expect(find.text(S.current.search_tryOtherKeywords), findsOneWidget);
  });

  testWidgets('分栏选择引导只在左侧显示可打开的结果时出现', (tester) async {
    _seedSite();
    PlatformUtils.debugDesktopOverride = true;
    const size = Size(1380, 840);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: '查询', size: size);
    final context = tester.element(find.byType(SearchPage));
    expect(SearchPage.canShowParallelFor(context), isTrue);
    final guide = find.text(S.current.search_selectResultHint);
    expect(guide, findsNothing);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(guide, findsNothing);
    await _submit(tester, '用户');
    service.pending.last.complete(_result(usernames: ['reader']));
    await tester.pumpAndSettle();
    expect(find.text('reader'), findsOneWidget);
    expect(guide, findsOneWidget);
    await tester.enterText(find.byType(FluxTextField), '新查询');
    await tester.pump();
    expect(guide, findsNothing);
    await tester.enterText(find.byType(FluxTextField), '用户');
    await tester.pumpAndSettle();
    expect(guide, findsOneWidget);
  });

  testWidgets('书签搜索无结果时一键移除筛选，保留输入和书签范围', (tester) async {
    final service = _SearchService();
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        discourseServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    const type = SearchInType.bookmarks;
    final search = container.read(userContentSearchProvider(type).notifier)
      ..enterSearchMode()
      ..updateQuery('Dart');
    await search.applyFilter(const SearchFilter(status: SearchStatus.open));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const FluxScaffold(
              body: UserContentSearchView(
                inType: type,
                topInset: 0,
                emptySearchHint: '搜索书签',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_tryOtherKeywords), findsNothing);
    await tester.tap(find.text(S.current.search_clearFiltersKeepQuery));
    await tester.pumpAndSettle();
    expect(service.queries, [
      'Dart in:bookmarks status:open',
      'Dart in:bookmarks',
    ]);
    expect(find.text(S.current.search_clearFiltersKeepQuery), findsNothing);
    expect(find.text(S.current.search_tryOtherKeywords), findsOneWidget);
  });

  testWidgets('话题翻页后仍能补查用户，失败可重试，去重并沿用屏蔽名单', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(
      tester,
      service,
      initialQuery: 'dev in:title',
      mockPrefs: {'pref_blocked_usernames': ['muted']},
    );
    service.pending.single.complete(
      _result(
        usernames: ['Dev'],
        blurbs: ['结果'],
        hasMorePosts: true,
        hasMoreUsers: true,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(service.pages, [1, 2]);
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();

    final more = find.text(S.current.search_moreUsers);
    await tester.tap(more);
    await tester.pump();
    service.authors['dev']!.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.text('Dev'), findsOneWidget);
    await tester.tap(find.text(S.current.common_retry));
    await tester.pump();
    service.authors['dev']!.complete(
      const MentionSearchResult(
        users: [
          MentionUser(username: 'DEV'),
          MentionUser(username: 'developer'),
          MentionUser(username: 'muted'),
        ],
        groups: [],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Dev'), findsOneWidget);
    expect(find.text('DEV'), findsNothing);
    expect(find.text('developer'), findsOneWidget);
    expect(find.text('muted'), findsNothing);
    expect(more, findsNothing);
    expect(service.pages, [1, 2]);
  });

  testWidgets('切换关键词后忽略上一轮的更多用户', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: 'old');
    service.pending.single.complete(_result(usernames: ['old'], hasMoreUsers: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.search_moreUsers));
    await tester.pump();
    await _submit(tester, 'new');
    service.pending.last.complete(_result(usernames: ['new_user']));
    service.authors['old']!.complete(
      const MentionSearchResult(users: [MentionUser(username: 'stale')], groups: []),
    );
    await tester.pumpAndSettle();
    expect(find.text('stale'), findsNothing);
    expect(find.text('new_user'), findsOneWidget);
    expect(find.text(S.current.search_moreUsers), findsNothing);
  });

  testWidgets('慢的旧请求回来不盖掉新关键词的结果', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: 'old');

    await _submit(tester, 'new');
    expect(service.queries, hasLength(2));

    service.pending[1].complete(_result(usernames: ['fresh_user']));
    await tester.pump();
    expect(find.text('fresh_user'), findsOneWidget);

    // 旧关键词的请求这时才回来：不该落到页面上
    service.pending[0].complete(_result(usernames: ['stale_user']));
    await tester.pump();
    expect(find.text('fresh_user'), findsOneWidget);
    expect(find.text('stale_user'), findsNothing);
  });

  testWidgets('首页失败后忽略迟到的语义结果，再次提交同词可重试', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await _submit(tester, 'boom');

    service.pending.single.completeError(StateError('network down'));
    await tester.pump();
    service.aiPending.single.complete(_result(blurbs: ['迟到的语义结果']));
    await tester.pump();
    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.byType(SearchListSkeleton), findsNothing);

    await _submit(tester, 'boom');
    expect(service.pages, [1, 1]);
    expect(find.byType(SearchListSkeleton), findsOneWidget);

    service.pending.last.complete(_result());
    service.aiPending.last.complete(_result());
    await tester.pump();
    expect(find.text('没有找到相关结果'), findsOneWidget);
  });

  for (final staleRequestFails in [false, true]) {
    final outcome = staleRequestFails ? '失败' : '成功';
    testWidgets('旧分页请求$outcome后，新关键词仍能在底部继续分页', (tester) async {
      _seedSite();
      final service = _SearchService();
      await _pumpSearch(tester, service, initialQuery: 'old');

      service.pending.single.complete(
        _result(
          blurbs: List.generate(30, (index) => 'old post $index'),
          hasMorePosts: true,
        ),
      );
      await tester.pump();
      await _scrollToBottom(tester);
      expect(service.pages, [1, 2]);

      // 旧查询的第二页仍在途，新查询先返回并滚到底部。
      await _submit(tester, 'new');
      expect(service.searchTokens[1].isCancelled, isTrue);
      service.pending[2].complete(
        _result(
          blurbs: List.generate(20, (index) => 'new post $index'),
          hasMorePosts: true,
        ),
      );
      await tester.pump();
      await _scrollToBottom(tester);
      expect(service.pages, [1, 2, 1, 2]);

      if (staleRequestFails) {
        service.pending[1].completeError(StateError('旧分页请求失败'));
      } else {
        service.pending[1].complete(_result(blurbs: ['stale post']));
      }
      await tester.pump();
      expect(
        tester
            .widget<SearchPostCard>(find.byType(SearchPostCard).first)
            .post
            .blurb,
        startsWith('new post '),
      );

      // 旧分页结束和重复触底都不能影响新查询正在加载的第二页。
      await _scrollToBottom(tester);
      expect(service.queries, ['old', 'old', 'new', 'new']);
      expect(service.pages, [1, 2, 1, 2]);
      service.pending.last.complete(_result());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('关键词零结果而 AI 语义搜索还在途：先给空态并标出 AI 在搜', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);

    await _submit(tester, 'q');
    expect(service.aiQueries, ['q']);
    service.pending.single.complete(_result());
    await tester.pump();
    expect(service.aiPending, hasLength(1));
    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(find.text('没有找到相关结果'), findsOneWidget);
    expect(find.text('AI 语义搜索中…'), findsOneWidget);

    service.aiPending.single.complete(_result());
    await tester.pump();
    expect(find.text('AI 语义搜索中…'), findsNothing);
    expect(find.text('请尝试其他关键词'), findsOneWidget);
  });

  testWidgets('上一个关键词的 AI 结果晚到不混进新关键词', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);

    await _submit(tester, 'first');
    service.pending.first.complete(_result());
    await tester.pump();
    await _submit(tester, 'second');
    service.pending[1].complete(_result());
    await tester.pump();
    expect(service.aiPending, hasLength(2));
    service.aiPending[0].complete(_result(blurbs: ['stale ai post']));
    await tester.pump();

    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.text('没有找到相关结果'), findsOneWidget);
    // 新关键词自己的 AI 搜索还没回来
    expect(find.text('AI 语义搜索中…'), findsOneWidget);
  });

  testWidgets('退出独立搜索页不抛异常，并清掉它自己的平行视界栈', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(tester, service);
    container.read(selectedSearchProvider.notifier).select(topicId: 42);
    expect(container.read(selectedSearchProvider).hasSelection, isTrue);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SizedBox.shrink(),
      ),
    );
    expect(tester.takeException(), isNull);
    // 清栈推迟到卸载完成之后
    await tester.pump();
    expect(container.read(selectedSearchProvider).hasSelection, isFalse);
  });

  testWidgets('主题搜索等待历史加载，用线性图标区分空输入和无结果，清空留在输入框', (tester) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(
      tester,
      service,
      scene: ThemeScene.galaxy,
      currentUser: _user('reader'),
    );
    expect(find.text(S.current.search_emptyHint), findsNothing);
    service.recentPending.single.complete([]);
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_emptyHint), findsOneWidget);
    expect(find.byType(ThemeEmptyIcon), findsNothing);
    expect(
      find.descendant(
        of: find.byType(FluxEmptyState),
        matching: findAppIcon(AppIcons.magnifier),
      ),
      findsOneWidget,
    );
    await _submit(tester, '查询');
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_noResults), findsOneWidget);
    expect(find.byType(ThemeEmptyIcon), findsNothing);
    expect(findAppIcon(AppIcons.searchEmpty), findsOneWidget);
    expect(find.text(S.current.search_clearKeyword), findsNothing);
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_noResults), findsNothing);
    expect(find.text(S.current.search_emptyHint), findsNothing);
    expect(find.text('查询'), findsOneWidget);
  });

  testWidgets('未登录游客不请求历史记录，首帧直接显示空态且无全屏 FluxSpinner', (tester) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(tester, service, currentUser: null);

    expect(service.recentFetchCount, 0);
    expect(service.historyPages, isEmpty);
    expect(find.byType(FluxSpinner), findsNothing);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    expect(find.text(S.current.search_emptyHint), findsOneWidget);
    final art = find.byType(AppStateIllustration);
    expect(tester.widget<AppStateIllustration>(art).icon, AppIcons.magnifier);
    expect(find.text(S.current.search_tips), findsOneWidget);
    expect(find.text(S.current.search_hintText), findsOneWidget);
    final actions = find.byKey(const ValueKey('search_actions'));
    final toolbar = tester.getRect(actions);
    await tester.enterText(find.byType(FluxTextField), 'flutter');
    await tester.pump();
    expect(find.text(S.current.search_tips), findsNothing);
    expect(tester.getRect(actions), toolbar);
    await tester.pump(const Duration(milliseconds: 400));
    service.suggestions['flutter']!.complete(const SearchSuggestions());
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_forTopics('flutter')), findsOneWidget);
    await tester.tap(find.byTooltip(S.current.search_byAuthor));
    await tester.pump();
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(field.controller!.text, 'flutter @');
    expect(
      field.controller!.selection,
      const TextSelection.collapsed(offset: 9),
    );
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip(S.current.search_byCategory));
    await tester.pump();
    expect(field.controller!.text, 'flutter #');
    expect(field.focusNode!.hasFocus, isTrue);
    await _chooseTip(tester, S.current.search_byTag);
    await tester.pump();
    expect(field.controller!.text, 'flutter tags:');
    expect(service.queries, isEmpty);
  });

  testWidgets('输入只取直达建议，提交直接显示整页话题，滚到底部自动追加', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService()..recentSearchesResult = ['dart'];
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
    );
    final field = find.byType(FluxTextField);
    await tester.enterText(field, 'Flu');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(field, 'Flutt');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 399));
    expect(service.suggestions, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(service.suggestions.keys, ['Flutt']);
    await tester.enterText(field, 'Flutter');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.tokens.first.isCancelled, isTrue);
    service.suggestions['Flutter']!.complete(
      SearchSuggestions.fromJson({
        'tags': ['匹配的标签'],
      }),
    );
    await tester.pump();
    service.suggestions['Flutt']!.complete(
      SearchSuggestions.fromJson({
        'tags': ['过期的标签'],
      }),
    );
    await tester.pump();
    expect(find.text('匹配的标签'), findsOneWidget);
    expect(find.text('过期的标签'), findsNothing);
    expect(find.byType(SearchPostCard), findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(service.queries, isEmpty);
    expect(service.aiQueries, isEmpty);
    expect(container.read(recentSearchesProvider).items, ['dart']);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, ['Flutter']);
    expect(service.pages, [1]);
    expect(service.aiQueries, ['Flutter']);
    expect(find.text('匹配的标签'), findsNothing);
    expect(container.read(recentSearchesProvider).items.first, 'Flutter');
    service.pending.single.complete(
      _result(blurbs: List.generate(20, (i) => '匹配的内容 $i'), hasMorePosts: true),
    );
    service.aiPending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_resultCount(20, '+')), findsOneWidget);
    expect(find.text(S.current.common_searchMore), findsNothing);
    expect(service.pages, [1]);

    await _scrollToBottom(tester);
    expect(service.queries, ['Flutter', 'Flutter']);
    expect(service.pages, [1, 2]);
    expect(service.aiQueries, ['Flutter']);
    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(find.byType(SearchPostCard).hitTestable(), findsWidgets);
    service.pending.last.complete(_result(blurbs: ['下一页']));
    await tester.pumpAndSettle();
    await _scrollToBottom(tester);
    expect(find.text(S.current.search_resultCount(21, '')), findsOneWidget);
    expect(
      tester
          .widget<SearchPostCard>(find.byType(SearchPostCard).last)
          .post
          .blurb,
      '下一页',
    );
    expect(service.pages, [1, 2]);
  });

  testWidgets('组词和作者补全不发普通建议请求，清空后取消请求并回到历史', (tester) async {
    _seedSite();
    final service = _SearchService()..recentSearchesResult = ['历史词'];
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    final field = find.byType(FluxTextField);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '拼音',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(field, 'Flutter @');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(service.suggestions, isEmpty);
    await tester.enterText(field, 'flutter');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pump();
    await tester.pump();
    expect(service.tokens.single.isCancelled, isTrue);
    service.suggestions['flutter']!.complete(
      SearchSuggestions.fromJson({
        'tags': ['原请求'],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('历史词'), findsOneWidget);
    expect(find.byType(SearchPostCard), findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('历史词与本机浏览标题分区，清空或撤销只影响历史区', (tester) async {
    _seedSite();
    final service = _SearchService()..recentSearchesResult = ['Flutter'];
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      viewed: [_visitedTopic(56)],
    );
    await tester.pumpAndSettle();
    final viewed = find.byKey(const ValueKey('search_recent_topic_56'));
    expect(viewed, findsOneWidget);
    expect(find.byType(PaintedTopicCard), findsNothing);
    expect(find.byType(TopicExpandableExcerpt), findsNothing);
    final title = find.text('旧电脑 56');
    expect(title, findsOneWidget);
    expect(tester.widget<Text>(title).maxLines, 2);
    expect(tester.getSize(viewed).height, 48);
    final chip = find.widgetWithText(SearchChip, 'Flutter');
    final recentHeading = find.text(S.current.search_recentSearches);
    final viewedHeading = find.text(S.current.search_recentlyViewed);
    final left = tester.getTopLeft(title).dx;
    expect(findAppIcon(AppIcons.history), findsNothing);
    expect(tester.getTopLeft(chip).dx, left);
    expect(tester.getTopLeft(recentHeading).dx, left);
    expect(tester.getTopLeft(viewedHeading).dx, left);
    expect(
      tester.getTopLeft(find.text(S.current.search_clearRecent)).dx,
      greaterThan(tester.getTopRight(recentHeading).dx),
    );
    expect(
      tester.getTopLeft(viewedHeading).dy,
      greaterThan(tester.getBottomLeft(chip).dy + 16),
    );
    final firstHeadingY = tester.getCenter(recentHeading).dy;
    expect(
      tester.getTopLeft(viewed).dy,
      greaterThan(tester.getBottomLeft(viewedHeading).dy),
    );
    await tester.tap(find.byTooltip(S.current.search_clearHistory));
    await tester.pump();
    expect(container.read(recentSearchesProvider).items, isEmpty);
    expect(service.clearRecentCount, 0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(chip, findsNothing);
    expect(recentHeading, findsNothing);
    expect(
      tester.getCenter(viewedHeading).dy,
      lessThanOrEqualTo(firstHeadingY),
    );
    expect(viewedHeading, findsOneWidget);
    expect(viewed, findsOneWidget);
    await tester.tap(find.text(S.current.common_undo));
    await tester.pumpAndSettle();
    expect(chip, findsOneWidget);
    expect(recentHeading, findsOneWidget);
    expect(service.clearRecentCount, 0);
    await tester.tap(find.byTooltip(S.current.search_clearHistory));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(service.clearRecentCount, 1);
    expect(container.read(recentSearchesProvider).items, isEmpty);
    expect(viewed, findsOneWidget);
  });

  testWidgets('搜索技巧在原面板前进与返回，未应用的复选项和预览高度不丢失', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    final shell = find.byType(FluxSheetScaffold);
    final original = tester.element(shell);
    final bounds = tester.getRect(shell);
    final solved = find.text(S.current.search_statusSolved);
    await tester.tap(solved);
    await tester.pumpAndSettle();
    for (final system in [false, true]) {
      await tester.tap(
        find.descendant(of: shell, matching: find.text(S.current.search_tips)),
      );
      await tester.pumpAndSettle();
      expect(tester.element(shell), same(original));
      expect(tester.getRect(shell), bounds);
      expect(find.byType(FluxBottomSheet, skipOffstage: false), findsOneWidget);
      expect(find.text(S.current.search_byAuthor), findsOneWidget);
      expect(find.text(S.current.search_applyFilter), findsNothing);
      expect(find.text(S.current.common_reset), findsNothing);
      if (system) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(
          find
              .descendant(of: shell, matching: find.byType(FluxIconButton))
              .first,
        );
      }
      await tester.pumpAndSettle();
      expect(tester.element(shell), same(original));
      expect(tester.getRect(shell), bounds);
      final row = find.ancestor(
        of: solved,
        matching: find.byType(FluxCheckboxRow),
      );
      expect(tester.widget<FluxCheckboxRow>(row).value, isTrue);
      expect(service.queries, isEmpty);
    }
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, ['status:solved']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  for (final compact in [false, true]) {
    testWidgets('分类、日期与标签共用面板二级页，应用后才搜索 compact=$compact', (tester) async {
      _seedSite();
      final service = _SearchService();
      await _pumpSearch(tester, service);
      if (compact) {
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.binding.setSurfaceSize(const Size(320, 600));
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(S.current.search_advancedSearch));
      await tester.pumpAndSettle();
      final shell = find.byType(FluxSheetScaffold);
      final original = tester.element(shell);
      await _expandAdvanced(tester, _categoryPicker);
      final full = tester.getRect(shell);

      Future<void> enter(Finder option) async {
        final tile = find.descendant(of: shell, matching: option);
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(tester.element(shell), same(original));
        expect(tester.getRect(shell), full);
        expect(
          find.byType(FluxBottomSheet, skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.byType(DraggableScrollableSheet, skipOffstage: false),
          findsOneWidget,
        );
        expect(find.byType(FluxDialog), findsNothing);
        expect(find.text(S.current.search_applyFilter), findsNothing);
      }

      expect(_pickerText(S.current.search_category), findsOneWidget);
      expect(_pickerText(S.current.common_all), findsOneWidget);
      expect(find.text('开发'), findsNothing);
      expect(find.text('移动开发'), findsNothing);
      expect(find.byType(CategorySelectionView), findsNothing);
      await enter(_categoryPicker);
      final categories = find.byType(CategorySelectionView);
      expect(categories, findsOneWidget);
      expect(find.text(S.current.topic_selectCategory), findsOneWidget);
      expect(_categoryOption(S.current.category_allCategories), findsOneWidget);
      final categorySearch = find.descendant(
        of: categories,
        matching: find.byType(FluxTextField),
      );
      await tester.enterText(categorySearch, '不匹配');
      await tester.pumpAndSettle();
      expect(_categoryOption('移动开发'), findsNothing);
      await tester.enterText(categorySearch, 'flutter');
      await tester.pumpAndSettle();
      await tester.tap(_categoryOption('移动开发'));
      await tester.pumpAndSettle();
      expect(categories, findsNothing);
      expect(tester.element(shell), same(original));
      expect(tester.getRect(shell), full);
      expect(_pickerText('移动开发'), findsOneWidget);
      final icon = find.descendant(
        of: _categoryPicker,
        matching: find.byType(FaIcon),
      );
      expect(tester.widget<FaIcon>(icon).icon, FontAwesomeIcons.book.data);
      expect(find.text(S.current.search_applyFilter), findsOneWidget);
      expect(service.queries, isEmpty);
      await enter(find.text(S.current.search_custom));
      expect(find.byType(FluxDatePickerView), findsOneWidget);
      expect(find.byType(FluxDatePicker), findsNothing);
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pumpAndSettle();
      expect(find.byType(FluxDatePickerView), findsNothing);
      final moreTags = find.text(S.current.common_searchMore);
      await tester.ensureVisible(moreTags);
      await tester.pumpAndSettle();
      final scroll = Scrollable.of(tester.element(moreTags)).position;
      final offset = scroll.pixels;
      await enter(moreTags);
      expect(find.byType(TagSelectionView), findsOneWidget);
      expect(
        find.widgetWithText(FluxSheetHeader, S.current.common_confirm),
        findsOneWidget,
      );
      expect(find.text(S.current.common_reset), findsNothing);
      await tester.tap(find.text('Flutter'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(scroll.pixels, closeTo(offset, .1));
      expect(
        find.widgetWithText(FluxSheetHeader, S.current.common_reset),
        findsOneWidget,
      );
      expect(find.text(S.current.common_confirm), findsNothing);
      expect(find.text('flutter'), findsNothing);
      await enter(moreTags);
      addTearDown(tester.view.resetViewInsets);
      final input = find.descendant(
        of: shell,
        matching: find.byType(FluxTextField),
      );
      await tester.tap(input);
      final keyboard = compact ? 300.0 : 340.0;
      tester.view.viewInsets = FakeViewPadding(
        bottom: keyboard * tester.view.devicePixelRatio,
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(shell).bottom, closeTo(full.bottom - keyboard, .1));
      expect(tester.getRect(shell).top, full.top);
      await tester.tap(find.text('Flutter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.common_confirm));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text('flutter'), findsOneWidget);
      expect(service.queries, isEmpty);
      await tester.tap(find.text(S.current.search_applyFilter));
      await tester.pump();
      final query = service.queries.single;
      expect(query, contains('#dev:flutter'));
      expect(query, contains('tags:flutter'));
      expect(query, contains('after:'));
      expect(query, contains('before:'));
      service.pending.single.complete(_result());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('子分类切回父分类后只搜索父分类，保留同一面板中的其他条件', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
    );
    await tester.pumpAndSettle();
    final page = tester.element(find.byType(SearchPage));
    const type = SearchInType.bookmarks;
    showSearchFilterPanel(page, page as WidgetRef, type);
    await tester.pumpAndSettle();
    await _expandAdvanced(tester, _categoryPicker);
    for (final name in ['移动开发', '开发']) {
      await tester.tap(_categoryPicker);
      await tester.pumpAndSettle();
      await tester.tap(_categoryOption(name));
      await tester.pumpAndSettle();
      expect(find.byType(CategorySelectionView), findsNothing);
      expect(_pickerText(name), findsOneWidget);
      expect(
        container.read(userContentSearchProvider(type)).filter.isEmpty,
        isTrue,
      );
    }
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pumpAndSettle();
    final filter = container.read(userContentSearchProvider(type)).filter;
    expect(filter.categoryId, 2);
    expect(filter.toQueryString(), 'in:bookmarks #dev');
  });

  testWidgets('分类页返回或重选保留草稿，选择全部只清除草稿中的分类', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
    );
    await tester.pumpAndSettle();
    const type = SearchInType.created;
    final provider = userContentSearchProvider(type);
    container
        .read(provider.notifier)
        .setCategory(categoryId: 2, categorySlug: 'dev', categoryName: '开发');
    final page = tester.element(find.byType(SearchPage));
    showSearchFilterPanel(page, page as WidgetRef, type);
    await tester.pumpAndSettle();
    final shell = find.byType(FluxSheetScaffold);
    final original = tester.element(shell);
    await tester.tap(find.text(S.current.search_statusClosed));
    await tester.pumpAndSettle();

    Future<void> pick(String? name, int selectedId) async {
      await tester.ensureVisible(_categoryPicker);
      await tester.pumpAndSettle();
      await tester.tap(_categoryPicker);
      await tester.pumpAndSettle();
      expect(tester.element(shell), same(original));
      expect(find.byType(FluxBottomSheet, skipOffstage: false), findsOneWidget);
      final view = tester.widget<CategorySelectionView>(
        find.byType(CategorySelectionView),
      );
      expect(view.selectedIds, {selectedId});
      if (name == null) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(_categoryOption(name));
      }
      await tester.pumpAndSettle();
      expect(find.byType(CategorySelectionView), findsNothing);
      expect(tester.element(shell), same(original));
      expect(
        container.read(provider).filter.toQueryString(),
        'in:created #dev',
      );
    }

    await pick('移动开发', 2);
    expect(_pickerText('移动开发'), findsOneWidget);
    await pick(null, 3);
    expect(_pickerText('移动开发'), findsOneWidget);
    await pick('移动开发', 3);
    expect(_pickerText('移动开发'), findsOneWidget);
    await pick(S.current.category_allCategories, 3);
    expect(_pickerText(S.current.common_all), findsOneWidget);
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pumpAndSettle();
    final filter = container.read(provider).filter;
    expect(filter.categoryId, isNull);
    expect(filter.toQueryString(), 'in:created status:closed');
    expect(service.queries, isEmpty);
  });

  testWidgets('个人内容的筛选共用一个拖动视口，展开和应用都保留原有搜索范围', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
    );
    await tester.pumpAndSettle();
    final page = tester.element(find.byType(SearchPage));
    for (final type in SearchInType.values) {
      showSearchFilterPanel(page, page as WidgetRef, type);
      await tester.pumpAndSettle();
      expect(find.byType(DraggableScrollableSheet), findsOneWidget);
      expect(find.byType(FluxResizableSheet), findsOneWidget);
      final panel = find.byType(FluxSheetScaffold);
      final rest = tester.getRect(panel);
      final title = find.descendant(
        of: panel,
        matching: find.text(S.current.search_advancedSearch),
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(tester.getRect(panel).top, lessThan(rest.top));
      expect(_pickerText(S.current.common_all), findsOneWidget);
      expect(find.text('移动开发'), findsNothing);
      await tester.tap(find.text(S.current.search_statusClosed));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.search_applyFilter));
      await tester.pumpAndSettle();
      final filter = container.read(userContentSearchProvider(type)).filter;
      expect(filter.inType, type);
      expect(filter.status, SearchStatus.closed);
      expect(find.byType(SearchFilterPanel), findsNothing);
    }
    expect(service.queries, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选面板拉出一行后显示高级条件，回拉保留草稿，关闭不提交', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    final title = find.text(S.current.search_filterTopics);
    final reset = find.text(S.current.common_reset);
    final extra = find.text(S.current.search_statusClosed);
    final solved = find.text(S.current.search_statusSolved);
    final center = tester.getCenter(title);
    expect(center.dx, closeTo(195, .1));
    expect(tester.getCenter(_closeFilter).dx, lessThan(center.dx));
    expect(tester.getCenter(reset).dx, greaterThan(center.dx));
    await tester.tap(solved);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(0, -32));
    await tester.pumpAndSettle();
    expect(extra, findsNothing);
    await gesture.moveBy(const Offset(0, -128));
    await tester.pumpAndSettle();
    expect(extra, findsOneWidget);
    final partialTop = tester.getTopLeft(find.byType(FluxSheetScaffold)).dy;
    await gesture.moveBy(const Offset(0, -140));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(extra, findsOneWidget);
    final sheet = tester.getRect(find.byType(FluxSheetScaffold));
    expect(sheet.top, inExclusiveRange(0, partialTop));
    expect(sheet.left, 0);
    expect(sheet.right, closeTo(center.dx * 2, .1));
    await tester.drag(title, const Offset(0, 264));
    await tester.pumpAndSettle();
    expect(tester.getCenter(title), center);
    bool checked() => tester
        .widget<FluxCheckboxRow>(
          find.ancestor(of: solved, matching: find.byType(FluxCheckboxRow)),
        )
        .value;
    expect(checked(), isTrue);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(checked(), isFalse);
    expect(tester.getCenter(title), center);
    await tester.tap(solved);
    await tester.pumpAndSettle();
    await tester.tap(_closeFilter);
    await tester.pumpAndSettle();
    expect(service.queries, isEmpty);
    expect(find.byType(SearchFilterPanel), findsNothing);
  });

  testWidgets('从预览拉下退出只关闭面板，重新打开不保留未提交的改动', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.pumpAndSettle();
    final open = find.byTooltip(S.current.search_advancedSearch);
    final solved = find.text(S.current.search_statusSolved);
    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.tap(solved);
    await tester.pumpAndSettle();
    await tester.drag(
      find.text(S.current.search_filterTopics),
      const Offset(0, 260),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SearchFilterPanel), findsNothing);
    expect(service.queries, isEmpty);
    await tester.tap(open);
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: solved,
      matching: find.byType(FluxCheckboxRow),
    );
    expect(tester.widget<FluxCheckboxRow>(row).value, isFalse);
  });

  testWidgets('高级筛选互斥切换时标记原位展开且不跳行，最近时间按草稿回显', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    await tester.pumpAndSettle();
    final edit = find.byTooltip(S.current.search_advancedSearch);
    final solved = find.text(S.current.search_statusSolved);
    final closed = find.text(S.current.search_statusClosed);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    await tester.tap(solved);
    await tester.pumpAndSettle();
    await _expandAdvanced(tester, closed);

    FluxChoiceChip choice(Finder label) => tester.widget<FluxChoiceChip>(
      find.ancestor(of: label, matching: find.byType(FluxChoiceChip)),
    );
    expect(solved, findsOneWidget);
    expect(choice(solved).selected, isTrue);
    expect(choice(solved).showCheckmark, isTrue);
    Rect bounds(Finder label) => tester.getRect(
      find.ancestor(of: label, matching: find.byType(FluxChoiceChip)),
    );
    final before = bounds(solved);
    final closedBefore = bounds(closed);
    await tester.tap(closed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final growth = bounds(closed).width - closedBefore.width;
    expect(growth, inExclusiveRange(0, FluxChoiceChip.checkmarkExtent));
    expect(before.width - bounds(solved).width, closeTo(growth, .01));
    expect(bounds(closed).top, closedBefore.top);
    expect(bounds(solved).top, before.top);
    await tester.pumpAndSettle();
    expect(choice(closed).selected, isTrue);
    expect(choice(solved).selected, isFalse);
    expect(
      bounds(closed).width,
      closeTo(closedBefore.width + FluxChoiceChip.checkmarkExtent, .01),
    );
    expect(
      bounds(solved).width,
      closeTo(before.width - FluxChoiceChip.checkmarkExtent, .01),
    );
    expect(bounds(closed).top, closedBefore.top);
    expect(bounds(solved).top, before.top);
    await tester.tap(closed);
    await tester.pumpAndSettle();
    expect(choice(closed).selected, isTrue);

    final week = find.text(S.current.search_lastWeek);
    bool selected(Finder label) => tester
        .widgetList<Semantics>(
          find.ancestor(of: label, matching: find.byType(Semantics)),
        )
        .any(
          (w) =>
              w.properties.selected == true &&
              w.properties.inMutuallyExclusiveGroup == true,
        );
    for (final option in [
      S.current.search_lastMonth,
      S.current.search_lastYear,
      S.current.search_lastWeek,
    ]) {
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
      expect(selected(find.text(option)), isTrue);
      expect(selected(find.text(S.current.search_noLimit)), isFalse);
      expect(find.text(S.current.search_custom), findsOneWidget);
    }
    expect(service.queries, isEmpty);
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries.single, startsWith('status:closed after:'));
    expect(service.queries.single, contains(' before:'));
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    final inside = find.descendant(
      of: find.byType(SearchFilterPanel),
      matching: week,
    );
    expect(selected(inside), isTrue);
    await tester.tap(find.text(S.current.common_reset));
    await tester.pumpAndSettle();
    expect(selected(find.text(S.current.search_noLimit)), isTrue);
    expect(selected(inside), isFalse);
    await tester.tap(_closeFilter);
    await tester.pumpAndSettle();
    expect(service.queries, hasLength(1));
  });

  testWidgets('应用独立筛选可直接搜索，移除唯一条件后恢复历史', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.search_statusSolved));
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, ['status:solved']);
    expect(service.pages, [1]);
    service.pending.single.complete(_result(blurbs: ['命中']));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPostCard), findsOneWidget);
    expect(find.byType(FluxBadge), findsNothing);
    expect(find.text(S.current.search_statusSolved), findsOneWidget);
    await tester.tap(find.text(S.current.search_statusSolved));
    await tester.pumpAndSettle();
    expect(find.byType(FluxBadge), findsNothing);
    expect(find.byType(SearchPostCard), findsNothing);
    expect(service.queries, ['status:solved']);
  });

  testWidgets('只搜标题等待关键词，书签可叠加和单独移除，手写条件不会重复', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service, currentUser: _user('reader'));
    await tester.pumpAndSettle();
    final title = find.text(S.current.search_titleOnly);
    final bookmarks = find.text(S.current.search_myBookmarks);
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    await tester.tap(title);
    await tester.pump();
    await tester.tap(bookmarks);
    await tester.pump();
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, isEmpty);
    await tester.pumpAndSettle();
    expect(service.queries, isEmpty);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.text(S.current.search_enterKeyword), findsOneWidget);
    expect(
      tester
          .widget<FluxButton>(findFluxButton(FluxButtonVariant.filled))
          .onPressed,
      isNull,
    );
    await _submit(tester, 'flutter');
    expect(service.queries, ['flutter in:bookmarks in:title']);
    service.pending.single.complete(_result(blurbs: ['命中']));
    await tester.pumpAndSettle();
    await tester.tap(bookmarks);
    await tester.pump();
    expect(service.queries.last, 'flutter in:title');
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();
    await _submit(tester, 'dart in:title');
    expect(service.queries.last, 'dart in:title');
    expect(service.aiQueries, isEmpty);
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), '编辑中');
    await tester.pump();
    await tester.tap(title);
    await tester.pump();
    expect(title, findsNothing);
    expect(service.queries, hasLength(3));
  });

  testWidgets('游客只显示站点开放的快捷操作和搜索技巧', (tester) async {
    PreloadedDataService().debugSeed(
      siteSettings: {'enable_mentions': false, 'tagging_enabled': false},
      loaded: true,
    );
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.pumpAndSettle();
    expect(find.byTooltip(S.current.search_byAuthor), findsNothing);
    expect(find.byTooltip(S.current.search_byCategory), findsOneWidget);
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_myBookmarks), findsNothing);
    await _expandAdvanced(tester, _categoryPicker);
    expect(
      find.descendant(
        of: find.byType(SearchFilterPanel),
        matching: find.text(S.current.search_tags),
      ),
      findsNothing,
    );
    expect(find.text(S.current.common_searchMore), findsNothing);
    await tester.ensureVisible(find.text(S.current.search_tips).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.search_tips).last);
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_byAuthor), findsNothing);
    expect(find.text(S.current.search_byTag), findsNothing);
    await tester.tap(find.text(S.current.search_byCategory));
    await tester.pumpAndSettle();
    expect(find.text('移动开发'), findsOneWidget);
    expect(find.text('dart'), findsNothing);
    expect(service.tags, isEmpty);
  });

  testWidgets('从筛选里插入作者保留勾选，可移除单项，补全提交前不搜索', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'dart');
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    final title = find.text(S.current.search_titleOnly);
    final bookmarks = find.text(S.current.search_myBookmarks);
    await tester.tap(title);
    await tester.tap(bookmarks);
    await tester.pumpAndSettle();
    await _chooseTip(tester, S.current.search_byAuthor);

    expect(find.byType(SearchFilterPanel), findsNothing);
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(field.controller!.text, 'dart @');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(title.hitTestable(), findsOneWidget);
    expect(bookmarks.hitTestable(), findsOneWidget);
    expect(service.queries, isEmpty);
    await tester.tap(bookmarks);
    await tester.pumpAndSettle();
    expect(bookmarks, findsNothing);
    expect(title, findsOneWidget);
    expect(field.controller!.text, 'dart @');
    await tester.tap(find.text('@me'));
    await tester.pump();
    expect(service.queries, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, ['dart @me in:title']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('结果页改筛选并插入技巧，删回原词提交会使用新条件', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await _submit(tester, 'flutter');
    service.pending.single.complete(_result(blurbs: ['旧结果']));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.search_titleOnly));
    await tester.pumpAndSettle();
    await _chooseTip(tester, S.current.search_byAuthor);
    expect(find.text(S.current.search_titleOnly), findsOneWidget);
    expect(service.queries, ['flutter']);
    await _submit(tester, 'flutter');
    expect(service.queries, ['flutter', 'flutter in:title']);
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('有历史记录仍提示作者，选我只补全草稿，提交后收起提示', (tester) async {
    _seedSite();
    final service = _SearchService()..recentSearchesResult = ['flutter'];
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    await tester.pumpAndSettle();
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(find.text(S.current.search_hintText), findsOneWidget);
    expect(S.current.search_hintText, contains('@'));
    expect(S.current.search_hintText, contains('#'));
    expect(find.text('flutter'), findsOneWidget);
    expect(find.text(S.current.search_byAuthor), findsNothing);
    await _chooseTip(tester, S.current.search_byAuthor);
    await tester.pump();
    expect(field.controller!.text, '@');
    expect(find.text(S.current.mention_searchHint), findsOneWidget);
    expect(service.authors, isEmpty);
    expect(
      tester.widget<SmartAvatar>(find.byType(SmartAvatar)).fallbackText,
      'alice',
    );
    await tester.tap(find.text('@me'));
    await tester.pump();
    expect(field.controller!.text, '@me ');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(service.queries, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, ['@me']);
    expect(find.text(S.current.search_tips), findsNothing);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('输入法组词时不发请求，作者联想防抖并忽略过时响应，替换保留后面的词', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    field.controller!.value = const TextEditingValue(
      text: '@pin',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 1, end: 4),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.authors, isEmpty);
    await tester.enterText(find.byType(FluxTextField), 'dart @a');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(FluxTextField), 'dart @al');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.authors.keys, ['al']);
    field.controller!.value = const TextEditingValue(
      text: 'dart @ali #dev',
      selection: TextSelection.collapsed(offset: 9),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    service.authors['ali']!.complete(
      const MentionSearchResult(
        users: [MentionUser(username: 'alice', name: '小艾')],
        groups: [],
      ),
    );
    await tester.pump();
    service.authors['al']!.complete(
      const MentionSearchResult(
        users: [MentionUser(username: 'alex')],
        groups: [],
      ),
    );
    await tester.pump();
    expect(find.text('@alex'), findsNothing);
    await tester.tap(find.text('小艾'));
    await tester.pump();
    expect(field.controller!.text, 'dart @alice #dev');
    expect(field.controller!.selection.baseOffset, 12);
    expect(service.queries, isEmpty);
    expect(field.focusNode!.hasFocus, isTrue);
  });

  testWidgets('分类和同名标签分开呈现，按子分类 slug 或标签名补全', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    await _chooseTip(tester, S.current.search_byCategory);
    await tester.pumpAndSettle();
    expect(find.text('移动开发'), findsOneWidget);
    expect(find.text('dart'), findsOneWidget);
    expect(service.tags, isEmpty);
    await tester.enterText(find.byType(FluxTextField), '安卓 #flu');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(service.tags, ['flu']);
    expect(find.text('flutter'), findsOneWidget);
    expect(find.text('#dev:flutter'), findsOneWidget);
    expect(find.text('tags:flutter'), findsOneWidget);
    await tester.tap(find.text('移动开发'));
    await tester.pump();
    expect(field.controller!.text, '安卓 #dev:flutter ');
    await tester.pump(const Duration(milliseconds: 400));
    service.suggestions['安卓 #dev:flutter']!.complete(const SearchSuggestions());
    await tester.pumpAndSettle();
    await _chooseTip(tester, S.current.search_byTag);
    await tester.pump();
    await tester.tap(find.text('dart'));
    await tester.pump();
    expect(field.controller!.text, '安卓 #dev:flutter tags:dart ');
    expect(service.queries, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, ['安卓 #dev:flutter tags:dart']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('游客的范围只给公开选项，裸条件和空标题提示继续输入，标题不混合语义搜索', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await _submit(tester, 'in:');
    await tester.pump();
    expect(service.queries, isEmpty);
    expect(find.text('in:bookmarks'), findsNothing);
    expect(find.text('in:seen'), findsNothing);
    await tester.tap(find.text(S.current.search_titleOnly));
    await tester.pump();
    expect(find.text(S.current.search_enterKeyword), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, isEmpty);
    await _submit(tester, 'in:title flutter');
    expect(service.queries, ['in:title flutter']);
    expect(service.aiQueries, isEmpty);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('登录后可以从范围选书签，用户查找失败仍能手动输入并搜索', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, currentUser: _user('bob'));
    await _chooseTip(tester, S.current.search_byScope);
    await tester.pump();
    expect(find.text('in:seen'), findsOneWidget);
    await tester.tap(find.text('in:bookmarks'));
    await tester.pump();
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(field.controller!.text, 'in:bookmarks ');
    await tester.enterText(find.byType(FluxTextField), 'in:bookmarks @alice');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    service.authors['alice']!.completeError(Exception('offline'));
    await tester.pump();
    expect(find.text(S.current.common_loadFailedTapRetry), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, ['in:bookmarks @alice']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('作者候选重试保留筛选和词中光标，不提交整页搜索', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(
      tester,
      service,
      currentUser: _user('bob'),
      initialFilter: const SearchFilter(titleOnly: true, bookmarksOnly: true),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    const draft = TextEditingValue(
      text: 'dart @AL #dev',
      selection: TextSelection.collapsed(offset: 8),
    );
    field.controller!.value = draft;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    service.authors['al']!.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.tap(retry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(retry, findsNothing);
    expect(field.controller!.value, draft);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(find.text(S.current.search_titleOnly), findsOneWidget);
    expect(find.text(S.current.search_myBookmarks), findsOneWidget);
    service.authors['al']!.complete(
      const MentionSearchResult(
        users: [MentionUser(username: 'alice', name: '小艾')],
        groups: [],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('小艾'));
    await tester.pump();
    expect(field.controller!.text, 'dart @alice #dev');
    expect(service.queries, isEmpty);
  });

  testWidgets('作者重试期间改词，旧响应不覆盖新词的无结果状态', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    final field = find.byType(FluxTextField);
    await tester.enterText(field, '@al');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    service.authors['al']!.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.tap(retry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final pending = service.authors['al']!;
    await tester.enterText(field, '@ben');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    service.authors['ben']!.complete(
      const MentionSearchResult(users: [], groups: []),
    );
    await tester.pump();
    pending.complete(
      const MentionSearchResult(
        users: [MentionUser(username: 'alice')],
        groups: [],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_noSuggestions), findsOneWidget);
    expect(retry, findsNothing);
    expect(find.text('@alice'), findsNothing);
    expect(service.queries, isEmpty);
  });

  testWidgets('标签联想失败优先保留本地匹配，没有候选时可重试当前标签', (tester) async {
    _seedSite();
    final service = _SearchService()..failTagSuggestions = true;
    await _pumpSearch(tester, service);
    final field = find.byType(FluxTextField);
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.enterText(field, 'tags:da');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('tags:dart'), findsOneWidget);
    expect(retry, findsNothing);
    await tester.enterText(field, 'tags:flu');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    service.failTagSuggestions = false;
    await tester.tap(retry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(service.tags, ['da', 'flu', 'flu']);
    expect(find.text('tags:flutter'), findsOneWidget);
    expect(retry, findsNothing);
    expect(service.queries, isEmpty);
  });

  testWidgets('手写状态与排序可按前缀选取，最新话题不被截成最新帖子', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(tester, service);
    await tester.enterText(find.byType(FluxTextField), 'flutter status:cl');
    await tester.pump();
    await tester.tap(find.text('status:closed'));
    await tester.pump();
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(field.controller!.text, 'flutter status:closed ');
    await tester.enterText(
      find.byType(FluxTextField),
      'flutter status:closed order:lat',
    );
    await tester.pump();
    await tester.tap(find.text('order:latest_topic'));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(service.queries, ['flutter status:closed order:latest_topic']);
    expect(field.controller!.text, 'flutter status:closed');
    expect(
      container.read(searchSettingsProvider).sortOrder,
      SearchSortOrder.latestTopic,
    );
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('最近搜索慢时最近浏览可先使用，清空关键词立即恢复已有标题', (tester) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      viewed: [_visitedTopic(56)],
    );
    expect(service.historyPages, isEmpty);
    final viewed = find.byKey(const ValueKey('search_recent_topic_56'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(viewed, findsOneWidget);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    service.recentPending.single.complete(['dart']);
    await tester.pumpAndSettle();
    expect(find.text('dart'), findsOneWidget);
    expect(viewed, findsOneWidget);

    await _submit(tester, 'flutter');
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(viewed, findsNothing);
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pump();
    expect(viewed, findsOneWidget);
    expect(service.historyPages, isEmpty);
  });

  testWidgets('本机最近浏览按打开顺序去重，显示三条，跳过私信并保留续读位置', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      onClose: () {},
      viewed: [for (var id = 56; id <= 59; id++) _visitedTopic(id)],
    );
    final visits = container.read(recentlyViewedTopicsProvider.notifier);
    final old = visits.record(_visitedTopic(56), postNumber: 1);
    visits.record(_visitedTopic(56), postNumber: 2);
    visits.record(_visitedTopic(60, private: true));
    old!(3);
    await tester.pumpAndSettle();
    final topics = container.read(recentlyViewedTopicsProvider);
    expect(topics.map((topic) => topic.id), [56, 59, 58, 57]);
    expect(topics.first.lastReadPostNumber, 2);
    Finder row(int id) => find.byKey(ValueKey('search_recent_topic_$id'));
    expect(
      tester.getTopLeft(row(56)).dy,
      lessThan(tester.getTopLeft(row(59)).dy),
    );
    expect(row(58), findsOneWidget);
    expect(row(57), findsNothing);
    expect(row(60), findsNothing);
    await tester.tap(find.text('旧电脑 56'));
    await tester.pump();
    final selected = container.read(selectedSearchProvider);
    expect(selected.topicId, 56);
    expect(selected.scrollToPostNumber, 2);
    expect(service.historyPages, isEmpty);
  });

  testWidgets('窄屏长标题最多两行，整行可点击，预览遵循设置', (tester) async {
    _seedSite();
    const title = '旧电脑升级记录，如何判断它还能不能继续用来做家庭服务器和相册备份';
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      onClose: () {},
      mockPrefs: {'pref_long_press_preview': false},
      viewed: [_visitedTopic(56).copyWith(title: title)],
    );
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 640));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('search_recent_topic_56'));
    final titleText = tester.renderObject<RenderParagraph>(find.text(title));
    expect(titleText.maxLines, 2);
    expect(titleText.didExceedMaxLines, isTrue);
    expect(tester.getSize(row).height, greaterThan(48));
    final ink = tester.widget<FluxPressable>(
      find.descendant(of: row, matching: find.byType(FluxPressable)),
    );
    expect(ink.onLongPress, isNull);
    expect(ink.onSecondaryTap, isNull);
    await tester.tapAt(tester.getTopRight(row) + const Offset(-4, 8));
    await tester.pump();
    expect(container.read(selectedSearchProvider).topicId, 56);
    expect(service.historyPages, isEmpty);
    expect(service.queries, isEmpty);
  });

  testWidgets('最近浏览跳过屏蔽作者并补足三行，不展示卡片和摘要', (tester) async {
    _seedSite();
    final service = _SearchService();
    final previousStyle = TopicCardStyleScope.current;
    addTearDown(() => TopicCardStyleScope.current = previousStyle);
    const style = TopicCardStyle(showExcerpt: true, allowExcerptFetch: true);
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      mockPrefs: {
        'pref_blocked_usernames': ['muted'],
        'pref_topic_card_style': style.toJsonString(),
      },
      viewed: [
        for (var id = 1; id <= 3; id++) _visitedTopic(id),
        _visitedTopic(4).copyWith(
          createdBy: TopicUser(id: 7, username: 'muted', avatarTemplate: ''),
        ),
      ],
    );
    container.invalidate(recentlyViewedTopicsProvider);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search_recent_topic_4')), findsNothing);
    expect(find.byKey(const ValueKey('search_recent_topic_1')), findsOneWidget);
    expect(find.text('旧电脑 1'), findsOneWidget);
    expect(find.text('旧电脑 2'), findsOneWidget);
    expect(find.text('旧电脑 3'), findsOneWidget);
    expect(find.byType(TopicExpandableExcerpt), findsNothing);
    expect(find.byType(PaintedTopicCard), findsNothing);
    expect(service.historyPages, isEmpty);
  });

  testWidgets('独立浏览历史照常分页和刷新，不会把服务端话题写入搜索', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      viewed: [_visitedTopic(56)],
    );
    expect(service.historyPages, isEmpty);
    final history = container.listen(browsingHistoryProvider, (_, _) {});
    addTearDown(history.close);
    await tester.pumpAndSettle();
    final notifier = container.read(browsingHistoryProvider.notifier);
    await notifier.loadMore();
    expect(history.read().requireValue.map((topic) => topic.id), [70, 71]);
    await notifier.refresh();
    await tester.pump();
    expect(service.historyPages, [0, 1, 0]);
    expect(
      find.byKey(const ValueKey('search_recent_topic_56')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('search_recent_topic_70')), findsNothing);
  });

  testWidgets('切换账号和登出清空最近浏览，旧页面迟到的楼层不能写回', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
    );
    final visits = container.read(recentlyViewedTopicsProvider.notifier);
    final save = visits.record(_visitedTopic(56));
    await tester.pumpAndSettle();
    final alice = find.byKey(const ValueKey('search_recent_topic_56'));
    final bob = find.byKey(const ValueKey('search_recent_topic_57'));
    expect(alice, findsOneWidget);
    final user = container.read(
      currentUserProvider.notifier,
    ) as _TestCurrentUserNotifier;
    user.switchUser(_user('bob'));
    await tester.pump();
    expect(alice, findsNothing);
    container
        .read(recentlyViewedTopicsProvider.notifier)
        .record(_visitedTopic(57));
    save!(2);
    await tester.pump();
    expect(bob, findsOneWidget);
    expect(alice, findsNothing);
    await container.read(recentlyViewedTopicsProvider.notifier).clearCache();
    user.switchUser(null);
    await tester.pump();
    expect(bob, findsNothing);
    final prefs = container.read(sharedPreferencesProvider);
    expect(prefs.containsKey('recently_viewed_topics_v1'), isFalse);
    container
        .read(recentlyViewedTopicsProvider.notifier)
        .record(_visitedTopic(58));
    expect(container.read(recentlyViewedTopicsProvider), isEmpty);
    expect(service.historyPages, isEmpty);
  });

  testWidgets('本机浏览缓存损坏时不触发网络回退，下次访问可以恢复', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      mockPrefs: {'recently_viewed_topics_v1': '{'},
    );
    expect(container.read(recentlyViewedTopicsProvider), isEmpty);
    container
        .read(recentlyViewedTopicsProvider.notifier)
        .record(_visitedTopic(56));
    container.invalidate(recentlyViewedTopicsProvider);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('search_recent_topic_56')),
      findsOneWidget,
    );
    expect(service.historyPages, isEmpty);
  });

  testWidgets('首次无缓存冷加载历史记录：不阻塞聚焦，300ms 前不闪骨架，慢请求才现轻量占位', (tester) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(tester, service, currentUser: _user('alice'));

    // 首帧即发出静默拉取，但绝不放全屏 FluxSpinner，也不延迟普通入场聚焦
    expect(service.recentFetchCount, 1);
    expect(find.byType(FluxSpinner), findsNothing);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    // 200ms 时仍保持清爽，不闪骨架
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(RecentSearchesSkeleton), findsNothing);

    // 超过 300ms 仍未返回，显示轻量历史占位骨架
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(RecentSearchesSkeleton), findsOneWidget);

    // 数据返回后立即卸载骨架并展示历史记录
    service.recentPending.single.complete(['flutter', 'riverpod']);
    await tester.pump();
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    expect(find.text('flutter'), findsOneWidget);
    expect(find.text('riverpod'), findsOneWidget);
  });

  testWidgets('有本地缓存时首帧直出历史记录，后台静默刷新，失败保留缓存', (tester) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
      mockPrefs: {
        'recent_searches_cache_username': 'alice',
        'recent_searches_cache': ['cached_term'],
      },
    );

    // 首帧直接展示缓存，无骨架也无全屏转圈
    expect(find.text('cached_term'), findsOneWidget);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    expect(find.byType(FluxSpinner), findsNothing);
    expect(service.recentFetchCount, 1);

    // 即使超过 300ms 后台静默刷新未回来，也保持原缓存不切骨架
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('cached_term'), findsOneWidget);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);

    // 后台刷新失败：保留缓存不被抹空
    service.recentPending.single.completeError(StateError('timeout'));
    await tester.pump();
    expect(find.text('cached_term'), findsOneWidget);
  });

  testWidgets('带 initialQuery 进入后清空搜索词不会卡死 loading，能正常显示历史或空态', (tester) async {
    _seedSite();
    final service = _SearchService()..recentSearchesResult = ['dart'];
    await _pumpSearch(
      tester,
      service,
      initialQuery: '@alice',
      currentUser: _user('alice'),
    );

    // 点输入框清除按钮回到空态
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pump();
    await tester.pump();

    expect(find.byType(FluxSpinner), findsNothing);
    expect(find.text('dart'), findsOneWidget);
  });

  testWidgets('已有结果时切换排序：保留排序栏、下方切骨架屏且无顶部进度条，新 AI 不提前覆盖', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service, currentUser: _user('alice'));

    await _submit(tester, 'flutter');
    // 首次搜索：仅展示骨架屏，无顶部线性进度条
    expect(find.byType(SearchListSkeleton), findsOneWidget);
    expect(find.byType(FluxLinearProgress), findsNothing);

    service.pending[0].complete(_result(blurbs: ['first result']));
    await tester.pump();
    service.aiPending.single.complete(_result());
    await tester.pump();
    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(find.byType(SearchPostCard), findsOneWidget);

    // 切换排序为最新帖子
    await tester.tap(find.byType(FluxDropdown<SearchSortOrder>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最新帖子').last);
    await tester.pump();

    // 保留排序栏不动，下方切换为骨架屏，不显示顶部进度条
    expect(find.byType(FluxDropdown<SearchSortOrder>), findsOneWidget);
    expect(find.byType(SearchListSkeleton), findsOneWidget);
    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.byType(FluxLinearProgress), findsNothing);

    // 新排序结果到达后替换为新列表
    service.pending[1].complete(_result(blurbs: ['latest result']));
    await tester.pump();
    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(
      tester
          .widget<SearchPostCard>(find.byType(SearchPostCard).first)
          .post
          .blurb,
      'latest result',
    );

    await tester.pumpAndSettle();
    // 再切回相关性：若新一轮 AI 先于标准结果返回，不应在骨架屏期间提前跳出旧列表
    await tester.tap(find.byType(FluxDropdown<SearchSortOrder>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('相关性').last);
    await tester.pump();

    expect(service.aiPending, hasLength(2));
    service.aiPending[1].complete(
      SearchResult.fromJson({
        'posts': [
          {
            'id': 99,
            'username': 'ai_author',
            'blurb': 'ai early result',
            'topic_id': 99,
          },
        ],
        'topics': [
          {'id': 99, 'title': 'AI Topic'},
        ],
        'grouped_search_result': {'more_full_page_results': false},
      }),
    );
    await tester.pump();
    // 标准结果未到时仍保留排序栏 + 骨架屏
    expect(find.byType(FluxDropdown<SearchSortOrder>), findsOneWidget);
    expect(find.byType(SearchListSkeleton), findsOneWidget);

    // 标准结果到达后再一起融合呈现
    service.pending[2].complete(
      SearchResult.fromJson({
        'posts': [
          {
            'id': 100,
            'username': 'std_author',
            'blurb': 'std relevance result',
            'topic_id': 100,
          },
        ],
        'topics': [
          {'id': 100, 'title': 'Std Topic'},
        ],
        'grouped_search_result': {'more_full_page_results': false},
      }),
    );
    await tester.pump();
    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(find.byType(SearchPostCard), findsNWidgets(2));
  });

  void usePhoneDisplay(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = const Size(390, 844);
    addTearDown(tester.view.display.reset);
  }

  testWidgets('手机搜索的骨架、预热和命中共用独立卡片，长按不包含卡片间距', (tester) async {
    _seedSite();
    usePhoneDisplay(tester);
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: 'Dart');
    final dividers = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.foregroundPainter is TopicDividerPainter,
    );
    final skeleton = find.byType(SearchListSkeleton);
    final boxes = find.descendant(
      of: skeleton,
      matching: find.byType(SkeletonBox),
    );
    final placeholder = tester.getRect(boxes.first);
    expect(placeholder.left, 24);
    expect(dividers, findsNothing);
    service.pending.single.complete(
      _result(
        blurbs: ['<span class="search-highlight">Dart</span> 摘要', '第二条'],
        usernames: ['dart'],
      ),
    );
    await tester.pumpAndSettle();
    final cards = find.byType(PaintedTopicCard);
    final first = tester.widget<PaintedTopicCard>(cards.first).layout;
    expect(first.appearance.continuous, isFalse);
    expect(first.appearance.gap, 6);
    expect(first.appearance.radius, 16);
    expect(first.excerpt, isNotNull);
    final rect = tester.getRect(cards.first);
    expect(rect.left + first.titleOffset.dx, placeholder.left);
    expect(rect.left + first.excerptOffset.dx, placeholder.left);
    final visibleCard = rect.topLeft & Size(rect.width, first.contentHeight);
    expect(
      visibleCard.bottom + first.appearance.gap,
      tester.getRect(cards.last).top,
    );
    expect(dividers, findsNothing);
    final warm = find.byType(CardPrewarmScope<SearchPost>);
    final scope = tester.widget<CardPrewarmScope<SearchPost>>(warm);
    expect(
      scope.warmItem(tester.element(warm), scope.items.first),
      same(first),
    );

    await tester.longPress(cards.first);
    await tester.pumpAndSettle();
    final shell = tester.widget<MorphingDialogShell>(
      find.byType(MorphingDialogShell),
    );
    expect(shell.source!.rect, visibleCard);
    expect(shell.anchorRadius, first.appearance.radius);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    expect(service.queries, ['Dart']);
    expect(tester.getRect(cards.first), rect);
    expect(dividers, findsNothing);
  });

  for (final (mode, desktop, width, embedded) in [
    ('手机', false, 390.0, false),
    ('窄桌面', true, 390.0, false),
    ('宽桌面单栏', true, 1200.0, true),
    ('桌面双栏', true, 1380.0, false),
  ]) {
    testWidgets('$mode搜索中骨架、用户与帖子卡片共用居中宽度和内容边距', (tester) async {
      _seedSite();
      PlatformUtils.debugDesktopOverride = desktop;
      final size = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final service = _SearchService();
      final container = await _pumpSearch(
        tester,
        service,
        initialQuery: 'Dart',
        size: size,
        onClose: embedded ? () {} : null,
      );
      final dividers = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.foregroundPainter is TopicDividerPainter,
      );
      final skeleton = tester.getRect(find.byType(FeedCardFrame).first);
      service.pending.single.complete(
        _result(
          blurbs: ['命中帖子', '第二条'],
          usernames: ['dartDev', 'dartTeam'],
        ),
      );
      await tester.pumpAndSettle();
      Finder row(String name) => find.ancestor(
        of: find.text(name),
        matching: find.byType(TopicCardInteractiveSurface),
      );
      final first = row('dartDev');
      final second = row('dartTeam');
      final pane = tester.getRect(find.byType(SearchPostPrewarmScope));
      if (width > Breakpoints.maxContentWidth) {
        expect(pane.width, embedded ? width : lessThan(width));
      }
      final posts = find.byType(PaintedTopicCard);
      final post = tester.getRect(posts.first);
      final result = tester.widget<PaintedTopicCard>(posts.first).layout;
      expect(post.center.dx, pane.center.dx);
      expect(
        post.width,
        (pane.width - 24).clamp(0.0, Breakpoints.maxContentWidth),
      );
      expect(result.appearance.continuous, isFalse);
      expect(result.layoutWidth, post.width);
      final warm = find.byType(CardPrewarmScope<SearchPost>);
      final scope = tester.widget<CardPrewarmScope<SearchPost>>(warm);
      expect(
        scope.warmItem(tester.element(warm), scope.items.first),
        same(result),
      );
      final avatar = find.descendant(
        of: first,
        matching: find.byType(SmartAvatar),
      );
      final cards = find.ancestor(
        of: first,
        matching: find.byType(FeedCardFrame),
      );
      expect(
        find.descendant(
          of: first,
          matching: findAppIcon(AppIcons.chevronRight),
        ),
        findsOneWidget,
      );
      expect(cards, findsOneWidget);
      final header = tester.getRect(find.text(S.current.search_users));
      expect(header.left, post.left + result.appearance.horizontalPadding);
      expect(tester.getRect(avatar).left, header.left);
      expect(
        header.left + tester.widget<FeedCardFrame>(cards).leadingWidth,
        tester.getTopLeft(find.text('dartDev')).dx,
      );
      expect(
        tester.getRect(first).bottom + result.appearance.gap,
        tester.getRect(second).top,
      );
      expect(dividers, findsNothing);
      for (final bounds in [
        skeleton,
        tester.getRect(cards),
        tester.getRect(first),
      ]) {
        expect(bounds.left, post.left);
        expect(bounds.right, post.right);
      }
      expect(service.queries, ['Dart']);
      await tester.tap(first);
      if (embedded || pane.width < width) {
        expect(container.read(selectedSearchProvider).username, 'dartDev');
      } else {
        expect(navigatorKey.currentState!.canPop(), isTrue);
      }
    });
  }

  Future<_SearchService> openCapsule(
    WidgetTester tester, {
    SearchFilter? initialFilter,
    WidgetBuilder? wallpaper,
    bool collapsed = false,
    bool fullscreenSwipeBack = false,
  }) async {
    _seedSite();
    usePhoneDisplay(tester);
    final sourceProgress = ProxyAnimation(kAlwaysDismissedAnimation);
    final service = _SearchService();
    SharedPreferences.setMockInitialValues({
      'pref_fullscreen_swipe_back': fullscreenSwipeBack,
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(service),
        categoriesProvider.overrideWith((ref) async => []),
        tagsProvider.overrideWith((ref) async => ['flutter']),
        currentUserProvider.overrideWith(
          () => _TestCurrentUserNotifier(_user('alice')),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            builder: (context, child) => PageBackgroundScope(
              backgroundBuilder: wallpaper,
              child: child!,
            ),
            home: FluxScaffold(
              body: Builder(
                builder: (context) => Padding(
                  padding: collapsed
                      ? const EdgeInsets.fromLTRB(302, 4, 48, 0)
                      : const EdgeInsets.fromLTRB(12, 52, 12, 0),
                  child: SizedBox(
                    height: 40,
                    child: SearchCapsuleSource(
                      capsule: collapsed
                          ? const SearchCapsule(
                              hintOpacity: 0,
                              iconLeftPadding: 8,
                              iconSize: 24,
                              backgroundOpacity: 0,
                            )
                          : const SearchCapsule(),
                      progress: sourceProgress,
                      onOpen: (origin) async {
                        final route = SearchCapsuleRoute(
                          context,
                          origin: origin,
                          initialFilter: initialFilter,
                        );
                        Navigator.of(context).push(route);
                        sourceProgress.parent = route.progress;
                        await route.completed;
                        sourceProgress.parent = kAlwaysDismissedAnimation;
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final editor = collapsed
        ? null
        : tester.state<EditableTextState>(find.byType(EditableText));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SearchCapsule)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final pressed = tester.getRect(find.byType(SearchCapsule));
    await gesture.up();
    await tester.pump();
    await tester.pump();
    if (!collapsed) {
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editor),
      );
    }
    if (!collapsed &&
        !isReducedMotionEnabled(tester.element(find.byType(SearchPage)))) {
      expect(pressed.width, 366);
      final flight = tester.getRect(find.byType(FluxInputShell));
      expect(flight.left, closeTo(pressed.left, 0.1));
      expect(flight.right, closeTo(pressed.right, 0.1));
    }
    return service;
  }

  testWidgets('重新打开首页搜索，首帧从本机恢复最近浏览，全程不请求浏览历史', (tester) async {
    final service = await openCapsule(tester);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchPage)),
      listen: false,
    );
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsNothing);
    container
        .read(recentlyViewedTopicsProvider.notifier)
        .record(_visitedTopic(56));
    container.invalidate(recentlyViewedTopicsProvider);
    final viewed = find.byKey(const ValueKey('search_recent_topic_56'));
    await tester.tap(find.byType(SearchCapsule));
    await tester.pump();
    // 离屏测量首帧就应拿到本机标题。
    expect(
      find.byKey(const ValueKey('search_recent_topic_56'), skipOffstage: false),
      findsOneWidget,
    );
    await tester.pump();
    expect(viewed, findsOneWidget);
    expect(service.historyPages, isEmpty);
    await tester.pumpAndSettle();
  });

  testWidgets('分类搜索不足一屏时自动续页，沿用分类条件，移除分类回到历史', (tester) async {
    final service = await openCapsule(
      tester,
      initialFilter: const SearchFilter(
        categoryId: 2,
        categoryName: '开发',
        categorySlug: 'dev',
      ),
    );
    await tester.pumpAndSettle();
    expect(service.queries, isEmpty);
    await tester.tap(find.byTooltip(S.current.search_searchTopics));
    await tester.pump();
    expect(service.queries, ['#dev']);
    service.pending.single.complete(
      _result(blurbs: ['首条'], hasMorePosts: true),
    );
    await tester.pump();
    expect(service.queries, ['#dev', '#dev']);
    expect(service.pages, [1, 2]);
    service.pending.last.complete(_result(blurbs: ['第二条']));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPostCard), findsNWidgets(2));
    await tester.tap(find.text('开发'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.byType(ActiveSearchFiltersBar), findsNothing);
  });

  testWidgets('搜索框空白、输入和清空后光标始终垂直居中', (tester) async {
    _seedSite();
    await _pumpSearch(tester, _SearchService(), onClose: () {});
    await tester.pumpAndSettle();
    final centerY = tester.getCenter(find.byType(FluxInputShell)).dy;

    double caretY() {
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      final render = editable.renderEditable;
      final caret = render.getLocalRectForCaret(
        editable.widget.controller.selection.extent,
      );
      return render.localToGlobal(caret.center).dy;
    }

    final empty = caretY();
    await tester.enterText(find.byType(FluxTextField), '搜');
    await tester.pump();
    final filled = caretY();
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pumpAndSettle();
    expect([empty, filled, caretY()], everyElement(closeTo(centerY, 0.5)));
  }, variant: TargetPlatformVariant.all());

  testWidgets('右上关闭始终退出，只有输入后才出现框内清空且点后继续输入', (tester) async {
    await openCapsule(tester);
    await tester.pumpAndSettle();
    final bar = find.byType(FluxPageBar);
    final field = find.byType(FluxInputShell);
    final back = find.byTooltip(S.current.common_close);
    expect(find.descendant(of: bar, matching: back), findsOneWidget);
    expect(findAppIcon(AppIcons.back), findsNothing);
    expect(findAppIcon(AppIcons.close), findsOneWidget);
    final clear = find.byTooltip(S.current.common_clear);
    expect(tester.getRect(field), const Rect.fromLTWH(12, 6, 310, 48));
    final button = tester.getRect(back);
    expect(button, const Rect.fromLTWH(330, 6, 48, 48));
    expect(button.left - tester.getRect(field).right, 8);
    expect(tester.widget<FluxPageBar>(bar).mode, FluxPageBarMode.search);
    expect(clear, findsNothing);
    expect(
      find.descendant(of: bar, matching: findAppIcon(AppIcons.magnifier)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: findAppIcon(AppIcons.tune)),
      findsNothing,
    );
    final before = tester.getCenter(back);
    await tester.enterText(find.byType(FluxTextField), 'flutter');
    await tester.pump();
    expect(find.descendant(of: field, matching: clear), findsOneWidget);
    expect(tester.getCenter(back), before);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxTextField>(find.byType(FluxTextField)).controller!.text,
      isEmpty,
    );
    expect(clear, findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(FluxTextField), 'dart');
    await tester.pump();
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsNothing);
    expect(find.byType(SearchCapsule), findsOneWidget);
  });

  testWidgets('嵌入搜索页通过宿主关闭，不退出所在路由', (tester) async {
    _seedSite();
    var closes = 0;
    await _pumpSearch(tester, _SearchService(), onClose: () => closes++);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(AppBackButton));
    await tester.pumpAndSettle();
    expect(closes, 1);
    expect(find.byType(SearchPage), findsOneWidget);
  });

  testWidgets('长按历史词或点联想箭头只填词，收起键盘后可直接提交，删空回到历史', (tester) async {
    _seedSite();
    final service = _SearchService()
      ..recentSearchesResult = ['flutter', 'dart', 'Flutter web'];
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    await tester.pumpAndSettle();
    final edit = find.byTooltip(S.current.search_advancedSearch);
    final recent = find.text(S.current.search_recentSearches);
    expect(tester.getCenter(edit).dy, greaterThan(tester.getCenter(recent).dy));
    expect(find.byType(SearchChip), findsNWidgets(3));
    expect(findAppIcon(AppIcons.useSearchTerm), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('recent_searches_list')),
        matching: find.byType(FluxDivider),
      ),
      findsNothing,
    );
    expect(find.byType(ActiveSearchFiltersBar), findsNothing);
    await tester.longPress(find.widgetWithText(SearchChip, 'flutter'));
    await tester.pump();
    final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
    expect(field.controller!.text, 'flutter');
    expect(
      field.controller!.selection,
      const TextSelection.collapsed(offset: 7),
    );
    expect(service.queries, isEmpty);
    expect(find.text('dart'), findsNothing);
    expect(find.text('Flutter web'), findsOneWidget);
    expect(findAppIcon(AppIcons.history), findsOneWidget);
    await tester.tap(findAppIcon(AppIcons.useSearchTerm));
    await tester.pump();
    expect(field.controller!.text, 'Flutter web');
    expect(service.queries, isEmpty);
    field.focusNode!.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_searchTopics));
    await tester.pump();
    expect(service.queries, hasLength(1));
    service.pending.single.complete(_result(blurbs: ['first']));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(edit).dy,
      closeTo(
        tester.getCenter(find.byType(FluxDropdown<SearchSortOrder>)).dy,
        1,
      ),
    );
    expect(find.byType(SearchPostCard), findsOneWidget);
    await tester.enterText(find.byType(FluxTextField), 'flutter2');
    await tester.pump();
    expect(find.byType(SearchPostCard), findsNothing);
    expect(
      find.byTooltip(S.current.search_searchTopics).hitTestable(),
      findsOneWidget,
    );
    await tester.enterText(find.byType(FluxTextField), '');
    await tester.pumpAndSettle();
    expect(recent, findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.byType(SearchPostCard), findsNothing);
  });

  testWidgets('编辑中取消筛选恢复焦点和直达建议，保留关键词和选区', (tester) async {
    final service = await openCapsule(tester);
    await tester.pumpAndSettle();
    final field = find.byType(FluxTextField);
    await tester.enterText(field, 'flutter');
    await tester.pump();
    final controller = tester.widget<FluxTextField>(field).controller!;
    final value = controller.value;
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    expect(service.suggestions, isEmpty);
    await tester.tap(_closeFilter);
    await tester.pumpAndSettle();
    expect(controller.value, value);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.suggestions.keys, ['flutter']);
    service.suggestions['flutter']!.complete(
      SearchSuggestions.fromJson({
        'tags': ['flutter-dev'],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('flutter-dev'), findsOneWidget);
    expect(service.queries, isEmpty);
  });

  testWidgets('先改关键词再应用筛选，提交新关键词且不重复请求', (tester) async {
    final service = await openCapsule(tester);
    await tester.pumpAndSettle();
    await _submit(tester, 'old');
    service.pending.first.complete(_result(blurbs: ['first']));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'new');
    await tester.pump();
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.search_statusSolved));
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, hasLength(2));
    expect(service.queries.last, startsWith('new '));
    expect(service.queries.last, contains('status:solved'));
    service.pending.last.complete(_result(blurbs: ['second']));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('应用面板条件后，标准搜索和语义搜索共用同一条查询', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.enterText(find.byType(FluxTextField), 'flutter @alice ');
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    await _expandAdvanced(tester, find.text(S.current.search_statusClosed));
    await tester.tap(find.text(S.current.search_statusClosed));
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, ['flutter @alice status:closed']);
    expect(service.aiQueries, service.queries);
    service.pending.single.complete(_result());
    service.aiPending.single.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('半屏收起高级条件，再次点按直接展开并保留筛选', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.enterText(find.byType(FluxTextField), 'flux ');
    await tester.tap(find.byTooltip(S.current.search_advancedSearch));
    await tester.pumpAndSettle();
    final header = find.text(S.current.search_filterTopics);
    final row = find.text(S.current.search_advancedSearch);
    final option = find.text(S.current.search_statusClosed);
    final rest = tester.getCenter(header);
    await _expandAdvanced(tester, option);
    await tester.tap(option);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(tester.getCenter(header), rest);
    expect(row.hitTestable(), findsOneWidget);
    expect(find.byType(FluxChoiceChip), findsNothing);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(tester.getCenter(header).dy, lessThan(rest.dy));
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, ['flux status:closed']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(find.byType(SearchFilterPanel), findsNothing);
  });

  testWidgets('窄屏大字号可按需展开范围，键盘弹出时仍可选取最后一项', (tester) async {
    _seedSite();
    await _pumpSearch(tester, _SearchService(), currentUser: _user('alice'));
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 600));
    tester.view.viewInsets = FakeViewPadding(
      bottom: 300 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await _chooseTip(tester, S.current.search_byScope);
    await tester.pump();
    final suggestions = find.byType(ListView);
    await tester.drag(suggestions, const Offset(0, -360));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('in:seen')).bottom, lessThan(300));
    await tester.tap(find.text('in:seen'));
    await tester.pump();
    expect(
      tester.widget<FluxTextField>(find.byType(FluxTextField)).controller!.text,
      'in:seen ',
    );
  });

  testWidgets('语义搜索只在筛选内设置，取消不生效，单独切换复用当前搜索结果', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    final container = await _pumpSearch(tester, service);
    await _submit(tester, 'flutter');
    service.pending.single.complete(_result(blurbs: ['原始结果']));
    await tester.pump();
    service.aiPending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(find.byType(FluxSwitch), findsNothing);
    final filter = find.byTooltip(S.current.search_advancedSearch);
    final option = find.text(S.current.search_aiSearch);
    for (final apply in [false, true]) {
      await tester.tap(filter);
      await tester.pumpAndSettle();
      await _expandAdvanced(tester, option);
      expect(
        tester.widget<FluxSwitchRow>(find.byType(FluxSwitchRow)).value,
        isTrue,
      );
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(container.read(searchSettingsProvider).aiSearchEnabled, isTrue);
      await tester.tap(
        apply ? find.text(S.current.search_applyFilter) : _closeFilter,
      );
      await tester.pumpAndSettle();
      expect(container.read(searchSettingsProvider).aiSearchEnabled, !apply);
      expect(service.queries, ['flutter']);
      expect(find.byType(SearchPostCard), findsOneWidget);
    }
    await _submit(tester, 'dart');
    expect(service.aiQueries, ['flutter']);
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();
  });

  testWidgets('修改已提交的关键词后，旧帖和旧计数都不再占着列表，改回可继续浏览', (tester) async {
    _seedSite();
    usePhoneDisplay(tester);
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: 'Flutter');
    service.pending.single.complete(
      _result(blurbs: List.generate(24, (i) => '第 $i 项')),
    );
    await tester.pumpAndSettle();
    final bar = find.byType(FluxPageBar);
    final blur = find.descendant(
      of: bar,
      matching: find.byType(BackdropFilter),
    );
    double highlight() => FluxBarSurface.edgeProgressOf(
      tester.element(find.byType(FluxInputShell)),
    );
    expect(blur, findsNothing);
    expect(highlight(), 0);
    final list = find.byType(ListView);
    expect(tester.getRect(list).top, lessThan(tester.getRect(bar).bottom));
    expect(
      tester.getRect(find.byType(SearchPostCard).first).top,
      greaterThanOrEqualTo(tester.getRect(bar).bottom),
    );
    expect(
      tester.getRect(find.byType(FluxDropdown<SearchSortOrder>)).top,
      greaterThan(tester.getRect(list).bottom - 1),
    );
    final controller = tester.widget<ListView>(list).controller!;
    controller.jumpTo(380);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(blur, findsOneWidget);
    expect(highlight(), 1);
    final position = controller.offset;
    final field = find.byType(FluxTextField);
    await tester.enterText(field, 'Flutter web');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(blur, findsNothing);
    expect(highlight(), 0);
    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.text(S.current.search_resultCount(24, '')), findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(field, 'Flutter');
    await tester.pumpAndSettle();
    expect(find.byType(SearchPostCard).hitTestable(), findsWidgets);
    expect(tester.widget<ListView>(list).controller!.offset, position);
    expect(blur, findsOneWidget);
    expect(highlight(), 1);
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(highlight(), 0);
    expect(service.queries, ['Flutter']);
  });

  testWidgets('输入时不截走正在点的历史记录，选中后只搜一次', (tester) async {
    _seedSite();
    final service = _SearchService()
      ..recentSearchesResult = ['Flutter Web', 'Flutter', 'Dart'];
    await _pumpSearch(tester, service, currentUser: _user('alice'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'Flu');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 390));
    final item = find.text('Flutter Web');
    final pointer = await tester.startGesture(tester.getCenter(item));
    await tester.pump(const Duration(milliseconds: 80));
    service.suggestions['Flu']!.complete(
      SearchSuggestions.fromJson({
        'tags': ['flutter'],
      }),
    );
    await tester.pump();
    await pointer.up();
    await tester.pump();
    expect(service.queries, ['Flutter Web']);
    expect(tester.testTextInput.isVisible, isFalse);
    service.pending.single.complete(_result(blurbs: ['完整结果']));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPostCard).hitTestable(), findsOneWidget);
  });

  testWidgets('普通用户联想和 @ 作者补全都显示接口返回的头像', (tester) async {
    _seedSite();
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    const user = {
      'id': 42,
      'username': 'alice',
      'name': 'Alice',
      'avatar_template': 'https://example.com/alice/{size}.png',
    };
    const url = 'https://example.com/alice/96.png';
    final key = await const ResizeImage(
      BlobImageProvider(url, bucket: BlobImageCache.avatarBucket),
      width: 76,
      height: 76,
      policy: ResizeImagePolicy.fit,
    ).obtainKey(ImageConfiguration.empty);
    final pixels = (await tester.runAsync(
      () => createTestImage(width: 96, height: 96, cache: false),
    ))!;
    tester.binding.imageCache.putIfAbsent(
      key,
      () =>
          OneFrameImageStreamCompleter(Future.value(ImageInfo(image: pixels))),
    );
    addTearDown(() => tester.binding.imageCache.evict(key));
    final service = _SearchService();
    await _pumpSearch(tester, service);
    final input = find.byType(FluxTextField);
    final avatar = find.byType(SmartAvatar);
    void expectAvatar() {
      expect(find.text(user['name']! as String), findsOneWidget);
      expect(find.text('@alice'), findsOneWidget);
      expect(tester.widget<SmartAvatar>(avatar).imageUrl, url);
      final image = find.descendant(
        of: avatar,
        matching: find.byType(RawImage),
      );
      expect(tester.widget<RawImage>(image).image, isNotNull);
    }

    await tester.enterText(input, 'ali');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    service.suggestions['ali']!.complete(
      SearchSuggestions.fromJson({
        'users': [user],
      }),
    );
    await tester.pumpAndSettle();
    expectAvatar();
    await tester.enterText(input, '@ali');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    service.authors['ali']!.complete(
      MentionSearchResult.fromJson({
        'users': [user],
      }),
    );
    await tester.pumpAndSettle();
    expectAvatar();
    await tester.tap(avatar);
    await tester.pump();
    expect(tester.widget<FluxTextField>(input).controller!.text, '@alice ');
    expect(service.queries, isEmpty);
  });

  testWidgets('窄屏大字号下同类建议相邻，直达用户不触发搜帖或写入历史', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(
      tester,
      service,
      currentUser: _user('reader'),
      onClose: () {},
      mockPrefs: {
        'pref_blocked_usernames': ['blocked'],
      },
    );
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 640));
    tester.view.viewInsets = FakeViewPadding(
      bottom: 300 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'flutter');
    await tester.pump();
    final search = find.byTooltip(S.current.search_searchTopics);
    final position = tester.getRect(search);
    await tester.pump(const Duration(milliseconds: 400));
    service.suggestions['flutter']!.complete(
      SearchSuggestions.fromJson({
        'categories': [
          {'id': 3, 'name': '移动开发', 'slug': 'flutter'},
          {'id': 4, 'name': '第二个分类', 'slug': 'flutter-web'},
        ],
        'tags': [
          {'id': 8, 'name': 'flutter-web'},
        ],
        'users': [
          {'id': 10, 'username': 'Blocked'},
          {'id': 11, 'username': 'flutter_dev'},
        ],
        'groups': [
          {'id': 2, 'name': 'flutter-group', 'full_name': '移动开发者交流群'},
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_tips), findsNothing);
    expect(find.text(S.current.search_categoriesAndTags), findsOneWidget);
    expect(find.text(S.current.search_usersAndGroups), findsOneWidget);
    expect(find.byType(SearchChip), findsNWidgets(3));
    for (final type in [S.current.search_category, S.current.search_tags]) {
      expect(find.text(type), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is AppIcon && w.semanticLabel == type),
        findsWidgets,
      );
    }
    expect(tester.getRect(search), position);
    expect(search.hitTestable(), findsOneWidget);
    final names = [
      '移动开发',
      '第二个分类',
      'flutter-web',
      S.current.search_usersAndGroups,
    ];
    final tops = names.map((s) => tester.getTopLeft(find.text(s)).dy).toList();
    expect(tops, orderedEquals([...tops]..sort()));
    expect(position.bottom, lessThanOrEqualTo(340));
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.drag(find.byType(ListView), const Offset(0, -360));
    await tester.pumpAndSettle();
    final avatar = find.byType(SmartAvatar);
    expect(avatar, findsOneWidget);
    expect(
      find.descendant(of: avatar, matching: find.text('F')),
      findsOneWidget,
    );
    expect(find.text(S.current.search_users), findsNothing);
    expect(find.bySemanticsLabel(RegExp(S.current.search_users)), findsWidgets);
    expect(find.text('Blocked'), findsNothing);
    expect(find.text('flutter_dev'), findsOneWidget);
    expect(tester.getRect(search), position);
    final group = find.text(S.current.search_groupHandle('flutter-group'));
    expect(group, findsOneWidget);
    expect(
      tester.getTopLeft(group).dy,
      greaterThan(tester.getBottomLeft(avatar).dy),
    );
    expect(tester.getBottomLeft(group).dy, lessThan(position.top));
    expect(avatar.hitTestable(), findsOneWidget);
    await tester.tap(avatar);
    await tester.pump();
    expect(container.read(selectedSearchProvider).username, 'flutter_dev');
    expect(tester.testTextInput.isVisible, isFalse);
    expect(service.queries, isEmpty);
    expect(container.read(recentSearchesProvider).items, isEmpty);
  });

  testWidgets('自动翻页失败时保留已加载话题，原地重试只补失败的页', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await _submit(tester, 'flutter');
    service.pending.single.complete(
      _result(blurbs: List.generate(20, (i) => '内容 $i'), hasMorePosts: true),
    );
    service.aiPending.single.complete(_result());
    await tester.pumpAndSettle();
    await _scrollToBottom(tester);
    expect(service.pages, [1, 2]);
    expect(find.byType(SearchPostCard).hitTestable(), findsWidgets);
    expect(find.byType(FluxSpinner), findsOneWidget);
    service.pending.last.completeError(StateError('离线'));
    await tester.pumpAndSettle();
    await _scrollToBottom(tester);
    expect(service.pages, [1, 2]);
    expect(find.byType(SearchPostCard).hitTestable(), findsWidgets);
    final retry = find.text(S.current.common_loadFailedTapRetry);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(service.queries, ['flutter', 'flutter', 'flutter']);
    expect(service.pages, [1, 2, 2]);
    expect(service.aiQueries, ['flutter']);
    service.pending.last.complete(_result(blurbs: ['下一页']));
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_resultCount(21, '')), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('第十页即使仍有更多命中，也不请求超出接口限制的页码', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await _submit(tester, 'flutter');
    for (var page = 1; page <= 10; page++) {
      expect(service.pages.last, page);
      service.pending.last.complete(
        _result(
          blurbs: List.generate(12, (i) => '第 $page 页，话题 $i'),
          hasMorePosts: true,
        ),
      );
      await tester.pump();
      await _scrollToBottom(tester);
    }
    expect(service.pages, List.generate(10, (i) => i + 1));
    expect(find.text(S.current.search_resultCount(120, '')), findsOneWidget);
    expect(find.byType(FluxSpinner), findsNothing);
  });

  testWidgets('建议失败仍可点按钮搜索，再次提交相同关键词不重复请求', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await tester.enterText(find.byType(FluxTextField), 'dart');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    service.suggestions['dart']!.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_searchTopics));
    await tester.pump();
    service.pending.single.complete(_result(blurbs: ['内容', '更多内容']));
    await tester.pumpAndSettle();
    await _submit(tester, 'dart');
    expect(service.queries, ['dart']);
    expect(service.pages, [1]);
    expect(find.byType(SearchPostCard), findsNWidgets(2));
    expect(find.text(S.current.common_searchMore), findsNothing);
  });

  for (final early in [false, true]) {
    testWidgets('桌面连续回车不重复搜索，结果${early ? '尚未' : '已经'}返回', (tester) async {
      _seedSite();
      PlatformUtils.debugDesktopOverride = true;
      final service = _SearchService();
      await _pumpSearch(tester, service);
      await _submit(tester, 'flutter');
      final result = _result(blurbs: ['首条', '第二条']);
      if (!early) {
        service.pending.single.complete(result);
        await tester.pumpAndSettle();
      }
      final field = tester.widget<FluxTextField>(find.byType(FluxTextField));
      expect(field.focusNode!.hasFocus, isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(field.focusNode!.hasFocus, isTrue);
      expect(service.queries, ['flutter']);
      expect(service.searchTokens.single.isCancelled, isFalse);
      if (early) service.pending.single.complete(result);
      await tester.pumpAndSettle();
      expect(find.byType(SearchPostCard), findsNWidgets(2));
      final first = tester.widget<PaintedTopicCard>(
        find.byType(PaintedTopicCard).first,
      );
      expect(first.layout.appearance.continuous, isFalse);
    });
  }

  testWidgets('清空和换词取消在途搜索，迟到的响应不会覆盖新内容', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service);
    await _submit(tester, 'first');
    await _submit(tester, 'next');
    expect(service.searchTokens.first.isCancelled, isTrue);
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pump();
    expect(service.searchTokens.last.isCancelled, isTrue);
    service.pending.first.complete(_result(blurbs: ['旧结果']));
    service.pending.last.completeError(StateError('已取消'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.text(S.current.search_tips), findsOneWidget);
  });

  testWidgets('粘贴站内话题链接时显示直达入口，不请求建议', (tester) async {
    _seedSite();
    final service = _SearchService();
    final container = await _pumpSearch(tester, service, onClose: () {});
    await tester.enterText(
      find.byType(FluxTextField),
      'linux.do/t/topic/123/4',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(service.suggestions, isEmpty);
    await tester.tap(find.text(S.current.search_openLink));
    await tester.pump();
    expect(container.read(selectedSearchProvider).topicId, 123);
    expect(service.queries, isEmpty);
  });

  testWidgets('窄屏大字号下等待语义搜索时仍能操作排序和筛选', (tester) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(tester, service);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 720));
    await _submit(tester, 'dart');
    service.pending.single.complete(_result(blurbs: ['first']));
    await tester.pump();
    expect(
      find.byType(FluxDropdown<SearchSortOrder>).hitTestable(),
      findsOneWidget,
    );
    final order = tester.renderObject<RenderParagraph>(find.text('相关性'));
    expect(order.didExceedMaxLines, isFalse);
    expect(find.byType(FluxSwitch), findsNothing);
    expect(
      find.byTooltip(S.current.search_advancedSearch).hitTestable(),
      findsOneWidget,
    );
    service.aiPending.single.complete(_result());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FluxDropdown<SearchSortOrder>));
    await tester.pumpAndSettle();
    expect(find.text('最新帖子').hitTestable(), findsOneWidget);
  });

  testWidgets('窄屏下多个筛选条件可横滑，编辑和清除全部始终可用', (tester) async {
    await openCapsule(
      tester,
      initialFilter: const SearchFilter(
        tags: ['flutter', 'dart', 'android', 'ios', 'linux'],
      ),
    );
    await tester.pumpAndSettle();
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 720));
    await tester.pumpAndSettle();
    final filters = find.byType(ActiveSearchFiltersBar);
    final chips = find.descendant(
      of: filters,
      matching: find.byType(SingleChildScrollView),
    );
    expect(find.text('linux').hitTestable(), findsNothing);
    await tester.drag(chips, const Offset(-650, 0));
    await tester.pumpAndSettle();
    expect(find.text('linux').hitTestable(), findsOneWidget);
    await tester.tap(find.text('linux'));
    await tester.pumpAndSettle();
    expect(find.text('linux'), findsNothing);
    expect(
      find.byTooltip(S.current.search_advancedSearch).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip(S.current.search_clearAll));
    await tester.pumpAndSettle();
    expect(chips, findsNothing);
    expect(
      find.byTooltip(S.current.common_close).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('输入区下方的筛选在搜索前后均可编辑，清除条件会重新搜索', (tester) async {
    final service = await openCapsule(tester);
    await tester.pumpAndSettle();
    final edit = find.byTooltip(S.current.search_advancedSearch);
    expect(
      tester.getRect(edit).top,
      greaterThanOrEqualTo(tester.getRect(find.byType(FluxPageBar)).bottom),
    );
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.byType(SearchFilterPanel), findsOneWidget);
    await tester.tap(find.text(S.current.search_statusSolved));
    await tester.tap(find.text(S.current.search_applyFilter));
    await tester.pump();
    expect(service.queries, ['status:solved']);
    service.pending.single.complete(_result());
    await tester.pumpAndSettle();
    expect(find.text(S.current.search_statusSolved), findsOneWidget);
    expect(find.text(S.current.search_clearFiltersKeepQuery), findsNothing);
    expect(find.text(S.current.search_clearAll), findsOneWidget);
    await _submit(tester, 'dart');
    expect(service.queries.last, contains('status:solved'));
    service.pending.last.complete(_result(blurbs: ['回答']));
    await tester.pumpAndSettle();
    expect(edit.hitTestable(), findsOneWidget);
    expect(find.byTooltip(S.current.search_clearAll), findsNothing);
    await tester.tap(find.text(S.current.search_statusSolved));
    await tester.pump();
    expect(service.queries, hasLength(3));
    expect(service.queries.last, isNot(contains('status:solved')));
    expect(find.text(S.current.search_statusSolved), findsNothing);
    service.pending.last.complete(_result());
    await tester.pumpAndSettle();
    expect(edit.hitTestable(), findsOneWidget);
  });

  testWidgets('首页搜索飞行中即可输入，胶囊落位时边界和输入连接保持连续', (tester) async {
    await openCapsule(tester);
    // 直接点搜索栏，启动时就能编辑。
    final midFlightField = tester.widget<FluxTextField>(
      find.byType(FluxTextField),
    );
    final midFlightEditable = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    expect(midFlightField.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.pump(const Duration(milliseconds: 16));
    const input = TextEditingValue(
      text: 'Flutter',
      selection: TextSelection.collapsed(offset: 3),
    );
    tester.testTextInput.updateEditingValue(input);
    await tester.pump();
    expect(midFlightField.controller!.value, input);
    final field = find.byType(FluxInputShell);
    final destination = find.descendant(
      of: find.byType(SearchPage),
      matching: find.byType(SearchCapsuleField),
    );
    final targetRect = tester.getRect(destination);
    final hint = find.descendant(
      of: destination,
      matching: find.text(S.current.topics_searchHint),
    );
    expect(hint, findsNothing);
    expect(find.descendant(of: destination, matching: field), findsOneWidget);
    expect(tester.getRect(field).top, greaterThan(targetRect.top));
    await tester.pump(const Duration(milliseconds: 270));
    expect(tester.getRect(field).top, closeTo(targetRect.top, 0.1));
    expect(tester.getRect(field).right, closeTo(targetRect.right, 0.2));

    // 真实输入框始终留在搜索页，飞行中不切换输入连接和选区。
    await tester.pumpAndSettle();
    final landedField = tester.widget<FluxTextField>(
      find.byType(FluxTextField),
    );
    final landedEditable = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    expect(identical(midFlightEditable, landedEditable), isTrue);
    expect(landedField.controller!.value, input);
    expect(tester.getRect(field), targetRect);
    expect(landedField.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.testTextInput.log.where(
        (call) =>
            call.method == 'TextInput.clearClient' ||
            call.method == 'TextInput.hide',
      ),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.widget<FluxTextField>(find.byType(FluxTextField)).controller!.text,
      'Flutter',
    );
    expect(hint, findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(SearchCapsule), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('首页搜索展开中输入后立刻返回，文字从当前帧淡出', (tester) async {
    await openCapsule(tester);
    await tester.pump(const Duration(milliseconds: 36));
    tester.testTextInput.enterText('Flutter');
    await tester.pump();
    final editor = find.descendant(
      of: find.byType(SearchCapsuleField),
      matching: find.byType(SearchCapsuleEditor),
    );
    double alpha() => tester
        .widget<Opacity>(
          find.ancestor(of: editor, matching: find.byType(Opacity)).first,
        )
        .opacity;
    expect(alpha(), 1);
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(alpha(), 1);
    await tester.pump(const Duration(milliseconds: 10));
    expect(alpha(), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(find.byType(SearchCapsule), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('自定义页面背景保持原尺寸，不裁切或挤压输入框', (tester) async {
    const background = ValueKey('search-wallpaper');
    await openCapsule(
      tester,
      wallpaper: (context) => ColoredBox(
        key: background,
        color: FluxTheme.of(context).colorScheme.surface,
      ),
    );
    await tester.pump(const Duration(milliseconds: 35));
    // 转场期间，来源页和搜索页各保留自己的全尺寸背景。
    final wallpapers = find.byKey(background);
    expect(wallpapers, findsNWidgets(2));
    expect(tester.getSize(wallpapers.first), const Size(390, 844));
    final wallpaper = wallpapers.last;
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: wallpaper, matching: find.byType(FadeTransition)).first,
    );
    expect(tester.getSize(wallpaper), const Size(390, 844));
    expect(fade.opacity.value, inExclusiveRange(0, 1));
    final capsule = tester.getRect(find.byType(FluxInputShell));
    expect(capsule.left, closeTo(12, 0.1));
    expect(capsule.right, inExclusiveRange(322, 378));
    expect(capsule.height, inExclusiveRange(40, 48));
    await tester.pumpAndSettle();
    expect(fade.opacity.value, 1);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('点折叠图标从顶栏展开，100ms 后聚焦，点右上关闭回到图标', (tester) async {
    await openCapsule(tester, collapsed: true);
    final field = find.byType(FluxInputShell);
    const rect = Rect.fromLTWH(12, 6, 310, 48);
    const icon = Rect.fromLTWH(302, 4, 40, 40);
    expect(tester.getRect(field), icon);
    await tester.pump(const Duration(milliseconds: 80));
    final midway = tester.getRect(field);
    expect(midway.left, inExclusiveRange(rect.left, icon.left));
    expect(midway.right, inExclusiveRange(rect.right, icon.right));
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(FluxTextField), 'Flutter');
    await tester.pumpAndSettle();
    expect(tester.getRect(field), rect);
    await tester.tap(find.byTooltip(S.current.common_close));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(
      tester.getRect(find.byType(SearchCapsule)),
      const Rect.fromLTWH(302, 4, 40, 40),
    );
  });

  testWidgets('点折叠图标后立即返回不会弹键盘', (tester) async {
    await openCapsule(tester, collapsed: true);
    await tester.pump(const Duration(milliseconds: 85));
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(SearchCapsule), findsOneWidget);
    expect(
      tester.testTextInput.log.where((call) => call.method == 'TextInput.show'),
      isEmpty,
    );
  });

  for (final full in [false, true]) {
    testWidgets('iOS 从${full ? '内容区' : '左缘'}侧滑，取消保留选区，滑过半屏返回原胶囊', (
      tester,
    ) async {
      tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
      addTearDown(tester.view.resetGestureSettings);
      await openCapsule(tester, fullscreenSwipeBack: full);
      await tester.pumpAndSettle();
      expect(findAppIcon(AppIcons.close), findsOneWidget);
      await tester.enterText(find.byType(FluxTextField), 'flutter');
      final field = find.byType(FluxInputShell);
      final input = tester.widget<FluxTextField>(find.byType(FluxTextField));
      final value = input.controller!.value;
      final destination = tester.getRect(field);
      final nav = navigatorKey.currentState!;
      if (!full) {
        await tester.dragFrom(const Offset(92, 260), const Offset(220, 0));
        await tester.pumpAndSettle();
        expect(tester.getRect(field), destination);
      }
      final start = Offset(full ? 90 : 8, 260);
      final first = await tester.startGesture(start);
      await first.moveBy(const Offset(30, -2));
      await tester.pump();
      await first.moveBy(const Offset(110, 0));
      await tester.pump();
      expect(nav.userGestureInProgress, isTrue);
      expect(
        tester.getRect(field).right,
        inExclusiveRange(destination.right, 378),
      );
      await first.cancel();
      await tester.pumpAndSettle();
      expect(nav.userGestureInProgress, isFalse);
      expect(tester.getRect(field), destination);
      expect(input.controller!.value, value);
      expect(tester.testTextInput.isVisible, isTrue);

      final next = await tester.startGesture(start);
      await next.moveBy(const Offset(30, 0));
      await tester.pump();
      await next.moveBy(const Offset(232, 0));
      await tester.pump();
      await next.up();
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsNothing);
      expect(find.byType(SearchCapsule), findsOneWidget);
      expect(nav.userGestureInProgress, isFalse);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  testWidgets('打开与收回时菜单和关闭键互斥，历史记录跟随搜索框下缘', (tester) async {
    await openCapsule(tester);
    final route =
        ModalRoute.of(tester.element(find.byType(FluxTextField)))!
            as SearchCapsuleRoute;
    final bar = tester.widget<FluxPageBar>(find.byType(FluxPageBar));
    expect(bar.actionsOpacity, same(route.back));
    for (final opening in [true, false]) {
      if (!opening) {
        await tester.tap(find.byTooltip(S.current.common_close));
        await tester.pump();
      }
      var sawHome = false;
      var sawSearch = false;
      var sawMovingClose = false;
      for (var frame = 0; frame < 17; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (route.reveal.value < 1) {
          expect(route.back.value, 0);
          sawHome = true;
        }
        if (route.back.value > 0) {
          expect(route.reveal.value, 1);
          sawSearch = true;
          final field = tester.getRect(find.byType(FluxInputShell));
          final close = tester.getCenter(
            find.byTooltip(S.current.common_close),
          );
          expect(
            close.dx - field.right,
            closeTo(FluxSpacing.small + FluxSpacing.touchTarget / 2, .1),
          );
          sawMovingClose |= close.dx > 354.1;
        }
        if (route.results.value > 0) {
          final field = tester.getRect(find.byType(FluxInputShell));
          final body = tester.getRect(find.byType(SearchQueryAssistant));
          expect(body.top - field.bottom, closeTo(6, 0.1));
          final actions = tester.getRect(
            find.byKey(const ValueKey('search_actions')),
          );
          expect(actions.bottom, closeTo(body.bottom, 0.1));
        }
      }
      expect(sawSearch && sawHome && sawMovingClose, isTrue);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('预测返回时胶囊跟随手势，取消后继续在原输入框编辑', (tester) async {
    await openCapsule(tester);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    final field = find.byType(FluxInputShell);
    final destination = tester.getRect(field);
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final route = ModalRoute.of(tester.element(field))!;
    route.handleStartBackGesture(progress: 1);
    route.handleUpdateBackGestureProgress(progress: 0.5);
    await tester.pump();
    final midway = tester.getRect(field);
    route.handleCancelBackGesture();
    await tester.pumpAndSettle();
    const origin = Rect.fromLTWH(12, 52, 366, 40);
    expect(midway, Rect.lerp(origin, destination, 0.5));
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(tester.testTextInput.isVisible, isTrue);

    editable.widget.focusNode.unfocus();
    await tester.pumpAndSettle();
    route.handleStartBackGesture(progress: 1);
    route.handleUpdateBackGestureProgress(progress: 0.5);
    await tester.pump();
    route.handleCancelBackGesture();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('减弱动态效果时首页搜索直接落位并获得焦点', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openCapsule(tester);
    await tester.pump();
    final context = tester.element(find.byType(SearchPage));
    expect(ModalRoute.of(context)!.animation!.isCompleted, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  test('RecentSearchesNotifier 切换账号隔离缓存，clearCache 清空内存与本地存储', () async {
    SharedPreferences.setMockInitialValues({
      'recent_searches_cache_username': 'alice',
      'recent_searches_cache': ['alice_q'],
    });
    final prefs = await SharedPreferences.getInstance();
    final service = _SearchService();
    final userNotifier = _TestCurrentUserNotifier(_user('alice'));

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(service),
        currentUserProvider.overrideWith(() => userNotifier),
      ],
    );
    addTearDown(container.dispose);

    // alice 命中缓存
    expect(container.read(recentSearchesProvider).items, ['alice_q']);
    expect(container.read(recentSearchesProvider).hasLoaded, isTrue);

    // 切换到 bob：自动丢弃 alice 的缓存
    userNotifier.switchUser(_user('bob'));
    expect(container.read(recentSearchesProvider).items, isEmpty);
    expect(container.read(recentSearchesProvider).hasLoaded, isFalse);

    // 记录新搜索词并持久化到 bob
    container.read(recentSearchesProvider.notifier).recordSearch('bob_q');
    expect(container.read(recentSearchesProvider).items, ['bob_q']);

    // 登出清理缓存
    container.read(recentSearchesProvider.notifier).clearCache();
    expect(container.read(recentSearchesProvider).items, isEmpty);
    expect(container.read(recentSearchesProvider).hasLoaded, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getStringList('recent_searches_cache'), isNull);
  });
}
