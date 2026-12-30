import '../../helpers/flux_button_finder.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/content/plugin_block_preview.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_element_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_elements.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show PluginBlockNode;
import 'package:flutter/widgets.dart';

import 'composer_interaction_test.dart' show pumpApp;

import '../../helpers/app_icon_finder.dart';

Future<void> choose(WidgetTester tester, int index, String label) async {
  final field = find.byType(FluxDropdown<String>).at(index);
  await tester.ensureVisible(field);
  await tester.tap(field);
  await tester.pumpAndSettle();
  final option = find.text(label).last;
  await tester.ensureVisible(option);
  await tester.tap(option);
  await tester.pumpAndSettle();
}

void main() {
  test('群组时区只保留旧文档兼容，不再注册工具', () {
    expect(ComposerElement.byId.containsKey('timezones'), isFalse);
    const raw = '[timezones group="staff"]\n[/timezones]';
    expect(PluginBlockNode.fromSource('old', raw)!.source, raw);
  });

  testWidgets('日历默认视图和时区可编辑，静态日历可插入日期', (tester) async {
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final result = composeElement(
      tester.element(find.byType(FluxScaffold)),
      ComposerElement.calendar,
      '',
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'Bad/Zone');
    await tester.tap(find.text(S.current.common_confirm));
    await tester.pumpAndSettle();
    expect(find.text(S.current.editor_invalidTimezone), findsOneWidget);
    await tester.enterText(find.byType(FluxTextField), 'Asia/Shanghai');
    await choose(tester, 1, S.current.editor_calendarWeek);
    await choose(tester, 0, S.current.editor_calendarStatic);
    final button = find.text(S.current.editor_calendarAddDate);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.composer_toolsApply).last);
    await tester.pumpAndSettle();
    final name = find.byType(FluxTextFormField);
    expect(name, findsOneWidget);
    expect(find.textContaining('[date='), findsNothing);
    await tester.ensureVisible(name);
    await tester.enterText(name, '周会');
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.common_confirm));
    await tester.pumpAndSettle();
    final node = PluginBlockNode.fromSource('c', (await result)!)!;
    expect(node.attributes['type'], 'static');
    expect(node.attributes['defaultTimezone'], 'Asia/Shanghai');
    expect(node.attributes['defaultView'], 'timeGridWeek');
    expect(node.body, startsWith('周会 [date='));
  });

  testWidgets('签署确认逐项提示并聚焦首个无效字段，纠正后清除错误并保留正文', (tester) async {
    tester.view.physicalSize = const Size(320, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final result = composeElement(
      tester.element(find.byType(FluxScaffold)),
      ComposerElement.policy,
      '正文',
    );
    await tester.pumpAndSettle();
    final s = S.current;
    Finder field(String label) => find.byWidgetPredicate(
      (w) => w is FluxTextField && w.decoration?.labelText == label,
    );
    Future<void> enter(String label, String value) async {
      await tester.enterText(field(label), value);
      await tester.pumpAndSettle();
    }

    String? error(String label) =>
        tester.widget<FluxTextField>(field(label)).decoration?.errorText;
    Future<void> submit(String label, String message) async {
      final button = findFluxButton(FluxButtonVariant.filled).last;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluxTextField>(field(label)).focusNode?.hasFocus,
        isTrue,
      );
      expect(error(label), message);
      expect(find.text(s.editor_invalidElement), findsNothing);
      expect(
        tester.getBottomLeft(find.text(message)).dy,
        lessThan(tester.getTopLeft(button).dy),
      );
    }

    await enter(s.editor_policyVersion, '0');
    await enter(s.editor_policyRenew, '-2');
    await enter(s.editor_policyAccept, '签[署]');
    expect(error(s.editor_policyVersion), isNull);
    await submit(s.editor_policyGroups, s.editor_policyGroupsRequired);
    expect(error(s.editor_policyVersion), s.editor_invalidPolicyVersion);
    expect(error(s.editor_policyRenew), s.editor_invalidPolicyRenew);
    expect(error(s.editor_policyAccept), s.editor_invalidPolicyAccept);
    await enter(s.editor_policyGroups, 'bad group');
    expect(error(s.editor_policyGroups), s.editor_invalidPolicyGroups);
    await enter(s.editor_policyGroups, 'staff，team,staff');
    expect(error(s.editor_policyGroups), isNull);
    await submit(s.editor_policyVersion, s.editor_invalidPolicyVersion);
    await enter(s.editor_policyVersion, '2');
    expect(error(s.editor_policyVersion), isNull);
    await submit(s.editor_policyRenew, s.editor_invalidPolicyRenew);
    await enter(s.editor_policyRenew, '');
    expect(error(s.editor_policyRenew), isNull);
    await submit(s.editor_policyAccept, s.editor_invalidPolicyAccept);
    await enter(s.editor_policyAccept, '同意');
    expect(error(s.editor_policyAccept), isNull);
    await tester.tap(findFluxButton(FluxButtonVariant.filled).last);
    await tester.pumpAndSettle();
    expect(
      await result,
      '[policy groups="staff,team" version="2" accept="同意"]\n正文\n[/policy]',
    );
  });

  testWidgets('活动和签署确认打开预填表单，修改一个字段保留其余属性和正文', (tester) async {
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final ctx = tester.element(find.byType(FluxScaffold));
    for (final (raw, before, after) in [
      (
        '[event start="2026-12-15 11:00:30" end="2026-12-16 11:00" timezone="Asia/Shanghai" status="standalone" name="周会" recurrence="weekly"]\n**会议**\n[/event]',
        '周会',
        '讨论',
      ),
      (
        '[policy groups="staff" version="2" reminder="daily" renew="7" accept="签署"]\n**条款**\n[/policy]',
        'staff',
        'team',
      ),
    ]) {
      final node = PluginBlockNode.fromSource('p', raw)!;
      final result = composeElement(
        ctx,
        ComposerElement.byId[node.kind.name]!,
        '',
        initial: node,
      );
      await tester.pumpAndSettle();
      final input = find.byType(FluxTextField).first;
      expect(tester.widget<FluxTextField>(input).controller!.text, before);
      await tester.enterText(input, after);
      await tester.tap(findFluxButton(FluxButtonVariant.filled).last);
      await tester.pumpAndSettle();
      expect(await result, raw.replaceFirst(before, after));
    }
  });

  testWidgets('帖子正文从帖子数据展示成员时间和日程，保留活动的子段落', (tester) async {
    final post = Post.fromJson({
      'id': 42,
      'cooked':
          '<div class="group-timezones" data-group="team"></div>'
          '<div class="calendar" data-calendar-type="dynamic" data-calendar-default-timezone="Asia/Shanghai"></div>'
          '<div class="discourse-post-event" data-name="活动" data-start="2026-12-15 08:10"><p>正文</p></div>',
      'group_timezones': {
        'team': [
          {'username': 'alice', 'timezone': 'Europe/Paris'},
        ],
        'elsewhere': [
          {'username': 'bob', 'timezone': 'Asia/Tokyo'},
        ],
      },
      'calendar_details': [
        {'message': '讨论', 'from': '2026-12-15T01:00:00Z'},
        {'name': '假期', 'from': '2026-12-20T10:00:00Z'},
      ],
    }).copyWith(likeCount: 1);
    await pumpApp(
      tester,
      FluxScaffold(
        body: SingleChildScrollView(
          child: FluxdoRenderCallbacks.forPost(post: post).render(
            cookedHtml: post.cooked,
            baseTextStyle: const TextStyle(fontSize: 16),
          ),
        ),
      ),
    );
    expect(find.byType(PluginBlockPreview), findsNWidgets(3));
    expect(find.text('Europe/Paris'), findsOneWidget);
    expect(find.text('@alice'), findsOneWidget);
    expect(find.textContaining('@bob'), findsNothing);
    final discussion = find.byKey(const ValueKey('calendar-day-2026-12-15'));
    await tester.ensureVisible(discussion);
    await tester.tap(discussion);
    await tester.pumpAndSettle();
    expect(find.textContaining('09:00'), findsWidgets);
    expect(find.text('讨论'), findsWidgets);
    final holiday = find.byKey(const ValueKey('calendar-day-2026-12-20'));
    await tester.ensureVisible(holiday);
    await tester.tap(holiday);
    await tester.pumpAndSettle();
    expect(find.text('假期'), findsWidgets);
    expect(find.textContaining('2026-12-15 08:10'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('大群组只显示时区人数，成员按需构建，可滚动、搜索和清空', (tester) async {
    const count = 10000;
    final post = Post.fromJson({
      'id': 78,
      'cooked': '<div class="group-timezones" data-group="g-trade"></div>',
      'group_timezones': {
        'g-trade': [
          for (int i = 0; i < count; i++)
            {
              'username': 'Member$i',
              'timezone': 'Asia/Shanghai',
              if (i == count - 1) 'name': '最后一位',
            },
          {'username': 'unknown', 'timezone': null},
        ],
      },
    });
    await pumpApp(
      tester,
      FluxScaffold(
        body: SizedBox(
          width: 268,
          child: SingleChildScrollView(
            child: FluxdoRenderCallbacks.forPost(post: post).render(
              cookedHtml: post.cooked,
              baseTextStyle: const TextStyle(fontSize: 16),
            ),
          ),
        ),
      ),
      desktop: false,
    );
    final s = S.current;
    final card = find.byType(PluginBlockPreview);
    final before = tester.getSize(card);
    expect(before.height, lessThan(144));
    expect(find.textContaining('@Member'), findsNothing);
    expect(find.text('Asia/Shanghai'), findsOneWidget);
    expect(find.text('@g-trade'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(tester.getSize(card), before);
    await tester.tap(find.text(s.group_memberCount(count)));
    await tester.pumpAndSettle();
    expect(find.text('@Member0'), findsOneWidget);
    expect(find.textContaining('@Member').evaluate().length, lessThan(50));
    expect(find.text('@Member9999'), findsNothing);
    await tester.drag(find.byType(ListView).last, const Offset(0, -480));
    await tester.pumpAndSettle();
    expect(find.text('@Member0').hitTestable(), findsNothing);
    final search = find.byType(FluxTextField);
    await tester.enterText(search, '@mEmbER9999');
    await tester.pumpAndSettle();
    expect(find.text('@Member9999').hitTestable(), findsOneWidget);
    expect(find.textContaining('@Member'), findsOneWidget);
    await tester.enterText(search, '最后');
    await tester.pumpAndSettle();
    expect(find.text('@Member9999'), findsOneWidget);
    await tester.enterText(search, '不存在');
    await tester.pumpAndSettle();
    expect(find.text(s.search_noResults), findsOneWidget);
    await tester.tap(find.byTooltip(s.common_clear));
    await tester.pumpAndSettle();
    expect(find.text('@Member0'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getSize(card), before);
    expect(find.textContaining('@Member'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('时区很多时正文仅显示人数最多的四个，弹层能查看其余时区', (tester) async {
    final post = Post.fromJson({
      'id': 79,
      'group_timezones': {
        'team': [
          for (final zone in [
            'Asia/Tokyo',
            'Europe/Paris',
            'Australia/Perth',
            'America/Argentina/Buenos_Aires',
            'Pacific/Auckland',
          ])
            {
              'username': 'a_very_long_member_name_in_a_narrow_column',
              'timezone': zone,
            },
          {'username': 'alice', 'timezone': 'Asia/Shanghai'},
          {'username': 'bob', 'timezone': 'Asia/Shanghai'},
        ],
      },
    });
    final node = PluginBlockNode.fromSource(
      'old',
      '[timezones group="team"]\n[/timezones]',
    )!;
    await pumpApp(
      tester,
      FluxScaffold(
        body: SizedBox(
          width: 296,
          child: SingleChildScrollView(
            child: PluginBlockPreview(node: node, post: post),
          ),
        ),
      ),
    );
    expect(findAppIcon(AppIcons.chevronRight), findsNWidgets(4));
    expect(find.text('Asia/Shanghai'), findsOneWidget);
    expect(find.text('Pacific/Auckland'), findsNothing);
    await tester.tap(find.textContaining(S.current.common_viewAll));
    await tester.pumpAndSettle();
    expect(find.text('Pacific/Auckland'), findsOneWidget);
    await tester.tap(find.text('Asia/Shanghai').last);
    await tester.pumpAndSettle();
    expect(find.text('@alice'), findsOneWidget);
    expect(find.text('@bob'), findsOneWidget);
    expect(find.byType(FluxTextField), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
