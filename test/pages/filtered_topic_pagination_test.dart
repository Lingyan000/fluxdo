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
import 'package:fluxdo/utils/topic_keyword_filter.dart';
import 'package:fluxdo/widgets/topic/keyword_filter_hint_bar.dart';
import 'package:fluxdo/widgets/topic/sort_and_tags_bar.dart';
import 'package:fluxdo/widgets/topic/topic_card_prewarmer.dart';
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

TopicListResponse _page(int id, {bool blocked = false, bool hidden = true}) =>
    TopicListResponse(
      moreTopicsUrl: hidden ? '/more' : null,
      topics: [
        Topic(
          id: id,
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
}) async {
  SharedPreferences.setMockInitialValues({
    'pref_topic_filter_keywords': ['隐藏'],
    'pref_blocked_usernames': ['alice'],
    'pref_show_filter_hint': hints,
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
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
