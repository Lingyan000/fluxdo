import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/modules/mini_apps/mini_app.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_launch_shelf.dart';

void main() {
  for (final scale in [1.0, 1.8]) {
    testWidgets('最近应用首尾等宽，滚动范围与实际布局一致，字号 $scale', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final apps = List.generate(8, (i) => MiniApp(id: '$i', name: '应用$i'));
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: FluxScaffold(
                body: MiniAppRecentSection(
                  apps: apps,
                  onOpen: (_) {},
                  onInfo: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byType(ListView);
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      );
      final first = find.byKey(const ValueKey('mini-app-recent-0'));
      final second = find.byKey(const ValueKey('mini-app-recent-1'));
      final width = tester.getSize(first).width;
      expect(tester.getRect(first).left, closeTo(12, .01));
      expect(tester.getSize(second).width, closeTo(width, .01));
      if (scale == 1) expect(width * 4, closeTo(360 - 24, .01));
      final total = 24 + apps.length * width;
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(scroll.position.maxScrollExtent, closeTo(total - 360, .01));
      final last = find.byKey(const ValueKey('mini-app-recent-7'));
      expect(tester.getSize(last).width, closeTo(width, .01));
      expect(tester.getRect(last).right, closeTo(348, .01));
      expect(tester.takeException(), isNull);
    });
  }
}
