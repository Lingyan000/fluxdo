import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show GestureSettings;

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../support/bar_blur.dart';
import '../../support/flux_ui_finders.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/nested_topic.dart';
import 'package:fluxdo/models/read_later_item.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/topic_detail_page/topic_detail_page.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_bar_gestures.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_detail_header.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_post_list.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/ai_chat_page.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/nested_post_list.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_bottom_bar.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_detail_overlay.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_filter_controls.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_reading_rail.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_return_button.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_scrub_indicator.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_toc_panel.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus_providers.dart';
import 'package:fluxdo/providers/nested_topic_provider.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/read_later_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/topic_detail_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/festival_calendar.dart';
import 'package:fluxdo/theme/scene/theme_scene.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/theme/theme_spec.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/fullscreen_swipe_back.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/common/theme_scene_background.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';
import 'package:fluxdo/widgets/share/share_image_preview.dart';
import 'package:fluxdo/widgets/share/share_image_widget.dart';
import 'package:fluxdo/widgets/share/share_post_selection.dart';
import 'package:fluxdo/widgets/nested/nested_reading_scope.dart';
import 'package:fluxdo/widgets/post/inline_posts_scope.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/embedded_posts.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_action_bar.dart';
import 'package:fluxdo/widgets/post/post_item_skeleton.dart';
import 'package:fluxdo/widgets/read_later/read_later_bubble.dart';
import 'package:fluxdo/widgets/read_later/read_later_overlay.dart';
import 'package:fluxdo/widgets/search/search_post_card.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_item_builder.dart';
import 'package:fluxdo/widgets/topic/topic_preview_dialog.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:shared_preferences/shared_preferences.dart';

TopicDetail _detail(int first, int last, {int total = 120}) =>
    TopicDetail.fromJson({
      'id': 42,
      'title': 'Navigation regression',
      'posts_count': total,
      'post_stream': {
        'stream': [for (var i = 1; i <= total; i++) i],
        'posts': [
          for (var i = first; i <= last; i++)
            {
              'id': i,
              'post_number': i,
              'username': 'tester',
              'avatar_template': '',
              'created_at': '2026-11-01T00:00:00Z',
              'cooked': '<p>Content for floor $i.</p>',
            },
        ],
      },
    });

class _DetailNotifier extends TopicDetailNotifier {
  _DetailNotifier(super.arg, this.initialDetail);
  final TopicDetail initialDetail;
  Future<void>? waitForDetail;
  bool previousEnabled = false;
  bool nextEnabled = false;
  int get firstLoadedPost =>
      state.requireValue.postStream.posts.first.postNumber;

  @override
  Future<TopicDetail> build() async {
    ref.onDispose(() {
      loadingPreviousListenable.dispose();
      loadingMoreListenable.dispose();
      loadPreviousFailedListenable.dispose();
      loadMoreFailedListenable.dispose();
    });
    if (waitForDetail case final wait?) await wait;
    return initialDetail;
  }

  @override
  bool get hasMoreBefore => previousEnabled && super.hasMoreBefore;
  @override
  bool get hasMoreAfter => nextEnabled && super.hasMoreAfter;

  void publish(TopicDetail detail) => state = AsyncData(detail);
}

class _PagingService extends Fake implements DiscourseService {
  SearchResult? searchResponse;

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) async {
    return searchResponse ??
        SearchResult.fromJson({
          'posts': [
            for (var i = 1; i <= 20; i++)
              {'id': i, 'username': 'author', 'blurb': '搜索结果 $i'},
          ],
        });
  }

  late Completer<PostStream> previous;
  int previousCalls = 0;
  final nextPages = <Completer<PostStream>>[];
  final windows = <({List<int> ids, Completer<PostStream> result})>[];
  late Completer<TopicDetail> refresh;
  late Completer<NestedContextResponse> nestedContext;
  int detailCalls = 0;
  final firstPost = Completer<String?>();
  final singlePosts = <({int topicId, int number, Completer<Post> result})>[];

  @override
  Future<Post> getPostByNumber(int topicId, int postNumber) {
    final result = Completer<Post>();
    singlePosts.add((topicId: topicId, number: postNumber, result: result));
    return result.future;
  }

  @override
  Future<String?> getTopicFirstPostCooked(int topicId) => firstPost.future;

  @override
  Future<NestedContextResponse> getNestedContext(
    int topicId,
    int postNumber, {
    String sort = 'old',
    bool trackVisit = false,
  }) {
    nestedContext = Completer<NestedContextResponse>();
    return nestedContext.future;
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
    detailCalls++;
    refresh = Completer<TopicDetail>();
    return refresh.future;
  }

  @override
  Future<PostStream> getPosts(
    int topicId,
    List<int> postIds, {
    bool includeSuggested = false,
  }) {
    final result = Completer<PostStream>();
    windows.add((ids: postIds, result: result));
    return result.future;
  }

  @override
  Future<PostStream> getPostsByNumber(
    int topicId, {
    required int postNumber,
    required bool asc,
    bool includeSuggested = false,
  }) {
    if (asc) {
      final next = Completer<PostStream>();
      nextPages.add(next);
      return next.future;
    }
    expect(asc, isFalse);
    previousCalls++;
    previous = Completer<PostStream>();
    return previous.future;
  }
}

class _CurrentUser extends CurrentUserNotifier {
  @override
  User? build() => null;

  void signIn() {
    state = AsyncValue.data(User(id: 1, username: 'alice', trustLevel: 2));
  }
}

class _TopicChannel extends TopicChannelNotifier {
  _TopicChannel(super.topicId);
  @override
  TopicChannelState build() => const TopicChannelState();
}

class _Tracking extends TopicTrackingStateNotifier {
  @override
  Map<int, TrackedTopicState> build() => {};
}

class _MessageBusInit extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _NestedNotifier extends NestedTopicNotifier {
  _NestedNotifier(super.params, this.initial, {this.fail = false, this.wait});
  final NestedTopicState initial;
  final bool fail;
  final Future<void>? wait;

  @override
  Future<NestedTopicState> build() async {
    if (wait != null) await wait;
    if (fail) throw StateError('暂时离线');
    return initial;
  }
}

void main() {
  late _DetailNotifier notifier;
  late SharedPreferences prefs;
  late ProviderContainer container;
  late _PagingService service;
  late TopicDetail initialDetail;
  late NestedTopicState nestedState;
  var enablePrevious = false;
  var enableNext = false;
  var failNestedContext = false;
  var hasAiModel = false;
  Completer<void>? detailLoad;
  final pendingContexts = <int, Completer<void>>{};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
    service = _PagingService();
    initialDetail = _detail(40, 99);
    nestedState = const NestedTopicState();
    enablePrevious = false;
    enableNext = false;
    failNestedContext = false;
    hasAiModel = false;
    detailLoad = null;
    pendingContexts.clear();
    container = ProviderContainer(
      overrides: [
        aiSharedPreferencesProvider.overrideWithValue(prefs),
        hasAvailableAiModelProvider.overrideWith((ref) => hasAiModel),
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(service),
        currentUserProvider.overrideWith(_CurrentUser.new),
        categoryMapProvider.overrideWith(
          (ref) => const AsyncValue.data(<int, Category>{}),
        ),
        topicChannelProvider(42).overrideWith(() => _TopicChannel(42)),
        topicTrackingStateProvider.overrideWith(_Tracking.new),
        messageBusInitProvider.overrideWith(_MessageBusInit.new),
        userStatusProvider.overrideWithBuild((_, _) => const {}),
        nestedTopicProvider.overrideWith2(
          (params) => _NestedNotifier(
            params,
            params.targetPostNumber == null
                ? nestedState
                : nestedState.copyWith(
                    contextMode: true,
                    targetPostNumber: params.targetPostNumber,
                    contextChain: NestedNode(
                      post: initialDetail.postStream.posts.firstWhere(
                        (post) => post.postNumber == params.targetPostNumber,
                        orElse: () => _detail(
                          params.targetPostNumber!,
                          params.targetPostNumber!,
                        ).postStream.posts.single,
                      ),
                    ),
                  ),
            fail: failNestedContext && params.targetPostNumber != null,
            wait: pendingContexts[params.targetPostNumber]?.future,
          ),
        ),
        topicDetailProvider(
          const TopicDetailParams(42, instanceId: 'navigation-test'),
        ).overrideWith(
          () => notifier =
              _DetailNotifier(
                  const TopicDetailParams(42, instanceId: 'navigation-test'),
                  initialDetail,
                )
                ..waitForDetail = detailLoad?.future
                ..previousEnabled = enablePrevious
                ..nextEnabled = enableNext,
        ),
      ],
    );
  });

  tearDown(() => container.dispose());

  Widget app({
    int initialFloor = 60,
    bool embedded = true,
    bool withFullscreenBack = false,
    bool parentActive = true,
    bool nestedNavigator = false,
    bool withBubble = false,
    FluxThemeData? theme,
    bool split = false,
  }) {
    final detail = TopicDetailPage(
      topicId: 42,
      scrollToPostNumber: initialFloor,
      embeddedMode: embedded,
      parentActive: parentActive,
      instanceId: 'navigation-test',
    );
    final home = nestedNavigator
        ? Navigator(
            onGenerateRoute: (_) =>
                InteractionPageRoute(builder: (_) => detail),
          )
        : detail;
    return UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          builder: (_, child) => withBubble
              ? Stack(children: [child!, const ReadLaterBubble()])
              : child!,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: withFullscreenBack
              ? FluxThemeData.standard(
                  platform: TargetPlatform.android,
                  extensions: [
                    const AppRouteTransitions(
                      builders: {
                        TargetPlatform.android:
                            FullscreenSwipeBackTransitionsBuilder(
                              PredictiveBackCupertinoPageTransitionsBuilder(),
                            ),
                      },
                    ),
                  ],
                )
              : theme,
          home: withFullscreenBack
              ? const SizedBox.shrink()
              : split
              ? MasterDetailLayout(
                  master: const SizedBox.expand(),
                  detail: home,
                  projectDetailWhenNarrow: true,
                )
              : home,
          initialRoute: withFullscreenBack ? '/topic' : null,
          routes: {if (withFullscreenBack) '/topic': (_) => detail},
        ),
      ),
    );
  }

  Finder floor(int number) => find.byWidgetPredicate(
    (widget) =>
        widget is AutoScrollTag && widget.key == ValueKey('post-$number'),
  );

  void expectFloorAtTop(WidgetTester tester, int number) {
    final list = find.byType(TopicPostList);
    expect(
      tester.getTopLeft(floor(number)).dy,
      closeTo(tester.getTopLeft(list).dy, 0.5),
    );
  }

  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // 详情页销毁后，内联帖子缓存还有 30 秒的保活期。
    await tester.pump(const Duration(seconds: 31));
  }

  Future<void> startImageSelection(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(FluxPageBar),
        matching: find.byTooltip(S.current.topicDetail_moreOptions),
      ),
    );
    await tester.pumpAndSettle();
    final action = find.text(S.current.topicDetail_generateShareImage);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
  }

  Future<void> openImageSelection(WidgetTester tester, {int floor = 60}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app(initialFloor: floor, embedded: false));
    await tester.pumpAndSettle();
    await startImageSelection(tester);
  }

  List<Post> sharedPosts(WidgetTester tester) =>
      tester.widget<ShareImageWidget>(find.byType(ShareImageWidget)).posts;

  for (final (mode, available, swipe) in const [
    ('无模型', false, false),
    ('左滑 AI', true, true),
    ('按钮 AI', true, false),
  ]) {
    testWidgets('详情顶栏在加载前后保持操作位置，$mode', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      addTearDown(() => disposePage(tester));
      hasAiModel = available;
      detailLoad = Completer<void>();
      await prefs.setBool('ai_chat_guide_shown', true);
      await container.read(preferencesProvider.notifier).setAiSwipeEntry(swipe);
      await tester.pumpWidget(app(embedded: false));
      final bar = find.byType(FluxPageBar);
      final menu = find.descendant(
        of: bar,
        matching: find.byType(FluxMenuButton<String>),
      );
      final group = find.ancestor(
        of: menu,
        matching: find.byType(FluxBarActionGroup),
      );
      final buttons = find.descendant(
        of: group,
        matching: find.byType(FluxIconButton),
      );
      final labels = [
        if (available && !swipe) S.current.topicDetail_aiAssistant,
        S.current.topicDetail_searchTopic,
        S.current.topicDetail_moreOptions,
      ];
      List<Rect> geometry({required bool ready}) {
        final actions = tester.widgetList<FluxIconButton>(buttons);
        expect(actions.map((button) => button.label), labels);
        expect(
          actions.map((button) => button.onPressed != null),
          everyElement(ready),
        );
        return [
          tester.getRect(group),
          for (var i = 0; i < labels.length; ++i) tester.getRect(buttons.at(i)),
        ];
      }

      final first = geometry(ready: false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(geometry(ready: false), first);
      detailLoad!.complete();
      await tester.pumpAndSettle();
      expect(geometry(ready: true), first);
    });
  }

  testWidgets('话题内定位后能逐条切换，返回保留搜索词和列表位置，关闭才清空', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    addTearDown(() => disposePage(tester));
    initialDetail = _detail(1, 32, total: 32);
    service.searchResponse = SearchResult.fromJson({
      'posts': [
        for (var i = 1; i <= 20; i++)
          {'id': i, 'post_number': i + 5, 'username': 'author', 'blurb': '结果 $i'},
      ],
    });
    await tester.pumpWidget(
      app(initialFloor: 1, embedded: false, withFullscreenBack: true),
    );
    await tester.pumpAndSettle();
    final search = find.byTooltip(S.current.topicDetail_searchTopic);
    final field = find.byType(FluxSearchBar);
    await tester.tap(search);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'Flux');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    ScrollController results() =>
        tester.widget<ListView>(find.byType(ListView)).controller!;
    results().jumpTo(240);
    await tester.pumpAndSettle();
    final item = find.byType(SearchPostCard).hitTestable().at(1);
    final number = tester.widget<SearchPostCard>(item).post.postNumber;
    await tester.tap(item);
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, number);
    await tester.tap(find.byTooltip(S.current.search_nextResult));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, number + 1);
    await tester.tap(find.byTooltip(S.current.search_previousResult));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, number);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final restored = tester.widget<FluxSearchBar>(field);
    expect(restored.controller!.text, 'Flux');
    expect(restored.focusNode!.hasFocus, isFalse);
    expect(results().offset, closeTo(240, .5));
    await tester.tap(item);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.search_backToResults));
    await tester.pumpAndSettle();
    expect(results().offset, closeTo(240, .5));
    await tester.tap(item);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(FluxPageBar),
        matching: find.byTooltip(S.current.common_close),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSearchBar>(field).controller!.text, isEmpty);
    expect(find.byType(SearchPostCard), findsNothing);
  });

  testWidgets('短话题触底越界和回弹期间保持浮动顶栏', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    addTearDown(() => disposePage(tester));
    initialDetail = _detail(1, 1, total: 1);
    await tester.pumpWidget(
      app(initialFloor: 1, embedded: false, withFullscreenBack: true),
    );
    await tester.pumpAndSettle();

    final bar = find.byType(FluxPageBar);
    FluxPageBarMode mode() => tester.widget<FluxPageBar>(bar).mode;
    final list = find.byType(TopicPostList);
    final scroll = tester.widget<TopicPostList>(list).scrollController;
    final position = scroll.position;
    expect(position.maxScrollExtent, position.minScrollExtent);
    expect(mode(), FluxPageBarMode.floating);

    final drag = await tester.startGesture(tester.getCenter(list));
    await drag.moveBy(const Offset(0, -32));
    await tester.pump();
    await drag.moveBy(const Offset(0, -180));
    await tester.pump();
    await tester.pump();
    expect(position.pixels, greaterThan(position.maxScrollExtent));
    expect(mode(), FluxPageBarMode.floating);
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(position.pixels, greaterThan(position.maxScrollExtent));
    expect(mode(), FluxPageBarMode.floating);
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
    expect(mode(), FluxPageBarMode.floating);
  });

  testWidgets('手机阅读顶栏等待大标题末行离开再显示，搜索和展开均保留阅读位置', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    tester.view.viewPadding = const FakeViewPadding(top: 44);
    tester.view.padding = tester.view.viewPadding;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    addTearDown(() => disposePage(tester));
    const title =
        'A long heading that should fit across several lines in a phone layout';
    initialDetail = _detail(1, 28, total: 28).copyWith(title: title);
    await tester.pumpWidget(
      app(initialFloor: 1, embedded: false, withFullscreenBack: true),
    );
    await tester.pumpAndSettle();

    final bar = find.byType(FluxPageBar);
    FluxPageBarMode mode() => tester.widget<FluxPageBar>(bar).mode;
    final barTitle = find.descendant(
      of: bar,
      matching: find.text(title, findRichText: true),
    );
    final compact = barTitle.hitTestable();
    final heading = find
        .descendant(
          of: find.byType(TopicDetailHeader),
          matching: find.byType(FluxSelectableText),
        )
        .first;
    final rect = tester.getRect(heading);
    final edge = tester.getRect(bar).bottom;
    final scroll = tester
        .widget<TopicPostList>(find.byType(TopicPostList))
        .scrollController;
    final top = scroll.offset;
    final search = find.byTooltip(S.current.topicDetail_searchTopic);
    final searchRect = tester.getRect(search);
    final filters = find.descendant(
      of: bar,
      matching: find.byType(BackdropFilter),
    );
    expect(mode(), FluxPageBarMode.floating);
    expect(filters, findsNothing);
    expect(compact, findsNothing);

    scroll.jumpTo(top + rect.center.dy - edge);
    await tester.pumpAndSettle();
    expect(tester.getRect(heading).bottom, greaterThan(edge));
    expect(mode(), FluxPageBarMode.pinned);
    expect(filters, findsOneWidget);
    // 全宽顶栏的渐变向下延伸 8dp，标题交接仍按栏的布局下沿计算。
    expect(
      tester.getRect(filters),
      const EdgeInsets.only(bottom: 8).inflateRect(tester.getRect(bar)),
    );
    expect(compact, findsNothing);
    expect(tester.getRect(search), searchRect);

    scroll.jumpTo(top + rect.bottom - edge + 1);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final entering = tester.widget<BlurFadeTransition>(
      find.ancestor(of: barTitle, matching: find.byType(BlurFadeTransition)),
    );
    expect(entering.animation.value, allOf(greaterThan(0), lessThan(1)));
    final enteringY = tester.getCenter(barTitle).dy;
    expect(tester.getRect(search), searchRect);
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    expect(compact, findsOneWidget);
    expect(tester.getCenter(compact).dy, lessThan(enteringY));
    final label = tester.widget<RichText>(
      find.descendant(
        of: bar,
        matching: find.byWidgetPredicate(
          (widget) => widget is RichText && widget.text.toPlainText() == title,
        ),
      ),
    );
    expect(label.text.style?.fontSize, FluxBarTheme.titleSize);
    expect(label.text.style?.fontWeight, FontWeight.w600);
    expect(label.overflow, TextOverflow.ellipsis);
    // 长标题应占满返回键与操作组之间的空间，避免在还有余宽时就省略。
    final groups = find.descendant(
      of: bar,
      matching: find.byType(FluxBarActionGroup),
    );
    expect(groups, findsNWidgets(2));
    final titleRect = tester.getRect(compact);
    expect(
      titleRect.left - tester.getRect(groups.first).right,
      FluxSpacing.small,
    );
    expect(
      tester.getRect(groups.last).left - titleRect.right,
      FluxSpacing.small,
    );
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(mode(), FluxPageBarMode.search);
    expect(filters, findsNothing);
    final input = find.byType(FluxSearchBar);
    final field = tester.widget<FluxSearchBar>(input);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.enterText(input, 'Flux');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    final results = find.byType(ListView);
    expect(tester.getRect(results).top, closeTo(0, .1));
    expect(tester.getRect(find.text(S.current.search_resultCount(20, ''))).top,
        greaterThanOrEqualTo(edge));
    expect(filters, findsNothing);
    tester.widget<ListView>(results).controller!.jumpTo(230);
    await tester.pumpAndSettle();
    expect(filters, findsOneWidget);
    await tester.tap(find.byTooltip(S.current.common_clear));
    await tester.pumpAndSettle();
    expect(filters, findsNothing);
    expect(field.controller!.text, isEmpty);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip(S.current.common_close));
    await tester.pumpAndSettle();
    expect(mode(), FluxPageBarMode.pinned);
    expect(scroll.offset, closeTo(offset, .5));
    final expanded = find.byWidgetPredicate(
      (widget) => widget is TopicDetailHeader && widget.expanded,
    );
    final anchor = tester.getCenter(compact);
    final barRect = tester.getRect(bar);
    await tester.tap(compact);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(filters, findsNothing);
    await tester.pumpAndSettle();
    expect(expanded, findsOneWidget);
    expect(tester.getRect(bar), barRect);
    expect(tester.getRect(search), searchRect);
    expect(tester.getTopLeft(expanded).dy, closeTo(barRect.bottom, .01));
    expect(mode(), FluxPageBarMode.floating);
    final surface = tester.widget<FluxBarSurface>(
      find.descendant(of: bar, matching: find.byType(FluxBarSurface)),
    );
    expect(surface.mode, FluxBarBackground.solid);
    expect(
      surface.color,
      FluxTheme.of(tester.element(expanded)).colorScheme.surface,
    );
    await tester.tapAt(anchor);
    await tester.pumpAndSettle();
    expect(expanded, findsNothing);
    expect(filters, findsOneWidget);
    expect(mode(), FluxPageBarMode.pinned);
    await tester.tap(compact);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(expanded, findsNothing);
    expect(compact, findsOneWidget);
    await tester.tap(compact);
    await tester.pumpAndSettle();
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(mode(), FluxPageBarMode.search);
    await tester.tap(find.byTooltip(S.current.common_close));
    await tester.pumpAndSettle();
    expect(expanded, findsNothing);
    expect(compact, findsOneWidget);
    expect(filters, findsOneWidget);
    expect(scroll.offset, closeTo(offset, .5));
  });

  for (final swipe in [false, true]) {
    testWidgets('AI ${swipe ? '滑动' : '按钮'}入口下，吸顶后正文连续补画到状态栏上沿', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 870);
      tester.view.display.devicePixelRatio = 1;
      tester.view.display.size = tester.view.physicalSize;
      tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 24);
      tester.view.padding = tester.view.viewPadding;
      addTearDown(tester.view.reset);
      addTearDown(tester.view.display.reset);
      addTearDown(() => disposePage(tester));
      hasAiModel = true;
      final title = swipe ? '短标题' : '题';
      initialDetail = _detail(1, 28, total: 28).copyWith(title: title);
      await prefs.setBool('ai_chat_guide_shown', true);
      await container.read(preferencesProvider.notifier).setAiSwipeEntry(swipe);
      await tester.pumpWidget(app(initialFloor: 1, embedded: false));
      await tester.pumpAndSettle();

      final list = find.byType(TopicPostList);
      final scroll = tester.widget<TopicPostList>(list).scrollController;
      scroll.jumpTo(scroll.position.minScrollExtent + 500);
      await tester.pumpAndSettle();
      final bar = find.byType(FluxPageBar);
      expect(tester.widget<FluxPageBar>(bar).mode, FluxPageBarMode.pinned);
      final heading = find.descendant(
        of: bar,
        matching: find.text(title, findRichText: true),
      );
      expect(
        tester.getCenter(heading).dx,
        closeTo(tester.getCenter(bar).dx, 1),
      );
      final target = find.ancestor(
        of: heading,
        matching: find.byType(FluxPressable),
      );
      expect(
        tester.getSize(target).shortestSide,
        greaterThanOrEqualTo(FluxSpacing.touchTarget),
      );
      expect(
        find.byTooltip(S.current.topicDetail_aiAssistant),
        swipe ? findsNothing : findsOneWidget,
      );
      final viewportTop = tester.getTopLeft(list).dy;
      final extent = tester.widget<TopicPostList>(list).leadingPaintExtent;
      expect(viewportTop, 48 + FluxPageBar.standardHeight);
      expect(viewportTop, tester.getBottomLeft(bar).dy);
      expect(viewportTop - extent, 0);
      await expectScrollingBarBlur(tester);
    });
  }

  late final themes = [
    for (final file in Directory('assets/themes').listSync().whereType<File>())
      if (file.path.endsWith('.json'))
        ThemeSpec.fromJson(jsonDecode(file.readAsStringSync())),
  ];
  for (final brightness in Brightness.values) {
    for (final (scene, split, target) in [
      for (final scene in ThemeScene.values)
        for (final split in [false, true]) (scene, split, 1),
      (ThemeScene.winter, false, 60),
      (ThemeScene.spring, true, 60),
    ]) {
      final layout = '${scene.name} ${split ? '分栏' : '单栏'}';
      testWidgets('$layout 从首帧进入第 $target 楼，顶栏随阅读位置铺底且状态栏明暗稳定 $brightness', (
        tester,
      ) async {
        const wide = Size(1144, 760);
        const narrow = Size(390, 812);
        PlatformUtils.debugDesktopOverride = false;
        addTearDown(() => PlatformUtils.debugDesktopOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = split ? wide : narrow;
        tester.view.display.devicePixelRatio = 1;
        tester.view.display.size = tester.view.physicalSize;
        addTearDown(tester.view.display.reset);
        const padding = FakeViewPadding(top: 46, bottom: 19);
        if (!split) {
          tester.view.viewPadding = padding;
          tester.view.padding = padding;
        }
        addTearDown(tester.view.reset);
        ThemeRegistry.setFixed(themes);
        FestivalCalendar.setAll(
          FestivalCalendar.parse(
            File(FestivalCalendar.assetPath).readAsStringSync(),
          ),
        );
        addTearDown(() {
          ThemeRegistry.setFixed(const []);
          FestivalCalendar.setAll(const []);
        });
        addTearDown(() => disposePage(tester));
        if (target == 1) initialDetail = _detail(1, 60);
        final notifier = container.read(themeProvider.notifier);
        if (scene.isFestival) {
          notifier.setDebugFestival(scene.name);
        } else {
          await notifier.setFestivalEnabled(false);
          final spec = themes.firstWhere((s) => s.style.texture.scene == scene);
          await notifier.setThemeId(spec.id);
        }
        final state = container.read(themeProvider);
        expect(state.pageScene, scene);
        final colors = ThemeResolver.resolve(
          spec: state.effectiveColorSpec,
          mode: state.mode,
          black: false,
          seed: state.effectiveSeedColor,
          variant: state.schemeVariant,
        );
        final dark = brightness == Brightness.dark;
        final theme = buildAppTheme(
          dark ? colors.dark : colors.light,
          dark ? colors.darkColors : colors.lightColors,
          state.effectiveShapes,
          state,
          fullscreenSwipeBack: false,
          pageBackground: state.hasPageBackground,
          style: state.effectiveStyle,
        );
        await tester.pumpWidget(
          PageBackgroundScope(
            transparentContent: state.transparentContent,
            backgroundBuilder: (_) => Consumer(
              builder: (context, ref, _) {
                final active = ref.watch(themeProvider).pageScene;
                return active == null
                    ? ColoredBox(color: theme.colorScheme.surface)
                    : ThemeSceneBackground(
                        scene: active,
                        scheme: theme.colorScheme,
                      );
              },
            ),
            child: app(
              initialFloor: target,
              embedded: split,
              split: split,
              theme: theme,
            ),
          ),
        );
        void checkBar({required bool transparent}) {
          final bar = find.byType(FluxPageBar);
          final reading = !split && tester.view.physicalSize == narrow;
          expect(
            tester.widget<FluxPageBar>(bar).mode,
            !reading
                ? FluxPageBarMode.standard
                : transparent
                ? FluxPageBarMode.floating
                : FluxPageBarMode.pinned,
          );
          expect(
            tester.widget<FluxPageBar>(bar).backgroundColor,
            transparent
                ? FluxSwatches.transparent
                : theme.colorScheme.surfaceContainerLow,
          );
          if (transparent) {
            final layer = find.descendant(
              of: bar,
              matching: find.byType(FluxBarSurface),
            );
            expect(
              tester.widget<FluxBarSurface>(layer).mode,
              FluxBarBackground.translucent,
            );
          }
          final overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.descendant(
              of: bar,
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            ),
          );
          expect(
            overlay.value.statusBarIconBrightness,
            brightness == Brightness.light ? Brightness.dark : Brightness.light,
          );
          expect(overlay.value.statusBarBrightness, brightness);
        }

        // 贴底回复栏也会用 PageBackdrop 画一份对齐的背景，只检查路由本身。
        final backdrop = find.byElementPredicate((element) {
          final widget = element.widget;
          final painter = widget is CustomPaint ? widget.painter : null;
          return painter is ThemeScenePainter &&
              painter.view == ThemeSceneView.panorama &&
              element.findAncestorWidgetOfExactType<PageBackdrop>() == null;
        });
        final showScene = target == 1;
        checkBar(transparent: showScene);
        await tester.pumpAndSettle();
        if (target == 60) expectFloorAtTop(tester, 60);
        checkBar(transparent: showScene);
        expect(backdrop, split ? findsNothing : findsOneWidget);
        if (!split && showScene) {
          final painter = tester.widget<CustomPaint>(backdrop).painter;
          expect((painter! as ThemeScenePainter).scene, scene);
          final sky = Rect.fromLTWH(
            0,
            0,
            narrow.width,
            padding.top + ThemeScenePainter.height,
          );
          expect(tester.getRect(backdrop), sky);
          final ai = find.byTooltip(S.current.topicDetail_aiAssistant);
          expect(ai, findsNothing);
          hasAiModel = true;
          container.invalidate(hasAvailableAiModelProvider);
          await tester.pumpAndSettle();
          expect(ai, findsOneWidget);
          expect(tester.getRect(backdrop), sky);
          checkBar(transparent: true);
        }
        if (showScene) {
          final scroll = tester
              .widget<TopicPostList>(find.byType(TopicPostList))
              .scrollController;
          final top = scroll.position.minScrollExtent;
          scroll.jumpTo(top + 160);
          await tester.pumpAndSettle();
          checkBar(transparent: false);
          scroll.jumpTo(top);
          await tester.pumpAndSettle();
          checkBar(transparent: true);
          tester.view.physicalSize = split ? narrow : wide;
          await tester.pumpAndSettle();
          checkBar(transparent: false);
          expect(backdrop, split ? findsOneWidget : findsNothing);
          tester.view.physicalSize = split ? wide : narrow;
          await tester.pumpAndSettle();
          checkBar(transparent: true);
          expect(backdrop, split ? findsNothing : findsOneWidget);
        }
        if (!split && showScene) {
          await notifier.setBackgroundImage('user-wallpaper.png');
          await notifier.setTransparentEnabled(true);
          await tester.pumpAndSettle();
          expect(backdrop, findsNothing);
          checkBar(transparent: true);
        }
      });
    }
  }

  testWidgets('图片分享等菜单收回后切换工具行，退出时不闪回空选提示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app(embedded: false));
    await tester.pumpAndSettle();

    final bar = find.byType(FluxPageBar);
    final original = tester.element(bar);
    final before = tester.getRect(floor(60));
    final more = find.descendant(
      of: bar,
      matching: find.byTooltip(S.current.topicDetail_moreOptions),
    );
    await tester.tap(more);
    await tester.pumpAndSettle();
    final action = find.text(S.current.topicDetail_generateShareImage);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pump();
    expect(find.byType(ShareSelectionBar), findsNothing);
    for (
      var i = 0;
      i < 40 && find.byType(ShareSelectionBar).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(ShareSelectionBar), findsOneWidget);
    expect(more, findsOneWidget);
    expect(more.hitTestable(), findsNothing);
    expect(tester.element(bar), same(original));
    expect(tester.getRect(floor(60)), before);

    await tester.pumpAndSettle();
    expect(more, findsNothing);
    await tester.tap(find.byKey(const ValueKey('share-post-60')));
    await tester.pumpAndSettle();
    final chip = find.widgetWithText(FluxInputChip, '#60');
    final start = tester.getTopLeft(chip);
    final second = find.byKey(const ValueKey('share-post-61'));
    await tester.tap(second);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final moving = tester.getTopLeft(chip);
    await tester.pumpAndSettle();
    expect(moving.dx, greaterThan(start.dx));
    expect(moving.dx, lessThan(tester.getTopLeft(chip).dx));
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(chip), start);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.widgetWithText(FluxInputChip, '#60'), findsOneWidget);
    expect(find.text(S.current.share_tapAvatar), findsNothing);
    expect(find.text('生成图片 (1)').hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(ShareSelectionBar), findsNothing);
    expect(more, findsOneWidget);
    expect(tester.getRect(floor(60)), before);
  });

  testWidgets('图片分享从第 60 楼只补取主帖，返回后原位加选回复', (tester) async {
    await openImageSelection(tester);
    final before = tester.getTopLeft(floor(60));
    final shortcut = find.text('分享主帖');
    final button = find.widgetWithText(FluxButton, '分享主帖');
    final beforeLoading = tester.getRect(button);
    await tester.tap(shortcut);
    await tester.tap(shortcut);
    await tester.pump();
    expect(
      tester.getRect(
        find.ancestor(
          of: find.descendant(
            of: find.byType(ShareSelectionBar),
            matching: find.byType(FluxSpinner),
          ),
          matching: find.byType(FluxButton),
        ),
      ),
      beforeLoading,
    );
    final request = service.singlePosts.single;
    expect((request.topicId, request.number), (42, 1));
    expect(find.byType(ShareImagePreview), findsNothing);
    final first = _detail(1, 1).postStream.posts.single.copyWith(id: 1234);
    request.result.complete(first);
    await tester.pumpAndSettle();
    expect(sharedPosts(tester), [first]);
    expect(find.text('https://linux.do/t/42/1'), findsOneWidget);
    await tester.tap(find.text('已选 1 层'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(floor(60)), before);
    expect(find.widgetWithText(FluxInputChip, '#1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('share-post-60')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('生成图片 (2)'));
    await tester.pumpAndSettle();
    expect(sharedPosts(tester).map((p) => p.postNumber), [1, 60]);
    expect(service.singlePosts, hasLength(1));
    expect(service.previousCalls, 0);
    expect(service.windows, isEmpty);
    expect(service.detailCalls, 0);
    expect(notifier.firstLoadedPost, 40);
  });

  testWidgets('图片分享已加载主帖时直接预览，关闭后保留当前楼层', (tester) async {
    initialDetail = _detail(1, 99);
    await openImageSelection(tester);
    await tester.tap(find.text('分享主帖'));
    await tester.pumpAndSettle();
    expect(
      sharedPosts(tester).single,
      same(initialDetail.postStream.posts.first),
    );
    expect(service.singlePosts, isEmpty);
    await tester.tap(
      find.descendant(
        of: find.byType(ShareImagePreview),
        matching: find.byTooltip(S.current.common_close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ShareSelectionBar), findsNothing);
    expectFloorAtTop(tester, 60);
  });

  testWidgets('图片分享树形阅读优先用树中更新的主帖', (tester) async {
    initialDetail = _detail(1, 25, total: 25);
    final first = initialDetail.postStream.posts.first.copyWith(
      version: 2,
      cooked: '<p>新正文</p>',
    );
    nestedState = NestedTopicState(
      opPost: first,
      roots: [NestedNode(post: initialDetail.postStream.posts[1])],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await openImageSelection(tester, floor: 1);
    await tester.tap(find.text('分享主帖'));
    await tester.pumpAndSettle();
    expect(sharedPosts(tester).single, same(first));
    expect(service.singlePosts, isEmpty);
  });

  testWidgets('图片分享补取主帖时改选或退出，迟到的请求不会打开预览', (tester) async {
    await openImageSelection(tester);
    final first = _detail(1, 1).postStream.posts.single;
    await tester.tap(find.text('分享主帖'));
    await tester.pump();
    final avatar = find.byKey(const ValueKey('share-post-60'));
    await tester.tap(avatar);
    await tester.pumpAndSettle();
    service.singlePosts.single.result.complete(first);
    await tester.pumpAndSettle();
    expect(find.byType(ShareImagePreview), findsNothing);
    expect(find.widgetWithText(FluxInputChip, '#60'), findsOneWidget);
    await tester.tap(avatar);
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享主帖'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await startImageSelection(tester);
    service.singlePosts.last.result.complete(first);
    await tester.pumpAndSettle();
    expect(find.byType(ShareImagePreview), findsNothing);
    expect(find.text('分享主帖'), findsOneWidget);
  });

  testWidgets('图片分享主帖加载失败可重试，隐藏的主帖不会出图', (tester) async {
    await openImageSelection(tester);
    await tester.tap(find.text('分享主帖'));
    service.singlePosts.single.result.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.share_getPostFailed), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享主帖'));
    service.singlePosts.last.result.complete(
      _detail(1, 1).postStream.posts.single.copyWith(hidden: true),
    );
    await tester.pumpAndSettle();
    expect(find.text(S.current.share_postUnavailable), findsOneWidget);
    expect(find.byType(ShareImagePreview), findsNothing);
    expect(find.text('分享主帖'), findsOneWidget);
  });

  testWidgets('图片分享在详情页原位勾选，跨屏生成后可以回到阅读位置继续选', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app(embedded: false));
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    final position = list.scrollController.offset;
    final before = tester.getTopLeft(floor(60));

    await startImageSelection(tester);
    expect(find.byType(ShareImagePreview), findsNothing);
    expect(find.byType(ShareSelectionBar), findsOneWidget);
    expect(list.scrollController.offset, position);
    expect(tester.getTopLeft(floor(60)), before);
    expect(find.text('分享主帖'), findsOneWidget);
    final groups = find.descendant(
      of: find.byType(ShareSelectionBar),
      matching: find.byType(FluxBarActionGroup),
    );
    expect(groups, findsNWidgets(2));
    final close = tester.getRect(groups.first);
    final share = tester.getRect(groups.last);
    final hint = tester.getRect(find.text('点击头像选择楼层'));
    expect(hint.left - close.right, greaterThanOrEqualTo(FluxSpacing.small));
    expect(share.left, greaterThan(hint.right));
    expect(share.height, close.height);
    // 主操作由按钮自身绘制，分组不能再包一层底色。
    expect(
      tester.widget<FluxBarActionGroup>(groups.last).child,
      isA<FluxButton>(),
    );
    expect(service.singlePosts, isEmpty);
    final first = find.byKey(const ValueKey('share-post-60'));
    expect(
      find.descendant(of: first, matching: find.byType(SmartAvatar)),
      findsWidgets,
    );
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.text('生成图片 (1)'), findsOneWidget);
    expect(find.text('分享主帖'), findsNothing);
    expect(
      tester.widget<FluxBarActionGroup>(groups.last).child,
      isA<FluxButton>(),
    );
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.text('点击头像选择楼层'), findsOneWidget);
    await tester.tap(first);
    await tester.pumpAndSettle();

    list.scrollController.jumpTo(position + 940);
    await tester.pumpAndSettle();
    final next = find.byType(ShareSelectableAvatar).hitTestable().first;
    final other = tester.widget<ShareSelectableAvatar>(next).post;
    expect(other.postNumber, greaterThan(60));
    await tester.tap(next);
    await tester.pumpAndSettle();
    final after = list.scrollController.offset;
    await tester.tap(find.text('生成图片 (2)'));
    await tester.pumpAndSettle();
    final poster = tester.widget<ShareImageWidget>(
      find.byType(ShareImageWidget),
    );
    expect(poster.posts.map((post) => post.postNumber), [60, other.postNumber]);
    expect(find.text('https://linux.do/t/42/60'), findsOneWidget);
    await tester.tap(find.text('已选 2 层'));
    await tester.pumpAndSettle();
    expect(list.scrollController.offset, after);
    expect(find.text('生成图片 (2)'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ShareSelectionBar), findsNothing);
    expect(find.byType(TopicPostList), findsOneWidget);
    expect(list.scrollController.offset, after);
    expect(service.detailCalls, 0);
    expect(service.singlePosts, isEmpty);
  });

  testWidgets('图片分享单楼入口默认勾选当前回复，关闭海报后恢复普通头像', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final actions = tester.widget<PostActionBar>(
      find.byWidgetPredicate(
        (widget) => widget is PostActionBar && widget.post.postNumber == 60,
      ),
    );
    final target = actions.post;
    await tester.tap(
      find.descendant(
        of: find.byWidget(actions),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.icon == AppIcons.moreHoriz,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.post_generateShareImage));
    await tester.pumpAndSettle();
    expect(find.text('生成图片 (1)'), findsOneWidget);
    await tester.tap(find.text('生成图片 (1)'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ShareImageWidget>(find.byType(ShareImageWidget))
          .posts
          .single,
      target,
    );
    await tester.tap(
      find.descendant(
        of: find.byType(ShareImagePreview),
        matching: find.byTooltip(S.current.common_close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ShareSelectionBar), findsNothing);
    expect(find.byKey(const ValueKey('share-post-60')), findsNothing);
    expectFloorAtTop(tester, 60);
  });

  testWidgets('图片分享树形模式的主帖和回复头像都能勾选', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    initialDetail = _detail(1, 25, total: 25);
    nestedState = NestedTopicState(
      opPost: initialDetail.postStream.posts.first,
      roots: [
        for (final post in initialDetail.postStream.posts.skip(1))
          NestedNode(post: post),
      ],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    await startImageSelection(tester);
    for (final n in [2, 1]) {
      final avatar = find.byKey(ValueKey('share-post-$n')).hitTestable();
      await tester.tap(avatar);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('生成图片 (2)'));
    await tester.pumpAndSettle();
    final poster = tester.widget<ShareImageWidget>(
      find.byType(ShareImageWidget),
    );
    expect(poster.posts.map((p) => p.postNumber), [1, 2]);
  });

  Future<void> toggleReadLater(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TopicFilterButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bottom_menu_tile_read_later')));
    await tester.pumpAndSettle();
  }

  List<Object?> recordFeedback(WidgetTester tester) {
    final feedback = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') feedback.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    return feedback;
  }

  testWidgets('长按话题在主楼加载前保存，滑进最新卡片后松手续读已读楼层', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    container.read(appReadyProvider.notifier).state = true;
    final topic = Topic(
      id: 42,
      title: '话题列表里的长文',
      slug: 'preview',
      postsCount: 90,
      replyCount: 89,
      views: 300,
      likeCount: 20,
      categoryId: '1',
      lastReadPostNumber: 60,
      excerpt: '主楼摘要不能充当第 60 楼的摘录',
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            builder: (_, child) =>
                Stack(children: [child!, const ReadLaterBubble()]),
            home: FluxScaffold(
              body: Center(
                child: Builder(
                  builder: (context) => buildTopicItem(
                    context: context,
                    topic: topic,
                    isSelected: false,
                    onTap: () => fail('保存预览不应打开话题'),
                    enableLongPress: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final card = find.byType(PaintedTopicCard);
    final sourceRect = tester.getRect(card);
    await tester.longPress(card);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byTooltip('加入稍后阅读'));
    await tester.pumpAndSettle();
    expect(find.byType(TopicPreviewDialog), findsNothing);
    expect(tester.getRect(card), sourceRect);
    expect(service.detailCalls, 0);
    expect(find.text(S.current.readLater_addedWithHint), findsOneWidget);
    final saved = container.read(readLaterProvider).single;
    expect(saved.scrollToPostNumber, 60);
    expect(saved.excerpt, isNull);
    service.firstPost.complete('<p>迟到的主楼</p>');
    await tester.pump();

    // 数量未变时也要根据当前清单读取目标。
    final store = container.read(readLaterProvider.notifier);
    store.add(
      ReadLaterItem(topicId: 7, title: '其他话题', addedAt: DateTime.now()),
    );
    await tester.pumpAndSettle();
    store.add(saved);
    await tester.pumpAndSettle();
    final feedback = recordFeedback(tester);
    final press = await tester.startGesture(
      tester.getCenter(find.byType(ReadLaterBubble)),
    );
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    expect(find.text('松手取消'), findsOneWidget);
    final latest = find.byKey(const ValueKey('read-later-quick-42'));
    await press.moveTo(tester.getCenter(latest));
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await press.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(feedback, [
      'HapticFeedbackType.lightImpact',
      'HapticFeedbackType.selectionClick',
    ]);
    expect(find.byType(ReadLaterOverlay), findsNothing);
    final opened = tester.widget<TopicDetailPage>(find.byType(TopicDetailPage));
    expect(opened.topicId, 42);
    expect(opened.initialTitle, topic.title);
    expect(opened.scrollToPostNumber, 60);
    expect(container.read(readLaterProvider).map((e) => e.topicId), [42, 7]);

    // 首次请求尚未返回，连续续读也不能再次压入同一个话题。
    final calls = service.detailCalls;
    ReadLaterOverlay.openTopic(saved);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget(find.byType(TopicDetailPage)), same(opened));
    expect(service.detailCalls, calls);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
  });

  testWidgets('滑进后排卡片、滑出和重新进入有不同反馈，松手才在当前话题定位', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    container.read(appReadyProvider.notifier).state = true;
    final store = container.read(readLaterProvider.notifier);
    store.add(
      ReadLaterItem(
        topicId: 42,
        title: '当前话题',
        scrollToPostNumber: 80,
        addedAt: DateTime.now(),
      ),
    );
    store.add(
      ReadLaterItem(topicId: 7, title: '最新加入', addedAt: DateTime.now()),
    );
    await tester.pumpWidget(app(withBubble: true));
    await tester.pumpAndSettle();
    final page = tester.state(find.byType(TopicDetailPage));
    final feedback = recordFeedback(tester);
    final origin = tester.getCenter(find.byType(ReadLaterBubble));
    final press = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    expect(feedback, ['HapticFeedbackType.lightImpact']);
    final second = find.byKey(const ValueKey('read-later-quick-42'));
    final exposedTitle = tester.getTopLeft(second) + const Offset(80, 24);
    await press.moveTo(exposedTitle);
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await press.moveBy(const Offset(2, 1));
    await tester.pump();
    await press.moveTo(origin);
    await tester.pump();
    expect(find.text('松手取消'), findsOneWidget);
    await press.moveTo(exposedTitle);
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    expect(feedback, [
      'HapticFeedbackType.lightImpact',
      'HapticFeedbackType.selectionClick',
      'HapticFeedbackType.mediumImpact',
      'HapticFeedbackType.selectionClick',
    ]);
    expectFloorAtTop(tester, 60);
    await press.up();
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(TopicDetailPage)), same(page));
    expectFloorAtTop(tester, 80);
    expect(navigatorKey.currentState!.canPop(), isFalse);
    expect(service.detailCalls, 0);
  });

  testWidgets('稍后阅读从提示打开清单，移除最后一条后可在详情页撤销', (tester) async {
    await toggleReadLater(tester);
    final saved = container.read(readLaterProvider).single;
    expect(saved.topicId, 42);
    expect(saved.scrollToPostNumber, 60);
    expect(saved.excerpt, 'Content for floor 60.');
    await tester.tap(find.text('查看'));
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    expect(find.text('读到 #60'), findsOneWidget);

    await tester.tap(find.byTooltip('移除'));
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsNothing);
    expect(container.read(readLaterProvider), isEmpty);
    expect(find.byType(TopicDetailPage), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(readLaterProvider).single, same(saved));

    await tester.tap(find.byKey(const ValueKey('bottom_menu_tile_read_later')));
    await tester.pumpAndSettle();
    expect(container.read(readLaterProvider), isEmpty);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(readLaterProvider).single, same(saved));
  });

  testWidgets('点击当前话题的稍后阅读卡片只收起清单，不重复打开详情或重置位置', (tester) async {
    await toggleReadLater(tester);
    final saved = container.read(readLaterProvider).single;
    final page = tester.state(find.byType(TopicDetailPage));
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.scrollController.jumpTo(list.scrollController.offset + 25);
    await tester.pumpAndSettle();
    final offset = list.scrollController.offset;
    await tester.tap(find.text('查看'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(ReadLaterOverlay),
        matching: find.text(saved.title),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsNothing);
    expect(navigatorKey.currentState!.canPop(), isFalse);
    expect(tester.state(find.byType(TopicDetailPage)), same(page));
    expect(list.scrollController.offset, closeTo(offset, 0.5));
    expect(service.detailCalls, 0);
    expect(container.read(readLaterProvider).single, same(saved));
  });

  testWidgets('全屏话题页续读另一个楼层时原地定位，可回到原阅读位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app(embedded: false));
    await tester.pumpAndSettle();
    final page = tester.state(find.byType(TopicDetailPage));
    final saved = ReadLaterItem(
      topicId: 42,
      title: '话题',
      scrollToPostNumber: 80,
      addedAt: DateTime.now(),
    );
    ReadLaterOverlay.openTopic(saved);
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(TopicDetailPage)), same(page));
    expectFloorAtTop(tester, 80);
    expect(find.text('回到 #60'), findsOneWidget);
    expect(service.detailCalls, 0);

    ReadLaterOverlay.openTopic(
      ReadLaterItem(topicId: 42, title: saved.title, addedAt: DateTime.now()),
    );
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 80);
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets('内层话题可原地续读，根导航打开其他页面后不改变后台阅读位置', (tester) async {
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app(nestedNavigator: true));
    await tester.pumpAndSettle();
    final root = navigatorKey.currentState!;
    expect(TopicDetailPage.resumeIfCurrent(root, topicId: 42), isTrue);
    expect(TopicDetailPage.resumeIfCurrent(root, topicId: 7), isFalse);
    unawaited(
      root.push<void>(
        InteractionPageRoute(
          builder: (_) => const FluxScaffold(body: Text('其他页面')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    ReadLaterOverlay.openTopic(
      ReadLaterItem(
        topicId: 42,
        title: '话题',
        scrollToPostNumber: 80,
        addedAt: DateTime.now(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final opened = tester.widget<TopicDetailPage>(find.byType(TopicDetailPage));
    expect(opened.embeddedMode, isFalse);
    expect(opened.scrollToPostNumber, 80);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('其他页面'), findsOneWidget);
    root.pop();
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 60);
  });

  testWidgets('本机最近浏览只记录实际显示的话题，退出时更新阅读楼层', (tester) async {
    addTearDown(() => disposePage(tester));
    (container.read(currentUserProvider.notifier) as _CurrentUser).signIn();
    await tester.pumpWidget(app(parentActive: false));
    await tester.pumpAndSettle();
    expect(container.read(recentlyViewedTopicsProvider), isEmpty);

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final topic = container.read(recentlyViewedTopicsProvider).single;
    expect(topic.id, 42);
    expect(topic.lastReadPostNumber, 60);
    expect(
      prefs.getString('recently_viewed_topics_v1'),
      isNot(contains('Content for floor')),
    );

    await tester.pumpWidget(app(initialFloor: 70));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    container.invalidate(recentlyViewedTopicsProvider);
    expect(
      container.read(recentlyViewedTopicsProvider).single.lastReadPostNumber,
      70,
    );
  });

  testWidgets('后台标签不接管续读，切回前台后才复用原实例', (tester) async {
    addTearDown(() => disposePage(tester));
    await tester.pumpWidget(app(parentActive: false));
    await tester.pumpAndSettle();
    final page = tester.state(find.byType(TopicDetailPage));
    final root = navigatorKey.currentState!;
    expect(TopicDetailPage.resumeIfCurrent(root, topicId: 42), isFalse);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(TopicDetailPage)), same(page));
    expect(TopicDetailPage.resumeIfCurrent(root, topicId: 42), isTrue);
  });

  testWidgets('稍后阅读已满时可直接查看，连续打开只展示一层且不丢失条目', (tester) async {
    final store = container.read(readLaterProvider.notifier);
    for (var i = 1; i <= maxReadLaterItems; i++) {
      store.add(
        ReadLaterItem(topicId: i, title: '话题 $i', addedAt: DateTime.now()),
      );
    }
    final original = container.read(readLaterProvider);
    await toggleReadLater(tester);
    expect(
      find.text(S.current.topicDetail_readLaterFull(maxReadLaterItems)),
      findsOneWidget,
    );
    await tester.tap(find.text('查看'));
    unawaited(ReadLaterOverlay.show());
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsNothing);
    expect(container.read(readLaterOverlayOpenProvider), isFalse);
    expect(container.read(readLaterProvider), same(original));
  });

  for (final aiPaging in [true, false]) {
    testWidgets('底栏缓慢横拖可定位楼层，${aiPaging ? '左拖时 AI 分页保持原位' : '右拖时详情页保持打开'}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 812);
      tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
      addTearDown(tester.view.reset);
      hasAiModel = aiPaging;
      initialDetail = _detail(1, 120);
      await prefs.setBool('ai_chat_guide_shown', true);
      await container
          .read(preferencesProvider.notifier)
          .setAiSwipeEntry(aiPaging);
      await tester.pumpWidget(app(embedded: false, withFullscreenBack: true));
      await tester.pumpAndSettle();

      final bar = find.byType(TopicBarGestures);
      final route = ModalRoute.of(tester.element(bar))!;
      final progress = tester.widget<TopicBarGestures>(bar);
      final start = progress.streamIndexListenable.value;
      final dx = aiPaging ? -1.0 : 1.0;
      expect(route.popGestureEnabled, isTrue);
      final finger = await tester.startGesture(tester.getCenter(bar));
      await finger.moveBy(Offset(dx * 5, 1));
      await tester.pump(const Duration(milliseconds: 16));
      final beforeThreshold = progress.scrubIndexNotifier.value;
      // 累计横移 11，超过设备阈值 8，仍低于框架的默认阈值 18。
      await finger.moveBy(Offset(dx * 6, 1));
      await tester.pump(const Duration(milliseconds: 16));
      final firstPreview = progress.scrubIndexNotifier.value;
      await finger.moveBy(Offset(dx * 54, 0));
      await tester.pump();

      final pageDuringDrag = aiPaging
          ? tester
                .widget<DirectionalPageView>(find.byType(DirectionalPageView))
                .controller!
                .page
          : null;
      final backDuringDrag = route.navigator!.userGestureInProgress;
      final target = progress.scrubIndexNotifier.value;
      await finger.up();
      await tester.pumpAndSettle();
      try {
        if (aiPaging) expect(pageDuringDrag, 0);
        expect(backDuringDrag, isFalse);
        expect(beforeThreshold, isNull);
        expect(firstPreview, isNotNull);
        expect(target, aiPaging ? lessThan(start) : greaterThan(start));
        expect(route.isCurrent, isTrue);
        expectFloorAtTop(tester, target!);
      } finally {
        await disposePage(tester);
      }
    });
  }

  testWidgets('帖子斜向竖滑不切 AI 页，明确横滑可往返且保留阅读位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    addTearDown(() => disposePage(tester));
    hasAiModel = true;
    initialDetail = _detail(1, 120);
    await prefs.setBool('ai_chat_guide_shown', true);
    await container.read(preferencesProvider.notifier).setAiSwipeEntry(true);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final pager = tester
        .widget<DirectionalPageView>(find.byType(DirectionalPageView))
        .controller!;
    final scroll = tester
        .widget<TopicPostList>(find.byType(TopicPostList))
        .scrollController;
    final before = scroll.offset;
    final diagonal = await tester.startGesture(const Offset(250, 400));
    await diagonal.moveBy(const Offset(-24, -12));
    await diagonal.moveBy(const Offset(-10, -40));
    await diagonal.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(scroll.offset, greaterThan(before + 60));
    expect(pager.page, 0);
    await diagonal.cancel();
    await tester.pumpAndSettle();
    final readingOffset = scroll.offset;
    await tester.dragFrom(
      const Offset(320, 400),
      const Offset(-280, -20),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(pager.page, 1);
    expect(find.byType(AiChatPage), findsOneWidget);
    await tester.dragFrom(
      const Offset(70, 400),
      const Offset(280, -20),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(pager.page, 0);
    expect(scroll.offset, closeTo(readingOffset, 0.5));
  });

  testWidgets('手机连续跳转后逐级回到原楼内偏移，收起底栏同步隐藏、展开后可返回', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    var list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.scrollController.jumpTo(list.scrollController.offset + 35);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(floor(60)).dy;
    list.onJumpToPost(80);
    await tester.pumpAndSettle();
    expect(find.text('回到 #60'), findsOneWidget);
    list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.scrollController.jumpTo(list.scrollController.offset + 25);
    await tester.pumpAndSettle();
    final second = tester.getTopLeft(floor(80)).dy;
    list.onJumpToPost(50);
    await tester.pumpAndSettle();
    expect(find.text('回到 #80'), findsOneWidget);
    final overlay = tester.widget<TopicDetailOverlay>(
      find.byType(TopicDetailOverlay),
    );
    (overlay.showBottomBarListenable as ValueNotifier<bool>).value = true;
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TopicFilterButton));
    await tester.pumpAndSettle();
    expect(overlay.menuSession!.active, isTrue);
    final returnOpacity = find.descendant(
      of: find.byKey(const ValueKey('reading_return_button')),
      matching: find.byType(AnimatedOpacity),
    );
    expect(tester.widget<AnimatedOpacity>(returnOpacity).opacity, 0);
    expect(find.text('回到 #80').hitTestable(), findsNothing);
    await tester.tap(find.byKey(const ValueKey('bottom_menu_footer_close')));
    await tester.pumpAndSettle();
    expect(overlay.menuSession!.active, isFalse);
    expect(tester.widget<AnimatedOpacity>(returnOpacity).opacity, 1);
    expect(find.text('回到 #80').hitTestable(), findsOneWidget);
    // 下滑隐藏底栏时返回入口同步收起，不遮挡阅读正文。
    (overlay.showBottomBarListenable as ValueNotifier<bool>).value = false;
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(returnOpacity).opacity, 0);
    expect(find.text('回到 #80').hitTestable(), findsNothing);
    // 重新唤出底栏后入口恢复可见并可逐级返回。
    (overlay.showBottomBarListenable as ValueNotifier<bool>).value = true;
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(returnOpacity).opacity, 1);
    await tester.tap(find.text('回到 #80'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(floor(80)).dy, closeTo(second, .5));
    expect(find.text('回到 #60'), findsOneWidget);
    await tester.tap(find.text('回到 #60'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(floor(60)).dy, closeTo(origin, .5));
    expect(find.text('回到 #60'), findsNothing);
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onAction(ProgressGestureAction.nextPost);
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 61);
    // 顺序翻帖不弹出返回入口。
    expect(find.text('回到 #60'), findsNothing);
    await disposePage(tester);
  });

  testWidgets('树形连续跳转返回上下文，再恢复完整话题的展开状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    initialDetail = _detail(1, 99);
    nestedState = NestedTopicState(
      opPost: initialDetail.postStream.posts.first,
      roots: [
        for (final post in initialDetail.postStream.posts.skip(1))
          NestedNode(post: post),
      ],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    var list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    list.session!.expanded[12] = true;
    // 触发阅读取样，将展开状态纳入本次阅读锚点。
    list.scrollController.jumpTo(list.scrollController.offset + 1);
    await tester.pumpAndSettle();
    final original = list.session!.position!;
    list.onJumpToPost(80);
    await tester.pumpAndSettle();
    expect(find.text('回到 #${original.postNumber}'), findsOneWidget);
    list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    expect(list.params.targetPostNumber, 80);
    list.onJumpToPost(40);
    await tester.pumpAndSettle();
    final returnButton = tester.widget<TopicReturnButton>(
      find.byType(TopicReturnButton),
    );
    final saved = returnButton.history.target!;
    await tester.tap(find.text('回到 #${saved.postNumber}'));
    await tester.pumpAndSettle();
    list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    expect(list.params.targetPostNumber, 80);
    expect(list.session!.position!.offset, closeTo(saved.offset, 1));
    await tester.tap(find.text('回到 #${original.postNumber}'));
    await tester.pumpAndSettle();
    list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    expect(list.params.targetPostNumber, isNull);
    expect(list.session!.expanded[12], isTrue);
    expect(returnButton.history.target, isNull);
    await disposePage(tester);
  });

  testWidgets('树形返回完整话题先加载目标分支，失败可原地重试', (tester) async {
    initialDetail = _detail(1, 99);
    final posts = initialDetail.postStream.posts;
    nestedState = NestedTopicState(
      opPost: posts.first,
      roots: [for (final post in posts.skip(1)) NestedNode(post: post)],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    final source = find.byWidgetPredicate(
      (widget) => widget is NestedPostAnchor && widget.postNumber == 3,
    );
    await tester.ensureVisible(source);
    await tester.pumpAndSettle();
    var list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    final origin = list.session!.position!;
    expect(origin.postNumber, greaterThan(1));
    list.onJumpToPost(80);
    await tester.pumpAndSettle();
    final label = '回到 #${origin.postNumber}';
    await tester.tap(find.text(label));
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    list = tester.widget<NestedPostList>(
      find.byType(NestedPostList, skipOffstage: false),
    );
    expect(list.params.targetPostNumber, 80);
    service.nestedContext.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    expect(find.text(label), findsOneWidget);
    expect(list.params.targetPostNumber, 80);
    await tester.tap(find.text(label));
    await tester.pump();
    service.nestedContext.complete(
      NestedContextResponse(
        targetPost: NestedNode(
          post: posts.firstWhere(
            (post) => post.postNumber == origin.postNumber,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    expect(list.params.targetPostNumber, isNull);
    expect(list.session!.position!.postNumber, origin.postNumber);
    expect(list.session!.position!.offset, closeTo(origin.offset, 1));
    expect(find.text(label), findsNothing);
    await disposePage(tester);
  });

  testWidgets('树形目标请求失败后可以重新加载同一目标', (tester) async {
    initialDetail = _detail(1, 99);
    nestedState = NestedTopicState(
      opPost: initialDetail.postStream.posts.first,
      roots: [
        for (final post in initialDetail.postStream.posts.skip(1))
          NestedNode(post: post),
      ],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    var list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    final origin = list.session!.position!;
    failNestedContext = true;
    list.onJumpToPost(80);
    await tester.pumpAndSettle();
    list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    expect(list.params.targetPostNumber, isNull);
    expect(find.text('回到 #${origin.postNumber}'), findsNothing);
    failNestedContext = false;
    list.onJumpToPost(80);
    await tester.pumpAndSettle();
    list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    expect(list.params.targetPostNumber, 80);
    expect(find.text('回到 #${origin.postNumber}'), findsOneWidget);
    await disposePage(tester);
  });

  for (final fromProgress in [false, true]) {
    testWidgets('树形${fromProgress ? '进度索引' : '回复'}跳转加载上下文期间持续显示骨架', (
      tester,
    ) async {
      initialDetail = _detail(1, 99);
      nestedState = NestedTopicState(
        opPost: initialDetail.postStream.posts.first,
        roots: [
          for (final post in initialDetail.postStream.posts.skip(1))
            NestedNode(post: post),
        ],
      );
      await container
          .read(preferencesProvider.notifier)
          .setDefaultNestedView(true);
      await tester.pumpWidget(app(initialFloor: 1));
      await tester.pumpAndSettle();
      final target = fromProgress ? 110 : 80;
      final pending = pendingContexts[target] = Completer<void>();
      if (fromProgress) {
        final bar = tester.widget<TopicDetailOverlay>(
          find.byType(TopicDetailOverlay),
        );
        bar.onScrubCommit(target);
        await tester.pump();
        expect(find.byType(PostListSkeleton), findsOneWidget);
        service.windows.single.result.complete(
          _detail(target, target).postStream,
        );
      } else {
        tester
            .widget<NestedPostList>(find.byType(NestedPostList))
            .onJumpToPost(target);
      }
      await tester.pump();
      expect(find.byType(PostListSkeleton), findsOneWidget);
      expect(find.byType(NestedPostList), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(PostListSkeleton), findsOneWidget);
      if (fromProgress) {
        final bar = tester.widget<TopicDetailOverlay>(
          find.byType(TopicDetailOverlay),
        );
        expect(bar.streamIndexListenable.value, target);
      }
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byType(PostListSkeleton), findsNothing);
      final list = tester.widget<NestedPostList>(find.byType(NestedPostList));
      expect(list.params.targetPostNumber, target);
      final anchor = find.byWidgetPredicate(
        (widget) => widget is NestedPostAnchor && widget.postNumber == target,
      );
      expect(
        tester
            .getRect(find.byType(NestedPostList))
            .overlaps(tester.getRect(anchor)),
        isTrue,
      );
      await disposePage(tester);
    });
  }

  testWidgets('树形跳转失败保留原位置，改选后迟到上下文不覆盖新目标', (tester) async {
    initialDetail = _detail(1, 99);
    nestedState = NestedTopicState(
      opPost: initialDetail.postStream.posts.first,
      roots: [
        for (final post in initialDetail.postStream.posts.skip(1))
          NestedNode(post: post),
      ],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    final list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    final origin = list.scrollController.offset;
    final failed = pendingContexts[80] = Completer<void>();
    list.onJumpToPost(80);
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    failed.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    expect(list.scrollController.offset, closeTo(origin, .5));
    final stale = pendingContexts[80] = Completer<void>();
    list.onJumpToPost(80);
    await tester.pump();
    final latest = pendingContexts[40] = Completer<void>();
    list.onJumpToPost(40);
    await tester.pump();
    stale.complete();
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    latest.complete();
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    expect(
      tester
          .widget<NestedPostList>(find.byType(NestedPostList))
          .params
          .targetPostNumber,
      40,
    );
    await disposePage(tester);
  });

  testWidgets('宽屏返回入口在阅读侧栏，连续探索合并过路站，关闭后下一次跳转建立新记录', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final rail = tester.widget<TopicReadingRail>(find.byType(TopicReadingRail));
    rail.onJumpToIndex(80);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(TopicReadingRail),
        matching: find.text('回到 #60'),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<TopicReturnButton>(find.byType(TopicReturnButton)).style,
      TopicReturnButtonStyle.rail,
    );
    // 未滚动停留时继续拖时间线探索，过路站 #80 不堆叠成额外层级。
    rail.onJumpToIndex(70);
    await tester.pumpAndSettle();
    expect(find.text('回到 #60'), findsOneWidget);
    expect(find.text('回到 #80'), findsNothing);
    await tester.tap(find.byTooltip('清除返回记录'));
    await tester.pumpAndSettle();
    expect(find.text('回到 #60'), findsNothing);
    rail.onJumpToIndex(50);
    await tester.pumpAndSettle();
    expect(find.text('回到 #70'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('远端返回加载失败保留记录和阅读位置，重试后恢复偏移', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.scrollController.jumpTo(list.scrollController.offset + 32);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(floor(60)).dy;
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onScrubCommit(110);
    final window = service.windows.single;
    window.result.complete(
      _detail(window.ids.first, window.ids.last).postStream,
    );
    await tester.pumpAndSettle();
    expect(find.text('回到 #60'), findsOneWidget);
    await tester.tap(find.text('回到 #60'));
    await tester.pump();
    service.windows.last.result.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.text('回到 #60'), findsOneWidget);
    expectFloorAtTop(tester, 110);
    await tester.tap(find.text('回到 #60'));
    await tester.pump();
    final retry = service.windows.last;
    retry.result.complete(_detail(retry.ids.first, retry.ids.last).postStream);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(floor(60)).dy, closeTo(origin, .5));
    expect(find.text('回到 #60'), findsNothing);
    await disposePage(tester);
  });

  testWidgets('查看回复远端跳转立即显示骨架，等待定位完成后展示目标楼层', (tester) async {
    final original = initialDetail.postStream;
    initialDetail = initialDetail.copyWith(
      postStream: PostStream(
        stream: original.stream,
        posts: [
          for (final post in original.posts)
            post.postNumber == 60 ? post.copyWith(replyCount: 1) : post,
        ],
      ),
    );
    // 回复预览已缓存，但目标楼层仍在正文窗口之外。
    InlinePostsStore.acquire('navigation-test').save(
      InlinePostsKind.replies,
      60,
      posts: _detail(110, 110).postStream.posts,
      expanded: false,
    );
    InlinePostsStore.release('navigation-test');
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final actions = tester.widget<PostActionBar>(
      find.byWidgetPredicate(
        (widget) => widget is PostActionBar && widget.post.postNumber == 60,
      ),
    );
    actions.onToggleReplies();
    await tester.pumpAndSettle();
    final reply = find.byType(EmbeddedReplyTile);
    await tester.ensureVisible(reply);
    await tester.pumpAndSettle();
    await tester.tap(reply);
    await tester.pump();
    expect(service.detailCalls, 1);
    expect(find.byType(PostListSkeleton), findsOneWidget);
    expect(floor(60), findsNothing);
    expect(floor(110), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PostListSkeleton), findsOneWidget);
    service.refresh.complete(_detail(101, 120));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(PostListSkeleton).evaluate().isEmpty) {
        expectFloorAtTop(tester, 110);
        break;
      }
    }
    expect(find.byType(PostListSkeleton), findsNothing);
    expectFloorAtTop(tester, 110);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TopicPostList>(find.byType(TopicPostList))
          .highlightPostNumber,
      110,
    );
    await disposePage(tester);
  });

  testWidgets('引用跳转请求迟到或失败时不覆盖新位置和返回记录', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    var list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.onJumpToPost(20);
    final pending = service.refresh;
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    list.onJumpToPost(80);
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    pending.complete(_detail(10, 29));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 80);
    expect(find.text('回到 #60'), findsOneWidget);
    list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.onJumpToPost(20);
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    service.refresh.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    expectFloorAtTop(tester, 80);
    expect(find.text('回到 #60'), findsOneWidget);
    expect(
      tester
          .widget<TopicReturnButton>(find.byType(TopicReturnButton))
          .history
          .returning,
      isFalse,
    );
    list.onJumpToPost(20);
    await tester.tap(find.byTooltip('清除返回记录'));
    service.refresh.complete(_detail(10, 29));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 80);
    expect(find.text('回到 #60'), findsNothing);
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onAction(ProgressGestureAction.nextPost);
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 81);
    await disposePage(tester);
  });

  for (final staleFails in [false, true]) {
    testWidgets('远端跳转改选后旧请求${staleFails ? '失败' : '返回'}不会收起新目标的骨架', (
      tester,
    ) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
      list.onJumpToPost(20);
      final stale = service.refresh;
      await tester.pump();
      list.onJumpToPost(110);
      await tester.pump();
      if (staleFails) {
        stale.completeError(StateError('旧请求失败'));
      } else {
        stale.complete(_detail(10, 29));
      }
      await tester.pump();
      expect(find.byType(PostListSkeleton), findsOneWidget);
      expect(notifier.firstLoadedPost, 40);
      service.refresh.complete(_detail(101, 120));
      await tester.pumpAndSettle();
      expect(find.byType(PostListSkeleton), findsNothing);
      expectFloorAtTop(tester, 110);
      expect(find.text('回到 #60'), findsOneWidget);
      await disposePage(tester);
    });
  }

  testWidgets('远端回复窗口为空时恢复原阅读偏移，重试后正常定位', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.scrollController.jumpTo(list.scrollController.offset + 32);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(floor(60)).dy;
    list.onJumpToPost(110);
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    service.refresh.complete(_detail(1, 0));
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    expect(tester.getTopLeft(floor(60)).dy, closeTo(origin, .5));
    expect(find.text('回到 #60'), findsNothing);
    list.onJumpToPost(110);
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    service.refresh.complete(_detail(101, 120));
    await tester.pumpAndSettle();
    expect(find.byType(PostListSkeleton), findsNothing);
    expectFloorAtTop(tester, 110);
    await disposePage(tester);
  });

  testWidgets('原楼层已删除时返回附近楼层并移除这次返回记录', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onScrubCommit(110);
    final window = service.windows.single;
    window.result.complete(
      _detail(window.ids.first, window.ids.last).postStream,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('回到 #60'));
    await tester.pump();
    final request = service.windows.last;
    final nearby = _detail(request.ids.first, request.ids.last).postStream;
    final remaining = PostStream(
      posts: nearby.posts.where((post) => post.postNumber != 60).toList(),
      stream: nearby.stream.where((id) => id != 60).toList(),
    );
    request.result.complete(remaining);
    await tester.pump();
    service.refresh.complete(_detail(40, 99).copyWith(postStream: remaining));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 61);
    expect(find.text('回到 #60'), findsNothing);
    await disposePage(tester);
  });

  testWidgets('本地定位尚未完成时改选远端楼层，迟到定位不覆盖新请求', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.onJumpToPost(80);
    list.onJumpToPost(20);
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    service.refresh.complete(_detail(10, 29));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 20);
    expect(find.text('回到 #60'), findsOneWidget);
    await disposePage(tester);
  });

  testWidgets('切到树形后返回平铺记录，加载失败保留树形且成功恢复偏移', (tester) async {
    initialDetail = _detail(1, 99);
    nestedState = NestedTopicState(
      opPost: initialDetail.postStream.posts.first,
      roots: [
        for (final post in initialDetail.postStream.posts.skip(1))
          NestedNode(post: post),
      ],
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.scrollController.jumpTo(list.scrollController.offset + 32);
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(floor(60)).dy;
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onScrubCommit(110);
    final window = service.windows.single;
    window.result.complete(
      _detail(window.ids.first, window.ids.last).postStream,
    );
    await tester.pumpAndSettle();
    final overlay = tester.widget<TopicDetailOverlay>(
      find.byType(TopicDetailOverlay),
    );
    overlay.filter.onShowNestedView!();
    await tester.pumpAndSettle();
    final nestedList = tester.widget<NestedPostList>(
      find.byType(NestedPostList),
    );
    expect(nestedList.params.targetPostNumber, isNull);
    expect(nestedList.nestedState.contextMode, isFalse);
    await tester.tap(find.text('回到 #60'));
    await tester.pump();
    service.refresh.completeError(StateError('暂时离线'));
    await tester.pumpAndSettle();
    expect(find.byType(NestedPostList), findsOneWidget);
    expect(find.text('回到 #60'), findsOneWidget);
    await tester.tap(find.text('回到 #60'));
    await tester.pump();
    service.refresh.complete(_detail(40, 99));
    await tester.pumpAndSettle();
    expect(find.byType(TopicPostList), findsOneWidget);
    expect(tester.getTopLeft(floor(60)).dy, closeTo(origin, .5));
    expect(find.text('回到 #60'), findsNothing);
    await disposePage(tester);
  });

  testWidgets('带目录的长首帖滚到底时，末尾内容能完整移到两个悬浮按钮上方', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);
    final detail = _detail(1, 1, total: 1);
    initialDetail = detail.copyWith(
      postStream: PostStream(
        stream: detail.postStream.stream,
        posts: [
          detail.postStream.posts.single.copyWith(
            cooked: List.generate(
              16,
              (i) => '<h2>章节 ${i + 1}</h2><p>章节内容</p>',
            ).join(),
          ),
        ],
      ),
    );
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    final scroll = list.scrollController;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final toc = find.byType(TopicTocFab);
    expect(toc.hitTestable(), findsOneWidget);
    expect(findFluxTooltip('回到顶部').hitTestable(), findsOneWidget);
    final padding = find.byKey(const ValueKey('bottom-padding'));
    expect(
      tester.getTopLeft(toc).dy - tester.getTopLeft(padding).dy,
      closeTo(TopicBottomBarMetrics.gap, 0.5),
    );
    final extent = scroll.position.maxScrollExtent;
    final overlay = tester.widget<TopicDetailOverlay>(
      find.byType(TopicDetailOverlay),
    );
    (overlay.showBottomBarListenable as ValueNotifier<bool>).value = false;
    await tester.pumpAndSettle();
    expect(scroll.position.maxScrollExtent, extent);
    expect(scroll.offset, closeTo(extent, 0.5));
    await disposePage(tester);
  });

  testWidgets('树形视图悬浮按钮同尺寸同列排列，随底栏移动且保留跳转功能', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    initialDetail = _detail(1, 3, total: 3);
    final posts = initialDetail.postStream.posts;
    nestedState = NestedTopicState(
      opPost: posts.first,
      roots: [
        NestedNode(
          post: posts[1].copyWith(
            cooked: List.filled(40, '<p>用于滚动定位的长回复内容。</p>').join(),
          ),
        ),
        NestedNode(
          post: posts[2].copyWith(
            cooked: List.filled(40, '<p>最后一条主回复的内容。</p>').join(),
          ),
        ),
      ],
    );
    await container
        .read(preferencesProvider.notifier)
        .setDefaultNestedView(true);
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    final list = tester.widget<NestedPostList>(find.byType(NestedPostList));
    list.scrollController.jumpTo(600);
    await tester.pumpAndSettle();

    final overlay = tester.widget<TopicDetailOverlay>(
      find.byType(TopicDetailOverlay),
    );
    final bottomBar = overlay.showBottomBarListenable as ValueNotifier<bool>;
    final backToTop = overlay.showBackToTopListenable as ValueNotifier<bool>;
    bottomBar.value = true;
    backToTop.value = true;
    await tester.pumpAndSettle();

    final nextFab = find.byWidgetPredicate(
      (widget) => widget is FluxFloatingButton && widget.tooltip == '下一条主回复',
    );
    final topFab = find.byWidgetPredicate(
      (widget) => widget is FluxFloatingButton && widget.tooltip == '回到顶部',
    );
    final nextRect = tester.getRect(nextFab);
    final topRect = tester.getRect(topFab);
    expect(nextRect.size, topRect.size);
    expect(nextRect.right, topRect.right);
    expect(topRect.top - nextRect.bottom, TopicBottomBarMetrics.gap);
    expect(nextFab.hitTestable(), findsOneWidget);
    expect(topFab.hitTestable(), findsOneWidget);

    bottomBar.value = false;
    await tester.pumpAndSettle();
    expect(topFab.hitTestable(), findsNothing);
    expect(nextFab.hitTestable(), findsOneWidget);
    expect(tester.getRect(nextFab).top, greaterThan(nextRect.top));
    bottomBar.value = true;
    await tester.pumpAndSettle();
    expect(tester.getRect(nextFab), nextRect);

    tester.view.physicalSize = const Size(900, 812);
    await tester.pumpAndSettle();
    final tabletNextRect = tester.getRect(nextFab);
    final tabletTopRect = tester.getRect(topFab);
    expect(tabletNextRect.size, tabletTopRect.size);
    expect(tabletNextRect.right, tabletTopRect.right);
    expect(
      tabletTopRect.top - tabletNextRect.bottom,
      TopicBottomBarMetrics.gap,
    );

    tester.view.physicalSize = const Size(1500, 900);
    await tester.pumpAndSettle();
    expect(find.byType(TopicDetailOverlay), findsNothing);
    expect(
      find
          .descendant(
            of: find.byType(TopicReadingRail),
            matching: find.byTooltip('下一条主回复'),
          )
          .hitTestable(),
      findsOneWidget,
    );
    tester.view.physicalSize = const Size(390, 812);
    await tester.pumpAndSettle();
    expect(nextFab.hitTestable(), findsOneWidget);
    await tester.tap(nextFab);
    await tester.pumpAndSettle();
    expect(list.session?.position?.rootPostNumber, 3);
    expect(nextFab.hitTestable(), findsNothing);
    bottomBar.value = true;
    list.scrollController.jumpTo(
      list.scrollController.position.maxScrollExtent,
    );
    await tester.pumpAndSettle();
    final padding = find.byKey(const ValueKey('bottom-inset'));
    expect(
      tester.getTopLeft(topFab).dy - tester.getTopLeft(padding).dy,
      closeTo(TopicBottomBarMetrics.gap, 0.5),
    );
    await tester.tap(topFab);
    await tester.pumpAndSettle();
    expect(list.scrollController.offset, 0);
    overlay.filter.onShowNestedView!();
    await tester.pumpAndSettle();
    expect(find.byType(NestedPostList), findsNothing);
    expect(nextFab, findsNothing);
    expect(overlay.nextRootListenable!.value, isNull);
    overlay.filter.onShowNestedView!();
    await tester.pumpAndSettle();
    expect(nextFab.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  });

  testWidgets('松手后的第一帧定位到屏外已加载楼层，与底栏收起动画同时进行', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 720);
    addTearDown(tester.view.reset);
    final original = initialDetail.postStream;
    // 模拟前面有删楼，进度索引和实际楼号不同。
    final stream = original.stream.where((id) => id != 8).toList();
    initialDetail = initialDetail.copyWith(
      postStream: PostStream(stream: stream, posts: original.posts),
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final bar = find.byType(TopicBarGestures);
    final finger = await tester.startGesture(tester.getCenter(bar));
    await finger.moveBy(const Offset(58, 0));
    await tester.pumpAndSettle();
    final targetIndex = tester
        .widget<TopicBarGestures>(bar)
        .scrubIndexNotifier
        .value!;
    final target = stream[targetIndex - 1];
    final selectedCounter = find.descendant(
      of: bar,
      matching: find.text('$targetIndex / ${stream.length}'),
    );
    expect(original.posts.any((post) => post.postNumber == target), isTrue);
    expect(floor(target), findsNothing, reason: '目标正文已在内存，列表尚未创建该行');
    expect(selectedCounter, findsOneWidget);

    await finger.up();
    await tester.pump();
    expectFloorAtTop(tester, target);
    expect(find.byType(TopicScrubIndicator), findsOneWidget);
    expect(selectedCounter, findsOneWidget, reason: '底栏收起的第一帧应保留已确认的位置');
    await tester.pump(const Duration(milliseconds: 16));
    expect(selectedCounter, findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(TopicScrubIndicator), findsNothing);
    expect(
      tester.widget<TopicBarGestures>(bar).streamIndexListenable.value,
      targetIndex,
    );
    await disposePage(tester);
  });

  testWidgets('整帖已在一屏内时，连续确认楼层后恢复实际阅读位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1600);
    addTearDown(tester.view.reset);
    initialDetail = _detail(1, 3, total: 3);
    await tester.pumpWidget(app(initialFloor: 3));
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    final viewport = list.scrollController.position;
    expect(viewport.maxScrollExtent, viewport.minScrollExtent);
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    final index = bar.streamIndexListenable;
    final position = bar.readingPositionListenable!;
    expect(index.value, 3);
    expect(position.value, 3);

    bar.onScrubCommit(1);
    expect(index.value, 1);
    bar.onScrubCommit(2);
    expect(index.value, 2);
    expect(position.value, 1);
    await tester.pumpAndSettle();
    expect(index.value, 3, reason: '视口未移动，也应交还给实际可见楼层');
    expect(position.value, 3);
    await disposePage(tester);
  });

  testWidgets('远端选楼首帧显示目标和骨架，一次取回目标与相邻正文', (tester) async {
    final original = initialDetail.postStream;
    final stream = original.stream.where((id) => id != 8).toList();
    // 模拟按票排序，窗口首尾的楼号不再包住目标。
    final first = stream.indexOf(101);
    stream[first] = 120;
    stream[stream.length - 1] = 101;
    initialDetail = initialDetail.copyWith(
      postStream: PostStream(posts: original.posts, stream: stream),
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    final targetIndex = stream.indexOf(110) + 1;
    bar.onScrubCommit(targetIndex);
    await tester.pump();
    expect(find.byType(PostListSkeleton), findsOneWidget);
    expect(find.text('$targetIndex / ${stream.length}'), findsOneWidget);
    expect(floor(60), findsNothing);
    final window = service.windows.single;
    expect(window.ids, containsAllInOrder([109, 110, 111]));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PostListSkeleton), findsOneWidget);
    window.result.complete(
      PostStream(
        posts: _detail(101, 120).postStream.posts.reversed.toList(),
        stream: const [],
      ),
    );
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(PostListSkeleton).evaluate().isEmpty) {
        expectFloorAtTop(tester, 110);
        final opacity = find.ancestor(
          of: floor(110),
          matching: find.byType(Opacity),
        );
        expect(
          tester
              .widgetList<Opacity>(opacity)
              .every((widget) => widget.opacity > 0),
          isTrue,
        );
        break;
      }
    }
    expect(find.byType(PostListSkeleton), findsNothing);
    expectFloorAtTop(tester, 110);
    expect(bar.streamIndexListenable.value, targetIndex);
    final loaded = tester
        .widget<TopicPostList>(find.byType(TopicPostList))
        .detail
        .postStream;
    expect(loaded.posts.map((post) => post.id), window.ids);
    expect(loaded.stream, stream);
    expect(service.windows, hasLength(1));
    expect(service.detailCalls, 0);
    await disposePage(tester);
  });

  testWidgets('跳离页尾后迟到的新回复只更新帖子流，正文留在当前楼层', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onScrubCommit(120);
    service.windows.single.result.complete(_detail(101, 120).postStream);
    await tester.pumpAndSettle();
    notifier.onNewPostCreated(121);
    final incoming = service.windows.last;
    expect(incoming.ids, [121]);
    bar.onScrubCommit(20);
    final window = service.windows.last;
    window.result.complete(
      _detail(window.ids.first, window.ids.last).postStream,
    );
    await tester.pumpAndSettle();
    incoming.result.complete(_detail(121, 121, total: 121).postStream);
    await tester.pumpAndSettle();
    final stream = tester
        .widget<TopicPostList>(find.byType(TopicPostList))
        .detail
        .postStream;
    expect(stream.stream.last, 121);
    expect(stream.posts.last.id, window.ids.last);
    expectFloorAtTop(tester, 20);
    await disposePage(tester);
  });

  testWidgets('旧窗口的分页和刷新在跳楼后才返回，正文仍停在新窗口', (tester) async {
    enablePrevious = true;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final paging = notifier.loadPrevious();
    final previousPage = service.previous;
    expect(service.previousCalls, 1);
    final refreshing = notifier.refreshWithPostNumber(60);
    expect(service.detailCalls, 1);
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    bar.onScrubCommit(110);
    await tester.pump();
    final window = service.windows.single;
    window.result.complete(
      _detail(window.ids.first, window.ids.last).postStream,
    );
    await tester.pump();
    await tester.pump();
    previousPage.complete(_detail(20, 39).postStream);
    service.refresh.complete(initialDetail);
    await tester.pump();
    await paging;
    expect(await refreshing, isFalse);
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 110);
    expect(notifier.firstLoadedPost, window.ids.first);
    expect(notifier.isLoadingPrevious, isFalse);
    await disposePage(tester);
  });

  testWidgets('宽屏等待跳楼时改选，迟到响应不覆盖新目标，相邻楼层复用缓存', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final rail = tester.widget<TopicReadingRail>(find.byType(TopicReadingRail));
    rail.onJumpToIndex(15);
    await tester.pump();
    rail.onJumpToIndex(75);
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 75);
    expect(find.byType(PostListSkeleton), findsNothing);
    rail.onJumpToIndex(102);
    await tester.pump();
    service.windows.first.result.complete(_detail(10, 29).postStream);
    await tester.pump();
    expect(rail.streamIndexListenable.value, 102);
    expect(find.byType(PostListSkeleton), findsOneWidget);
    final latest = service.windows.last;
    expect(latest.ids.first, 100, reason: '99 楼及之前的正文已在本地');
    latest.result.complete(
      _detail(latest.ids.first, latest.ids.last).postStream,
    );
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 102);
    expect(notifier.firstLoadedPost, 97);
    expect(service.windows, hasLength(2));
    await disposePage(tester);
  });

  testWidgets('远端跳楼失败或目标已删除时保留原阅读位置，能够重试', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    for (final missing in [false, true]) {
      bar.onScrubCommit(20);
      await tester.pump();
      if (missing) {
        service.windows.last.result.complete(_detail(21, 23).postStream);
      } else {
        service.windows.last.result.completeError(StateError('暂时离线'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(PostListSkeleton), findsNothing);
      expect(bar.streamIndexListenable.value, 60);
      expectFloorAtTop(tester, 60);
    }
    expect(service.windows, hasLength(2));
    await disposePage(tester);
  });

  testWidgets('确认后目标被移除，底栏继续显示视口中的楼层', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final bar = tester.widget<TopicBarGestures>(find.byType(TopicBarGestures));
    final previous = bar.streamIndexListenable.value;
    bar.onScrubCommit(80);
    final original = initialDetail.postStream;
    notifier.publish(
      initialDetail.copyWith(
        postStream: PostStream(
          stream: original.stream.where((id) => id != 80).toList(),
          posts: original.posts.where((post) => post.id != 80).toList(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(bar.streamIndexListenable.value, previous);
    expectFloorAtTop(tester, previous);
    await disposePage(tester);
  });

  testWidgets('目录跟随详情窗格宽度切换单一入口，并记住展开选择', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1900, 900);
    addTearDown(tester.view.reset);
    final detail = _detail(1, 60);
    final stream = detail.postStream;
    initialDetail = detail.copyWith(
      postStream: PostStream(
        stream: stream.stream,
        posts: [
          stream.posts.first.copyWith(
            cooked: List.generate(
              12,
              (i) => '<h2>章节 ${i + 1}</h2><p>章节内容</p>',
            ).join(),
          ),
          ...stream.posts.skip(1),
        ],
      ),
    );
    Future<void> resize(double paneWidth) async {
      await tester.pumpWidget(
        Align(
          alignment: Alignment.topRight,
          child: SizedBox(
            width: paneWidth,
            child: app(initialFloor: 1, embedded: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final outline = find.byType(TopicTocSidePanel);
    await resize(1500);
    expect(outline, findsOneWidget);
    expect(find.byType(TopicTocFab), findsNothing);
    final expanded = tester.getRect(outline);
    expect(expanded.right, 400 + (1500 - 800) / 2 - 16);

    final toc = tester.widget<TopicTocSidePanel>(outline).controller;
    final origin = toc.detailController.captureReadingPosition()!;
    final entry = toc.tocData!.flat[2];
    await tester.tap(
      find.descendant(of: outline, matching: find.text(entry.text)),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 160));
    expect(toc.activeHeadingId, entry.id);
    final scroll = toc.detailController.scrollController;
    scroll.jumpTo(scroll.offset + 180);
    await tester.pumpAndSettle();
    expect(toc.activeHeadingId, isNot(entry.id));
    await tester.tap(find.text('回到 #${origin.postNumber}'));
    await tester.pumpAndSettle();
    final returned = toc.detailController.captureReadingPosition()!;
    expect(returned.postNumber, origin.postNumber);
    expect(returned.segmentIndex, origin.segmentIndex);
    expect(returned.offset, closeTo(origin.offset, .5));

    await tester.tap(find.byTooltip('收起目录'));
    await tester.pumpAndSettle();
    final collapsed = tester.getRect(outline);
    expect(collapsed.right, expanded.right);
    expect(collapsed.width, TopicTocSidePanel.collapsedWidth);

    for (final width in [1050.0, 375.0]) {
      await resize(width);
      expect(outline, findsNothing);
      expect(find.byType(TopicTocFab).hitTestable(), findsOneWidget);
    }
    await resize(1500);
    expect(find.byTooltip('展开目录'), findsOneWidget);
    await tester.tap(find.byTooltip('展开目录'));
    await tester.pumpAndSettle();
    expect(tester.getRect(outline), expanded);
    await disposePage(tester);
  });

  testWidgets('私信顶栏随滚动显示会话标题', (tester) async {
    initialDetail = _detail(
      1,
      99,
    ).copyWith(title: '读书会', archetype: 'private_message');
    await tester.pumpWidget(app(initialFloor: 1));
    await tester.pumpAndSettle();
    final bar = find.byType(FluxPageBar);
    expect(tester.widget<FluxPageBar>(bar).centerTitle, isFalse);
    expect(find.descendant(of: bar, matching: find.text('私信')), findsNothing);
    final title = find.descendant(
      of: bar,
      matching: find.textContaining('读书会'),
    );
    double progress() => tester
        .widget<BlurFadeTransition>(
          find.ancestor(of: title, matching: find.byType(BlurFadeTransition)),
        )
        .animation
        .value;
    expect(progress(), 0);
    tester.widget<TopicPostList>(find.byType(TopicPostList)).onJumpToPost(60);
    await tester.pumpAndSettle();
    expect(progress(), 1);
    await disposePage(tester);
  });

  testWidgets('详情页中间进入并通过真实跳楼回调定位', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 60);
    tester.widget<TopicPostList>(find.byType(TopicPostList)).onJumpToPost(85);
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 85);
    await disposePage(tester);
  });

  for (final wheel in [false, true]) {
    testWidgets('本地跳楼布局前${wheel ? '滚轮' : '拖动'}接管，分页不恢复旧目标', (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
      list.onJumpToPost(85);
      TestGesture? finger;
      if (wheel) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.byType(TopicPostList)),
            scrollDelta: const Offset(0, 80),
          ),
        );
      } else {
        finger = await tester.startGesture(
          tester.getCenter(find.byType(TopicPostList)),
        );
        await finger.moveBy(const Offset(0, -80));
      }
      notifier.publish(_detail(20, 99));
      await tester.pump();
      expect(floor(85), findsNothing);
      expect(find.byType(PostListSkeleton), findsNothing);
      final current = tester.widget<TopicPostList>(find.byType(TopicPostList));
      expect(current.positionRevision, list.positionRevision);
      expect(current.highlightPostNumber, isNot(85));
      await tester.pump(const Duration(seconds: 1));
      await finger?.up();
      await tester.pumpAndSettle();
      expect(floor(85), findsNothing);
      expect(find.text('回到 #60'), findsNothing);
      list.onJumpToPost(85);
      await tester.pumpAndSettle();
      expectFloorAtTop(tester, 85);
      await disposePage(tester);
    });
  }

  testWidgets('窗口末尾跳楼立即按边界完成，补页不再拉动目标', (tester) async {
    enableNext = true;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.onJumpToPost(99);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(service.nextPages, hasLength(1));
    expect(service.nextPages.single.isCompleted, isFalse);
    expect(find.byType(PostListSkeleton), findsNothing);
    expect(find.text('回到 #60'), findsOneWidget);
    final current = tester.widget<TopicPostList>(find.byType(TopicPostList));
    expect(current.positionRevision, list.positionRevision);
    expect(current.highlightPostNumber, 99);
    expect(current.listController.overscrollSpace, (
      leading: 0.0,
      trailing: 0.0,
    ));
    final top = tester.getTopLeft(floor(99)).dy;
    expect(
      top,
      greaterThan(tester.getTopLeft(find.byType(TopicPostList)).dy + 1),
    );

    service.nextPages.single.complete(_detail(100, 120).postStream);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(floor(99)).dy, closeTo(top, .5));
    expect(service.nextPages, hasLength(1));
    await disposePage(tester);
  });

  testWidgets('连续向上分页每轮 loading 可见，落地保持楼层且不连翻', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 815);
    addTearDown(tester.view.reset);
    enablePrevious = true;
    try {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
      list.scrollController.jumpTo(150);
      await tester.pump();
      expect(service.previousCalls, 1);
      final gesture = await tester.startGesture(const Offset(180, 300));
      for (var frame = 0; frame < 20; frame++) {
        await gesture.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final indicator = find.byKey(const ValueKey('load-previous'));
      final spinner = find.descendant(
        of: indicator,
        matching: find.byType(FluxSpinner),
      );
      expect(
        indicator,
        findsOneWidget,
        reason:
            'pixels=${list.scrollController.offset}, loading=${notifier.isLoadingPrevious}, hasMoreBefore=${tester.widget<TopicPostList>(find.byType(TopicPostList)).hasMoreBefore}',
      );
      final viewport = tester.getRect(find.byType(TopicPostList));
      expect(tester.getRect(indicator).overlaps(viewport), isTrue);
      expect(tester.getSize(indicator).height, greaterThan(0));
      expect(spinner, findsOneWidget);
      expect(viewport.contains(tester.getCenter(spinner)), isTrue);
      await tester.pump(const Duration(seconds: 1));
      expect(service.previousCalls, 1);
      final before = tester.getTopLeft(floor(40)).dy;
      service.previous.complete(_detail(20, 39).postStream);
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<TopicPostList>(find.byType(TopicPostList))
            .detail
            .postStream
            .posts
            .first
            .postNumber,
        20,
        reason:
            'providerFirst=${notifier.firstLoadedPost}, loading=${notifier.isLoadingPrevious}, failed=${notifier.isLoadPreviousFailed}',
      );
      expect(floor(40), findsOneWidget);
      expect(tester.getTopLeft(floor(40)).dy, closeTo(before, 1));
      expect(
        list.scrollController.position.outOfRange,
        isFalse,
        reason:
            'pixels=${list.scrollController.offset}, max=${list.scrollController.position.maxScrollExtent}',
      );
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      expect(tester.getTopLeft(floor(40)).dy, closeTo(before + 40, 1));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(service.previousCalls, 1);
      for (final (page, first, nextFirst) in [(2, 20, 10), (3, 10, 1)]) {
        final nextGesture = await tester.startGesture(const Offset(180, 300));
        for (
          var frame = 0;
          frame < 150 && list.scrollController.offset > 0;
          frame++
        ) {
          await nextGesture.moveBy(const Offset(0, 80));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(service.previousCalls, page);
        expect(notifier.isLoadingPrevious, isTrue);
        expect(
          indicator,
          findsOneWidget,
          reason:
              'page=$page pixels=${list.scrollController.offset} anchor=${list.listController.anchor} extent=${list.listController.extentForIndex(0)}',
        );
        expect(tester.getSize(indicator).height, greaterThan(0));
        expect(
          tester.getRect(indicator).overlaps(viewport),
          isTrue,
          reason: '第 $page 次向上加载时指示器应在视口内',
        );
        expect(spinner, findsOneWidget);
        expect(viewport.contains(tester.getCenter(spinner)), isTrue);
        await tester.pump(const Duration(seconds: 1));
        expect(service.previousCalls, page);
        final nextBefore = tester.getTopLeft(floor(first)).dy;
        service.previous.complete(_detail(nextFirst, first - 1).postStream);
        await tester.pump();
        await tester.pump();
        expect(notifier.firstLoadedPost, nextFirst);
        expect(spinner, findsNothing);
        expect(tester.getTopLeft(floor(first)).dy, closeTo(nextBefore, 1));
        await nextGesture.up();
        await tester.pumpAndSettle();
        expect(service.previousCalls, page);
      }
      expect(tester.takeException(), isNull);
    } finally {
      await disposePage(tester);
    }
  });

  testWidgets('向上加载行被回收后失败提示和重试 loading 仍可见', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 815);
    addTearDown(tester.view.reset);
    enablePrevious = true;
    try {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
      list.scrollController.jumpTo(150);
      await tester.pump();
      expect(service.previousCalls, 1);
      service.previous.complete(_detail(20, 39).postStream);
      await tester.pumpAndSettle();

      list.scrollController.jumpTo(150);
      await tester.pump();
      expect(service.previousCalls, 2);
      list.scrollController.jumpTo(1500);
      await tester.pump();
      final indicator = find.byKey(const ValueKey('load-previous'));
      expect(indicator, findsNothing);
      service.previous.completeError(StateError('Previous page failed'));
      await tester.pumpAndSettle();
      expect(notifier.isLoadPreviousFailed, isTrue);

      list.scrollController.jumpTo(0);
      await tester.pumpAndSettle();
      final retry = find.text(S.current.topicDetail_loadFailedTapRetry);
      expect(retry.hitTestable(), findsOneWidget);
      expect(service.previousCalls, 2);
      await tester.tap(retry);
      await tester.pump();
      expect(service.previousCalls, 3);
      expect(notifier.isLoadingPrevious, isTrue);
      final spinner = find.descendant(
        of: indicator,
        matching: find.byType(FluxSpinner),
      );
      expect(spinner, findsOneWidget);
      expect(
        tester
            .getRect(find.byType(TopicPostList))
            .contains(tester.getCenter(spinner)),
        isTrue,
      );
      service.previous.complete(_detail(10, 19).postStream);
      await tester.pumpAndSettle();
      expect(notifier.firstLoadedPost, 10);
      expect(spinner, findsNothing);
      expect(notifier.isLoadPreviousFailed, isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      await disposePage(tester);
    }
  });

  testWidgets('详情页连续跳楼叠加分页时保留最后一个目标及高亮', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final list = tester.widget<TopicPostList>(find.byType(TopicPostList));
    list.onJumpToPost(45);
    list.onJumpToPost(85);
    notifier.publish(_detail(20, 99));
    await tester.pumpAndSettle();
    expectFloorAtTop(tester, 85);
    expect(
      tester
          .widget<TopicPostList>(find.byType(TopicPostList))
          .highlightPostNumber,
      85,
    );
    await disposePage(tester);
  });
}
