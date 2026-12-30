import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/notification.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/notification_list_provider.dart';
import 'package:fluxdo/providers/recent_notifications_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/desktop_refresh_indicator.dart';
import 'package:fluxdo/widgets/notification/notification_card.dart';
import 'package:fluxdo/widgets/notification/notification_item.dart';
import 'package:fluxdo/widgets/notification/notification_quick_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CountingRecentNotifications extends RecentNotificationsNotifier {
  _CountingRecentNotifications(this.onBuild);

  final Future<List<DiscourseNotification>> Function() onBuild;

  @override
  Future<List<DiscourseNotification>> build() => onBuild();
}

class _DelayedMarkRead extends Fake implements DiscourseService {
  final pending = Completer<void>();
  int calls = 0;

  @override
  Future<void> markAllNotificationsRead() {
    calls++;
    return pending.future;
  }
}

class _History extends NotificationListNotifier {
  _History(super.filter, this.items);

  final List<DiscourseNotification> items;

  @override
  Future<List<DiscourseNotification>> build() async {
    resetPagingState(hasMore: false);
    return items;
  }
}

Future<BuildContext> _pumpPanel(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  VoidCallback? onTap,
  List<DiscourseNotification> items = const [],
  List<DiscourseNotification> history = const [],
  DiscourseService? service,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (service != null) ...[
          discourseServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWithBuild((_, _) async => null),
        ],
        recentNotificationsProvider.overrideWith(
          () => _CountingRecentNotifications(() async => items),
        ),
        categoryMapProvider.overrideWithValue(const AsyncData({})),
        for (final filter in NotificationReadFilter.values)
          notificationListProvider(filter).overrideWith(
            () => _History(
              filter,
              filter == NotificationReadFilter.all ? history : const [],
            ),
          ),
        systemUserAvatarTemplateProvider.overrideWith((ref) async => null),
        siteNotificationTypesProvider.overrideWith((ref) async => const {}),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: FluxScaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: FluxButton(
                    onPressed: onTap ?? () {},
                    child: const Text('通知入口'),
                  ),
                ),
                const SidebarNotificationPanel(),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  return tester.element(find.text('通知入口'));
}

List<DiscourseNotification> _notifications() => [
  for (var i = 0; i < 30; i++)
    DiscourseNotification(
      id: i + 1,
      userId: 1,
      notificationType: NotificationType.replied,
      read: i >= 4,
      highPriority: false,
      createdAt: DateTime.utc(2026, 11, 18),
      data: NotificationData(displayUsername: 'user$i', topicTitle: '主题 $i'),
    ),
];

void main() {
  testWidgets('双勾提交时原位显示进度并禁用，完成后同步未读状态', (tester) async {
    final service = _DelayedMarkRead();
    final host = await _pumpPanel(
      tester,
      items: _notifications(),
      service: service,
    );
    final l10n = host.l10n;
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    final action = find.byTooltip(l10n.notification_markAllRead);
    final before = tester.getCenter(action);
    await tester.tap(action);
    await tester.pump();
    final busy = find.byTooltip(l10n.notification_markingRead);
    expect(tester.getCenter(busy), before);
    expect(
      find.descendant(of: busy, matching: find.byType(FluxSpinner)),
      findsOneWidget,
    );
    await tester.tap(busy);
    expect(service.calls, 1);
    service.pending.complete();
    await tester.pumpAndSettle();
    expect(action, findsOneWidget);
    final button = find.ancestor(
      of: action,
      matching: find.byType(FluxIconButton),
    );
    expect(tester.widget<FluxIconButton>(button).onPressed, isNull);
    NotificationQuickPanel.dismiss();
    await tester.pumpAndSettle();
  });

  testWidgets('通知历史首行和刷新避让整条顶栏，滚动时模糊，宽屏保留固定侧栏', (tester) async {
    final host = await _pumpPanel(tester, history: _notifications());
    tester.view.padding = const FakeViewPadding(top: 32);
    tester.view.viewPadding = tester.view.padding;
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(host.l10n.notification_viewAll));
    await tester.pumpAndSettle();

    final bar = find.byType(FluxPageBar);
    final blur = find.descendant(
      of: bar,
      matching: find.byType(BackdropFilter),
    );
    final card = find.byType(NotificationCard).first;
    final list = find.ancestor(of: card, matching: find.byType(ListView));
    final refresh = find.ancestor(
      of: card,
      matching: find.byType(DesktopRefreshIndicator),
    );
    final edge = tester.getBottomLeft(bar).dy;
    expect(edge, tester.getBottomLeft(find.byType(FluxTabBar)).dy);
    expect(tester.getTopLeft(list).dy, 0);
    expect(
      (tester.widget<ListView>(list).padding! as EdgeInsets).top,
      edge + 12,
    );
    expect(tester.widget<DesktopRefreshIndicator>(refresh).edgeOffset, edge);
    expect(blur, findsNothing);
    final scroll = Scrollable.of(tester.element(card)).position;
    scroll.jumpTo(220);
    await tester.pumpAndSettle();
    expect(blur, findsOneWidget);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);

    tester.view.physicalSize = const Size(1100, 844);
    await tester.pumpAndSettle();
    expect(find.byType(FluxTabBar), findsNothing);
    expect(tester.getTopLeft(list).dy, tester.getBottomLeft(bar).dy);
    expect((tester.widget<ListView>(list).padding! as EdgeInsets).top, 12);
    expect(tester.widget<DesktopRefreshIndicator>(refresh).edgeOffset, 0);
  });

  testWidgets('手机通知列表滚入标题和分段器下方，渐变模糊随当前分类和回顶更新', (tester) async {
    final host = await _pumpPanel(tester, items: _notifications());
    final l10n = host.l10n;
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();

    final sheet = find.byType(FluxSheetScaffold);
    final header = find.byType(FluxSheetHeader);
    final tabs = find.byType(FluxTabBar);
    final filter = find.descendant(
      of: sheet,
      matching: find.byType(BackdropFilter),
    );
    final first = find.byType(NotificationItem).first;
    final titleRect = tester.getRect(header);
    final tabsRect = tester.getRect(tabs);
    final initial = tester.getRect(first);
    expect(initial.top, greaterThanOrEqualTo(tabsRect.bottom));
    expect(filter, findsNothing);

    ScrollPosition position() => Scrollable.of(tester.element(first)).position;
    final offset = initial.center.dy - titleRect.center.dy;
    position().jumpTo(offset);
    await tester.pumpAndSettle();
    expect(tester.getRect(header), titleRect);
    expect(tester.getRect(tabs), tabsRect);
    expect(tester.getCenter(first).dy, closeTo(titleRect.center.dy, .01));
    expect(filter, findsOneWidget);
    expect(tester.getRect(filter).top, closeTo(titleRect.top, .01));
    expect(tester.getRect(filter).bottom, greaterThan(tabsRect.bottom));

    // 回复分类为空，不能沿用后台「全部」列表的滚动状态。
    await tester.tap(find.text(l10n.notification_tabReplies));
    await tester.pumpAndSettle();
    expect(
      find.byTooltip(
        l10n.notification_markCategoryRead(l10n.notification_tabReplies),
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.notification_empty), findsOneWidget);
    expect(filter, findsNothing);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(offset, .01));
    expect(filter, findsOneWidget);

    // 跨过中间分类会直接跳页，不能把原分类的滚动状态记到目标页。
    await tester.tap(find.text(l10n.notification_typePrivateMessage));
    await tester.pumpAndSettle();
    expect(find.text(l10n.notification_empty), findsOneWidget);
    expect(filter, findsNothing);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(offset, .01));
    expect(filter, findsOneWidget);

    position().jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.getRect(first), initial);
    expect(filter, findsNothing);
    NotificationQuickPanel.dismiss();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('滚动通知历史后在当前分类筛选到空列表，整条顶栏回到实色', (tester) async {
    final host = await _pumpPanel(tester, history: _notifications());
    final l10n = host.l10n;
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(l10n.notification_viewAll));
    await tester.pumpAndSettle();
    final filter = find.descendant(
      of: find.byType(FluxPageBar),
      matching: find.byType(BackdropFilter),
    );
    final first = find.byType(NotificationCard).first;
    Scrollable.of(tester.element(first)).position.jumpTo(210);
    await tester.pumpAndSettle();
    expect(filter, findsOneWidget);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.notification_filterUnread));
    await tester.pumpAndSettle();
    expect(find.text(l10n.notification_emptyUnread), findsOneWidget);
    expect(filter, findsNothing);
  });

  testWidgets('快捷面板进入通知历史，已读筛选跟随分段切换和宽窄布局', (tester) async {
    final host = await _pumpPanel(tester);
    final l10n = host.l10n;
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    FluxTabBar bar() => tester.widget<FluxTabBar>(find.byType(FluxTabBar));
    expect(bar().tabs, hasLength(6));
    await tester.tap(find.byTooltip(l10n.notification_viewAll));
    await tester.pumpAndSettle();
    expect(bar().tabs, hasLength(8));
    expect(find.byType(FluxSheetScaffold), findsNothing);
    await tester.tap(find.text(l10n.notification_tabReplies));
    await tester.pumpAndSettle();
    expect(bar().controller!.index, 1);
    expect(find.byTooltip(l10n.notification_markAllRead), findsOneWidget);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    expect(find.text(l10n.notification_filterUnread), findsNothing);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.notification_filterUnread));
    await tester.pumpAndSettle();
    expect(find.text(l10n.notification_emptyUnread), findsOneWidget);
    tester.view.physicalSize = const Size(1100, 844);
    await tester.pumpAndSettle();
    expect(find.byType(FluxTabBar), findsNothing);
    expect(find.text(l10n.notification_emptyUnread), findsOneWidget);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(bar().controller!.index, 0);
    expect(find.text(l10n.notification_filterUnread), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('通知下滑关闭时一并移除遮罩，底页首次点击生效', (tester) async {
    var taps = 0;
    final host = await _pumpPanel(tester, onTap: () => taps++);
    final barriers = find.byType(ModalBarrier, skipOffstage: false);
    final initialCount = barriers.evaluate().length;
    var closed = false;
    NotificationQuickPanel.show(host).then((_) => closed = true);
    await tester.pumpAndSettle();
    final sheet = find.byType(FluxSheetScaffold);
    await tester.flingFrom(
      tester.getTopLeft(sheet) + const Offset(160, 200),
      const Offset(0, 380),
      1400,
    );
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(barriers, findsNWidgets(initialCount));
    expect(sheet, findsNothing);
    expect(Navigator.of(host).canPop(), isFalse);
    await tester.tap(find.text('通知入口'));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('手机通知面板直接展开，切换标签和短下拉都不进入半屏，重复触发关闭', (tester) async {
    final host = await _pumpPanel(tester);
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    final sheet = find.byType(FluxSheetScaffold);
    final full = tester.getRect(sheet);
    expect(full, const Rect.fromLTRB(0, 12, 390, 844));
    expect(find.byType(FluxSheetGrip), findsOneWidget);
    await tester.tap(find.byType(FluxSheetGrip));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), full);
    await tester.tap(find.text(host.l10n.common_notification));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), full);
    final l10n = host.l10n;
    await tester.tap(find.text(l10n.notification_tabReplies));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(host, listen: false);
    expect(
      container.read(notificationPanelTabProvider),
      NotificationPanelTab.replies,
    );
    expect(tester.getRect(sheet), full);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    expect(
      container.read(notificationPanelTabProvider),
      NotificationPanelTab.all,
    );
    await tester.dragFrom(full.center, const Offset(0, 96));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet), full);
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text('通知入口'), findsOneWidget);
  });

  testWidgets('通知列表先滚回顶部，标题下拉后退出整张面板', (tester) async {
    final host = await _pumpPanel(tester, items: _notifications());
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    final sheet = find.byType(FluxSheetScaffold);
    final full = tester.getRect(sheet);
    final item = find.byType(NotificationItem).first;
    final offset = Scrollable.of(tester.element(item)).position;
    await tester.dragFrom(full.center, const Offset(0, -230));
    await tester.pumpAndSettle();
    expect(offset.pixels, greaterThan(110));
    await tester.dragFrom(full.center, const Offset(0, 80));
    await tester.pumpAndSettle();
    expect(offset.pixels, greaterThan(0));
    expect(tester.getRect(sheet), full);
    await tester.fling(
      find.text(host.l10n.common_notification),
      const Offset(0, 410),
      1350,
    );
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(Navigator.of(host).canPop(), isFalse);
  });

  testWidgets('通知侧栏缩窄时沿用当前分类和同一层遮罩，重复触发直接关闭', (tester) async {
    final host = await _pumpPanel(tester, size: const Size(1024, 844));
    addTearDown(() => NotificationQuickPanel.visible.value = false);
    await NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    expect(find.byType(FluxSheetHeader), findsOneWidget);
    expect(find.byType(FluxSheetGrip), findsNothing);
    final tab = find.text(host.l10n.notification_tabReplies);
    await tester.tap(tab);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(host, listen: false);
    expect(
      container.read(notificationPanelTabProvider),
      NotificationPanelTab.replies,
    );
    expect(
      tester.getRect(find.byType(FluxSheetScaffold)),
      const Rect.fromLTRB(0, 12, 390, 844),
    );
    expect(find.byType(FluxSheetGrip), findsOneWidget);
    expect(find.byType(FluxBottomSheet), findsNothing);
    NotificationQuickPanel.show(host);
    await tester.pumpAndSettle();
    expect(find.byType(FluxSheetHeader), findsNothing);
    expect(find.byType(FluxBottomSheet), findsNothing);
    expect(NotificationQuickPanel.isVisible, isFalse);
    expect(find.text('通知入口').hitTestable(), findsOneWidget);
  });

  testWidgets('首次打开通知面板只触发一次 GET /notifications，二次打开正常刷新', (tester) async {
    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    final prefs = await SharedPreferences.getInstance();
    addTearDown(() => NotificationQuickPanel.visible.value = false);

    var buildCount = 0;
    Completer<List<DiscourseNotification>>? gate =
        Completer<List<DiscourseNotification>>();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recentNotificationsProvider.overrideWith(
            () => _CountingRecentNotifications(() {
              buildCount++;
              final currentGate = gate;
              if (currentGate != null && !currentGate.isCompleted) {
                return currentGate.future;
              }
              return Future.value(const []);
            }),
          ),
          systemUserAvatarTemplateProvider.overrideWith((ref) async => null),
          siteNotificationTypesProvider.overrideWith((ref) async => const {}),
        ],
        child: TranslationProvider(
          child: const AppWindow(
            home: FluxScaffold(
              body: Stack(children: [SidebarNotificationPanel()]),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(buildCount, 0);

    // 首次打开面板：首帧 ref.watch 触发加载，microtask 不得重复 invalidate 造成双发。
    NotificationQuickPanel.visible.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(buildCount, 1);

    gate.complete(const []);
    gate = null;
    await tester.pumpAndSettle();
    expect(buildCount, 1);

    // 关闭后再次打开（同一会话已有缓存）：应正常触发一次刷新。
    NotificationQuickPanel.visible.value = false;
    await tester.pumpAndSettle();
    expect(buildCount, 1);

    NotificationQuickPanel.visible.value = true;
    await tester.pumpAndSettle();
    expect(buildCount, 2);

    NotificationQuickPanel.visible.value = false;
    await tester.pumpAndSettle();
  });
}
