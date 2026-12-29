import 'package:app_icons/app_icons.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/widgets/settings/settings_group_page.dart';
import 'package:common_ui/common_ui.dart';

class _Enabled extends Notifier<bool> {
  @override
  bool build() => true;
  void toggle() => state = !state;
}

final _enabled = NotifierProvider<_Enabled, bool>(_Enabled.new);

void main() {
  testWidgets('真实设置页关联项平滑收起，立即禁用交互，圆角/间距最终正确', (tester) async {
    var childCalls = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: AppWindow(
          home: SettingsGroupPage(
            title: 'settings',
            groupsBuilder: (_) => [
              SettingsGroup(
                title: 'group',
                icon: AppIcons.settings,
                items: [
                  SwitchModel(
                    id: 'main',
                    title: 'main',
                    icon: AppIcons.power,
                    getValue: (ref) => ref.watch(_enabled),
                    onChanged: (ref, _) => ref.read(_enabled.notifier).toggle(),
                  ),
                  SwitchModel(
                    id: 'child',
                    title: 'child',
                    icon: AppIcons.magicWand,
                    enabledWhen: (ref) => ref.watch(_enabled),
                    getValue: (_) => true,
                    onChanged: (_, _) => childCalls++,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    final fullHeight = tester.getSize(find.byType(FluxListGroup)).height;
    final firstClip = find
        .descendant(
          of: find.byType(FluxListItem).first,
          matching: find.byType(ClipRSuperellipse),
        )
        .first;
    RSuperellipse outline() => tester
        .widget<ClipRSuperellipse>(firstClip)
        .clipper!
        .getClip(tester.getSize(firstClip));
    expect(outline().blRadiusX, 5);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.text('main')));
    await tester.pumpAndSettle();
    expect(outline().tlRadiusX, 15);
    expect(outline().blRadiusX, 15);
    expect(tester.getSize(find.byType(FluxListGroup)).height, fullHeight);
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(outline().blRadiusX, 5);
    await tester.tap(find.text('main'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final middleHeight = tester.getSize(find.byType(FluxListGroup)).height;
    expect(middleHeight, lessThan(fullHeight));
    expect(find.text('child'), findsOneWidget, reason: '退场期间保留内容');
    await tester.tap(find.text('child'), warnIfMissed: false);
    expect(childCalls, 0);
    await tester.pumpAndSettle();
    expect(find.text('child'), findsNothing);
    expect(
      tester.getSize(find.byType(FluxListGroup)).height,
      lessThan(middleHeight),
    );
    final card = tester.widget<FluxListItem>(
      find.byType(FluxListItem),
    );
    expect(card.index, 0);
    expect(card.count, 1);
    await tester.tap(find.text('main'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FluxListGroup)).height, fullHeight);
    expect(tester.takeException(), isNull);
  });
}
