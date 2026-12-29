import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/flux_ui_gallery/gallery.dart';

Future<void> _mount(
  WidgetTester tester, {
  double width = 1200,
  double scale = 1,
  bool enabled = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 920);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        theme: FluxThemeData.standard(),
        debugShowCheckedModeBanner: false,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: GalleryComparison(enabled: enabled),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _panel(String design) => find.byKey(ValueKey('comparison-$design'));
Finder _within(String design, Finder matching) =>
    find.descendant(of: _panel(design), matching: matching);
Finder _option(String design, String label) => find.descendant(
  of: _within(design, find.byKey(const ValueKey('line-spacing'))),
  matching: find.text(label),
);
Text _sample(WidgetTester tester, String design) =>
    tester.widget<Text>(_within(design, find.byKey(const ValueKey('sample'))));

void main() {
  testWidgets('实际组件的行距预览限定在当前面板，提交才同步，字号滑动不挪动控件', (tester) async {
    await _mount(tester);
    expect(_panel('standard'), findsOneWidget);
    expect(
      _within('standard', find.byType(FluxActionButtonGroup)),
      findsOneWidget,
    );
    expect(
      _within('current', find.byType(FluxActionButtonGroup)),
      findsNothing,
    );
    await tester.tap(find.text(t.gallery_arc));
    await tester.pumpAndSettle();
    const all = ['current', 'arc'];
    for (final design in all) {
      expect(_within(design, find.byType(FluxSwitchRow)), findsNWidgets(2));
      expect(_within(design, find.byType(FluxSlider)), findsOneWidget);
      expect(_within(design, find.byType(FluxButton)), findsNWidgets(2));
    }
    final group = _within('arc', find.byKey(const ValueKey('line-spacing')));
    final initial = tester.getRect(group);
    final normal = _sample(tester, 'arc').style!.height!;
    final drag = await tester.startGesture(
      tester.getCenter(_option('arc', t.reader_spacingNormal)),
    );
    await drag.moveTo(
      tester.getCenter(_option('arc', t.reader_spacingRelaxed)),
    );
    await tester.pumpAndSettle();
    final relaxed = _sample(tester, 'arc').style!.height!;
    expect(relaxed, greaterThan(normal));
    expect(_sample(tester, 'current').style!.height, normal);
    expect(tester.getRect(group), initial);
    await drag.up();
    await tester.pumpAndSettle();
    for (final design in all) {
      expect(_sample(tester, design).style!.height, relaxed);
    }
    await tester.tap(find.text(t.gallery_scaleMarks));
    await tester.pumpAndSettle();
    expect(_sample(tester, 'marks').style!.height, relaxed);
    final slider = _within('marks', find.byType(FluxSlider));
    final rect = tester.getRect(slider);
    await tester.tapAt(rect.centerRight - const Offset(3, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(slider), rect);
    expect(_sample(tester, 'current').style!.fontSize, 22);
    await tester.tap(_within('current', find.text(t.gallery_bold)));
    await tester.pumpAndSettle();
    expect(_sample(tester, 'marks').style!.fontWeight, FontWeight.w700);
    await tester.tap(find.text(t.gallery_standardGroup));
    await tester.pumpAndSettle();
    await tester.tap(_within('standard', find.text(t.common_save)));
    await tester.pumpAndSettle();
    expect(find.text(t.gallery_saved), findsNWidgets(2));
    await tester.tap(_within('standard', find.text(t.common_reset)));
    await tester.pumpAndSettle();
    expect(_sample(tester, 'standard').style!.height, normal);
    expect(_sample(tester, 'current').style!.fontSize, 18);
    expect(find.text(t.gallery_saved), findsNothing);
  });

  testWidgets('窄屏保留已确认设置，切换方案丢弃临时值，禁用状态不响应', (tester) async {
    await _mount(tester, width: 390);
    expect(_panel('standard'), findsOneWidget);
    expect(find.text(t.gallery_actionHint), findsOneWidget);
    await tester.tap(find.text(t.gallery_arc));
    await tester.pumpAndSettle();
    await tester.tap(_option('arc', t.reader_spacingCompact));
    await tester.pumpAndSettle();
    final selected = _sample(tester, 'arc').style!.height;
    await tester.tap(find.text(t.gallery_scaleMarks));
    await tester.pumpAndSettle();
    expect(_sample(tester, 'marks').style!.height, selected);
    tester.view.physicalSize = const Size(1200, 920);
    await tester.pumpAndSettle();
    expect(_sample(tester, 'current').style!.height, selected);
    await _mount(tester, width: 320, scale: 2);
    await tester.ensureVisible(find.text(t.gallery_standardGroup));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.gallery_standardGroup));
    await tester.pumpAndSettle();
    expect(find.byType(FluxActionButtonGroup), findsNothing);
    expect(find.text(t.gallery_actionHint), findsNothing);
    expect(
      tester.getTopLeft(find.text(t.common_save)).dy,
      greaterThan(tester.getBottomLeft(find.text(t.common_reset)).dy),
    );
    await _mount(tester, width: 320, scale: 2, enabled: false);
    expect(
      tester.widget<FluxSlider>(find.byType(FluxSlider)).onChanged,
      isNull,
    );
    expect(
      tester.widget<FluxSwitch>(find.byType(FluxSwitch).first).onChanged,
      isNull,
    );
    await tester.ensureVisible(find.text(t.gallery_arc));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.gallery_arc));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text(t.gallery_current));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.gallery_current));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
