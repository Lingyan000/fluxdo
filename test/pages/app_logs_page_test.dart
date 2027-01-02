import 'dart:async';
import 'dart:collection';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/app_logs_page.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

Future<void> _openLogs(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.android,
  int count = 70,
  AppLogsPage? page,
}) async {
  tester.view.devicePixelRatio = 1;
  final desktop = platform == TargetPlatform.windows;
  tester.view.physicalSize = desktop
      ? const Size(1080, 700)
      : const Size(390, 760);
  tester.view.padding = FakeViewPadding(top: desktop ? 0 : 32);
  tester.view.viewPadding = tester.view.padding;
  tester.view.display.devicePixelRatio = 1;
  tester.view.display.size = tester.view.physicalSize;
  addTearDown(tester.view.display.reset);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        theme: FluxThemeData.standard(platform: platform),
        home:
            page ??
            AppLogsPage(
              readEntries: ({pluginId}) async => [
                for (var i = 0; i < count; i++)
                  {'message': '日志 $i', 'level': 'info', 'type': 'lifecycle'},
              ],
            ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final bar = find.byType(FluxPageBar);
  final surface = find.descendant(
    of: bar,
    matching: find.byType(FluxBarSurface),
  );
  final blur = find.descendant(of: bar, matching: find.byType(BackdropFilter));

  testWidgets('万条插件日志首次展示只访问可见区域，搜索仍覆盖最旧记录', (tester) async {
    const count = 10000;
    final visited = <int>{};
    final entries = UnmodifiableListView(
      Iterable.generate(count, (index) {
        visited.add(index);
        return {
          'message': '插件记录 $index',
          'type': 'lifecycle',
          'level': 'info',
          'emitter': 'framework',
          'traceId': 'trace-$index',
        };
      }),
    );
    await _openLogs(
      tester,
      page: AppLogsPage(
        pluginId: 'test.plugin',
        readEntries: ({pluginId}) async => entries,
      ),
    );
    expect(find.text(S.current.appLogs_entryCount(count)), findsOneWidget);
    expect(visited, contains(0));
    expect(visited.length, lessThan(100));
    await tester.tap(find.byTooltip(S.current.appLogs_search));
    await tester.pumpAndSettle();
    final field = find.byType(EditableText);
    await tester.enterText(field, 'TRACE-9999');
    await tester.pumpAndSettle();
    expect(find.text('插件记录 9999'), findsOneWidget);
    expect(find.text(S.current.appLogs_entryCount(1)), findsOneWidget);
    await tester.enterText(field, '没有结果');
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(find.text(S.current.appLogs_entryCount(count)), findsOneWidget);
    expect(find.text('插件记录 0'), findsOneWidget);
  });

  testWidgets('预设类型和级别筛选后，时间列与跨天分隔按相邻可见记录计算', (tester) async {
    await _openLogs(
      tester,
      page: AppLogsPage(
        initialType: LogTypeFilter.lifecycle,
        readEntries: ({pluginId}) async => [
          {
            'type': 'lifecycle',
            'level': 'info',
            'message': '新记录',
            'timestamp': '2026-02-03T01:02:03',
          },
          {'type': 'general', 'message': '其他类型'},
          {
            'type': 'lifecycle',
            'level': 'error',
            'message': '旧记录',
            'timestamp': '2026-02-02T23:59:59',
          },
        ],
      ),
    );
    expect(find.text('01:02:03'), findsOneWidget);
    expect(find.text('23:59:59'), findsOneWidget);
    expect(find.text('其他类型'), findsNothing);
    expect(find.text('2-2'), findsOneWidget);
    await tester.tap(find.text(S.current.appLogs_error));
    await tester.pumpAndSettle();
    expect(find.text('2-2'), findsNothing);
    expect(find.text('旧记录'), findsOneWidget);
    expect(find.text('新记录'), findsNothing);
  });

  testWidgets('刷新结果乱序返回时保持最近一次读取的内容', (tester) async {
    final slow = Completer<List<Map<String, dynamic>>>();
    var reads = 0;
    await _openLogs(
      tester,
      page: AppLogsPage(
        readEntries: ({pluginId}) async {
          if (++reads == 2) return slow.future;
          return [
            {'message': '读取 $reads', 'type': 'lifecycle'},
          ];
        },
      ),
    );
    final refresh = tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh;
    final old = refresh();
    await refresh();
    await tester.pumpAndSettle();
    expect(find.text('读取 3'), findsOneWidget);
    slow.complete([]);
    await old;
    await tester.pumpAndSettle();
    expect(find.text('读取 3'), findsOneWidget);
  });

  testWidgets('日志筛选随大标题收起，列表与刷新避让同一条顶栏，筛空后清掉模糊', (tester) async {
    await _openLogs(tester);
    final filter = find.text(S.current.appLogs_error);
    expect(find.ancestor(of: filter, matching: bar), findsOneWidget);
    expect(surface, findsOneWidget);
    expect(blur, findsNothing);
    final bottom = tester.getBottomLeft(bar).dy;
    expect(
      tester.getTopLeft(find.text('日志 0')).dy,
      greaterThanOrEqualTo(bottom),
    );
    await tester.drag(find.text('日志 5'), const Offset(0, -180));
    await tester.pumpAndSettle();
    final pinned = tester.getBottomLeft(bar).dy;
    expect(pinned, lessThan(bottom));
    expect(
      tester
          .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
          .edgeOffset,
      pinned,
    );
    expect(blur, findsOneWidget);
    expect(tester.getBottomLeft(blur).dy, greaterThan(pinned));
    expect(filter.hitTestable(), findsOneWidget);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(find.text(S.current.appLogs_noMatchingLogs), findsOneWidget);
    expect(
      tester.widget<AppEmptyIcon>(find.byType(AppEmptyIcon)).icon,
      AppIcons.searchEmpty,
    );
    expect(blur, findsNothing);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(find.text('日志 0').hitTestable(), findsOneWidget);
  });

  testWidgets('两条日志只在行间画一条细线，左右对齐时间列和正文末端', (tester) async {
    await _openLogs(tester, count: 2);
    final divider = find.descendant(
      of: find.byType(SliverList),
      matching: find.byType(FluxDivider),
    );
    expect(divider, findsOneWidget);
    final line = tester.getRect(
      find.descendant(of: divider, matching: find.byType(ColoredBox)),
    );
    final content = tester.getRect(
      find
          .descendant(
            of: find.widgetWithText(FluxPressable, '日志 0').first,
            matching: find.byType(Row),
          )
          .last,
    );
    expect(line.left, content.left);
    expect(line.right, content.right);
    expect(line.top, greaterThanOrEqualTo(content.bottom));
    expect(
      line.bottom,
      lessThanOrEqualTo(tester.getTopLeft(find.text('日志 1')).dy),
    );
  });

  testWidgets('日志搜索保留筛选和条数，搜索框不叠模糊', (tester) async {
    await _openLogs(tester);
    await tester.drag(find.text('日志 5'), const Offset(0, -180));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.current.appLogs_search));
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(find.text(S.current.appLogs_error).hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '日志 12');
    await tester.pumpAndSettle();
    expect(find.text(S.current.appLogs_entryCount(1)), findsOneWidget);
    expect(
      tester.getTopLeft(find.widgetWithText(FluxPressable, '日志 12').first).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(bar).dy),
    );
    await tester.tap(find.byTooltip(S.current.common_close));
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(find.text(S.current.appLogs_entryCount(70)), findsOneWidget);
  });

  testWidgets('桌面日志使用实色左标题，滚动后只在筛选行下方显示分隔线', (tester) async {
    await _openLogs(tester, platform: TargetPlatform.windows);
    expect(
      tester.getCenter(find.text(S.current.appLogs_title)).dx,
      lessThan(300),
    );
    final side = FluxDivider.regionSideOf(tester.element(surface));
    final border = find.descendant(
      of: surface,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.position == DecorationPosition.foreground &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border?.bottom == side,
      ),
    );
    expect(border, findsNothing);
    final top = tester.getBottomLeft(bar).dy;
    await tester.drag(find.text('日志 5'), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(
      tester.widget<FluxBarSurface>(surface).mode,
      FluxBarBackground.solid,
    );
    expect(tester.getBottomLeft(border).dy, top);
    expect(tester.getBottomLeft(bar).dy, top);
  });

  testWidgets('无日志时隐藏筛选区，空状态避开标题', (tester) async {
    await _openLogs(tester, count: 0);
    expect(
      tester.widget<AppEmptyIcon>(find.byType(AppEmptyIcon)).icon,
      AppIcons.article,
    );
    expect(find.text(S.current.appLogs_error), findsNothing);
    expect(
      tester.getTopLeft(find.text(S.current.appLogs_noLogs)).dy,
      greaterThan(tester.getBottomLeft(bar).dy),
    );
    expect(blur, findsNothing);
  });
}
