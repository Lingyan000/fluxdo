import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/widgets/content/calendar/calendar_post_scope.dart';
import 'package:fluxdo/widgets/content/calendar/calendar_schedule.dart';
import 'package:fluxdo/widgets/content/calendar/calendar_view.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_element_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_elements.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show PluginBlockNode;

import 'composer_interaction_test.dart' show pumpApp;
import 'plugin_block_test.dart' show choose;

PluginBlockNode calendar(String body, {String attrs = 'type="static"'}) =>
    PluginBlockNode.fromSource(
      'calendar',
      '[calendar $attrs]\n$body\n[/calendar]',
    )!;

Finder day(String iso) => find.byKey(ValueKey('calendar-day-$iso'));

void main() {
  test('跨年、午夜边界、全天区间、隐藏日期、每周重复与时区', () {
    final node = calendar(
      '跨年 [date-range from=2026-12-31T13:00 to=2026-12-31T16:00 timezone="UTC"]\n'
      '假期 [date=2027-01-01] [date=2027-01-02]\n'
      '周会 [date=2027-01-04 time=09:00 recurring="1.weeks"]',
      attrs: 'type="static" defaultTimezone="Asia/Shanghai" hiddenDays="2,6" weekends="false"',
    );
    final model = CalendarSchedule(node, null);
    expect(model.visibleWeekdays, [1, 3, 4, 5]);
    expect(model.events.first.start.hour, 21);
    expect(model.events.first.last, DateTime.utc(2026, 12, 31));
    expect(model.events[1].includes(DateTime.utc(2027, 1, 2)), isTrue);
    final next = model
        .between(DateTime.utc(2027, 1, 11), DateTime.utc(2027, 1, 11))
        .single;
    expect(next.title, '周会');
    expect(next.start.hour, 9);
    expect(
      model.weekStart(DateTime.utc(2027, 1, 1)),
      DateTime.utc(2026, 12, 28),
    );
    final invalid = CalendarSchedule(
      calendar('', attrs: 'hiddenDays="0,1,2,3,4,5,6"'),
      null,
    );
    expect(invalid.visibleWeekdays, hasLength(7));
  });

  testWidgets('窄屏月历选日、跨年、按日添加、切换周日及年度列表', (tester) async {
    final node = calendar('元旦 [date=2027-01-01]\n假期 [date=2027-01-02]');
    DateTime? selected;
    await pumpApp(
      tester,
      FluxScaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 296,
            child: FluxTheme(
              data: FluxThemeData.standard(brightness: Brightness.dark, ),
              child: CalendarView(
                node: node,
                onEdit: (value) async {
                  selected = value;
                },
              ),
            ),
          ),
        ),
      ),
      desktop: false,
    );
    final s = S.current;
    expect(day('2027-01-01'), findsOneWidget);
    await tester.tap(day('2027-01-02'));
    await tester.pumpAndSettle();
    expect(find.text('假期'), findsOneWidget);
    await tester.tap(find.byTooltip(s.editor_calendarAddEvent));
    await tester.pumpAndSettle();
    expect(selected, DateTime.utc(2027, 1, 2));
    await tester.tap(find.byTooltip(s.editor_calendarPrevious));
    await tester.pumpAndSettle();
    expect(day('2026-12-02'), findsOneWidget);
    await tester.tap(find.byTooltip(s.editor_calendarNext));
    await tester.pumpAndSettle();
    expect(day('2027-01-02'), findsOneWidget);
    expect(find.byType(FluxDropdown<String>), findsOneWidget);
    await choose(tester, 0, s.editor_calendarWeek);
    expect(day('2027-01-02'), findsOneWidget);
    expect(day('2027-01-10'), findsNothing);
    await tester.tap(day('2027-01-02'));
    await tester.pumpAndSettle();
    expect(find.text(s.editor_calendarDay), findsOneWidget);
    expect(find.text('假期'), findsOneWidget);
    await choose(tester, 0, s.editor_calendarYear);
    expect(find.text('元旦'), findsOneWidget);
    expect(find.text('假期'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('静态日历加号直接带入选中日期并保留旧行、时区和隐藏设置', (tester) async {
    final node = calendar(
      '原文 [date=2026-12-25]',
      attrs: 'type=static defaultTimezone="Asia/Shanghai" hiddenDays="6"',
    );
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final result = composeElement(
      tester.element(find.byType(FluxScaffold)),
      ComposerElement.calendar,
      node.body,
      initial: node,
      addForDay: DateTime.utc(2026, 12, 24),
      saveToPost: true,
    );
    await tester.pumpAndSettle();
    final name = find.byType(FluxTextFormField).first;
    await tester.ensureVisible(name);
    await tester.enterText(name, '聚餐');
    await tester.tap(find.text(S.current.editor_calendarSavePost));
    await tester.pumpAndSettle();
    expect(
      await result,
      node.source!.replaceFirst(
        '原文',
        '聚餐 [date=2026-12-24 timezone="Asia/Shanghai"]\n原文',
      ),
    );
  });

  testWidgets('编辑静态日程的标题并删除另一项，保留时间标签和日历选项', (tester) async {
    final node = calendar(
      '会议 [date="2026-12-20" time=11:20 timezone="Asia/Shanghai"]\n'
      '聚餐 [date=2026-12-23]',
      attrs: 'type="static" fullDay="false" weekends="false"',
    );
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final s = S.current;
    final result = composeElement(
      tester.element(find.byType(FluxScaffold)),
      ComposerElement.calendar,
      node.body,
      initial: node,
    );
    await tester.pumpAndSettle();
    final name = find.byType(FluxTextFormField).first;
    await tester.ensureVisible(name);
    await tester.enterText(name, '评审');
    final remove = find.byTooltip(s.common_delete).last;
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.byType(FluxTextFormField), findsOneWidget);
    await tester.tap(find.text(s.common_confirm));
    await tester.pumpAndSettle();
    expect(
      await result,
      node.source!
          .replaceFirst('会议', '评审')
          .replaceFirst('聚餐 [date=2026-12-23]\n', ''),
    );
  });

  testWidgets('动态日历按权限预填回复、编辑原楼层和跳转；只读页面隐藏写入', (tester) async {
    final detail = TopicDetail.fromJson({
      'id': 99,
      'title': '排班',
      'post_stream': {
        'stream': [20, 24],
        'posts': [
          {
            'id': 20,
            'post_number': 1,
            'can_edit': false,
            'calendar_details': [
              {
                'post_number': 2,
                'message': '值班',
                'from': '2026-12-31T16:30:00Z',
                'to': '2026-12-31T17:30:00Z',
                'timezone': 'Asia/Shanghai',
              },
            ],
          },
          {'id': 24, 'post_number': 2, 'can_edit': true},
        ],
      },
    });
    final node = calendar('', attrs: 'defaultTimezone="Asia/Shanghai"');
    final first = detail.postStream.posts.first;
    Post? edit;
    String? reply;
    int? jump;
    Widget view({required bool writable}) => FluxScaffold(
      body: CalendarPostScope(
        detail: detail,
        onJump: (number) => jump = number,
        onEdit: writable ? (p) => edit = p : null,
        onReply: writable ? (content) => reply = content : null,
        onSaved: (_) {},
        child: SingleChildScrollView(
          child: CalendarView(node: node, post: first),
        ),
      ),
    );
    await pumpApp(tester, view(writable: true));
    final s = S.current;
    expect(find.byTooltip(s.editor_calendarEdit), findsNothing);
    expect(find.text('00:30 – 01:30'), findsOneWidget);
    final button = find.byTooltip(s.editor_calendarEditEvent);
    await tester.ensureVisible(button);
    await tester.tap(button);
    expect(edit?.id, 24);
    await tester.tap(find.byTooltip(s.editor_calendarViewPost));
    expect(jump, 2);
    await tester.ensureVisible(day('2027-01-03'));
    await tester.tap(day('2027-01-03'));
    await tester.pumpAndSettle();
    final add = find.byTooltip(s.editor_calendarAddEvent);
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.composer_toolsApply));
    await tester.pumpAndSettle();
    expect(reply, '[date=2027-01-03 timezone="Asia/Shanghai"]');
    await pumpApp(tester, view(writable: false));
    expect(find.byTooltip(s.editor_calendarEditEvent), findsNothing);
    expect(find.byTooltip(s.editor_calendarAddEvent), findsNothing);
  });
}
