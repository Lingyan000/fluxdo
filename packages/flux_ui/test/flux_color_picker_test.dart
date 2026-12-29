import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  testWidgets('输入六位颜色值保持透明度，灰色保留原色相，不完整的输入失焦后还原', (tester) async {
    var value = const HSVColor.fromAHSV(.45, 210, .5, .8);
    await tester.pumpWidget(
      WidgetsApp(
        color: FluxSwatches.teal,
        pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
        home: Center(
          child: SizedBox(
            width: 260,
            child: FluxTheme(
              data: FluxThemeData.standard(density: FluxDensity.touch),
              child: StatefulBuilder(
                builder: (context, change) => FluxColorPicker(
                  value: value,
                  onChanged: (next) => change(() => value = next),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final sliders = find.byType(FluxSlider);
    expect(sliders, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      expect(tester.getSize(sliders.at(i)).height, greaterThanOrEqualTo(48));
    }
    final input = find.byType(EditableText);
    await tester.enterText(input, '#888888');
    await tester.pump();
    expect(value.hue, 210);
    expect(value.alpha, .45);
    expect(value.saturation, 0);
    await tester.enterText(input, 'bad!');
    await tester.pump();
    expect(value.saturation, 0);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(input).controller.text, '888888');
    await tester.tap(sliders.at(1));
    await tester.pumpAndSettle();
    expect(value.saturation, closeTo(.5, .02));
    expect(value.hue, 210);
    final before = value.saturation;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(value.saturation, greaterThan(before));
    expect(tester.widget<EditableText>(input).controller.text, isNot('888888'));
    expect(tester.takeException(), isNull);
  });
}
