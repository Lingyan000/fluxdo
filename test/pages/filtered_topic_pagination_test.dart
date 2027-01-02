import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/category_topics_page.dart';
import 'package:fluxdo/pages/tag_topics_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/topic_list/filter_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/utils/topic_keyword_filter.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/topic/keyword_filter_hint_bar.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/sort_and_tags_bar.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/topic/topic_card_prewarmer.dart';
import 'package:fluxdo/widgets/topic/topic_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _category = Category(
  id: 7,
  name: '开发',
  slug: 'development',
  color: '0088CC',
  textColor: 'FFFFFF',
);

class _Topics extends Fake implements DiscourseService {
  _Topics(this.load);

  final FutureOr<TopicListResponse> Function(int page) load;
  final pages = <int>[];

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
  }) async {
    pages.add(page);
    return load(page);
  }
}

TopicListResponse _page(
  int id, {
  bool blocked = false,
  bool hidden = true,
  bool pinned = false,
}) => TopicListResponse(
  moreTopicsUrl: hidden ? '/more' : null,
  topics: [
    Topic(
      id: id,
      pinned: pinned,
      title: hidden && !blocked ? '隐藏' : '普通话题',
      slug: 'demo-$id',
      postsCount: 1,
      replyCount: 0,
      views: 0,
      likeCount: 0,
      categoryId: '7',
      posters: [
        if (blocked)
          TopicPoster(
            userId: 1,
            description: '',
            extras: '',
            user: TopicUser(id: 1, username: 'Alice', avatarTemplate: ''),
          ),
      ],
    ),
  ],
);

class _NoMessageBus extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _EmptyTracking extends TopicTrackingStateNotifier {
  @override
  Map<int, TrackedTopicState> build() => {};
}

Future<void> _open(
  WidgetTester tester,
  Widget page,
  _Topics api, {
  bool hints = true,
  double width = 390,
}) async {
  SharedPreferences.setMockInitialValues({
    'pref_topic_filter_keywords': ['隐藏'],
    'pref_blocked_usernames': ['alice'],
    'pref_show_filter_hint': hints,
  });
  final prefs = await SharedPreferences.getInstance();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(api),
        categoriesProvider.overrideWith((_) async => [_category]),
        topicTrackingStateProvider.overrideWith(_EmptyTracking.new),
        messageBusInitProvider.overrideWith(_NoMessageBus.new),
        currentUserProvider.overrideWithBuild((_, _) => null),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: page,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

List<int> _visible(WidgetTester tester) => tester
    .widget<TopicCardPrewarmScope>(find.byType(TopicCardPrewarmScope))
    .topics
    .map((topic) => topic.id)
    .toList();

void main() {
  for (final (name, page) in [
    ('分类', CategoryTopicsPage(category: _category)),
    ('标签', const TagTopicsPage(tagName: '开发')),
  ]) {
    for (final (device, width, desktop) in [
      ('手机', 390.0, false),
      ('平板', 860.0, false),
      ('桌面', 1440.0, true),
    ]) {
      testWidgets('$name $device 骨架和卡片对齐，置顶保留紧凑布局，预热与实卡一致', (tester) async {
        PlatformUtils.debugDesktopOverride = desktop;
        addTearDown(() => PlatformUtils.debugDesktopOverride = null);
        final pending = Completer<TopicListResponse>();
        final api = _Topics((_) => pending.future);
        await _open(tester, page, api, width: width);
        final line = find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.foregroundPainter is TopicDividerPainter,
        );
        final skeleton = find.byType(TopicListSkeleton);
        final skeletonTitle = find
            .descendant(of: skeleton, matching: find.byType(SkeletonBox))
            .first;
        final titleBounds = tester.getRect(skeletonTitle);
        expect(find.descendant(of: skeleton, matching: line), findsNothing);
        pending.complete(
          TopicListResponse(
            topics: [
              ..._page(1, hidden: false, pinned: true).topics,
              ..._page(2).topics,
              ..._page(3, hidden: false).topics,
              ..._page(4, hidden: false).topics,
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(_visible(tester), [1, 3, 4]);
        expect(find.byType(KeywordFilterHintBar), findsOneWidget);
        expect(find.byType(CompactTopicCard), findsOneWidget);
        final scope = find.byType(TopicCardPrewarmScope);
        final rows = find.byType(PaintedTopicCard);
        expect(rows, findsNWidgets(2));
        final first = tester.widget<PaintedTopicCard>(rows.first).layout;
        final viewport = tester.getRect(scope);
        final row = tester.getRect(rows.first);
        expect(first.appearance.continuous, isFalse);
        expect(first.appearance.gap, 6);
        expect(first.appearance.radius, 16);
        expect(first.catTags, isNotNull);
        expect(
          row.width,
          (viewport.width - 24).clamp(0, Breakpoints.maxContentWidth),
        );
        expect(first.layoutWidth, row.width);
        expect(titleBounds.width, row.width - 24);
        expect(titleBounds.left, row.left + first.titleOffset.dx);
        expect(row.center.dx, closeTo(viewport.center.dx, .01));
        expect(first.titleOffset.dx, 12);
        expect(find.descendant(of: scope, matching: line), findsNothing);
        final compact = find.byType(CompactTopicCard);
        final surface = find.byType(TopicCardInteractiveSurface);
        BorderRadius corners(Finder card) => tester
            .widget<TopicCardInteractiveSurface>(
              find.descendant(of: card, matching: surface),
            )
            .borderRadius;
        expect(corners(compact), corners(rows.first));
        expect(
          row.top -
              tester
                  .getBottomLeft(
                    find.descendant(of: compact, matching: surface),
                  )
                  .dy,
          6,
        );
        final prewarm = tester.widget<CardPrewarmScope<Topic>>(
          find.byType(CardPrewarmScope<Topic>),
        );
        final host = tester.element(scope);
        expect(prewarm.warmItem(host, prewarm.items.first), isNull);
        expect(prewarm.warmItem(host, prewarm.items[1]), same(first));
        expect(api.pages, [0]);
      });
    }

    testWidgets('$name 首屏关键词与屏蔽名单连续过滤后，无须滑动即可获取可见话题', (tester) async {
      final api = _Topics(
        (index) => _page(index + 1, hidden: index < 2, blocked: index == 1),
      );
      await _open(tester, page, api);
      await tester.pumpAndSettle();
      expect(api.pages, [0, 1, 2]);
      expect(_visible(tester), [3]);
      final hint = tester.widget<KeywordFilterHintBar>(
        find.byType(KeywordFilterHintBar),
      );
      expect(hint.hiddenCount, 2);
      expect(hint.hiddenByBlocked, 1);
    });

    testWidgets('$name 连续无可见结果达到补页上限时允许手动继续，失败后重试原页', (tester) async {
      const next = TopicKeywordFilter.autoLoadMaxAttempts + 2;
      var fail = true;
      final api = _Topics((index) {
        if (index < next) return _page(index + 1, blocked: true);
        if (fail) {
          fail = false;
          throw StateError('offline');
        }
        return TopicListResponse(topics: []);
      });
      await _open(tester, page, api, hints: false);
      await tester.pumpAndSettle();
      expect(api.pages, List.generate(next, (i) => i));
      expect(find.byType(KeywordFilterHintBar), findsNothing);
      expect(find.byType(FluxEmptyState), findsNothing);
      await tester.tap(find.text(S.current.common_nextPage));
      await tester.pumpAndSettle();
      expect(api.pages.last, next);
      await tester.tap(find.text(S.current.common_loadFailedTapRetry));
      await tester.pumpAndSettle();
      expect(api.pages.skip(next), [next, next]);
      expect(find.byType(FluxEmptyState), findsOneWidget);
    });

    testWidgets('$name 切换筛选后新列表能立即补页，旧响应不会追加载入', (tester) async {
      final pending = Completer<TopicListResponse>();
      var old = true;
      final api = _Topics((index) {
        if (index == 0) return _page(1);
        return old ? pending.future : _page(2, hidden: false);
      });
      await _open(tester, page, api);
      expect(api.pages, [0, 1]);
      old = false;
      tester
          .widget<SortAndTagsBar>(find.byType(SortAndTagsBar))
          .onFilterChanged(TopicListFilter.newTopics);
      await tester.pumpAndSettle();
      expect(api.pages, [0, 1, 0, 1]);
      expect(_visible(tester), [2]);
      pending.complete(_page(3, hidden: false));
      await tester.pumpAndSettle();
      expect(_visible(tester), [2]);
      expect(api.pages, [0, 1, 0, 1]);
    });
  }
}
