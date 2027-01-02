import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/chat/chat_list_page.dart';
import 'package:fluxdo/pages/private_messages_page.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_bottom_bar.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_filter_controls.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/message_bus/pm_tracking_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:fluxdo/widgets/layout/adaptive_scaffold.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _phone = Size(390, 844);

Future<void> _pumpPage(
  WidgetTester tester, {
  required Widget page,
  List<Topic> inbox = const [],
  bool embedded = true,
  bool hideBottomNavigation = false,
  bool floating = true,
  ValueChanged<int>? onDestinationSelected,
  FluxNavigationLabelMode labelMode = FluxNavigationLabelMode.always,
  double safeBottom = 24,
  double textScale = 1,
  int destinationCount = 3,
  Size size = _phone,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'pref_bottom_nav_floating': floating,
    'pref_bottom_nav_label_mode': labelMode.name,
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        categoriesProvider.overrideWith((_) async => []),
        chatChannelsProvider.overrideWithBuild(
          (_, _) async => const ChatChannelsState(),
        ),
        pmInboxProvider.overrideWithBuild((_, _) async => inbox),
        pmSentProvider.overrideWithBuild((_, _) async => []),
        pmArchiveProvider.overrideWithBuild((_, _) async => []),
        pmTrackingProvider.overrideWithBuild((_, _) => const PmIncomingState()),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: EdgeInsets.only(bottom: safeBottom),
              viewPadding: EdgeInsets.only(bottom: safeBottom),
              textScaler: TextScaler.linear(textScale),
            ),
            child: embedded
                ? AdaptiveScaffold(
                    selectedIndex: 1,
                    hideBottomNavigation: hideBottomNavigation,
                    onDestinationSelected: onDestinationSelected ?? (_) {},
                    destinations: [
                      for (var i = 0; i < destinationCount; i++)
                        AdaptiveDestination(
                          id: 'entry$i',
                          icon: const Icon(Symbols.home),
                          selectedIcon: const Icon(Symbols.home),
                          label: '入口$i',
                        ),
                    ],
                    body: page,
                  )
                : page,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (page is ChatListPage &&
      find.byType(FluxFloatingButton).evaluate().isEmpty) {
    await tester.tap(find.byType(FluxTab).last);
    await tester.pumpAndSettle();
  }
}

// 实际胶囊不含底部安全区和外边距。
Rect _pill(WidgetTester tester) => tester.getRect(
  find
      .descendant(
        of: find.byType(AdaptiveBottomNavigation),
        matching: find.byType(ClipRSuperellipse),
      )
      .first,
);

void _expectClearance(WidgetTester tester) {
  final fab = find.byType(FluxFloatingButton);
  expect(fab, findsOneWidget);
  final button = tester.getRect(fab);
  final face = tester.widget<FluxSurface>(
    find.descendant(of: fab, matching: find.byType(FluxSurface)).first,
  );
  expect(face.shape, isA<FluxEdgeBorder>());
  expect(face.color, FluxTheme.of(tester.element(fab)).colors.accent);
  final bar = find.byType(AdaptiveBottomNavigation);
  expect(
    tester.getTopLeft(bar).dy - button.bottom,
    closeTo(FluxSpacing.medium, 0.01),
    reason: 'FAB 应在底栏上方保留标准间距',
  );
  // 用实际入口的边界检查居中，避免把通栏宽的外层占位当成可见底栏。
  final items = find.descendant(of: bar, matching: find.byType(FluxPressable));
  final left = tester.getTopLeft(items.first).dx;
  final right = tester.getTopRight(items.last).dx;
  final screen = tester.view.physicalSize.width / tester.view.devicePixelRatio;
  expect((left + right) / 2, closeTo(screen / 2, 0.01));
  expect(fab.hitTestable(), findsOneWidget);
  expect(tester.takeException(), isNull);
}

void main() {
  setUp(() => PlatformUtils.debugDesktopOverride = false);
  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  double opacity(WidgetTester tester) => tester
      .widget<Opacity>(find.byKey(const ValueKey('fab-appearance-opacity')))
      .opacity;

  double scale(WidgetTester tester) => tester
      .widget<Transform>(find.byKey(const ValueKey('fab-appearance-scale')))
      .transform
      .storage[0];

  testWidgets('横屏话题切回竖屏后回复栏只留系统安全区，返回列表恢复导航间距', (tester) async {
    final index = ValueNotifier(0);
    addTearDown(index.dispose);
    final detail = FluxScaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: TopicBottomBar(
          streamIndexListenable: index,
          totalCount: 1,
          replyEntryState: TopicReplyEntryState.reply,
          onReplyEntryTap: () {},
          onOpenTimeline: () {},
          bookmarked: false,
          onBookmark: () {},
          onGestureAction: (_) {},
          onScrubCommit: (_) {},
          filter: const TopicFilterControls(),
        ),
      ),
    );
    await _pumpPage(tester, page: detail, size: const Size(960, 390));
    expect(find.byType(AdaptiveNavigationRail), findsOneWidget);

    const safeBottom = 24.0;
    await _pumpPage(
      tester,
      page: detail,
      size: const Size(390, 960),
      safeBottom: safeBottom,
      hideBottomNavigation: true,
    );
    expect(
      tester.getSize(find.byType(TopicBottomBar)).height,
      TopicBottomBarMetrics.progressLineHeight +
          TopicBottomBarMetrics.contentHeight +
          safeBottom,
    );

    await _pumpPage(
      tester,
      page: const PrivateMessagesPage(),
      size: const Size(390, 960),
    );
    _expectClearance(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final desktop in [false, true]) {
    testWidgets('私信连续排列保留发件人和主题的顺序及底部空间，桌面=$desktop', (tester) async {
      PlatformUtils.debugDesktopOverride = desktop;
      await _pumpPage(
        tester,
        page: const PrivateMessagesPage(),
        embedded: !desktop,
        size: desktop ? const Size(1440, 900) : _phone,
        inbox: [
          for (var id = 1; id <= 2; id++)
            Topic(
              id: id,
              title: '私信 $id',
              slug: 'message-$id',
              categoryId: '1',
              postsCount: 2,
              replyCount: 1,
              likeCount: 1,
              views: 5,
            ),
        ],
      );
      final rows = find.byType(PaintedTopicCard);
      expect(rows, findsNWidgets(2));
      final first = tester.widget<PaintedTopicCard>(rows.first).layout;
      expect(first.appearance.continuous, isTrue);
      expect(first.titleOffset.dy, greaterThan(first.authorOffset.dy));
      expect(first.statsIcons, isEmpty);
      final line = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.foregroundPainter is TopicDividerPainter,
      );
      expect(find.ancestor(of: rows.first, matching: line), findsNothing);
      expect(find.ancestor(of: rows.last, matching: line), findsOneWidget);
      final list = find.ancestor(
        of: rows.first,
        matching: find.byType(ListView),
      );
      final padding = tester
          .widget<ListView>(list)
          .padding!
          .resolve(TextDirection.ltr);
      expect(
        padding.bottom,
        desktop ? greaterThanOrEqualTo(12) : greaterThan(36),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final entry in [
    (name: '聊天', page: const ChatListPage()),
    (name: '私信', page: const PrivateMessagesPage()),
  ]) {
    for (final floating in [false, true]) {
      for (final mode in FluxNavigationLabelMode.values) {
        final count = switch (mode) {
          FluxNavigationLabelMode.always => 5,
          FluxNavigationLabelMode.selected => 2,
          FluxNavigationLabelMode.never => 3,
        };
        testWidgets(
          '${entry.name}按钮位于居中的 $count 项底栏上方 floating=$floating labels=$mode',
          (tester) async {
            await _pumpPage(
              tester,
              page: entry.page,
              floating: floating,
              labelMode: mode,
              safeBottom: mode == FluxNavigationLabelMode.never ? 0 : 34,
              textScale: mode == FluxNavigationLabelMode.never ? 1 : 2,
              destinationCount: count,
            );
            _expectClearance(tester);
            for (var i = 0; i < count; i++) {
              expect(find.bySemanticsLabel('入口$i'), findsOneWidget);
            }
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }

    testWidgets('${entry.name}独立打开时只避让系统安全区', (tester) async {
      await _pumpPage(tester, page: entry.page, embedded: false);
      expect(find.byType(AdaptiveBottomNavigation), findsNothing);
      expect(
        tester.getBottomRight(find.byType(FluxFloatingButton)).dy,
        closeTo(_phone.height - 24 - FluxSpacing.medium, 0.01),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${entry.name}底栏与侧栏切换时重新计算 FAB 间距', (tester) async {
      await _pumpPage(tester, page: entry.page);
      _expectClearance(tester);

      const wide = Size(1200, 844);
      await _pumpPage(tester, page: entry.page, size: wide);
      expect(find.byType(AdaptiveBottomNavigation), findsNothing);
      expect(find.byType(AdaptiveNavigationRail), findsOneWidget);
      expect(
        tester.getBottomRight(find.byType(FluxFloatingButton)).dy,
        closeTo(wide.height - 24 - FluxSpacing.medium, 0.01),
      );

      await _pumpPage(tester, page: entry.page);
      _expectClearance(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (width, scale) in [(320.0, 1.0), (320.0, 2.0), (300.0, 1.0)]) {
    testWidgets('五项导航保留最小点击区域 width=$width scale=$scale', (tester) async {
      await _pumpPage(
        tester,
        page: const PrivateMessagesPage(),
        destinationCount: 5,
        textScale: scale,
        size: Size(width, 780),
      );
      _expectClearance(tester);
      final items = find.descendant(
        of: find.byType(AdaptiveBottomNavigation),
        matching: find.byType(FluxPressable),
      );
      expect(items.hitTestable(), findsNWidgets(5));
      for (var i = 0; i < 5; i++) {
        expect(
          tester.getSize(items.at(i)).shortestSide,
          greaterThanOrEqualTo(44),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('投影详情时底栏竖直移出，返回没有 FAB 的页面后位置和宽度不变', (tester) async {
    await _pumpPage(tester, page: const PrivateMessagesPage());
    final before = _pill(tester);
    await _pumpPage(
      tester,
      page: const PrivateMessagesPage(isActive: false),
      hideBottomNavigation: true,
    );
    final hidden = _pill(tester);
    expect(find.byType(FluxFloatingButton), findsNothing);
    expect(hidden.left, before.left);
    expect(hidden.top, greaterThanOrEqualTo(_phone.height));
    await _pumpPage(tester, page: const SizedBox.expand());
    expect(_pill(tester), before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('从私信页切换到聊天频道时，底栏不移动也不闪现新建会话', (tester) async {
    final chatting = ValueNotifier(false);
    addTearDown(chatting.dispose);
    await _pumpPage(
      tester,
      page: ValueListenableBuilder<bool>(
        valueListenable: chatting,
        builder: (_, active, _) => IndexedStack(
          index: active ? 1 : 0,
          children: [
            PrivateMessagesPage(isActive: !active),
            ChatListPage(isActive: active),
          ],
        ),
      ),
    );
    _expectClearance(tester);
    final before = _pill(tester);
    chatting.value = true;
    await tester.pump();
    expect(_pill(tester), before);
    expect(find.byType(FluxFloatingButton), findsNothing);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(FluxFloatingButton), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(FluxFloatingButton), findsNothing);
    expect(_pill(tester), before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('私信从主按钮中心入场，切换方向不重置进度，退场立即停止响应', (tester) async {
    final active = ValueNotifier(false);
    addTearDown(active.dispose);
    await _pumpPage(
      tester,
      page: ValueListenableBuilder<bool>(
        valueListenable: active,
        builder: (_, visible, _) => PrivateMessagesPage(isActive: visible),
      ),
    );
    final button = find.byType(FluxFloatingButton);
    expect(button, findsNothing);
    active.value = true;
    await tester.pump();
    expect(opacity(tester), 0);
    expect(scale(tester), 0.2);
    final center = tester.getCenter(button);
    await tester.pump(const Duration(milliseconds: 50));
    final alpha = opacity(tester);
    expect(alpha, inExclusiveRange(0, 1));
    expect(scale(tester), inExclusiveRange(0.2, 1));
    expect(tester.getCenter(button), center);
    active.value = false;
    await tester.pump();
    expect(opacity(tester), closeTo(alpha, 0.001));
    expect(button.hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(button, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('聊天频道与直接消息切换时只在直接消息显示 FAB', (tester) async {
    await _pumpPage(tester, page: const ChatListPage());
    _expectClearance(tester);
    final directPill = _pill(tester);
    await tester.tap(find.byType(FluxTab).first);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_pill(tester), directPill);
    expect(opacity(tester), inExclusiveRange(0, 1));
    expect(scale(tester), inExclusiveRange(0.2, 1));
    expect(find.byType(FluxFloatingButton).hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(FluxFloatingButton), findsNothing);
    expect(_pill(tester), directPill);
    await tester.tap(find.byType(FluxTab).last);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(tester), inExclusiveRange(0, 1));
    expect(scale(tester), inExclusiveRange(0.2, 1));
    await tester.pumpAndSettle();
    _expectClearance(tester);
    expect(_pill(tester), directPill);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('新建聊天按钮靠近导航一侧能点击，不误触相邻入口', (tester) async {
    final selected = <int>[];
    await _pumpPage(
      tester,
      page: const ChatListPage(),
      destinationCount: 5,
      onDestinationSelected: selected.add,
    );
    _expectClearance(tester);
    await tester.tap(find.text('入口4'));
    await tester.pumpAndSettle();
    expect(selected, [4]);
    expect(find.byType(FluxResizableSheet), findsNothing);
    final button = tester.getRect(find.byType(FluxFloatingButton));
    await tester.tapAt(button.bottomCenter - const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(selected, [4]);
    expect(find.byType(FluxResizableSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
