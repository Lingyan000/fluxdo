import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/nested_topic.dart';
import 'package:fluxdo/models/nested_reading_position.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/pending_post.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/pending_posts_section.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/nested_post_list.dart';
import 'package:fluxdo/providers/nested_reading_provider.dart';
import 'package:fluxdo/providers/nested_topic_provider.dart';
import 'package:fluxdo/providers/message_bus_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/widgets/nested/nested_collapsed_bar.dart';
import 'package:fluxdo/widgets/nested/nested_post_card.dart';
import 'package:fluxdo/widgets/nested/nested_post_gutter.dart';
import 'package:fluxdo/widgets/post/post_item/post_item.dart';
import 'package:fluxdo/widgets/nested/nested_reading_scope.dart';
import 'package:fluxdo/widgets/nested/nested_thread_sheet.dart';
import 'package:fluxdo/widgets/common/positioned_stream_list.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRender;

Post _post(int number, {bool long = false, String username = 'tester'}) => Post(
  id: number,
  username: username,
  avatarTemplate: '',
  cooked:
      '<p>Reply $number</p>${long ? List.filled(30, '<p>A paragraph for testing reading position.</p>').join() : ''}',
  postNumber: number,
  postType: 1,
  updatedAt: DateTime(2026),
  createdAt: DateTime(2026),
  likeCount: 0,
  replyCount: 0,
);
final _detail = TopicDetail.fromJson({
  'id': 1,
  'title': 'Reading test',
  'posts_count': 30,
  'category_id': 1,
  'post_stream': {'posts': [], 'stream': []},
});

class _MessageBusInit extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _AnonymousUser extends CurrentUserNotifier {
  @override
  User? build() => null;
}

class _Nested extends NestedTopicNotifier {
  _Nested(this.preset, {this.onLoadMoreRoots})
    : super(const NestedTopicParams(topicId: 1));
  final NestedTopicState preset;
  final Future<void> Function(_Nested notifier)? onLoadMoreRoots;
  void replace(NestedTopicState value) => state = AsyncData(value);
  void deliver(NestedChildCreatedEvent event) {
    state = AsyncData(state.requireValue.copyWith(lastChildCreated: event));
  }

  @override
  Future<NestedTopicState> build() async => preset;

  @override
  Future<void> loadMoreRoots() async {
    if (onLoadMoreRoots != null) {
      await onLoadMoreRoots!(this);
      return;
    }
    await super.loadMoreRoots();
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required NestedTopicState state,
  TopicDetail? detail,
  VoidCallback? onShowMembers,
  void Function(PendingPost)? onWithdraw,
  void Function(PendingPost)? onWithdrawAndEdit,
  Size size = const Size(375, 812),
  double scale = 1,
  bool dark = false,
  VoidCallback? onResume,
  ValueChanged<Set<int>>? onVisible,
  NestedReadingSession? session,
  NestedReadingPosition? restore,
  AutoScrollController? controller,
  NestedPostListController? navigationController,
  _Nested? notifier,
  NestedLineStyle lineStyle = NestedLineStyle.auto,
}) async {
  SharedPreferences.setMockInitialValues({
    'pref_nested_line_style': lineStyle.name,
  });
  final prefs = await SharedPreferences.getInstance();
  final store = NestedReadingStore(prefs, 'test');
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final scroll = controller ?? AutoScrollController();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      currentUserProvider.overrideWith(_AnonymousUser.new),
      messageBusInitProvider.overrideWith(_MessageBusInit.new),
      categoryMapProvider.overrideWith(
        (_) => const AsyncData(<int, Category>{}),
      ),
      categoriesProvider.overrideWith((_) async => <Category>[]),
      nestedReadingStoreProvider.overrideWithValue(store),
      nestedTopicProvider(const NestedTopicParams(topicId: 1))
          .overrideWith(() => notifier ?? _Nested(state)),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    store.dispose();
    scroll.dispose();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(
            brightness: dark ? Brightness.dark : Brightness.light,
          ),
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
            ),
            child: FluxScaffold(
              body: Consumer(
                builder: (context, ref, _) => NestedPostList(
                  controller: navigationController,
                  nestedState:
                      ref
                          .watch(
                            nestedTopicProvider(
                              const NestedTopicParams(topicId: 1),
                            ),
                          )
                          .value ??
                      state,
                  params: const NestedTopicParams(topicId: 1),
                  detail: detail ?? _detail,
                  onShowMembers: onShowMembers,
                  onWithdrawPendingPost: onWithdraw,
                  onWithdrawAndEditPendingPost: onWithdrawAndEdit,
                  blockedUsernames: const {},
                  topicId: 1,
                  scrollController: scroll,
                  headerKey: GlobalKey(),
                  isLoggedIn: false,
                  session: session,
                  restorePosition: restore,
                  resumePosition: const NestedReadingPosition(
                    postNumber: 20,
                    rootPostNumber: 2,
                  ),
                  onResume: onResume,
                  onVisiblePostsChanged: onVisible,
                  onReply: (_, {initialContent, forceFullEditor = false}) {},
                  onEdit: (_) {},
                  onRefreshPost: (_) {},
                  onJumpToPost: (_) {},
                  onVoteChanged: (_, _) {},
                  onScrollNotification: (_) => false,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('嵌套列表末尾展示个人待审回复并透传撤回操作', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup">'
        '<script id="data-preloaded" type="application/json">${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}</script>',
      );
      await DiscourseCookService().ensureInitialized();
    });
    int? withdrawn;
    int? edited;
    await _pump(
      tester,
      state: const NestedTopicState(roots: [], hasMoreRoots: false),
      detail: _detail.copyWith(
        pendingPosts: [const PendingPost(id: 9, raw: '待审核内容', topicId: 1)],
      ),
      onWithdraw: (pending) => withdrawn = pending.id,
      onWithdrawAndEdit: (pending) => edited = pending.id,
    );
    // 等待工作线程完成前面提交的预览解析。
    await tester.runAsync(() => DiscourseCookService().cook('待审核内容'));
    await tester.pump();
    expect(find.byType(PendingPostsSection), findsOneWidget);
    await tester.ensureVisible(find.text('撤回'));
    await tester.tap(find.text('撤回'));
    await tester.tap(find.text('撤回并重新编辑'));
    expect(withdrawn, 9);
    expect(edited, 9);
  });

  testWidgets('嵌套回复按扣除头像栏和内边距后的正文宽度分档', (tester) async {
    await _pump(
      tester,
      size: const Size(620, 812),
      lineStyle: NestedLineStyle.timeline,
      state: NestedTopicState(
        opPost: _post(1),
        roots: [NestedNode(post: _post(2))],
      ),
    );
    TextStyle bodyStyle(Type parentType) => tester.widget<FluxdoRender>(
      find.descendant(
        of: find.byType(parentType),
        matching: find.byType(FluxdoRender),
      ),
    ).baseTextStyle!;

    expect(bodyStyle(PostItem).fontSize, 15.5);
    final reply = bodyStyle(NestedPostCard);
    expect(reply.fontSize, 15.0);
    expect(reply.height, 1.6);
    expect(reply.letterSpacing, 0.0);
  });

  testWidgets('嵌套私信的成员行在页头和首帖分隔线之上', (tester) async {
    await _pump(
      tester,
      state: NestedTopicState(
        opPost: _post(1),
        roots: [NestedNode(post: _post(2))],
      ),
      detail: TopicDetail.fromJson({
        'id': 1, 'title': '读书会', 'archetype': 'private_message',
        'post_stream': {'posts': [], 'stream': []},
        'details': {'allowed_users': [{'id': 1, 'username': 'reader'}]},
      }),
      onShowMembers: () {},
    );
    final firstPost = find.byWidgetPredicate(
      (w) => w is PostItem && w.post.postNumber == 1,
    );
    final entry = find.byTooltip('会话成员');
    expect(entry, findsOneWidget);
    final row = tester.getRect(entry);
    expect(
      row.top,
      greaterThanOrEqualTo(tester.getRect(find.textContaining('私信')).bottom),
    );
    expect(row.bottom, lessThanOrEqualTo(tester.getRect(firstPost).top));
  });

  for (final hasMore in [true, false]) {
    testWidgets('嵌套私信在根回复末页展示相关消息 hasMore=$hasMore', (tester) async {
      final lastPage = NestedRootsResponse.fromJson({
        'has_more_roots': hasMore,
        'related_messages': [
          {'id': 43, 'title': '树形末页的私信'},
        ],
      });
      await _pump(
        tester,
        state: NestedTopicState(
          hasMoreRoots: lastPage.hasMoreRoots,
          relatedMessages: lastPage.relatedMessages,
        ),
        detail: _detail.copyWith(archetype: 'private_message'),
      );
      expect(find.text('相关消息'), hasMore ? findsNothing : findsOneWidget);
      expect(find.text('树形末页的私信'), hasMore ? findsNothing : findsOneWidget);
    });

    testWidgets('嵌套列表只在加载到末尾后展示话题提示 hasMore=$hasMore', (tester) async {
      await _pump(
        tester,
        state: NestedTopicState(roots: const [], hasMoreRoots: hasMore),
        detail: _detail.copyWith(slowModeSeconds: 3600),
      );
      expect(
        find.text('请在此话题的两次发帖之间等待 1 小时'),
        hasMore ? findsNothing : findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('继续主题弹层按需构建子回复并保持拖拽与阅读上报', (tester) async {
    final node = NestedNode(
      post: _post(2),
      children: [for (var n = 3; n <= 80; n++) NestedNode(post: _post(n))],
    );
    Set<int> visible = {};
    await _pump(
      tester,
      state: NestedTopicState(roots: [node]),
      onVisible: (posts) => visible = posts,
    );
    final context = tester.element(find.byType(NestedPostCard).first);
    showNestedThreadSheet(
      context: context,
      node: node,
      topicId: 1,
      detail: _detail,
      params: const NestedTopicParams(topicId: 1),
      maxDepth: 5,
      rootPostNumber: 2,
      isLoggedIn: false,
      onReply: (_, {initialContent, forceFullEditor = false}) {},
      onEdit: (_) {},
      onRefreshPost: (_) {},
      onJumpToPost: (_) {},
    );
    await tester.pumpAndSettle();
    final sheetList = find.byType(PositionedStreamList).last;
    final before = tester.getSize(sheetList).height;
    expect(find.byType(NestedPostCard).evaluate().length, lessThan(30));
    await tester.drag(sheetList, const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(tester.getSize(sheetList).height, greaterThan(before));
    final list = tester.widget<PositionedStreamList>(sheetList);
    final jump = list.listController.jumpToIndex(
      list.itemKeys.indexOf('post-60'),
    );
    await tester.pumpAndSettle();
    await jump;
    expect(visible.contains(60), isTrue);
    expect(visible.contains(2), isFalse);
    Navigator.of(tester.element(sheetList)).pop();
    await tester.pumpAndSettle();
    expect(visible.contains(2), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一分支内上方正文增高时保持当前子回复的位置', (tester) async {
    final session = NestedReadingSession();
    NestedTopicState state({bool expandedBody = false}) => NestedTopicState(
      contextMode: true,
      targetPostNumber: 20,
      contextChain: NestedNode(
        post: _post(2, long: expandedBody),
        children: [NestedNode(post: _post(20, long: true))],
      ),
    );
    final notifier = _Nested(state());
    await _pump(
      tester,
      state: state(),
      notifier: notifier,
      session: session,
      restore: const NestedReadingPosition(
        postNumber: 20,
        rootPostNumber: 2,
        offset: -120,
      ),
    );
    final viewport = tester
        .widget<NestedReadingScope>(find.byType(NestedReadingScope))
        .controller;
    final before = viewport.topOf(20)!;
    notifier.replace(state(expandedBody: true));
    await tester.pump();
    expect(viewport.topOf(20), closeTo(before, 1));
    await tester.pumpAndSettle();
    expect(viewport.topOf(20), closeTo(before, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖动期间插入主回复和新回复提示保持锚点并继续响应手势', (tester) async {
    final roots = [for (var n = 2; n < 80; n++) NestedNode(post: _post(n))];
    final state = NestedTopicState(roots: roots);
    final notifier = _Nested(state);
    final scroll = AutoScrollController();
    await _pump(tester, state: state, notifier: notifier, controller: scroll);
    final list = tester.widget<PositionedStreamList>(
      find.byType(PositionedStreamList),
    );
    final jump = list.listController.jumpToIndex(
      list.itemKeys.indexOf('root-40'),
    );
    await tester.pumpAndSettle();
    await jump;
    final gesture = await tester.startGesture(const Offset(180, 450));
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump();
    final viewport = tester
        .widget<NestedReadingScope>(find.byType(NestedReadingScope))
        .controller;
    final before = viewport.topOf(40)!;
    notifier.replace(
      state.copyWith(
        roots: [
          NestedNode(post: _post(100, long: true)),
          ...roots,
        ],
        newRootPostIds: [200],
      ),
    );
    await tester.pump();
    expect(viewport.topOf(40), closeTo(before, 1));
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump();
    expect(viewport.topOf(40), closeTo(before - 70, 1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('新回复等待主动加载，页面重建保留提示和折叠状态', (tester) async {
    final session = NestedReadingSession()..expanded[2] = false;
    final state = NestedTopicState(
      roots: [
        NestedNode(
          post: _post(2),
          children: [NestedNode(post: _post(3))],
        ),
      ],
    );
    final notifier = _Nested(state);
    await _pump(tester, state: state, session: session, notifier: notifier);
    notifier.deliver(
      NestedChildCreatedEvent(parentPostNumber: 2, post: _post(8)),
    );
    await tester.pumpAndSettle();
    expect(session.expanded[2], false);
    expect(find.text('1 条新回复'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is NestedPostCard && w.node.post.postNumber == 8,
      ),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester, state: state, session: session);
    expect(find.text('1 条新回复'), findsOneWidget);
    await tester.tap(find.text('1 条新回复'));
    await tester.pumpAndSettle();
    expect(session.expanded[2], true);
    expect(
      find.byWidgetPredicate(
        (w) => w is NestedPostCard && w.node.post.postNumber == 8,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final settings in [
    (const Size(375, 812), 1.0, false),
    (const Size(375, 812), 2.0, false),
    (const Size(812, 375), 1.0, true),
  ]) {
    testWidgets('续读入口不自动跳转，小屏/大字/横屏 ${settings.$1} ${settings.$2}', (
      tester,
    ) async {
      var resumed = 0;
      await _pump(
        tester,
        state: NestedTopicState(roots: [NestedNode(post: _post(2))]),
        size: settings.$1,
        scale: settings.$2,
        dark: settings.$3,
        onResume: () => resumed++,
      );
      expect(resumed, 0);
      await tester.tap(find.byKey(const ValueKey('nested-resume-reading')));
      expect(resumed, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('屏外的已加载回复不提前上报，长分支可跳到下一条主回复', (tester) async {
    final scroll = AutoScrollController();
    final navigation = NestedPostListController();
    addTearDown(navigation.dispose);
    Set<int> visible = {};
    await _pump(
      tester,
      controller: scroll,
      navigationController: navigation,
      onVisible: (posts) => visible = posts,
      state: NestedTopicState(
        roots: [
          NestedNode(
            post: _post(2, long: true),
            children: [NestedNode(post: _post(20))],
          ),
          NestedNode(post: _post(3, long: true)),
        ],
      ),
    );
    expect(visible, {2});
    expect(navigation.value, isNotNull);
    navigation.value!();
    await tester.pumpAndSettle();
    expect(visible.contains(3), isTrue);
    expect(navigation.value, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('续读展开目标祖先，恢复长回复中段而非跳到帖首', (tester) async {
    final session = NestedReadingSession()..expanded[2] = false;
    final scroll = AutoScrollController();
    await _pump(
      tester,
      controller: scroll,
      session: session,
      restore: const NestedReadingPosition(
        postNumber: 20,
        rootPostNumber: 2,
        offset: -240,
        expanded: {2: false},
      ),
      state: NestedTopicState(
        contextMode: true,
        targetPostNumber: 20,
        contextChain: NestedNode(
          post: _post(2),
          children: [NestedNode(post: _post(20, long: true))],
        ),
      ),
    );
    expect(session.expanded[2], isTrue);
    expect(session.position?.postNumber, 20);
    expect(session.position?.offset, closeTo(-240, 1));
    expect(tester.takeException(), isNull);
  });
  testWidgets('返回上下文时恢复实际阅读的子回复与楼内偏移', (tester) async {
    final session = NestedReadingSession();
    await _pump(
      tester,
      session: session,
      restore: const NestedReadingPosition(
        postNumber: 21,
        rootPostNumber: 2,
        offset: -180,
        expanded: {2: true, 20: true},
      ),
      state: NestedTopicState(
        contextMode: true,
        targetPostNumber: 20,
        contextChain: NestedNode(
          post: _post(2),
          children: [
            NestedNode(
              post: _post(20),
              children: [NestedNode(post: _post(21, long: true))],
            ),
          ],
        ),
      ),
    );
    expect(session.position?.postNumber, 21);
    expect(session.position?.offset, closeTo(-180, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('长分支先展示少量回复，主动展开后显示其余回复', (tester) async {
    final state = NestedTopicState(
      roots: [
        NestedNode(
          post: _post(2),
          children: [
            for (var number = 3; number <= 8; number++)
              NestedNode(post: _post(number)),
          ],
        ),
      ],
    );
    await _pump(tester, state: state);
    expect(find.text('展开其余 3 条回复'), findsOneWidget);
    final button = find.text('展开其余 3 条回复');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('展开其余 3 条回复'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is NestedPostCard && widget.node.post.postNumber == 8,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('临时离开后按同一实例恢复阅读现场', (tester) async {
    final session = NestedReadingSession();
    final scroll = AutoScrollController();
    final state = NestedTopicState(
      roots: [
        NestedNode(
          post: _post(2, long: true),
          children: [NestedNode(post: _post(20, long: true))],
        ),
      ],
    );
    await _pump(tester, state: state, session: session, controller: scroll);
    scroll.jumpTo(450);
    await tester.pumpAndSettle();
    final original = session.position!;
    expect(original.offset, lessThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester, state: state, session: session);
    expect(session.position?.postNumber, original.postNumber);
    expect(session.position?.offset, closeTo(original.offset, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('回复区顶栏展示回复数与排序分段，支持收起为叠放头像胶囊再展开', (tester) async {
    final state = NestedTopicState(
      roots: [
        NestedNode(
          post: _post(2, username: 'alice'),
          directReplyCount: 2,
          totalDescendantCount: 2,
          children: [
            NestedNode(post: _post(3, username: 'bob')),
            NestedNode(post: _post(4, username: 'carol')),
          ],
        ),
      ],
    );
    await _pump(tester, state: state);

    // 回复区顶栏（posts_count=30 -> 29 条回复）
    expect(find.text('回复 29'), findsOneWidget);
    expect(find.text('热门'), findsOneWidget);
    expect(find.text('最新'), findsOneWidget);
    expect(find.text('最旧'), findsOneWidget);

    // 时间线默认模式下，根回复带大头像楼层胶囊，子回复在底部元信息栏展示楼层号
    expect(find.byType(NestedRootFloorBadge), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
    expect(find.textContaining('#3'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    // 点击收起 -> 折叠成带不重复回复者头像的胶囊
    await tester.ensureVisible(find.text('收起'));
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();

    expect(find.byType(NestedRepliesCapsule), findsOneWidget);
    final capsule = tester.widget<NestedRepliesCapsule>(
      find.byType(NestedRepliesCapsule),
    );
    expect(capsule.replyCount, 2);
    expect(capsule.repliers.map((r) => r.username).toList(), ['bob', 'carol']);
    expect(find.textContaining('#3'), findsNothing);

    // 点击胶囊 -> 原地展开
    await tester.tap(find.byType(NestedRepliesCapsule));
    await tester.pumpAndSettle();
    expect(find.byType(NestedRepliesCapsule), findsNothing);
    expect(find.textContaining('#3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多层线性嵌套底部只展示一个根级收起按钮，不会纵向堆叠多个收起', (tester) async {
    final state = NestedTopicState(
      roots: [
        NestedNode(
          post: _post(2, username: 'alice'),
          directReplyCount: 1,
          children: [
            NestedNode(
              post: _post(3, username: 'bob'),
              directReplyCount: 1,
              children: [
                NestedNode(
                  post: _post(4, username: 'carol'),
                  directReplyCount: 1,
                  children: [NestedNode(post: _post(5, username: 'dave'))],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    await _pump(tester, state: state);
    expect(find.text('收起'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('时间线长分支滚动时根楼层头像与楼层号粘性停靠在视口顶部下方', (tester) async {
    final scroll = AutoScrollController();
    final state = NestedTopicState(
      roots: [
        NestedNode(
          post: _post(2, long: true, username: 'alice'),
          children: [NestedNode(post: _post(3, long: true, username: 'bob'))],
        ),
        NestedNode(post: _post(4, long: true, username: 'carol')),
      ],
    );
    await _pump(tester, state: state, controller: scroll);

    final badgeFinder = find.byWidgetPredicate(
      (w) => w is NestedRootFloorBadge && w.post.postNumber == 2,
    );
    expect(badgeFinder, findsOneWidget);
    final initialTop = tester.getTopLeft(badgeFinder).dy;
    expect(initialTop, greaterThan(40));

    // 向下滚动超过根楼层初始位置，根头像应粘性停靠在视口顶部下方而非滚出屏外
    scroll.jumpTo(initialTop + 360);
    await tester.pumpAndSettle();
    final stickyTop = tester.getTopLeft(badgeFinder).dy;
    expect(stickyTop, greaterThanOrEqualTo(0));
    expect(stickyTop, lessThanOrEqualTo(24));
    expect(tester.takeException(), isNull);
  });

  for (final style in NestedLineStyle.values) {
    for (final viewport in [const Size(375, 812), const Size(1024, 800)]) {
      testWidgets('树形连接线配置 $style 在 $viewport 下正常渲染', (tester) async {
        final state = NestedTopicState(
          roots: [
            NestedNode(
              post: _post(2, username: 'alice'),
              directReplyCount: 1,
              totalDescendantCount: 1,
              children: [NestedNode(post: _post(3, username: 'bob'))],
            ),
          ],
        );
        await _pump(tester, state: state, size: viewport, lineStyle: style);

        final expectTimeline =
            style == NestedLineStyle.auto || style == NestedLineStyle.timeline;
        expect(
          find.byType(NestedRootFloorBadge),
          expectTimeline ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(NestedStickyGutterBadge),
          expectTimeline ? findsOneWidget : findsNothing,
        );
        expect(find.textContaining('#2'), findsOneWidget);
        expect(find.textContaining('#3'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('滚近底部自动加载更多根回复，失败后展示点击重试', (tester) async {
    var loadCalls = 0;
    var shouldFail = true;
    final initialState = NestedTopicState(
      roots: [for (var n = 2; n <= 16; n++) NestedNode(post: _post(n))],
      hasMoreRoots: true,
    );
    final notifier = _Nested(
      initialState,
      onLoadMoreRoots: (n) async {
        loadCalls++;
        final current = n.state.requireValue;
        if (shouldFail) {
          n.replace(current.copyWith(isLoadingMore: false, loadMoreFailed: true));
          return;
        }
        n.replace(
          current.copyWith(
            roots: [...current.roots, NestedNode(post: _post(17))],
            hasMoreRoots: false,
            isLoadingMore: false,
            loadMoreFailed: false,
          ),
        );
      },
    );
    final scroll = AutoScrollController();
    await _pump(
      tester,
      state: initialState,
      notifier: notifier,
      controller: scroll,
    );

    // 初始位置在顶部且列表可滚动，不展示手动「加载更多」按钮，也不误触发加载
    expect(find.text('加载更多'), findsNothing);
    expect(loadCalls, 0);

    // 滚到底部附近自动触发加载，本次模拟失败 -> 展示重试入口且不无限重试
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(loadCalls, 1);
    expect(find.text('加载失败，点击重试'), findsOneWidget);

    // 再次轻微滚动不会在失败态自动重试
    scroll.jumpTo(scroll.position.maxScrollExtent - 10);
    await tester.pumpAndSettle();
    expect(loadCalls, 1);

    // 点击重试后加载下一页并展示新回复
    shouldFail = false;
    await tester.tap(find.text('加载失败，点击重试'));
    await tester.pumpAndSettle();
    expect(loadCalls, 2);
    expect(find.text('加载失败，点击重试'), findsNothing);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) => w is NestedPostCard && w.node.post.postNumber == 17,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
