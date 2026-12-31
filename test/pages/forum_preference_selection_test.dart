import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/forum_preferences/preference_controls.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

Future<BuildContext> _open(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: const FluxScaffold(body: SizedBox.shrink()),
      ),
    ),
  );
  return tester.element(find.byType(FluxScaffold));
}

void main() {
  final choices = {for (var i = 0; i < 120; i++) i: '会员 $i'};
  testWidgets('长列表定位到当前项，无匹配时可以清除搜索再选择', (tester) async {
    final context = await _open(tester);
    final result = selectPreferenceValues(
      context,
      title: '头衔',
      choices: choices,
      selected: [114],
      multiple: false,
    );
    await tester.pumpAndSettle();
    expect(find.text('会员 114').hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '不存在');
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.search_noResults), findsOneWidget);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == context.l10n.common_clear,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsNothing);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    await tester.enterText(find.byType(EditableText), ' 会员 36 ');
    await tester.pumpAndSettle();
    await tester.tap(find.text('会员 36'));
    await tester.pumpAndSettle();
    expect(await result, [36]);
  });

  testWidgets('多选跨搜索查看和移除，清空最后一项后回到全部', (tester) async {
    final context = await _open(tester);
    final initial = <Object>[1, 96];
    final result = selectPreferenceValues(
      context,
      title: '选项',
      choices: choices,
      selected: initial,
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '会员 73');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FluxCheckboxRow, '会员 73'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.forumPrefs_selectedCount(3)));
    await tester.pumpAndSettle();
    expect(find.byType(FluxCheckboxRow), findsNWidgets(3));
    for (final i in [96, 73, 1]) {
      await tester.tap(find.text('会员 $i'));
      await tester.pumpAndSettle();
    }
    expect(find.text('会员 0').hitTestable(), findsOneWidget);
    await tester.tap(find.text('会员 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.common_confirm));
    await tester.pumpAndSettle();
    expect(await result, [2]);
    expect(initial, [1, 96]);
  });

  testWidgets('窄屏和大字号下键盘展开时仍能切换选项并取消', (tester) async {
    final context = await _open(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final result = selectPreferenceValues(
      context,
      title: '选项',
      choices: choices,
      selected: [3],
    );
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 264);
    await tester.enterText(find.byType(EditableText), '会员 75');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.widgetWithText(FluxCheckboxRow, '会员 75').hitTestable(),
    );
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.forumPrefs_selectedCount(2)), findsOneWidget);
    tester.view.physicalSize = const Size(320, 524);
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(FluxCheckboxRow, '会员 75').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text(context.l10n.forumPrefs_selectedCount(2)));
    await tester.pumpAndSettle();
    expect(find.text('会员 3').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(context.l10n.common_cancel));
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });
}
