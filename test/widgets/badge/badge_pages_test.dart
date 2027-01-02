import 'dart:async';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/badge.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/badge_page.dart';
import 'package:fluxdo/pages/my_badges_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:fluxdo/widgets/badge/badge_medallion.dart';
import 'package:fluxdo/widgets/badge/my_badges_skeleton.dart';
import 'package:fluxdo/widgets/badge/my_badges_view.dart';
import 'package:fluxdo/widgets/common/error_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';

const _window = ValueKey('badge-window');

class _Viewer extends CurrentUserNotifier {
  @override
  User build() => User(id: 11, username: 'viewer', trustLevel: 2);
}

UserBadge _earned(int id, {int count = 1, String? name}) => UserBadge(
  id: id + 100,
  badgeId: id,
  userId: 11,
  count: count,
  grantedAt: DateTime.utc(2024, 4, 12),
  topicId: 42,
  postNumber: 3,
  topicTitle: '入门指南',
  badge: Badge.fromJson({
    'id': id,
    'name': name ?? '徽章$id',
    'badge_type_id': id <= 3 ? BadgeType.gold.id : BadgeType.bronze.id,
    'description': '<p>收到 <strong>50</strong> 个赞</p>',
    'grant_count': 65,
  }),
);

class _Service implements DiscourseService {
  List<UserBadge> entries = [
    _earned(1, count: 3),
    for (int i = 2; i <= 6; i++) _earned(i),
  ];
  int loads = 0;
  List<UserBadge>? records;
  Completer<void>? pending;
  final requests = <(int, String?)>[];

  BadgeDetailResponse _response(List<UserBadge> items) => BadgeDetailResponse(
    badge: _earned(1).badge!,
    userBadges: items,
    grantedBies: [
      BadgeUser(id: 11, username: 'viewer', avatarTemplate: '', trustLevel: 2),
    ],
    totalCount: items.length,
  );

  @override
  Future<BadgeDetailResponse> getUserBadges({required String username}) async {
    loads++;
    await pending?.future;
    return _response(entries);
  }

  @override
  Future<Badge> getBadge({required int badgeId}) async =>
      _earned(badgeId).badge!;

  @override
  Future<BadgeDetailResponse> getBadgeUsers({
    required int badgeId,
    String? username,
  }) async {
    requests.add((badgeId, username));
    return _response(records ?? [_earned(badgeId)]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _open(
  WidgetTester tester,
  _Service service, {
  double width = 390,
  double scale = 1,
  bool blur = true,
  bool desktop = false,
  Widget home = const MyBadgesPage(),
  Brightness brightness = Brightness.light,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_Viewer.new),
        discourseServiceProvider.overrideWithValue(service),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(brightness: brightness),
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: AppThemeBridge(
              child: BlurSettingsScope(
                settings: BlurSettings(enabled: blur),
                child: RepaintBoundary(key: _window, child: child!),
              ),
            ),
          ),
          home: home,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _switch(WidgetTester tester, AppIconSpec icon) async {
  await tester.tap(findAppIconButton(icon));
  await tester.pumpAndSettle();
}

void _expectBar(WidgetTester tester, {required bool blurred}) {
  final bar = find.byType(FluxPageBar);
  final filter = find.descendant(
    of: bar,
    matching: find.byType(BackdropFilter),
  );
  expect(filter, blurred ? findsOneWidget : findsNothing);
  if (blurred) {
    expect(
      tester.getRect(filter).bottom,
      greaterThan(tester.getRect(bar).bottom),
    );
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('三列徽章墙按种类计数，切换列表展示条件和日期，重进记住选择', (tester) async {
    final service = _Service();
    await _open(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('6'), findsOneWidget);
    expect(find.text('×3'), findsOneWidget);
    expect(find.text(S.current.badge_silverBadge), findsNothing);
    expect(find.byType(BadgeMedallion), findsNWidgets(6));
    final top = tester.getTopLeft(find.text('徽章1')).dy;
    expect(tester.getTopLeft(find.text('徽章3')).dy, top);
    expect(tester.getTopLeft(find.text('徽章4')).dy, greaterThan(top));

    await _switch(tester, AppIcons.detailedList);
    expect(find.textContaining('收到 50 个赞', findRichText: true), findsWidgets);
    expect(
      find.text(TimeUtils.formatSmartDate(service.entries.first.grantedAt)),
      findsWidgets,
    );
    expect(find.text('×3'), findsOneWidget);
    expect(service.loads, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, service);
    await tester.pumpAndSettle();
    expect(findAppIconButton(AppIcons.grid), findsOneWidget);
    await _switch(tester, AppIcons.grid);
    expect(find.textContaining('收到 50 个赞', findRichText: true), findsNothing);
    expect(service.loads, 2);
  });

  testWidgets('两个视图都进入当前用户的徽章详情，返回保留布局', (tester) async {
    final service = _Service();
    await _open(tester, service);
    await tester.pumpAndSettle();
    for (final icon in [AppIcons.detailedList, AppIcons.grid]) {
      await tester.tap(find.text('徽章1'));
      await tester.pumpAndSettle();
      expect(find.byType(BadgePage), findsOneWidget);
      expect(service.requests.last, (1, 'viewer'));
      expect(find.text(S.current.badge_grantedCount(65)), findsOneWidget);
      expect(find.text('viewer'), findsOneWidget);
      expect(find.text('入门指南'), findsOneWidget);
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(findAppIconButton(icon), findsOneWidget);
      await _switch(tester, icon);
    }
    expect(service.requests, hasLength(2));
    expect(service.loads, 1);
  });

  testWidgets('授予名单只在相邻记录间画线，从头像右侧文字列开始', (tester) async {
    final service = _Service()..records = [_earned(1), _earned(2)];
    await _open(tester, service, home: const BadgePage(badgeId: 1));
    await tester.pumpAndSettle();
    final line = find.descendant(
      of: find.byType(SliverList),
      matching: find.byType(FluxDivider),
    );
    expect(line, findsOneWidget);
    final divider = tester.widget<FluxDivider>(line);
    final start = tester.getTopLeft(find.text('viewer').first).dx;
    expect(divider.indent, start - tester.getTopLeft(line).dx);
    expect(divider.color, isNull);
    expect(tester.getSize(line).height, 1);
  });

  testWidgets('窄栏详情的徽章光晕在顶栏和两侧前淡出', (tester) async {
    await _open(tester, _Service(), width: 294, brightness: Brightness.dark);
    await tester.pumpAndSettle();
    await tester.tap(find.text('徽章1'));
    await tester.pumpAndSettle();

    final viewport = tester.getRect(find.byType(CustomScrollView)).deflate(1);
    final medal = tester.getCenter(find.byType(BadgeMedallion));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_window),
    );
    final image = boundary.toImageSync();
    addTearDown(image.dispose);
    final bytes = await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    int pixel(double x, double y) =>
        bytes!.getUint32((y.floor() * image.width + x.floor()) * 4);

    final headerTop = tester.getRect(find.byType(FluxPageBar)).bottom + 1;
    final background = pixel(viewport.left, headerTop);
    expect(pixel(medal.dx, headerTop), background);
    expect(pixel(viewport.left, medal.dy), background);
    expect(pixel(viewport.right, medal.dy), background);
    // 月桂枝外侧仍有柔光，避免直接移除渐变也能通过检查。
    expect(pixel(medal.dx - 90, medal.dy), isNot(background));
  });

  for (final blur in [true, false]) {
    testWidgets('徽章页和详情按顶栏实测高度避让，滚动响应模糊设置 $blur', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.resetPadding);
      await _open(tester, _Service(), blur: blur);
      tester.view.physicalSize = const Size(390, 320);
      await tester.pumpAndSettle();

      Future<void> checkScroll() async {
        final bar = tester.getRect(find.byType(FluxPageBar));
        final view = tester.getRect(find.byType(CustomScrollView));
        final refresh = tester.widget<FluxRefreshIndicator>(
          find.byType(FluxRefreshIndicator),
        );
        expect(view.top, blur ? bar.top : bar.bottom);
        expect(view.top + refresh.edgeOffset, bar.bottom);
        expect(
          tester.getTopLeft(find.byType(BadgeMedallion).first).dy,
          greaterThan(bar.bottom),
        );
        _expectBar(tester, blurred: false);
        final scroll = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(scroll.maxScrollExtent, greaterThan(0));
        scroll.jumpTo(60);
        await tester.pumpAndSettle();
        _expectBar(tester, blurred: blur);
        scroll.jumpTo(0);
        await tester.pumpAndSettle();
        _expectBar(tester, blurred: false);
      }

      await checkScroll();
      await tester.tap(find.byType(BadgeMedallion).first);
      await tester.pumpAndSettle();
      expect(find.byType(BadgePage), findsOneWidget);
      await checkScroll();
    });
  }

  testWidgets('切换视图分别恢复滚动位置和顶栏模糊，窗口变宽重新排版且不重发请求', (tester) async {
    final service = _Service()
      ..entries = List.generate(48, (index) => _earned(index + 1));
    await _open(tester, service);
    await tester.pumpAndSettle();
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(MyBadgesView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    position().jumpTo(360);
    await tester.pumpAndSettle();
    _expectBar(tester, blurred: true);
    await _switch(tester, AppIcons.detailedList);
    expect(position().pixels, 0);
    _expectBar(tester, blurred: false);
    position().jumpTo(180);
    await tester.pumpAndSettle();
    _expectBar(tester, blurred: true);
    await _switch(tester, AppIcons.grid);
    expect(position().pixels, 360);
    position().jumpTo(0);
    tester.view.physicalSize = const Size(900, 844);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('徽章4')).dy,
      tester.getTopLeft(find.text('徽章9')).dy,
    );
    await _switch(tester, AppIcons.detailedList);
    expect(position().pixels, 180);
    _expectBar(tester, blurred: true);
    expect(service.loads, 1);
  });

  testWidgets('窄屏、深色和两倍字号下，长名称和高次数不会压住图案', (tester) async {
    const title = '长名称的社区贡献纪念徽章';
    final service = _Service()
      ..entries = [_earned(1, name: title, count: 1024)];
    await _open(
      tester,
      service,
      width: 320,
      scale: 2,
      brightness: Brightness.dark,
    );
    await tester.pumpAndSettle();
    expect(find.text('$title ×1024'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _switch(tester, AppIcons.detailedList);
    expect(find.text(title), findsOneWidget);
    expect(find.text('×1024'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新期间可以切换布局，请求完成后就地更新明细', (tester) async {
    final service = _Service();
    await _open(tester, service);
    await tester.pumpAndSettle();
    final pending = Completer<void>();
    service.pending = pending;
    final refreshing = tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MyBadgesSkeleton), findsNothing);
    await _switch(tester, AppIcons.detailedList);
    expect(find.text('徽章1'), findsOneWidget);
    expect(service.loads, 2);

    service.entries = [_earned(9, name: '新徽章')];
    pending.complete();
    await refreshing;
    await tester.pumpAndSettle();
    expect(findAppIconButton(AppIcons.grid), findsOneWidget);
    expect(find.text('徽章1'), findsNothing);
    expect(find.text('新徽章'), findsOneWidget);
    expect(service.loads, 2);
  });

  testWidgets('首次加载展示骨架，失败可重试，空结果不显示切换按钮', (tester) async {
    final pending = Completer<void>();
    final service = _Service()..pending = pending;
    await _open(tester, service);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MyBadgesSkeleton), findsOneWidget);
    pending.completeError(StateError('暂时无法获取徽章'));
    await tester.pumpAndSettle();
    expect(find.byType(ErrorView), findsOneWidget);
    service
      ..pending = null
      ..entries = [];
    tester.widget<ErrorView>(find.byType(ErrorView)).onRetry!();
    await tester.pumpAndSettle();
    expect(find.text(S.current.myBadges_empty), findsOneWidget);
    expect(findAppIconButton(AppIcons.detailedList), findsNothing);
    expect(service.loads, 2);
  });
}
