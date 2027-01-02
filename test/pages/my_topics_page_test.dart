import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/search_filter.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/my_topics_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_search_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/topic_badges.dart';
import 'package:fluxdo/widgets/search/search_filter_panel.dart';
import 'package:fluxdo/widgets/search/search_post_card.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_prewarmer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

class _Topics extends Fake implements DiscourseService {
  List<Topic> created = const [];
  final queries = <String>[];
  int resultCount = 20;
  Completer<void>? pending;

  @override
  Future<TopicListResponse> getUserCreatedTopics({int page = 0}) async =>
      TopicListResponse(topics: created);

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) async {
    queries.add(query);
    if (pending != null) await pending!.future;
    return SearchResult.fromJson({
      'posts': [
        for (var i = 1; i <= resultCount; i++)
          {'id': i, 'username': 'author', 'blurb': '搜索结果 $i'},
      ],
    });
  }
}

void main() {
  Future<void> withPage(
    WidgetTester tester,
    DiscourseService service,
    Future<void> Function(ProviderContainer) run, {
    required bool desktop,
  }) async {
    PlatformUtils.debugDesktopOverride = desktop;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = desktop
        ? const Size(1200, 820)
        : const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    if (!desktop) {
      tester.view.padding = const FakeViewPadding(top: 30, bottom: 24);
      tester.view.viewPadding = tester.view.padding;
    }
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        discourseServiceProvider.overrideWithValue(service),
        categoryMapProvider.overrideWith((ref) => const AsyncData({})),
      ],
    );
    addTearDown(container.dispose);
    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: const MyTopicsPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await run(container);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }
  }

  Future<void> withSearch(
    WidgetTester tester,
    Future<void> Function(_Topics, ProviderContainer) run,
  ) async {
    final service = _Topics();
    await withPage(tester, service, (container) async {
      await tester.tap(findAppIconButton(AppIcons.magnifier));
      await tester.pumpAndSettle();
      await run(service, container);
    }, desktop: false);
  }

  testWidgets('手机我的话题以独立卡片排列，站点置顶也保留普通布局', (tester) async {
    final service = _Topics()
      ..created = [
        Topic(
          id: 100,
          title: '我发布的话题',
          slug: 'example',
          pinned: true,
          postsCount: 2,
          replyCount: 1,
          views: 30,
          likeCount: 2,
          categoryId: '1',
        ),
      ];
    await withPage(tester, service, (_) async {
      final scope = find.byType(TopicCardPrewarmScope);
      expect(
        tester.widget<TopicCardPrewarmScope>(scope).compactPinned,
        isFalse,
      );
      final row = find.byType(PaintedTopicCard);
      final layout = tester.widget<PaintedTopicCard>(row).layout;
      expect(layout.appearance.continuous, isFalse);
      expect(tester.getTopLeft(row).dx + layout.titleOffset.dx, 24);
      final prewarm = tester.widget<CardPrewarmScope<Topic>>(
        find.byType(CardPrewarmScope<Topic>),
      );
      expect(
        prewarm.warmItem(tester.element(scope), prewarm.items.single),
        same(layout),
      );
    }, desktop: false);
  });

  testWidgets('我的话题按未输入、搜索无结果和空列表切换插画', (tester) async {
    await withSearch(tester, (service, _) async {
      void checkEmpty(String title, AppIconSpec icon) {
        final empty = find.widgetWithText(FluxEmptyState, title);
        final illustration = find.descendant(
          of: empty,
          matching: find.byType(AppStateIllustration),
        );
        expect(tester.widget<AppStateIllustration>(illustration).icon, icon);
      }

      checkEmpty(S.current.myTopics_emptySearchHint, AppIcons.magnifier);
      service.resultCount = 0;
      await tester.enterText(find.byType(FluxSearchBar), '不存在的话题');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      checkEmpty(S.current.search_noResults, AppIcons.searchEmpty);
      expect(find.text(S.current.search_tryOtherKeywords), findsOneWidget);
      expect(find.text(S.current.common_filter), findsOneWidget);

      await tester.tap(findAppIconButton(AppIcons.close));
      await tester.pumpAndSettle();
      checkEmpty(S.current.myTopics_empty, AppIcons.article);

      tester.view.physicalSize = const Size(1200, 820);
      tester.view.display.size = tester.view.physicalSize;
      await tester.pumpAndSettle();
      expect(find.byType(AppStateIllustration), findsOneWidget);
      expect(find.byType(AppSelectionGuide), findsNothing);
    });
  });

  testWidgets('手机搜索结果滚入栏下才模糊，计数与筛选固定在底部安全区上方', (tester) async {
    await withSearch(tester, (service, _) async {
      final bar = find.byType(FluxPageBar);
      final top = tester.getRect(bar).bottom;
      final blur = find.descendant(
        of: bar,
        matching: find.byType(BackdropFilter),
      );
      final filter = find.text(S.current.common_filter);
      expect(blur, findsNothing);
      final initialButton = tester.getRect(filter);
      expect(initialButton.top, greaterThan(844 - 24 - 56));
      await tester.enterText(find.byType(FluxSearchBar), '  Flutter  ');
      expect(service.queries, isEmpty);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(service.queries.single, startsWith('Flutter in:created'));
      final count = find.text(S.current.search_resultCount(20, ''));
      expect(blur, findsNothing);
      expect(tester.getRect(find.byType(SearchPostCard).first).top, top + 16);
      expect(
        tester.getCenter(count).dy,
        closeTo(tester.getCenter(filter).dy, 1),
      );
      final button = tester.getRect(filter);
      expect(button, initialButton);
      expect(button.bottom, lessThanOrEqualTo(844 - 24));
      expect(button.top, greaterThan(844 - 24 - 56));
      await tester.drag(
        find.byType(SearchPostCard).first,
        const Offset(0, -240),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(filter), button);
      expect(blur, findsOneWidget);
      final results = Scrollable.of(
        tester.element(find.byType(SearchPostCard).first),
      );
      results.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      results.position.jumpTo(180);
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      await tester.tap(filter);
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.search_statusClosed));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.search_applyFilter));
      await tester.pumpAndSettle();
      expect(
        service.queries.last,
        contains('Flutter in:created status:closed'),
      );
      expect(find.byType(ActiveSearchFiltersBar), findsOneWidget);
      expect(filter.hitTestable(), findsOneWidget);
      expect(blur, findsNothing);
      expect(tester.getRect(find.byType(SearchPostCard).first).top, top + 16);
      await tester.drag(
        find.byType(SearchPostCard).first,
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      await tester.tap(findAppIconButton(AppIcons.close));
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('编辑关键词后取消筛选保留列表，应用时只提交一次新词和条件', (tester) async {
    await withSearch(tester, (service, _) async {
      final field = find.byType(FluxSearchBar);
      final filter = find.text(S.current.common_filter);
      await tester.enterText(field, 'Flutter');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      final cards = find.byType(SearchPostCard);
      final position = Scrollable.of(tester.element(cards.first)).position;
      position.jumpTo(180);
      await tester.pumpAndSettle();
      await tester.enterText(field, '  Dart  ');
      await tester.tap(filter);
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.search_statusClosed));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(service.queries, ['Flutter in:created']);
      expect(
        Scrollable.of(tester.element(cards.first)).position,
        same(position),
      );
      expect(position.pixels, 180);
      expect(find.byType(ActiveSearchFiltersBar), findsNothing);

      await tester.tap(filter);
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.search_statusClosed));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.search_applyFilter));
      await tester.pumpAndSettle();
      expect(service.queries, [
        'Flutter in:created',
        'Dart in:created status:closed',
      ]);
      expect(Scrollable.of(tester.element(cards.first)).position.pixels, 0);
      await tester.enterText(field, 'Rust');
      await tester.tap(find.text(S.current.search_statusClosed));
      await tester.pumpAndSettle();
      expect(service.queries.last, 'Rust in:created');
    });
  });

  testWidgets('清空输入后迟到的搜索结果不能重新出现在列表里', (tester) async {
    await withSearch(tester, (service, _) async {
      service.pending = Completer<void>();
      final field = find.byType(FluxSearchBar);
      await tester.enterText(field, 'Flutter');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(service.queries, ['Flutter in:created']);
      await tester.tap(findAppIconButton(AppIcons.cancelCircle));
      await tester.pump();
      service.pending!.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<FluxSearchBar>(field).controller!.text, isEmpty);
      expect(find.byType(SearchPostCard), findsNothing);
      expect(find.text(S.current.myTopics_emptySearchHint), findsOneWidget);
    });
  });

  testWidgets('手机筛选条分类和标签可点边缘移除，横滑不误删', (tester) async {
    await withSearch(tester, (service, container) async {
      final provider = userContentSearchProvider(SearchInType.created);
      const tags = ['dart', 'flutter', 'mobile', 'android'];
      await container
          .read(provider.notifier)
          .applyFilter(
            const SearchFilter(
              categoryId: 2,
              categoryName: '开发',
              categorySlug: 'dev',
              status: SearchStatus.closed,
              tags: tags,
            ),
          );
      await tester.pumpAndSettle();
      final category = find.byType(RemovableCategoryBadge);
      final tag = find.byType(RemovableTagBadge).last;
      final scroll = Scrollable.of(tester.element(category)).position;
      for (final badge in [category, tag]) {
        expect(
          tester.getSize(badge).height,
          greaterThanOrEqualTo(FluxSpacing.touchTarget),
        );
      }
      await tester.drag(category, const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(0));
      expect(container.read(provider).filter.tags, tags);
      expect(container.read(provider).filter.categoryId, 2);
      for (final badge in [tag, category]) {
        await tester.ensureVisible(badge);
        await tester.pumpAndSettle();
        final rect = tester.getRect(badge);
        await tester.tapAt(rect.topCenter + const Offset(0, 2));
        await tester.pumpAndSettle();
      }
      final filter = container.read(provider).filter;
      expect(filter.tags, tags.take(3));
      expect(filter.categoryId, isNull);
      expect(filter.status, SearchStatus.closed);
      expect(service.queries, isEmpty);
    });
  });
}
