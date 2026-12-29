import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/my_topics_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/search/search_filter_panel.dart';
import 'package:fluxdo/widgets/search/search_post_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

class _Topics extends Fake implements DiscourseService {
  final queries = <String>[];

  @override
  Future<TopicListResponse> getUserCreatedTopics({int page = 0}) async =>
      TopicListResponse(topics: const []);

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) async {
    queries.add(query);
    return SearchResult.fromJson({
      'posts': [
        for (var i = 1; i <= 20; i++)
          {'id': i, 'username': 'author', 'blurb': '搜索结果 $i'},
      ],
    });
  }
}

void main() {
  testWidgets('手机搜索结果滚入栏下才模糊，计数与筛选固定在底部安全区上方', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    tester.view.padding = const FakeViewPadding(top: 30, bottom: 24);
    tester.view.viewPadding = tester.view.padding;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    SharedPreferences.setMockInitialValues({});
    final service = _Topics();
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
      await tester.tap(findAppIconButton(AppIcons.magnifier));
      await tester.pumpAndSettle();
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
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }
  });
}
