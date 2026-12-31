import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/trust_level_requirements_page.dart';
import 'package:fluxdo/widgets/common/trust_level_skeleton.dart';

const _subtitle = '@example · 过去 100 天内的数据';
const _title = '信任级别 3 的要求';
const _status = '已达到';

TrustLevelData _progress({bool pending = false, bool violation = false}) =>
    TrustLevelData(
      title: _title,
      subtitle: _subtitle,
      badgeText: pending || violation ? '未达到' : _status,
      badgeType: pending || violation
          ? TlBadgeType.warning
          : TlBadgeType.success,
      rings: [
        for (final (label, current, max) in [
          ('访问天数', pending ? 42 : 96, 50),
          ('浏览话题', 11665, 500),
          ('浏览帖子', 108037, 20000),
        ])
          TlRingData(
            label: label,
            current: current,
            max: max,
            isMet: current >= max,
          ),
      ],
      bars: [
        for (final (label, value) in [
          ('回复话题', pending ? '7 / 10' : '19/10'),
          ('点赞', '57/30'),
          ('获赞', '460/20'),
          ('获赞天数', '76/7'),
          ('获赞用户', '367/5'),
        ])
          TlBarData(
            label: label,
            current: value,
            target: value.split('/').last.trim(),
            progress: value == '7 / 10' ? .7 : 1,
            isMet: value != '7 / 10',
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
          TlVetoData(
            label: label,
            desc: '过去 100 天',
            value: violation && label == '被禁言' ? '1' : '0',
            isMet: !(violation && label == '被禁言'),
          ),
      ],
      footerHint: '',
      statusText: '',
      isStatusMet: !pending && !violation,
    );

Future<void> _pump(
  WidgetTester tester, {
  double width = 400,
  double height = 870,
  double scale = 1,
  TrustLevelData? data,
  Brightness brightness = Brightness.dark,
  bool loading = false,
  bool blur = true,
  bool highContrast = false,
  TargetPlatform platform = TargetPlatform.android,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 24);
  tester.view.padding = tester.view.viewPadding;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        theme: FluxThemeData.standard(
          brightness: brightness,
          platform: platform,
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            highContrast: highContrast,
          ),
          child: BlurSettingsScope(
            settings: BlurSettings(enabled: blur),
            child: child!,
          ),
        ),
        home: FluxScaffold(
          body: loading
              ? const TrustLevelSkeleton()
              : TrustLevelProgressView(data: data ?? _progress()),
        ),
      ),
    ),
  );
  if (!loading) await tester.pumpAndSettle();
}

void _checkExpanded(WidgetTester tester) {
  final toolbar = tester.getRect(find.byType(FluxPageBar));
  final subtitle = tester.getRect(find.text(_subtitle));
  final title = tester.getRect(find.text(_title));
  final status = tester.getRect(find.text(_status));
  expect(toolbar.bottom, lessThanOrEqualTo(title.top));
  expect(title.bottom, lessThan(status.top));
  expect(status.bottom, lessThan(subtitle.top));
  final bar = tester.widget<FluxSliverBar>(find.byType(FluxSliverBar));
  final bottom = bar.expandedHeight + tester.view.padding.top;
  final number = tester.getRect(find.text('12 / 12'));
  expect(number.top, greaterThanOrEqualTo(toolbar.bottom));
  expect(number.bottom, lessThan(bottom));
  expect(subtitle.bottom, lessThan(bottom));
  expect(number.overlaps(subtitle), isFalse);
  expect(find.byType(FluxLinearProgress), findsNothing);
}

void main() {
  testWidgets('摘要和正文先后滚入固定顶栏，渐变模糊覆盖状态栏并在回顶后释放', (tester) async {
    await _pump(tester, data: _progress(pending: true), height: 440);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    final toolbar = find.byType(FluxPageBar);
    final bounds = tester.getRect(toolbar);
    final filter = find.byType(BackdropFilter);
    final start = tester.getRect(find.text(_title));
    expect(filter, findsNothing);
    position.jumpTo(48);
    await tester.pumpAndSettle();
    expect(tester.getRect(toolbar), bounds);
    expect(tester.getRect(find.text(_title)).top, closeTo(start.top - 48, .01));
    expect(tester.getRect(find.text(_title)).top, lessThan(bounds.bottom));
    expect(find.text('信任要求'), findsNothing);
    expect(filter, findsOneWidget);
    final area = tester.getRect(filter);
    expect(area.top, bounds.top);
    expect(area.bottom, greaterThan(bounds.bottom));
    expect(area.width, bounds.width);

    position.jumpTo(190);
    await tester.pumpAndSettle();
    expect(find.text('信任要求'), findsOneWidget);
    expect(tester.getRect(find.text('访问天数')).top, lessThan(bounds.bottom));
    expect(tester.getRect(filter), area);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(filter, findsNothing);
    expect(tester.getRect(find.text(_title)), start);
    position.jumpTo(48);
    await tester.pumpAndSettle();
    expect(filter, findsOneWidget);
  });

  for (final (name, platform, blur, highContrast) in [
    ('关闭模糊', TargetPlatform.android, false, false),
    ('高对比度', TargetPlatform.iOS, true, true),
    ('桌面窄窗', TargetPlatform.windows, true, false),
  ]) {
    testWidgets('$name 下折叠信任摘要保持实色顶栏', (tester) async {
      await _pump(
        tester,
        data: _progress(pending: true),
        height: 440,
        platform: platform,
        blur: blur,
        highContrast: highContrast,
      );
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      for (final offset in [48.0, 190.0]) {
        position.jumpTo(offset);
        await tester.pumpAndSettle();
        expect(find.byType(BackdropFilter), findsNothing);
      }
      expect(find.text('信任要求'), findsOneWidget);
    });
  }

  testWidgets('总进度按站点条目统计，首屏先列出差额和实际进度', (tester) async {
    await _pump(
      tester,
      data: _progress(pending: true),
      brightness: Brightness.light,
    );
    expect(find.text('还差 2 项'), findsOneWidget);
    expect(find.text('10 / 12'), findsOneWidget);
    expect(find.text('已达标 · 10 项'), findsOneWidget);
    expect(find.text('差 8 天'), findsOneWidget);
    expect(find.text('42 / 50 天'), findsOneWidget);
    expect(find.text('差 3 个'), findsOneWidget);
    expect(find.text('7 / 10 个'), findsOneWidget);
    final bars = tester.widgetList<FluxLinearProgress>(
      find.byType(FluxLinearProgress),
    );
    expect(bars.map((bar) => bar.value), [.84, .7]);
    expect(
      tester.getBottomLeft(find.text('回复话题')).dy,
      lessThan(tester.getTopLeft(find.text('活跃程度')).dy),
    );
    expect(find.textContaining('108,037 / 20,000'), findsOneWidget);
    expect(find.text('获赞天数'), findsNothing);
    await tester.tap(find.text('互动参与'));
    await tester.pumpAndSettle();
    expect(find.text('获赞天数'), findsOneWidget);
    expect(find.text('回复话题'), findsOneWidget);
    await tester.tap(find.text('活跃程度'));
    await tester.pumpAndSettle();
    expect(find.text('浏览帖子'), findsNothing);
    expect(find.text('获赞天数'), findsOneWidget);
    expect(find.text('访问天数'), findsOneWidget);
  });

  testWidgets('合规异常置顶，上限不显示成正向目标，保留原因和站点判定', (tester) async {
    final data = _progress(pending: true, violation: true);
    data.quotas.add(
      TlQuotaData(
        label: '测试上限',
        value: '3/3',
        isMet: false,
        usedSlots: 3,
        totalSlots: 3,
      ),
    );
    await _pump(tester, data: data);
    expect(find.text('9 / 13'), findsOneWidget);
    expect(find.text('还差 4 项'), findsOneWidget);
    expect(find.text('3 · 上限 3'), findsOneWidget);
    expect(find.text('过去 100 天'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('被禁言')).dy,
      lessThan(tester.getTopLeft(find.text('访问天数')).dy),
    );
    expect(find.byType(FluxLinearProgress), findsNWidgets(2));
    await tester.ensureVisible(find.text('合规记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合规记录'));
    await tester.pumpAndSettle();
    expect(find.text('0 · 上限 5'), findsNWidgets(2));
    expect(find.text('被禁言'), findsOneWidget);
    expect(find.text('被封禁'), findsOneWidget);
  });

  testWidgets('仅有合规异常时不提示增加次数或展示正向进度', (tester) async {
    await _pump(tester, data: _progress(violation: true));
    expect(find.text('合规未达标'), findsOneWidget);
    expect(find.text('11 / 12'), findsOneWidget);
    expect(find.text('被禁言'), findsOneWidget);
    expect(find.byType(FluxLinearProgress), findsNothing);
    expect(find.textContaining('差 '), findsNothing);
  });

  testWidgets('所有项目达标后保留站点状态，完全折叠才显示紧凑标题', (tester) async {
    await _pump(tester, height: 430);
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
    final summaryBottom = tester.getBottomLeft(find.text(_subtitle)).dy;
    position.jumpTo(180);
    await tester.pump();
    expect(compact, findsOneWidget);
    expect(
      tester.getBottomLeft(find.text(_subtitle)).dy,
      closeTo(summaryBottom - (180 - 70), .01),
    );
    expect(find.text(_status).hitTestable(), findsNothing);
    position.jumpTo(300);
    await tester.pump();
    expect(find.text(_status), findsNothing);
    position.jumpTo(0);
    await tester.pump();
    _checkExpanded(tester);
  });

  testWidgets('窄屏双倍字号摘要换行，展开明细仍可读完整数字', (tester) async {
    await _pump(tester, width: 320, scale: 2);
    _checkExpanded(tester);
    final reading = find.textContaining('108,037 / 20,000');
    await tester.scrollUntilVisible(reading, 200);
    final rect = tester.getRect(reading);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(320));
    await tester.scrollUntilVisible(find.text('合规记录'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('合规记录'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('被封禁'), 200);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缺少站点明细时标明参考来源，未知记录不算达标或缺口', (tester) async {
    final data = TrustLevelData(
      title: _title,
      subtitle: '暂未开放',
      badgeText: '',
      badgeType: TlBadgeType.warning,
      rings: const [],
      bars: const [],
      quotas: const [],
      vetos: const [],
      footerHint: '继续参与社区',
      statusText: '',
      isStatusMet: false,
      isEmptyState: true,
      currentLevel: 1,
      fallbackRequirements: const [
        TlFallbackRequirement(
          label: '访问天数',
          currentValue: 12,
          requiredValue: 15,
        ),
        TlFallbackRequirement(
          label: '阅读时间',
          currentValue: 60,
          requiredValue: 60,
          unit: '分钟',
        ),
        TlFallbackRequirement(
          label: '被禁言',
          currentValue: null,
          requiredValue: 0,
          section: TlSection.compliance,
        ),
      ],
    );
    await _pump(tester, data: data);
    expect(find.text('升至信任级别 2 的参考要求'), findsOneWidget);
    expect(find.textContaining('仅供参考'), findsOneWidget);
    expect(find.text('差 3 天'), findsOneWidget);
    expect(find.text('已达标 · 1 项'), findsOneWidget);
    expect(find.text('未知 · 1 项'), findsOneWidget);
    expect(find.text('— · 上限 0'), findsOneWidget);
    expect(find.text('继续参与社区'), findsOneWidget);
    expect(find.textContaining('还差'), findsNothing);
    expect(find.byType(FluxLinearProgress), findsOneWidget);
  });

  testWidgets('桌面宽窗限制正文宽度，按站点原文保留不能可靠拆分的数值', (tester) async {
    final data = _progress(pending: true);
    data.bars.add(
      TlBarData(
        label: '特殊条件',
        current: '等待更新',
        target: '0',
        progress: .25,
        isMet: false,
      ),
    );
    await _pump(tester, data: data, width: 1200);
    expect(find.text('等待更新'), findsOneWidget);
    expect(find.text('差 0 个'), findsNothing);
    final rect = tester.getRect(find.byType(FluxListGroup).first);
    expect(rect.width, lessThanOrEqualTo(680));
    expect(rect.center.dx, 600);
  });

  testWidgets('站点没有返回任何项目时保留说明，不显示虚假的总进度', (tester) async {
    final data = TrustLevelData(
      title: _title,
      subtitle: '当前暂无明细',
      badgeText: '',
      badgeType: TlBadgeType.warning,
      rings: const [],
      bars: const [],
      quotas: const [],
      vetos: const [],
      footerHint: '请稍后查看',
      statusText: '',
      isStatusMet: false,
    );
    await _pump(tester, data: data, width: 320, scale: 2);
    expect(find.text('当前暂无明细'), findsOneWidget);
    expect(find.text('请稍后查看'), findsOneWidget);
    expect(find.text('0 / 0'), findsNothing);
    expect(find.text('全部达标'), findsNothing);
    expect(find.byType(FluxListGroup), findsNothing);
  });

  testWidgets('加载占位支持窄窗', (tester) async {
    await _pump(tester, width: 320, scale: 2, loading: true);
    expect(find.byType(TrustLevelSkeleton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
