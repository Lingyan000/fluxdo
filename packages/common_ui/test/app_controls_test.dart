import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  testWidgets('AppButtonGroup 选择/按压联动不抛错', (tester) async {
    String selected = 'a';
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: StatefulBuilder(
            builder: (context, setState) => FluxButtonGroup<String>.connected(
              minTargetHeight: 0,
              items: const [
                FluxButtonGroupItem(
                  value: 'a',
                  label: Text('A'),
                  icon: SizedBox(key: Key('icon-a')),
                ),
                FluxButtonGroupItem(
                  value: 'b',
                  label: Text('B'),
                  icon: SizedBox(key: Key('icon-b')),
                ),
                FluxButtonGroupItem(value: 'c', label: Text('C')),
              ],
              selected: selected,
              onSelected: (v) => setState(() => selected = v),
            ),
          ),
        ),
      ),
    );
    double? fill(String key) =>
        IconTheme.of(tester.element(find.byKey(Key(key)))).fill;
    expect(fill('icon-a'), 1);
    expect(fill('icon-b'), 0);
    // 按下 B:按住期间展宽动画运行。
    final gesture = await tester.startGesture(tester.getCenter(find.text('B')));
    await tester.pump(const Duration(milliseconds: 80));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, 'b');
    expect(fill('icon-a'), 0);
    expect(fill('icon-b'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppSwitchListTile 附图跟随开关状态，不受控件位置影响', (tester) async {
    const iconKey = Key('secondary');
    for (final affinity in FluxControlPosition.values) {
      for (final enabled in [false, true]) {
        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: FluxSwitchRow(
                value: enabled,
                title: const Text('A'),
                leading: const SizedBox(key: iconKey, width: 20, height: 20),
                controlPosition: affinity,
                onChanged: (_) {},
              ),
            ),
          ),
        );
        final icon = tester.element(find.byKey(iconKey));
        expect(IconTheme.of(icon).fill, enabled ? 1 : 0);
      }
    }
  });

  testWidgets('宿主主题下进度环可在确定进度时更新', (tester) async {
    for (final v in [0.0, 0.05, 0.5, 0.96, 1.0]) {
      await tester.pumpWidget(
        AppWindow(
          home: Center(child: FluxCircularProgress(value: v)),
        ),
      );
      expect(
        tester.getSemantics(find.byType(FluxCircularProgress)).value,
        '${(v * 100).round()}%',
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppFabMenu 展开/收起/点击项', (tester) async {
    var pressed = 0;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          floatingActionButton: FluxFabMenu(
            closeIcon: const Icon(Symbols.close),
            icon: const Icon(Symbols.add),
            items: [
              FluxFabMenuItem(
                icon: const Icon(Symbols.edit),
                label: const Text('编辑'),
                onPressed: () => pressed++,
              ),
              FluxFabMenuItem(
                icon: const Icon(Symbols.share),
                label: const Text('分享'),
                onPressed: () => pressed++,
              ),
            ],
          ),
          body: const SizedBox.expand(),
        ),
      ),
    );
    await tester.tap(find.byType(FluxPressable).last);
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(pressed, 1);
    expect(tester.takeException(), isNull);
  });
}
