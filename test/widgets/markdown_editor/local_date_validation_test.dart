import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/local_date_edit_dialog.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show LocalDateRun, PluginBlockNode;

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is FluxTextField && widget.decoration?.labelText == label,
);

Future<AppLocalizations> _open(
  WidgetTester tester,
  void Function(BuildContext) show, {
  Size size = const Size(390, 680),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      child: TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(platform: TargetPlatform.android),
          home: FluxScaffold(
            body: Builder(
              builder: (context) => FluxButton(
                onPressed: () => show(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.text('打开'));
  return tester.element(find.byType(FluxAlertDialog)).l10n;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String label, String text) async {
  await tester.enterText(_field(label), text);
  await tester.pumpAndSettle();
}

void _expectFocusedError(WidgetTester tester, String label, String error) {
  final field = tester.widget<FluxTextField>(_field(label));
  expect(field.focusNode!.hasFocus, isTrue);
  expect(field.decoration!.errorText, error);
  expect(field.decoration!.floatingLabelBehavior, FluxLabelBehavior.inside);
}

void main() {
  testWidgets('窄屏按顺序定位活动群组和人数错误，不限人数只清空上限并保留草稿', (tester) async {
    String? result;
    final event = PluginBlockNode.fromSource(
      'event',
      '[event start="2026-12-31 14:30" timezone="Asia/Shanghai" '
          'allowedGroups="bad group" maxAttendees="0" recurrence="weekly"]\n'
          '周末分享会\n[/event]',
    )!;
    final l = await _open(tester, (context) async {
      result = await showComposerEventDialog(context, '', initial: event);
    }, size: const Size(320, 500));
    final apply = find.text(l.composer_toolsApply);
    expect(find.text(l.editor_invalidEventLimit), findsNothing);
    await _tap(tester, apply);
    _expectFocusedError(
      tester,
      l.editor_eventGroups,
      l.editor_invalidEventGroups,
    );
    expect(find.text(l.editor_invalidEventLimit), findsOneWidget);
    expect(
      tester
          .widget<FluxTextField>(_field(l.editor_timezone))
          .decoration!
          .errorText,
      isNull,
    );
    await _enter(tester, l.editor_eventGroups, 'staff，admins,staff');
    expect(find.text(l.editor_invalidEventGroups), findsNothing);
    await _tap(tester, apply);
    _expectFocusedError(
      tester,
      l.editor_eventLimit,
      l.editor_invalidEventLimit,
    );
    expect(
      tester.getBottomLeft(find.text(l.editor_invalidEventLimit)).dy,
      lessThan(tester.getTopLeft(apply).dy),
    );
    await _tap(tester, find.text(l.editor_eventNoLimit));
    expect(result, isNull);
    expect(find.text(l.editor_invalidEventLimit), findsNothing);
    expect(
      tester
          .widget<FluxTextField>(_field(l.editor_eventLimit))
          .controller!
          .text,
      isEmpty,
    );
    await _tap(tester, apply);
    expect(result, isNot(contains('maxAttendees')));
    expect(result, contains('allowedGroups="staff,admins"'));
    expect(result, contains('recurrence="weekly"'));
    expect(result, contains('周末分享会'));
  });

  testWidgets('全天活动设置了结束时刻时提示在时间框，取消范围后正常应用', (tester) async {
    String? result;
    final l = await _open(tester, (context) async {
      result = await showComposerEventDialog(context, '读书会');
    });
    await _enter(tester, l.editor_eventLimit, '5');
    final range = find.widgetWithText(FluxCheckboxRow, l.editor_endDate);
    await _tap(tester, range);
    final time = '${l.editor_endTime} (HH:mm)';
    await _enter(tester, time, '12:00');
    await _tap(tester, find.text(l.composer_toolsApply));
    _expectFocusedError(tester, time, l.editor_eventEndTimeNeedsStart);
    await _tap(tester, range);
    expect(find.text(l.editor_eventEndTimeNeedsStart), findsNothing);
    await _tap(tester, find.text(l.composer_toolsApply));
    expect(result, contains('maxAttendees="5"'));
    expect(result, contains('allDay="true"'));
    expect(result, isNot(contains('end=')));
  });

  testWidgets('日期和时间格式分别校验，跨日后重新计算结束时间', (tester) async {
    LocalDateRun? result;
    final l = await _open(tester, (context) async {
      result = await showLocalDateEditDialog(
        context,
        initial: const LocalDateRun(
          date: '2027-02-28',
          time: '12:30:45',
          endDate: '2027-02-29',
          endTime: '25:00',
          fallbackText: '日期',
        ),
      );
    });
    final date = '${l.editor_endDate} (YYYY-MM-DD)';
    final time = '${l.editor_endTime} (HH:mm)';
    final apply = find.text(l.composer_toolsApply);
    await _tap(tester, apply);
    _expectFocusedError(tester, date, l.editor_invalidEndDate);
    expect(find.text(l.editor_invalidEndTime), findsOneWidget);
    await _enter(tester, date, '2027-02-27');
    _expectFocusedError(tester, date, l.editor_invalidDateRange);
    await _enter(tester, date, '2027-02-28');
    await _tap(tester, apply);
    _expectFocusedError(tester, time, l.editor_invalidEndTime);
    await _enter(tester, time, '12:30:44');
    _expectFocusedError(tester, time, l.editor_invalidDateRange);
    await _enter(tester, date, '2027-03-01');
    expect(find.text(l.editor_invalidDateRange), findsNothing);
    await _tap(tester, apply);
    expect(result!.time, '12:30:45');
    expect(result!.endTime, '12:30:44');
  });

  testWidgets('时区、显示时区和重复间隔各自提示，修改其一保留其他错误', (tester) async {
    LocalDateRun? result;
    final l = await _open(tester, (context) async {
      result = await showLocalDateEditDialog(context);
    });
    await _enter(tester, l.editor_timezone, 'Bad/Timezone');
    await _enter(tester, l.editor_zones, 'Asia/Tokyo, Bad/Other');
    await _enter(tester, l.editor_repeat, '0.weeks');
    final apply = find.text(l.composer_toolsApply);
    await _tap(tester, apply);
    _expectFocusedError(tester, l.editor_timezone, l.editor_invalidTimezone);
    await _enter(tester, l.editor_timezone, 'Asia/Shanghai');
    await _tap(tester, apply);
    _expectFocusedError(tester, l.editor_zones, l.editor_invalidTimezone);
    await _enter(tester, l.editor_zones, 'Asia/Tokyo|Asia/Shanghai');
    await _tap(tester, apply);
    _expectFocusedError(tester, l.editor_repeat, l.editor_invalidRepeat);
    expect(find.text(l.editor_invalidTimezone), findsNothing);
    await _enter(tester, l.editor_repeat, '1.weeks');
    expect(find.text(l.editor_invalidRepeat), findsNothing);
    await _tap(tester, apply);
    expect(result!.recurring, '1.weeks');
    expect(result!.timezones, ['Asia/Tokyo', 'Asia/Shanghai']);
  });
}
