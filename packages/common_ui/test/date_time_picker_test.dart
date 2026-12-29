import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('切换语言时窗口操作和日期格式一起切换，闰日可回读', (tester) async {
    final languages = <Locale, String>{
      const Locale('en', 'US'): 'Select date',
      const Locale('zh'): '选择日期',
      const Locale('zh', 'HK'): '選擇日期',
      const Locale('zh', 'TW'): '選取日期',
    };
    final date = DateTime(2024, 2, 29);
    for (final locale in languages.keys) {
      await tester.pumpWidget(
        AppWindow(
          locale: locale,
          supportedLocales: languages.keys,
          home: const SizedBox.expand(key: ValueKey('content')),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byKey(const ValueKey('content')));
      expect(Localizations.localeOf(context), locale);
      final dateLabels = ControlLocalizations.datePicker(context);
      final timeLabels = ControlLocalizations.timePicker(context);
      final buttons = FluxControlLabels.maybeOf(context)!;
      expect(dateLabels.title, languages[locale]);
      expect(dateLabels.weekdays, hasLength(7));
      expect(dateLabels.firstWeekday, inInclusiveRange(0, 6));
      expect(dateLabels.parse(dateLabels.shortDate(date)), date);
      expect(dateLabels.parse('invalid'), isNull);
      expect(dateLabels.fullDate(date), contains('2024'));
      expect(timeLabels.confirm, dateLabels.confirm);
      expect(timeLabels.am, isNot(timeLabels.pm));
      expect(buttons.back, locale.languageCode == 'en' ? 'Back' : '返回');
      expect(WidgetsLocalizations.of(context).copyButtonLabel, isNotEmpty);
    }
  });

  late BuildContext window;
  Future<void> setup(
    WidgetTester tester, {
    bool use24Hours = false,
    TargetPlatform platform = TargetPlatform.windows,
    TextScaler? textScaler,
  }) async {
    await tester.pumpWidget(
      AppWindow(
        theme: FluxThemeData.standard(platform: platform),
        locale: const Locale('en', 'US'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(alwaysUse24HourFormat: use24Hours, textScaler: textScaler),
          child: child!,
        ),
        home: Builder(
          builder: (context) {
            window = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder item) async {
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Finder icon(String label) =>
      find.byWidgetPredicate((w) => w is FluxIconButton && w.label == label);

  testWidgets('手输跨月日期切回日历时校验并定位，确认前保留草稿', (tester) async {
    await setup(tester, platform: TargetPlatform.android);
    final labels = ControlLocalizations.datePicker(window);
    final date = DateTime(2024, 2, 29);
    final result = showInteractionDialog<DateTime>(
      context: window,
      builder: (_) => FluxDatePicker(
        labels: labels,
        initialDate: DateTime(2024, 1, 1),
        firstDate: DateTime(2024, 1, 1),
        lastDate: date,
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, icon(labels.edit));
    final field = find.byType(EditableText);
    for (final (input, error) in [
      ('abc', labels.invalid),
      (labels.shortDate(DateTime(2024, 3, 1)), labels.outOfRange),
    ]) {
      await tester.enterText(field, input);
      await tap(tester, icon(labels.calendar));
      expect(find.text(error), findsOneWidget);
      expect(tester.widget<EditableText>(field).controller.text, input);
    }
    await tester.enterText(field, labels.shortDate(date));
    await tap(tester, icon(labels.calendar));
    expect(find.text(labels.monthName(date)), findsOneWidget);
    expect(find.text(labels.fullDate(date)), findsOneWidget);
    await tap(tester, icon(labels.edit));
    expect(
      tester.widget<EditableText>(field).controller.text,
      labels.shortDate(date),
    );
    await tap(tester, icon(labels.calendar));
    await tap(tester, find.text(labels.confirm));
    expect(await result, date);
  });

  testWidgets('范围输入切回日历保留起止日期，反序保持编辑，缺结束日期可继续点选', (tester) async {
    late FluxDateLabels labels;
    final first = DateTime(2024, 2);
    final last = DateTime(2024, 2, 29);
    final start = DateTime(2024, 2, 14);
    final results = <FluxDateRange>[];
    await tester.pumpWidget(
      AppWindow(
        theme: FluxThemeData.standard(platform: TargetPlatform.iOS),
        locale: const Locale('en', 'US'),
        home: Builder(
          builder: (context) {
            labels = ControlLocalizations.datePicker(context);
            return FluxDatePickerView.range(
              labels: labels,
              initialRange: (start: first, end: last),
              firstDate: first,
              lastDate: last,
              onConfirm: results.add,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, icon(labels.edit));
    final fields = find.byType(EditableText);
    await tester.enterText(fields.first, labels.shortDate(start));
    await tester.enterText(fields.last, labels.shortDate(first));
    await tap(tester, icon(labels.calendar));
    expect(find.text(labels.invalidRange), findsOneWidget);
    expect(
      tester.widget<EditableText>(fields.last).controller.text,
      labels.shortDate(first),
    );
    await tester.enterText(fields.last, '');
    await tap(tester, icon(labels.calendar));
    expect(find.text(labels.invalidRange), findsNothing);
    final confirm = find.widgetWithText(FluxButton, labels.confirm);
    expect(tester.widget<FluxButton>(confirm).onPressed, isNull);
    await tap(tester, find.text('16'));
    await tap(tester, icon(labels.edit));
    await tester.enterText(fields.last, labels.shortDate(last));
    await tap(tester, icon(labels.calendar));
    expect(results, isEmpty);
    await tap(tester, confirm);
    expect(results.single, (start: start, end: last));
  });

  testWidgets('窄屏大字号下两位日期完整显示在同一行并保留整格触控', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await setup(
      tester,
      platform: TargetPlatform.android,
      textScaler: TextScaler.linear(2),
    );
    final labels = ControlLocalizations.datePicker(window);
    final last = DateTime(2024, 2, 29);
    final result = showInteractionDialog<DateTime>(
      context: window,
      builder: (_) => FluxDatePicker(
        labels: labels,
        initialDate: DateTime(2024, 2),
        firstDate: DateTime(2024, 2),
        lastDate: last,
      ),
    );
    await tester.pumpAndSettle();
    final date = find.text('29');
    await tester.ensureVisible(date);
    await tester.pumpAndSettle();
    final paragraph = tester.renderObject<RenderParagraph>(date);
    final boxes = paragraph.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 2),
    );
    expect(boxes, hasLength(1));
    final cell = find.ancestor(of: date, matching: find.byType(FluxPressable));
    final area = tester.getRect(cell);
    expect(tester.getRect(date).width, lessThanOrEqualTo(area.width + .01));
    await tester.tapAt(area.centerLeft + const Offset(2, 0));
    await tester.pumpAndSettle();
    await tap(tester, find.text(labels.confirm));
    expect(await result, last);
  });

  testWidgets('日历按键在闰日跨月，可选边界和提交值一致', (tester) async {
    await setup(tester);
    final labels = ControlLocalizations.datePicker(window);
    final value = showInteractionDialog<DateTime>(
      context: window,
      builder: (_) => FluxDatePicker(
        labels: labels,
        initialDate: DateTime(2024, 2, 28),
        firstDate: DateTime(2024, 2, 28),
        lastDate: DateTime(2024, 3, 1),
      ),
    );
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text(labels.fullDate(DateTime(2024, 2, 29))), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text(labels.fullDate(DateTime(2024, 3, 1))), findsOneWidget);
    await tap(tester, find.text(labels.confirm));
    expect(await value, DateTime(2024, 3, 1));
  });

  testWidgets('日期范围输入尊重系统格式，反序、越界和非法值都不能提交', (tester) async {
    await setup(tester);
    final labels = ControlLocalizations.datePicker(window);
    final first = DateTime(2025, 1, 1), last = DateTime(2025, 3, 31);
    final value = showInteractionDialog<FluxDateRange>(
      context: window,
      builder: (_) => FluxDatePicker.range(
        labels: labels,
        initialRange: (start: first, end: last),
        firstDate: first,
        lastDate: last,
      ),
    );
    await tester.pumpAndSettle();
    final edit = find.byWidgetPredicate(
      (w) => w is FluxIconButton && w.label == labels.edit,
    );
    await tap(tester, edit);
    final fields = find.byType(EditableText);
    expect(fields, findsNWidgets(2));
    Future<void> submit(String start, String end) async {
      await tester.enterText(fields.first, start);
      await tester.enterText(fields.last, end);
      await tap(tester, find.text(labels.confirm));
    }

    await submit('abc', labels.shortDate(last));
    expect(find.text(labels.invalid), findsOneWidget);
    await submit(
      labels.shortDate(DateTime(2024, 12, 31)),
      labels.shortDate(last),
    );
    expect(find.text(labels.outOfRange), findsOneWidget);
    await submit(labels.shortDate(last), labels.shortDate(first));
    expect(find.text(labels.invalidRange), findsOneWidget);
    await submit(labels.shortDate(first), labels.shortDate(last));
    expect(await value, (start: first, end: last));
  });

  for (final use24Hours in [false, true]) {
    testWidgets('时间直接输入与上下键，${use24Hours ? "24 小时" : "上下午切换"}', (tester) async {
      await setup(tester, use24Hours: use24Hours);
      final labels = ControlLocalizations.timePicker(window);
      expect(labels.use24Hours, use24Hours);
      final value = showInteractionDialog<FluxTime>(
        context: window,
        builder: (_) => FluxTimePicker(
          labels: labels,
          initialTime: const FluxTime(hour: 0, minute: 59),
        ),
      );
      await tester.pumpAndSettle();
      final fields = find.byType(EditableText);
      String text(Finder f) => tester.widget<EditableText>(f).controller.text;
      expect(text(fields.first), use24Hours ? '00' : '12');
      await tester.enterText(fields.last, '87');
      await tap(tester, find.text(labels.confirm));
      expect(find.text(labels.invalid), findsOneWidget);
      await tester.enterText(fields.last, '59');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(fields.last), '00');
      if (use24Hours) {
        await tester.enterText(fields.first, '23');
      } else {
        await tap(tester, find.text(labels.pm));
      }
      await tap(tester, find.text(labels.confirm));
      expect(await value, FluxTime(hour: use24Hours ? 23 : 12, minute: 0));
    });
  }
}
