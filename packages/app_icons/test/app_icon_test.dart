import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const theme = IconThemeData(
    size: 20,
    color: Color(0x80446688),
    opacity: .5,
    fill: .75,
    weight: 500,
    grade: 25,
    opticalSize: 20,
  );
  const renderedColor = Color(0x40446688);

  Widget themed(AppIcon icon) => Directionality(
    textDirection: TextDirection.ltr,
    child: IconTheme(
      data: theme,
      child: Center(child: icon),
    ),
  );

  testWidgets('自绘图标继承主题，颜色只叠加一次透明度并保留读屏名称', (tester) async {
    await tester.pumpWidget(
      themed(AppIcon(AppIcons.livePhoto, semanticLabel: '动态照片')),
    );
    final paint = find.byType(CustomPaint);
    final painter =
        tester.widget<CustomPaint>(paint).painter! as LivePhotoPainter;
    expect(tester.getSize(paint), const Size.square(20));
    expect(painter.fill, theme.fill);
    expect(painter.color, renderedColor);
    expect(find.bySemanticsLabel('动态照片'), findsOneWidget);
  });

  testWidgets('原始和封装的字体图标继承相同的字体轴、颜色和读屏名称', (tester) async {
    const data = Symbols.favorite_rounded;
    for (final icon in [data, data.asSpec]) {
      await tester.pumpWidget(themed(AppIcon(icon, semanticLabel: '喜欢')));
      final text = tester.widget<RichText>(find.byType(RichText)).text;
      expect(text.toPlainText(), String.fromCharCode(data.codePoint));
      expect(text.style!.fontSize, theme.size);
      expect(text.style!.fontVariations, appIconFontVariations(theme));
      expect(text.style!.color, renderedColor);
      expect(find.bySemanticsLabel('喜欢'), findsOneWidget);
    }
  });
}
