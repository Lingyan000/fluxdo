import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _Modal { dialog, custom, sheet }

Future<void> _open(BuildContext context, _Modal modal, Color? color) {
  const panel = SizedBox(height: 140, child: Text('面板'));
  return switch (modal) {
    _Modal.dialog => showAppDialog<void>(
      context: context,
      barrierColor: color,
      suspendDynamicContent: false,
      builder: (_) => const FluxAlertDialog(content: Text('对话框')),
    ),
    _Modal.custom => showAppGeneralDialog<void>(
      context: context,
      barrierColor: color,
      suspendDynamicContent: false,
      pageBuilder: (_, _, _) => const Center(child: panel),
    ),
    _Modal.sheet => showAppBottomSheet<void>(
      context: context,
      barrierColor: color,
      suspendDynamicContent: false,
      builder: (_) => panel,
    ),
  };
}

void main() {
  for (final brightness in Brightness.values) {
    for (final legacy in [true, false]) {
      testWidgets('明暗主题下旧模糊偏好不再影响遮罩 $brightness $legacy', (tester) async {
        SharedPreferences.setMockInitialValues({'pref_dialog_blur': legacy});
        final prefs = await SharedPreferences.getInstance();
        final theme = FluxThemeData.standard(brightness: brightness);
        final nav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: AppWindow(
              theme: theme,
              navigatorKey: nav,
              home: const FluxScaffold(body: SizedBox()),
            ),
          ),
        );
        for (final modal in _Modal.values) {
          final closed = _open(
            tester.element(find.byType(FluxScaffold)),
            modal,
            null,
          );
          await tester.pumpAndSettle();
          expect(find.byType(BackdropFilter), findsNothing);
          final barrier = tester.widget<AnimatedModalBarrier>(
            find.byType(AnimatedModalBarrier),
          );
          expect(
            barrier.color.value,
            theme.colorScheme.scrim.withValues(alpha: .32),
          );
          nav.currentState!.pop();
          await tester.pumpAndSettle();
          await closed;
        }
      });
    }
  }

  testWidgets('调用方颜色优先于弹层主题，显式透明仍拦截背景点击', (tester) async {
    final palette = FluxThemeData.standard().colorScheme;
    final sheet = palette.primary.withValues(alpha: .40);
    final dialog = palette.secondary.withValues(alpha: .48);
    final nav = GlobalKey<NavigatorState>();
    var taps = 0;
    await tester.pumpWidget(
      AppWindow(
        navigatorKey: nav,
        theme: FluxThemeData.standard(
          extensions: [
            FluxSheetStyle(modalBarrierColor: sheet),
            FluxDialogStyle(barrierColor: dialog),
          ],
        ),
        home: FluxScaffold(
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    for (final modal in _Modal.values) {
      for (final color in [null, palette.error, FluxSwatches.transparent]) {
        final closed = _open(
          tester.element(find.byType(FluxScaffold)),
          modal,
          color,
        );
        await tester.pumpAndSettle();
        final route = ModalRoute.of(
          tester.element(find.text(modal == _Modal.dialog ? '对话框' : '面板')),
        )!;
        expect(
          route.barrierColor,
          color ?? (modal == _Modal.sheet ? sheet : dialog),
        );
        if (color == FluxSwatches.transparent) {
          await tester.tapAt(const Offset(8, 8));
          await tester.pumpAndSettle();
          expect(taps, 0);
          expect(nav.currentState!.canPop(), modal == _Modal.custom);
        }
        if (nav.currentState!.canPop()) nav.currentState!.pop();
        await tester.pumpAndSettle();
        await closed;
      }
    }
  });
}
