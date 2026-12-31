import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/markdown_editor/poll_builder_dialog.dart';

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is FluxTextField && widget.decoration?.labelText == label,
);

Future<void> _open(
  WidgetTester tester, {
  PollSpec? initial,
  ValueChanged<PollSpec?>? onResult,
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
                onPressed: () async {
                  final result = await showPollBuilderDialog(
                    context,
                    initial: initial,
                  );
                  onResult?.call(result);
                },
                child: const Text('投票'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('投票'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void _expectInvalid(WidgetTester tester, String label, String error) {
  final field = tester.widget<FluxTextField>(_field(label));
  expect(field.focusNode!.hasFocus, isTrue);
  expect(field.decoration!.errorText, error);
  expect(find.text(error), findsOneWidget);
}

void main() {
  // 已过期的截止日期会被日历调整到今天，取消时不能把调整后的日期写回。
  final oldClose = DateTime(2020, 1, 1, 10, 30);
  for (final (name, original, confirm) in [
    ('取消选择时间保留不自动关闭', null, false),
    ('取消选择时间保留原截止日期和时间', oldClose, false),
    ('确认日期和时间后写入新截止时间', oldClose, true),
  ]) {
    testWidgets(name, (tester) async {
      PollSpec? result;
      await _open(
        tester,
        initial: PollSpec(
          type: kPollTypeRegular,
          results: 'always',
          public: true,
          chartType: 'bar',
          title: '',
          options: const ['湖边', '老城'],
          close: original,
        ),
        onResult: (value) => result = value,
      );
      final l = tester.element(find.byType(FluxAlertDialog)).l10n;
      if (original == null) await _tap(tester, l.editor_pollAdvanced);
      final label = original == null
          ? l.editor_pollNoClose
          : '2020-01-01 10:30';
      await _tap(tester, label);
      final date = tester.widget<FluxDatePicker>(find.byType(FluxDatePicker));
      await _tap(tester, date.labels.confirm);
      final picker = find.byType(FluxTimePicker);
      final labels = tester.widget<FluxTimePicker>(picker).labels;
      await tester.enterText(_field(labels.minute), '45');
      await tester.tap(
        find.descendant(
          of: picker,
          matching: find.text(confirm ? labels.confirm : labels.cancel),
        ),
      );
      await tester.pumpAndSettle();
      if (!confirm) expect(find.text(label), findsOneWidget);
      await _tap(tester, l.composer_toolsApply);
      final day = date.initialDate;
      expect(
        result!.close,
        confirm ? DateTime(day.year, day.month, day.day, 10, 45) : original,
      );
    });
  }

  testWidgets('创建时不提前报错，空选项提交后聚焦首项，输入即清除', (tester) async {
    await _open(tester);
    final l = tester.element(find.byType(FluxAlertDialog)).l10n;
    final first = l.editor_pollOption(1);
    expect(find.text(l.editor_pollMissingOption), findsNothing);
    expect(
      tester
          .widget<FluxTextField>(_field(first))
          .decoration!
          .floatingLabelBehavior,
      FluxLabelBehavior.inside,
    );
    await _tap(tester, l.composer_toolsInsert);
    _expectInvalid(tester, first, l.editor_pollMissingOption);
    await tester.enterText(_field(first), '湖边日落');
    await tester.pumpAndSettle();
    expect(find.text(l.editor_pollMissingOption), findsNothing);
  });

  testWidgets('多选上限错误贴近对应输入框，调整选项数后重算并保留草稿', (tester) async {
    PollSpec? result;
    await _open(
      tester,
      initial: const PollSpec(
        type: kPollTypeMultiple,
        results: 'always',
        public: true,
        chartType: 'bar',
        title: '去哪儿拍照',
        options: ['湖边', '老城'],
        min: 1,
        max: 3,
      ),
      size: const Size(320, 500),
      onResult: (value) => result = value,
    );
    final l = tester.element(find.byType(FluxAlertDialog)).l10n;
    expect(find.text(l.editor_pollChoiceLimit(2)), findsNothing);
    await _tap(tester, l.composer_toolsApply);
    _expectInvalid(
      tester,
      l.editor_pollMaxChoices,
      l.editor_pollChoiceLimit(2),
    );
    expect(
      tester.getBottomLeft(find.text(l.editor_pollChoiceLimit(2))).dy,
      lessThan(tester.getTopLeft(find.text(l.composer_toolsApply)).dy),
    );
    await _tap(tester, l.editor_pollAddOption);
    await tester.enterText(_field(l.editor_pollOption(3)), '海边');
    await tester.pumpAndSettle();
    expect(find.text(l.editor_pollChoiceLimit(2)), findsNothing);
    await _tap(tester, l.composer_toolsApply);
    expect(result!.options, ['湖边', '老城', '海边']);
    expect(result!.max, 3);
    expect(result!.title, '去哪儿拍照');
  });

  testWidgets('评分区间和步长分别提示，折叠的无效群组提交后自动展开并聚焦', (tester) async {
    await _open(
      tester,
      initial: const PollSpec(
        type: kPollTypeNumber,
        results: 'always',
        public: true,
        chartType: 'bar',
        title: '',
        options: [],
        min: 5,
        max: 1,
        step: 0,
        extraAttrs: {'groups': 'invalid group'},
      ),
    );
    final l = tester.element(find.byType(FluxAlertDialog)).l10n;
    await _tap(tester, l.editor_pollAdvanced);
    expect(_field(l.editor_pollGroups), findsNothing);
    await _tap(tester, l.composer_toolsApply);
    _expectInvalid(tester, l.editor_pollMaximum, l.editor_pollInvalidRange(5));
    expect(find.text(l.editor_pollPositiveNumber), findsOneWidget);
    await tester.enterText(_field(l.editor_pollMaximum), '10');
    await tester.enterText(_field(l.editor_pollStep), '1');
    await tester.pumpAndSettle();
    expect(find.text(l.editor_pollInvalidRange(5)), findsNothing);
    expect(find.text(l.editor_pollPositiveNumber), findsNothing);
    await _tap(tester, l.composer_toolsApply);
    _expectInvalid(tester, l.editor_pollGroups, l.editor_pollInvalidGroups);
    await tester.enterText(_field(l.editor_pollGroups), 'staff,admins');
    await tester.pumpAndSettle();
    expect(find.text(l.editor_pollInvalidGroups), findsNothing);
  });
}
