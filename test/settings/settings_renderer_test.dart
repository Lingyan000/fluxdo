import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';

void main() {
  Future<void> pumpRow(
    WidgetTester tester,
    Widget row, {
    double width = 280,
    double scale = 1,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: AppWindow(
            theme: FluxThemeData.standard(platform: TargetPlatform.android),
            home: FluxScaffold(
              body: Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(width: width, child: row),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('说明根据行内剩余宽度与字号收起，当前选择独立可见', (tester) async {
    const subtitle = '这是一段在窄屏中需要完整换行显示、不能被省略号截断的功能介绍文字';
    var taps = 0;
    final row = SettingsRenderer(
      model: ActionModel(
        id: 'wrapping-action',
        title: '长说明功能',
        subtitle: subtitle,
        icon: AppIcons.about,
        getDynamicSubtitle: (_) => '首页',
        onTap: (_, _) => taps++,
      ),
    );
    final help = find.byType(FluxIconButton);
    await pumpRow(tester, row, width: 380);
    final paragraph = tester.renderObject<RenderParagraph>(find.text(subtitle));
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(help, findsNothing);

    await pumpRow(tester, row, width: 380, scale: 1.8);
    expect(find.text(subtitle), findsNothing);
    expect(help.hitTestable(), findsOneWidget);
    expect(find.text('首页'), findsOneWidget);
    await pumpRow(tester, row, width: 228);
    expect(find.text(subtitle), findsNothing);
    expect(find.text('首页'), findsOneWidget);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text(subtitle), findsOneWidget);
    expect(taps, 0);
    Navigator.of(tester.element(find.text(subtitle))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('长说明功能'));
    expect(taps, 1);
    await pumpRow(tester, row, width: 560);
    expect(find.text(subtitle), findsOneWidget);
    expect(help, findsNothing);
  });

  testWidgets('可搜索的说明不重复展示，标题旁的帮助与当前值并存', (tester) async {
    const description = '可在首页内嵌，也可显示悬浮球';
    var taps = 0;
    ActionModel model(SettingsDescriptionMode mode) => ActionModel(
      id: 'placement',
      title: '入口',
      icon: AppIcons.readLater,
      subtitle: description,
      descriptionMode: mode,
      getDynamicSubtitle: (_) => '首页',
      onTap: (_, _) => taps++,
    );
    final searchable = model(SettingsDescriptionMode.searchOnly);
    expect(searchable.matchesQuery('悬浮球'), isTrue);
    await pumpRow(tester, SettingsRenderer(model: searchable), width: 500);
    expect(find.text('首页'), findsOneWidget);
    expect(find.text(description), findsNothing);
    final button = find.byType(FluxIconButton);
    expect(button, findsNothing);
    await pumpRow(
      tester,
      SettingsRenderer(model: model(SettingsDescriptionMode.helpOnly)),
      width: 500,
    );
    expect(find.text(description), findsNothing);
    expect(tester.getRect(button).left, tester.getRect(find.text('入口')).right);
    expect(
      tester.getRect(button).right,
      lessThan(tester.getRect(find.text('首页')).left),
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text(description), findsOneWidget);
    expect(taps, 0);
  });

  testWidgets('窄屏大字为帮助图标预留空间，优先把当前值换到下一行', (tester) async {
    await pumpRow(
      tester,
      SettingsRenderer(
        model: ChoiceModel<int>(
          id: 'composer',
          title: '回复方式',
          icon: AppIcons.draft,
          subtitle: '自动选择编辑器',
          descriptionMode: SettingsDescriptionMode.helpOnly,
          options: const {1: '自动', 2: '快捷回复'},
          getValue: (_) => 1,
          onChanged: (_, _) {},
        ),
      ),
      width: 280,
      scale: 2,
    );
    final title = tester.getRect(find.text('回复方式'));
    final help = tester.getRect(find.byType(FluxIconButton));
    final value = tester.getRect(find.text('自动'));
    expect(title.right, lessThanOrEqualTo(help.left));
    expect(title.height, lessThanOrEqualTo(help.height));
    expect(value.top, greaterThanOrEqualTo(help.bottom));
    expect(find.text('自动选择编辑器'), findsNothing);
  });

  testWidgets('单选按行尾展开，说明独立查看，帮助和重复选择不触发变更', (tester) async {
    final changes = <int>[];
    final model = ChoiceModel<int>(
      id: 'interval',
      title: '自动更新',
      icon: AppIcons.tune,
      subtitle: '检查最新数据',
      descriptionMode: SettingsDescriptionMode.helpOnly,
      options: const {1: '一分钟', 5: '五分钟'},
      compactLabels: const {1: '1 min'},
      optionHelp: const {5: '节省流量'},
      getValue: (_) => 1,
      onChanged: (_, value) => changes.add(value),
    );
    expect(model.matchesQuery('流量'), isTrue);
    await pumpRow(tester, SettingsRenderer(model: model), width: 660);
    final indicator = find.byWidgetPredicate(
      (w) => w is FluxGlyph && w.kind == FluxGlyphKind.unfold,
    );
    final anchor = tester.getRect(indicator);
    final panel = find.byType(FluxMenuPanel);
    expect(find.text('1 min'), findsOneWidget);
    expect(find.text('节省流量'), findsNothing);
    await tester.tap(find.byType(FluxIconButton));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(find.text('节省流量'), findsOneWidget);
    Navigator.of(tester.element(find.text('检查最新数据'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('自动更新'));
    await tester.pumpAndSettle();
    expect(tester.getRect(panel).right, closeTo(anchor.right, 1));
    expect(tester.getSize(panel).width, lessThan(330));
    expect(find.text('节省流量'), findsNothing);
    await tester.tap(find.text('一分钟'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    await tester.tap(indicator);
    await tester.pumpAndSettle();
    await tester.tap(find.text('五分钟'));
    await tester.pumpAndSettle();
    expect(changes, [5]);
    expect(panel, findsNothing);
  });

  testWidgets('单选和禁用的开关都有独立说明入口，点击不触发变更', (tester) async {
    const description = '第一行\n第二行\n第三行';
    var changes = 0;
    for (final row in [
      RadioGroup<int>(
        groupValue: 0,
        onChanged: (_) => changes++,
        child: const SettingsRadioTile<int>(
          title: '单选',
          description: description,
          value: 1,
        ),
      ),
      const SettingsSwitchTile(
        title: '开关',
        value: false,
        status: SettingsNote('当前不可用'),
        description: description,
        onChanged: null,
      ),
    ]) {
      await pumpRow(tester, row);
      final help = find.byType(FluxIconButton);
      final l10n = tester.element(help).l10n;
      expect(
        tester.getSemantics(help),
        isSemantics(
          isButton: true,
          hasTapAction: true,
          label: l10n.common_viewDetails,
        ),
      );
      expect(find.text(description), findsNothing);
      await tester.tap(help);
      await tester.pumpAndSettle();
      expect(find.text(description), findsOneWidget);
      expect(changes, 0);
      Navigator.of(tester.element(find.text(description))).pop();
      await tester.pumpAndSettle();
    }
    expect(find.text('当前不可用'), findsOneWidget);
  });
}
