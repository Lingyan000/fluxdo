import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/read_later_item.dart';
import 'package:fluxdo/models/shortcut_binding.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_interaction.dart';
import 'package:fluxdo/navigation/nav_action_bus.dart';
import 'package:fluxdo/pages/topics_page.dart';
import 'package:fluxdo/pages/topics_screen.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_list_events.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/pinned_categories_provider.dart';
import 'package:fluxdo/providers/read_later_provider.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/shortcut_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/topic_list/topic_list_provider.dart';
import 'package:fluxdo/providers/topic_list/tab_state_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/theme/color_contrast.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/paged_async_notifier.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/notification_icon_button.dart';
import 'package:fluxdo/widgets/common/paged_list_footer.dart';
import 'package:fluxdo/widgets/common/positioned_stream_list.dart';
import 'package:fluxdo/widgets/common/search_capsule.dart';
import 'package:fluxdo/widgets/read_later/read_later_feed_entry.dart';
import 'package:fluxdo/widgets/read_later/read_later_overlay.dart';
import 'package:fluxdo/widgets/topic/keyword_filter_hint_bar.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/topic/topic_list_update_banner.dart';
import 'package:fluxdo/widgets/topic/pinned_topics_header.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/category_drawer.dart';
import 'package:fluxdo/widgets/layout/adaptive_scaffold.dart';
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:fluxdo/widgets/layout/bottom_nav_clearance.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';
import 'package:fluxdo/widgets/topics/topics_fab.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';
import '../support/bar_blur.dart';

Topic topic(
  int id, {
  String? title,
  bool pinned = false,
  bool unseen = false,
}) => Topic(
  id: id,
  title: title ?? '话题 $id ${'长标题内容 ' * (id % 4 * 8)}',
  slug: 'topic-$id',
  postsCount: 10,
  replyCount: 9,
  views: 120,
  likeCount: 5,
  categoryId: '2',
  pinned: pinned,
  unseen: unseen,
);

class _Topics extends TopicListNotifier {
  _Topics() : super(null);
  final initial = [for (var id = 40; id < 140; id++) topic(id)];
  int builds = 0;
  int loadMoreCalls = 0;
  Completer<List<Topic>>? page;
  List<Topic> get items => state.value!;

  @override
  Future<List<Topic>> build() async {
    builds++;
    return completePagedRefresh(PagedPage(items: initial, hasMore: false));
  }

  void publish(List<Topic> topics, {bool hasMore = false}) {
    state = AsyncData(
      completePagedRefresh(PagedPage(items: topics, hasMore: hasMore)),
    );
  }

  @override
  Future<void> refresh() async => publish(initial);

  @override
  Future<List<int>?> loadBefore(List<int> ids) async {
    publish([...ids.map(topic), ...state.value!]);
    return ids;
  }

  @override
  Future<void> loadMore() async {
    loadMoreCalls++;
    await runPagedLoadMore(
      (items, _) async =>
          PagedPage(items: [...items, ...await page!.future], hasMore: false),
    );
  }
}

class _CurrentUser extends CurrentUserNotifier {
  _CurrentUser(this.user);
  final User? user;

  @override
  User? build() => user;
}

class _Tracking extends TopicTrackingStateNotifier {
  @override
  Map<int, TrackedTopicState> build() => {};
}

class _MessageBusInit extends MessageBusInitNotifier {
  @override
  void build() {}
}

void main() {
  late ProviderContainer container;
  late _Topics topics;
  User? user;
  final categories = {
    for (var id = 2; id <= 7; id++)
      id: Category(
        id: id,
        name: id == 2 ? '测试分类' : '测试分类$id',
        color: '0088CC',
        textColor: 'FFFFFF',
        slug: 'test-$id',
      ),
  };

  setUp(() async {
    user = null;
    PlatformUtils.debugDesktopOverride = true;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(() => _CurrentUser(user)),
        topicTrackingStateProvider.overrideWith(_Tracking.new),
        messageBusInitProvider.overrideWith(_MessageBusInit.new),
        categoryMapProvider.overrideWith((ref) => AsyncData(categories)),
        visibleCategoryIdsProvider.overrideWith(
          (ref) => categories.keys.toSet(),
        ),
        miniAppPullEnabledProvider.overrideWithValue(false),
        topicListProvider(null).overrideWith(() => topics = _Topics()),
        for (final id in categories.keys)
          topicListProvider(id).overrideWith(_Topics.new),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    PlatformUtils.debugDesktopOverride = null;
  });

  Future<void> mount(
    WidgetTester tester, {
    Size size = const Size(1400, 800),
    bool withBottomNavigation = false,
    Widget page = const TopicsPage(),
  }) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            scrollBehavior: appScrollBehavior,
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: withBottomNavigation
                ? MediaQuery(
                    data: MediaQueryData(
                      size: size,
                      padding: const EdgeInsets.only(bottom: 24),
                      viewPadding: const EdgeInsets.only(bottom: 24),
                    ),
                    child: AdaptiveScaffold(
                      selectedIndex: 0,
                      onDestinationSelected: (_) {},
                      destinations: const [
                        AdaptiveDestination(
                          id: 'home',
                          icon: Icon(Symbols.home),
                          selectedIcon: Icon(Symbols.home),
                          label: '首页',
                        ),
                        AdaptiveDestination(
                          id: 'chat',
                          icon: Icon(Symbols.chat),
                          selectedIcon: Icon(Symbols.chat),
                          label: '聊天',
                        ),
                      ],
                      body: page,
                    ),
                  )
                : FluxScaffold(body: page),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  }

  Finder activeList() => find.byWidgetPredicate(
    (widget) =>
        widget is PositionedStreamList &&
        widget.positionKey ==
            ('topics', container.read(currentTabCategoryIdProvider)),
  );
  Finder row(int id) => find.descendant(
    of: activeList(),
    matching: find.byKey(ValueKey('topic-$id')),
  );
  PositionedStreamList list(WidgetTester tester) =>
      tester.widget<PositionedStreamList>(activeList());

  Future<void> jump(WidgetTester tester, int id) async {
    final widget = list(tester);
    final done = widget.listController.jumpToIndex(
      widget.itemKeys.indexOf('topic-$id'),
      offset: 150,
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await done;
  }

  void invokeShortcut(WidgetTester tester, ShortcutAction action) {
    final callbacks = resolveShortcutScopeCallbacks(
      registry: container.read(shortcutScopeRegistryProvider),
      scope: ShortcutScope.master,
      route: ModalRoute.of(tester.element(find.byType(TopicsPage))),
    );
    expect(callbacks[action], isNotNull);
    callbacks[action]!();
  }

  void nextTopic(WidgetTester tester) =>
      invokeShortcut(tester, ShortcutAction.nextItem);

  void saveForLater(int id) {
    container
        .read(readLaterProvider.notifier)
        .add(
          ReadLaterItem(
            topicId: id,
            title: '待阅读的话题 $id',
            scrollToPostNumber: 12,
            addedAt: DateTime.now(),
          ),
        );
  }

  final resume = find.byKey(const ValueKey('read-later-resume'));
  final allSaved = find.byKey(const ValueKey('read-later-all'));
  final toolbarBook = find.descendant(
    of: find.byType(FluxBarActions),
    matching: findAppIcon(AppIcons.readLater),
  );

  final toolbar = find.byType(FluxPageBar);
  final band = find.byKey(const ValueKey('home-collapsible-band'));
  final category = find.descendant(of: band, matching: find.text('测试分类'));
  final blur = find.descendant(
    of: toolbar,
    matching: find.byType(BackdropFilter),
  );
  // 全宽滤镜会向下溢出一段渐隐区。布局边界取承载它的栏面，
  // 避免拿滤镜的绘制范围当作搜索框和分类行的占位。
  final blurredBar = find.ancestor(
    of: blur,
    matching: find.byType(FluxBarSurface),
  );

  // 分类栏可以有横向渐隐，纵向列表不应在顶栏下再次覆盖一层页面底图。
  final listFade = find.descendant(
    of: find.byType(ShaderMask),
    matching: find.byType(PageBackdrop),
  );

  testWidgets('首页首项保持原位，越过常驻栏后只在栏内模糊', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.resetPadding);
    await mount(tester, size: const Size(390, 844));
    final expanded = tester.getRect(toolbar);
    final top = Rect.fromLTWH(
      0,
      0,
      expanded.width,
      24 + FluxPageBar.standardHeight,
    );
    expect(expanded.height, top.height + SearchCapsule.rowHeight);
    expect(blur, findsNothing);
    final firstTop = tester.getTopLeft(row(40)).dy;
    expect(firstTop, top.bottom + SearchCapsule.rowHeight + 8);
    final scroll = list(tester).scrollController;
    scroll.jumpTo(firstTop - top.bottom);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(listFade, findsNothing);
    scroll.jumpTo(firstTop - 4);
    await tester.pumpAndSettle();
    expect(tester.getRect(blurredBar), top);
    expect(listFade, findsNothing);
    expect(tester.getTopLeft(row(40)).dy, 4);
    final activeBar = tester.widget<FluxPageBar>(toolbar);
    scroll.jumpTo(firstTop + 24);
    await tester.pumpAndSettle();
    expect(tester.widget<FluxPageBar>(toolbar), same(activeBar));
    await expectScrollingBarBlur(tester);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(tester.getTopLeft(row(40)).dy, firstTop);
  });

  for (final pinned in [false, true]) {
    testWidgets('快速滚动时整块顶栏共用一个下沿，收藏分类 $pinned', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      if (pinned) container.read(pinnedCategoriesProvider.notifier).add(2);
      await mount(tester, size: const Size(400, 850));
      final gesture = await tester.startGesture(const Offset(210, 690));
      await gesture.moveBy(const Offset(0, -32));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -320));
      var partial = false;
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(blur, findsOneWidget);
        final edge = tester.getBottomLeft(band).dy;
        expect(tester.getBottomLeft(blurredBar).dy, closeTo(edge, .01));
        final gap = tester.getTopLeft(band).dy - FluxPageBar.standardHeight;
        partial |= gap > .5 && gap < SearchCapsule.rowHeight - .5;
      }
      expect(partial, isTrue);
      await gesture.moveBy(const Offset(0, 14));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      if (pinned) expect(tester.getSize(band).height, greaterThan(0));
      expect(
        tester.getBottomLeft(blurredBar).dy,
        closeTo(tester.getBottomLeft(band).dy, .01),
      );
      await gesture.up();
      await tester.pumpAndSettle();
    });
  }

  for (final (palette, primary, surface, transparent) in [
    (
      FluxPalette.light,
      const Color(0xff2e7de9),
      const Color(0xffe1e2e7),
      false,
    ),
    (FluxPalette.dark, const Color(0xffbf616a), const Color(0xff2e3440), true),
    (
      FluxPalette.light,
      const Color(0xff146c60),
      const Color(0xffdfece8),
      false,
    ),
  ]) {
    testWidgets('首页分类在选中底色上保持文字对比度 $primary', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      container.read(pinnedCategoriesProvider.notifier).add(2);
      final scheme = palette.withRoles({
        FluxColorRole.primary: primary,
        FluxColorRole.surface: surface,
      });
      final theme = FluxThemeData.standard(
        colorScheme: scheme,
        page: transparent ? FluxSwatches.transparent : surface,
      );
      await mount(
        tester,
        size: const Size(400, 850),
        page: FluxTheme(data: theme, child: const TopicsPage()),
      );
      final tabs = tester.widget<FluxTabBar>(find.byType(FluxTabBar));
      final background = Color.alphaBlend(
        primary.withValues(
          alpha: scheme.brightness == Brightness.dark ? .15 : .12,
        ),
        surface,
      );
      expect(
        ColorContrast.ratio(tabs.labelColor!, background),
        greaterThanOrEqualTo(ColorContrast.text),
      );
      if (ColorContrast.ratio(primary, background) >= ColorContrast.text) {
        expect(tabs.labelColor, primary);
      }
      expect(tabs.unselectedLabelColor, scheme.onSurfaceVariant);
    });
  }

  testWidgets('关闭自动收起时固定顶栏下沿连续，重选当前分类回顶', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await container
        .read(preferencesProvider.notifier)
        .setHideBarOnScroll(false);
    await mount(tester, size: const Size(400, 850));
    final expanded = tester.getRect(toolbar);
    final search = tester.getRect(find.byType(SearchCapsule));
    expect(tester.getSize(band).height, 40);
    expect(find.descendant(of: band, matching: find.text('＋')), findsNothing);
    expect(findAppIcon(AppIcons.menu).hitTestable(), findsOneWidget);
    await tester.tap(category);
    await tester.pumpAndSettle();
    expect(container.read(currentTabCategoryIdProvider), 2);
    await jump(tester, 60);
    expect(list(tester).scrollController.offset, greaterThan(0));
    expect(tester.getRect(toolbar), expanded);
    expect(tester.getRect(find.byType(SearchCapsule)), search);
    expect(tester.getRect(blurredBar), expanded);
    await tester.tap(category);
    await tester.pumpAndSettle();
    expect(container.read(currentTabCategoryIdProvider), 2);
    expect(list(tester).scrollController.offset, closeTo(0, .5));
  });

  testWidgets('慢拖收起分类行时先淡出，再由常驻栏显示分类名', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await mount(tester, size: const Size(390, 844));
    await tester.tap(category);
    await tester.pumpAndSettle();
    final tabs = find.byType(FluxTabBar);
    final prefix = find.byKey(const ValueKey('测试分类'));
    double opacity(Finder child) => tester
        .widget<Opacity>(
          find.ancestor(of: child, matching: find.byType(Opacity)).first,
        )
        .opacity;
    final drag = await tester.startGesture(const Offset(180, 500));
    await drag.moveBy(const Offset(0, -24));
    await tester.pump();
    await drag.moveBy(const Offset(0, -SearchCapsule.rowHeight));
    await tester.pumpAndSettle();
    expect(opacity(tabs), 1);
    var fading = false;
    var hiddenBeforeCollapse = false;
    for (var i = 0; i < 20; i++) {
      await drag.moveBy(const Offset(0, -2));
      await tester.pump(const Duration(milliseconds: 16));
      final alpha = opacity(tabs);
      fading |= alpha > 0 && alpha < 1;
      if (alpha > 0 && prefix.evaluate().isNotEmpty) {
        expect(opacity(prefix), 0);
      }
      if (!hiddenBeforeCollapse &&
          alpha == 0 &&
          tester.getSize(band).height > 0) {
        hiddenBeforeCollapse = true;
        expect(category.hitTestable(), findsNothing);
      }
    }
    expect(fading, isTrue);
    expect(hiddenBeforeCollapse, isTrue);
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getSize(band).height, 0);
    expect(opacity(prefix), 1);
  });

  testWidgets('手机分类行右侧显示当前分类更新，更新到达和加载都不挤动首项', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await mount(tester, size: const Size(390, 844));
    final start = tester.getTopLeft(row(40));
    final update = find.byType(TopicListUpdateButton);
    container.read(topicListEventsProvider.notifier).publish(
      const TopicListEvent(topicId: 200, type: 'latest', categoryId: 3),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TopicListUpdateBanner), findsNothing);
    expect(find.text('1 条更新').hitTestable(), findsOneWidget);
    expect(tester.getCenter(update).dy, tester.getCenter(category).dy);
    expect(tester.getRect(update).left, greaterThan(tester.getRect(category).right));
    expect(tester.getTopLeft(row(40)), start);
    await tester.tap(category);
    await tester.pumpAndSettle();
    expect(update, findsNothing);
    await tester.tap(find.descendant(of: band, matching: find.text('全部')));
    await tester.pumpAndSettle();
    expect(update.hitTestable(), findsOneWidget);
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(update, findsNothing);
    expect(tester.getTopLeft(row(200)), start);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('窄屏多分类横滑时更新按钮留在右边，大字号计数仍可操作', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    for (final id in categories.keys) {
      container.read(pinnedCategoriesProvider.notifier).add(id);
    }
    const size = Size(320, 680);
    await mount(
      tester,
      size: size,
      page: const MediaQuery(
        data: MediaQueryData(size: size, textScaler: TextScaler.linear(2)),
        child: TopicsPage(),
      ),
    );
    final events = container.read(topicListEventsProvider.notifier);
    for (var id = 200; id < 212; id++) {
      events.publish(TopicListEvent(topicId: id, type: 'latest', categoryId: 2));
    }
    await tester.pumpAndSettle();
    final update = find.byType(TopicListUpdateButton);
    final rect = tester.getRect(update);
    expect(tester.widget<TopicListUpdateButton>(update).count, 12);
    expect(find.descendant(of: update, matching: find.text('12')), findsOneWidget);
    expect(rect.right, lessThanOrEqualTo(size.width));
    final tabs = find.byType(FluxTabBar);
    expect(tester.getRect(tabs).right, lessThanOrEqualTo(rect.left));
    await tester.drag(tabs, const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(category.hitTestable(), findsNothing);
    expect(tester.getRect(update), rect);
    expect(update.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分类栏滚到末尾后，横滑正文自动露出新选中的分类', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    for (final id in categories.keys) {
      container.read(pinnedCategoriesProvider.notifier).add(id);
    }
    await mount(tester, size: const Size(320, 640));
    expect(category.hitTestable(), findsOneWidget);
    await tester.drag(band, const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(category.hitTestable(), findsNothing);
    expect(container.read(currentTabCategoryIdProvider), isNull);
    await tester.dragFrom(
      const Offset(280, 420),
      const Offset(-240, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(container.read(currentTabCategoryIdProvider), 2);
    expect(category.hitTestable(), findsOneWidget);
    expect(tester.getRect(category).left, greaterThanOrEqualTo(0));
  });

  testWidgets('首页顶栏支持实色模式，关闭模糊后滚动不添加滤镜', (tester) async {
    final mode = ValueNotifier(FluxBarBackground.solid);
    addTearDown(mode.dispose);
    await mount(
      tester,
      page: ValueListenableBuilder(
        valueListenable: mode,
        child: const TopicsPage(),
        builder: (_, value, child) => BlurSettingsScope(
          settings: const BlurSettings(enabled: false),
          child: FluxBarTheme(
            data: FluxBarStyle(backgroundMode: value),
            child: child!,
          ),
        ),
      ),
    );
    list(tester).scrollController.jumpTo(300);
    await tester.pumpAndSettle();
    for (final value in FluxBarBackground.values) {
      mode.value = value;
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluxPageBar>(toolbar).backgroundMode,
        value,
        reason: '滚动位置 ${list(tester).scrollController.offset}',
      );
      expect(blur, findsNothing);
      expect(listFade, findsNothing);
    }
  });

  testWidgets('首页顶栏采样跟随各分类的滚动位置', (tester) async {
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await mount(tester);
    await jump(tester, 60);
    expect(
      blur,
      findsOneWidget,
      reason: '滚动位置 ${list(tester).scrollController.offset}',
    );
    invokeShortcut(tester, ShortcutAction.nextTab);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    invokeShortcut(tester, ShortcutAction.previousTab);
    await tester.pumpAndSettle();
    expect(blur, findsOneWidget);
  });

  testWidgets('桌面分栏快速反向滚动，搜索交接时始终由一层底色承接，顶栏保持实色', (tester) async {
    await mount(
      tester,
      page: const FluxAdaptiveScope(
        platform: TargetPlatform.windows,
        input: FluxInput.desktop,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 390, child: TopicsPage()),
        ),
      ),
    );
    final scroll = list(tester).scrollController;
    final capsule = find.byType(SearchCapsule);
    final ownFill = find.descendant(
      of: capsule,
      matching: find.byType(FluxSurface),
    );
    final actions = find.ancestor(
      of: findAppIcon(AppIcons.debug),
      matching: find.byType(FluxBarActionGroup),
    );
    final theme = FluxTheme.of(tester.element(toolbar));
    final side = FluxDivider.regionSideOf(tester.element(toolbar));
    final divider = find.descendant(
      of: toolbar,
      matching: find.byWidgetPredicate(
        (widget) => switch (widget) {
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(border: Border(:final bottom)),
          ) =>
            bottom == side,
          _ => false,
        },
      ),
    );
    final expanded = tester.getRect(capsule);
    var inFlight = false;
    var joining = false;
    void checkFrame() {
      final bar = tester.widget<FluxPageBar>(toolbar);
      expect(bar.backgroundMode, FluxBarBackground.solid);
      expect(bar.backgroundColor, theme.colorScheme.surface);
      expect(bar.scrolledUnderElevation, 0);
      expect(blur, findsNothing);
      final search = tester.widget<SearchCapsule>(capsule);
      final dock = tester.widget<FluxBarActionGroup>(actions).dock;
      expect(dock != null, search.dockProgress == 1);
      if (dock == null) {
        expect(ownFill, findsOneWidget);
        inFlight |= search.dockProgress > 0;
      } else {
        expect(ownFill, findsNothing);
        joining |= dock.value.progress > 0 && dock.value.progress < 1;
      }
    }

    checkFrame();
    expect(divider, findsNothing);
    for (final offset in [160.0, 0.0, 180.0, 0.0]) {
      scroll.jumpTo(offset);
      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 8));
        checkFrame();
      }
      expect(divider, offset > 0 ? findsOneWidget : findsNothing);
    }
    await tester.pumpAndSettle();
    checkFrame();
    expect(inFlight, isTrue);
    expect(joining, isTrue);
    expect(tester.getRect(capsule), expanded);
  });

  testWidgets('搜索短滑越过栏边后吸回时整栏不闪，继续滚动才一起显示高光', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    user = User(id: 1, username: 'tester', trustLevel: 1);
    await mount(tester, size: const Size(390, 844));
    final bell = find.byType(NotificationIconButton);
    final menu = findAppIcon(AppIcons.menu);
    void checkEdge(double progress) {
      for (final control in [menu, bell]) {
        expect(
          FluxBarSurface.edgeProgressOf(tester.element(control)),
          progress,
        );
      }
    }

    final gesture = await tester.startGesture(const Offset(150, 540));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    for (int i = 0; i < 64; i++) {
      if (i < 30) await gesture.moveBy(const Offset(0, -2));
      if (i == 30) await gesture.up();
      await tester.pump(const Duration(milliseconds: 16));
      if (i == 29) expect(list(tester).scrollController.offset, 60);
      expect(blur, findsNothing, reason: '第 $i 帧');
      checkEdge(0);
    }
    await tester.pumpAndSettle();
    expect(list(tester).scrollController.offset, SearchCapsule.rowHeight);
    final next = await tester.startGesture(const Offset(150, 540));
    await next.moveBy(const Offset(0, -24));
    await tester.pump();
    await next.moveBy(const Offset(0, -32));
    await tester.pumpAndSettle();
    expect(list(tester).scrollController.offset, 80);
    expect(blur, findsOneWidget);
    checkEdge(1);
    await next.moveBy(const Offset(0, 20));
    await tester.pumpAndSettle();
    expect(list(tester).scrollController.offset, 60);
    checkEdge(1);
    await next.moveBy(const Offset(0, 12));
    await next.up();
    await tester.pumpAndSettle();
    checkEdge(0);
  });

  testWidgets('窄屏搜索收起后与通知共用一圈高光，左右操作组等高且按钮不移位', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    PreloadedDataService().debugSeed(
      siteSettings: {'ai_embeddings_semantic_search_enabled': false},
      loaded: true,
    );
    addTearDown(
      () => PreloadedDataService().debugSeed(siteSettings: null, loaded: false),
    );
    user = User(
      id: 1,
      username: 'tester',
      trustLevel: 1,
      allUnreadNotificationsCount: 120,
    );
    await mount(tester, size: const Size(320, 568));
    final bell = find.byType(NotificationIconButton);
    final left = find.ancestor(
      of: findAppIcon(AppIcons.menu),
      matching: find.byType(FluxBarActionGroup),
    );
    final right = find.ancestor(
      of: bell,
      matching: find.byType(FluxBarActionGroup),
    );
    final highlights = find.descendant(
      of: right,
      matching: find.byWidgetPredicate(
        (widget) => switch (widget) {
          DecoratedBox(
            decoration: ShapeDecoration(shape: FluxEdgeBorder(:final side)),
          ) =>
            side.color.a > 0,
          _ => false,
        },
      ),
    );
    final slot = Size.square(
      FluxTheme.of(tester.element(left)).density.minTarget,
    );
    expect(
      tester.getSize(toolbar).height,
      FluxPageBar.standardHeight + SearchCapsule.rowHeight,
    );
    expect(tester.getCenter(left).dy, FluxPageBar.standardHeight / 2);
    final menu = tester.getRect(left);
    final notification = tester.getRect(bell);
    final expanded = tester.getRect(right);
    expect(menu.size, slot);
    expect(notification.size, slot);
    expect(expanded.topLeft, notification.topLeft);
    expect(expanded.height, menu.height);
    expect(highlights, findsNothing);

    final capsule = find.byType(SearchCapsule);
    final initialWidth = tester.getSize(capsule).width;
    final gesture = await tester.startGesture(const Offset(160, 420));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -36));
    await tester.pump();
    var moving = false;
    var connecting = false;
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final bounds = tester.getRect(capsule);
      final dock = tester.widget<FluxBarActionGroup>(right).dock?.value;
      if (dock != null && dock.progress > 0 && dock.progress < 1) {
        connecting = true;
        expect(
          dock.bounds.center + notification.center - Offset(slot.width, 0),
          bounds.center,
        );
        expect(tester.getRect(bell), notification);
        expect(tester.widget<SearchCapsule>(capsule).dockProgress, 1);
      }
      moving |= bounds.width > slot.width && bounds.width < initialWidth;
      expect(
        bounds.bottom,
        lessThanOrEqualTo(tester.getTopLeft(band).dy + .01),
      );
    }
    expect(moving, isTrue);
    expect(connecting, isTrue);
    await gesture.moveBy(const Offset(0, -120));
    await gesture.up();
    await tester.pumpAndSettle();
    final search = tester.getRect(find.byType(SearchCapsule));
    final collapsed = tester.getRect(right);
    expect(
      find.descendant(of: right, matching: find.byType(SearchCapsule)),
      findsOneWidget,
    );
    expect(search.size, slot);
    expect(search.topRight, notification.topLeft);
    expect(collapsed.topLeft, search.topLeft);
    expect(collapsed.bottomRight, expanded.bottomRight);
    expect(highlights, findsOneWidget);
    expect(tester.getRect(highlights), collapsed);
    expect(tester.getRect(bell), notification);
    expect(tester.getRect(left), menu);

    // 打开搜索时从整组脱开，中途返回也能合回原位。
    final link = tester.widget<FluxBarActionGroup>(right).dock!;
    expect(link.value.progress, 1);
    await tester.tap(capsule);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(link.value.progress, inExclusiveRange(0, 1));
    expect(link.value.bounds.width, greaterThan(slot.width));
    expect(tester.getRect(bell), notification);
    await tester.pump(const Duration(milliseconds: 64));
    expect(link.value.progress, 0);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(tester.widget<FluxBarActionGroup>(right).dock!.value.progress, 1);
    expect(tester.getRect(bell), notification);
    expect(tester.takeException(), isNull);
  });

  testWidgets('直接点搜索栏立即聚焦，右缘固定，首页菜单保持原位和尺寸', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    PreloadedDataService().debugSeed(
      siteSettings: {'ai_embeddings_semantic_search_enabled': false},
      loaded: true,
    );
    addTearDown(
      () => PreloadedDataService().debugSeed(siteSettings: null, loaded: false),
    );
    await mount(tester, size: const Size(390, 844));
    final menu = findAppIcon(AppIcons.menu);
    final field = find.byType(FluxInputShell);
    final origin = tester.getRect(field);
    final menuOrigin = tester.getCenter(menu);
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    await tester.tap(find.byType(SearchCapsule));
    await tester.pump();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(tester.getRect(field), origin);
    await tester.pump(const Duration(milliseconds: 65));
    final midway = tester.getRect(field);
    expect(midway.top, inExclusiveRange(4, origin.top));
    final startOffset = FluxSpacing.touchTarget + FluxSpacing.small;
    expect(
      midway.width,
      inExclusiveRange(origin.width - startOffset, origin.width),
    );
    expect(midway.right, closeTo(origin.right, 0.1));
    expect(tester.getCenter(menu), menuOrigin);
    final icon = tester.renderObject<RenderBox>(menu);
    final paintedWidth =
        icon.localToGlobal(Offset(icon.size.width, 0)).dx -
        icon.localToGlobal(Offset.zero).dx;
    expect(paintedWidth, icon.size.width);
    await tester.pumpAndSettle();
    expect(tester.getCenter(field).dy, SearchCapsule.editRowHeight / 2);
    expect(
      tester.getCenter(field).dy,
      tester.getCenter(find.byType(AppBackButton)).dy,
    );
    expect(tester.getRect(field).width, origin.width - startOffset);
    await tester.tap(find.byType(AppBackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(tester.getRect(field).top, inExclusiveRange(4, origin.top));
    expect(tester.getCenter(menu), menuOrigin);
    await tester.pumpAndSettle();
    expect(tester.getCenter(menu), menuOrigin);
    expect(tester.getRect(field), origin);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('内嵌续读条只在首页信息流显示，滚出屏幕后顶栏不出现书本', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    saveForLater(301);
    await mount(tester, size: const Size(390, 844));
    expect(list(tester).itemKeys, isNot(contains('topics-read-later')));
    expect(toolbarBook, findsNothing);

    await container.read(preferencesProvider.notifier).setReadLaterInFeed(true);
    await tester.pumpAndSettle();
    expect(
      list(tester).itemKeys,
      containsAllInOrder([
        'topics-filter-hint',
        'topics-read-later',
        'topics-pinned-header',
      ]),
    );
    expect(resume.hitTestable(), findsOneWidget);
    expect(toolbarBook, findsNothing);
    saveForLater(302);
    await tester.pumpAndSettle();
    expect(find.text('待阅读的话题 302'), findsOneWidget);
    expect(find.text('待阅读的话题 301'), findsNothing);
    await tester.tap(allSaved);
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    await jump(tester, 90);
    expect(resume.hitTestable(), findsNothing);
    expect(find.byType(FluxBarActions), findsWidgets);
    expect(toolbarBook, findsNothing);
    container.read(scrollToTopProvider.notifier).trigger();
    await tester.pumpAndSettle();
    expect(toolbarBook, findsNothing);
    expect(resume.hitTestable(), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('内嵌清单为空时不占位，滚动中增删或切换入口保持当前话题位置', (tester) async {
    final prefs = container.read(preferencesProvider.notifier);
    await prefs.setReadLaterInFeed(true);
    await prefs.setHideBarOnScroll(false);
    await mount(tester, size: const Size(320, 568));
    expect(list(tester).itemKeys, isNot(contains('topics-read-later')));
    expect(toolbarBook, findsNothing);
    await jump(tester, 90);
    final before = tester.getTopLeft(row(90)).dy;
    saveForLater(303);
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, contains('topics-read-later'));
    expect(toolbarBook, findsNothing);
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    container.read(readLaterProvider.notifier).remove(303);
    await tester.pumpAndSettle();
    expect(toolbarBook, findsNothing);
    expect(list(tester).itemKeys, isNot(contains('topics-read-later')));
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    saveForLater(304);
    await tester.pumpAndSettle();
    await prefs.setReadLaterInFeed(false);
    await tester.pumpAndSettle();
    expect(toolbarBook, findsNothing);
    expect(list(tester).itemKeys, isNot(contains('topics-read-later')));
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    await dispose(tester);
  });

  testWidgets('双栏从续读条和清单定位保存楼层，分类不显示入口', (tester) async {
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await container.read(preferencesProvider.notifier).setReadLaterInFeed(true);
    saveForLater(301);
    saveForLater(302);
    await mount(tester);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(container.read(selectedTopicProvider).topicId, 302);
    expect(container.read(selectedTopicProvider).scrollToPostNumber, 12);
    expect(navigatorKey.currentState!.canPop(), isFalse);

    await tester.tap(allSaved);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切换到悬浮球'));
    await tester.pumpAndSettle();
    expect(resume, findsNothing);
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(ReadLaterOverlay),
        matching: find.byKey(const ValueKey(301)),
      ),
    );
    await tester.pumpAndSettle();
    expect(container.read(selectedTopicProvider).topicId, 301);
    expect(container.read(selectedTopicProvider).scrollToPostNumber, 12);
    expect(navigatorKey.currentState!.canPop(), isFalse);
    await container.read(preferencesProvider.notifier).setReadLaterInFeed(true);
    await tester.pumpAndSettle();
    invokeShortcut(tester, ShortcutAction.nextTab);
    await tester.pumpAndSettle();
    expect(container.read(currentTabCategoryIdProvider), 2);
    expect(list(tester).itemKeys, isNot(contains('topics-read-later')));
    expect(toolbarBook, findsNothing);
    invokeShortcut(tester, ShortcutAction.previousTab);
    await tester.pumpAndSettle();
    expect(resume.hitTestable(), findsOneWidget);
    expect(toolbarBook, findsNothing);
    await dispose(tester);
  });

  testWidgets('首页斜向竖滑不拉出抽屉，明确右滑仍跟手拉出', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await mount(tester, size: const Size(390, 844), withBottomNavigation: true);
    await jump(tester, 70);
    final scroll = list(tester).scrollController;
    final before = scroll.offset;
    final diagonal = await tester.startGesture(const Offset(180, 450));
    await diagonal.moveBy(const Offset(24, -12));
    await diagonal.moveBy(const Offset(10, -40));
    await diagonal.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(scroll.offset, greaterThan(before + 60));
    expect(CategoryDrawerHost.isOpen, isFalse);
    await diagonal.cancel();
    await tester.pumpAndSettle();

    final horizontal = await tester.startGesture(const Offset(100, 450));
    await horizontal.moveBy(const Offset(30, -5));
    await horizontal.moveBy(const Offset(180, -10));
    await tester.pump();
    expect(CategoryDrawerHost.isOpen, isTrue);
    await horizontal.up();
    await tester.pumpAndSettle();
    expect(CategoryDrawerHost.isOpen, isTrue);
    CategoryDrawerHost.close();
    await tester.pumpAndSettle();
    await dispose(tester);
  });

  testWidgets('首页斜向竖滑不切分类，明确左滑仍切换分类', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await mount(tester, size: const Size(390, 844));
    await jump(tester, 70);
    final scroll = list(tester).scrollController;
    final before = scroll.offset;
    final diagonal = await tester.startGesture(const Offset(250, 450));
    await diagonal.moveBy(const Offset(-24, -12));
    await diagonal.moveBy(const Offset(-10, -40));
    await diagonal.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(scroll.offset, greaterThan(before + 60));
    expect(container.read(currentTabCategoryIdProvider), isNull);
    await diagonal.cancel();
    await tester.pumpAndSettle();
    await tester.dragFrom(
      const Offset(320, 450),
      const Offset(-280, -20),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(container.read(currentTabCategoryIdProvider), 2);
    await dispose(tester);
  });

  testWidgets('首页没有话题时插画在顶栏下方居中，下拉刷新后恢复话题列表', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await mount(tester, size: const Size(390, 844));
    final controller = list(tester).scrollController;
    final firstRowTop = tester.getTopLeft(row(40)).dy;
    final viewport = tester.getRect(activeList());
    topics.publish([]);
    await tester.pumpAndSettle();

    final empty = find.byType(FluxEmptyState);
    final icon = find.descendant(
      of: empty,
      matching: find.byType(AppEmptyIcon),
    );
    final title = find.text(S.current.topics_noTopics);
    expect(tester.widget<AppEmptyIcon>(icon).icon, AppIcons.article);
    expect(find.byType(PagedListFooter), findsNothing);
    expect(tester.getTopLeft(empty).dy, closeTo(firstRowTop, .5));
    final centerY =
        (tester.getTopLeft(icon).dy + tester.getBottomLeft(title).dy) / 2;
    expect(centerY, closeTo((firstRowTop + viewport.bottom - 12) / 2, .5));

    await tester.drag(empty, const Offset(0, 280));
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    expect(row(40), findsOneWidget);
    expect(list(tester).scrollController, same(controller));
  });

  testWidgets('首页筛选后全空时提示和续读条仍可用，点击新话题可回到列表', (tester) async {
    final prefs = container.read(preferencesProvider.notifier);
    await prefs.setTopicFilterKeywords(['屏蔽关键词']);
    await prefs.setReadLaterInFeed(true);
    saveForLater(301);
    await mount(tester, size: const Size(390, 844));
    topics.publish([topic(40, title: '屏蔽关键词')]);
    container
        .read(topicListEventsProvider.notifier)
        .publish(
          const TopicListEvent(topicId: 200, type: 'latest', categoryId: 2),
        );
    await tester.pumpAndSettle();

    final banner = find.byType(TopicListUpdateBanner);
    final hint = find.byType(KeywordFilterHintBar);
    final entry = find.byType(ReadLaterFeedEntry);
    final empty = find.byType(FluxEmptyState);
    expect(banner.hitTestable(), findsOneWidget);
    expect(hint.hitTestable(), findsOneWidget);
    expect(resume.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(empty).dy,
      closeTo(tester.getBottomLeft(entry).dy, .5),
    );
    await tester.tap(banner);
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    expect(row(200), findsOneWidget);
    expect(list(tester).scrollController.offset, closeTo(0, .5));
  });

  testWidgets('首页仅有折叠置顶或仍有后续页时保留列表，末页为空才显示空态', (tester) async {
    await mount(tester);
    topics.publish([topic(40, pinned: true)]);
    await tester.pumpAndSettle();
    final empty = find.byType(FluxEmptyState);
    expect(empty, findsNothing);
    expect(row(40), findsNothing);
    expect(find.text(S.current.common_noMore), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    expect(row(40), findsOneWidget);

    topics.publish([], hasMore: true);
    await tester.pump();
    expect(empty, findsNothing);
    expect(find.byType(PagedListFooter), findsOneWidget);
    topics.page = Completer();
    final loading = topics.loadMore();
    await tester.pump();
    expect(
      tester
          .widget<PagedListFooter>(find.byType(PagedListFooter))
          .isLoadingMore,
      isTrue,
    );
    topics.page!.complete([]);
    await loading;
    await tester.pumpAndSettle();
    expect(empty, findsOneWidget);
    expect(find.byType(PagedListFooter), findsNothing);
  });

  testWidgets('手机滚到列表末端时页尾加载指示器保持可见', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await container
        .read(preferencesProvider.notifier)
        .setHideBarOnScroll(false);
    await mount(tester, size: const Size(375, 815), withBottomNavigation: true);
    topics.page = Completer();
    topics.publish(topics.items.take(20).toList(), hasMore: true);
    await tester.pump();
    final scroll = list(tester).scrollController;
    scroll.jumpTo(scroll.position.maxScrollExtent - 100);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(topics.loadMoreCalls, 1);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    final spinner = find.descendant(
      of: find.byType(TopicsPage),
      matching: find.byType(FluxSpinner),
    );
    expect(spinner, findsOneWidget);
    final bar = tester.getRect(find.byType(AdaptiveBottomNavigation));
    expect(tester.getRect(spinner).bottom, lessThan(bar.top));
    await tester.pump(const Duration(seconds: 2));
    expect(spinner, findsOneWidget);
    expect(topics.loadMoreCalls, 1);
    topics.page!.complete([for (var n = 60; n < 80; n++) topic(n)]);
    await tester.pump();
    expect(list(tester).itemKeys, contains('topic-60'));
    await tester.pumpAndSettle();
    expect(spinner, findsNothing);
    await dispose(tester);
  });

  testWidgets('新话题提示出现及批量插入后保持当前卡片位置', (tester) async {
    await mount(tester);
    await jump(tester, 90);
    final before = tester.getTopLeft(row(90)).dy;
    container
        .read(topicListEventsProvider.notifier)
        .publish(
          const TopicListEvent(topicId: 200, type: 'latest', categoryId: 2),
        );
    await tester.pump();
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    topics.publish([
      for (var id = 200; id < 220; id++) topic(id),
      ...topics.items,
    ]);
    await tester.pump();
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    await dispose(tester);
  });

  testWidgets('贴顶收到新话题后可立即查看并保持顶部', (tester) async {
    await mount(tester);
    container
        .read(topicListEventsProvider.notifier)
        .publish(
          const TopicListEvent(topicId: 200, type: 'latest', categoryId: 2),
        );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(find.byType(TopicListUpdateBanner), findsOneWidget);
    await tester.tap(find.byType(TopicListUpdateBanner));
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(find.byType(TopicListUpdateBanner), findsNothing);
    expect(row(200), findsOneWidget);
    expect(list(tester).scrollController.offset, closeTo(0, 0.5));
    expect(tester.getTopLeft(row(200)).dy, lessThan(300));
    await dispose(tester);
  });

  testWidgets('拖动中插入新话题仍能继续拖动', (tester) async {
    await mount(tester);
    await jump(tester, 90);
    final gesture = await tester.startGesture(const Offset(700, 450));
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    final before = tester.getTopLeft(row(90)).dy;
    topics.publish([
      for (var id = 200; id < 220; id++) topic(id),
      ...topics.items,
    ]);
    await tester.pump();
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    expect(
      list(tester).scrollController.position.isScrollingNotifier.value,
      isTrue,
    );
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(tester.getTopLeft(row(90)).dy, closeTo(before - 40, 0.5));
    await tester.pump(const Duration(seconds: 1));
    await gesture.up();
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(
      list(tester).scrollController.position.isScrollingNotifier.value,
      isFalse,
    );
    await dispose(tester);
  });

  testWidgets('筛掉上方卡片并显示提示条时保持当前话题', (tester) async {
    await mount(tester);
    topics.publish([
      for (var id = 40; id < 140; id++)
        topic(id, title: id < 80 ? '屏蔽关键词 $id' : '保留话题 $id'),
    ]);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await jump(tester, 90);
    final before = tester.getTopLeft(row(90)).dy;
    await container.read(preferencesProvider.notifier).setTopicFilterKeywords([
      '屏蔽关键词',
    ]);
    await tester.pump();
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    await dispose(tester);
  });

  testWidgets('J 导航通过真实索引把远处话题移入视口', (tester) async {
    await mount(tester);
    container.read(selectedTopicProvider.notifier).select(topicId: 100);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    nextTopic(tester);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(container.read(selectedTopicProvider).topicId, 101);
    final target = tester.getRect(row(101));
    expect(target.top, greaterThanOrEqualTo(48));
    expect(target.bottom, lessThanOrEqualTo(800));
    await dispose(tester);
  });

  testWidgets('键盘定位期间插入话题后仍定位选中项', (tester) async {
    await mount(tester);
    container.read(selectedTopicProvider.notifier).select(topicId: 100);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    nextTopic(tester);
    topics.publish([
      for (var id = 200; id < 220; id++) topic(id),
      ...topics.items,
    ]);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(container.read(selectedTopicProvider).topicId, 101);
    expect(tester.getRect(row(101)).top, greaterThanOrEqualTo(48));
    expect(tester.getRect(row(101)).bottom, lessThanOrEqualTo(800));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 160)),
    );
    nextTopic(tester);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(container.read(selectedTopicProvider).topicId, 102);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 160)),
    );
    invokeShortcut(tester, ShortcutAction.previousItem);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(container.read(selectedTopicProvider).topicId, 101);
    await dispose(tester);
  });

  testWidgets('到底翻页结果及时显示且不会重复请求', (tester) async {
    await mount(tester);
    topics.page = Completer();
    topics.publish(topics.items, hasMore: true);
    await tester.pump();
    final sc = list(tester).scrollController;
    sc.jumpTo(sc.position.maxScrollExtent);
    await tester.pump();
    expect(topics.loadMoreCalls, 1);
    await tester.pump();
    expect(topics.loadMoreCalls, 1);
    topics.page!.complete([topic(140), topic(141)]);
    await tester.pump();
    expect(list(tester).itemKeys, contains('topic-140'));
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(topics.loadMoreCalls, 1);
    await dispose(tester);
  });

  testWidgets('再点首页回顶时搜索只展开一次，不提前脱离通知又缩回', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    user = User(id: 1, username: 'tester', trustLevel: 1);
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await container.read(preferencesProvider.notifier).setHideBarOnScroll(true);
    await mount(
      tester,
      size: const Size(390, 844),
      withBottomNavigation: true,
      page: const TopicsScreen(),
    );
    final search = find.byType(SearchCapsule);
    final expanded = tester.getRect(search);
    final scroll = list(tester).scrollController;
    scroll.jumpTo(1600);
    await tester.pumpAndSettle();
    // 在列表深处反向滚动，露出底栏，此时搜索仍与通知合并。
    scroll.jumpTo(1400);
    await tester.pumpAndSettle();
    final docked = tester.getRect(search);
    expect(
      docked.topRight,
      tester.getTopLeft(find.byType(NotificationIconButton)),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AdaptiveBottomNavigation),
        matching: find.text('首页'),
      ),
    );

    var previousY = docked.center.dy;
    var moving = false;
    for (var frame = 0; frame < 150; frame++) {
      await tester.pump(const Duration(milliseconds: 8));
      final bounds = tester.getRect(search);
      if (scroll.offset > SearchCapsule.rowHeight) {
        expect(bounds, docked, reason: '第 $frame 帧仍距顶 ${scroll.offset}');
      }
      expect(bounds.center.dy, greaterThanOrEqualTo(previousY - .01));
      previousY = bounds.center.dy;
      moving |= bounds.width > docked.width && bounds.width < expanded.width;
      if (scroll.offset == 0 && bounds == expanded) break;
    }
    expect(moving, isTrue);
    expect(scroll.offset, 0);
    expect(tester.getRect(search), expanded);
    await dispose(tester);
  });

  testWidgets('列表静默校正到顶部后再点回顶，没有滚动增量也能展开搜索', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await mount(tester, size: const Size(390, 844));
    final search = find.byType(SearchCapsule);
    final expanded = tester.getRect(search);
    final scroll = list(tester).scrollController;
    scroll.jumpTo(600);
    await tester.pumpAndSettle();
    // 模拟视口在布局期间校正位置，不发送滚动通知。
    scroll.position.correctBy(-scroll.offset);
    expect(scroll.position.extentAboveViewport, 0);
    expect(tester.getSize(search).width, lessThan(expanded.width));

    container.read(scrollToTopProvider.notifier).trigger();
    await tester.pumpAndSettle();
    expect(tester.getRect(search), expanded);
  });

  for (final floating in [true, false]) {
    testWidgets('再点首页回顶，双击只刷新一次，遵循自定义手势 floating=$floating', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      final prefs = container.read(preferencesProvider.notifier);
      await prefs.setBottomNavFloating(floating);
      await prefs.setHideBarOnScroll(false);
      await mount(
        tester,
        size: const Size(390, 844),
        withBottomNavigation: true,
        page: const TopicsScreen(),
      );
      final home = find.descendant(
        of: find.byType(AdaptiveBottomNavigation),
        matching: find.text('首页'),
      );
      await jump(tester, 90);
      final before = topics.builds;
      await tester.tap(home);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(list(tester).scrollController.offset, closeTo(0, .5));
      expect(topics.builds, before);

      await jump(tester, 80);
      final count = container.read(scrollToTopProvider);
      await tester.tap(home);
      await tester.pump(const Duration(milliseconds: 70));
      await tester.tap(home);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(topics.builds, before + 1);
      expect(container.read(scrollToTopProvider), count + 1);
      expect(list(tester).scrollController.offset, closeTo(0, .5));

      await prefs.setBottomSingleTapAction(NavTapAction.refresh);
      await prefs.setBottomDoubleTapAction(NavTapAction.none);
      await tester.pumpAndSettle();
      await tester.tap(home);
      expect(container.read(scrollToTopProvider), count + 2);
      await tester.pumpAndSettle();
      expect(topics.builds, before + 2);
      await dispose(tester);
    });
  }

  Widget homeWithFab() => MasterDetailLayout(
    master: const TopicsPage(),
    masterFloatingActionButton: TopicsFab(
      canCreate: user != null,
      onCreateTopic: () {},
      onOpenDrafts: () {},
    ),
  );

  void expectAboveBar(WidgetTester tester, Finder button) {
    final bar = tester.getRect(find.byType(AdaptiveBottomNavigation));
    expect(
      tester.getBottomRight(button).dy,
      closeTo(bar.top - FluxSpacing.medium, .01),
    );
  }

  testWidgets('窄屏可直接刷新回顶，展开创作菜单暂时隐藏刷新，收起后仍可单击', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    user = User(id: 1, username: 'tester', trustLevel: 1);
    await mount(
      tester,
      size: const Size(320, 640),
      withBottomNavigation: true,
      page: homeWithFab(),
    );
    final trigger = find.byKey(const ValueKey('topics-create-menu'));
    final refresh = find.byKey(const ValueKey('topics-refresh'));
    final prefs = container.read(preferencesProvider.notifier);
    await prefs.setHideBarOnScroll(false);
    await tester.pumpAndSettle();
    expectAboveBar(tester, trigger);
    final anchor = tester.getRect(trigger);
    expect(refresh, findsNothing);
    await prefs.setHomeRefreshButton(true);
    await tester.pumpAndSettle();
    await jump(tester, 90);
    final before = topics.builds;
    expect(tester.getRect(trigger), anchor);
    expect(refresh.hitTestable(), findsOneWidget);
    final hot = tester.getRect(refresh);
    expect(hot.size, const Size.square(48));
    expect(hot.center.dx, anchor.center.dx);
    final face = tester.getRect(
      find.descendant(of: refresh, matching: find.byType(FluxSurface)),
    );
    expect(face.size, const Size.square(44));
    expect(face.center, hot.center);
    expect(anchor.top - face.bottom, closeTo(10, .01));
    expect(tester.getSemantics(refresh), isSemantics(hasTapAction: true));
    expect(find.byType(NotificationIconButton).hitTestable(), findsOneWidget);
    await tester.tap(refresh);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(topics.builds, before + 1);
    expect(list(tester).scrollController.offset, closeTo(0, .5));

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(tester.getRect(trigger), anchor);
    expect(refresh.hitTestable(), findsNothing);
    expect(find.text(S.current.topicsScreen_myDrafts), findsOneWidget);
    expect(find.text(S.current.topicsScreen_createTopic), findsOneWidget);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(refresh.hitTestable(), findsOneWidget);
    await tester.tap(refresh);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(topics.builds, before + 2);
    await prefs.setHomeRefreshButton(false);
    await tester.pumpAndSettle();
    expect(refresh, findsNothing);
    expect(tester.getRect(trigger), anchor);
    await dispose(tester);
  });

  for (final floating in [true, false]) {
    testWidgets('切换快捷刷新只改变列表尾距，加号始终位于底栏上方 floating=$floating', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      user = User(id: 1, username: 'tester', trustLevel: 1);
      final prefs = container.read(preferencesProvider.notifier);
      await prefs.setBottomNavFloating(floating);
      await prefs.setHideBarOnScroll(false);
      await mount(
        tester,
        size: const Size(390, 844),
        withBottomNavigation: true,
        page: homeWithFab(),
      );
      final widget = list(tester);
      final done = widget.listController.jumpToIndex(
        widget.itemKeys.length - 1,
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      await done;
      final inset = find.descendant(
        of: activeList(),
        matching: find.byKey(const ValueKey('topics-bottom-inset')),
      );
      final trigger = find.byKey(const ValueKey('topics-create-menu'));
      final initial = tester.getSize(inset).height;
      final anchor = tester.getRect(trigger);
      expectAboveBar(tester, trigger);
      final bottom = tester.getBottomLeft(
        find.byType(AdaptiveBottomNavigation),
      );
      expect(initial, closeTo(12 + bottom.dy - anchor.top, .01));
      await prefs.setHomeRefreshButton(true);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(inset).height,
        initial + BottomNavClearance.quickRefreshHeight,
      );
      expect(tester.getRect(trigger), anchor);
      await prefs.setHomeRefreshButton(false);
      await tester.pumpAndSettle();
      expect(tester.getSize(inset).height, initial);
      expect(tester.getRect(trigger), anchor);
      await dispose(tester);
    });
  }

  testWidgets('访客没有创作菜单，启用刷新后可在底部一键回顶刷新', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await mount(
      tester,
      size: const Size(390, 844),
      withBottomNavigation: true,
      page: homeWithFab(),
    );
    final refresh = find.byKey(const ValueKey('topics-refresh'));
    expect(refresh, findsNothing);
    await jump(tester, 90);
    container.read(scrollToTopProvider.notifier).trigger();
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(list(tester).scrollController.offset, closeTo(0, 0.5));
    final before = topics.builds;
    await container
        .read(preferencesProvider.notifier)
        .setHomeRefreshButton(true);
    await tester.pumpAndSettle();
    expect(find.byType(FluxFabMenuButton), findsNothing);
    final bar = tester.getRect(find.byType(AdaptiveBottomNavigation));
    final button = tester.getRect(refresh.hitTestable());
    expect(button.size, const Size.square(48));
    expect(bar.top - button.bottom, greaterThanOrEqualTo(FluxSpacing.medium));
    await tester.tap(refresh);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(topics.builds, before + 1);
    expect(row(40), findsOneWidget);
    await container
        .read(preferencesProvider.notifier)
        .setHomeRefreshButton(false);
    await tester.pumpAndSettle();
    expect(refresh, findsNothing);
    await dispose(tester);
  });

  testWidgets('分类切换后各自恢复阅读位置', (tester) async {
    container.read(pinnedCategoriesProvider.notifier).add(2);
    await mount(tester);
    await jump(tester, 90);
    final before = tester.getTopLeft(row(90)).dy;
    invokeShortcut(tester, ShortcutAction.nextTab);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(container.read(currentTabCategoryIdProvider), 2);
    await jump(tester, 110);
    invokeShortcut(tester, ShortcutAction.previousTab);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(container.read(currentTabCategoryIdProvider), isNull);
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    await dispose(tester);
  });

  testWidgets('手机宽度变化后保持首个阅读话题', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await mount(tester, size: const Size(390, 844));
    final widget = list(tester);
    final done = widget.listController.jumpToIndex(
      widget.itemKeys.indexOf('topic-90'),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await done;
    final before = tester.getTopLeft(row(90)).dy;
    tester.view.physicalSize = const Size(600, 844);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    expect(tester.getTopLeft(row(90)).dy, closeTo(before, 0.5));
    await dispose(tester);
  });

  testWidgets('低帧率下拖动结束后头部弹簧能够收敛', (tester) async {
    await mount(tester);
    await jump(tester, 90);
    final gesture = await tester.startGesture(const Offset(700, 450));
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    await gesture.up();
    final frames = await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(frames, lessThan(50));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await dispose(tester);
  });

  testWidgets('续读和置顶共用一组，收起和移除续读时保留正确的首尾圆角', (tester) async {
    await container.read(preferencesProvider.notifier).setReadLaterInFeed(true);
    saveForLater(301);
    await mount(tester, size: const Size(390, 844));
    topics.publish([
      topic(40, title: '置顶一', pinned: true, unseen: true),
      topic(41, title: '普通话题'),
    ]);
    await tester.pumpAndSettle();
    final later = find.byType(ReadLaterFeedEntry);
    final pinned = find.byType(PinnedTopicsHeader);
    FluxListItem segment(Finder parent) => tester.widget<FluxListItem>(
      find.descendant(of: parent, matching: find.byType(FluxListItem)),
    );
    expect(segment(later).index, 0);
    expect(segment(later).count, 3);
    expect(segment(later).color, segment(pinned).color);
    expect(segment(pinned).index, 1);
    expect(segment(pinned).count, 3);
    expect(segment(row(40)).index, 2);
    expect(tester.getBottomLeft(later).dy, tester.getTopLeft(pinned).dy);
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    expect(segment(pinned).count, 2);
    expect(segment(later).count, 2);
    expect(row(40), findsNothing);
    await container
        .read(preferencesProvider.notifier)
        .setReadLaterInFeed(false);
    await tester.pumpAndSettle();
    expect(later, findsNothing);
    expect(segment(pinned).index, 0);
    expect(segment(pinned).count, 1);
    expect(row(41), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('手机首页的独立话题卡保留赞和回复，分页不插入分隔线', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    await mount(tester, size: const Size(380, 812));
    final items = [
      topic(40, title: '置顶', pinned: true, unseen: true),
      topic(41, title: '普通话题'),
    ];
    topics.publish(items);
    await tester.pumpAndSettle();
    void checkLayout() {
      final pinned = tester.widget<CompactTopicCard>(
        find.descendant(of: row(40), matching: find.byType(CompactTopicCard)),
      );
      expect(pinned.group, (index: 1, count: 2));
      final card = find.descendant(
        of: row(41),
        matching: find.byType(PaintedTopicCard),
      );
      final layout = tester.widget<PaintedTopicCard>(card).layout;
      expect(layout.appearance.continuous, isFalse);
      expect(layout.appearance.gap, 6);
      expect(layout.appearance.radius, 16);
      expect(
        tester.getTopLeft(card).dx + layout.titleOffset.dx,
        24,
      );
      // 宽度为 380 时元信息区宽 292，仍可同时显示赞和回复。
      expect(layout.statsIcons, hasLength(2));
    }

    final dividers = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.foregroundPainter is TopicDividerPainter,
    );
    Finder dividerOf(int id) =>
        find.descendant(of: row(id), matching: dividers);

    checkLayout();
    expect(dividerOf(41), findsNothing);
    topics.publish([...items, topic(42, title: '追加话题')]);
    await tester.pumpAndSettle();
    expect(dividerOf(41), findsNothing);
    expect(dividerOf(42), findsNothing);
    checkLayout();
  });

  testWidgets('窄桌面窗口同样使用独立卡片和标题留白', (tester) async {
    await mount(tester, size: const Size(380, 812));
    final card = tester.widget<PaintedTopicCard>(
      find.descendant(of: row(40), matching: find.byType(PaintedTopicCard)),
    );
    expect(card.layout.appearance.continuous, isFalse);
    expect(card.layout.appearance.gap, 6);
    expect(card.layout.titleOffset.dx, 12);
  });

  testWidgets('置顶折叠分组保持在新增普通话题前，已读后自动收起', (tester) async {
    await mount(tester);
    topics.publish([
      topic(41),
      topic(40, pinned: true, unseen: true),
      topic(42),
    ]);
    await tester.pumpAndSettle();
    expect(
      list(tester).itemKeys.indexOf('topic-40'),
      lessThan(list(tester).itemKeys.indexOf('topic-41')),
    );
    expect(row(40), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    topics.publish([
      topic(43),
      topic(41),
      topic(40, pinned: true, unseen: true),
      topic(42),
    ]);
    await tester.pumpAndSettle();
    expect(
      list(tester).itemKeys,
      isNot(contains('topic-40')),
      reason: '普通新话题不应重置手动折叠',
    );
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    expect(
      list(tester).itemKeys.indexOf('topic-40'),
      lessThan(list(tester).itemKeys.indexOf('topic-43')),
    );
    topics.publish([topic(40, pinned: true), topic(43), topic(41), topic(42)]);
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    expect(find.byKey(const ValueKey('pinned-topics-toggle')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏已读置顶默认折叠，可手动查看，再有未读自动展开', (tester) async {
    await mount(tester, size: const Size(375, 812));
    topics.publish([topic(40, pinned: true), topic(41)]);
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    expect(row(40), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    topics.publish([topic(41), topic(40, pinned: true, unseen: true)]);
    await tester.pumpAndSettle();
    expect(row(40), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('读过置顶主帖即自动折叠，未读回复不会重新展开', (tester) async {
    await mount(tester);
    final pin = topic(40, title: '置顶话题', pinned: true, unseen: true);
    topics.publish([pin, topic(41)]);
    await tester.pumpAndSettle();
    expect(row(40), findsOneWidget);
    topics.publish([
      pin.copyWith(
        unseen: false,
        unread: 9,
        lastReadPostNumber: 1,
        highestPostNumber: 10,
      ),
      topic(41),
    ]);
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    topics.publish([
      pin.copyWith(
        unseen: false,
        unread: 10,
        lastReadPostNumber: 1,
        highestPostNumber: 11,
      ),
      topic(41),
    ]);
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('分组折叠判定不影响卡片原有的未读回复数和标题样式', (tester) async {
    await mount(tester);
    topics.publish([
      topic(
        40,
        title: '已读置顶',
        pinned: true,
      ).copyWith(unread: 2, lastReadPostNumber: 3, highestPostNumber: 10),
      topic(41),
    ]);
    await tester.pumpAndSettle();
    expect(list(tester).itemKeys, isNot(contains('topic-40')));
    await tester.tap(find.byKey(const ValueKey('pinned-topics-toggle')));
    await tester.pumpAndSettle();
    expect(row(40), findsOneWidget);
    final title = tester.widget<Text>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.textSpan?.toPlainText().contains('已读置顶') == true,
      ),
    );
    expect(title.textSpan!.style!.fontWeight, FontWeight.w500);
    expect(
      find.descendant(of: row(40), matching: find.text('2')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('展开的置顶标题与条目连续衔接，末行与普通话题保持间距', (tester) async {
    await mount(tester, size: const Size(375, 812));
    topics.publish([
      topic(40, title: '置顶一', pinned: true, unseen: true),
      topic(41, title: '置顶二', pinned: true),
      topic(42, title: '普通话题'),
    ]);
    await tester.pumpAndSettle();
    final header = find.byType(PinnedTopicsHeader);
    expect(
      tester.getRect(header).bottom,
      closeTo(tester.getRect(row(40)).top, 0.1),
    );
    expect(
      tester.getRect(row(40)).bottom,
      closeTo(tester.getRect(row(41)).top, 0.1),
    );
    final cards = tester
        .widgetList<CompactTopicCard>(find.byType(CompactTopicCard))
        .toList();
    // 标题行是分组第 0 项，置顶话题依次接在后面
    expect(cards.map((card) => card.group), [
      (index: 1, count: 3),
      (index: 2, count: 3),
    ]);
    // 再新增一条置顶时，旧末行缓存必须切换为中间行。
    topics.publish([
      topic(40, title: '置顶一', pinned: true, unseen: true),
      topic(41, title: '置顶二', pinned: true),
      topic(43, title: '置顶三', pinned: true),
      topic(42, title: '普通话题'),
    ]);
    await tester.pumpAndSettle();
    final second = tester.widget<CompactTopicCard>(
      find.descendant(of: row(41), matching: find.byType(CompactTopicCard)),
    );
    expect(second.group, (index: 2, count: 4));
    expect(tester.takeException(), isNull);
  });
}
