import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/slang/strings.g.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_shell.dart';
import 'package:fluxdo/widgets/common/morphing_preview_route.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> send(String method, [double? progress]) {
    final args = progress == null
        ? null
        : {
            'touchOffset': <double>[10, 300 + 100 * progress],
            'progress': progress,
            'swipeEdge': 0,
          };
    return binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  testWidgets('预测返回取消时恢复预览，提交后外层跟手变换随卡片归位', (tester) async {
    const anchor = Rect.fromLTWH(32, 444, 320, 76);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const Text('home')),
      ),
    );
    showMorphingPreviewDialog(
      tester.element(find.text('home')),
      anchorRect: anchor,
      builder: (_) => const SizedBox(height: 256),
    );
    await tester.pumpAndSettle();
    final shell = find.byKey(const ValueKey('morphing-shell'));
    // 取屏幕坐标，包含预测返回叠在形变动画外层的缩放与位移。
    Rect bounds() =>
        Rect.fromPoints(tester.getTopLeft(shell), tester.getBottomRight(shell));
    final opened = bounds();
    for (final commit in [false, true]) {
      await send('startBackGesture', 0);
      await send('updateBackGestureProgress', .65);
      await tester.pump();
      final dragged = bounds();
      expect(dragged.width, lessThan(opened.width));
      expect(dragged.center.dx, greaterThan(opened.center.dx));
      if (!commit) {
        await send('cancelBackGesture');
        await tester.pumpAndSettle();
        expect(bounds(), opened);
        continue;
      }
      await send('commitBackGesture');
      await tester.pump();
      expect(bounds(), dragged);
      await tester.pump(
        MorphingDialogShell.exitDuration - const Duration(milliseconds: 8),
      );
      expect((bounds().topLeft - anchor.topLeft).distance, lessThan(1));
      expect((bounds().bottomRight - anchor.bottomRight).distance, lessThan(1));
      await tester.pumpAndSettle();
      expect(shell, findsNothing);
      expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}
