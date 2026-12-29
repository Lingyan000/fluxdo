import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/trust_level_requirements_page.dart';

const _subtitle = '@example · 过去 100 天内的数据';
const _title = '信任级别 3 的要求';
const _status = '已达到';

TrustLevelData _progress() => TrustLevelData(
  title: _title,
  subtitle: _subtitle,
  badgeText: _status,
  badgeType: TlBadgeType.success,
  rings: [
    for (final (label, current, max) in [
      ('访问天数', 96, 50),
      ('浏览话题', 11665, 500),
      ('浏览帖子', 108037, 20000),
    ])
      TlRingData(label: label, current: current, max: max, isMet: true),
  ],
  bars: [
    for (final (label, value) in [
      ('回复话题', '19/10'),
      ('点赞', '57/30'),
      ('获赞', '460/20'),
      ('获赞天数', '76/7'),
      ('获赞用户', '367/5'),
    ])
      TlBarData(
        label: label,
        current: value,
        target: value.split('/').last,
        progress: 1,
        isMet: true,
      ),
  ],
  quotas: [
    for (final label in ['被举报帖子', '发起举报用户'])
      TlQuotaData(
        label: label,
        value: '0/5',
        isMet: true,
        usedSlots: 0,
        totalSlots: 5,
      ),
  ],
  vetos: [
    for (final label in ['被禁言', '被封禁'])
      TlVetoData(label: label, desc: '过去 100 天', value: '0', isMet: true),
  ],
  footerHint: '',
  statusText: '',
  isStatusMet: true,
);

Future<void> _pump(
  WidgetTester tester, {
  double width = 400,
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 870);
  tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 24);
  tester.view.padding = tester.view.viewPadding;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        theme: FluxThemeData.standard(
          brightness: Brightness.dark,
          platform: TargetPlatform.android,
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: FluxScaffold(body: TrustLevelProgressView(data: _progress())),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _checkExpanded(WidgetTester tester) {
  final toolbar = tester.getRect(find.byType(FluxPageBar));
  final subtitle = tester.getRect(find.text(_subtitle));
  final title = tester.getRect(find.text(_title));
  final badge = tester.getRect(find.text(_status));
  expect(toolbar.bottom, lessThanOrEqualTo(subtitle.top));
  expect(subtitle.bottom, lessThan(title.top));
  expect(title.bottom, lessThan(badge.top));
  final bar = tester.widget<FluxSliverBar>(find.byType(FluxSliverBar));
  expect(badge.bottom, lessThan(bar.expandedHeight + tester.view.padding.top));
  expect(
    find.descendant(
      of: find.byType(FluxSliverBar),
      matching: find.byType(Text),
    ),
    findsNWidgets(3),
  );
  final ring = tester.getRect(find.byType(FluxCircularProgress).last);
  final value = tester.getRect(find.text('108037'));
  expect(value.left, greaterThan(ring.left + ring.width / 10));
  expect(value.right, lessThan(ring.right - ring.width / 10));
}

void main() {
  testWidgets('展开只显示信任摘要，完全折叠后才显示紧凑标题', (tester) async {
    await _pump(tester);
    _checkExpanded(tester);
    final compact = find.text(
      tester.element(find.byType(FluxSliverBar)).l10n.trustLevel_appBarTitle,
    );
    expect(compact, findsNothing);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    position.jumpTo(70);
    await tester.pump();
    expect(compact, findsNothing);
    position.jumpTo(180);
    await tester.pump();
    expect(compact, findsOneWidget);
    expect(find.text(_status), findsNothing);
    position.jumpTo(0);
    await tester.pump();
    _checkExpanded(tester);
  });

  testWidgets('窄屏双倍字号按内容增高，环内保留六位数字且进度卡片可换行', (tester) async {
    await _pump(tester, width: 320, scale: 2);
    _checkExpanded(tester);
    expect(
      tester.getTopLeft(find.text('访问天数')).dy,
      lessThan(tester.getTopLeft(find.text('浏览帖子')).dy),
    );
    await tester.scrollUntilVisible(find.text('被封禁'), 300);
    expect(tester.takeException(), isNull);
  });
}
