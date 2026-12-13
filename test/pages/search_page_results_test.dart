import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/search_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/search_provider.dart';
import 'package:fluxdo/providers/search_settings_provider.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/scroll_busy_signal.dart';
import 'package:fluxdo/widgets/common/search_capsule.dart';
import 'package:fluxdo/widgets/search/search_list_skeleton.dart';
import 'package:fluxdo/widgets/search/search_post_card.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  final pending = <Completer<SearchResult>>[];
  final queries = <String>[];
  final pages = <int>[];
  final aiPending = <Completer<SearchResult>>[];
  final recentPending = <Completer<List<String>>>[];
  int recentFetchCount = 0;
  int clearRecentCount = 0;
  bool holdRecentSearches = false;
  List<String> recentSearchesResult = const [];

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) {
    queries.add(query);
    pages.add(page);
    final completer = Completer<SearchResult>();
    pending.add(completer);
    return completer.future;
  }

  @override
  Future<SearchResult> semanticSearch({required String query}) {
    final completer = Completer<SearchResult>();
    aiPending.add(completer);
    return completer.future;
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

SearchResult _result({
  List<String> usernames = const [],
  List<String> blurbs = const [],
  bool hasMorePosts = false,
}) => SearchResult.fromJson({
  'posts': [
    for (var i = 0; i < blurbs.length; i++)
      {'id': i + 1, 'username': 'author', 'blurb': blurbs[i]},
  ],
  'users': [
    for (var i = 0; i < usernames.length; i++)
      {'id': i + 1, 'username': usernames[i]},
  ],
  'grouped_search_result': {'more_full_page_results': hasMorePosts},
});

Future<ProviderContainer> _pumpSearch(
  WidgetTester tester,
  _SearchService service, {
  String? initialQuery,
  User? currentUser,
  Map<String, Object> mockPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(mockPrefs);
  final prefs = await SharedPreferences.getInstance();
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      discourseServiceProvider.overrideWithValue(service),
      currentUserProvider.overrideWith(
        () => _TestCurrentUserNotifier(currentUser),
      ),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    ScrollBusySignal.reset();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: MaterialApp(
          scrollBehavior: appScrollBehavior,
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: SearchPage(initialQuery: initialQuery),
        ),
      ),
    ),
  );
  // 首帧后的回调里才发首页搜索；站点 AI 开关也在这之后读到
  await tester.pump();
  return container;
}

Future<void> _submit(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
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
  tearDown(() {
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

  testWidgets('首页搜索失败后重试，在途期间回到骨架屏', (tester) async {
    _seedSite();
    final service = _SearchService();
    await _pumpSearch(tester, service, initialQuery: 'boom');

    service.pending.single.completeError(StateError('network down'));
    await tester.pump();
    expect(find.byType(SearchListSkeleton), findsNothing);

    await _submit(tester, 'boom');
    expect(service.queries, hasLength(2));
    expect(find.byType(SearchListSkeleton), findsOneWidget);

    service.pending[1].complete(_result());
    await tester.pump();
    expect(find.text('没有找到相关结果'), findsOneWidget);
  });

  for (final staleRequestFails in [false, true]) {
    final outcome = staleRequestFails ? '失败' : '成功';
    testWidgets('旧分页请求$outcome后，新关键词仍能在底部继续分页', (tester) async {
      _seedSite();
      final service = _SearchService();
      await _pumpSearch(tester, service);

      await _submit(tester, 'old');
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
      service.pending[2].complete(
        _result(
          blurbs: List.generate(20, (index) => 'new post $index'),
          hasMorePosts: true,
        ),
      );
      await tester.pump();
      await _scrollToBottom(tester);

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

      // 始终停留在底部附近，避免向上滚动 200px 自动解除冷却。
      final controller = tester
          .widget<ListView>(find.byType(ListView))
          .controller!;
      controller.jumpTo(controller.position.maxScrollExtent - 10);
      await tester.pump();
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
    expect(service.aiPending, hasLength(1));

    service.pending.single.complete(_result());
    await tester.pump();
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
    await _submit(tester, 'second');
    expect(service.aiPending, hasLength(2));

    service.pending[1].complete(_result());
    await tester.pump();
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

  testWidgets('未登录游客不请求历史记录，首帧直接显示空态且无全屏 LoadingSpinner', (
    tester,
  ) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(tester, service, currentUser: null);

    expect(service.recentFetchCount, 0);
    expect(find.byType(LoadingSpinner), findsNothing);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    expect(find.text('输入关键词搜索'), findsOneWidget);
  });

  testWidgets('首次无缓存冷加载历史记录：不阻塞聚焦，300ms 前不闪骨架，慢请求才现轻量占位', (
    tester,
  ) async {
    _seedSite();
    final service = _SearchService()..holdRecentSearches = true;
    await _pumpSearch(tester, service, currentUser: _user('alice'));

    // 首帧即发出静默拉取，但绝不放全屏 LoadingSpinner，也不延迟普通入场聚焦
    expect(service.recentFetchCount, 1);
    expect(find.byType(LoadingSpinner), findsNothing);
    expect(find.byType(RecentSearchesSkeleton), findsNothing);
    final field = tester.widget<TextField>(find.byType(TextField));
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

  testWidgets('有本地缓存时首帧直出历史记录，后台静默刷新，失败保留缓存', (
    tester,
  ) async {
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
    expect(find.byType(LoadingSpinner), findsNothing);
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

  testWidgets('带 initialQuery 进入后清空搜索词不会卡死 loading，能正常显示历史或空态', (
    tester,
  ) async {
    _seedSite();
    final service = _SearchService()..recentSearchesResult = ['dart'];
    await _pumpSearch(
      tester,
      service,
      initialQuery: '@alice',
      currentUser: _user('alice'),
    );

    // 点输入框清除按钮回到空态
    await tester.tap(find.byIcon(Symbols.close_rounded));
    await tester.pump();
    await tester.pump();

    expect(find.byType(LoadingSpinner), findsNothing);
    expect(find.text('dart'), findsOneWidget);
  });

  testWidgets('已有结果时切换排序：保留排序栏、下方切骨架屏且无顶部进度条，新 AI 不提前覆盖', (
    tester,
  ) async {
    _seedSite(aiSearch: true);
    final service = _SearchService();
    await _pumpSearch(
      tester,
      service,
      currentUser: _user('alice'),
    );

    await _submit(tester, 'flutter');
    // 首次搜索：仅展示骨架屏，无顶部线性进度条
    expect(find.byType(SearchListSkeleton), findsOneWidget);
    expect(find.byType(M3eLinearProgress), findsNothing);

    service.pending[0].complete(_result(blurbs: ['first result']));
    service.aiPending[0].complete(_result());
    await tester.pump();
    expect(find.byType(SearchListSkeleton), findsNothing);
    expect(find.byType(SearchPostCard), findsOneWidget);

    // 切换排序为最新帖子
    await tester.tap(find.byType(AppDropdown<SearchSortOrder>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最新帖子').last);
    await tester.pump();

    // 保留排序栏不动，下方切换为骨架屏，不显示顶部进度条
    expect(find.byType(AppDropdown<SearchSortOrder>), findsOneWidget);
    expect(find.byType(SearchListSkeleton), findsOneWidget);
    expect(find.byType(SearchPostCard), findsNothing);
    expect(find.byType(M3eLinearProgress), findsNothing);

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

    // 再切回相关性：若新一轮 AI 先于标准结果返回，不应在骨架屏期间提前跳出旧列表
    await tester.tap(find.byType(AppDropdown<SearchSortOrder>));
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
    expect(find.byType(AppDropdown<SearchSortOrder>), findsOneWidget);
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

  testWidgets('Hero 胶囊入场在飞行过半即提前聚焦，且落位后焦点不断开', (tester) async {
    _seedSite();
    final service = _SearchService();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(service),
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
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: Builder(
                builder: (context) => SizedBox(
                  width: 300,
                  height: 40,
                  child: Hero(
                    tag: kSearchCapsuleHeroTag,
                    flightShuttleBuilder: searchCapsuleFlightShuttle,
                    child: SearchCapsule(
                      onTap: () => Navigator.of(context).push(
                        InteractionPageRouteBuilder(
                          transitionDuration: const Duration(milliseconds: 320),
                          reverseTransitionDuration: const Duration(
                            milliseconds: 280,
                          ),
                          pageBuilder: (_, _, _) =>
                              const SearchPage(heroCapsule: true),
                          transitionsBuilder: (_, animation, _, child) =>
                              FadeTransition(opacity: animation, child: child),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(SearchCapsule));
    await tester.pump();
    // 刚起飞（50ms，约 15%）：尚未提前抢焦
    await tester.pump(const Duration(milliseconds: 50));
    final midFlightField = tester.widget<TextField>(find.byType(TextField));
    final midFlightEditable = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    expect(midFlightField.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    // 飞行过 65%（累计 230ms / 320ms ≈ 72%，尚未结束）：已提前聚焦并拉起软键盘
    await tester.pump(const Duration(milliseconds: 180));
    expect(midFlightField.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    // 转场完全结束后，同一个 EditableTextState 经 GlobalKey 无缝迁回真身，
    // 绝不销毁重建或触发 clearClient/hide 关掉软键盘
    await tester.pumpAndSettle();
    final landedField = tester.widget<TextField>(find.byType(TextField));
    final landedEditable = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    expect(identical(midFlightEditable, landedEditable), isTrue);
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
