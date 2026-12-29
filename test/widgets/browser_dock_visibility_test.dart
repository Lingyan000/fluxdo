import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/navigation/browser_dock_observer.dart';

void main() {
  testWidgets('普通打开浏览器在首帧前隐藏底栏，返回后恢复', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    final observer = BrowserDockObserver();
    await tester.pumpWidget(
      AppWindow(
        navigatorKey: navigator,
        navigatorObservers: [observer],
        home: const FluxScaffold(),
      ),
    );
    expect(observer.hidden.value, isFalse);
    navigator.currentState!.push(
      InteractionPageRoute<void>(
        settings: const RouteSettings(name: browserPageRouteName),
        builder: (_) => const FluxScaffold(),
      ),
    );
    // 不先 pump：进入的第一帧布局必须已收到隐藏通知。
    expect(observer.hidden.value, isTrue);
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(observer.hidden.value, isFalse);
  });

  testWidgets('小程序保留原有帧末通知时序', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    final observer = BrowserDockObserver();
    await tester.pumpWidget(
      AppWindow(
        navigatorKey: navigator,
        navigatorObservers: [observer],
        home: const FluxScaffold(),
      ),
    );
    navigator.currentState!.push(
      InteractionPageRoute<void>(
        settings: const RouteSettings(name: miniAppPageRouteName),
        builder: (_) => const FluxScaffold(),
      ),
    );
    expect(observer.hidden.value, isFalse);
    await tester.pump();
    expect(observer.hidden.value, isTrue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
