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
        home: AppLogsPage(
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
    final border = find.descendant(
      of: surface,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.position == DecorationPosition.foreground &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border?.bottom.width == 0,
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
