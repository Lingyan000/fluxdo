import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/slang/strings.g.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/bookmarks/bookmarks_models.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/bookmark/bookmarks_list_content.dart';
import 'package:fluxdo/widgets/common/recent_items_list_view.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

Topic _topic({
  required int id,
  required String title,
  String? bookmarkName,
  DateTime? reminderAt,
  List<TopicPoster> posters = const [],
  bool pinned = false,
}) {
  return Topic(
    id: id,
    title: title,
    slug: 'topic-$id',
    postsCount: 1,
    replyCount: 0,
    views: 0,
    likeCount: 0,
    categoryId: '1',
    bookmarkName: bookmarkName,
    bookmarkReminderAt: reminderAt,
    posters: posters,
    pinned: pinned,
  );
}

// 标题由 Canvas 绘制，通过书签身份定位实际卡片，不切换渲染路径。
Finder _findBookmarkInList(int topicId) {
  final topic = _topic(id: topicId, title: '');
  return find.descendant(
    of: find.byType(BookmarksListContent),
    matching: find.byKey(ValueKey(bookmarkTopicIdentity(topic))),
  );
}

Future<void> _pumpList(WidgetTester tester, Widget widget) async {
  // 即使断言失败也卸载卡片，释放监听器并完成延迟清理。
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpAndSettle();
  });
  await tester.pumpWidget(widget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  testWidgets('反向快滑复用书签，离屏缓存有上限，内存紧张时释放', (tester) async {
    final key = GlobalKey<_BookmarksListTestHostState>();
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          key: key,
          topics: [
            for (var i = 1; i < 200; i++)
              _BookmarkSeed(
                id: i,
                title: 'Bookmark $i',
                reminderAt: i == 2 ? DateTime.utc(2030) : null,
              ),
            _BookmarkSeed(
              id: 200,
              title: '动图头像',
              posters: [
                TopicPoster(
                  userId: 1,
                  description: '',
                  extras: '',
                  user: TopicUser(
                    id: 1,
                    username: 'tester',
                    avatarTemplate: '',
                    animatedAvatar: '/avatar.gif',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final scroll = key.currentState!._scrollController;
    final list = tester.widget<RecentItemsListView>(
      find.byType(RecentItemsListView),
    );
    expect(list.canRetain(199), isFalse, reason: '离屏动图需及时回收');
    expect(list.canRetain(200), isFalse, reason: '页尾不进缓存');
    final first = tester.state(_findBookmarkInList(1));
    final reminder = tester.state(_findBookmarkInList(2));
    final initialCount = find
        .byType(PaintedTopicCard, skipOffstage: false)
        .evaluate()
        .length;
    expect(initialCount, lessThan(25), reason: '冷启动不扩大列表预加载范围');
    Future<void> moveTo(double target) async {
      scroll.jumpTo(target);
      await tester.pump();
    }

    await moveTo(1800);
    expect(_findBookmarkInList(1), findsNothing);
    expect(first.mounted, isTrue);
    expect(reminder.mounted, isFalse, reason: '提醒状态依赖当前时间');
    await moveTo(0);
    expect(tester.state(_findBookmarkInList(1)), same(first));
    await moveTo(1800);
    tester.binding.handleMemoryPressure();
    await tester.pump();
    expect(first.mounted, isFalse);
    await moveTo(0);
    final again = tester.state(_findBookmarkInList(1));
    for (var i = 1; i <= 10; i++) {
      await moveTo(i * 1000.0);
    }
    expect(again.mounted, isFalse);
    final alive = find
        .byType(PaintedTopicCard, skipOffstage: false)
        .evaluate()
        .length;
    expect(alive, lessThanOrEqualTo(initialCount + 48 + 5));
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('置顶话题的书签使用普通卡片，并保留书签元信息', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: const _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(
              id: 1,
              title: 'Pinned bookmark',
              bookmarkName: '收藏备注',
              pinned: true,
            ),
          ],
        ),
      ),
    );
    expect(find.byType(CompactTopicCard), findsNothing);
    final card = tester.widget<PaintedTopicCard>(find.byType(PaintedTopicCard));
    expect(card.layout.band, isNotNull, reason: '置顶话题也必须保留书签名称色带');
    expect(_findBookmarkInList(1), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('汇总下拉只统计非空名称并按数量降序展示', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
            _BookmarkSeed(id: 4, title: 'No Name', bookmarkName: '   '),
          ],
        ),
      ),
    );

    expect(find.text('全部'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();

    expect(find.text('codex (2)'), findsOneWidget);
    expect(find.text('beta (1)'), findsOneWidget);
    expect(find.text('未设置 (1)'), findsOneWidget);
  });

  testWidgets('切换汇总项后只显示对应名称书签，切回全部恢复完整列表', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
          ],
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('codex (2)'));
    await tester.pumpAndSettle();

    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(2), findsNothing);

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部').last);
    await tester.pumpAndSettle();

    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(2), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
  });

  testWidgets('选择未设置后只显示未命名书签', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: const [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'No Name 1', bookmarkName: '   '),
            _BookmarkSeed(id: 3, title: 'No Name 2'),
          ],
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未设置 (2)'));
    await tester.pumpAndSettle();

    expect(_findBookmarkInList(2), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(1), findsNothing);
  });

  testWidgets('隐藏汇总条再恢复后保留之前的筛选状态', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
          ],
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('codex (2)'));
    await tester.pumpAndSettle();

    final state = tester.state<_BookmarksListTestHostState>(
      find.byType(_BookmarksListTestHost),
    );
    state.hideSummaryBar();
    await tester.pumpAndSettle();

    expect(find.text('codex (2)'), findsNothing);
    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(2), findsNothing);

    state.showSummaryBar();
    await tester.pumpAndSettle();

    expect(find.text('codex (2)'), findsOneWidget);
    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(2), findsNothing);
  });

  testWidgets('手机端点选分类后，左右滑动书签都保持当前筛选', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);

    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: const [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('codex (2)'));
    await tester.pumpAndSettle();

    for (final dx in [-160.0, 160.0]) {
      await tester.drag(_findBookmarkInList(1), Offset(dx, 0));
      await tester.pumpAndSettle();

      expect(find.text('codex (2)'), findsOneWidget);
      expect(_findBookmarkInList(1), findsOneWidget);
      expect(_findBookmarkInList(3), findsOneWidget);
      expect(_findBookmarkInList(2), findsNothing);
    }
  });
}

class _BookmarkSeed {
  const _BookmarkSeed({
    required this.id,
    required this.title,
    this.bookmarkName,
    this.reminderAt,
    this.posters = const [],
    this.pinned = false,
  });

  final int id;
  final String title;
  final String? bookmarkName;
  final DateTime? reminderAt;
  final List<TopicPoster> posters;
  final bool pinned;
}

class _BookmarksListTestHost extends StatefulWidget {
  const _BookmarksListTestHost({super.key, required this.topics});

  final List<_BookmarkSeed> topics;

  @override
  State<_BookmarksListTestHost> createState() => _BookmarksListTestHostState();
}

class _BookmarksListTestHostState extends State<_BookmarksListTestHost> {
  final ScrollController _scrollController = ScrollController();
  String? _selectedBookmarkName;
  bool _showSummaryBar = true;

  void hideSummaryBar() {
    setState(() => _showSummaryBar = false);
  }

  void showSummaryBar() {
    setState(() => _showSummaryBar = true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topics = widget.topics
        .map(
          (item) => _topic(
            id: item.id,
            title: item.title,
            bookmarkName: item.bookmarkName,
            reminderAt: item.reminderAt,
            posters: item.posters,
            pinned: item.pinned,
          ),
        )
        .toList();

    return TranslationProvider(
      child: AppWindow(
        scrollBehavior: appScrollBehavior,
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: FluxScaffold(
          body: BookmarksListContent(
            bookmarksAsync: AsyncValue.data(topics),
            bookmarkNameSuggestions: const <String>[],
            bookmarkNameSuggestionsLoader: _emptySuggestionsLoader,
            scrollController: _scrollController,
            onRefresh: () async {},
            onTap: (_) {},
            onMiddleClick: (_) {},
            enableLongPress: false,
            showSummaryBar: _showSummaryBar,
            selectedBookmarkName: _selectedBookmarkName,
            onSelectedBookmarkName: (value) {
              setState(() => _selectedBookmarkName = value);
            },
            hasMore: false,
            isLoadMoreFailed: false,
            isLoadingMore: false,
            onRetryLoadMore: () {},
            onEditBookmark: (_) async {},
            onQuickRenameBookmark: (_, _) async => true,
            onClearReminder: (_) async {},
            onDeleteBookmark: (_) async {},
          ),
        ),
      ),
    );
  }
}

Future<List<String>> _emptySuggestionsLoader() async => const <String>[];
