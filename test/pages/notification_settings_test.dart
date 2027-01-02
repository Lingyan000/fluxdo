import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/tag_notification_level.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/tag_topics_page.dart';
import 'package:fluxdo/pages/category_topics_page.dart';
import 'package:fluxdo/pages/create_topic_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_list_events.dart';
import 'package:fluxdo/providers/topic_list/filter_provider.dart';
import 'package:fluxdo/providers/topic_list/sort_provider.dart';
import 'package:fluxdo/widgets/topic/topic_list_update_banner.dart';
import 'package:fluxdo/providers/tag_notification_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/topic/category_tab_manager_sheet.dart';
import 'package:fluxdo/widgets/topic/filter_dropdown.dart';
import 'package:fluxdo/widgets/topic/tag_notification_button.dart';
import 'package:fluxdo/widgets/topic/topic_notification_button.dart';
import 'package:fluxdo/widgets/common/notification_level_button.dart';
import 'package:fluxdo/widgets/common/paged_list_footer.dart';
import 'package:fluxdo/widgets/topic/sort_and_tags_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/bar_blur.dart';

class _NotificationService extends Fake implements DiscourseService {
  List<Topic> topics = const [];
  TagNotificationLevel level = TagNotificationLevel.regular;
  Future<TagNotificationLevel> Function()? load;
  Future<void> Function()? save;
  Future<TopicListResponse> Function(List<int>)? loadUpdates;
  final reads = <String>[];
  final writes = <(String, TagNotificationLevel)>[];
  final categoryWrites = <(int, int)>[];

  @override
  Future<void> setCategoryNotificationLevel(int categoryId, int level) async {
    categoryWrites.add((categoryId, level));
    await save?.call();
  }

  @override
  Future<TagNotificationLevel> getTagNotificationLevel(String tagName) async {
    reads.add(tagName);
    return load != null ? load!() : level;
  }

  @override
  Future<void> setTagNotificationLevel(
    String tagName,
    TagNotificationLevel level,
  ) async {
    writes.add((tagName, level));
    await save?.call();
    this.level = level;
  }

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
    if (topicIds != null && loadUpdates != null) return loadUpdates!(topicIds);
    return TopicListResponse(
      topics: topics,
      tags: [const Tag(id: 42, name: '开发')],
    );
  }
}

class _CurrentUser extends CurrentUserNotifier {
  _CurrentUser(this.user);

  final User? user;

  @override
  User? build() => user;

  void setUser(User? user) => state = AsyncData(user);
}

class _NoMessageBus extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _EmptyTopicTracking extends TopicTrackingStateNotifier {
  @override
  Map<int, TrackedTopicState> build() => {};
}

Future<ProviderContainer> _pumpPage(
  WidgetTester tester,
  _NotificationService service, {
  _CurrentUser? currentUser,
  Widget? page,
  Size size = const Size(390, 844),
  bool? desktop,
  TopicListFilter initialFilter = TopicListFilter.latest,
}) async {
  SharedPreferences.setMockInitialValues({
    'topic_sort_filter': initialFilter.name,
  });
  final prefs = await SharedPreferences.getInstance();
  PlatformUtils.debugDesktopOverride = desktop ?? size.width >= 900;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      discourseServiceProvider.overrideWithValue(service),
      categoriesProvider.overrideWith((_) async => [_category]),
      tagsProvider.overrideWith((_) async => ['dart', 'flutter']),
      topicTrackingStateProvider.overrideWith(_EmptyTopicTracking.new),
      messageBusInitProvider.overrideWith(_NoMessageBus.new),
      currentUserProvider.overrideWith(
        () =>
            currentUser ??
            _CurrentUser(User(id: 1, username: 'tester', trustLevel: 1)),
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
          home: page ?? const TagTopicsPage(tagName: '开发'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

final _category = Category(
  id: 7,
  name: '开发',
  slug: 'development',
  color: '0088CC',
  textColor: 'FFFFFF',
  notificationLevel: CategoryNotificationLevel.tracking.value,
);

Finder _subscriptionButton() => find.descendant(
  of: find.byType(NotificationLevelButton),
  matching: find.byType(FluxIconButton),
);

Future<void> _selectLevel(WidgetTester tester, String label) async {
  await tester.tap(_subscriptionButton());
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FluxListRow, label));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  for (final highContrast in [false, true]) {
    testWidgets('编辑固定分类首行只避让一次顶栏，高对比度 $highContrast', (tester) async {
      await _pumpPage(
        tester,
        _NotificationService(),
        page: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(highContrast: highContrast),
            child: const PinnedCategoryEditPage(),
          ),
        ),
      );
      final bar = tester.getRect(find.byType(FluxPageBar));
      expect(
        tester.getTopLeft(find.byType(ListView)).dy,
        highContrast ? bar.bottom : bar.top,
      );
      expect(
        tester.getTopLeft(find.text(S.current.common_added)).dy,
        bar.bottom + 12,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('窄屏从筛选项横滑可移除末尾标签，拖动不误开菜单', (tester) async {
    String? removed;
    await _pumpPage(
      tester,
      _NotificationService(),
      size: const Size(320, 640),
      page: FluxScaffold(
        appBar: FluxPageBar(
          bottom: SortAndTagsBar(
            currentFilter: TopicListFilter.newTopics,
            isLoggedIn: true,
            onFilterChanged: (_) {},
            currentSubset: NewSubset.all,
            onSubsetChanged: (_) {},
            currentOrder: TopicSortOrder.created,
            ascending: false,
            onOrderChanged: (_) {},
            onToggleAscending: () {},
            selectedTags: const ['跨平台开发', '界面设计', '编译工具'],
            onTagRemoved: (tag) => removed = tag,
            onAddTag: () {},
          ),
        ),
      ),
    );
    final last = find.text('编译工具').hitTestable();
    expect(last, findsNothing);
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(NewSubsetDropdown)),
    );
    await tester.pump(const Duration(milliseconds: 180));
    await drag.moveBy(const Offset(-40, 0));
    await drag.moveBy(const Offset(-500, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text(S.current.topic_filterNewRepliesShort), findsNothing);
    expect(last, findsOneWidget);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(removed, '编译工具');
    expect(tester.takeException(), isNull);
  });

  for (final isCategory in [true, false]) {
    testWidgets('${isCategory ? "分类" : "标签"} 筛选与标题共用滚动模糊，回顶恢复', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.resetPadding);
      final container = await _pumpPage(
        tester,
        _NotificationService(),
        size: const Size(320, 320),
        initialFilter: TopicListFilter.newTopics,
        page: isCategory
            ? CategoryTopicsPage(category: _category)
            : const TagTopicsPage(tagName: '开发'),
      );
      container
          .read(topicListEventsProvider.notifier)
          .publish(
            const TopicListEvent(
              topicId: 101,
              type: 'new_topic',
              categoryId: 7,
              tags: [
                {'id': 42},
              ],
            ),
          );
      await tester.pumpAndSettle();

      final bar = find.byType(FluxPageBar);
      final filters = find.descendant(
        of: bar,
        matching: find.byType(SortAndTagsBar),
      );
      final bounds = tester.getRect(bar);
      final row = tester.getRect(filters);
      expect(row.bottom, bounds.bottom);
      expect(
        find.descendant(of: filters, matching: find.byType(PageBackdrop)),
        findsNothing,
      );
      final refresh = tester.widget<FluxRefreshIndicator>(
        find.byType(FluxRefreshIndicator),
      );
      expect(refresh.edgeOffset, bounds.height);
      final banner = find.byType(TopicListUpdateBanner);
      expect(tester.getTopLeft(banner).dy, bounds.bottom + 12);
      final surface = find.descendant(
        of: bar,
        matching: find.byType(FluxBarSurface),
      );
      expect(
        tester.widget<FluxBarSurface>(surface).mode,
        FluxBarBackground.solid,
      );

      final list = Scrollable.of(tester.element(banner));
      list.position.jumpTo(48);
      await tester.pumpAndSettle();
      expect(tester.getRect(filters), row);
      expect(tester.getTopLeft(banner).dy, lessThan(row.bottom));
      expect(tester.getRect(surface), bounds);
      await expectScrollingBarBlur(tester);
      list.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluxBarSurface>(surface).mode,
        FluxBarBackground.solid,
      );
      expect(tester.getTopLeft(banner).dy, bounds.bottom + 12);
      list.position.jumpTo(48);
      await tester.pumpAndSettle();
      tester
          .widget<SortAndTagsBar>(filters)
          .onFilterChanged(TopicListFilter.latest);
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluxBarSurface>(surface).mode,
        FluxBarBackground.solid,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('${isCategory ? "分类" : "标签"} 空的新话题列表能显示横幅，失败后可重试', (
      tester,
    ) async {
      final pending = Completer<TopicListResponse>();
      final service = _NotificationService()
        ..loadUpdates = (_) => pending.future;
      final container = await _pumpPage(
        tester,
        service,
        initialFilter: TopicListFilter.newTopics,
        page: isCategory
            ? CategoryTopicsPage(category: _category)
            : const TagTopicsPage(tagName: '开发'),
      );
      expect(find.byType(TopicListUpdateBanner), findsNothing);
      container
          .read(topicListEventsProvider.notifier)
          .publish(
            const TopicListEvent(
              topicId: 101,
              type: 'new_topic',
              categoryId: 7,
              tags: [
                {'id': 42},
              ],
            ),
          );
      await tester.pumpAndSettle();
      expect(find.byType(TopicListUpdateBanner), findsOneWidget);
      await tester.tap(find.byType(TopicListUpdateBanner));
      await tester.pump();
      expect(
        tester
            .widget<TopicListUpdateBanner>(find.byType(TopicListUpdateBanner))
            .loading,
        isTrue,
      );
      pending.completeError(
        DioException(requestOptions: RequestOptions(path: '/new.json')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TopicListUpdateBanner>(find.byType(TopicListUpdateBanner))
            .loading,
        isFalse,
      );
      expect(
        tester
            .widget<TopicListUpdateBanner>(find.byType(TopicListUpdateBanner))
            .count,
        1,
      );
      service.loadUpdates = (_) async => TopicListResponse(topics: []);
      await tester.tap(find.byType(TopicListUpdateBanner));
      await tester.pumpAndSettle();
      expect(find.byType(TopicListUpdateBanner), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final isCategory in [true, false]) {
    testWidgets('${isCategory ? "分类" : "标签"} 横幅加载中切换筛选不插入旧响应', (tester) async {
      final pending = Completer<TopicListResponse>();
      final service = _NotificationService()
        ..loadUpdates = (_) => pending.future;
      final container = await _pumpPage(
        tester,
        service,
        initialFilter: TopicListFilter.newTopics,
        page: isCategory
            ? CategoryTopicsPage(category: _category)
            : const TagTopicsPage(tagName: '开发'),
      );
      container
          .read(topicListEventsProvider.notifier)
          .publish(
            const TopicListEvent(
              topicId: 101,
              type: 'new_topic',
              categoryId: 7,
              tags: [
                {'id': 42},
              ],
            ),
          );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TopicListUpdateBanner));
      await tester.pump();
      tester
          .widget<SortAndTagsBar>(find.byType(SortAndTagsBar))
          .onFilterChanged(TopicListFilter.latest);
      await tester.pumpAndSettle();

      void expectLatestEmpty() {
        final filters = tester.widget<SortAndTagsBar>(
          find.byType(SortAndTagsBar),
        );
        expect(filters.currentFilter, TopicListFilter.latest);
        final title = isCategory
            ? S.current.categoryTopics_empty
            : S.current.tagTopics_empty;
        expect(find.widgetWithText(FluxEmptyState, title), findsOneWidget);
        expect(find.byType(TopicListUpdateBanner), findsNothing);
      }

      expectLatestEmpty();
      pending.complete(
        TopicListResponse(
          topics: [
            Topic(
              id: 101,
              title: 'outdated',
              slug: 'outdated',
              postsCount: 1,
              replyCount: 0,
              views: 0,
              likeCount: 0,
              categoryId: '7',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expectLatestEmpty();
      expect(tester.takeException(), isNull);
    });
  }

  for (final isCategory in [true, false]) {
    testWidgets('${isCategory ? "分类" : "标签"}独立页登录后在列表右下直接发帖并带入筛选', (
      tester,
    ) async {
      final user = _CurrentUser(null);
      const navInset = FakeViewPadding(bottom: 24);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.viewPadding = navInset;
      tester.view.padding = navInset;
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPadding);
      await _pumpPage(
        tester,
        _NotificationService(),
        currentUser: user,
        page: isCategory
            ? CategoryTopicsPage(category: _category)
            : const TagTopicsPage(tagName: '开发'),
        size: isCategory ? const Size(390, 844) : const Size(1200, 844),
        desktop: false,
      );
      final fab = find.byType(FluxFloatingButton);
      expect(fab, findsNothing);
      user.setUser(User(id: 1, username: 'tester', trustLevel: 1));
      await tester.pumpAndSettle();
      final nav = navigatorKey.currentState!;
      if (isCategory) {
        final filters = tester.widget<SortAndTagsBar>(
          find.byType(SortAndTagsBar),
        );
        filters.onAddTag!();
        nav.pop(<String>['dart', 'flutter']);
        await tester.pumpAndSettle();
      }
      expect(fab, findsOneWidget);
      final button = tester.widget<FluxFloatingButton>(fab);
      expect((button.child! as AppIcon).icon, same(AppIcons.compose));
      expect(button.tooltip, S.current.categoryTopics_createPost);
      final master = tester.getRect(find.byKey(const ValueKey('master-pane')));
      final bounds = tester.getRect(fab);
      expect(master.right - bounds.right, closeTo(16, .01));
      expect(master.bottom - bounds.bottom, closeTo(16 + 24, .01));
      final context = tester.element(fab);
      await tester.tap(fab);
      late InteractionPageRoute<int> route;
      nav.popUntil((top) {
        route = top as InteractionPageRoute<int>;
        return true;
      });
      final page = route.builder(context) as CreateTopicPage;
      expect(page.initialCategoryId, isCategory ? _category.id : null);
      expect(page.initialTags, isCategory ? ['dart', 'flutter'] : ['开发']);
      nav.pop();
      await tester.idle();
    });
  }

  testWidgets('分类列表滚到底时末尾操作可完整移到发帖按钮上方', (tester) async {
    final service = _NotificationService()
      ..topics = [
        for (var id = 1; id <= 15; id++)
          Topic(
            id: id,
            title: '开发话题 $id',
            slug: 'topic-$id',
            postsCount: 1,
            replyCount: 0,
            views: 0,
            likeCount: 0,
            categoryId: '7',
          ),
      ];
    await _pumpPage(
      tester,
      service,
      page: CategoryTopicsPage(category: _category),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -1800));
    await tester.pumpAndSettle();
    // 等滚动结束后的话题卡片动画恢复。
    await tester.pump(const Duration(milliseconds: 200));
    final footer = tester.getRect(find.byType(PagedListFooter));
    final fab = tester.getRect(find.byType(FluxFloatingButton));
    expect(footer.bottom, lessThanOrEqualTo(fab.top));
    expect(footer.bottom, greaterThan(0));
  });

  for (final width in [320.0, 1200.0]) {
    for (final isCategory in [true, false]) {
      testWidgets('${isCategory ? "分类" : "标签"} $width：订阅与搜索对齐并能保存', (
        tester,
      ) async {
        final service = _NotificationService()
          ..level = TagNotificationLevel.tracking;
        await _pumpPage(
          tester,
          service,
          size: Size(width, 844),
          page: isCategory
              ? CategoryTopicsPage(category: _category)
              : const TagTopicsPage(tagName: '开发'),
        );

        expect(_subscriptionButton(), findsOneWidget);
        final subscription = tester.getRect(_subscriptionButton());
        final search = tester.getRect(
          find.ancestor(
            of: find.byTooltip(S.current.common_search),
            matching: find.byType(FluxIconButton),
          ),
        );
        expect(subscription.size, search.size);
        expect(subscription.top, search.top);
        expect(subscription.right, lessThanOrEqualTo(search.left));
        final actions = find.ancestor(
          of: _subscriptionButton(),
          matching: find.byType(FluxBarActionGroup),
        );
        expect(
          find.descendant(of: actions, matching: find.byType(FluxIconButton)),
          findsNWidgets(PlatformUtils.isDesktop ? 3 : 2),
        );
        expect(
          find.byType(FluxFloatingButton),
          PlatformUtils.isDesktop ? findsNothing : findsOneWidget,
        );
        expect(
          subscription.bottom,
          lessThanOrEqualTo(tester.getTopLeft(find.byType(SortAndTagsBar)).dy),
        );

        await _selectLevel(tester, '关注新话题');
        await tester.pumpAndSettle();
        if (isCategory) {
          expect(service.categoryWrites, [(7, 4)]);
        } else {
          expect(service.writes, [
            ('开发', TagNotificationLevel.watchingFirstPost),
          ]);
        }
        expect(
          find.byTooltip('${S.current.topic_notificationSettings}: 关注新话题'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('分类顶部订阅保存失败后恢复原级别及侧栏共享状态', (tester) async {
    final saving = Completer<void>();
    final service = _NotificationService()..save = () => saving.future;
    final container = await _pumpPage(
      tester,
      service,
      page: CategoryTopicsPage(category: _category),
    );
    await _selectLevel(tester, '关注');
    expect(tester.widget<FluxIconButton>(_subscriptionButton()).onPressed, isNull);
    expect(container.read(categoryNotificationOverridesProvider)[7], 3);

    saving.completeError(
      DioException(
        requestOptions: RequestOptions(path: '/category/7/notifications'),
      ),
    );
    await tester.pumpAndSettle();
    expect(container.read(categoryNotificationOverridesProvider)[7], 2);
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 跟踪'),
      findsOneWidget,
    );
  });

  testWidgets('话题顶部订阅使用相同面板并保留四档选项', (tester) async {
    TopicNotificationLevel? selected;
    await _pumpPage(
      tester,
      _NotificationService(),
      size: const Size(320, 640),
      page: FluxScaffold(
        appBar: FluxPageBar(
          title: const Text('话题'),
          actions: [
            TopicNotificationButton(
              level: TopicNotificationLevel.tracking,
              onChanged: (level) => selected = level,
            ),
          ],
        ),
      ),
    );
    await tester.tap(_subscriptionButton());
    await tester.pumpAndSettle();
    expect(find.byType(FluxListRow), findsNWidgets(4));
    expect(find.text('关注新话题'), findsNothing);
    for (final level in TopicNotificationLevel.values) {
      expect(
        tester.getSemantics(find.text(level.label)),
        isSemantics(
          isSelected: level == TopicNotificationLevel.tracking,
          hasTapAction: true,
        ),
      );
    }
    await tester.tap(
      find.widgetWithText(FluxListRow, TopicNotificationLevel.watching.label),
    );
    await tester.pumpAndSettle();
    expect(selected, TopicNotificationLevel.watching);
    expect(tester.takeException(), isNull);
  });

  testWidgets('话题详情订阅入口保持摘要卡片内的胶囊样式', (tester) async {
    TopicNotificationLevel? selected;
    await _pumpPage(
      tester,
      _NotificationService(),
      size: const Size(390, 844),
      page: FluxScaffold(
        body: Center(
          child: TopicNotificationButton(
            level: TopicNotificationLevel.tracking,
            onChanged: (level) => selected = level,
            style: TopicNotificationButtonStyle.chip,
          ),
        ),
      ),
    );
    // 胶囊样式不占用 AppBar 图标按钮，直接内联展示当前级别文案
    expect(find.byType(NotificationLevelButton), findsNothing);
    final chip = find.text(TopicNotificationLevel.tracking.label);
    expect(chip, findsOneWidget);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.byType(FluxListRow), findsNWidgets(4));
    await tester.tap(
      find.widgetWithText(FluxListRow, TopicNotificationLevel.watching.label),
    );
    await tester.pumpAndSettle();
    expect(selected, TopicNotificationLevel.watching);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未登录不请求订阅设置，登录后显示服务端当前状态', (tester) async {
    final service = _NotificationService()
      ..level = TagNotificationLevel.tracking;
    final currentUser = _CurrentUser(null);
    await _pumpPage(tester, service, currentUser: currentUser);

    expect(find.byType(TagNotificationButton), findsNothing);
    expect(service.reads, isEmpty);
    expect(find.text('该标签下暂无话题'), findsOneWidget);

    currentUser.setUser(User(id: 1, username: 'tester', trustLevel: 1));
    await tester.pumpAndSettle();
    expect(service.reads, ['开发']);
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 跟踪'),
      findsOneWidget,
    );
  });

  testWidgets('标签页提供五档订阅，重复选择不提交，保存后可重新读取', (tester) async {
    final service = _NotificationService()
      ..level = TagNotificationLevel.watchingFirstPost;
    final container = await _pumpPage(tester, service);
    final levels = [
      ('静音', TagNotificationLevel.muted, AppIcons.notificationOff),
      ('常规', TagNotificationLevel.regular, AppIcons.notification),
      ('跟踪', TagNotificationLevel.tracking, AppIcons.notificationTracking),
      ('关注', TagNotificationLevel.watching, AppIcons.notificationWatching),
      (
        '关注新话题',
        TagNotificationLevel.watchingFirstPost,
        AppIcons.notificationNewTopic,
      ),
    ];

    await tester.tap(_subscriptionButton());
    await tester.pumpAndSettle();
    for (final (label, level, glyph) in levels) {
      final tile = tester.widget<FluxListRow>(
        find.widgetWithText(FluxListRow, label),
      );
      final icon = tile.leading! as AppIcon;
      expect(icon.icon, same(glyph), reason: label);
      expect(icon.fill, level == service.level ? 1 : 0, reason: label);
    }
    expect(find.text('此标签有新话题时通知'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final selected = tester.widget<FluxListRow>(
      find.widgetWithText(FluxListRow, '关注新话题'),
    );
    expect(selected.trailing, isNotNull);
    await tester.tap(find.widgetWithText(FluxListRow, '关注新话题'));
    await tester.pumpAndSettle();
    expect(service.writes, isEmpty);

    for (final (label, level, glyph) in levels) {
      await _selectLevel(tester, label);
      await tester.pumpAndSettle();
      expect(service.writes.last, ('开发', level));
      final button = tester.widget<FluxIconButton>(_subscriptionButton());
      expect((button.icon as AppIcon).icon, same(glyph), reason: label);
      expect(
        find.byTooltip('${S.current.topic_notificationSettings}: $label'),
        findsOneWidget,
      );
    }

    container.invalidate(tagNotificationLevelProvider('开发'));
    await tester.pumpAndSettle();
    expect(service.reads, ['开发', '开发']);
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 关注新话题'),
      findsOneWidget,
    );
  });

  testWidgets('订阅读取失败可重试，加载完成前不允许操作', (tester) async {
    final service = _NotificationService()
      ..load = () async => throw DioException(
        requestOptions: RequestOptions(path: '/tag/开发/notifications.json'),
      );
    await _pumpPage(tester, service);
    expect(find.byTooltip('加载标签订阅设置失败，点击重试'), findsOneWidget);

    final loading = Completer<TagNotificationLevel>();
    service.load = () => loading.future;
    await tester.tap(_subscriptionButton());
    await tester.pump();
    expect(tester.widget<FluxIconButton>(_subscriptionButton()).onPressed, isNull);
    expect(service.writes, isEmpty);

    loading.complete(TagNotificationLevel.muted);
    await tester.pumpAndSettle();
    expect(service.reads, ['开发', '开发']);
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 静音'),
      findsOneWidget,
    );
  });

  testWidgets('保存中阻止重复提交，失败保留原设置并允许重试', (tester) async {
    final saving = Completer<void>();
    final service = _NotificationService()..save = () => saving.future;
    final container = await _pumpPage(tester, service);

    await _selectLevel(tester, '关注');
    expect(tester.widget<FluxIconButton>(_subscriptionButton()).onPressed, isNull);
    await container
        .read(tagNotificationLevelProvider('开发').notifier)
        .setLevel(TagNotificationLevel.muted);
    expect(service.writes, [('开发', TagNotificationLevel.watching)]);

    saving.completeError(
      DioException(
        requestOptions: RequestOptions(path: '/tag/开发/notifications.json'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 常规'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    service.save = null;
    await _selectLevel(tester, '关注');
    await tester.pumpAndSettle();
    expect(service.writes, hasLength(2));
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 关注'),
      findsOneWidget,
    );
  });

  testWidgets('切换账号重新加载，旧账号迟到的保存结果不覆盖新账号', (tester) async {
    final saving = Completer<void>();
    final service = _NotificationService()..save = () => saving.future;
    final currentUser = _CurrentUser(
      User(id: 1, username: 'first', trustLevel: 1),
    );
    await _pumpPage(tester, service, currentUser: currentUser);

    await _selectLevel(tester, '关注');
    service.level = TagNotificationLevel.muted;
    currentUser.setUser(User(id: 2, username: 'second', trustLevel: 1));
    await tester.pumpAndSettle();
    expect(service.reads, ['开发', '开发']);

    saving.complete();
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('${S.current.topic_notificationSettings}: 静音'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
