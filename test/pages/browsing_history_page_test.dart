import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/search_filter.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/browsing_history_page.dart';
import 'package:fluxdo/pages/topic_detail_page/topic_detail_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/providers/user_content_search_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_anchor.dart';
import 'package:fluxdo/widgets/desktop_refresh_indicator.dart';
import 'package:fluxdo/widgets/search/search_filter_panel.dart';
import 'package:fluxdo/widgets/search/user_content_search_view.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

class _History extends BrowsingHistoryNotifier {
  final firstPage = Completer<List<Topic>>();

  void clear() => state = const AsyncData([]);

  void replace(List<Topic> items) => state = AsyncData(items);

  @override
  Future<List<Topic>> build() {
    resetPagingState(hasMore: false);
    return firstPage.future;
  }
}

class _HistoryRoutes extends NavigatorObserver {
  Route<dynamic>? latest;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      latest = route;
}

class _HistoryUser extends CurrentUserNotifier {
  @override
  User build() => User(id: 1, username: 'alice', trustLevel: 2);

  void switchUser() =>
      state = AsyncData(User(id: 2, username: 'bob', trustLevel: 2));
}

void main() {
  testWidgets('手机历史只续读本次平铺访问，保留列表位置，换账号和刷新后以新记录为准', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final routes = _HistoryRoutes();
    final user = _HistoryUser();
    final history = _History();
    List<Topic> topics(int read) => [
      for (var i = 1; i <= 24; i++)
        Topic(
          id: i,
          title: '话题 $i',
          slug: 'topic-$i',
          postsCount: 100,
          replyCount: 99,
          lastReadPostNumber: read,
          views: 0,
          likeCount: 0,
          categoryId: '1',
        ),
    ];
    history.firstPage.complete(topics(18));
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        categoryMapProvider.overrideWith((ref) => const AsyncData({})),
        currentUserProvider.overrideWith(() => user),
        browsingHistoryProvider.overrideWith(() => history),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
      container.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            navigatorObservers: [routes],
            home: const BrowsingHistoryPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final list = find.descendant(
      of: find.byType(DesktopRefreshIndicator),
      matching: find.byType(ListView),
    );
    final scroll = tester.widget<ListView>(list).controller!;
    scroll.jumpTo(130);
    await tester.pumpAndSettle();
    final card = find
        .descendant(of: list, matching: find.byType(MorphingDialogAnchor))
        .hitTestable()
        .first;

    // 读取实际推入的路由，并在详情返回之前模拟该实例上报的视口楼层。
    Future<void> visit(int? start, {int? stop}) async {
      final context = tester.element(card);
      routes.latest = null;
      await tester.tap(card);
      await tester.idle();
      final route = routes.latest! as InteractionPageRoute;
      final detail = route.builder(context) as TopicDetailPage;
      expect(detail.scrollToPostNumber, start);
      final viewport = detailScrollPositionProvider((
        topicId: detail.topicId,
        instanceId: detail.instanceId!,
      ));
      // 与话题详情的保活范围一致，不能让模拟的位置在返回前被自动释放。
      final subscription = container.listen(viewport, (_, _) {});
      if (stop != null) {
        container.read(viewport.notifier).state = stop;
      }
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      subscription.close();
      expect(scroll.offset, 130);
    }

    await visit(18, stop: 46);
    await visit(46);
    final settings = container.read(preferencesProvider.notifier);
    await settings.setDefaultNestedView(true);
    await visit(null, stop: 91);
    await settings.setDefaultNestedView(false);
    await visit(46, stop: 12);
    await visit(12);
    user.switchUser();
    await tester.pumpAndSettle();
    await visit(18, stop: 43);
    history.replace(topics(59));
    await tester.pumpAndSettle();
    await visit(59);
  });

  testWidgets('历史骨架、列表和刷新避让顶栏，退出搜索保留列表滚动位置', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    tester.view.padding = const FakeViewPadding(top: 28);
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final history = _History();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        categoryMapProvider.overrideWith((ref) => const AsyncData({})),
        browsingHistoryProvider.overrideWith(() => history),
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
              home: const BrowsingHistoryPage(),
            ),
          ),
        ),
      );
      final top = tester.getBottomLeft(find.byType(FluxPageBar)).dy;
      final refresh = find.byType(DesktopRefreshIndicator);
      final list = find.descendant(
        of: refresh,
        matching: find.byType(ListView),
      );
      ListView current() => tester.widget<ListView>(list);
      expect(top, 28 + FluxPageBar.standardHeight);
      expect(tester.widget<DesktopRefreshIndicator>(refresh).edgeOffset, top);
      expect(
        tester
            .widget<TopicListSkeleton>(find.byType(TopicListSkeleton))
            .continuous,
        isFalse,
      );
      expect(current().padding!.resolve(TextDirection.ltr).top, top + 12);
      history.firstPage.complete([
        for (var i = 1; i <= 24; i++)
          Topic(
            id: i,
            title: '第 $i 个话题',
            slug: 'topic-$i',
            postsCount: 1,
            replyCount: 0,
            views: 0,
            likeCount: 0,
            categoryId: '1',
          ),
      ]);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(list).dy, 0);
      final first = find.byType(PaintedTopicCard).first;
      final layout = tester.widget<PaintedTopicCard>(first).layout;
      expect(layout.appearance.continuous, isFalse);
      expect(tester.getTopLeft(first).dx + layout.titleOffset.dx, 24);
      expect(current().padding!.resolve(TextDirection.ltr).top, top + 12);
      final position = current().controller!.position;
      final blur = find.descendant(
        of: find.byType(FluxPageBar),
        matching: find.byType(BackdropFilter),
      );
      expect(blur, findsNothing);
      position.jumpTo(130);
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      final search = container.read(
        userContentSearchProvider(SearchInType.seen).notifier,
      );
      final origin = tester.getCenter(findAppIconButton(AppIcons.magnifier));
      await tester.tap(findAppIconButton(AppIcons.magnifier));
      await tester.pump();
      final field = find.byType(FluxSearchBar);
      final input = tester.widget<FluxSearchBar>(field);
      expect(
        tester.getCenter(find.byWidget(input.leading!)).dx,
        closeTo(origin.dx, .5),
      );
      expect(
        input.backgroundColor,
        FluxBarActionGroup.backgroundOf(tester.element(field)),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .getTopLeft(
              find.widgetWithText(FluxButton, S.current.common_filter),
            )
            .dy,
        greaterThan(
          tester.getSize(find.byType(FluxScaffold).last).height - 100,
        ),
      );
      expect(blur, findsNothing);
      expect(tester.widget<FluxSearchBar>(field).focusNode!.hasFocus, isTrue);
      expect(findAppIconButton(AppIcons.magnifier), findsNothing);
      final filter = find.text(S.current.common_filter);
      expect(filter.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(filter).dy, greaterThan(top));
      expect(tester.getCenter(filter).dx, greaterThan(195));
      search.setStatus(SearchStatus.open);
      await tester.pumpAndSettle();
      final conditions = find.byType(ActiveSearchFiltersBar);
      expect(tester.widget<ActiveSearchFiltersBar>(conditions).compact, isTrue);
      expect(tester.getCenter(conditions).dy, tester.getCenter(filter).dy);
      expect(
        tester.getRect(conditions).right,
        lessThan(tester.getRect(filter).left),
      );
      await tester.enterText(field, '历史');
      search.updateQuery('历史');
      await tester.pumpAndSettle();
      await tester.tap(findAppIconButton(AppIcons.cancelCircle));
      await tester.pumpAndSettle();
      final state = container.read(
        userContentSearchProvider(SearchInType.seen),
      );
      expect(state.query, isEmpty);
      expect(state.filter.status, SearchStatus.open);
      expect(state.isSearchMode, isTrue);
      expect(tester.widget<FluxSearchBar>(field).focusNode!.hasFocus, isTrue);
      await tester.enterText(field, '退场保留文字');
      await tester.tap(findAppIconButton(AppIcons.close));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<FluxSearchBar>(field).controller!.text, '退场保留文字');
      await tester.pumpAndSettle();
      expect(current().controller!.position, same(position));
      expect(position.pixels, 130);
      expect(blur, findsOneWidget);
      position.jumpTo(0);
      await tester.pumpAndSettle();
      search.enterSearchMode();
      await tester.pumpAndSettle();
      expect(tester.widget<FluxSearchBar>(field).controller!.text, isEmpty);
      tester.view.display.size = const Size(520, 365);
      tester.view.physicalSize = tester.view.display.size;
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(findAppIconButton(AppIcons.tune), findsOneWidget);
      expect(findAppIconButton(AppIcons.magnifier), findsOneWidget);
      expect(filter, findsNothing);
      // 搜索结果独立占位，滚动时不能影响原列表的顶栏。
      final results = tester.element(find.byType(UserContentSearchView));
      ScrollUpdateNotification(
        metrics: position.copyWith(pixels: 70),
        context: results,
      ).dispatch(results);
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      search.exitSearchMode();
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      history.clear();
      await tester.pumpAndSettle();
      final empty = find.ancestor(
        of: find.text(tester.element(refresh).l10n.browsingHistory_empty),
        matching: find.byType(FluxEmptyState),
      );
      expect(tester.getTopLeft(empty).dy, top);
      expect(
        find.descendant(of: empty, matching: find.byType(AppStateIllustration)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }
  });
}
