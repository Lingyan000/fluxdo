import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/network_settings_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';

void main() {
  for (final height in [480.0, 844.0]) {
    testWidgets('网络设置快甩和触底时只有正文回弹，窗口高度 $height', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(390, height);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: key,
              scrollBehavior: appScrollBehavior,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: const SizedBox(),
            ),
          ),
        ),
      );
      key.currentState!.push(
        InteractionPageRoute(builder: (_) => const NetworkSettingsPage()),
      );
      await tester.pumpAndSettle();
      final nested = tester.state<NestedScrollViewState>(
        find.byType(NestedScrollView),
      );
      final bar = find.byType(FluxPageBar);
      final back = find.byType(AppBackButton);
      final strip = find.byType(FluxTabBar);
      final initialButton = tester.getRect(back);
      final expanded = tester.getRect(bar);
      final labels = tester.element(bar).l10n;
      for (var i = 0; i < 2; i++) {
        if (i == 1) {
          await tester.tapAt(tester.getCenter(strip) + const Offset(76, 0));
          await tester.pumpAndSettle();
          expect(FluxDefaultTabController.of(tester.element(strip)).index, 1);
        }
        // 大标题收起时，按钮始终留在原位。甩动后的第一批帧也要检查。
        await tester.flingFrom(
          const Offset(162, 425),
          const Offset(0, -280),
          3600,
        );
        for (var j = 0; j < 26; j++) {
          await tester.pump(const Duration(milliseconds: 8));
          expect(tester.getRect(back), initialButton);
        }
        await tester.pumpAndSettle();
        final inner = nested.innerController.position;
        expect(inner.extentAfter, 0);
        final before = tester.getRect(bar);
        expect(before.height, lessThan(expanded.height));
        final tabs = tester.getRect(strip);
        // 拖动期间视口会忽略点击，按已显示的标题元素跟踪位置。
        final label = tester.element(
          find.text(labels.networkSettings_title).hitTestable(),
        );
        final title = find.byElementPredicate((e) => e == label);
        final compact = tester.getRect(title);
        void checkPinned() {
          expect(tester.getRect(back), initialButton);
          expect(tester.getRect(bar), before);
          expect(tester.getRect(strip), tabs);
          expect(tester.getRect(title), compact);
        }

        final drag = await tester.startGesture(const Offset(160, 405));
        for (var j = 0; j < 9; j++) {
          await drag.moveBy(const Offset(0, -22));
          await tester.pump(const Duration(milliseconds: 16));
          checkPinned();
        }
        final effects = find.descendant(
          of: find.byType(DirectionalTabBarView),
          matching: find.byType(StretchEffect),
        );
        expect(
          tester
              .widgetList<StretchEffect>(effects)
              .any((e) => e.axis == Axis.vertical && e.stretchStrength != 0),
          isTrue,
        );
        await drag.up();
        for (var j = 0; j < 15; j++) {
          await tester.pump(const Duration(milliseconds: 16));
          checkPinned();
        }
        await tester.pumpAndSettle();
        checkPinned();
      }
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byType(NetworkSettingsPage), findsNothing);
    });
  }
}
