import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';

void main() {
  const indicator = ValueKey('indicator');
  const title = '优选配置';
  const selection = '社区域名';
  const note = '管理节点来源或重新测速';

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    double scale = 1,
    String value = selection,
    String description = note,
    SettingsDescriptionMode mode = SettingsDescriptionMode.automatic,
    bool desktop = false,
    TextDirection direction = TextDirection.ltr,
  }) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          theme: FluxThemeData.standard(
            platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
            density: desktop ? FluxDensity.compact : FluxDensity.touch,
          ),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: Directionality(
                textDirection: direction,
                child: Align(
                  child: SizedBox(
                    width: width,
                    child: SettingsActionTile(
                      title: title,
                      value: value,
                      description: description,
                      descriptionMode: mode,
                      trailing: const SizedBox.square(
                        key: indicator,
                        dimension: 18,
                      ),
                      onTap: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('当前值与行尾指示符居中，说明留在标题下方', (tester) async {
    for (final desktop in [false, true]) {
      for (final direction in TextDirection.values) {
        await pump(
          tester,
          width: desktop ? 560 : 360,
          desktop: desktop,
          direction: direction,
        );
        final label = tester.getRect(find.text(title));
        final detail = tester.getRect(find.text(note));
        final value = tester.getRect(find.text(selection));
        final icon = tester.getRect(find.byKey(indicator));
        expect(value.center.dy, closeTo(icon.center.dy, .1));
        expect(value.center.dy, greaterThan(label.center.dy));
        expect(value.center.dy, lessThan(detail.center.dy));
        if (direction == TextDirection.ltr) {
          expect(detail.left, closeTo(label.left, .1));
          expect(detail.right, lessThan(value.left));
          expect(value.right, lessThan(icon.left));
        } else {
          expect(detail.right, closeTo(label.right, .1));
          expect(detail.left, greaterThan(value.right));
          expect(value.left, greaterThan(icon.right));
        }
      }
    }
  });

  testWidgets('说明按扣除当前值的实际剩余宽度收起，展开窗口后恢复', (tester) async {
    const description = '管理当前节点的来源、测速间隔与自动切换的网络条件';
    await pump(tester, width: 288, description: description);
    expect(find.text(description), findsNothing);
    final help = find.byType(SettingsHelpAction);
    expect(help.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(help).right,
      lessThan(tester.getRect(find.text(selection)).left),
    );
    await pump(tester, width: 580, description: description);
    expect(find.text(description), findsOneWidget);
    expect(help, findsNothing);
  });

  testWidgets('窄屏大字保留完整当前值和必读提示', (tester) async {
    const value = '使用当前网络配置的安全域名解析服务';
    await pump(
      tester,
      width: 234,
      scale: 2,
      value: value,
      mode: SettingsDescriptionMode.always,
    );
    for (final text in [title, value, note]) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(text));
      expect(paragraph.didExceedMaxLines, isFalse);
    }
    expect(
      tester.getRect(find.text(value)).top,
      greaterThanOrEqualTo(tester.getRect(find.text(note)).bottom),
    );
    expect(find.byType(SettingsHelpAction), findsNothing);
  });
}
